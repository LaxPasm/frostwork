--!strict
--[[
	RenderWorkerPool - the client's render worker Actors (PlayerScripts.AIEngineRenderWorkers.
	AIRenderWorker_N, each running a clone of the sibling Script RenderWorker). Owned by
	AIEngineController.

	  * Size follows the population: ceil(agents / NPCsPerClientWorker) workers, at least one while any
	    agent exists, and never more than MaxClientWorkers Actors IN TOTAL. Draining Actors count
	    toward the cap: 3.5 counted only working ones, so it could keep starting Actors while old ones
	    drained.
	  * Population = the ghosts (IsHybrid) in every folder handed to AddAgentFolder. Start adds
	    Workspace.AIEngine.Agents; local agents (M5) add their own folder.
	  * Sticky assignment: a ghost keeps its worker (tag + attribute RenderingWorker) until that worker
	    drains. A draining worker takes no new ghosts and is destroyed once empty. At the cap, a
	    draining worker is put back to work instead of a new one being started.
]]
local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ST_Registry = game:GetService("SharedTableRegistry")

local LocalPlayer = Players.LocalPlayer
local PlayerScripts = LocalPlayer:WaitForChild("PlayerScripts", 30) or error("[RenderWorkerPool] PlayerScripts not found")

local AIEngine = require(script.Parent.Parent)
local AIEngineConfig = AIEngine.Config
local Names = AIEngine.Names
local WORKER_PREFIX = Names.RenderWorkerPrefix
local WORKER_PATTERN = "^" .. WORKER_PREFIX .. "(%d+)$"

export type Loads = { [Actor]: number }

local RenderWorkerPool = {
	Settings = {
		MaxWorkers = math.max(1, AIEngineConfig:Get("MaxClientWorkers") or 4),
		NPCsPerWorker = math.max(1, AIEngineConfig:Get("NPCsPerClientWorker") or 8),
	},
	ActorFolder = nil :: Folder?,
	StatsTable = nil :: SharedTable?,
	DrainingActors = {} :: { [Actor]: boolean },
	AgentFolders = {} :: { Instance },
	_template = nil :: Script?,
}

local nextWorkerSlotId = 1
local freeWorkerSlots: { number } = {}

local function releaseWorkerSlot(actorName: string)
	local slotIndex = tonumber(string.match(actorName, WORKER_PATTERN))
	if slotIndex then
		table.insert(freeWorkerSlots, slotIndex)
		table.sort(freeWorkerSlots)
	end
end

function RenderWorkerPool:Start()
	local actorFolder = PlayerScripts:FindFirstChild(Names.RenderWorkerFolder) :: Folder?
	if not actorFolder then
		local folder = Instance.new("Folder")
		folder.Name = Names.RenderWorkerFolder
		folder.Parent = PlayerScripts
		actorFolder = folder
	end
	self.ActorFolder = actorFolder

	-- Registered before any worker starts: each worker publishes its stats under its own name.
	self.StatsTable = SharedTable.new()
	ST_Registry:SetSharedTable(AIEngine.Keys.ClientStats, self.StatsTable)

	self._template = script.Parent:WaitForChild("RenderWorker", 10) :: Script?
	if not self._template then
		error("[RenderWorkerPool] RenderWorker script not found")
	end
	self:AddAgentFolder(AIEngine.GetAgentsFolder())
end

-- Counts this folder's ghosts toward the population.
function RenderWorkerPool:AddAgentFolder(folder: Instance)
	if not table.find(self.AgentFolders, folder) then
		table.insert(self.AgentFolders, folder)
	end
end

function RenderWorkerPool:CountPopulation(): number
	local n = 0
	for _, folder in ipairs(self.AgentFolders) do
		if folder.Parent then
			for _, child in ipairs(folder:GetChildren()) do
				if child:GetAttribute("IsHybrid") then
					n += 1
				end
			end
		end
	end
	return n
end

function RenderWorkerPool:GetActors(): { Actor }
	local actors = {}
	if self.ActorFolder then
		for _, child in ipairs(self.ActorFolder:GetChildren()) do
			if child:IsA("Actor") then
				table.insert(actors, child)
			end
		end
	end
	return actors
end

-- Ghosts per worker Actor, counted once (callers keep it up to date as they assign).
function RenderWorkerPool:GetLoads(): Loads
	local loads = {}
	for _, actor in ipairs(self:GetActors()) do
		loads[actor] = #CollectionService:GetTagged(actor.Name)
	end
	return loads
end

function RenderWorkerPool:_countWorking(): number
	local n = 0
	for _, actor in ipairs(self:GetActors()) do
		if not self.DrainingActors[actor] then
			n += 1
		end
	end
	return n
end

-- Starts a worker Actor, or returns nil at the cap.
function RenderWorkerPool:StartActor(): Actor?
	if not self.ActorFolder or not self._template or #self:GetActors() >= self.Settings.MaxWorkers then
		return nil
	end
	local slotId
	if #freeWorkerSlots > 0 then
		slotId = table.remove(freeWorkerSlots, 1)
	else
		slotId = nextWorkerSlotId
		nextWorkerSlotId += 1
	end
	local workerName = WORKER_PREFIX .. tostring(slotId)

	local actor = Instance.new("Actor")
	actor.Name = workerName
	actor.Parent = self.ActorFolder

	local workerScript = (self._template :: Script):Clone()
	workerScript.Name = workerName
	workerScript.Parent = actor
	workerScript.Enabled = true
	return actor
end

-- Puts the least-loaded draining worker back to work.
function RenderWorkerPool:_undrainOne(loads: Loads?): Actor?
	local best: Actor? = nil
	local bestLoad = math.huge
	for actor in pairs(self.DrainingActors) do
		if actor.Parent == self.ActorFolder then
			local load = if loads then loads[actor] or 0 else #CollectionService:GetTagged(actor.Name)
			if load < bestLoad then
				best, bestLoad = actor, load
			end
		end
	end
	if best then
		self.DrainingActors[best] = nil
	end
	return best
end

function RenderWorkerPool:DrainActor(actor: Actor)
	if actor and actor.Parent == self.ActorFolder then
		self.DrainingActors[actor] = true
	end
end

function RenderWorkerPool:RemoveActor(actor: Actor)
	if not actor or actor.Parent ~= self.ActorFolder then
		self.DrainingActors[actor] = nil
		return
	end
	for _, ghost in ipairs(CollectionService:GetTagged(actor.Name)) do
		CollectionService:RemoveTag(ghost, actor.Name)
		if ghost:GetAttribute("RenderingWorker") == actor.Name then
			ghost:SetAttribute("RenderingWorker", nil)
		end
	end
	self.DrainingActors[actor] = nil
	if self.StatsTable then
		(self.StatsTable :: any)[actor.Name] = nil
	end
	releaseWorkerSlot(actor.Name)
	actor:Destroy()
end

function RenderWorkerPool:CleanupDrainedActors()
	for actor in pairs(self.DrainingActors) do
		if actor.Parent ~= self.ActorFolder then
			self.DrainingActors[actor] = nil
		elseif #CollectionService:GetTagged(actor.Name) == 0 then
			self:RemoveActor(actor)
		end
	end
end

function RenderWorkerPool:ReconcileWorkerCount()
	if not self.ActorFolder then
		return
	end
	local population = self:CountPopulation()
	local required = if population > 0
		then math.clamp(math.ceil(population / self.Settings.NPCsPerWorker), 1, self.Settings.MaxWorkers)
		else 0
	local working = self:_countWorking()

	if working < required then
		for _ = 1, required - working do
			if not self:_undrainOne() and not self:StartActor() then
				break
			end
		end
	elseif working > required then
		local loads = self:GetLoads()
		for _ = 1, working - required do
			local candidate: Actor? = nil
			local candidateLoad = math.huge
			for actor, load in pairs(loads) do
				if not self.DrainingActors[actor] and load < candidateLoad then
					candidate, candidateLoad = actor, load
				end
			end
			if not candidate then
				break
			end
			self:DrainActor(candidate)
		end
	end
	self:CleanupDrainedActors()
end

-- Gives a ghost a worker. Pass `loads` (GetLoads) when assigning many at once; it is updated here.
function RenderWorkerPool:AssignWorker(ghost: Instance, loads: Loads?)
	if not ghost or not ghost:GetAttribute("IsHybrid") or not self.ActorFolder then
		return
	end
	local folder = self.ActorFolder :: Folder
	local counts: Loads = loads or self:GetLoads()

	-- Sticky: a ghost bound to a live, working worker stays there (only its tags are repaired).
	local boundName = ghost:GetAttribute("RenderingWorker")
	if type(boundName) == "string" then
		local bound = folder:FindFirstChild(boundName)
		if bound and bound:IsA("Actor") and not self.DrainingActors[bound] then
			for actor in pairs(counts) do
				if actor ~= bound and CollectionService:HasTag(ghost, actor.Name) then
					CollectionService:RemoveTag(ghost, actor.Name)
				end
			end
			if not CollectionService:HasTag(ghost, boundName) then
				CollectionService:AddTag(ghost, boundName)
				counts[bound] = (counts[bound] or 0) + 1
			end
			return
		end
	end

	-- Least-loaded working worker; a new one if that is full and the cap allows; else any draining one.
	local target: Actor? = nil
	local targetLoad = math.huge
	for actor, load in pairs(counts) do
		if not self.DrainingActors[actor] and (load < targetLoad or (load == targetLoad and target and actor.Name < target.Name)) then
			target, targetLoad = actor, load
		end
	end
	if not target or targetLoad >= self.Settings.NPCsPerWorker then
		local started = self:StartActor()
		if started then
			target = started
			counts[started] = 0
		end
	end
	if not target then
		target = self:_undrainOne(counts)
	end
	if not target then
		warn("[RenderWorkerPool] no render worker for", ghost.Name)
		return
	end

	for actor in pairs(counts) do
		if CollectionService:HasTag(ghost, actor.Name) then
			CollectionService:RemoveTag(ghost, actor.Name)
			counts[actor] -= 1
		end
	end
	CollectionService:AddTag(ghost, target.Name)
	ghost:SetAttribute("RenderingWorker", target.Name)
	counts[target] = (counts[target] or 0) + 1
end

return RenderWorkerPool
