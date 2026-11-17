--[[
	AIWorkerPool - the server's worker Actors (AIEngineServer.Actors.AIWorker_N, each running a clone of
	the disabled Script template AIEngineServer.AIWorker). Sticky assignment: an agent keeps its worker
	(tag AIWorker_N + attribute Worker) until that worker drains; AIEngineService scales the pool.

	Scaling (AIEngineService, every RebalanceInterval): ScaleTo(n) starts workers up to n, or marks the
	least-loaded extras as draining. A draining worker takes no new agents, and DistributeLoad moves its
	agents to the others on the same pass (a handoff: the old worker drops its mover state); the empty
	worker is then removed by CleanupDrainedActors. The last worker is never removed while it runs
	agents. MaxWorkers / MinWorkers / NPCsPerWorker are read from AIEngineConfig on every scaling pass.
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local AIEngine = require(ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("Packages"):WaitForChild("AIEngine"))
local ServerPackage = script.Parent
local Names = AIEngine.Names
local WORKER_PREFIX = Names.WorkerPrefix
local WORKER_PATTERN = "^" .. WORKER_PREFIX .. "(%d+)$"

-- Made by AIEngineService:Setup if missing.
local ActorFolder = ServerPackage:WaitForChild(Names.ActorsFolder, 10)
	or error("[AIWorkerPool] AIEngineServer.Actors not found")

local function GetWorkerScriptTemplate()
	return ServerPackage:FindFirstChild("AIWorker")
end

local AIEngineConfig = AIEngine.Config
local WorkerModule = {
	ActorData = {},
	DrainingActors = {},
	Settings = {
		MaxWorkers = AIEngineConfig:Get("MaxWorkers"),
		-- Warm-pool floor: workers kept alive at zero load so new waves never hit a cold
		-- (un-decoded) worker. Clamped to MaxWorkers; see AIEngineService rebalance loop.
		MinWorkers = math.clamp(AIEngineConfig:Get("MinWorkers") or 0, 0, AIEngineConfig:Get("MaxWorkers") or 6),
		NPCsPerWorker = math.max(1, AIEngineConfig:Get("NPCsPerWorker") or 8),
	},
}

-- Settings are read live, so AIEngineConfig:Set on the main VM takes effect on the next pass.
local function refreshSettings(module)
	local maxWorkers = math.max(1, AIEngineConfig:Get("MaxWorkers") or 6)
	module.Settings.MaxWorkers = maxWorkers
	module.Settings.MinWorkers = math.clamp(AIEngineConfig:Get("MinWorkers") or 0, 0, maxWorkers)
	module.Settings.NPCsPerWorker = math.max(1, AIEngineConfig:Get("NPCsPerWorker") or 8)
end

local nextWorkerSlotId = 1
local freeWorkerSlots = {}

local function isNpcWorkerActor(actor: Instance): boolean
	return actor:IsA("Actor") and string.match(actor.Name, WORKER_PATTERN) ~= nil
end

local function ReleaseWorkerSlot(actorName: string)
	local slotIndex = tonumber(string.match(actorName, WORKER_PATTERN))
	if slotIndex then
		table.insert(freeWorkerSlots, slotIndex)
		table.sort(freeWorkerSlots)
	end
end

local function CountNonDrainingWorkers(module)
	local n = 0
	for _, worker in ipairs(ActorFolder:GetChildren()) do
		if isNpcWorkerActor(worker) and not module.DrainingActors[worker] then
			n += 1
		end
	end
	return n
end

local function stripNpcWorkerTags(npc: Model)
	for _, w in ipairs(ActorFolder:GetChildren()) do
		if isNpcWorkerActor(w) and CollectionService:HasTag(npc, w.Name) then
			CollectionService:RemoveTag(npc, w.Name)
		end
	end
end

local function pickLeastLoadedWorkerName(workerLoadCounts: { [string]: number }): string?
	local bestName: string? = nil
	local bestLoad = math.huge
	for name, load in pairs(workerLoadCounts) do
		if load < bestLoad then
			bestLoad = load
			bestName = name
		elseif load == bestLoad and (not bestName or name < bestName) then
			bestName = name
		end
	end
	return bestName
end

-- Repair tags to match sticky `Worker` attribute; handoff-wipe stray worker tags only.
function WorkerModule:_ensureStickyWorkerBinding(npc: Model, boundName: string)
	local uuid = npc:GetAttribute("UUID")
	for _, w in ipairs(ActorFolder:GetChildren()) do
		if isNpcWorkerActor(w) and w.Name ~= boundName and CollectionService:HasTag(npc, w.Name) then
			if uuid then
				w:SendMessage("WipePathing", uuid, true)
			end
			CollectionService:RemoveTag(npc, w.Name)
		end
	end
	if not CollectionService:HasTag(npc, boundName) then
		CollectionService:AddTag(npc, boundName)
	end
end

function WorkerModule:_pickLeastLoadedWorker(): Actor?
	local best: Actor? = nil
	local bestLoad = math.huge
	for _, worker in ipairs(ActorFolder:GetChildren()) do
		if isNpcWorkerActor(worker) and not self.DrainingActors[worker] then
			local loadCount = #CollectionService:GetTagged(worker.Name)
			if loadCount < bestLoad then
				bestLoad = loadCount
				best = worker
			elseif loadCount == bestLoad and (not best or worker.Name < best.Name) then
				best = worker
			end
		end
	end
	return best
end

-- Move npc to targetWorker: tell prior workers to release path state (handoff mode),
-- then retag. Handoff uses AgentMover:HandoffTeardown (no MovementState Idle)
-- plus a global follower registry so two workers never tween the same ghost.
function WorkerModule:_assignNpcToWorker(npc: Model, targetWorker: Actor)
	local uuid = npc:GetAttribute("UUID")
	local curAttr = npc:GetAttribute("Worker")
	for _, w in ipairs(ActorFolder:GetChildren()) do
		if isNpcWorkerActor(w) and w ~= targetWorker then
			if CollectionService:HasTag(npc, w.Name) or curAttr == w.Name then
				if uuid then
					w:SendMessage("WipePathing", uuid, true)
				end
			end
		end
	end
	stripNpcWorkerTags(npc)
	CollectionService:AddTag(npc, targetWorker.Name)
	npc:SetAttribute("Worker", targetWorker.Name)
end

function WorkerModule:StartActor(distributeLoad: boolean)
	if CountNonDrainingWorkers(self) >= self.Settings.MaxWorkers then
		return
	end

	local slotId
	if #freeWorkerSlots > 0 then
		slotId = table.remove(freeWorkerSlots, 1)
	else
		slotId = nextWorkerSlotId
		nextWorkerSlotId += 1
	end

	local WorkerScriptTemplate = GetWorkerScriptTemplate()
	if not WorkerScriptTemplate then
		warn("[AIWorkerPool] AIEngineServer.AIWorker template not found")
		table.insert(freeWorkerSlots, slotId)
		table.sort(freeWorkerSlots)
		return
	end

	local workerName = WORKER_PREFIX .. tostring(slotId)
	local clone = Instance.new("Actor")
	clone.Name = workerName
	clone.Parent = ActorFolder

	local workerScript = WorkerScriptTemplate:Clone()
	workerScript.Name = workerName
	workerScript.Parent = clone
	workerScript.Enabled = true

	self.ActorData[clone] = { StartTime = time() }
	self.DrainingActors[clone] = nil

	return clone
end

function WorkerModule:DistributeLoad()
	local AI_Pool = CollectionService:GetTagged(AIEngine.Tags.Agent)
	local Workers = {}
	for _, child in ipairs(ActorFolder:GetChildren()) do
		if isNpcWorkerActor(child) then
			table.insert(Workers, child)
		end
	end
	if #Workers == 0 then
		return
	end

	local workerLoadCounts = {}
	local workerByName = {}
	for _, worker in ipairs(Workers) do
		if not self.DrainingActors[worker] then
			workerLoadCounts[worker.Name] = 0
			workerByName[worker.Name] = worker
		end
	end

	local unassigned = {}

	for _, npc: Model in ipairs(AI_Pool) do
		local assignedWorkerName = npc:GetAttribute("Worker")
		local validAssignedWorker = assignedWorkerName and workerByName[assignedWorkerName]

		if validAssignedWorker and CollectionService:HasTag(npc, assignedWorkerName) then
			workerLoadCounts[assignedWorkerName] += 1
		else
			table.insert(unassigned, npc)
		end
	end

	for _, npc: Model in ipairs(unassigned) do
		local leastLoadedName = pickLeastLoadedWorkerName(workerLoadCounts)

		if leastLoadedName then
			local target = workerByName[leastLoadedName]
			self:_assignNpcToWorker(npc, target)
			workerLoadCounts[leastLoadedName] += 1
		end
	end
end

-- Start or drain workers until requiredWorkers are active. Drained workers are removed by
-- CleanupDrainedActors once their last agent leaves. (Moved here from the 3.5 AIEngineService loop.)
function WorkerModule:ScaleTo(requiredWorkers: number)
	refreshSettings(self)
	requiredWorkers = math.clamp(requiredWorkers, 0, self.Settings.MaxWorkers)
	local active = CountNonDrainingWorkers(self)
	if active < requiredWorkers then
		for _i = 1, requiredWorkers - active do
			self:StartActor(false)
		end
	elseif active > requiredWorkers then
		local marked = {}
		for _i = 1, active - requiredWorkers do
			local candidate: Actor? = nil
			local candidateLoad = math.huge
			for _, worker in ipairs(ActorFolder:GetChildren()) do
				if isNpcWorkerActor(worker) and not self.DrainingActors[worker] and not marked[worker] then
					local load = #CollectionService:GetTagged(worker.Name)
					if load < candidateLoad then
						candidate = worker
						candidateLoad = load
					end
				end
			end
			if not candidate then
				break
			end
			marked[candidate] = true
			self:DrainActor(candidate)
		end
	end
end

-- Back-compat: assignment is sticky; only invalid/missing bindings are fixed (same as DistributeLoad).
function WorkerModule:RebalanceAssignments()
	self:DistributeLoad()
end

function WorkerModule:AssignWorker(npc: Model)
	if not npc or not npc:HasTag(AIEngine.Tags.Agent) then
		return
	end
	refreshSettings(self)

	-- Sticky: never move NPCs that are already bound to a live, non-draining worker.
	local boundName = npc:GetAttribute("Worker")
	if type(boundName) == "string" then
		local boundActor = ActorFolder:FindFirstChild(boundName)
		if boundActor and isNpcWorkerActor(boundActor) and not self.DrainingActors[boundActor] then
			self:_ensureStickyWorkerBinding(npc, boundName)
			return
		end
	end

	local npcWorkerCount = 0
	for _, child in ipairs(ActorFolder:GetChildren()) do
		if isNpcWorkerActor(child) then
			npcWorkerCount += 1
		end
	end
	if npcWorkerCount == 0 then
		self:StartActor(false)
	end

	local targetWorker = self:_pickLeastLoadedWorker()
	if not targetWorker then
		targetWorker = self:StartActor(false)
	elseif CountNonDrainingWorkers(self) < self.Settings.MaxWorkers then
		local cap = self.Settings.NPCsPerWorker
		if #CollectionService:GetTagged(targetWorker.Name) >= cap then
			local spawned = self:StartActor(false)
			if spawned then
				targetWorker = spawned
			end
		end
	end

	if targetWorker then
		self:_assignNpcToWorker(npc, targetWorker)
	end
end

function WorkerModule:DrainActor(actor: Actor)
	if not actor or not ActorFolder:FindFirstChild(actor.Name) then
		return
	end

	self.DrainingActors[actor] = true
end

function WorkerModule:CleanupDrainedActors()
	for actor in pairs(self.DrainingActors) do
		if not ActorFolder:FindFirstChild(actor.Name) then
			self.DrainingActors[actor] = nil
			self.ActorData[actor] = nil
		elseif #CollectionService:GetTagged(actor.Name) <= 0 then
			self:RemoveActor(actor)
		end
	end
end

function WorkerModule:RemoveActor(actor: Actor): boolean
	if not actor or actor.Parent ~= ActorFolder then
		self.DrainingActors[actor] = nil
		return false
	end

	local workerDependants = CollectionService:GetTagged(actor.Name)
	local npcWorkerTotal = 0
	for _, w in ipairs(ActorFolder:GetChildren()) do
		if isNpcWorkerActor(w) then
			npcWorkerTotal += 1
		end
	end

	if #workerDependants > 0 and (npcWorkerTotal - 1) <= 0 then
		-- The last worker still runs agents: keep it, and stop draining it (3.5 kept it draining and
		-- warned again every RebalanceInterval).
		self.DrainingActors[actor] = nil
		return false
	end

	for _, npc in ipairs(workerDependants) do
		CollectionService:RemoveTag(npc, actor.Name)
		if npc:GetAttribute("Worker") == actor.Name then
			npc:SetAttribute("Worker", nil)
		end
	end

	self.ActorData[actor] = nil
	self.DrainingActors[actor] = nil
	ReleaseWorkerSlot(actor.Name)

	actor:Destroy()
	return true
end

-- { Workers, Draining, Agents, PerWorker = { [name]: agents } } for debug tools and tests.
function WorkerModule:GetStats()
	local perWorker = {}
	local workers, draining, agents = 0, 0, 0
	for _, worker in ipairs(ActorFolder:GetChildren()) do
		if isNpcWorkerActor(worker) then
			workers += 1
			if self.DrainingActors[worker] then
				draining += 1
			end
			local load = #CollectionService:GetTagged(worker.Name)
			perWorker[worker.Name] = load
			agents += load
		end
	end
	return { Workers = workers, Draining = draining, Agents = agents, PerWorker = perWorker }
end

return WorkerModule
