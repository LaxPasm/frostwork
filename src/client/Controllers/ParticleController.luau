--!strict

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Client = Players.LocalPlayer

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local EngineFolder = FrostworkStorage:WaitForChild("ParticleEngine")
local UIComponents = FrostworkStorage:WaitForChild("Components"):WaitForChild("UIComponents")
local ParticleTester = require(UIComponents:WaitForChild("ParticleTester"))

local publicApiModule: typeof(require(EngineFolder:WaitForChild("PublicAPI")))? = nil

local function getPublicAPI()
	if not publicApiModule then
		publicApiModule = require(EngineFolder:WaitForChild("PublicAPI"))
	end
	return publicApiModule
end

local BRIDGE_FOLDER_NAME = "ParticleEngineBridge"
local WAIT_READY_SECONDS = 30

local ParticleController = {
	Category = "Controllers",
	Priority = 5,
	_registry = nil :: any,
}

local function ensureBridge(): Folder
	local bridge = EngineFolder:FindFirstChild(BRIDGE_FOLDER_NAME)
	if not bridge then
		bridge = Instance.new("Folder")
		bridge.Name = BRIDGE_FOLDER_NAME
		bridge.Parent = EngineFolder
	end

	local request = bridge:FindFirstChild("RunnerRequest")
	if not request then
		request = Instance.new("BindableFunction")
		request.Name = "RunnerRequest"
		request.Parent = bridge
	end

	local ready = bridge:FindFirstChild("RunnerReady")
	if not ready then
		ready = Instance.new("BoolValue")
		ready.Name = "RunnerReady"
		ready.Value = false
		ready.Parent = bridge
	end

	local stats = bridge:FindFirstChild("RunnerStats")
	if not stats then
		stats = Instance.new("BindableFunction")
		stats.Name = "RunnerStats"
		stats.Parent = bridge
	end

	return bridge :: Folder
end

local function ensureRunnerActor(payload: Instance): (Actor, LocalScript)
	local actor = payload:FindFirstChild("ParticleEngineWorker")
	if not actor or not actor:IsA("Actor") then
		actor = Instance.new("Actor")
		actor.Name = "ParticleEngineWorker"
		actor.Parent = payload
	end

	local runner = actor:FindFirstChild("Runner")
		or payload:FindFirstChild("Runner")
		or payload:WaitForChild("Runner")

	if not runner:IsA("LocalScript") then
		error("[ParticleController]: Runner must be a LocalScript")
	end

	if runner.Parent ~= actor then
		runner.Parent = actor
	end

	return actor :: Actor, runner :: LocalScript
end

local function installPayload()
	ensureBridge()

	local playerScripts = Client:WaitForChild("PlayerScripts")
	if playerScripts:FindFirstChild("ParticleEngine") then
		return
	end

	local template = EngineFolder:FindFirstChild("Payload")
	if not template then
		warn(
			"[ParticleController]: Payload template missing under ParticleEngine — restore via Azul sync (Payload was likely moved in a prior session)"
		)
		return
	end

	local payload = template:Clone()
	local actor, runner = ensureRunnerActor(payload)

	if runner.Enabled then
		runner.Enabled = false
	end

	payload.Name = "ParticleEngine"
	payload.Parent = playerScripts

	runner.Enabled = true
	actor.Parent = payload

	local bridge = EngineFolder:WaitForChild(BRIDGE_FOLDER_NAME)
	local ready = bridge:WaitForChild("RunnerReady") :: BoolValue
	local deadline = os.clock() + WAIT_READY_SECONDS

	-- One-time boot wait: spins until the Runner Actor signals ready or the deadline expires.
	-- This is NOT a game loop — it runs once during controller startup and the deadline
	-- prevents an infinite hang if the Runner fails to initialize.
	while not ready.Value and os.clock() < deadline do
		task.wait(0.05)
	end

	if not ready.Value then
		warn("[ParticleController]: Runner did not become ready in time")
	end
end

function ParticleController:Init(registry: any)
	self._registry = registry
	ensureBridge()
end

function ParticleController:Start()
	installPayload()

	if self._registry then
		ParticleTester.Bind(self._registry)
	end

end

function ParticleController:GetPublicAPI()
	return getPublicAPI()
end

return ParticleController
