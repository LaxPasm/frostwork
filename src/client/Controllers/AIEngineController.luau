--!strict
--[[
	AIEngineController - the AI Engine's client half (built-in, optional). Its server half is
	AIEngineService; both read Frostwork Storage > AIEngineConfig.

	OFF BY DEFAULT. With AIEngineConfig.Enabled = false this controller does nothing.

	WHAT IT DOES (Enabled = true). Every agent ghost the server puts in Workspace.AIEngine.Agents gets a
	render worker: an Actor (PlayerScripts.AIEngineRenderWorkers.AIRenderWorker_N, at most
	MaxClientWorkers) running a clone of Packages.AIEngine.Rendering.RenderWorker. The worker builds the
	agent's rig from GameStorage.AIRigs.<Type>.<ModelName> (Rendering.RigMount), stands it on the
	ghost's feet, animates it (Idle / Walk / Run), culls it by distance and camera facing, and spends
	the client-wide frame-rate budget (BudgetMax60/30/15FPS) nearest first. Rigs live in
	Workspace.AIEngine.Rigs while shown and ReplicatedStorage.AIEngineRigStaging while culled.

	MOUNT HOOKS (dressing). Each new rig is handed to the main VM before it is scaled, measured and
	animated. Every hook runs, in the order added, and may yield (for example to dress the rig as a
	friend with FriendslistAppearance, which only works on the main VM and only on rigs this client
	made). The worker waits for all of them, at most RigMountTimeout seconds:
	    local remove = AIEngineController:AddRigMountHook(function(rig: Model, ghost: BasePart) ... end)
	The rig sits in AIEngineRigStaging while hooks run; its scripts are disabled, and a hook that writes
	animation ids into the rig's Animate script changes what the rig plays.

	CLEANUP GUARANTEE. A rig whose ghost is gone is destroyed by a reaper on this (main) VM, even when its
	worker Actor was drained first or the ghost was deleted or streamed out with no death flow. Rigs
	mid death-fade (attribute Dying) are left to finish.

	LOCAL AGENTS (4.0 M5). Agents that exist on this client only: the server never sees them and nothing
	goes over the network (tourists: each player sees their own friends in their own pen).
	  * SpawnLocalAgent makes the ghost (an invisible anchored Part) in Workspace.AIEngine.LocalAgents,
	    sized from AIEngineConfig.AgentTypes[<Type>], the options, or else the rig template's box. The
	    render workers draw it like a server agent (same rigs, hooks, culling and budget).
	  * It walks with an AgentMover on this VM. MoveTo paths with A* over a region this client baked
	    (BakeLocalRegion), else PathfindingService; FollowRoute walks a route the caller knows is clear.
	  * options.Behavior names a ModuleScript in GameClient.AIBehaviors returning { new(agent, args) ->
	    object }; the object's Update(dt) runs LocalAgentHz times a second and its Destroy() on despawn.
	  * Emotes: agent:PlayEmote(animationId) plays once over the base animation (RenderWorker header).
	  * The server half may be off (AIEngineConfig.ServerAgents = false), but Enabled must be true.

	API:
	  :AddRigMountHook(fn) -> remove()      runs fn(rig, ghost) for every new rig (see above)
	  :SpawnLocalAgent(typeName, feetPosition, options?) -> agent?
	      options: Model (a rig name in GameStorage.AIRigs.<Type>; else random), Behavior, Args, Radius,
	      Height, HipHeight, WalkSpeed, AnimSpeedRef, Facing (Vector3), GroundFilter ({ Instance }: ground
	      rays hit only these), CullDistance, NoCulling, Attributes ({ [name]: value } set on the ghost)
	  agent:MoveTo(feetPosition) -> boolean   agent:FollowRoute({ Vector3 }) -> boolean   agent:Stop()
	  agent:IsMoving() -> boolean   agent:Face(direction)   agent:GetFeet() -> Vector3
	  agent:PlayEmote(animationId)   agent:StopEmote()   agent:GetRig() -> Model?   agent:Despawn()
	  agent.Ghost, agent.UUID, agent.Type, agent.Mover, agent.Behavior, agent.Alive
	  :DespawnLocalAgent(agent)   :GetLocalAgents() -> { agent }
	  :BakeLocalRegion(region, options?) -> stats?   bake one region on this client for MoveTo; yields
	      region: { Name, Origin, Size, CellSize?, SampleTopY?, SampleDepth? }; options as
	      NavGraphBaker:BakeRegion (Filter, AgentRadius, AgentHeight)
	  :ClearLocalRegion(name)   :GetLocalRegion(name) -> { Graph, Stats, Region }?   :GetLocalRegionNames()
	  :GetPathStats() -> table              this client's path requests (Custom, Native, Short, Failed, ...)
	  :IsRunning() -> boolean               rendering and local agents are up
	  :GetPerformanceStats() -> table       render-worker stats summed over workers (times in seconds), plus
	                                        LocalAgents and the cumulative LocalTicks/LocalTickTotal/
	                                        LocalTickMax and MoverFrames/MoverStepTotal/MoverStepMax
	  :GetRenderingWorkerStats() -> table   per-worker load and timings (ms)
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ST_Registry = game:GetService("SharedTableRegistry")

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local AIEngineConfig = require(FrostworkStorage:WaitForChild("AIEngineConfig"))

-- Required lazily in Init, so a game with AIEngineConfig.Enabled = false never loads the engine.
local AIEngine: any = nil
local RenderWorkerPool: any = nil
local AgentMover: any = nil
local PathRouter: any = nil
local NavGraph: any = nil
local NavGraphBaker: any = nil
local ShortUUID: any = nil

type MountHook = (rig: Model, ghost: BasePart) -> ()

local AIEngineController = {
	Category = "Controllers",
	_registry = nil :: any,
}

local StagingFolder: Folder? = nil
local RigsFolder: Folder? = nil
local LocalFolder: Folder? = nil
local MountHooks: { MountHook } = {}

local LocalList: { any } = {} -- live local agents, in spawn order
local BehaviorCache: { [string]: any } = {} -- behaviour name -> module table, or false when missing
local LocalStats = { Ticks = 0, Time = 0, Max = 0 }
local LocalRegions: { [string]: { [string]: any } } = {} -- regions this client baked (BakeLocalRegion)

local STAT_FIELDS = {
	"TotalRigs",
	"Shown",
	"ActiveGroups",
	"GroupTime",
	"BatchTime",
	"BatchChecks",
	"VisibleUpdateTime",
	"VisibleUpdateChecks",
	"SyncTime",
	"StepTime",
	"Moves",
	"BackfaceSkips",
	"PendingUncullCount",
	"Tier60",
	"Tier30",
	"Tier15",
	"TierMin",
}

local function enabled(): boolean
	return AIEngineConfig:Get("Enabled") == true
end

local function findOrMake(parent: Instance, className: string, name: string): Instance
	local existing = parent:FindFirstChild(name)
	if existing then
		return existing
	end
	local inst = Instance.new(className)
	inst.Name = name
	inst.Parent = parent
	return inst
end

-- ============================================================
-- MOUNT HOOKS
-- ============================================================

function AIEngineController:AddRigMountHook(hook: MountHook): () -> ()
	assert(type(hook) == "function", "[AIEngineController] AddRigMountHook needs a function")
	table.insert(MountHooks, hook)
	return function()
		local i = table.find(MountHooks, hook)
		if i then
			table.remove(MountHooks, i)
		end
	end
end

-- A render worker fired the mount event: run every hook here on the main VM, then tell it to go on.
local function onRigMounting(rig: Model, ghost: BasePart, worker: Actor)
	for _, hook in ipairs(table.clone(MountHooks)) do
		local ok, err = pcall(hook, rig, ghost)
		if not ok then
			warn("[AIEngineController] a rig mount hook failed: " .. tostring(err))
		end
	end
	if worker and worker.Parent then
		worker:SendMessage(AIEngine.Names.RigMountedMessage, rig)
	end
end

-- ============================================================
-- LOCAL AGENTS (4.0 M5)
-- ============================================================

local LocalAgent = {}
LocalAgent.__index = LocalAgent

function LocalAgent:MoveTo(feetPosition: Vector3): boolean
	return self.Alive and self.Mover:MoveTo(feetPosition)
end

function LocalAgent:FollowRoute(points: { Vector3 }): boolean
	return self.Alive and self.Mover:FollowRoute(points)
end

function LocalAgent:Stop()
	if self.Alive then
		self.Mover:Stop()
	end
end

function LocalAgent:IsMoving(): boolean
	return self.Alive and (self.Mover.IsMoving or self.Mover.IsComputing)
end

function LocalAgent:Face(direction: Vector3)
	if self.Alive then
		self.Mover:Face(direction)
	end
end

function LocalAgent:GetFeet(): Vector3
	local hip = self.Ghost:GetAttribute("HipHeight")
	return self.Ghost.Position - Vector3.new(0, if type(hip) == "number" then hip else 0, 0)
end

function LocalAgent:PlayEmote(animationId: string)
	if self.Alive then
		self._emoteSeq += 1
		self.Ghost:SetAttribute("EmoteSeq", self._emoteSeq)
		self.Ghost:SetAttribute("Emote", animationId)
	end
end

function LocalAgent:StopEmote()
	if self.Alive then
		self.Ghost:SetAttribute("Emote", nil)
	end
end

-- The rig a render worker drew for this agent (shown or culled), if it has mounted.
function LocalAgent:GetRig(): Model?
	for _, folder in ipairs({ RigsFolder, StagingFolder }) do
		if folder then
			for _, rig in ipairs(folder:GetChildren()) do
				if rig:GetAttribute("HybridNPC_UUID") == self.UUID and not rig:GetAttribute("Dying") then
					return rig :: Model
				end
			end
		end
	end
	return nil
end

function LocalAgent:Despawn()
	AIEngineController:DespawnLocalAgent(self)
end

local function loadBehavior(name: string): any
	local cached = BehaviorCache[name]
	if cached ~= nil then
		return cached or nil
	end
	local folder = AIEngine.GetClientBehaviorsFolder()
	local module = folder and folder:FindFirstChild(name)
	if not (module and module:IsA("ModuleScript")) then
		warn(`[AIEngineController] no local-agent behaviour GameClient.{AIEngine.Names.BehaviorsSocket}.{name}`)
		BehaviorCache[name] = false
		return nil
	end
	local ok, result = pcall(require, module)
	if not ok or type(result) ~= "table" or type(result.new) ~= "function" then
		warn(`[AIEngineController] local-agent behaviour {name} must return a table with new(agent, args): {if ok then "it does not" else tostring(result)}`)
		BehaviorCache[name] = false
		return nil
	end
	BehaviorCache[name] = result
	return result
end

-- AIEngineConfig.AgentTypes[typeName] as a plain table (the config is a ProxyTable).
local function agentTypeDefaults(typeName: string): { [string]: any }
	local types = AIEngineConfig:Get("AgentTypes")
	if type(types) == "table" and (types :: any).RawData then
		types = (types :: any).RawData
	end
	local row = type(types) == "table" and types[typeName] or nil
	if type(row) == "table" and (row :: any).RawData then
		row = (row :: any).RawData
	end
	return if type(row) == "table" then row else {}
end

function AIEngineController:IsRunning(): boolean
	return LocalFolder ~= nil and LocalFolder.Parent ~= nil
end

function AIEngineController:SpawnLocalAgent(typeName: string, feetPosition: Vector3, options: { [string]: any }?): any
	if not (LocalFolder and LocalFolder.Parent) then
		warn("[AIEngineController] SpawnLocalAgent: the engine is not running on this client (AIEngineConfig.Enabled, and Workspace.AIEngine from the server)")
		return nil
	end
	local opts = options or {}
	local rigs = AIEngine.GetRigsFolder()
	local folder = rigs and rigs:FindFirstChild(typeName)
	local template: Instance? = nil
	if folder and type(opts.Model) == "string" then
		template = folder:FindFirstChild(opts.Model)
	elseif folder then
		local models = {}
		for _, child in ipairs(folder:GetChildren()) do
			if child:IsA("Model") then
				table.insert(models, child)
			end
		end
		template = if #models > 0 then models[math.random(1, #models)] else nil
	end
	if not (template and template:IsA("Model")) then
		warn(`[AIEngineController] SpawnLocalAgent: no rig Model in GameStorage.{AIEngine.Names.RigsSocket}.{typeName}`)
		return nil
	end

	local defaults = agentTypeDefaults(typeName)
	local function pick(key: string): any
		if opts[key] ~= nil then
			return opts[key]
		end
		return defaults[key]
	end
	local _, box = (template :: Model):GetBoundingBox()
	local height = pick("Height") or box.Y
	local radius = pick("Radius") or math.max(box.X, box.Z) / 2
	local hip = pick("HipHeight") or height / 2
	local walkSpeed = pick("WalkSpeed") or 16
	local animSpeedRef = pick("AnimSpeedRef")

	local ghost = Instance.new("Part")
	local uuid = ShortUUID.GetUUID(ghost)
	ghost.Name = `{typeName}_{uuid}`
	ghost.Size = Vector3.new(radius * 2, height, radius * 2)
	ghost.Transparency = 1
	ghost.Anchored = true
	ghost.CanCollide = false
	ghost.CanQuery = false
	ghost.CanTouch = false
	ghost.CastShadow = false
	ghost.Massless = true
	ghost.CollisionGroup = AIEngine.CollisionGroups.Agent
	local facing = opts.Facing
	local rotation = if typeof(facing) == "Vector3" and Vector3.new(facing.X, 0, facing.Z).Magnitude > 1e-3
		then CFrame.lookAt(Vector3.zero, Vector3.new(facing.X, 0, facing.Z))
		else CFrame.identity
	ghost.CFrame = CFrame.new(feetPosition + Vector3.new(0, hip, 0)) * rotation
	ghost:SetAttribute("IsHybrid", true) -- the render path's mark for an agent ghost
	ghost:SetAttribute("IsLocal", true)
	ghost:SetAttribute("UUID", uuid)
	ghost:SetAttribute("Type", typeName)
	ghost:SetAttribute("ModelName", template.Name)
	ghost:SetAttribute("HipHeight", hip)
	ghost:SetAttribute("WalkSpeed", walkSpeed)
	ghost:SetAttribute("MovementState", "Idle")
	if type(animSpeedRef) == "number" then
		ghost:SetAttribute("AnimSpeedRef", animSpeedRef)
	end
	if type(opts.CullDistance) == "number" then
		ghost:SetAttribute("CullDistance", opts.CullDistance)
	end
	if opts.NoCulling == true then
		ghost:SetAttribute("NoCulling", true)
	end
	if type(opts.Attributes) == "table" then
		for name, value in pairs(opts.Attributes) do
			ghost:SetAttribute(name, value)
		end
	end

	local mover = AgentMover.new(ghost, 0, { Radius = radius, Height = height })
	if type(opts.GroundFilter) == "table" then
		mover:SetGroundFilter(opts.GroundFilter)
	end
	local agent = setmetatable({
		Ghost = ghost,
		UUID = uuid,
		Type = typeName,
		Mover = mover,
		Behavior = nil :: any,
		Args = opts.Args or {},
		Alive = true,
		_emoteSeq = 0,
		_warned = false,
	}, LocalAgent)
	-- Parented once its attributes are set: the folder's ChildAdded hands it to a render worker.
	ghost.Parent = LocalFolder
	table.insert(LocalList, agent)

	if type(opts.Behavior) == "string" then
		local module = loadBehavior(opts.Behavior)
		local ok, behavior = false, nil
		if module then
			ok, behavior = pcall(module.new, agent, agent.Args)
			if not ok then
				warn(`[AIEngineController] local-agent behaviour {opts.Behavior}.new failed: {behavior}`)
			end
		end
		if not ok then
			self:DespawnLocalAgent(agent)
			return nil
		end
		agent.Behavior = behavior
	end
	return agent
end

function AIEngineController:DespawnLocalAgent(agent: any)
	if not agent or not agent.Alive then
		return
	end
	agent.Alive = false
	local i = table.find(LocalList, agent)
	if i then
		table.remove(LocalList, i)
	end
	local behavior = agent.Behavior
	if behavior and type(behavior.Destroy) == "function" then
		local ok, err = pcall(behavior.Destroy, behavior)
		if not ok then
			warn("[AIEngineController] a local-agent behaviour's Destroy failed: " .. tostring(err))
		end
	end
	agent.Mover:Destroy()
	agent.Ghost:Destroy() -- ChildRemoved: the reaper removes its rig
end

function AIEngineController:GetLocalAgents(): { any }
	return table.clone(LocalList)
end

-- Bake one nav region on this client; local agents' MoveTo then runs A* there (before PathfindingService).
-- Yields: the bake is spread over frames. The region must have streamed in.
function AIEngineController:BakeLocalRegion(region: { [string]: any }, options: { [string]: any }?): { [string]: any }?
	if not NavGraphBaker then
		warn("[AIEngineController] BakeLocalRegion: the engine is off on this client")
		return nil
	end
	assert(type(region) == "table" and type(region.Name) == "string", "[AIEngineController] BakeLocalRegion needs region.Name")
	assert(typeof(region.Origin) == "Vector3" and typeof(region.Size) == "Vector3", "[AIEngineController] BakeLocalRegion needs region.Origin and region.Size")
	local ok, build, stats = pcall(NavGraphBaker.BakeRegion, NavGraphBaker, region, options)
	if not ok then
		warn("[AIEngineController] BakeLocalRegion " .. region.Name .. " failed: " .. tostring(build))
		return nil
	end
	local graph = NavGraph.Decode(NavGraph.Encode(build))
	PathRouter.UseGraph(region.Name, graph)
	LocalRegions[region.Name] = { Graph = graph, Stats = stats, Region = table.clone(region) }
	return stats
end

function AIEngineController:ClearLocalRegion(name: string)
	if PathRouter then
		PathRouter.UseGraph(name, nil)
	end
	LocalRegions[name] = nil
end

-- A region this client baked: { Graph (NavGraph: NodeCount, GetNodePos, GetClearance, ...), Stats, Region }, or nil.
-- For tools such as a nav overlay (M6).
function AIEngineController:GetLocalRegion(name: string): { [string]: any }?
	return LocalRegions[name]
end

function AIEngineController:GetLocalRegionNames(): { string }
	local names = {}
	for name in pairs(LocalRegions) do
		table.insert(names, name)
	end
	table.sort(names)
	return names
end

-- This client's path requests (local agents' MoveTo): { Custom, Native, CustomFail, NativeFail, Failed, Short,
-- CustomTimeSum, DecodeSeconds } since the client started (M6).
function AIEngineController:GetPathStats(): { [string]: number }
	return if PathRouter then PathRouter.GetStats() else {}
end

-- Every local agent's behaviour, LocalAgentHz times a second.
local function tickLocalAgents(dt: number)
	local started = os.clock()
	for _, agent in ipairs(table.clone(LocalList)) do
		if agent.Alive then
			if not agent.Ghost.Parent then
				AIEngineController:DespawnLocalAgent(agent)
			else
				local behavior = agent.Behavior
				if behavior and type(behavior.Update) == "function" then
					local ok, err = pcall(behavior.Update, behavior, dt)
					if not ok and not agent._warned then
						agent._warned = true -- once per agent, not every tick
						warn(`[AIEngineController] local agent {agent.Ghost.Name} ({agent.Type}) Update failed: {err}`)
					end
				end
			end
		end
	end
	local took = os.clock() - started
	LocalStats.Ticks += 1
	LocalStats.Time += took
	LocalStats.Max = math.max(LocalStats.Max, took)
end

-- ============================================================
-- FGF LIFECYCLE
-- ============================================================

function AIEngineController:Init(registry: any)
	self._registry = registry
	if not enabled() then
		return
	end
	AIEngine = require(FrostworkStorage:WaitForChild("Packages"):WaitForChild("AIEngine"))
	local Names = AIEngine.Names

	-- Render workers find these by name: the mount event (a BindableEvent, so it reaches this VM from an
	-- Actor) and the staging folder rigs wait in while culled.
	local mountEvent = findOrMake(ReplicatedStorage, "BindableEvent", Names.RigMountingEvent) :: BindableEvent
	local maid = self._registry:GetMaid(self)
	local mountConn = mountEvent.Event:Connect(onRigMounting)
	if maid then
		maid:Track(mountConn)
	end
	StagingFolder = findOrMake(ReplicatedStorage, "Folder", Names.StagingFolder) :: Folder

	RenderWorkerPool = require(AIEngine.Package:WaitForChild("Rendering"):WaitForChild("RenderWorkerPool"))
	-- Local agents (M5): movers, paths and client bakes run on this VM.
	local Package = AIEngine.Package
	AgentMover = require(Package:WaitForChild("Movement"):WaitForChild("AgentMover"))
	PathRouter = require(Package:WaitForChild("Navigation"):WaitForChild("PathRouter"))
	NavGraph = require(Package:WaitForChild("Navigation"):WaitForChild("NavGraph"))
	NavGraphBaker = require(Package:WaitForChild("Navigation"):WaitForChild("NavGraphBaker"))
	ShortUUID = require(AIEngine.Packages:WaitForChild("ShortUUID"))
end

function AIEngineController:Start()
	if not enabled() then
		return
	end
	local Names = AIEngine.Names

	-- Workspace.AIEngine comes from the server (AIEngineService:Setup); the Rigs folder is local.
	local agentsFolder = AIEngine.WaitAgentsFolder(30)
	if not agentsFolder then
		warn("[AIEngineController] Workspace.AIEngine.Agents never arrived; is AIEngineConfig.Enabled true on the server too?")
		return
	end
	RigsFolder = findOrMake(agentsFolder.Parent :: Instance, "Folder", Names.RigsFolder) :: Folder

	RenderWorkerPool:Start()
	-- This client's own agents: a local folder next to the server's, drawn the same way (M5).
	local localFolder = findOrMake(agentsFolder.Parent :: Instance, "Folder", Names.LocalAgentsFolder) :: Folder
	RenderWorkerPool:AddAgentFolder(localFolder)

	-- ============================================================
	-- ORPHANED CLIENT-RIG REAPER (engine-level cleanup guarantee)
	-- ============================================================
	-- Worker-side teardown is the fast path, not a guarantee: removing a ghost can drain and destroy its
	-- now-empty worker Actor before that worker's cleanup runs, and a ghost deleted directly on the
	-- server or streamed out never runs it. Rigs live outside the Actor, so they would be left frozen.
	-- This runs on the main VM and destroys any rig whose ghost is gone (matched by HybridNPC_UUID vs
	-- the ghost's UUID); rigs mid death-fade carry "Dying" and are left to Debris.
	local function reapOrphanedClientRigs()
		local liveUUIDs = {}
		for _, folder in ipairs(RenderWorkerPool.AgentFolders) do
			for _, ghost in ipairs(folder:GetChildren()) do
				local uuid = ghost:GetAttribute("UUID")
				if uuid ~= nil and ghost:GetAttribute("IsHybrid") then
					liveUUIDs[uuid] = true
				end
			end
		end
		local function sweep(folder: Instance?)
			if folder then
				for _, rig in ipairs(folder:GetChildren()) do
					local uuid = rig:GetAttribute("HybridNPC_UUID")
					if uuid ~= nil and not liveUUIDs[uuid] and not rig:GetAttribute("Dying") then
						rig:Destroy()
					end
				end
			end
		end
		sweep(RigsFolder)
		sweep(StagingFolder)
	end

	-- At most one reap per frame, so a mass removal (a match reset) costs one pass, not one per ghost.
	local reapScheduled = false
	local function scheduleReap()
		if not reapScheduled then
			reapScheduled = true
			task.defer(function()
				reapScheduled = false
				reapOrphanedClientRigs()
			end)
		end
	end

	local function hasLiveWorker(ghost: Instance): boolean
		local currentWorker = ghost:GetAttribute("RenderingWorker")
		return type(currentWorker) == "string" and CollectionService:HasTag(ghost, currentWorker)
	end

	-- New ghosts are assigned in one batch per frame: one reconcile and one load count for a whole wave
	-- (3.5 reconciled twice per ghost and recounted every worker's load for each).
	local pending: { [Instance]: boolean } = {}
	local flushScheduled = false
	local function flush()
		flushScheduled = false
		RenderWorkerPool:ReconcileWorkerCount()
		local loads = RenderWorkerPool:GetLoads()
		for ghost in pairs(pending) do
			if ghost.Parent and not hasLiveWorker(ghost) then
				RenderWorkerPool:AssignWorker(ghost, loads)
			end
		end
		table.clear(pending)
	end
	local function queueAssign(ghost: Instance)
		pending[ghost] = true
		if not flushScheduled then
			flushScheduled = true
			task.defer(flush)
		end
	end

	local maid = if self._registry then self._registry:GetMaid(self) else nil
	local function watch(folder: Instance)
		local addedConn = folder.ChildAdded:Connect(function(child)
			if child:GetAttribute("IsHybrid") then
				queueAssign(child)
			end
		end)
		local removedConn = folder.ChildRemoved:Connect(function(child)
			if child:GetAttribute("IsHybrid") then
				pending[child] = nil
				scheduleReap()
			end
		end)
		if maid then
			maid:Track(addedConn)
			maid:Track(removedConn)
		end
		for _, child in ipairs(folder:GetChildren()) do
			if child:GetAttribute("IsHybrid") then
				queueAssign(child)
			end
		end
	end
	watch(agentsFolder)
	watch(localFolder)
	LocalFolder = localFolder

	-- Local agents' behaviours (M5).
	local tickAcc = 0
	local hbConn = RunService.Heartbeat:Connect(function(dt)
		if #LocalList == 0 then
			tickAcc = 0
			return
		end
		tickAcc += dt
		local hz = AIEngineConfig:Get("LocalAgentHz")
		if tickAcc >= 1 / math.max(1, if type(hz) == "number" then hz else 20) then
			local step = math.min(tickAcc, 0.5)
			tickAcc = 0
			tickLocalAgents(step)
		end
	end)
	if maid then
		maid:Track(hbConn)
	end

	-- Watchdog: resize the pool, re-assign untagged ghosts and clean up drained workers twice a second.
	local watchdogThread = task.spawn(function()
		while agentsFolder.Parent do
			task.wait(0.5)
			RenderWorkerPool:ReconcileWorkerCount()
			local loads = nil
			for _, folder in ipairs(RenderWorkerPool.AgentFolders) do
				for _, ghost in ipairs(folder:GetChildren()) do
					if ghost:GetAttribute("IsHybrid") and not hasLiveWorker(ghost) then
						loads = loads or RenderWorkerPool:GetLoads()
						RenderWorkerPool:AssignWorker(ghost, loads)
					end
				end
			end
			-- Backstop for removals that fire no ChildRemoved (StreamingEnabled streaming a ghost out).
			reapOrphanedClientRigs()
		end
	end)
	if maid then
		maid:Track(watchdogThread)
	end
end

-- ============================================================
-- STATS
-- ============================================================

function AIEngineController:GetPerformanceStats()
	local stats: { [string]: number } = { Workers = 0 }
	for _, field in ipairs(STAT_FIELDS) do
		stats[field] = 0
	end
	if not AIEngine then
		return stats
	end
	local statsTable = ST_Registry:GetSharedTable(AIEngine.Keys.ClientStats)
	for _, workerStats in statsTable do
		if typeof(workerStats) == "SharedTable" then
			stats.Workers += 1
			for _, field in ipairs(STAT_FIELDS) do
				local v = (workerStats :: any)[field]
				if type(v) == "number" then
					stats[field] += v
				end
			end
		end
	end
	-- Local agents (M5): cumulative, so a caller measures a window by subtracting two reads.
	stats.LocalAgents = #LocalList
	stats.LocalTicks = LocalStats.Ticks
	stats.LocalTickTotal = LocalStats.Time
	stats.LocalTickMax = LocalStats.Max
	if AgentMover then
		local mover = AgentMover.GetStepStats()
		stats.MoverFrames = mover.Frames
		stats.MoverStepTotal = mover.Time
		stats.MoverStepMax = mover.Max
	end
	return stats
end

function AIEngineController:GetRenderingWorkerStats()
	local player = Players.LocalPlayer
	local playerScripts = player and player:FindFirstChild("PlayerScripts")
	local actorFolder = AIEngine and playerScripts and playerScripts:FindFirstChild(AIEngine.Names.RenderWorkerFolder)
	local workers = if actorFolder then actorFolder:GetChildren() else {}
	local statsTable = AIEngine and ST_Registry:GetSharedTable(AIEngine.Keys.ClientStats)

	local function ms(seconds: any): number?
		return if type(seconds) == "number" then seconds * 1000 else nil
	end

	local rows = {}
	local totalAssigned, minLoad, maxLoad = 0, math.huge, 0
	local sums = { StepTimeMs = 0, SyncTimeMs = 0, BatchTimeMs = 0, GroupTimeMs = 0, VisibleUpdateTimeMs = 0 }
	local counts = { StepTimeMs = 0, SyncTimeMs = 0, BatchTimeMs = 0, GroupTimeMs = 0, VisibleUpdateTimeMs = 0 }
	for _, worker in ipairs(workers) do
		local load = #CollectionService:GetTagged(worker.Name)
		totalAssigned += load
		minLoad = math.min(minLoad, load)
		maxLoad = math.max(maxLoad, load)
		local shared = statsTable and (statsTable :: any)[worker.Name]
		local row = {
			Name = worker.Name,
			Load = load,
			Draining = RenderWorkerPool ~= nil and RenderWorkerPool.DrainingActors[worker] == true,
			Shown = shared and shared.Shown or nil,
			StepTimeMs = shared and ms(shared.StepTime) or nil,
			SyncTimeMs = shared and ms(shared.SyncTime) or nil,
			BatchTimeMs = shared and ms(shared.BatchTime) or nil,
			GroupTimeMs = shared and ms(shared.GroupTime) or nil,
			VisibleUpdateTimeMs = shared and ms(shared.VisibleUpdateTime) or nil,
		}
		for key in pairs(sums) do
			local v = (row :: any)[key]
			if type(v) == "number" then
				sums[key] += v
				counts[key] += 1
			end
		end
		table.insert(rows, row)
	end
	table.sort(rows, function(a, b)
		return a.Name < b.Name
	end)
	local function avg(key: string): number?
		return if counts[key] > 0 then sums[key] / counts[key] else nil
	end
	return {
		WorkerCount = #workers,
		TotalAssigned = totalAssigned,
		MinLoad = if #workers > 0 then minLoad else 0,
		MaxLoad = maxLoad,
		AvgLoad = if #workers > 0 then totalAssigned / #workers else 0,
		ImbalanceDelta = if #workers > 0 then maxLoad - minLoad else 0,
		AvgStepTimeMs = avg("StepTimeMs"),
		AvgSyncTimeMs = avg("SyncTimeMs"),
		AvgBatchTimeMs = avg("BatchTimeMs"),
		AvgGroupTimeMs = avg("GroupTimeMs"),
		AvgVisibleUpdateTimeMs = avg("VisibleUpdateTimeMs"),
		Workers = rows,
	}
end

return AIEngineController
