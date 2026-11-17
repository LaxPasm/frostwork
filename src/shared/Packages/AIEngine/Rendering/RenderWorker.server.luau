--[[
	RenderWorker - one client render Actor (PlayerScripts.AIEngineRenderWorkers.AIRenderWorker_N).
	A Script with RunContext Client; the template in Packages.AIEngine.Rendering stays disabled and
	RenderWorkerPool enables each clone. It draws a rig for every agent ghost tagged with this script's
	name.

	MOUNT (serial, once per ghost). RigMount clones the rig into AIEngineRigStaging. The worker then
	fires the mount event so the main VM runs AIEngineController's mount hooks (dressing), and waits for
	the reply (at most RigMountTimeout). Last, RigMount scales, roots, measures and animates the rig.

	EACH FRAME (RenderStepped, parallel then serial):
	  1. Culling. One group check (agents sharing a CullGroupId cull together), then up to
	     CullBatchTargetSize single checks, each rig at most every CullBatchMinInterval frames, with
	     CullHysteresisStuds either side of the cull distance. A ghost whose Culled attribute is true,
	     or whose RenderNPC is false, stays hidden whatever the distance.
	  2. Budget. Shown rigs are sorted nearest first every BudgetSortInterval frames. This worker takes
	     its share of BudgetMax60/30/15FPS (its shown rigs / every worker's shown rigs); the rest run at
	     FrameSkipMinFPS. Distance past FrameSkipBaseDistance lowers a rig's rate further, and rigs
	     behind the camera update every ThrottleBackfaceInterval frames.
	  3. Serial. Rigs that were culled or shown change parent, every due rig moves (one BulkMoveTo),
	     and animations switch between Idle, Walk and Run. Walk and Run play at WalkSpeed / AnimSpeedRef
	     (a ghost attribute, the speed the clip's stride matches; 16 when unset).

	EMOTES (4.0 M5). Setting the ghost's Emote attribute to an animation id plays it once over the base
	animation; bumping EmoteSeq replays the same one; clearing Emote stops it. A culled or dying rig
	drops its emote.
	Stats go to SharedTable AIEngine/ClientStats[<worker name>]; AIEngineController:GetPerformanceStats
	sums them.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")
local CollectionService = game:GetService("CollectionService")
local TweenService = game:GetService("TweenService")
local ST_Registry = game:GetService("SharedTableRegistry")
local Debris = game:GetService("Debris")

local AIEngine = require(ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("Packages"):WaitForChild("AIEngine"))
local Names = AIEngine.Names
local Maid = require(AIEngine.Packages:WaitForChild("Maid"))
local AIEngineConfig = AIEngine.Config
local Rendering = AIEngine.Package:WaitForChild("Rendering")
local RigMount = require(Rendering:WaitForChild("RigMount", 10) or error("[RenderWorker] Rendering.RigMount not found"))

local Actor = script:GetActor() or error("[RenderWorker] must run inside an Actor")
local WORKER_NAME = script.Name

-- ============================================================
-- SETTINGS (read once per worker VM)
-- ============================================================
local function num(key: string, default: number): number
	local v = AIEngineConfig:Get(key)
	return if type(v) == "number" and v == v then v else default
end

local SMOOTHNESS = math.max(1e-3, num("HybridSmoothness", 0.14))
local DISPLACEMENT = math.max(0, num("DisplacementThreshold", 0.01))
local BULK_MOVE = AIEngineConfig:Get("BulkMoveEnabled") ~= false
local MOUNT_TIMEOUT = math.max(0, num("RigMountTimeout", 8))
local RUN_SPEED = num("RenderRunSpeed", 16)
local ANIM_SPEED_REF = 16 -- WalkSpeed at which walk and run play at speed 1, unless the ghost sets AnimSpeedRef

local function animSpeedRefOf(ghost: Instance): number
	local ref = ghost:GetAttribute("AnimSpeedRef")
	return if type(ref) == "number" and ref > 0 then ref else ANIM_SPEED_REF
end

local DEFAULT_CULL_DISTANCE = num("CullDistanceDefault", 500)
local CULL_HYSTERESIS = math.max(0, num("CullHysteresisStuds", 10))
local CULL_RANGE_MULT = num("CullRangeMultiplier", 1)
local BATCH_TARGET_SIZE = math.max(1, math.floor(num("CullBatchTargetSize", 15)))
local BATCH_MIN_INTERVAL = math.max(1, math.floor(num("CullBatchMinInterval", 8)))

local GROUP_SAMPLE_SIZE = math.max(1, math.floor(num("CullGroupSampleSize", 3)))
local GROUP_CHECK_INTERVAL = num("CullGroupCheckInterval", 25)
local GROUP_MARGIN = num("CullGroupMargin", 75)
local GROUP_EMA_ALPHA = num("CullGroupEmaAlpha", 0.25)
local GROUP_CULL_COOLDOWN = num("CullGroupCooldown", 100)
local GROUP_UNSTAGE_RATE = math.max(1, math.floor(num("CullGroupUnstageRate", 3)))

local BACKFACE_DOT = num("CullBackfaceDotThreshold", -0.2)
local BACKFACE_MIN_DIST_SQ = num("CullBackfaceMinDistSq", 100)
local THROTTLE_BACKFACE_INTERVAL = math.max(1, math.floor(num("ThrottleBackfaceInterval", 3)))

local FRAME_SKIP_RANGE_MULT = num("FrameSkipRangeMultiplier", 1)
local FRAME_SKIP_BASE_DIST = num("FrameSkipBaseDistance", 50)
local FRAME_SKIP_MIN_FPS = math.max(1, num("FrameSkipMinFPS", 5))
local FRAME_SKIP_MAX_FPS = math.max(FRAME_SKIP_MIN_FPS, num("FrameSkipMaxFPS", 60))

local BUDGET_60 = num("BudgetMax60FPS", 20)
local BUDGET_30 = num("BudgetMax30FPS", 50)
local BUDGET_15 = num("BudgetMax15FPS", 100)
local BUDGET_SORT_INTERVAL = math.max(1, math.floor(num("BudgetSortInterval", 10)))
local FPS_30 = math.min(30, FRAME_SKIP_MAX_FPS)
local FPS_15 = math.min(15, FRAME_SKIP_MAX_FPS)

local UserGameSettings = UserSettings():GetService("UserGameSettings")
local QualityMultiplier = 1
local function updateQualityMultiplier()
	QualityMultiplier = AIEngineConfig:GetClientGraphicsQualityMultiplier(UserGameSettings.SavedQualityLevel.Value)
end
updateQualityMultiplier()
UserGameSettings:GetPropertyChangedSignal("SavedQualityLevel"):Connect(updateQualityMultiplier)

-- ============================================================
-- FOLDERS, EVENTS, STATS
-- ============================================================
local StagingFolder = ReplicatedStorage:WaitForChild(Names.StagingFolder, 30)
	or error("[RenderWorker] ReplicatedStorage.AIEngineRigStaging not found")
local RigsFolder = (AIEngine.WaitAgentsFolder(30) and Workspace:WaitForChild(Names.WorkspaceFolder):WaitForChild(Names.RigsFolder, 30))
	or error("[RenderWorker] Workspace.AIEngine.Rigs not found")
-- AIEngineController makes it before any worker starts; without it rigs mount with no hooks.
local MountEvent = ReplicatedStorage:FindFirstChild(Names.RigMountingEvent)

local WorkerStats = SharedTable.new({
	TotalRigs = 0,
	Shown = 0,
	ActiveGroups = 0,
	GroupTime = 0,
	BatchTime = 0,
	BatchChecks = 0,
	VisibleUpdateTime = 0,
	VisibleUpdateChecks = 0,
	SyncTime = 0,
	StepTime = 0,
	Moves = 0,
	BackfaceSkips = 0,
	PendingUncullCount = 0,
	Tier60 = 0,
	Tier30 = 0,
	Tier15 = 0,
	TierMin = 0,
})
-- RenderWorkerPool registers the table before it starts any worker (GetSharedTable never returns nil:
-- an unknown key hands back a fresh table, so waiting for "not nil" would never wait).
local StatsRoot = ST_Registry:GetSharedTable(AIEngine.Keys.ClientStats)
StatsRoot[WORKER_NAME] = WorkerStats

-- ============================================================
-- STATE
-- ============================================================
local ActiveRigs = {} -- ghost -> rig data (see MountRig)
local Preparing = {} -- ghost -> true while its rig is being mounted
local TotalRigs = 0
local FrameCounter = 0

local BatchedRigs = {}
local BatchIndex = {}
local BatchCursor = 0

local CullGroups = {}
local GroupOrder = {}
local GroupCursor = 0
local PendingUncull = {}
local PendingCount = 0

local VisibleRigs = {} -- shown rigs, nearest first after each sort
local VisibleIndex = {}
local BudgetShare = 1 -- this worker's part of the client-wide budget

local ParentList = {} -- ghosts whose rig changes parent this frame
local ParentQueued = {}
local AnimQueue = {}
local MoveGhosts = {}
local MoveFrames = {}
local BulkParts = {}
local BulkFrames = {}

-- ============================================================
-- VISIBILITY
-- ============================================================
local function shouldShow(data): boolean
	return not data.IsCulled and not data.HiddenByCulled and data.RenderNPC ~= false and not data.IsDead
end

local function queueParent(ghost, data, parent)
	data.TargetParent = parent
	if not ParentQueued[ghost] then
		ParentQueued[ghost] = true
		table.insert(ParentList, ghost)
	end
end

local function addToVisible(ghost)
	local data = ActiveRigs[ghost]
	if not data or VisibleIndex[ghost] or not shouldShow(data) then
		return
	end
	table.insert(VisibleRigs, ghost)
	VisibleIndex[ghost] = #VisibleRigs
	data.Snap = true -- placed exactly where its ghost is on the first update
	data.TimeSinceLastUpdate = math.huge
	queueParent(ghost, data, RigsFolder)
end

local function removeFromVisible(ghost)
	local idx = VisibleIndex[ghost]
	if not idx then
		return
	end
	local last = #VisibleRigs
	if idx ~= last then
		local moved = VisibleRigs[last]
		VisibleRigs[idx] = moved
		VisibleIndex[moved] = idx
	end
	VisibleRigs[last] = nil
	VisibleIndex[ghost] = nil
	local data = ActiveRigs[ghost]
	if data then
		queueParent(ghost, data, StagingFolder)
	end
end

-- ============================================================
-- SINGLE (BATCH) CULLING
-- ============================================================
local function addToBatch(ghost)
	if BatchIndex[ghost] then
		return
	end
	table.insert(BatchedRigs, ghost)
	BatchIndex[ghost] = #BatchedRigs
	addToVisible(ghost)
end

local function removeFromBatch(ghost)
	local idx = BatchIndex[ghost]
	if idx then
		local last = #BatchedRigs
		if idx ~= last then
			BatchedRigs[idx] = BatchedRigs[last]
			BatchIndex[BatchedRigs[idx]] = idx
		end
		BatchedRigs[last] = nil
		BatchIndex[ghost] = nil
		if BatchCursor >= last then
			BatchCursor = 0
		end
	end
	if PendingUncull[ghost] then
		PendingUncull[ghost] = nil
		PendingCount -= 1
	end
	removeFromVisible(ghost)
end

local function updateBatchCulling(camPos: Vector3, mult: number): number
	local count = #BatchedRigs
	if count == 0 then
		return 0
	end
	local checked = 0
	for _ = 1, math.min(BATCH_TARGET_SIZE, count) do
		BatchCursor = (BatchCursor % count) + 1
		local ghost = BatchedRigs[BatchCursor]
		local data = ghost and ActiveRigs[ghost]
		if not data or FrameCounter - data.LastCullFrame < BATCH_MIN_INTERVAL then
			continue
		end
		data.LastCullFrame = FrameCounter
		checked += 1
		local isCulled = false
		if not data.NoCulling then
			local offset = ghost.Position - camPos
			local sqDist = offset:Dot(offset)
			data.LastSqDist = sqDist
			local cull = data.CullDistance * mult
			-- Hysteresis: a rig near the edge does not flip (and reparent a whole Humanoid) every frame.
			local edge = if data.IsCulled then math.max(0, cull - CULL_HYSTERESIS) else cull + CULL_HYSTERESIS
			isCulled = sqDist > edge * edge
		end
		if isCulled ~= data.IsCulled then
			data.IsCulled = isCulled
			if isCulled then
				removeFromVisible(ghost)
			else
				addToVisible(ghost)
			end
		end
	end
	return checked
end

-- ============================================================
-- GROUP CULLING (agents sharing a CullGroupId)
-- ============================================================
local function rebuildGroupOrder()
	table.clear(GroupOrder)
	for groupId in pairs(CullGroups) do
		table.insert(GroupOrder, groupId)
	end
end

local function registerToGroup(groupId, ghost, data)
	local group = CullGroups[groupId]
	if not group then
		group = {
			Members = {},
			MemberCount = 0,
			-- Start where the first member's distance puts it, so a far group never flashes in.
			CullState = data.IsCulled,
			CullDistance = data.CullDistance,
			LastCheckFrame = -math.huge,
			SmoothedSqDist = data.LastSqDist,
			LastStateChangeFrame = -math.huge,
		}
		CullGroups[groupId] = group
		rebuildGroupOrder()
	end
	if group.Members[ghost] then
		return
	end
	group.Members[ghost] = true
	group.MemberCount += 1
	data.IsCulled = group.CullState
	addToVisible(ghost)
end

local function unregisterFromGroup(ghost, data)
	local groupId = data.GroupId
	local group = groupId ~= nil and CullGroups[groupId]
	if group and group.Members[ghost] then
		group.Members[ghost] = nil
		group.MemberCount -= 1
		if group.MemberCount <= 0 then
			CullGroups[groupId] = nil
			rebuildGroupOrder()
			if GroupCursor > #GroupOrder then
				GroupCursor = 0
			end
		end
	end
	if PendingUncull[ghost] then
		PendingUncull[ghost] = nil
		PendingCount -= 1
	end
	removeFromVisible(ghost)
end

local function setGroup(ghost, data, newGroupId)
	if data.GroupId ~= nil then
		unregisterFromGroup(ghost, data)
	else
		removeFromBatch(ghost)
	end
	data.GroupId = newGroupId
	if newGroupId ~= nil then
		registerToGroup(newGroupId, ghost, data)
	else
		addToBatch(ghost)
	end
end

local function updateGroupCulling(camPos: Vector3, mult: number)
	local numGroups = #GroupOrder
	if numGroups == 0 then
		return
	end
	GroupCursor = (GroupCursor % numGroups) + 1
	local group = CullGroups[GroupOrder[GroupCursor]]
	if not group or group.MemberCount == 0 or FrameCounter - group.LastCheckFrame < GROUP_CHECK_INTERVAL then
		return
	end
	group.LastCheckFrame = FrameCounter

	-- The nearest of a few sampled members, smoothed.
	local sampleTarget = math.min(GROUP_SAMPLE_SIZE, group.MemberCount)
	local stride = math.max(1, math.floor(group.MemberCount / sampleTarget))
	local offset = math.random(0, stride - 1)
	local minSq, sampled, counter = math.huge, 0, 0
	for member in pairs(group.Members) do
		counter += 1
		if (counter + offset) % stride == 0 then
			local d = member.Position - camPos
			minSq = math.min(minSq, d:Dot(d))
			sampled += 1
			if sampled >= sampleTarget then
				break
			end
		end
	end
	if sampled == 0 then
		return
	end
	group.SmoothedSqDist = if group.SmoothedSqDist == nil
		then minSq
		else group.SmoothedSqDist + GROUP_EMA_ALPHA * (minSq - group.SmoothedSqDist)
	local sqDist = group.SmoothedSqDist

	local cull = group.CullDistance * mult
	local farSq = (cull + GROUP_MARGIN) * (cull + GROUP_MARGIN)
	local near = math.max(0, cull - GROUP_MARGIN)
	local cooldownOk = FrameCounter - group.LastStateChangeFrame >= GROUP_CULL_COOLDOWN

	if not group.CullState and sqDist > farSq and cooldownOk then
		group.CullState = true
		group.LastStateChangeFrame = FrameCounter
		for ghost in pairs(group.Members) do
			local d = ActiveRigs[ghost]
			if d then
				d.IsCulled = true
			end
			removeFromVisible(ghost)
			if PendingUncull[ghost] then
				PendingUncull[ghost] = nil
				PendingCount -= 1
			end
		end
	elseif group.CullState and sqDist < near * near and cooldownOk then
		group.CullState = false
		group.LastStateChangeFrame = FrameCounter
		for ghost in pairs(group.Members) do
			if not PendingUncull[ghost] then
				PendingUncull[ghost] = true
				PendingCount += 1
			end
		end
	elseif not group.CullState then
		-- Members that should show but do not (3.5's test here was inverted and never did anything).
		for ghost in pairs(group.Members) do
			if not VisibleIndex[ghost] and not PendingUncull[ghost] then
				addToVisible(ghost)
			end
		end
	end
end

-- A group that came back in range shows a few rigs per frame, not all at once.
local function processPendingUncull()
	if PendingCount <= 0 then
		return
	end
	local processed = 0
	for ghost in pairs(PendingUncull) do
		PendingUncull[ghost] = nil
		PendingCount -= 1
		local data = ActiveRigs[ghost]
		if data then
			data.IsCulled = false
			addToVisible(ghost)
		end
		processed += 1
		if processed >= GROUP_UNSTAGE_RATE then
			break
		end
	end
end

-- ============================================================
-- BUDGET + MOVEMENT (parallel)
-- ============================================================
local function byDistance(a, b): boolean
	return ActiveRigs[a].LastSqDist < ActiveRigs[b].LastSqDist
end

-- This worker's part of the client-wide budget: its shown rigs over every worker's.
local function updateBudgetShare(shown: number)
	local total = 0
	for _, st in StatsRoot do
		if typeof(st) == "SharedTable" then
			total += st.Shown or 0
		end
	end
	total += shown - (WorkerStats.Shown or 0) -- this worker's live count, not last frame's
	BudgetShare = if total > 0 then math.clamp(shown / total, 0, 1) else 1
end

local Tiers = { 0, 0, 0, 0 }

-- Returns how many rigs are due to move this frame (MoveGhosts / MoveFrames) and backface skips.
local function updateVisible(dt: number, camPos: Vector3, camLook: Vector3, q: number): (number, number)
	local n = #VisibleRigs
	if FrameCounter % BUDGET_SORT_INTERVAL == 0 then
		if n > 1 then
			table.sort(VisibleRigs, byDistance)
			for i, ghost in ipairs(VisibleRigs) do
				VisibleIndex[ghost] = i
			end
		end
		updateBudgetShare(n)
	end

	-- Cumulative and rounded down, so the workers together never exceed a tier (rounding each worker's
	-- share to the nearest whole rig put 40 rigs at 30 FPS against a budget of 38).
	local share = BudgetShare * q
	local b60 = math.floor(BUDGET_60 * share + 1e-6)
	local b30 = math.floor((BUDGET_60 + BUDGET_30) * share + 1e-6)
	local b15 = math.floor((BUDGET_60 + BUDGET_30 + BUDGET_15) * share + 1e-6)
	local baseDist = FRAME_SKIP_BASE_DIST * FRAME_SKIP_RANGE_MULT * q
	local baseDistSq = baseDist * baseDist
	local backMinSq = BACKFACE_MIN_DIST_SQ * q * q

	Tiers[1], Tiers[2], Tiers[3], Tiers[4] = 0, 0, 0, 0
	local moves, skips = 0, 0
	for i = 1, n do
		local ghost = VisibleRigs[i]
		local data = ActiveRigs[ghost]
		if not data or data.IsDead then
			continue
		end
		local ghostFrame = ghost.CFrame
		local toGhost = ghostFrame.Position - camPos
		local distSq = toGhost:Dot(toGhost)
		data.LastSqDist = distSq
		data.TimeSinceLastUpdate += dt

		local cap
		if i <= b60 then
			cap = FRAME_SKIP_MAX_FPS
			Tiers[1] += 1
		elseif i <= b30 then
			cap = FPS_30
			Tiers[2] += 1
		elseif i <= b15 then
			cap = FPS_15
			Tiers[3] += 1
		else
			cap = FRAME_SKIP_MIN_FPS
			Tiers[4] += 1
		end

		local dist = nil
		if not data.Snap and distSq > backMinSq then
			dist = math.sqrt(distSq)
			if toGhost:Dot(camLook) < BACKFACE_DOT * dist and (FrameCounter + i) % THROTTLE_BACKFACE_INTERVAL ~= 0 then
				skips += 1
				continue
			end
		end

		local fps = cap
		if distSq > baseDistSq then
			fps = math.min(fps, FRAME_SKIP_MAX_FPS * baseDist / (dist or math.sqrt(distSq)))
		end
		if data.TimeSinceLastUpdate < 1 / math.max(FRAME_SKIP_MIN_FPS, fps) then
			continue
		end
		local passed = data.TimeSinceLastUpdate
		data.TimeSinceLastUpdate = 0

		-- Where the root goes (RigMount placement contract), eased from where it is.
		local target = RigMount.RootFrame(ghostFrame, data.Hip, data.FeetToRoot)
		local current = data.RootCFrame
		local frame
		if data.Snap or not current then
			frame = target
			data.Snap = false
		else
			frame = current:Lerp(target, math.clamp(passed / SMOOTHNESS, 0, 1))
		end
		if
			not current
			or (frame.Position - current.Position).Magnitude > DISPLACEMENT
			or frame.LookVector:Dot(current.LookVector) < 0.99999
		then
			data.RootCFrame = frame
			moves += 1
			MoveGhosts[moves] = ghost
			MoveFrames[moves] = frame
		end

		local moving = data.MovementState == "Moving"
		local state = if moving then (if data.WalkSpeed > RUN_SPEED then "Run" else "Walk") else "Idle"
		local speed = if moving then math.max(0.1, data.WalkSpeed / data.AnimSpeedRef) else 1
		local last = data.LastAnimSpeed
		if state ~= data.CurrentAnimName or (moving and last and math.abs(speed - last) > last * 0.05) then
			data.PendingAnimName = state
			data.PendingAnimSpeed = speed
			if not data.AnimQueued then
				data.AnimQueued = true
				table.insert(AnimQueue, ghost)
			end
		end
	end
	return moves, skips
end

-- ============================================================
-- SERIAL APPLY
-- ============================================================
local function stopEmote(data)
	if data.EmoteTrack then
		data.EmoteTrack:Stop(0.2)
		data.EmoteTrack = nil
	end
end

local function stopAnimation(data)
	if data.CurrentTrack then
		data.CurrentTrack:Stop(0.1)
	end
	data.CurrentTrack = nil
	data.CurrentAnimName = nil
	data.LastAnimSpeed = nil
	stopEmote(data)
end

-- The ghost's emote (Emote + EmoteSeq). Both attributes may change in one frame and each change fires
-- (deferred, after both are set), so the pair is compared and only a new pair acts.
local function emoteKeyOf(ghost: Instance): string
	return `{tostring(ghost:GetAttribute("Emote"))}#{tostring(ghost:GetAttribute("EmoteSeq"))}`
end

local function applyEmote(ghost, data)
	local key = emoteKeyOf(ghost)
	if key == data.EmoteKey then
		return
	end
	data.EmoteKey = key
	stopEmote(data)
	local id = ghost:GetAttribute("Emote")
	if type(id) ~= "string" or id == "" or data.IsDead or data.Rig.Parent ~= RigsFolder or not data.Animator then
		return
	end
	local track = data.EmoteTracks[id]
	if not track then
		local animation = Instance.new("Animation")
		animation.Name = "Emote"
		animation.AnimationId = id
		local ok, loaded = pcall(function()
			return data.Animator:LoadAnimation(animation)
		end)
		if not ok or not loaded then
			return
		end
		track = loaded
		track.Looped = false
		-- Over the base animation (an emote authored at Core or Idle would lose to the idle loop).
		if track.Priority == Enum.AnimationPriority.Core or track.Priority == Enum.AnimationPriority.Idle then
			track.Priority = Enum.AnimationPriority.Action
		end
		data.EmoteTracks[id] = track
	end
	track:Play(0.15)
	data.EmoteTrack = track
end

local function playAnimation(data, state: string, speed: number)
	if data.CurrentAnimName ~= state then
		if data.CurrentTrack then
			data.CurrentTrack:Stop(0.2)
		end
		local track = data.Tracks[state] or (state == "Run" and data.Tracks.Walk) or nil
		if track then
			track:Play(0.2, 1, speed)
		end
		data.CurrentTrack = track
		data.CurrentAnimName = state
		data.LastAnimSpeed = speed
	elseif data.CurrentTrack and speed ~= data.LastAnimSpeed then
		data.CurrentTrack:AdjustSpeed(speed)
		data.LastAnimSpeed = speed
	end
end

local function applySync(moves: number)
	-- 1. Culled rigs go to staging (animations stop), shown rigs come back.
	for _, ghost in ipairs(ParentList) do
		ParentQueued[ghost] = nil
		local data = ActiveRigs[ghost]
		local rig = data and data.Rig
		if rig and not data.IsDead and data.TargetParent and rig.Parent ~= data.TargetParent then
			rig.Parent = data.TargetParent
			if data.TargetParent == StagingFolder then
				stopAnimation(data)
			end
		end
	end
	table.clear(ParentList)

	-- 2. Every due rig moves: roots in one BulkMoveTo, fully anchored ("Pivot") rigs by PivotTo.
	local bulk = 0
	for i = 1, moves do
		local ghost, frame = MoveGhosts[i], MoveFrames[i]
		MoveGhosts[i], MoveFrames[i] = nil, nil
		local data = ActiveRigs[ghost]
		if not data or data.IsDead or data.Rig.Parent ~= RigsFolder then
			continue
		end
		if data.Root then
			if BULK_MOVE then
				bulk += 1
				BulkParts[bulk] = data.Root
				BulkFrames[bulk] = frame
			else
				data.Root.CFrame = frame
			end
		else
			data.Rig:PivotTo(frame * data.PivotFromRoot)
		end
	end
	if bulk > 0 then
		for j = #BulkParts, bulk + 1, -1 do
			BulkParts[j], BulkFrames[j] = nil, nil
		end
		Workspace:BulkMoveTo(BulkParts, BulkFrames, Enum.BulkMoveMode.FireCFrameChanged)
	end

	-- 3. Animations.
	for _, ghost in ipairs(AnimQueue) do
		local data = ActiveRigs[ghost]
		if data then
			data.AnimQueued = false
			if data.PendingAnimName and not data.IsDead and data.Rig.Parent == RigsFolder then
				playAnimation(data, data.PendingAnimName, data.PendingAnimSpeed)
			end
			data.PendingAnimName = nil
		end
	end
	table.clear(AnimQueue)
	return bulk
end

-- ============================================================
-- MAIN LOOP
-- ============================================================
RunService.RenderStepped:ConnectParallel(function(dt)
	debug.profilebegin("AIRenderWorker_Parallel")
	local stepStart = os.clock()
	FrameCounter += 1
	local camera = Workspace.CurrentCamera
	local camFrame = if camera then camera.CFrame else CFrame.identity
	local camPos, camLook = camFrame.Position, camFrame.LookVector
	local q = QualityMultiplier
	local mult = CULL_RANGE_MULT * q

	local t = os.clock()
	updateGroupCulling(camPos, mult)
	local groupTime = os.clock() - t

	t = os.clock()
	local batchChecks = updateBatchCulling(camPos, mult)
	local batchTime = os.clock() - t

	processPendingUncull()

	t = os.clock()
	local moves, skips = updateVisible(dt, camPos, camLook, q)
	local visibleTime = os.clock() - t
	local parallelTime = os.clock() - stepStart
	debug.profileend()

	task.synchronize()
	debug.profilebegin("AIRenderWorker_Sync")
	local syncStart = os.clock()
	applySync(moves)
	local syncTime = os.clock() - syncStart
	debug.profileend()

	WorkerStats.TotalRigs = TotalRigs
	WorkerStats.Shown = #VisibleRigs
	WorkerStats.ActiveGroups = #GroupOrder
	WorkerStats.GroupTime = groupTime
	WorkerStats.BatchTime = batchTime
	WorkerStats.BatchChecks = batchChecks
	WorkerStats.VisibleUpdateTime = visibleTime
	WorkerStats.VisibleUpdateChecks = #VisibleRigs
	WorkerStats.SyncTime = syncTime
	WorkerStats.StepTime = parallelTime + syncTime
	WorkerStats.Moves = moves
	WorkerStats.BackfaceSkips = skips
	WorkerStats.PendingUncullCount = PendingCount
	WorkerStats.Tier60 = Tiers[1]
	WorkerStats.Tier30 = Tiers[2]
	WorkerStats.Tier15 = Tiers[3]
	WorkerStats.TierMin = Tiers[4]
end)

-- ============================================================
-- DEATH
-- ============================================================
local cleanupRigForGhost -- defined below; HandleDeath calls it after the fade

local function HandleDeath(ghost, data)
	if data.IsDead then
		return
	end
	data.IsDead = true
	stopAnimation(data)

	local rig = data.Rig
	local fadeTime = 1.8
	local tweenInfo = TweenInfo.new(fadeTime, Enum.EasingStyle.Quart, Enum.EasingDirection.Out)
	-- Marks a deliberate death fade, so AIEngineController's orphan reaper leaves the corpse to Debris.
	rig:SetAttribute("Dying", true)
	for _, desc in ipairs(rig:GetDescendants()) do
		if desc:IsA("BasePart") or desc:IsA("Decal") or desc:IsA("Texture") then
			TweenService:Create(desc, tweenInfo, { Transparency = 1 }):Play()
		end
	end
	for _, childName in ipairs({ "NameTag", "Name" }) do
		local gui = rig:FindFirstChild(childName, true)
		local label = gui and gui:FindFirstChildWhichIsA("TextLabel", true)
		if label then
			TweenService:Create(label, tweenInfo, { TextTransparency = 1, TextStrokeTransparency = 1 }):Play()
		end
	end
	-- Debris is engine-owned, so the corpse goes even if this Actor is drained and destroyed first (its
	-- task.delay below would die with it). Destroying an already cleaned-up rig is a no-op.
	Debris:AddItem(rig, fadeTime + 0.2)

	task.delay(fadeTime + 0.1, function()
		local d = ActiveRigs[ghost]
		if d then
			d.IsDead = false
		end
		cleanupRigForGhost(ghost)
	end)
end

-- ============================================================
-- MOUNT
-- ============================================================
local MountWaiters: { [Instance]: thread } = {}

-- AIEngineController replies once its hooks have run for this rig.
Actor:BindToMessage(Names.RigMountedMessage, function(rig)
	local thread = MountWaiters[rig]
	if thread then
		MountWaiters[rig] = nil
		task.spawn(thread, true)
	end
end)

-- Hand the staged rig to the main VM's mount hooks and wait for them (true), or give up after
-- RigMountTimeout (false).
local function runMountHooks(rig: Model, ghost: BasePart): boolean
	if not MountEvent or MOUNT_TIMEOUT <= 0 then
		return false
	end
	local thread = coroutine.running()
	MountWaiters[rig] = thread
	task.delay(MOUNT_TIMEOUT, function()
		if MountWaiters[rig] == thread then
			MountWaiters[rig] = nil
			warn(
				`[RenderWorker] rig mount hooks took over {MOUNT_TIMEOUT} s (RigMountTimeout) for {ghost:GetAttribute("Type")}/{ghost:GetAttribute("ModelName")}; mounting it as it is`
			)
			task.spawn(thread, false)
		end
	end)
	MountEvent:Fire(rig, ghost, Actor)
	return coroutine.yield()
end

function cleanupRigForGhost(ghost)
	local data = ActiveRigs[ghost]
	if not data then
		return
	end
	-- A rig mid death-fade is torn down by HandleDeath's timer (which clears IsDead first).
	if data.IsDead then
		return
	end
	if data.GroupId ~= nil then
		unregisterFromGroup(ghost, data)
	else
		removeFromBatch(ghost)
	end
	ActiveRigs[ghost] = nil
	TotalRigs -= 1
	data.Maid:CleanUp()
end

local function bindGhostSignals(ghost: BasePart, maid: any)
	local function on(attribute: string, fn: (any) -> ())
		maid:Track(ghost:GetAttributeChangedSignal(attribute):Connect(function()
			local data = ActiveRigs[ghost]
			if data then
				fn(data)
			end
		end))
	end
	on("Culled", function(data)
		data.HiddenByCulled = ghost:GetAttribute("Culled") == true
		if shouldShow(data) then
			addToVisible(ghost)
		else
			removeFromVisible(ghost)
		end
	end)
	on("RenderNPC", function(data)
		data.RenderNPC = ghost:GetAttribute("RenderNPC")
		if shouldShow(data) then
			addToVisible(ghost)
		else
			removeFromVisible(ghost)
		end
	end)
	on("CullGroupId", function(data)
		local groupId = ghost:GetAttribute("CullGroupId")
		if groupId ~= data.GroupId then
			setGroup(ghost, data, groupId)
		end
	end)
	on("WalkSpeed", function(data)
		local speed = ghost:GetAttribute("WalkSpeed")
		data.WalkSpeed = if type(speed) == "number" then speed else 16
	end)
	on("AnimSpeedRef", function(data)
		data.AnimSpeedRef = animSpeedRefOf(ghost)
	end)
	on("Emote", function(data)
		applyEmote(ghost, data)
	end)
	on("EmoteSeq", function(data)
		applyEmote(ghost, data)
	end)
	on("MovementState", function(data)
		data.MovementState = ghost:GetAttribute("MovementState") or "Idle"
	end)
	on("HipHeight", function(data)
		local hip = ghost:GetAttribute("HipHeight")
		data.Hip = if type(hip) == "number" then hip else data.FeetToRoot
	end)
end

local WarnedMissing: { [string]: boolean } = {}

local function MountRig(ghost: BasePart)
	if ActiveRigs[ghost] or Preparing[ghost] then
		return
	end
	local source = RigMount.FindSource(ghost)
	if not source then
		local key = `{ghost:GetAttribute("Type")}/{ghost:GetAttribute("ModelName")}`
		if not WarnedMissing[key] then
			WarnedMissing[key] = true
			warn(`[RenderWorker] no rig at GameStorage.AIRigs.{key}`)
		end
		return
	end
	Preparing[ghost] = true

	task.spawn(function()
		local maid = Maid.New()
		local ok, err = pcall(function()
			local rig = RigMount.Prepare(source, ghost, StagingFolder, maid)
			runMountHooks(rig, ghost)
			if not ghost.Parent or not ghost:HasTag(WORKER_NAME) then
				maid:CleanUp() -- the ghost went (or moved to another worker) while the hooks ran
				return
			end
			local mounted = RigMount.Finish(rig, ghost)

			local hip = ghost:GetAttribute("HipHeight")
			local cullDistance = ghost:GetAttribute("CullDistance")
			local walkSpeed = ghost:GetAttribute("WalkSpeed")
			local data = {
				Rig = rig,
				Root = mounted.Root,
				PivotFromRoot = mounted.PivotFromRoot,
				FeetToRoot = mounted.FeetToRoot,
				-- Without HipHeight the ghost's centre is taken as the root's.
				Hip = if type(hip) == "number" then hip else mounted.FeetToRoot,
				RootCFrame = nil,
				Tracks = mounted.Tracks,
				Animator = mounted.Animator,
				EmoteTracks = {}, -- animation id -> loaded track
				EmoteTrack = nil,
				EmoteKey = emoteKeyOf(ghost), -- an emote already set at mount is not played late
				AnimSpeedRef = animSpeedRefOf(ghost),
				CurrentTrack = nil,
				CurrentAnimName = nil, -- nil, so the first update starts Idle (3.5 began "Idle" and never played it)
				LastAnimSpeed = nil,
				PendingAnimName = nil,
				PendingAnimSpeed = 1,
				AnimQueued = false,
				GroupId = ghost:GetAttribute("CullGroupId"), -- 3.5 read SGC_ID, which nothing sets
				CullDistance = if type(cullDistance) == "number" then cullDistance else DEFAULT_CULL_DISTANCE,
				IsCulled = false,
				HiddenByCulled = ghost:GetAttribute("Culled") == true,
				RenderNPC = ghost:GetAttribute("RenderNPC"),
				NoCulling = ghost:GetAttribute("NoCulling") == true,
				LastSqDist = 0,
				LastCullFrame = -math.huge,
				WalkSpeed = if type(walkSpeed) == "number" then walkSpeed else 16,
				MovementState = ghost:GetAttribute("MovementState") or "Idle",
				TimeSinceLastUpdate = math.huge,
				Snap = true,
				TargetParent = StagingFolder,
				Maid = maid,
				IsDead = false,
			}

			-- Start culled if it is out of range, so a far rig never flashes in.
			local camera = Workspace.CurrentCamera
			if camera then
				local d = ghost.Position - camera.CFrame.Position
				local cull = data.CullDistance * CULL_RANGE_MULT * QualityMultiplier
				data.LastSqDist = d:Dot(d)
				data.IsCulled = not data.NoCulling and data.LastSqDist > cull * cull
			end

			ActiveRigs[ghost] = data
			TotalRigs += 1
			if data.GroupId ~= nil then
				registerToGroup(data.GroupId, ghost, data)
			else
				addToBatch(ghost)
			end
			bindGhostSignals(ghost, maid)
			if ghost:HasTag(AIEngine.Tags.Dying) then
				HandleDeath(ghost, data)
			end
		end)
		Preparing[ghost] = nil
		if not ok then
			if ActiveRigs[ghost] then
				cleanupRigForGhost(ghost)
			else
				maid:CleanUp()
			end
			warn("[RenderWorker] mounting a rig failed: " .. tostring(err))
		end
	end)
end

-- ============================================================
-- LIFECYCLE
-- ============================================================
CollectionService:GetInstanceAddedSignal(WORKER_NAME):Connect(function(ghost)
	if ghost:GetAttribute("IsHybrid") then
		MountRig(ghost)
	end
end)

CollectionService:GetInstanceRemovedSignal(WORKER_NAME):Connect(function(ghost)
	cleanupRigForGhost(ghost)
end)

CollectionService:GetInstanceAddedSignal(AIEngine.Tags.Dying):Connect(function(ghost)
	local data = ActiveRigs[ghost]
	if data then
		HandleDeath(ghost, data)
	end
end)

for _, ghost in ipairs(CollectionService:GetTagged(WORKER_NAME)) do
	if ghost:GetAttribute("IsHybrid") then
		MountRig(ghost)
	end
end
