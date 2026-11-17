--!strict
--!optimize 2
--[[
	Front-facing particle engine API. Validates config and forwards requests to the
	Actor runner in PlayerScripts/ParticleEngine via a BindableFunction bridge.

	```lua
	local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
	local PublicAPI = require(FrostworkStorage.ParticleEngine.PublicAPI)

	local ok = PublicAPI.CreateEmitter("FireTrail", {
		Parent = someGuiFrame,
		Color = ColorSequence.new(Color3.new(1, 0, 0), Color3.new(1, 1, 0)),
		Rate = 8,
		Enabled = true,
	})
	```
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local EngineFolder = FrostworkStorage:WaitForChild("ParticleEngine")

local BRIDGE_FOLDER_NAME = "ParticleEngineBridge"

local function ensureBridge(): Folder
	local bridge = EngineFolder:FindFirstChild(BRIDGE_FOLDER_NAME)
	if not bridge then
		bridge = Instance.new("Folder")
		bridge.Name = BRIDGE_FOLDER_NAME
		bridge.Parent = EngineFolder
	end

	if not bridge:FindFirstChild("RunnerRequest") then
		local request = Instance.new("BindableFunction")
		request.Name = "RunnerRequest"
		request.Parent = bridge
	end

	if not bridge:FindFirstChild("RunnerReady") then
		local ready = Instance.new("BoolValue")
		ready.Name = "RunnerReady"
		ready.Value = false
		ready.Parent = bridge
	end

	if not bridge:FindFirstChild("RunnerStats") then
		local stats = Instance.new("BindableFunction")
		stats.Name = "RunnerStats"
		stats.Parent = bridge
	end

	return bridge :: Folder
end

local BridgeFolder = ensureBridge()
local RequestFunction = BridgeFolder:WaitForChild("RunnerRequest") :: BindableFunction
local ReadyValue = BridgeFolder:WaitForChild("RunnerReady") :: BoolValue
local StatsFunction = BridgeFolder:WaitForChild("RunnerStats") :: BindableFunction

local Serialize = require(EngineFolder:WaitForChild("Serialize"))

export type RunnerResponse = {
	success: boolean,
	data: any?,
	error: string?,
}

export type EngineStats = {
	queueLength: number,
	emitterCount: number,
	particleCount: number,
	poolAvailable: number,
	poolActive: number,
}

export type EmitterConfig = { [string]: any }

local PublicAPI = {}

local function isRunnerReady(): boolean
	return ReadyValue.Value == true
end

local function sendRequest(action: string, payload: { [string]: any }): (boolean, any?)
	if not isRunnerReady() then
		return false, "Particle engine runner is not ready yet"
	end

	local ok, responseOrErr = pcall(function()
		return RequestFunction:Invoke({
			action = action,
			payload = payload,
		})
	end)

	if not ok then
		return false, responseOrErr
	end

	local response = responseOrErr :: RunnerResponse
	if typeof(response) == "table" and response.success then
		return true, response.data
	end

	if typeof(response) == "table" then
		return false, response.error or "Runner reported failure"
	end

	return false, "Unexpected runner response"
end

function PublicAPI.CreateEmitter(emitterId: string, config: EmitterConfig): (boolean, any?)
	local payload, err = Serialize.normalizeEmitterPayload(emitterId, config)
	if not payload then
		return false, err
	end

	return sendRequest("CreateEmitter", payload)
end

function PublicAPI.UpdateEmitter(emitterId: string, updates: EmitterConfig): (boolean, any?)
	if typeof(updates) ~= "table" then
		return false, "Update payload must be a table"
	end

	local payload, err = Serialize.normalizeEmitterPayload(emitterId, updates)
	if not payload then
		return false, err
	end

	return sendRequest("UpdateEmitter", payload)
end

function PublicAPI.DestroyEmitter(emitterId: string): (boolean, any?)
	if typeof(emitterId) ~= "string" or emitterId == "" then
		return false, "Emitter id must be a non-empty string"
	end

	return sendRequest("DestroyEmitter", { emitterId = emitterId })
end

function PublicAPI.EmitBurst(emitterId: string, amount: number?): (boolean, any?)
	if typeof(emitterId) ~= "string" or emitterId == "" then
		return false, "Emitter id must be a non-empty string"
	end

	if amount ~= nil and typeof(amount) ~= "number" then
		return false, "Burst amount must be a number when provided"
	end

	return sendRequest("EmitBurst", {
		emitterId = emitterId,
		amount = amount or 1,
	})
end

function PublicAPI.GetStats(): (boolean, EngineStats | string)
	if not isRunnerReady() then
		return false, "Particle engine runner is not ready yet"
	end

	local ok, statsOrErr = pcall(function()
		return StatsFunction:Invoke()
	end)

	if not ok then
		return false, statsOrErr
	end

	if typeof(statsOrErr) == "table" then
		return true, statsOrErr :: EngineStats
	end

	return false, "Unexpected stats response"
end

function PublicAPI.IsReady(): boolean
	return isRunnerReady()
end

return PublicAPI
