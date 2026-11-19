--[[
	AgentSpawner - spawns, despawns and freezes agents (was Modules.Registry in 3.5; renamed so it
	is never confused with FGF's Registry). Main VM only; AIEngineService is the public entry point.

	Spawn: the behaviour named by args.Behavior (default "HybridRig") builds the agent, which gets a
	Maid owning its connections and the agent itself. Death: when a hybrid agent's Health attribute
	(or a Humanoid agent's health) reaches 0 it is tagged AIDying, its worker drops its path state,
	and it despawns on the next resumption point (clients play the 1.8 s death fade meanwhile).
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SharedTableRegistry = game:GetService("SharedTableRegistry")

local AIEngine = require(ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("Packages"):WaitForChild("AIEngine"))
local Tags = AIEngine.Tags
local ServerPackage = script.Parent
local Actors = ServerPackage:WaitForChild(AIEngine.Names.ActorsFolder, 10)
	or error("[AgentSpawner] AIEngineServer.Actors not found")

local Maid = require(AIEngine.Packages:WaitForChild("Maid"))
local BehaviorLoader = require(ServerPackage:WaitForChild("BehaviorLoader"))
local AgentEvents = require(AIEngine.Package:WaitForChild("Agents"):WaitForChild("AgentEvents"))

local DEFAULT_BEHAVIOR = "HybridRig"

local AgentSpawner = {}
AgentSpawner.Maids = setmetatable({}, { __mode = "k" }) :: any

local function onDeath(NPC: Instance)
	-- Health:Kill already marked Dead and fired NPCDied; anything else that took health to 0 (a Humanoid
	-- dying, game code setting the attribute) is reported here, on the main VM.
	if NPC:GetAttribute("Dead") ~= true then
		NPC:SetAttribute("Dead", true)
		AgentEvents.NPCDied:Fire(NPC, "Health", nil)
	end
	NPC:AddTag(Tags.Dying)

	local WorkerName = NPC:GetAttribute("Worker")
	local Worker = WorkerName and Actors:FindFirstChild(WorkerName)
	if Worker and Worker:IsA("Actor") then
		Worker:SendMessage("WipePathing", NPC:GetAttribute("UUID"))
	end

	task.defer(function()
		AgentEvents.NPCDespawned:Fire(NPC, "Despawned")
		AgentSpawner:DespawnAI(NPC)
	end)
end

function AgentSpawner:SpawnAI(Character: Model, Position: Vector3, TruePosition: boolean, Args: { [string]: any }?)
	if not (Character and Position) then
		return nil
	end

	local BehaviorName = (Args and Args.Behavior) or DEFAULT_BEHAVIOR
	local BehaviorModule = BehaviorLoader.Get(BehaviorName)
	if not BehaviorModule then
		error(`[AgentSpawner] no behaviour "{BehaviorName}" (AIEngineServer.Behaviors or GameServer.AIBehaviors) for "{Character.Name}"`)
	end

	local npcMaid = Maid.New()

	local NPC = BehaviorModule:Spawn(Character, Position, TruePosition, Args, npcMaid)
	if not NPC then
		npcMaid:CleanUp()
		return nil
	end
	local Humanoid = NPC:FindFirstChildOfClass("Humanoid")
	local IsHybrid = NPC:GetAttribute("IsHybrid")

	-- Ensure Health is initialized
	if IsHybrid and NPC:GetAttribute("Health") == nil then
		NPC:SetAttribute("Health", 100)
	end

	AgentSpawner.Maids[NPC] = npcMaid
	npcMaid:Track(NPC)
	-- However the agent goes (despawn, death, a direct Destroy): release its Maid entry and data row,
	-- and tell its worker to drop its mover (3.5 leaked all three unless DespawnAI ran, and leaked the
	-- worker's mover every time).
	npcMaid:Track(NPC.Destroying:Connect(function()
		local workerName = NPC:GetAttribute("Worker")
		local worker = workerName and Actors:FindFirstChild(workerName)
		if worker and worker:IsA("Actor") then
			worker:SendMessage("WipePathing", NPC:GetAttribute("UUID"), false, NPC)
		end
		local data = SharedTableRegistry:GetSharedTable(AIEngine.Keys.Agents)
		if data and data[NPC.Name] then
			data[NPC.Name] = nil
		end
		if AgentSpawner.Maids[NPC] == npcMaid then
			AgentSpawner.Maids[NPC] = nil
			npcMaid:CleanUp()
		end
	end))

	if IsHybrid then
		npcMaid:Track(NPC:GetAttributeChangedSignal("Health"):Connect(function()
			local health = NPC:GetAttribute("Health")
			if type(health) == "number" and health <= 0 and not NPC:HasTag(Tags.Despawning) then
				onDeath(NPC)
			end
		end))
	elseif Humanoid then
		npcMaid:Track(Humanoid.HealthChanged:Connect(function(Health: number)
			if Health <= 0 and not NPC:HasTag(Tags.Despawning) then
				onDeath(NPC)
			end
		end))
	end

	return NPC
end

function AgentSpawner:DespawnAI(Character: Instance)
	if Character and Character:HasTag(Tags.Agent) and Character:GetAttribute("Class") then
		local behavior = BehaviorLoader.Get(Character:GetAttribute("Class"))
		if behavior then
			behavior:Despawn(Character)
		end

		local maid = AgentSpawner.Maids[Character]
		if maid then
			AgentSpawner.Maids[Character] = nil
			maid:CleanUp()
		end
	end
end

function AgentSpawner:StasisAI(Character: Instance, StasisActive: boolean, HardStasis: boolean?)
	if Character and StasisActive ~= nil and Character:GetAttribute("Class") then
		if
			Character:HasTag(Tags.Persistent)
			or (Character:HasTag(Tags.Stasis) and StasisActive)
			or (not Character:HasTag(Tags.Stasis) and not StasisActive)
		then
			return
		end

		local behavior = BehaviorLoader.Get(Character:GetAttribute("Class"))
		if behavior then
			behavior:StasisAI(Character, StasisActive, HardStasis)
		end
		-- Workers skip an agent in stasis, but its mover would finish the path it is on: drop it
		-- (3.5 kept walking). The behaviour makes a new mover when stasis ends.
		if StasisActive then
			local workerName = Character:GetAttribute("Worker")
			local worker = workerName and Actors:FindFirstChild(workerName)
			if worker and worker:IsA("Actor") then
				worker:SendMessage("WipePathing", Character:GetAttribute("UUID"), false, Character)
			end
		end
	end
end

-- Load every behaviour now (main VM), so a broken behaviour shows up at boot, not at first spawn.
BehaviorLoader.GetAll()

return AgentSpawner
