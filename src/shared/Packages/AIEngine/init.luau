--!strict
--[[
	AIEngine (FGF package root) - shared names and paths for every half of the AI Engine.

	The engine runs NPCs as anchored "ghost" Parts moved on worker Actors, and draws a real rig for
	each one only on clients that can see it. Its code lives in four places (4.0 layout):

	  Frostwork Storage > AIEngineConfig                     settings, read by every VM
	  Frostwork Storage > Packages > AIEngine (this module)   shared library: Navigation, Movement,
	                                                           Agents, Rendering
	  Frostwork Server > ServerPackages > AIEngineServer      server only: AgentSpawner, AIWorkerPool,
	                                                           AIWorker, Behaviors, Combat, Actors
	  Frostwork Server > Services > AIEngineService           the built-in service (server lifecycle)
	  Frostwork Client > Controllers > AIEngineController     the built-in controller (render workers)

	Game content goes in the sockets, never in the engine:
	  GameStorage > AIRigs > <Type> > <Model>                 rig templates the clients clone
	  GameServer > AIBehaviors                                the game's server behaviours
	  GameClient > AIBehaviors                                the game's local-agent behaviours (4.0 M5)

	Every engine module requires this one, in every VM (server main, server worker Actors, client
	main, client render Actors), so it stays cheap: no yields beyond finding Frostwork Storage, and
	it never requires its own children.

	AIEngineConfig.Enabled = false (the default) means the service and controller do nothing and
	nothing else in the engine is ever required.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage", 10)
	or error("[AIEngine] ReplicatedStorage.Frostwork Storage not found")
local Packages = FrostworkStorage:WaitForChild("Packages", 10) or error("[AIEngine] Frostwork Storage.Packages not found")

local AIEngine = {}

AIEngine.Version = "4.1.0"

-- The package folder (children: Navigation, Movement, Agents, Rendering) and FGF's Packages folder.
AIEngine.Package = script
AIEngine.Packages = Packages

AIEngine.Config = require(
	FrostworkStorage:WaitForChild("AIEngineConfig", 10) or error("[AIEngine] Frostwork Storage.AIEngineConfig not found")
)

-- CollectionService tags. All carry an "AI" prefix so they never collide with a game's own tags.
AIEngine.Tags = table.freeze({
	Agent = "AIAgent", -- every live agent ghost (the worker pool counts these)
	Targetable = "AITargetable", -- anything combat can target (agents, and whatever the game tags)
	Dying = "AIDying", -- health reached 0: clients fade the rig, the agent despawns shortly after
	Despawning = "AIDespawning", -- being destroyed this frame
	Stasis = "AIStasis", -- frozen: workers skip it
	Persistent = "AIPersistent", -- never put into stasis
	InUse = "AIInUse", -- cover/interaction points in use (released after InUseMin/MaxTime)
	DebugIgnore = "AIDebug", -- debug parts that line-of-sight checks ignore
})

-- SharedTableRegistry keys (one namespace per process, so all are prefixed).
AIEngine.Keys = table.freeze({
	Agents = "AIEngine/Agents", -- per-agent behaviour data, keyed by agent Name
	NavGraph = "AIEngine/NavGraph",
	SpatialHash = "AIEngine/SpatialHash",
	PathStats = "AIEngine/PathStats",
	ClientStats = "AIEngine/ClientStats",
	Factions = "AIEngine/Factions",
})

AIEngine.CollisionGroups = table.freeze({
	Agent = "AIAgent", -- server ghosts and Humanoid agents
	Player = "AIPlayer", -- player characters (never collide with agents)
	Visual = "AIVisual", -- client rigs (collide with nothing)
})

AIEngine.Names = table.freeze({
	WorkspaceFolder = "AIEngine", -- Workspace.AIEngine (made by AIEngineService)
	AgentsFolder = "Agents", -- Workspace.AIEngine.Agents: server agent ghosts
	LocalAgentsFolder = "LocalAgents", -- Workspace.AIEngine.LocalAgents: this client's local agent ghosts (M5)
	RigsFolder = "Rigs", -- Workspace.AIEngine.Rigs: client rigs (made by each client)
	ServerPackage = "AIEngineServer",
	ActorsFolder = "Actors",
	WorkerPrefix = "AIWorker_", -- server worker Actors, and the tag on each agent they run
	RenderWorkerPrefix = "AIRenderWorker_", -- client render Actors, and the tag on each ghost they draw
	RenderWorkerFolder = "AIEngineRenderWorkers", -- PlayerScripts.AIEngineRenderWorkers
	StagingFolder = "AIEngineRigStaging", -- ReplicatedStorage.AIEngineRigStaging (client only)
	RigMountingEvent = "AIEngineRigMounting", -- ReplicatedStorage BindableEvent (client only): worker -> main VM
	RigMountedMessage = "AIEngineRigMounted", -- Actor message: main VM -> worker, once the mount hooks ran
	RigsSocket = "AIRigs", -- GameStorage.AIRigs
	BehaviorsSocket = "AIBehaviors", -- GameServer.AIBehaviors, and GameClient.AIBehaviors for local agents
	GameClientFolder = "GameClient", -- PlayerScripts.GameClient (the game's client socket)
})

local Names = AIEngine.Names

function AIEngine.IsEnabled(): boolean
	return AIEngine.Config:Get("Enabled") == true
end

-- Workspace.AIEngine.Agents, or nil if the service has not made it (engine disabled or not booted).
function AIEngine.FindAgentsFolder(): Folder?
	local root = Workspace:FindFirstChild(Names.WorkspaceFolder)
	local agents = root and root:FindFirstChild(Names.AgentsFolder)
	return agents :: Folder?
end

function AIEngine.WaitAgentsFolder(timeout: number?): Folder?
	local t = timeout or 30
	local root = Workspace:WaitForChild(Names.WorkspaceFolder, t)
	local agents = root and root:WaitForChild(Names.AgentsFolder, t)
	return agents :: Folder?
end

function AIEngine.GetAgentsFolder(): Folder
	return AIEngine.FindAgentsFolder()
		or error("[AIEngine] Workspace.AIEngine.Agents is missing (is AIEngineConfig.Enabled true?)")
end

-- GameStorage.AIRigs: one Folder per agent Type holding the rig Models clients clone.
function AIEngine.GetRigsFolder(): Folder?
	local gameStorage = ReplicatedStorage:FindFirstChild("GameStorage")
	return gameStorage and gameStorage:FindFirstChild(Names.RigsSocket) :: Folder?
end

-- Frostwork Server > ServerPackages > AIEngineServer. Server only.
function AIEngine.GetServerPackage(): Instance
	assert(RunService:IsServer(), "[AIEngine] the server package is only reachable on the server")
	local SSS = game:GetService("ServerScriptService")
	local server = SSS:WaitForChild("Frostwork Server", 10) or error("[AIEngine] Frostwork Server not found")
	local serverPackages = server:WaitForChild("ServerPackages", 10) or error("[AIEngine] ServerPackages not found")
	return serverPackages:WaitForChild(Names.ServerPackage, 10) or error("[AIEngine] ServerPackages.AIEngineServer not found")
end

-- GameServer.AIBehaviors (optional). Server only.
function AIEngine.GetGameBehaviorsFolder(): Instance?
	assert(RunService:IsServer(), "[AIEngine] game behaviours are only reachable on the server")
	local gameServer = game:GetService("ServerScriptService"):FindFirstChild("GameServer")
	return gameServer and gameServer:FindFirstChild(Names.BehaviorsSocket)
end

-- Workspace.AIEngine.LocalAgents: made by this client's AIEngineController, never seen by the server.
function AIEngine.FindLocalAgentsFolder(): Folder?
	local root = Workspace:FindFirstChild(Names.WorkspaceFolder)
	local folder = root and root:FindFirstChild(Names.LocalAgentsFolder)
	return folder :: Folder?
end

-- PlayerScripts.GameClient.AIBehaviors (optional): the game's local-agent behaviours. Client only.
function AIEngine.GetClientBehaviorsFolder(): Instance?
	assert(RunService:IsClient(), "[AIEngine] local-agent behaviours are only reachable on a client")
	local player = game:GetService("Players").LocalPlayer
	local playerScripts = player and player:FindFirstChild("PlayerScripts")
	local gameClient = playerScripts and playerScripts:FindFirstChild(Names.GameClientFolder)
	return gameClient and gameClient:FindFirstChild(Names.BehaviorsSocket)
end

return AIEngine
