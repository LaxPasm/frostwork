--!strict
--[[
	Fullscreen confetti burst on successful marketplace prompts (client-only).
	Uses ParticleEngine PublicAPI via ParticleController with blank ImageLabels tinted per particle.
]]

local FrostworkGui = require(script.Parent.FrostworkGui)

local HOST_NAME = "ConfettiHost"
local SPAWN_BAND_NAME = "SpawnBand"
local EMITTER_PREFIX = "PurchaseConfetti_"

-- Blank white square (a plain white square); ImageColor3 tints each particle.
local BLANK_TEXTURE = "rbxassetid://83265623867126"

local CLEANUP_DELAY_SECONDS = 5

local CONFETTI_PALETTE: { Color3 } = {
	Color3.fromRGB(255, 92, 108),
	Color3.fromRGB(255, 204, 72),
	Color3.fromRGB(88, 230, 168),
	Color3.fromRGB(98, 178, 255),
	Color3.fromRGB(186, 120, 255),
	Color3.fromRGB(255, 140, 200),
	Color3.fromRGB(120, 255, 180),
	Color3.fromRGB(255, 120, 80),
	Color3.fromRGB(180, 220, 255),
	Color3.fromRGB(255, 255, 120),
}

type EmitterDef = {
	suffix: string,
	burst: number,
	spreadAngle: number,
	speed: number,
	rotSpeed: number,
}

local EMITTER_DEFS: { EmitterDef } = {
	{ suffix = "Left", burst = 55, spreadAngle = 75, speed = 150, rotSpeed = 240 },
	{ suffix = "Center", burst = 70, spreadAngle = 85, speed = 135, rotSpeed = 200 },
	{ suffix = "Right", burst = 55, spreadAngle = 75, speed = 145, rotSpeed = 220 },
}

local PurchaseConfetti = {
	_host = nil :: Frame?,
	_cleanupGeneration = 0,
}

local function getPublicAPI(registry: any): any?
	local particleController = registry:GetByName("ParticleController")
	if not particleController then
		return nil
	end

	local ok, api = pcall(function()
		return particleController:GetPublicAPI()
	end)

	if not ok then
		warn("[PurchaseConfetti]:", api)
		return nil
	end

	return api
end

local function buildColorSequence(): ColorSequence
	local count = #CONFETTI_PALETTE
	local keypoints = table.create(count)
	for index, color in CONFETTI_PALETTE do
		local time = if count > 1 then (index - 1) / (count - 1) else 0
		keypoints[index] = ColorSequenceKeypoint.new(time, color)
	end
	return ColorSequence.new(keypoints)
end

local CONFETTI_COLORS = buildColorSequence()

local function getOrCreateHost(): Frame
	local existing = PurchaseConfetti._host
	if existing and existing.Parent then
		return existing
	end

	local confettiLayer = FrostworkGui.GetLayer("Confetti")

	local host = confettiLayer:FindFirstChild(HOST_NAME)
	if not host then
		host = Instance.new("Frame")
		host.Name = HOST_NAME
		host.Size = UDim2.fromScale(1, 1)
		host.BackgroundTransparency = 1
		host.BorderSizePixel = 0
		host.ClipsDescendants = false
		host.ZIndex = 1
		host.Parent = confettiLayer
	end

	local spawnBand = host:FindFirstChild(SPAWN_BAND_NAME)
	if not spawnBand then
		spawnBand = Instance.new("Frame")
		spawnBand.Name = SPAWN_BAND_NAME
		spawnBand.Size = UDim2.fromScale(1, 0.42)
		spawnBand.Position = UDim2.fromScale(0, 0)
		spawnBand.BackgroundTransparency = 1
		spawnBand.BorderSizePixel = 0
		spawnBand.ClipsDescendants = false
		spawnBand.ZIndex = 1
		spawnBand.Parent = host
	end

	PurchaseConfetti._host = host :: Frame
	return host :: Frame
end

local function getSpawnBand(host: Frame): Frame
	local spawnBand = host:FindFirstChild(SPAWN_BAND_NAME)
	assert(spawnBand and spawnBand:IsA("Frame"), "[PurchaseConfetti]: Missing SpawnBand")
	return spawnBand
end

local function buildEmitterConfig(spawnBand: Frame, def: EmitterDef): { [string]: any }
	return {
		Parent = spawnBand,
		Enabled = false,
		Color = CONFETTI_COLORS,
		Size = 16,
		Texture = BLANK_TEXTURE,
		Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0),
			NumberSequenceKeypoint.new(0.9, 0),
			NumberSequenceKeypoint.new(1, 1),
		}),
		ZOffset = 5,
		EmissionDirection = "Bottom",
		Lifetime = NumberRange.new(2, 3.2),
		Speed = NumberRange.new(def.speed * 0.85, def.speed),
		SpreadAngle = def.spreadAngle,
		Rotation = NumberRange.new(0, 360),
		RotSpeed = NumberRange.new(-math.abs(def.rotSpeed), math.abs(def.rotSpeed)),
		Acceleration = Vector2.new(0, 120),
		AspectRatio = 0.55,
	}
end

local function destroyEmitters(publicApi: any)
	for _, def in EMITTER_DEFS do
		publicApi.DestroyEmitter(EMITTER_PREFIX .. def.suffix)
	end
end

local function createEmitters(publicApi: any, spawnBand: Frame): boolean
	for _, def in EMITTER_DEFS do
		local emitterId = EMITTER_PREFIX .. def.suffix
		local ok, err = publicApi.CreateEmitter(emitterId, buildEmitterConfig(spawnBand, def))
		if not ok then
			warn(`[PurchaseConfetti]: Failed to create {emitterId}: {err}`)
			destroyEmitters(publicApi)
			return false
		end
	end
	return true
end

local function scheduleCleanup(publicApi: any)
	PurchaseConfetti._cleanupGeneration += 1
	local generation = PurchaseConfetti._cleanupGeneration

	task.delay(CLEANUP_DELAY_SECONDS, function()
		if generation ~= PurchaseConfetti._cleanupGeneration then
			return
		end
		destroyEmitters(publicApi)
	end)
end

function PurchaseConfetti.Play(registry: any)
	local publicApi = getPublicAPI(registry)
	if not publicApi then
		return
	end

	if not publicApi.IsReady() then
		warn("[PurchaseConfetti]: Particle engine runner is not ready")
		return
	end

	local host = getOrCreateHost()
	local spawnBand = getSpawnBand(host)

	-- Fresh emitters each burst so Parent.AbsoluteSize is valid for spawn positions.
	destroyEmitters(publicApi)
	if not createEmitters(publicApi, spawnBand) then
		return
	end

	for _, def in EMITTER_DEFS do
		publicApi.EmitBurst(EMITTER_PREFIX .. def.suffix, def.burst)
	end

	scheduleCleanup(publicApi)
end

return PurchaseConfetti
