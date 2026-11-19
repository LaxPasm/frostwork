----------------------------------------------------------------------
--  AIWorker  •  one server worker Actor (AIEngineServer.Actors.AIWorker_N)
--  Cloned and enabled by AIWorkerPool:StartActor; this template stays disabled.
--  Runs every agent tagged with this script's name, WorkerHz times a second (AIEngineConfig):
--  each behaviour's UpdateAsync in parallel, then UpdateSync serially.
--  (WorkerActor.lua, optimised 19-Jul-2025; 4.0 M2: WorkerHz honoured, one class/skip check per
--  agent per tick, events relayed to the main VM.)
----------------------------------------------------------------------

local RunService         = game:GetService("RunService")
local CollectionService  = game:GetService("CollectionService")
local ReplicatedStorage  = game:GetService("ReplicatedStorage")
local SharedTableRegistry = game:GetService("SharedTableRegistry")

local HasTag   = CollectionService.HasTag
local GetTagged= CollectionService.GetTagged

local AIEngine = require(ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("Packages"):WaitForChild("AIEngine"))
local Tags = AIEngine.Tags

--// Folders ----------------------------------------------------------
local AI_Workspace  = AIEngine.WaitAgentsFolder(30)
	or error("[AIWorker] Workspace.AIEngine.Agents not found")
local ServerPackage = AIEngine.GetServerPackage()

--// Events: this VM's AgentEvents forward to the main VM -------------
local AgentEvents = require(AIEngine.Package:WaitForChild("Agents"):WaitForChild("AgentEvents"))
local relay = ServerPackage:WaitForChild("AgentEventRelay", 10)
if relay and relay:IsA("BindableEvent") then
	AgentEvents.UseRelay(relay)
else
	warn("[AIWorker] AIEngineServer.AgentEventRelay missing; this worker's events stay in its own VM")
end

--// Behaviour cache --------------------------------------------------
-- Engine behaviours (AIEngineServer.Behaviors) + the game's (GameServer.AIBehaviors), loaded once per VM.
local LoadedBehaviors = require(ServerPackage:WaitForChild("BehaviorLoader")).GetAll()

--// Nav graphs: decode, and re-decode after a rebake -----------------
-- Waits for the region index (AIEngine/NavGraph) and decodes every region, chunked across frames, then
-- keeps watching its Version: a rebake (NavGraphBaker:Build) is picked up within a few seconds. Until a
-- region is decoded, paths in it go to PathfindingService.
local AIEngineConfig = AIEngine.Config
local Navigation = AIEngine.Package:WaitForChild("Navigation")
local NavGraph = require(Navigation:WaitForChild("NavGraph", 10))
local PathRouter = require(Navigation:WaitForChild("PathRouter", 10))
task.defer(function()
	if AIEngineConfig:Get("CustomPathEnabled") ~= true then
		return -- no custom graph is ever baked
	end
	local started = os.clock()
	local seen = nil
	while script.Parent do
		local _, version = NavGraph.ReadIndex()
		if version and version ~= seen then
			PathRouter._prewarm()
			seen = version
		end
		-- every second for the first minute, then every 5 s
		task.wait(if os.clock() - started < 60 then 1 else 5)
	end
end)

--// Constants --------------------------------------------------------
local targetHzRaw = AIEngineConfig:Get("WorkerHz")
local targetHz = if type(targetHzRaw) == "number" and targetHzRaw == targetHzRaw then math.max(1, targetHzRaw) else 20
local RNG = Random.new()
local hzJittered = math.clamp(targetHz + RNG:NextNumber(-0.5, 0.5), 0.5, 120)
local INTERVAL = 1 / hzJittered -- slight jitter so workers don't tick in lockstep

----------------------------------------------------------------------
--  Message: drop an agent's path state (death, despawn, or a handoff to another worker)
--  WipePathing(uuid, isHandoff?, agent?) - the agent itself is sent when it is being destroyed,
--  because a destroyed instance can no longer be found by its UUID tag.
----------------------------------------------------------------------
script:GetActor():BindToMessage("WipePathing", function(uuid: string?, isHandoff: boolean?, agent: Instance?)
	local npc = if typeof(agent) == "Instance" then agent elseif uuid then GetTagged(CollectionService, uuid)[1] else nil
	if not npc then
		return
	end

	local class = npc:GetAttribute("Class")
	local bhv = class and LoadedBehaviors[class]
	if bhv then
		bhv:WipePathfindingData(npc, isHandoff == true)
	end
end)

----------------------------------------------------------------------
--  Heartbeat loop (parallel context)
----------------------------------------------------------------------
local lastTick = os.clock()
local lastStatsPublish = 0

-- Per tick: the agents to run and their behaviour (nil = skip), filled in the parallel phase and
-- reused in the serial phase, so each agent costs 3 HasTag + 2 GetAttribute per tick, not twice that.
local tickBehaviors: { any } = {}

RunService.Heartbeat:ConnectParallel(function()
	local now = os.clock()
	local dt = now - lastTick
	if dt < INTERVAL then
		return -- not this worker's tick yet (WorkerHz)
	end
	lastTick = now

	------------------------------------------------------------------
	-- 1) async phase (senses, heavy logic)  -------------------------
	debug.profilebegin("AIWorker_Async")
	local pool = GetTagged(CollectionService, script.Name)
	table.clear(tickBehaviors)
	for i = 1, #pool do
		local npc = pool[i]
		local bhv = nil
		if not (HasTag(CollectionService, npc, Tags.Stasis)
			or HasTag(CollectionService, npc, Tags.Dying)
			or HasTag(CollectionService, npc, Tags.Despawning)
			or npc:GetAttribute("Status") ~= nil)
		then
			local class = npc:GetAttribute("Class")
			bhv = class and LoadedBehaviors[class]
			if bhv then
				bhv:UpdateAsync(npc, dt)
			end
		end
		tickBehaviors[i] = bhv or false
	end
	debug.profileend()

	------------------------------------------------------------------
	-- 2) sync phase (movement, attributes) --------------------------
	task.synchronize()

	debug.profilebegin("AIWorker_Sync")
	for i = 1, #pool do
		local npc = pool[i]

		-- fast despawn path
		if HasTag(CollectionService, npc, Tags.Despawning) then
			local class = npc:GetAttribute("Class")
			local despawnBhv = class and LoadedBehaviors[class]
			if despawnBhv then
				despawnBhv:WipePathfindingData(npc, false)
			end
			npc:Destroy()
			continue
		end

		local bhv = tickBehaviors[i]
		if bhv and npc.Parent then
			bhv:UpdateSync(npc, dt)
		end
	end
	debug.profileend()

	-- Publish this worker's pathfinding stats for the debug tools (serial phase, about 1 Hz).
	if now - lastStatsPublish > 1 then
		lastStatsPublish = now
		PathRouter.PublishStats(script.Name)
	end
end)
