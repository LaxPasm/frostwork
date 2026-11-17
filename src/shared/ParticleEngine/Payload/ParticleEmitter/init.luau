--!strict
--!optimize 2

local RunService = game:GetService("RunService")

local Particle = require(script.Particle)
local Types = require(script.Types)

type ParticleEmitter = Types.ParticleEmitter

local EMIT_BATCH_SIZE = 25
local DEFAULT_TEXTURE = "rbxasset://textures/particles/sparkles_main.dds"

local function directionToString(enum: Enum.NormalId): Types.EmissionDirection?
	local lookup: { [Enum.NormalId]: Types.EmissionDirection } = {
		[Enum.NormalId.Top] = "Top",
		[Enum.NormalId.Bottom] = "Bottom",
		[Enum.NormalId.Left] = "Left",
		[Enum.NormalId.Right] = "Right",
		[Enum.NormalId.Front] = "Top",
		[Enum.NormalId.Back] = "Top",
	}
	return lookup[enum]
end

local function refreshParentSize(emitter: ParticleEmitter)
	local parent = emitter.Parent
	if not parent then
		emitter._parentSize = Vector2.zero
		return
	end

	emitter._parentSize = parent.AbsoluteSize
end

local function bindParentSizeUpdates(emitter: ParticleEmitter)
	if emitter._parentSizeConnection then
		emitter._parentSizeConnection:Disconnect()
		emitter._parentSizeConnection = nil
	end

	if not emitter.Parent then
		return
	end

	refreshParentSize(emitter)

	emitter._parentSizeConnection = emitter.Parent:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
		refreshParentSize(emitter)
	end)
end

local Constructor = {}
local ParticleEmitterClass: any = nil

function Constructor.new(): ParticleEmitter
	local self: ParticleEmitter = setmetatable({
		Color = Color3.new(1, 1, 1),
		Size = 32,
		Texture = DEFAULT_TEXTURE,
		Transparency = 0,
		ZOffset = 1,

		EmissionDirection = "Top",
		Enabled = false,
		Lifetime = NumberRange.new(5, 10),
		Rate = 20,
		Rotation = 0,
		RotSpeed = 0,
		Speed = 25,
		SpreadAngle = 0,

		Acceleration = Vector2.zero,
		AspectRatio = 1,
		TimeScale = 1,

		FlipbookLayout = nil,
		FlipbookFramerate = nil,
		FlipbookStartRandom = false,
		SpriteResolution = nil,

		_parentSize = Vector2.zero,
		_particles = {},
		_connection = nil,
		_random = Random.new(),
		_emitQueue = 0,
		_parentSizeConnection = nil,
	}, ParticleEmitterClass)

	return self
end

function Constructor.fromParticle(robloxEmitter: ParticleEmitter): ParticleEmitter
	local self = Constructor.new()

	self.Color = robloxEmitter.Color
	self.Size = robloxEmitter.Size
	self.Texture = robloxEmitter.Texture
	self.Transparency = robloxEmitter.Transparency
	self.ZOffset = robloxEmitter.ZOffset
	self.EmissionDirection = directionToString(robloxEmitter.EmissionDirection) or "Top"
	self.Enabled = robloxEmitter.Enabled
	self.Lifetime = robloxEmitter.Lifetime
	self.Rate = robloxEmitter.Rate
	self.Rotation = robloxEmitter.Rotation
	self.RotSpeed = robloxEmitter.RotSpeed
	self.Speed = robloxEmitter.Speed

	self.SpreadAngle = math.max(robloxEmitter.SpreadAngle.X, robloxEmitter.SpreadAngle.Y)

	self.FlipbookLayout = robloxEmitter.FlipbookLayout
	self.FlipbookFramerate = robloxEmitter.FlipbookFramerate
	self.FlipbookStartRandom = robloxEmitter.FlipbookStartRandom
	self.SpriteResolution = robloxEmitter:GetAttribute("SpriteResolution")

	if typeof(self.Size) == "NumberSequence" then
		local keypoints = table.create(#self.Size.Keypoints)
		for _, keypoint in ipairs(self.Size.Keypoints) do
			keypoints[#keypoints + 1] = NumberSequenceKeypoint.new(
				keypoint.Time,
				keypoint.Value * 100,
				keypoint.Envelope * 100
			)
		end
		self.Size = NumberSequence.new(keypoints)
	elseif typeof(self.Size) == "number" then
		self.Size = self.Size * 100
	end

	return self
end

ParticleEmitterClass = {}
ParticleEmitterClass.__index = ParticleEmitterClass

function ParticleEmitterClass.BindToRenderStepped(self: ParticleEmitter)
	if self._connection then
		warn("[ParticleEngine]: Emitter already bound to a loop")
		return
	end

	self._connection = RunService.RenderStepped:ConnectParallel(function(...)
		self:Update(...)
	end)
end

function ParticleEmitterClass.BindToStepped(self: ParticleEmitter)
	if self._connection then
		warn("[ParticleEngine]: Emitter already bound to a loop")
		return
	end

	self._connection = RunService.Stepped:ConnectParallel(function(_, ...)
		self:Update(...)
	end)
end

function ParticleEmitterClass.BindToHeartbeat(self: ParticleEmitter)
	if self._connection then
		warn("[ParticleEngine]: Emitter already bound to a loop")
		return
	end

	self._connection = RunService.Heartbeat:ConnectParallel(function(...)
		self:Update(...)
	end)
end

function ParticleEmitterClass.Unbind(self: ParticleEmitter)
	if self._connection then
		self._connection:Disconnect()
		self._connection = nil
	end
end

function ParticleEmitterClass.RefreshParentSize(self: ParticleEmitter)
	bindParentSizeUpdates(self)
end

function ParticleEmitterClass.GetAliveCount(self: ParticleEmitter): number
	return #self._particles
end

function ParticleEmitterClass.Update(self: ParticleEmitter, deltaTime: number)
	local particles = self._particles
	local now = os.clock()
	local expired: { Types.Particle }? = nil

	local index = 1
	while index <= #particles do
		local particle = particles[index]

		if now - particle._started > particle.Lifetime then
			expired = expired or {}
			expired[#expired + 1] = particle

			local lastIndex = #particles
			particles[index] = particles[lastIndex]
			particles[lastIndex] = nil
			continue
		end

		particle._pendingFrame = particle:Compute(deltaTime)
		index += 1
	end

	task.synchronize()

	for i = 1, #particles do
		particles[i]:Apply()
	end

	if expired then
		for _, particle in expired do
			particle:Destroy()
		end
	end

	if self._emitQueue > 0 then
		while self._emitQueue > 0 do
			local batchSize = math.min(self._emitQueue, EMIT_BATCH_SIZE)
			local startIndex = #particles + 1

			for offset = 1, batchSize do
				particles[startIndex + offset - 1] = Particle.new(self)
			end

			self._emitQueue -= batchSize
		end
	end
end

function ParticleEmitterClass.Emit(self: ParticleEmitter, particleCount: number?)
	self._emitQueue += particleCount or 10
end

function ParticleEmitterClass.Destroy(self: ParticleEmitter)
	task.synchronize()

	for _, particle in self._particles do
		particle:Destroy()
	end
	table.clear(self._particles)

	if self._connection then
		self._connection:Disconnect()
		self._connection = nil
	end

	if self._parentSizeConnection then
		self._parentSizeConnection:Disconnect()
		self._parentSizeConnection = nil
	end
end

return Constructor
