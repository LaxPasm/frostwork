--!strict
--[[
	HybridRig - the engine's base server behaviour (was Packages.Behavior.Rig in 3.5).

	Spawns an anchored, non-colliding ghost Part (args.Hybrid ~= false) or a Humanoid clone, and moves a
	ghost with AgentMover toward its goal. Where the goal comes from, in order:
	  1. combat (only with AIEngineConfig.CombatEnabled, 4.1.0): while the agent has a combat target, its combat
	     trait owns the goal (CombatConfig, keyed by Type);
	  2. an explicit goal: args.Goal at spawn, or AIEngineService:MoveAgentTo(agent, position) later;
	  3. wandering: args.Wander = { Radius, Center?, PauseMin?, PauseMax? } at spawn, or
	     AIEngineService:SetWander(agent, options) later; it picks random ground points inside the circle
	     and pauses between them;
	  4. nothing: the agent stands still.
	A goal the mover could not reach is retried every RETRY_SECONDS; a wander point it cannot reach in
	time is dropped for a new one.

	Spawn args (all optional): Behavior (the module the workers run; default this one), Type (the
	GameStorage.AIRigs folder clients clone from, and the CombatConfig key; default the rig's folder),
	Hybrid, RigScale, Culled, CullGroupId, Health, WalkSpeed, Stance ("Aggressive" | "Defensive" |
	"Passive"; Passive never scans for targets), Goal, Wander.

	Other behaviours can wrap this one: call HybridRig:Spawn(...) and set your own attributes (Class =
	args.Behavior makes the workers run YOUR module for that agent).

	The data each agent keeps in SharedTable AIEngine/Agents[agent.Name] (Templates.luau) is readable in
	the parallel phase; Orders holds the goal and the wander state.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ST_Registry = game:GetService("SharedTableRegistry")
local CollectionService = game:GetService("CollectionService")
local Workspace = game:GetService("Workspace")

local AIEngine = require(ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("Packages"):WaitForChild("AIEngine"))
local Tags = AIEngine.Tags
local Keys = AIEngine.Keys
local ServerPackage = AIEngine.GetServerPackage()
local FrostworkPackages = AIEngine.Packages
local Movement = AIEngine.Package:WaitForChild("Movement")

local BehaviorKit = require(script.Parent:WaitForChild("BehaviorKit"))
local AIWorkerPool = require(ServerPackage:WaitForChild("AIWorkerPool"))
local TemplateModule = require(script:WaitForChild("Templates"))
-- Combat is an optional module (AIEngineConfig.CombatEnabled, 4.1.0): off, it is never required and agents never fight.
local CombatTraitResolver: any = if AIEngine.Config:Get("CombatEnabled") == true
	then require(ServerPackage:WaitForChild("Combat"):WaitForChild("CombatTraitResolver"))
	else nil
local SpatialHash = require(Movement:WaitForChild("SpatialHash"))
local ShortUUID = require(FrostworkPackages:WaitForChild("ShortUUID"))
local AgentMover = require(Movement:WaitForChild("AgentMover"))
local PathingLibrary = require(script:WaitForChild("PathLibrary"))

local Behavior = {}

-- Set to a ghost Name (e.g. "48213") to print that agent's movement decisions.
local DEBUG_NPC_NAME: string? = nil

-- // Constants (placeholders) ----------------------------------------------------
local ARRIVE_THRESHOLD = 2 -- studs (horizontal) that count as "at the goal"
local GOAL_CHANGE_STUDS = 0.5 -- a goal that moved less than this is not re-sent to the mover
local RETRY_SECONDS = 2 -- an idle mover that is not at its goal is sent there again after this
local WANDER_PAUSE_MIN = 1
local WANDER_PAUSE_MAX = 4
local WANDER_TIME_SLACK = 4 -- seconds added to a wander leg's expected walk time before it is dropped

-- // Raycast params (exclude the agent ghosts so they never hit each other) -------
local GroundcastParams = RaycastParams.new()
GroundcastParams.FilterType = Enum.RaycastFilterType.Exclude
GroundcastParams.RespectCanCollide = true
task.defer(function()
	local aiWs = AIEngine.WaitAgentsFolder(30)
	if aiWs then
		GroundcastParams.FilterDescendantsInstances = { aiWs }
	end
end)

-- Per-VM random stream (an Actor runs its parallel work on one thread, so this is never shared).
local Rng = Random.new()

-- // Helpers ------------------------------------------------------------------
local function horizontalDistance(a: Vector3, b: Vector3): number
	local d = a - b
	return Vector3.new(d.X, 0, d.Z).Magnitude
end

-- Raycasts are parallel-safe (WorldRoot.Raycast permits CallParallel).
local function getGroundYAt(pos: Vector3): number
	local origin = Vector3.new(pos.X, pos.Y + 50, pos.Z)
	local result = Workspace:Raycast(origin, Vector3.new(0, -200, 0), GroundcastParams)
	return result and result.Position.Y or pos.Y
end

local function grounded(pos: Vector3): Vector3
	return Vector3.new(pos.X, getGroundYAt(pos), pos.Z)
end

local function agentPosition(NPC: Instance): Vector3
	if NPC:IsA("Model") then
		return NPC:GetPivot().Position
	end
	return (NPC :: BasePart).Position
end

local function computeRigBoundsAndHipHeight(model: Model): (Vector3, number)
	local bounds = Vector3.new(2, 5, 2)
	local hipHeight = 2
	local ok, extSize = pcall(function() return model:GetExtentsSize() end)
	if ok and extSize.Magnitude > 0 then
		bounds = extSize
	end
	local hrp = model:FindFirstChild("HumanoidRootPart") or model.PrimaryPart
	if hrp and hrp:IsA("BasePart") then
		local minY = math.huge
		for _, desc in ipairs(model:GetDescendants()) do
			if desc:IsA("BasePart") then
				minY = math.min(minY, desc.Position.Y - desc.Size.Y / 2)
			end
		end
		if minY ~= math.huge then
			hipHeight = math.max(0.1, hrp.Position.Y - minY)
		end
	end
	return bounds, hipHeight
end

-- SharedTable values must themselves be SharedTables (plain Lua tables are rejected).
local function toShared(t: { [any]: any }): SharedTable
	local st = SharedTable.new()
	for k, v in pairs(t) do
		st[k] = if type(v) == "table" then toShared(v) else v
	end
	return st
end

-- Validated wander settings, or nil to stop wandering.
local function readWander(options: any, fallbackCenter: Vector3): { [string]: any }?
	if type(options) ~= "table" then
		return nil
	end
	local radius = options.Radius
	if type(radius) ~= "number" or radius ~= radius or radius <= 0 then
		warn("[HybridRig] Wander needs a positive Radius; ignored")
		return nil
	end
	local center = if typeof(options.Center) == "Vector3" then options.Center else fallbackCenter
	local pauseMin = if type(options.PauseMin) == "number" then math.max(0, options.PauseMin) else WANDER_PAUSE_MIN
	local pauseMax = if type(options.PauseMax) == "number" then math.max(pauseMin, options.PauseMax) else math.max(pauseMin, WANDER_PAUSE_MAX)
	return { Center = grounded(center), Radius = radius, PauseMin = pauseMin, PauseMax = pauseMax }
end

-- Per-agent tracking of the last goal fed to AgentMover (per worker VM; a handoff wipes it).
local LastSentGoal: { [Instance]: Vector3 } = setmetatable({}, { __mode = "k" }) :: any
local LastSentAt: { [Instance]: number } = setmetatable({}, { __mode = "k" }) :: any

-- // Spawn / Despawn / Stasis -------------------------------------------------
function Behavior:Spawn(Character: Model, Position: Vector3, TruePosition: boolean, Args: { [string]: any }?, _npcMaid: any)
	if not Character or not Position then return nil end

	local bounds, geoHipHeight = computeRigBoundsAndHipHeight(Character)
	local IsHybrid = Args == nil or Args.Hybrid ~= false
	local Clone

	if IsHybrid then
		local rigScale = Args and Args.RigScale or 1
		local scaledBounds = bounds * rigScale
		local scaledHipHeight = geoHipHeight * rigScale

		Clone = Instance.new("Part")
		Clone.Size = scaledBounds
		Clone.Transparency = 1
		Clone.CanCollide = false
		Clone.Anchored = true
		Clone.Massless = true
		Clone.CollisionGroup = AIEngine.CollisionGroups.Agent
		Clone:SetAttribute("IsHybrid", true)
		Clone:SetAttribute("Health", 150)
		Clone:SetAttribute("WalkSpeed", 16)
		Clone:SetAttribute("State", "Idle")
		Clone:SetAttribute("RigScale", rigScale)
		Clone:SetAttribute("HipHeight", scaledHipHeight)
		Clone:SetAttribute("Culled", Args and Args.Culled)
		Clone:SetAttribute("CullGroupId", Args and Args.CullGroupId or nil)
	else
		Clone = Character:Clone()
		local Humanoid = Clone:FindFirstChildOfClass("Humanoid")
		if not Humanoid then
			Clone:Destroy()
			return nil
		end
		for _, desc in ipairs(Clone:GetDescendants()) do
			if desc:IsA("BasePart") then
				desc.CollisionGroup = AIEngine.CollisionGroups.Agent
			end
		end
	end

	local Serial = BehaviorKit:GenerateSerial()
	local UUID = ShortUUID.GetUUID(Clone)
	local NewTemplate = TemplateModule:NewStatTemplate()

	-- Orders: an explicit goal, or wandering around the spawn point.
	local groundSpawn = grounded(Position)
	if Args and typeof(Args.Goal) == "Vector3" then
		NewTemplate.Orders.Goal = grounded(Args.Goal)
	elseif Args and Args.Wander then
		local wander = readWander(Args.Wander, groundSpawn)
		if wander then
			NewTemplate.Orders.Wander = wander
		end
	end
	ST_Registry:GetSharedTable(Keys.Agents)[Serial] = toShared(NewTemplate)

	-- Type picks the client rig folder (GameStorage.AIRigs.<Type>) and the CombatConfig row; ModelName
	-- picks the rig inside it; Class picks the behaviour every worker runs for this agent.
	Clone:SetAttribute("Type", (Args and Args.Type) or (Character.Parent and Character.Parent.Name) or "Default")
	Clone:SetAttribute("ModelName", Character.Name)
	Clone:SetAttribute("Class", (Args and Args.Behavior) or "HybridRig")
	Clone:SetAttribute("Stance", (Args and Args.Stance) or "Aggressive")
	Clone:SetAttribute("UUID", UUID)
	Clone:SetAttribute("WalkSpeed", NewTemplate.Stats.WalkSpeed)
	-- Per-agent overrides (the mover and health read these attributes live).
	if Args then
		if Args.Health then
			Clone:SetAttribute("Health", Args.Health)
			Clone:SetAttribute("MaxHealth", Args.Health)
		end
		if Args.WalkSpeed then
			Clone:SetAttribute("WalkSpeed", Args.WalkSpeed)
		end
	end

	Clone.Name = Serial
	-- Stream each Model agent as a single unit. Under StreamingEnabled, mass-spawned server-owned
	-- moving Models left on Default streaming mode desync the streaming replicator ("Deserialized LOD
	-- Level Out Of Bounds") because descendants stream piecemeal while workers CFrame the model.
	if Clone:IsA("Model") then
		Clone.ModelStreamingMode = Enum.ModelStreamingMode.Atomic
	end
	Clone.Parent = AIEngine.GetAgentsFolder()

	-- Position must be set before tagging so SpatialHash:AddEntity gets a valid position when the
	-- CollectionService signal fires. Tags come last for this reason.
	if Clone:IsA("Model") then
		Clone:MoveTo(Position)
		if Clone.PrimaryPart and not Clone.PrimaryPart.Anchored then
			Clone.PrimaryPart:SetNetworkOwner(nil)
		end
	elseif Clone:IsA("BasePart") then
		local hipHeight = Clone:GetAttribute("HipHeight") or 2
		Clone.Position = groundSpawn + Vector3.new(0, hipHeight, 0)
	end

	-- AIAgent = worker pool; AITargetable = SpatialHash (combat targets). Add AITargetable last so
	-- the signal fires after the position is valid and the UUID tag is already on Clone.
	Clone:AddTag(UUID)
	Clone:AddTag(Tags.Agent)
	Clone:AddTag(Tags.Targetable)
	-- Register directly; don't rely on the CollectionService signal, which may be deferred or fire in a
	-- different module copy (worker VM vs main VM).
	SpatialHash:AddEntity(Clone)

	AIWorkerPool:AssignWorker(Clone)
	return Clone
end

function Behavior:Despawn(Character: Instance)
	if Character and not Character:HasTag(Tags.Despawning) then
		Character:AddTag(Tags.Despawning)
		-- Drop the agent's data row (3.5 left one behind for every agent ever spawned).
		local data = ST_Registry:GetSharedTable(Keys.Agents)
		if data and data[Character.Name] then
			data[Character.Name] = nil
		end
		Character:Destroy()
	end
end

function Behavior:StasisAI(NPC: Instance, Active: boolean, _HardStasis: boolean?)
	if not NPC then return end
	local root = if NPC:IsA("Model") then NPC.PrimaryPart else (NPC:IsA("BasePart") and NPC or nil)
	if Active then
		NPC:AddTag(Tags.Stasis)
		if root then root.Anchored = true end
	else
		NPC:RemoveTag(Tags.Stasis)
		-- A hybrid ghost IS its root and must stay anchored: 3.5 unanchored it here, and the
		-- non-colliding ghost fell out of the world. Only a Humanoid agent's root is released.
		if root and not NPC:GetAttribute("IsHybrid") then root.Anchored = false end
	end
end

function Behavior:WipePathfindingData(NPC: Instance, isHandoff: boolean?)
	local follower = PathingLibrary[NPC]
	if follower then
		if isHandoff then
			follower:HandoffTeardown()
		else
			follower:Destroy()
		end
		PathingLibrary[NPC] = nil
	end
	LastSentGoal[NPC] = nil
	LastSentAt[NPC] = nil
end

-- // Orders (main VM; AIEngineService calls these) -----------------------------

-- Walk to `position` (ground point) and stay there; nil clears the goal and stops the agent.
-- Clears wandering. Returns false if the agent has no data row (not spawned by this behaviour).
function Behavior:SetGoal(NPC: Instance, position: Vector3?): boolean
	local data = ST_Registry:GetSharedTable(Keys.Agents)
	if not (data and data[NPC.Name]) then
		return false
	end
	local goal = if typeof(position) == "Vector3" then grounded(position) else nil
	SharedTable.update(data, NPC.Name, function(cv: any)
		cv.Orders.Goal = goal
		cv.Orders.Wander = nil
		return cv
	end)
	return true
end

-- Wander inside { Radius, Center?, PauseMin?, PauseMax? } (Center defaults to where the agent is);
-- nil stops wandering. Clears an explicit goal.
function Behavior:SetWander(NPC: Instance, options: { [string]: any }?): boolean
	local data = ST_Registry:GetSharedTable(Keys.Agents)
	if not (data and data[NPC.Name]) then
		return false
	end
	local wander = if options then readWander(options, agentPosition(NPC)) else nil
	SharedTable.update(data, NPC.Name, function(cv: any)
		cv.Orders.Goal = nil
		cv.Orders.Wander = if wander then toShared(wander) else nil
		return cv
	end)
	return true
end

-- // Async update (parallel-safe) ---------------------------------------------

-- Picks this tick's non-combat goal from the orders (parallel phase; may raycast).
local function orderGoal(orders: any, npcPos: Vector3, walkSpeed: number): Vector3?
	if orders.Goal then
		return orders.Goal
	end
	local wander = orders.Wander
	if not wander then
		return nil
	end

	local now = time()
	local leg = wander.Leg
	if leg then
		local arrived = horizontalDistance(npcPos, leg) <= ARRIVE_THRESHOLD
		if arrived or now > (wander.GiveUpAt or math.huge) then
			wander.Leg = nil
			wander.NextAt = now + Rng:NextNumber(wander.PauseMin, wander.PauseMax)
			return nil
		end
		return leg
	end

	if now < (wander.NextAt or 0) then
		return nil
	end
	local angle = Rng:NextNumber(0, math.pi * 2)
	local r = wander.Radius * math.sqrt(Rng:NextNumber())
	local center: Vector3 = wander.Center
	local point = grounded(center + Vector3.new(math.cos(angle) * r, 0, math.sin(angle) * r))
	wander.Leg = point
	wander.GiveUpAt = now + horizontalDistance(npcPos, point) / math.max(walkSpeed, 1) * 2 + WANDER_TIME_SLACK
	return point
end

function Behavior:UpdateAsync(NPC: Instance, dt: number)
	if not NPC then return end
	debug.profilebegin("HybridRig_UpdateAsync")

	local Data = ST_Registry:GetSharedTable(Keys.Agents)
	local NPC_Data = Data and Data[NPC.Name]
	if not NPC_Data then debug.profileend() return end

	if NPC:HasTag(Tags.Stasis) or NPC:HasTag(Tags.Dying) or NPC:HasTag(Tags.Despawning) then
		debug.profileend()
		return
	end

	local combatTargetUUID = NPC:GetAttribute("CombatTargetUUID")

	-- Check if combat target is dead (stage clear for UpdateSync)
	local targetDead = false
	if combatTargetUUID then
		if #CollectionService:GetTagged(combatTargetUUID) == 0 then
			targetDead = true
			combatTargetUUID = nil
		end
	end

	local pendingState = if combatTargetUUID then "Combat" else "Idle"
	local npcPos = agentPosition(NPC)
	local walkSpeed = NPC:GetAttribute("WalkSpeed") or 16

	SharedTable.update(Data, NPC.Name, function(CurrentValue)
		-- While a combat target is active the combat trait owns GoalPosition; the orders take over
		-- again the tick after combat ends.
		if not combatTargetUUID then
			CurrentValue.Targetting.GoalPosition = if CurrentValue.Orders then orderGoal(CurrentValue.Orders, npcPos, walkSpeed) else nil
		end

		if targetDead then
			CurrentValue.PendingCombatTargetClear = true
		end
		CurrentValue.PendingState = pendingState

		-- Combat scanning runs regardless of orders. Keyed by Type (e.g. "Guards"), not Class.
		local combatClass = NPC:GetAttribute("Type")
		if CombatTraitResolver and combatClass then
			CombatTraitResolver.EvaluateAsync(NPC, CurrentValue, combatClass)
		end

		return CurrentValue
	end)

	debug.profileend()
end

-- // Sync update (serial) --------------------------------------------------------
function Behavior:UpdateSync(NPC: Instance, dt: number)
	if not NPC then return end
	debug.profilebegin("HybridRig_UpdateSync")

	local Data = ST_Registry:GetSharedTable(Keys.Agents)
	local NPC_Data = Data and Data[NPC.Name]
	if not NPC_Data then debug.profileend() return end

	if NPC:HasTag(Tags.Stasis) or NPC:HasTag(Tags.Dying) or NPC:HasTag(Tags.Despawning) then
		debug.profileend()
		return
	end

	-- Apply staged async changes
	if NPC_Data.PendingCombatTarget then
		NPC:SetAttribute("CombatTargetUUID", NPC_Data.PendingCombatTarget)
		NPC_Data.PendingCombatTarget = nil
	end
	if NPC_Data.PendingCombatTargetClear then
		if Workspace:GetAttribute("AI_Combat_Debug") == true then
			print(string.format("[CombatDBG] %s (%s) DISENGAGE %s reason=TargetTagGone",
				NPC.Name, tostring(NPC:GetAttribute("Type")), tostring(NPC:GetAttribute("CombatTargetUUID"))))
		end
		NPC:SetAttribute("CombatTargetUUID", nil)
		NPC_Data.PendingCombatTargetClear = nil
	end
	if NPC_Data.PendingState then
		NPC:SetAttribute("State", NPC_Data.PendingState)
		NPC_Data.PendingState = nil
	end

	-- Keyed by Type to match EvaluateAsync; Class is dispatch-only.
	local combatClass = NPC:GetAttribute("Type")
	if CombatTraitResolver and combatClass then
		CombatTraitResolver.ResolveSync(NPC, NPC_Data, NPC.Name, Data, combatClass)
		NPC_Data = Data[NPC.Name]
		if not NPC_Data then debug.profileend() return end
	end

	-- AgentMover movement ------------------------------------------------------
	local npcPos = agentPosition(NPC)

	-- Get or create the mover (AgentMover's per-VM registry prevents duplicates)
	local follower = PathingLibrary[NPC]
	if not follower and NPC:IsA("BasePart") then
		follower = AgentMover.new(NPC)
		PathingLibrary[NPC] = follower
	end
	if follower then
		follower:Update(dt)
	end

	local targetPos = NPC_Data.Targetting and NPC_Data.Targetting.GoalPosition
	if NPC:GetAttribute("CombatTargetUUID") and targetPos then
		-- Trait goals carry a world Y (the target's pivot): convert to ground so AgentMover can add
		-- HipHeight without double-offsetting upward. A nil trait goal means "hold" (in range).
		targetPos = grounded(targetPos)
	end

	if targetPos and follower then
		local now = os.clock()
		local lastGoal = LastSentGoal[NPC]
		local moved = not lastGoal or horizontalDistance(targetPos, lastGoal) > GOAL_CHANGE_STUDS
		-- An idle mover short of its goal (its path failed, or it was stopped) tries again.
		local stalled = not follower.IsMoving
			and not follower.IsComputing
			and horizontalDistance(npcPos, targetPos) > ARRIVE_THRESHOLD
			and now - (LastSentAt[NPC] or 0) > RETRY_SECONDS
		if moved or stalled then
			if DEBUG_NPC_NAME == NPC.Name then
				print(string.format("[HybridRig] %s MoveTo (%.1f, %.1f, %.1f) moved=%s stalled=%s",
					NPC.Name, targetPos.X, targetPos.Y, targetPos.Z, tostring(moved), tostring(stalled)))
			end
			follower:MoveTo(targetPos)
			LastSentGoal[NPC] = targetPos
			LastSentAt[NPC] = now
		end
	else
		-- No goal: stop if still moving or computing.
		if follower and (follower.IsMoving or follower.IsComputing) then
			follower:Stop()
		end
		LastSentGoal[NPC] = nil
		LastSentAt[NPC] = nil
	end

	debug.profileend()
end

return Behavior
