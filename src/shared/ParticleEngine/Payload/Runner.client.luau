--!strict
--!optimize 2
--[[
	Client Actor worker: drains PublicAPI requests on a parallel Heartbeat step and
	applies emitter creates/updates/emissions on the main thread.
]]

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local EngineFolder = FrostworkStorage:WaitForChild("ParticleEngine")
local BridgeFolder = EngineFolder:WaitForChild("ParticleEngineBridge")
local RequestFunction = BridgeFolder:WaitForChild("RunnerRequest") :: BindableFunction
local ReadyValue = BridgeFolder:WaitForChild("RunnerReady") :: BoolValue
local StatsFunction = BridgeFolder:WaitForChild("RunnerStats") :: BindableFunction

-- Payload is cloned into PlayerScripts; Serialize stays in ReplicatedStorage.
local PayloadFolder = script.Parent.Parent

local Serialize = require(EngineFolder:WaitForChild("Serialize"))
local ParticlePool = require(PayloadFolder:WaitForChild("ParticlePool"))
local ParticleEmitterConstructor = require(PayloadFolder:WaitForChild("ParticleEmitter"))

-- Safe range: 64–128 mobile / 256–512 PC. Caps the BindableFunction inbox to prevent runaway memory growth under load.
local MAX_QUEUE_LENGTH = 256
-- Safe range: 16–32 mobile / 64–128 PC. Limits how many queued requests are drained per Heartbeat step.
local MAX_REQUESTS_PER_STEP = 64
-- Safe range: 8–12 mobile / 16–32 PC. Controls parallel sub-batch granularity; smaller spreads work more evenly across threads.
local REQUEST_BATCH_SIZE = 16
-- Safe range: 50–100 mobile / 200–500 PC. Hard per-emitter burst ceiling applied after emission accumulation each frame.
local MAX_BURST_PER_FRAME = 200

type RunnerResponse = {
	success: boolean,
	data: any?,
	error: string?,
}

local requestQueue = { head = 1, tail = 0 }
local emitterState: { [string]: any } = {}
local emitterInstances: { [string]: any } = {}

local runtimeStats = {
	queueLength = 0,
	emitterCount = 0,
	particleCount = 0,
	poolAvailable = 0,
	poolActive = 0,
}

-- Frozen empty sentinel returned from drainQueue/batchRequests when there is nothing to process.
-- Callers only check length or iterate — they never write to this table.
local _EMPTY_TABLE = table.freeze({})

-- Pre-allocated scratch dict cleared at the top of mergePayloads every Heartbeat step.
-- Avoids re-creating a per-frame { [string]: any } dict when merging emitter state changes.
local _mergedStateChanges: { [string]: any } = {}

-- Pre-allocated merged payload reused every frame; each sub-table is cleared before repopulation.
-- syncFunction only iterates these tables and never stores references beyond the call, so reuse is safe.
local _mergedPayload = {
	creates = {} :: { [string]: any },
	updates = {} :: { [string]: any },
	destroys = {} :: { string },
	emissions = {} :: { [string]: number },
	errors = {} :: { string },
}

local function applyConfig(emitter: any, config: { [string]: any })
	for key, value in config do
		emitter[key] = value

		if key == "Parent" and emitter.RefreshParentSize then
			emitter:RefreshParentSize()
		end
	end
end

local function getQueueLength(): number
	return math.max(requestQueue.tail - requestQueue.head + 1, 0)
end

local function drainQueue(maxItems: number): { any }
	local length = getQueueLength()
	if length == 0 then
		return _EMPTY_TABLE :: { any }
	end

	local count = math.min(length, maxItems)
	local slice = table.create(count)

	for index = 1, count do
		slice[index] = requestQueue[requestQueue.head]
		requestQueue[requestQueue.head] = nil
		requestQueue.head += 1
	end

	if requestQueue.head > requestQueue.tail then
		requestQueue.head = 1
		requestQueue.tail = 0
	end

	return slice
end

local function batchRequests(requests: { any }): { { any } }
	if #requests == 0 then
		return _EMPTY_TABLE :: { { any } }
	end

	local batches = table.create(math.ceil(#requests / REQUEST_BATCH_SIZE))
	local batchIndex = 1

	for startIndex = 1, #requests, REQUEST_BATCH_SIZE do
		local stopIndex = math.min(startIndex + REQUEST_BATCH_SIZE - 1, #requests)
		local batch = table.create(stopIndex - startIndex + 1)
		table.move(requests, startIndex, stopIndex, 1, batch)
		batches[batchIndex] = batch
		batchIndex += 1
	end

	return batches
end

local function enqueueRequest(request: any): RunnerResponse
	if getQueueLength() >= MAX_QUEUE_LENGTH then
		return { success = false, error = "Runner is experiencing heavy load" }
	end

	requestQueue.tail += 1
	requestQueue[requestQueue.tail] = request
	return { success = true, data = true }
end

RequestFunction.OnInvoke = function(request: any): RunnerResponse
	if typeof(request) ~= "table" or typeof(request.action) ~= "string" then
		return { success = false, error = "Malformed request" }
	end

	if request.action == "GetStats" then
		return { success = true, data = runtimeStats }
	end

	return enqueueRequest(request)
end

StatsFunction.OnInvoke = function()
	return runtimeStats
end

local function createPayload()
	return {
		creates = {},
		updates = {},
		destroys = {},
		emissions = {},
		errors = {},
	}
end

local function mergeStateChange(merged: { [string]: any }, emitterId: string, change: any)
	local mergedChange = merged[emitterId]
	if change.destroy then
		merged[emitterId] = { destroy = true }
		return
	end

	if not mergedChange or mergedChange.destroy then
		mergedChange = { pendingBurstDelta = 0 }
		merged[emitterId] = mergedChange
	end

	if change.replaceConfig then
		mergedChange.config = change.config
		mergedChange.replaceConfig = true
	elseif change.config then
		mergedChange.config = mergedChange.config or {}
		for key, value in change.config do
			mergedChange.config[key] = value
		end
	end

	mergedChange.pendingBurstDelta = (mergedChange.pendingBurstDelta or 0) + (change.pendingBurstDelta or 0)
end

local function processRequestBatch(requests: { any })
	local asyncPayload = createPayload()
	local stateChanges: { [string]: any } = {}

	for _, request in requests do
		local success, err = pcall(function()
			local payload = request.payload or {}

			if request.action == "CreateEmitter" then
				local emitterId = payload.emitterId
				if typeof(emitterId) ~= "string" or emitterId == "" then
					error("CreateEmitter missing emitter id")
				end

				local config = Serialize.deserializeConfig(payload.config)
				stateChanges[emitterId] = {
					config = config,
					replaceConfig = true,
					pendingBurstDelta = 0,
				}
				asyncPayload.creates[emitterId] = config
			elseif request.action == "UpdateEmitter" then
				local emitterId = payload.emitterId
				if typeof(emitterId) ~= "string" or emitterId == "" then
					error("UpdateEmitter missing emitter id")
				end

				local updates = Serialize.deserializeConfig(payload.config)
				stateChanges[emitterId] = stateChanges[emitterId] or { pendingBurstDelta = 0 }
				stateChanges[emitterId].config = updates
				asyncPayload.updates[emitterId] = updates
			elseif request.action == "DestroyEmitter" then
				local emitterId = payload.emitterId
				if typeof(emitterId) ~= "string" or emitterId == "" then
					error("DestroyEmitter missing emitter id")
				end

				stateChanges[emitterId] = { destroy = true }
				table.insert(asyncPayload.destroys, emitterId)
			elseif request.action == "EmitBurst" then
				local emitterId = payload.emitterId
				if typeof(emitterId) ~= "string" or emitterId == "" then
					error("EmitBurst missing emitter id")
				end

				local amount = math.clamp(payload.amount or 1, 1, 1000)
				stateChanges[emitterId] = stateChanges[emitterId] or { pendingBurstDelta = 0 }
				stateChanges[emitterId].pendingBurstDelta = (stateChanges[emitterId].pendingBurstDelta or 0) + amount
			end
		end)

		if not success then
			table.insert(asyncPayload.errors, err)
		end
	end

	return asyncPayload, stateChanges
end

local function mergePayloads(partials: { any }, partialStateChanges: { any }, deltaTime: number)
	table.clear(_mergedPayload.creates)
	table.clear(_mergedPayload.updates)
	table.clear(_mergedPayload.destroys)
	table.clear(_mergedPayload.emissions)
	table.clear(_mergedPayload.errors)
	local mergedPayload = _mergedPayload

	table.clear(_mergedStateChanges)
	local mergedStateChanges = _mergedStateChanges

	for index, partial in partials do
		for emitterId, config in pairs(partial.creates) do
			mergedPayload.creates[emitterId] = config
		end

		for emitterId, updates in pairs(partial.updates) do
			mergedPayload.updates[emitterId] = mergedPayload.updates[emitterId] or {}
			for key, value in updates do
				mergedPayload.updates[emitterId][key] = value
			end
		end

		for _, emitterId in partial.destroys do
			table.insert(mergedPayload.destroys, emitterId)
		end

		for _, err in partial.errors do
			table.insert(mergedPayload.errors, err)
		end

		local stateChange = partialStateChanges[index]
		if stateChange then
			for emitterId, change in pairs(stateChange) do
				mergeStateChange(mergedStateChanges, emitterId, change)
			end
		end
	end

	for emitterId, change in pairs(mergedStateChanges) do
		if change.destroy then
			emitterState[emitterId] = nil
		else
			local state = emitterState[emitterId] or { elapsed = 0, pendingBurst = 0, config = {} }
			emitterState[emitterId] = state

			if change.replaceConfig then
				state.config = change.config or {}
			elseif change.config then
				state.config = state.config or {}
				for key, value in change.config do
					state.config[key] = value
				end
			end

			state.pendingBurst = (state.pendingBurst or 0) + (change.pendingBurstDelta or 0)
		end
	end

	for emitterId, state in pairs(emitterState) do
		local config = state.config or {}
		local enabled = config.Enabled
		if enabled == nil then
			enabled = true
		end

		if enabled then
			local timeScale = config.TimeScale or 1
			local rate = config.Rate or 0

			state.elapsed = (state.elapsed or 0) + (deltaTime or 0) * timeScale
			if rate > 0 then
				local emitCount = math.floor(state.elapsed * rate)
				if emitCount > 0 then
					state.elapsed -= emitCount / math.max(rate, 1)
					mergedPayload.emissions[emitterId] = (mergedPayload.emissions[emitterId] or 0) + emitCount
				end
			end
		else
			state.elapsed = 0
		end

		if state.pendingBurst and state.pendingBurst > 0 then
			mergedPayload.emissions[emitterId] = (mergedPayload.emissions[emitterId] or 0) + state.pendingBurst
			state.pendingBurst = 0
		end
	end

	for emitterId, amount in pairs(mergedPayload.emissions) do
		mergedPayload.emissions[emitterId] = math.min(amount, MAX_BURST_PER_FRAME)
	end

	return mergedPayload
end

local function computeAsync(deltaTime: number)
	local requests = drainQueue(MAX_REQUESTS_PER_STEP)
	local requestBatches = batchRequests(requests)

	local partialPayloads = table.create(#requestBatches)
	local partialStateChanges = table.create(#requestBatches)

	for index, batch in requestBatches do
		partialPayloads[index], partialStateChanges[index] = processRequestBatch(batch)
	end

	return mergePayloads(partialPayloads, partialStateChanges, deltaTime)
end

local function updateRuntimeStats()
	local particleCount = 0
	local emitterCount = 0

	for _, emitter in pairs(emitterInstances) do
		emitterCount += 1
		if emitter.GetAliveCount then
			particleCount += emitter:GetAliveCount()
		end
	end

	local poolStats = ParticlePool.getStats()

	runtimeStats.queueLength = getQueueLength()
	runtimeStats.emitterCount = emitterCount
	runtimeStats.particleCount = particleCount
	runtimeStats.poolAvailable = poolStats.available
	runtimeStats.poolActive = poolStats.active
end

local function syncFunction(asyncPayload: any)
	for _, err in asyncPayload.errors do
		warn("[ParticleEngine Runner]", err)
	end

	for _, emitterId in asyncPayload.destroys do
		local emitter = emitterInstances[emitterId]
		if emitter then
			emitter:Destroy()
			emitterInstances[emitterId] = nil
		end
	end

	for emitterId, config in pairs(asyncPayload.creates) do
		local emitter = ParticleEmitterConstructor.new()
		applyConfig(emitter, config)
		emitterInstances[emitterId] = emitter
		emitter:BindToHeartbeat()
	end

	for emitterId, updates in pairs(asyncPayload.updates) do
		local emitter = emitterInstances[emitterId]
		if emitter then
			applyConfig(emitter, updates)
		end
	end

	for emitterId, amount in pairs(asyncPayload.emissions) do
		local emitter = emitterInstances[emitterId]
		if emitter and amount > 0 then
			emitter:Emit(amount)
		end
	end

	updateRuntimeStats()
end

ParticlePool.init(script.Parent)

ReadyValue.Value = false

RunService.Heartbeat:ConnectParallel(function(deltaTime: number)
	local payload = computeAsync(deltaTime)
	task.synchronize()
	syncFunction(payload)
end)

ReadyValue.Value = true
