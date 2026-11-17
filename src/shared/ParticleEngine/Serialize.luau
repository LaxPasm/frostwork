--!strict
--!optimize 2
--[[
	Shared wire-format serialization for ParticleEngine PublicAPI and Runner.
]]

local Serialize = {}

Serialize.VALID_KEYS = {
	Color = true,
	Size = true,
	Texture = true,
	Transparency = true,
	ZOffset = true,
	Parent = true,
	EmissionDirection = true,
	Enabled = true,
	Lifetime = true,
	Rate = true,
	Rotation = true,
	RotSpeed = true,
	Speed = true,
	SpreadAngle = true,
	Acceleration = true,
	TimeScale = true,
	AspectRatio = true,
	FlipbookLayout = true,
	FlipbookFramerate = true,
	FlipbookStartRandom = true,
}

local function parseEnum(value: string): EnumItem?
	local enumName, enumItem = value:match("Enum%.([^.]+)%.(.+)")
	if not enumName or not enumItem then
		return nil
	end

	local enumContainer = Enum[enumName]
	if enumContainer then
		return enumContainer[enumItem]
	end

	return nil
end

local function serializeColor(value: any): (any?, string?)
	if typeof(value) == "Color3" then
		return { _type = "Color3", r = value.R, g = value.G, b = value.B }
	end

	if typeof(value) == "ColorSequence" then
		local keypoints = table.create(#value.Keypoints)
		for index, keypoint in value.Keypoints do
			keypoints[index] = {
				time = keypoint.Time,
				color = { r = keypoint.Value.R, g = keypoint.Value.G, b = keypoint.Value.B },
			}
		end

		return { _type = "ColorSequence", keypoints = keypoints }
	end

	return nil, "Color must be a Color3 or ColorSequence"
end

local function serializeNumberSequence(value: any): (any?, string?)
	if typeof(value) == "NumberSequence" then
		local keypoints = table.create(#value.Keypoints)
		for index, keypoint in value.Keypoints do
			keypoints[index] = {
				time = keypoint.Time,
				value = keypoint.Value,
				envelope = keypoint.Envelope,
			}
		end

		return { _type = "NumberSequence", keypoints = keypoints }
	end

	if typeof(value) == "number" then
		return { _type = "constant", value = value }
	end

	return nil, "Expected number or NumberSequence"
end

local function serializeNumberRange(value: any): (any?, string?)
	if typeof(value) == "NumberRange" then
		return { _type = "NumberRange", min = value.Min, max = value.Max }
	end

	if typeof(value) == "number" then
		return { _type = "constant", min = value, max = value }
	end

	return nil, "Expected number or NumberRange"
end

local function serializeEnum(value: any): (any?, string?)
	if typeof(value) == "EnumItem" then
		return tostring(value)
	end

	return nil, "Expected EnumItem"
end

local function serializeVector2(value: any): (any?, string?)
	if typeof(value) == "Vector2" then
		return { _type = "Vector2", x = value.X, y = value.Y }
	end

	return nil, "Expected Vector2"
end

function Serialize.serializeValue(key: string, value: any): (any?, string?)
	if value == nil then
		return nil
	end

	if key == "Color" then
		return serializeColor(value)
	elseif key == "Size" or key == "Transparency" then
		return serializeNumberSequence(value)
	elseif key == "ZOffset" or key == "Lifetime" or key == "Rotation" or key == "RotSpeed" or key == "Speed" or key == "FlipbookFramerate" then
		return serializeNumberRange(value)
	elseif key == "Texture" then
		if typeof(value) == "string" then
			return value
		end
		return nil, "Texture must be a string"
	elseif key == "Parent" then
		if typeof(value) == "Instance" then
			return value
		end
		return nil, "Parent must be an Instance"
	elseif key == "EmissionDirection" then
		if typeof(value) == "string" then
			return value
		end
		return nil, "EmissionDirection must be a string"
	elseif key == "Enabled" or key == "FlipbookStartRandom" then
		if typeof(value) == "boolean" then
			return value
		end
		return nil, key .. " must be a boolean"
	elseif key == "Rate" or key == "SpreadAngle" or key == "TimeScale" or key == "AspectRatio" then
		if typeof(value) == "number" then
			return value
		end
		return nil, key .. " must be a number"
	elseif key == "FlipbookLayout" then
		return serializeEnum(value)
	elseif key == "Acceleration" then
		return serializeVector2(value)
	end

	return nil, "Unsupported key provided"
end

function Serialize.deserializeColor(value: any): any
	if typeof(value) ~= "table" then
		return value
	end

	if value._type == "Color3" then
		return Color3.new(value.r, value.g, value.b)
	elseif value._type == "ColorSequence" then
		local keypoints = table.create(#value.keypoints)
		for index, keypoint in value.keypoints do
			keypoints[index] = ColorSequenceKeypoint.new(
				keypoint.time,
				Color3.new(keypoint.color.r, keypoint.color.g, keypoint.color.b)
			)
		end
		return ColorSequence.new(keypoints)
	end

	return nil
end

function Serialize.deserializeNumberSequence(value: any): any
	if typeof(value) ~= "table" then
		return value
	end

	if value._type == "NumberSequence" then
		local keypoints = table.create(#value.keypoints)
		for index, keypoint in value.keypoints do
			keypoints[index] = NumberSequenceKeypoint.new(keypoint.time, keypoint.value, keypoint.envelope)
		end
		return NumberSequence.new(keypoints)
	elseif value._type == "constant" then
		return value.value
	end

	return nil
end

function Serialize.deserializeNumberRange(value: any): any
	if typeof(value) ~= "table" then
		return value
	end

	if value._type == "NumberRange" or value._type == "constant" then
		return NumberRange.new(value.min, value.max)
	end

	return nil
end

function Serialize.deserializeVector2(value: any): any
	if typeof(value) ~= "table" then
		return value
	end

	if value._type == "Vector2" then
		return Vector2.new(value.x, value.y)
	end

	return nil
end

function Serialize.deserializeValue(key: string, value: any): any
	if value == nil then
		return nil
	end

	if key == "Color" then
		return Serialize.deserializeColor(value)
	elseif key == "Size" or key == "Transparency" then
		return Serialize.deserializeNumberSequence(value)
	elseif key == "ZOffset" or key == "Lifetime" or key == "Rotation" or key == "RotSpeed" or key == "Speed" or key == "FlipbookFramerate" then
		return Serialize.deserializeNumberRange(value)
	elseif key == "Texture" then
		return value
	elseif key == "Parent" then
		return value
	elseif key == "EmissionDirection" then
		return value
	elseif key == "Enabled" or key == "FlipbookStartRandom" then
		return value
	elseif key == "Rate" or key == "SpreadAngle" or key == "TimeScale" or key == "AspectRatio" then
		return value
	elseif key == "FlipbookLayout" then
		if typeof(value) == "string" then
			return parseEnum(value)
		end
		return value
	elseif key == "Acceleration" then
		return Serialize.deserializeVector2(value)
	end

	return nil
end

function Serialize.serializeConfig(config: { [string]: any }): ({ [string]: any }?, string?)
	if typeof(config) ~= "table" then
		return nil, "Emitter config must be a table"
	end

	local normalized: { [string]: any } = {}
	local invalidKeys: { string } = table.create(0)

	for key, value in config do
		if Serialize.VALID_KEYS[key] then
			local serialized, err = Serialize.serializeValue(key, value)
			if err then
				return nil, string.format("%s is invalid: %s", key, err)
			end
			normalized[key] = serialized
		else
			table.insert(invalidKeys, key)
		end
	end

	if #invalidKeys > 0 then
		return nil, string.format("Unsupported keys provided: %s", table.concat(invalidKeys, ", "))
	end

	return normalized
end

function Serialize.deserializeConfig(config: { [string]: any }): { [string]: any }
	if typeof(config) ~= "table" then
		return {}
	end

	local output: { [string]: any } = {}
	for key, value in config do
		local parsed = Serialize.deserializeValue(key, value)
		if parsed ~= nil then
			output[key] = parsed
		end
	end

	return output
end

function Serialize.normalizeEmitterPayload(emitterId: string, config: { [string]: any }): ({ emitterId: string, config: { [string]: any } }?, string?)
	if typeof(emitterId) ~= "string" or emitterId == "" then
		return nil, "Emitter id must be a non-empty string"
	end

	local normalized, err = Serialize.serializeConfig(config)
	if not normalized then
		return nil, err
	end

	return { emitterId = emitterId, config = normalized }
end

return Serialize
