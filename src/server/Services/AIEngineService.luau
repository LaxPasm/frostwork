--!strict
--[[
	AIEngineService - the AI Engine's server half (built-in, optional). Its client half is
	AIEngineController; both read Frostwork Storage > AIEngineConfig. The engine itself lives in
	Frostwork Storage > Packages > AIEngine (shared) and Frostwork Server > ServerPackages >
	AIEngineServer (server only); see the header of Packages.AIEngine for the full layout.

	OFF BY DEFAULT. With AIEngineConfig.Enabled = false this service does nothing and never requires
	the engine, so a game that does not use NPCs pays nothing.

	LOCAL AGENTS ONLY (4.0 M5). With Enabled = true and ServerAgents = false, Setup only makes
	Workspace.AIEngine(.Agents) and the collision groups (clients render into them); there are no worker
	Actors and no nav bake, player characters keep their own collision groups, and the server API errors.
	Each client runs its own agents (AIEngineController:SpawnLocalAgent).

	WHAT IT DOES (Enabled = true):
	  Setup  makes Workspace.AIEngine.Agents, registers the collision groups AIAgent / AIPlayer /
	         AIVisual (agents and players never collide; client rigs collide with nothing) and the
	         per-agent SharedTable.
	  Init   loads the spawner (which loads every behaviour), starts the spatial hash and starts the
	         nav graph bake in the background (paths fall back to PathfindingService until it lands).
	  Start  puts player characters in AIPlayer, then runs the worker pool: every RebalanceInterval it
	         keeps between MinWorkers and MaxWorkers worker Actors (one per NPCsPerWorker agents),
	         drains the extras and assigns orphaned agents. It also releases AIInUse tags after
	         InUseMinTime..InUseMaxTime seconds.

	AGENTS. An agent is an anchored, non-colliding ghost Part in Workspace.AIEngine.Agents, driven by a
	behaviour on a worker Actor and drawn as a rig by each client (GameStorage.AIRigs.<Type>).

	EVENTS. AgentEvents (Packages.AIEngine.Agents.AgentEvents): connect on this VM. Events fired inside
	worker Actors (paths, combat damage, deaths) are relayed here through AIEngineServer.AgentEventRelay.

	API:
	  :SpawnAgent(typeName, position, options?) -> agent?
	      the rig comes from GameStorage.AIRigs.<typeName> (options.Model names one, else a random one).
	  :SpawnAI(rig, position, truePosition, args) -> agent?      (3.5's call, still supported)
	      args / options: Behavior (default "HybridRig"), Type (default the rig's folder), Hybrid, RigScale,
	      Culled, CullGroupId, Faction, Health, WalkSpeed, Stance, Goal (Vector3), Wander ({ Radius,
	      Center?, PauseMin?, PauseMax? }).
	  :MoveAgentTo(agent, position?) -> boolean    walk there and stay (nil = stop)
	  :SetWander(agent, options?) -> boolean       wander a circle (nil = stop)
	  :DespawnAI(agent)    :StasisAI(agent, active, hard?)
	  :GetAgents() -> { agent }    :GetStats() -> { Running, Agents, Workers, Draining, PerWorker, NavGraphVersion, Nav }
	  :RebakeNav() -> version?     bake every nav region again (AIEngineConfig.NavRegions) and publish it; yields
	  :IsRunning() -> boolean
]]

local Players = game:GetService("Players")
local PhysicsService = game:GetService("PhysicsService")
local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ST_Registry = game:GetService("SharedTableRegistry")

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local AIEngineConfig = require(FrostworkStorage:WaitForChild("AIEngineConfig"))

-- Required lazily in Setup, so a game with AIEngineConfig.Enabled = false never loads the engine.
local AIEngine: any = nil
local AgentSpawner: any = nil
local AIWorkerPool: any = nil
local Factions: any = nil
local AgentEvents: any = nil
local SpatialHash: any = nil
local NavGraphBaker: any = nil
local BehaviorLoader: any = nil

local AIEngineService = {
	Category = "Services",
	Priority = 50, -- after core infrastructure, before most game services (which may spawn agents in Start)
	_registry = nil :: any,
	_running = false,
}

local function enabled(): boolean
	return AIEngineConfig:Get("Enabled") == true
end

-- false: the engine is on for clients' local agents only (header).
local function serverAgents(): boolean
	return AIEngineConfig:Get("ServerAgents") ~= false
end

-- // Collision groups --------------------------------------------------------------

local function ensureGroup(name: string)
	if not PhysicsService:IsCollisionGroupRegistered(name) then
		local ok, err = pcall(function()
			PhysicsService:RegisterCollisionGroup(name)
		end)
		if not ok then
			warn("[AIEngineService] could not register collision group " .. name .. ": " .. tostring(err))
		end
	end
end

local function setCollidable(a: string, b: string, collide: boolean)
	local ok, err = pcall(function()
		PhysicsService:CollisionGroupSetCollidable(a, b, collide)
	end)
	if not ok then
		warn(string.format("[AIEngineService] CollisionGroupSetCollidable(%s, %s) failed: %s", a, b, tostring(err)))
	end
end

local function setupCollisionGroups()
	local Groups = AIEngine.CollisionGroups
	ensureGroup(Groups.Agent)
	ensureGroup(Groups.Player)
	ensureGroup(Groups.Visual)
	setCollidable(Groups.Agent, Groups.Player, false)
	setCollidable(Groups.Visual, "Default", false)
	setCollidable(Groups.Visual, Groups.Agent, false)
	setCollidable(Groups.Visual, Groups.Player, false)
	setCollidable(Groups.Visual, Groups.Visual, false)
end

local function setCharacterGroup(character: Model)
	local group = AIEngine.CollisionGroups.Player
	for _, desc in ipairs(character:GetDescendants()) do
		if desc:IsA("BasePart") then
			desc.CollisionGroup = group
		end
	end
end

-- // FGF lifecycle --------------------------------------------------------------------

function AIEngineService:Setup()
	if not enabled() then
		return
	end
	AIEngine = require(FrostworkStorage:WaitForChild("Packages"):WaitForChild("AIEngine"))

	local root = Workspace:FindFirstChild(AIEngine.Names.WorkspaceFolder)
	if not root then
		root = Instance.new("Folder")
		root.Name = AIEngine.Names.WorkspaceFolder
		root.Parent = Workspace
	end
	if not root:FindFirstChild(AIEngine.Names.AgentsFolder) then
		local agents = Instance.new("Folder")
		agents.Name = AIEngine.Names.AgentsFolder
		agents.Parent = root
	end
	setupCollisionGroups()
	if not serverAgents() then
		return
	end

	local server = AIEngine.GetServerPackage()
	if not server:FindFirstChild(AIEngine.Names.ActorsFolder) then
		local actors = Instance.new("Folder")
		actors.Name = AIEngine.Names.ActorsFolder
		actors.Parent = server
	end
	-- Worker Actors fire AgentEvents through this; Init re-fires them on this VM (AgentEvents header).
	if not server:FindFirstChild("AgentEventRelay") then
		local relay = Instance.new("BindableEvent")
		relay.Name = "AgentEventRelay"
		relay.Parent = server
	end

	if not ST_Registry:GetSharedTable(AIEngine.Keys.Agents) then
		ST_Registry:SetSharedTable(AIEngine.Keys.Agents, SharedTable.new())
	end
	if not ST_Registry:GetSharedTable(AIEngine.Keys.Factions) then
		ST_Registry:SetSharedTable(AIEngine.Keys.Factions, SharedTable.new())
	end
end

function AIEngineService:Init(registry: any, _path: string)
	self._registry = registry
	if not enabled() or not serverAgents() then
		return
	end

	local server = AIEngine.GetServerPackage()
	local shared = AIEngine.Package
	AIWorkerPool = require(server:WaitForChild("AIWorkerPool"))
	AgentSpawner = require(server:WaitForChild("AgentSpawner"))
	Factions = require(shared:WaitForChild("Agents"):WaitForChild("Factions"))
	AgentEvents = require(shared:WaitForChild("Agents"):WaitForChild("AgentEvents"))
	SpatialHash = require(shared:WaitForChild("Movement"):WaitForChild("SpatialHash"))
	NavGraphBaker = require(shared:WaitForChild("Navigation"):WaitForChild("NavGraphBaker"))
	BehaviorLoader = require(server:WaitForChild("BehaviorLoader"))

	AgentEvents.ListenToRelay(server:WaitForChild("AgentEventRelay") :: BindableEvent)
	SpatialHash:Initialize()

	-- Bake the nav regions off the main lifecycle (chunked across frames so startup doesn't hitch). Until
	-- they publish, PathRouter falls back to native PathfindingService. No regions = no bake (4.1.0).
	if #NavGraphBaker:GetRegions() > 0 then
		task.spawn(function()
			NavGraphBaker:Build()
		end)
	end
end

function AIEngineService:Start()
	if not enabled() or not serverAgents() then
		return
	end
	self._running = true
	local maid = if self._registry then self._registry:GetMaid(self) else nil

	-- Characters that already exist (OnCharacterAdded below handles every later spawn).
	for _, player in ipairs(Players:GetPlayers()) do
		if player.Character then
			setCharacterGroup(player.Character)
		end
	end

	local UseTimers: { [Instance]: number } = setmetatable({}, { __mode = "k" }) :: any
	local RandomSeed = Random.new()
	local InUseTag = AIEngine.Tags.InUse
	local AgentTag = AIEngine.Tags.Agent

	local function trackInUse(object: Instance)
		if not UseTimers[object] then
			UseTimers[object] = time()
				+ RandomSeed:NextNumber(AIEngineConfig:Get("InUseMinTime"), AIEngineConfig:Get("InUseMaxTime"))
		end
	end
	for _, object in ipairs(CollectionService:GetTagged(InUseTag)) do
		trackInUse(object)
	end
	local addedConn = CollectionService:GetInstanceAddedSignal(InUseTag):Connect(trackInUse)
	local removedConn = CollectionService:GetInstanceRemovedSignal(InUseTag):Connect(function(object)
		UseTimers[object] = nil
	end)
	if maid then
		maid:Track(addedConn)
		maid:Track(removedConn)
	end

	local secondaryTimer = time()
	local rebalanceTimer = time()

	local hbConn = RunService.Heartbeat:Connect(function()
		local now = time()
		if now - secondaryTimer > AIEngineConfig:Get("SecondaryInterval") then
			secondaryTimer = now
			debug.profilebegin("AIEngine_InUseTimers")
			for object, releaseAt in pairs(UseTimers) do
				if now > releaseAt then
					if object.Parent then
						pcall(function()
							object:RemoveTag(InUseTag)
						end)
					end
					UseTimers[object] = nil
				end
			end
			debug.profileend()
		end

		if now - rebalanceTimer > AIEngineConfig:Get("RebalanceInterval") then
			rebalanceTimer = now
			debug.profilebegin("AIEngine_WorkerRebalance")
			local agentCount = #CollectionService:GetTagged(AgentTag)
			local maxActors = math.max(1, AIEngineConfig:Get("MaxWorkers") or 6)
			local perWorker = math.max(1, AIEngineConfig:Get("NPCsPerWorker") or 8)
			-- Warm-pool floor: never drop below MinWorkers, even at zero agents, so a new wave never
			-- spins up a cold worker that must decode the nav graph in its first parallel frame.
			local minWorkers = math.clamp(AIEngineConfig:Get("MinWorkers") or 0, 0, maxActors)
			local required = math.clamp(math.ceil(agentCount / perWorker), minWorkers, maxActors)
			AIWorkerPool:ScaleTo(required)
			AIWorkerPool:CleanupDrainedActors()
			-- Sticky bindings: only orphaned or invalid agents move (never for load skew).
			AIWorkerPool:DistributeLoad()
			debug.profileend()
		end
	end)
	if maid then
		maid:Track(hbConn)
	end
end
local _charDescConns: { [Player]: RBXScriptConnection } = setmetatable({}, { __mode = "k" }) :: any

-- FGF player hook: every character joins AIPlayer, including parts added later (accessories, tools).
function AIEngineService:OnCharacterAdded(player: Player, character: Model)
	if not self._running then
		return
	end
	local prev = _charDescConns[player]
	if prev then
		prev:Disconnect()
		_charDescConns[player] = nil
	end
	setCharacterGroup(character)
	local conn: RBXScriptConnection?
	conn = character.DescendantAdded:Connect(function(desc)
		if desc:IsA("BasePart") then
			desc.CollisionGroup = AIEngine.CollisionGroups.Player
		end
	end)
	_charDescConns[player] = conn :: RBXScriptConnection
	character.AncestryChanged:Connect(function(_, parent)
		if not parent and conn then
			conn:Disconnect()
			if _charDescConns[player] == conn then
				_charDescConns[player] = nil
			end
			conn = nil
		end
	end)
end

-- // API ----------------------------------------------------------------------------

function AIEngineService:IsRunning(): boolean
	return self._running
end

local function assertRunning(self: any, what: string)
	if not self._running and not AgentSpawner then
		if enabled() and not serverAgents() then
			error("[AIEngineService] " .. what .. " called while server agents are off (AIEngineConfig.ServerAgents = false)", 3)
		end
		error("[AIEngineService] " .. what .. " called while the engine is off (AIEngineConfig.Enabled = false)", 3)
	end
end

function AIEngineService:SpawnAI(Character: Model, Position: Vector3, TruePosition: boolean, Args: { [string]: any }?)
	assertRunning(self, "SpawnAI")
	local npc = AgentSpawner:SpawnAI(Character, Position, TruePosition, Args)
	local faction = Args and Args.Faction
	if npc and faction then
		Factions:SetEntityFaction(npc, faction)
	end
	if npc then
		AgentEvents.NPCSpawned:Fire(npc, faction)
	end
	return npc
end

function AIEngineService:DespawnAI(Character: Instance)
	assertRunning(self, "DespawnAI")
	AgentEvents.NPCDespawned:Fire(Character, "Despawned")
	AgentSpawner:DespawnAI(Character)
end

function AIEngineService:StasisAI(Character: Instance, StasisActive: boolean, HardStasis: boolean?)
	assertRunning(self, "StasisAI")
	AgentSpawner:StasisAI(Character, StasisActive, HardStasis)
	AgentEvents.StasisChanged:Fire(Character, StasisActive)
end

-- Spawn by agent type: the rig comes from GameStorage.AIRigs.<typeName> (options.Model names one,
-- else a random Model in the folder). options are SpawnAI's args; Type is set to typeName.
function AIEngineService:SpawnAgent(typeName: string, position: Vector3, options: { [string]: any }?)
	assertRunning(self, "SpawnAgent")
	local rigs = AIEngine.GetRigsFolder()
	local folder = rigs and rigs:FindFirstChild(typeName)
	if not folder then
		error("[AIEngineService] SpawnAgent: no GameStorage.AIRigs." .. tostring(typeName), 2)
	end
	local rig: Instance? = nil
	if options and type(options.Model) == "string" then
		rig = folder:FindFirstChild(options.Model)
	else
		local models = {}
		for _, child in ipairs(folder:GetChildren()) do
			if child:IsA("Model") then
				table.insert(models, child)
			end
		end
		if #models > 0 then
			rig = models[math.random(1, #models)]
		end
	end
	if not (rig and rig:IsA("Model")) then
		error("[AIEngineService] SpawnAgent: no rig Model in GameStorage.AIRigs." .. typeName, 2)
	end
	local args = table.clone(options or {})
	args.Type = typeName
	args.Model = nil
	return self:SpawnAI(rig :: Model, position, false, args)
end

-- The agent's behaviour, if it implements the orders API (HybridRig does).
local function ordersOf(agent: Instance, method: string): any
	local class = agent:GetAttribute("Class")
	local behavior = class and BehaviorLoader.Get(class)
	if not (behavior and type(behavior[method]) == "function") then
		warn(string.format("[AIEngineService] %s: agent %s's behaviour %s has no %s", method, agent.Name, tostring(class), method))
		return nil
	end
	return behavior
end

-- Walk to a ground point and stay; nil stops the agent. Clears wandering. Returns true if accepted.
function AIEngineService:MoveAgentTo(agent: Instance, position: Vector3?): boolean
	assertRunning(self, "MoveAgentTo")
	local behavior = ordersOf(agent, "SetGoal")
	return behavior ~= nil and behavior:SetGoal(agent, position) == true
end

-- Wander inside { Radius, Center?, PauseMin?, PauseMax? } (Center defaults to where the agent is);
-- nil stops wandering. Clears an explicit goal. Returns true if accepted.
function AIEngineService:SetWander(agent: Instance, options: { [string]: any }?): boolean
	assertRunning(self, "SetWander")
	local behavior = ordersOf(agent, "SetWander")
	return behavior ~= nil and behavior:SetWander(agent, options) == true
end

-- Every live agent (ghosts in Workspace.AIEngine.Agents tagged AIAgent).
function AIEngineService:GetAgents(): { Instance }
	if not self._running then
		return {}
	end
	local folder = AIEngine.FindAgentsFolder()
	local list = {}
	for _, agent in ipairs(CollectionService:GetTagged(AIEngine.Tags.Agent)) do
		if folder and agent.Parent == folder then
			table.insert(list, agent)
		end
	end
	return list
end

-- { Running, Agents, Workers, Draining, PerWorker, NavGraphVersion? } for debug tools and tests.
function AIEngineService:GetStats(): { [string]: any }
	if not self._running then
		return { Running = false, ServerAgents = serverAgents() }
	end
	local stats = AIWorkerPool:GetStats()
	stats.Running = true
	stats.Agents = #self:GetAgents()
	local nav = ST_Registry:GetSharedTable(AIEngine.Keys.NavGraph)
	stats.NavGraphVersion = nav and nav.Version or nil
	stats.Nav = NavGraphBaker and NavGraphBaker.LastStats or nil -- { nodes, edges, seconds, version, regions }
	return stats
end

-- Bake every nav region again (after the map changed) and publish it; workers pick it up within a few
-- seconds. Yields for the bake. Returns the new index version, or nil if a bake is already running.
function AIEngineService:RebakeNav(): number?
	assertRunning(self, "RebakeNav")
	return NavGraphBaker:Build()
end

return AIEngineService
