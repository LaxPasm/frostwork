--!strict
--!optimize 2

local ParticlePool = require(script.Parent.Parent.ParticlePool)
local Types = require(script.Parent.Types)

type ParticleEmitter = Types.ParticleEmitter
type Particle = Types.Particle
type ParticleFrame = Types.ParticleFrame

local DEFAULT_SPRITE_RESOLUTION = 1024

local function initNumberRange(emitter: ParticleEmitter, input: NumberRange | number): number
	if typeof(input) == "NumberRange" then
		return emitter._random:NextNumber(input.Min, input.Max)
	elseif typeof(input) == "number" then
		return input
	end
	return 0
end

local function initNumberSequence(emitter: ParticleEmitter, input: NumberSequence | number): number
	if typeof(input) == "NumberSequence" then
		local keypoint = input.Keypoints[1]
		local envelope = keypoint.Envelope
		local size = keypoint.Value

		if envelope > 0 then
			size += emitter._random:NextNumber(-envelope, envelope)
		end

		return size
	elseif typeof(input) == "number" then
		return input
	end
	return 0
end

local function isPaletteColorSequence(sequence: ColorSequence): boolean
	-- More than two keypoints = discrete palette (pick one color per particle).
	-- Two keypoints at 0 and 1 = gradient animated over the particle lifetime.
	return #sequence.Keypoints > 2
end

local function initColorSequence(emitter: ParticleEmitter, input: ColorSequence | Color3): Color3
	if typeof(input) == "ColorSequence" then
		local keypoints = input.Keypoints
		if isPaletteColorSequence(input) then
			return keypoints[emitter._random:NextInteger(1, #keypoints)].Value
		end
		return keypoints[1].Value
	elseif typeof(input) == "Color3" then
		return input
	end
	return Color3.new()
end

local function evalColorSequence(sequence: ColorSequence, time: number): Color3
	if time <= 0 then
		return sequence.Keypoints[1].Value
	elseif time >= 1 then
		return sequence.Keypoints[#sequence.Keypoints].Value
	end

	for i = 1, #sequence.Keypoints - 1 do
		local thisKeypoint = sequence.Keypoints[i]
		local nextKeypoint = sequence.Keypoints[i + 1]
		if time >= thisKeypoint.Time and time < nextKeypoint.Time then
			local alpha = (time - thisKeypoint.Time) / (nextKeypoint.Time - thisKeypoint.Time)
			return Color3.new(
				(nextKeypoint.Value.R - thisKeypoint.Value.R) * alpha + thisKeypoint.Value.R,
				(nextKeypoint.Value.G - thisKeypoint.Value.G) * alpha + thisKeypoint.Value.G,
				(nextKeypoint.Value.B - thisKeypoint.Value.B) * alpha + thisKeypoint.Value.B
			)
		end
	end

	return sequence.Keypoints[1].Value
end

local function evalNumberSequence(sequence: NumberSequence, time: number): number
	if time <= 0 then
		return sequence.Keypoints[1].Value
	elseif time >= 1 then
		return sequence.Keypoints[#sequence.Keypoints].Value
	end

	for i = 1, #sequence.Keypoints - 1 do
		local currKeypoint = sequence.Keypoints[i]
		local nextKeypoint = sequence.Keypoints[i + 1]
		if time >= currKeypoint.Time and time < nextKeypoint.Time then
			local alpha = (time - currKeypoint.Time) / (nextKeypoint.Time - currKeypoint.Time)
			return currKeypoint.Value + (nextKeypoint.Value - currKeypoint.Value) * alpha
		end
	end

	return sequence.Keypoints[1].Value
end

local function mapNumberSequence(emitter: ParticleEmitter, sequence: NumberSequence): NumberSequence
	local keypoints = table.create(#sequence.Keypoints)
	for _, keypoint in ipairs(sequence.Keypoints) do
		if keypoint.Envelope > 0 then
			local offset = emitter._random:NextNumber(-keypoint.Envelope, keypoint.Envelope)
			keypoints[#keypoints + 1] = NumberSequenceKeypoint.new(keypoint.Time, keypoint.Value + offset)
		else
			keypoints[#keypoints + 1] = keypoint
		end
	end
	return NumberSequence.new(keypoints)
end

local function evalDirection(direction: Types.EmissionDirection): Vector2
	if direction == "Top" then
		return Vector2.new(0, -1)
	elseif direction == "Bottom" then
		return Vector2.new(0, 1)
	elseif direction == "Left" then
		return Vector2.new(-1, 0)
	elseif direction == "Right" then
		return Vector2.new(1, 0)
	end
	return Vector2.zero
end

local function lerp(a: number, b: number, t: number): number
	return a + (b - a) * t
end

local function lerpUDim2(a: UDim2, b: UDim2, t: number): UDim2
	return UDim2.new(
		lerp(a.X.Scale, b.X.Scale, t),
		lerp(a.X.Offset, b.X.Offset, t),
		lerp(a.Y.Scale, b.Y.Scale, t),
		lerp(a.Y.Offset, b.Y.Offset, t)
	)
end

local function vector2ToUDim2(vec: Vector2): UDim2
	return UDim2.fromOffset(vec.X, vec.Y)
end

local function getFlipbookDimensions(layout: Enum.ParticleFlipbookLayout): (number, number)
	if layout == Enum.ParticleFlipbookLayout.Grid2x2 then
		return 2, 2
	elseif layout == Enum.ParticleFlipbookLayout.Grid4x4 then
		return 4, 4
	elseif layout == Enum.ParticleFlipbookLayout.Grid8x8 then
		return 8, 8
	end
	return 1, 1
end

local function computeFlipbookFrame(
	frame: number,
	layout: Enum.ParticleFlipbookLayout,
	textureSize: Vector2
): (number, Vector2, Vector2)
	local columns, rows = getFlipbookDimensions(layout)
	local totalFrames = columns * rows
	local clampedFrame = math.clamp(math.floor(frame), 0, totalFrames - 1)

	local col = clampedFrame % columns
	local row = math.floor(clampedFrame / columns)

	local cellWidth = textureSize.X / columns
	local cellHeight = textureSize.Y / rows

	return clampedFrame, Vector2.new(cellWidth, cellHeight), Vector2.new(col * cellWidth, row * cellHeight)
end

local Constructor = {}
local ParticleClass: any = nil

function Constructor.new(particleEmitter: ParticleEmitter): Particle
	local initialRotation = initNumberRange(particleEmitter, particleEmitter.Rotation)

	local self: Particle = setmetatable({
		Color = particleEmitter.Color,
		Size = particleEmitter.Size,
		Texture = particleEmitter.Texture,
		Transparency = particleEmitter.Transparency,
		ZOffset = initNumberRange(particleEmitter, particleEmitter.ZOffset),

		EmissionDirection = particleEmitter.EmissionDirection,
		Lifetime = initNumberRange(particleEmitter, particleEmitter.Lifetime),
		Rotation = initialRotation,
		RotSpeed = initNumberRange(particleEmitter, particleEmitter.RotSpeed),
		Speed = initNumberRange(particleEmitter, particleEmitter.Speed),

		SpreadAngle = particleEmitter._random:NextNumber(-particleEmitter.SpreadAngle, particleEmitter.SpreadAngle),

		Acceleration = particleEmitter.Acceleration,
		AspectRatio = particleEmitter.AspectRatio,

		FlipbookLayout = particleEmitter.FlipbookLayout,
		FlipbookFramerate = nil,
		FlipbookStartRandom = particleEmitter.FlipbookStartRandom,
		SpriteResolution = particleEmitter.SpriteResolution,

		_currentAcceleration = Vector2.zero,
		_particleEmitter = particleEmitter,
		_started = os.clock(),
		_position = UDim2.fromOffset(0, 0),
		_label = nil :: any,
		_displayRotation = initialRotation,
		_currentFrame = 0,
		_flipbookTimer = 0,
		_pendingFrame = nil,
	}, ParticleClass)

	if particleEmitter.FlipbookFramerate then
		self.FlipbookFramerate = initNumberRange(particleEmitter, particleEmitter.FlipbookFramerate)
	end

	if typeof(self.Size) == "NumberSequence" then
		self.Size = mapNumberSequence(particleEmitter, particleEmitter.Size)
	end

	if typeof(self.Transparency) == "NumberSequence" then
		self.Transparency = mapNumberSequence(particleEmitter, particleEmitter.Transparency)
	end

	local parentSize = particleEmitter._parentSize
	local width = parentSize.X
	local height = parentSize.Y

	local position = UDim2.fromOffset(particleEmitter._random:NextNumber(0, width), particleEmitter._random:NextNumber(0, height))
	local size = initNumberSequence(particleEmitter, self.Size)

	local emitterColor = particleEmitter.Color
	local spawnColor = initColorSequence(particleEmitter, emitterColor)
	if typeof(emitterColor) == "ColorSequence" and isPaletteColorSequence(emitterColor) then
		self.Color = spawnColor
	end

	local parent = particleEmitter.Parent
	assert(parent, "[ParticleEngine]: Emitter Parent must be set before emitting")

	local label = ParticlePool.acquire(parent)
	label.Position = position
	label.Rotation = initialRotation
	label.Size = UDim2.fromOffset(size, size)
	label.ZIndex = self.ZOffset
	label.Image = self.Texture
	label.ImageTransparency = initNumberSequence(particleEmitter, self.Transparency)
	label.ImageColor3 = spawnColor

	if self.AspectRatio and self.AspectRatio ~= 1 then
		local ratio = Instance.new("UIAspectRatioConstraint")
		ratio.AspectRatio = self.AspectRatio
		ratio.Parent = label
	end

	if self.FlipbookLayout and self.FlipbookLayout ~= Enum.ParticleFlipbookLayout.None then
		local columns, rows = getFlipbookDimensions(self.FlipbookLayout)
		local totalFrames = columns * rows

		if self.FlipbookStartRandom then
			self._currentFrame = particleEmitter._random:NextInteger(0, totalFrames - 1)
		end

		local resolution = if self.SpriteResolution
			then Vector2.one * self.SpriteResolution
			else Vector2.new(DEFAULT_SPRITE_RESOLUTION, DEFAULT_SPRITE_RESOLUTION)

		local clampedFrame, rectSize, rectOffset = computeFlipbookFrame(self._currentFrame, self.FlipbookLayout, resolution)
		self._currentFrame = clampedFrame
		label.ImageRectSize = rectSize
		label.ImageRectOffset = rectOffset
	end

	self._position = position
	self._label = label

	return self
end

ParticleClass = {}
ParticleClass.__index = ParticleClass

function ParticleClass.Compute(self: Particle, dt: number): ParticleFrame
	local basePosition = self._position
	local acceleration = self._currentAcceleration
	local transparencySpec = self.Transparency
	local colorSpec = self.Color
	local sizeSpec = self.Size
	local lifetime = self.Lifetime
	local emissionDirection = self.EmissionDirection
	local spreadAngle = self.SpreadAngle
	local speed = self.Speed
	local accelerationDelta = self.Acceleration
	local flipbookLayout = self.FlipbookLayout
	local flipbookFramerate = self.FlipbookFramerate
	local flipbookTimer = self._flipbookTimer
	local currentFrame = self._currentFrame

	local spriteResolution = if self.SpriteResolution
		then Vector2.one * self.SpriteResolution
		else Vector2.new(DEFAULT_SPRITE_RESOLUTION, DEFAULT_SPRITE_RESOLUTION)

	local nextAcceleration = acceleration
	local nextPosition = basePosition
	local nextTransparency: any = transparencySpec
	local nextColor: any = colorSpec
	local nextSize: any = sizeSpec
	local nextRotation = self._displayRotation + self.RotSpeed * dt
	local nextFrame = currentFrame
	local nextFlipbookTimer = flipbookTimer
	local rectSize: Vector2? = nil
	local rectOffset: Vector2? = nil

	local alpha = math.min(1, (os.clock() - self._started) / lifetime)

	local eval = evalDirection(emissionDirection)
	local theta = math.rad(spreadAngle)

	nextAcceleration = acceleration + accelerationDelta * dt

	local direction = Vector2.new(
		eval.X * math.cos(theta) - eval.Y * math.sin(theta),
		eval.X * math.sin(theta) + eval.Y * math.cos(theta)
	)

	local target = vector2ToUDim2((direction * speed * lifetime) + nextAcceleration)
	local offset = basePosition + target
	nextPosition = lerpUDim2(basePosition, offset, alpha)

	if typeof(colorSpec) == "ColorSequence" then
		nextColor = evalColorSequence(colorSpec, alpha)
	elseif typeof(colorSpec) == "Color3" then
		nextColor = colorSpec
	end

	if typeof(sizeSpec) == "NumberSequence" then
		nextSize = evalNumberSequence(sizeSpec, alpha)
	end

	if typeof(transparencySpec) == "NumberSequence" then
		nextTransparency = evalNumberSequence(transparencySpec, alpha)
	end

	if flipbookLayout and flipbookLayout ~= Enum.ParticleFlipbookLayout.None and flipbookFramerate then
		nextFlipbookTimer += dt
		local frameInterval = 1 / flipbookFramerate

		if nextFlipbookTimer >= frameInterval then
			nextFlipbookTimer = 0
			nextFrame += 1

			local clampedFrame, nextRectSize, nextRectOffset =
				computeFlipbookFrame(nextFrame, flipbookLayout, spriteResolution)
			nextFrame = clampedFrame
			rectSize = nextRectSize
			rectOffset = nextRectOffset
		end
	end

	self._currentAcceleration = nextAcceleration
	self._flipbookTimer = nextFlipbookTimer
	self._currentFrame = nextFrame
	self._displayRotation = nextRotation

	return {
		position = nextPosition,
		size = nextSize,
		transparency = nextTransparency,
		color = nextColor,
		rotation = nextRotation,
		rectSize = rectSize,
		rectOffset = rectOffset,
	}
end

function ParticleClass.Apply(self: Particle)
	local frame = self._pendingFrame
	if not frame then
		return
	end

	local label = self._label
	label.Size = UDim2.fromOffset(frame.size, frame.size)
	label.Position = frame.position
	label.ImageTransparency = frame.transparency
	label.ImageColor3 = frame.color
	label.Rotation = frame.rotation

	if frame.rectSize and frame.rectOffset then
		label.ImageRectSize = frame.rectSize
		label.ImageRectOffset = frame.rectOffset
	end
end

function ParticleClass.Destroy(self: Particle)
	local label = self._label
	if label then
		ParticlePool.release(label)
	end
	setmetatable(self, nil)
end

return Constructor
