--!strict
--[[
	2D particle engine Iris tester. F3 → Tools → Particle (no Debug mode required).

	Requires ParticleController to have installed the runner. Uses PublicAPI for all actions.
]]

local FrostworkGui = require(script.Parent.FrostworkGui)
local IrisDebugSuite = require(script.Parent.IrisDebugSuite)

local DEFAULT_EMITTER_ID = "IrisTestEmitter"
local STRESS_BURST_AMOUNT = 500

export type EmissionMode = "Burst" | "Continuous"

local testState = {
	emitterId = DEFAULT_EMITTER_ID,
	emissionMode = "Burst" :: EmissionMode,
	rate = 12,
	burstAmount = 24,
	particleSize = 24,
	speed = 40,
	lifetimeMin = 1,
	lifetimeMax = 2,
	enabled = true,
}

local ParticleTester = {}

function ParticleTester.GetEmitterId(): string
	return testState.emitterId
end

local function getPublicAPI(registry: any)
	local particleController = registry:GetByName("ParticleController")
	if not particleController then
		return nil, "ParticleController not registered"
	end

	local ok, result = pcall(function()
		return particleController:GetPublicAPI()
	end)

	if not ok then
		return nil, tostring(result)
	end

	return result, nil
end

local function getOrCreateHostFrame(): Frame?
	local particlesLayer = FrostworkGui.GetLayer("Particles")

	local frame = particlesLayer:FindFirstChild("ParticleHost")
	if not frame then
		frame = Instance.new("Frame")
		frame.Name = "ParticleHost"
		frame.Size = UDim2.fromScale(0.45, 0.3)
		frame.Position = UDim2.fromScale(0.275, 0.35)
		frame.BackgroundTransparency = 0.45
		frame.BackgroundColor3 = Color3.fromRGB(28, 32, 48)
		frame.BorderSizePixel = 0
		frame.ClipsDescendants = true
		frame.ZIndex = 1
		frame.Parent = particlesLayer

		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(0, 8)
		corner.Parent = frame

		local label = Instance.new("TextLabel")
		label.Name = "Hint"
		label.Size = UDim2.fromScale(1, 0)
		label.AutomaticSize = Enum.AutomaticSize.Y
		label.Position = UDim2.fromOffset(8, 8)
		label.BackgroundTransparency = 1
		label.TextColor3 = Color3.fromRGB(200, 200, 220)
		label.TextSize = 14
		label.Font = Enum.Font.GothamMedium
		label.TextXAlignment = Enum.TextXAlignment.Left
		label.Text = "Particle host — particles spawn inside this frame"
		label.Parent = frame
	end

	return frame :: Frame
end

local function buildEmitterConfig(host: Frame): { [string]: any }
	return {
		Parent = host,
		Enabled = testState.enabled,
		Rate = testState.rate,
		Lifetime = NumberRange.new(testState.lifetimeMin, testState.lifetimeMax),
		Speed = testState.speed,
		Size = testState.particleSize,
		Color = ColorSequence.new(
			Color3.fromRGB(255, 140, 60),
			Color3.fromRGB(255, 220, 120)
		),
		EmissionDirection = "Top",
		SpreadAngle = 25,
	}
end

local function ensureEmitter(registry: any): (boolean, string?)
	local PublicAPI, err = getPublicAPI(registry)
	if not PublicAPI then
		return false, err
	end

	if not PublicAPI.IsReady() then
		return false, "Runner not ready yet"
	end

	local host = getOrCreateHostFrame()
	if not host then
		return false, "PlayerGui not available"
	end

	local emitterId = testState.emitterId
	if emitterId == "" then
		return false, "Emitter id must not be empty"
	end

	local ok, apiErr = PublicAPI.CreateEmitter(emitterId, buildEmitterConfig(host))
	if not ok then
		return false, tostring(apiErr)
	end

	return true, nil
end

local function runBurst(registry: any)
	local PublicAPI, err = getPublicAPI(registry)
	if not PublicAPI then
		warn("[ParticleTester]:", err)
		return
	end

	local ready, setupErr = ensureEmitter(registry)
	if not ready then
		warn("[ParticleTester]:", setupErr)
		return
	end

	local amount = math.clamp(math.floor(testState.burstAmount), 1, 1000)
	local ok, apiErr = PublicAPI.EmitBurst(testState.emitterId, amount)
	if not ok then
		warn("[ParticleTester]: EmitBurst failed —", apiErr)
	end
end

local function runContinuous(registry: any)
	testState.enabled = true
	local ready, setupErr = ensureEmitter(registry)
	if not ready then
		warn("[ParticleTester]:", setupErr)
		return
	end

	local PublicAPI = getPublicAPI(registry)
	if PublicAPI then
		PublicAPI.UpdateEmitter(testState.emitterId, {
			Enabled = true,
			Rate = testState.rate,
		})
	end
end

local function stopEmitter(registry: any)
	local PublicAPI, err = getPublicAPI(registry)
	if not PublicAPI then
		warn("[ParticleTester]:", err)
		return
	end

	if testState.emitterId == "" then
		return
	end

	PublicAPI.DestroyEmitter(testState.emitterId)
end

local function runStressBurst(registry: any)
	local previousBurst = testState.burstAmount
	testState.burstAmount = STRESS_BURST_AMOUNT
	runBurst(registry)
	testState.burstAmount = previousBurst
end

local function renderStats(Iris: any, PublicAPI: any)
	local okStats, statsOrErr = PublicAPI.GetStats()

	if okStats and typeof(statsOrErr) == "table" then
		local stats = statsOrErr :: {
			queueLength: number,
			emitterCount: number,
			particleCount: number,
			poolAvailable: number,
			poolActive: number,
		}
		Iris.Text({ `Runner ready: {PublicAPI.IsReady()}` })
		Iris.Text({ `Queue: {stats.queueLength}` })
		Iris.Text({ `Emitters: {stats.emitterCount}  |  Alive particles: {stats.particleCount}` })
		Iris.Text({ `Pool: {stats.poolAvailable} free, {stats.poolActive} active` })
	else
		Iris.Text({ `Stats: {statsOrErr}` })
	end
end

function ParticleTester.Bind(registry: any)
	IrisDebugSuite.RegisterToolSection("Particle", 20, function(Iris: any)
		Iris.Tree({ "2D Particle Engine" })
		Iris.Text({ "UI particles via PublicAPI. Host frame lives under FrostworkGui → Particles." })

		local PublicAPI, apiErr = getPublicAPI(registry)
		if not PublicAPI then
			Iris.Text({ `API unavailable: {apiErr}` })
			Iris.End()
			return
		end

		renderStats(Iris, PublicAPI)

		Iris.Separator()
		Iris.Text({ "Emitter" })

		Iris.InputText({ "Emitter id" }, {
			text = Iris.TableState(testState, "emitterId"),
		})

		Iris.RadioButton({ "Burst", "Burst" }, {
			index = Iris.TableState(testState, "emissionMode"),
		})
		Iris.RadioButton({ "Continuous (rate)", "Continuous" }, {
			index = Iris.TableState(testState, "emissionMode"),
		})

		Iris.InputNum({ "Rate (continuous)" }, {
			number = Iris.TableState(testState, "rate"),
		})
		Iris.InputNum({ "Burst count" }, {
			number = Iris.TableState(testState, "burstAmount"),
		})
		Iris.InputNum({ "Size" }, {
			number = Iris.TableState(testState, "particleSize"),
		})
		Iris.InputNum({ "Speed" }, {
			number = Iris.TableState(testState, "speed"),
		})
		Iris.InputNum({ "Lifetime min" }, {
			number = Iris.TableState(testState, "lifetimeMin"),
		})
		Iris.InputNum({ "Lifetime max" }, {
			number = Iris.TableState(testState, "lifetimeMax"),
		})

		Iris.Checkbox({ "Enabled on create" }, {
			isChecked = Iris.TableState(testState, "enabled"),
		})

		Iris.Separator()
		Iris.Text({ "Actions" })

		if Iris.Button({ "Show / refresh host frame" }).clicked() then
			getOrCreateHostFrame()
		end

		if testState.emissionMode == "Burst" then
			if Iris.Button({ "Emit burst" }).clicked() then
				runBurst(registry)
			end
		else
			if Iris.Button({ "Start continuous" }).clicked() then
				runContinuous(registry)
			end
		end

		if Iris.Button({ "Update emitter (apply fields)" }).clicked() then
			local host = getOrCreateHostFrame()
			if host then
				local ok, updateErr = PublicAPI.UpdateEmitter(testState.emitterId, buildEmitterConfig(host))
				if not ok then
					warn("[ParticleTester]: UpdateEmitter failed —", updateErr)
				end
			end
		end

		if Iris.Button({ "Stop / destroy emitter" }).clicked() then
			stopEmitter(registry)
		end

		if Iris.Button({ `Stress burst ({STRESS_BURST_AMOUNT})` }).clicked() then
			runStressBurst(registry)
		end

		Iris.Separator()
		Iris.Text({ `Mode: {testState.emissionMode}` })
		if testState.emitterId ~= "" then
			Iris.Text({ `Id: {testState.emitterId}` })
		end

		Iris.End()
	end)
end

return ParticleTester
