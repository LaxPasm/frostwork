--!strict
--[[
	ToastParticleFX
	====================================================================
	Integration layer between the ParticleEngine and notification toasts.
	Provides pre-configured particle effects that spawn inside toast frames.

	Usage:
		local FX = require(...ToastParticleFX)
		FX.Play("gold_sparkle", toastFrame)
		FX.Play("confetti_burst", toastFrame)

	Effects auto-destroy after their lifetime expires.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local ParticleEngine = require(FrostworkStorage:WaitForChild("ParticleEngine"):WaitForChild("PublicAPI"))

local _activeEmitters: { [string]: boolean } = {}
local _emitterIdCounter = 0

local ToastParticleFX = {}

-- ============================================================================
-- EFFECT DEFINITIONS
-- ============================================================================

local EFFECTS: { [string]: { config: { [string]: any }, burstAmount: number?, duration: number? } } = {
	gold_sparkle = {
		config = {
			Color = ColorSequence.new({
				ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 215, 0)),
				ColorSequenceKeypoint.new(0.5, Color3.fromRGB(255, 240, 150)),
				ColorSequenceKeypoint.new(1, Color3.fromRGB(255, 180, 50)),
			}),
			Size = NumberSequence.new({
				NumberSequenceKeypoint.new(0, 4),
				NumberSequenceKeypoint.new(0.3, 6),
				NumberSequenceKeypoint.new(1, 0),
			}),
			Transparency = NumberSequence.new({
				NumberSequenceKeypoint.new(0, 0),
				NumberSequenceKeypoint.new(0.7, 0.2),
				NumberSequenceKeypoint.new(1, 1),
			}),
			Texture = "rbxassetid://258128463", -- sparkle
			Lifetime = NumberRange.new(0.8, 1.5),
			Speed = NumberRange.new(20, 60),
			SpreadAngle = 180,
			Rotation = NumberRange.new(0, 360),
			RotSpeed = NumberRange.new(-90, 90),
			ZOffset = 10,
		},
		burstAmount = 12,
		duration = 1.5,
	},

	confetti_burst = {
		config = {
			Color = ColorSequence.new({
				ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 50, 50)),
				ColorSequenceKeypoint.new(0.25, Color3.fromRGB(50, 255, 50)),
				ColorSequenceKeypoint.new(0.5, Color3.fromRGB(50, 50, 255)),
				ColorSequenceKeypoint.new(0.75, Color3.fromRGB(255, 255, 50)),
				ColorSequenceKeypoint.new(1, Color3.fromRGB(255, 50, 255)),
			}),
			Size = NumberSequence.new({
				NumberSequenceKeypoint.new(0, 3),
				NumberSequenceKeypoint.new(1, 2),
			}),
			Transparency = NumberSequence.new({
				NumberSequenceKeypoint.new(0, 0),
				NumberSequenceKeypoint.new(0.8, 0.3),
				NumberSequenceKeypoint.new(1, 1),
			}),
			Texture = "rbxassetid://288795586", -- confetti square
			Lifetime = NumberRange.new(1.2, 2.0),
			Speed = NumberRange.new(40, 100),
			SpreadAngle = 180,
			Rotation = NumberRange.new(0, 360),
			RotSpeed = NumberRange.new(-180, 180),
			Acceleration = Vector2.new(0, 80), -- gravity
			ZOffset = 10,
		},
		burstAmount = 20,
		duration = 2.0,
	},

	die_pop = {
		config = {
			Color = ColorSequence.new({
				ColorSequenceKeypoint.new(0,   Color3.fromRGB(255, 255, 255)),
				ColorSequenceKeypoint.new(0.2, Color3.fromRGB(255, 255, 255)),
				ColorSequenceKeypoint.new(1,   Color3.fromRGB(255, 255, 255)),
			}),
			Size = NumberSequence.new({
				NumberSequenceKeypoint.new(0,   7),
				NumberSequenceKeypoint.new(0.3, 9),
				NumberSequenceKeypoint.new(1,   0),
			}),
			Transparency = NumberSequence.new({
				NumberSequenceKeypoint.new(0,   0),
				NumberSequenceKeypoint.new(0.6, 0.1),
				NumberSequenceKeypoint.new(1,   1),
			}),
			Texture = "rbxassetid://258128463", -- gold sparkle (same as gold_sparkle)
			Lifetime = NumberRange.new(0.5, 1.0),
			Speed = NumberRange.new(60, 130),
			SpreadAngle = 180,
			Rotation = NumberRange.new(0, 360),
			RotSpeed = NumberRange.new(-180, 180),
			ZOffset = 15,
		},
		burstAmount = 18,
		duration = 1.2,
	},

	gentle_float = {
		config = {
			Color = ColorSequence.new({
				ColorSequenceKeypoint.new(0, Color3.fromRGB(200, 220, 255)),
				ColorSequenceKeypoint.new(1, Color3.fromRGB(150, 180, 255)),
			}),
			Size = NumberSequence.new({
				NumberSequenceKeypoint.new(0, 2),
				NumberSequenceKeypoint.new(0.5, 3),
				NumberSequenceKeypoint.new(1, 1),
			}),
			Transparency = NumberSequence.new({
				NumberSequenceKeypoint.new(0, 0.3),
				NumberSequenceKeypoint.new(1, 1),
			}),
			Texture = "rbxassetid://258128463", -- sparkle
			Lifetime = NumberRange.new(2, 3),
			Speed = NumberRange.new(5, 15),
			SpreadAngle = 90,
			EmissionDirection = "Top",
			ZOffset = 5,
			Rate = 4,
			Enabled = true,
		},
		burstAmount = nil,
		duration = 3.0,
	},
}

-- ============================================================================
-- PUBLIC API
-- ============================================================================

function ToastParticleFX.Play(effectName: string, parent: GuiObject): string?
	local effect = EFFECTS[effectName]
	if not effect then
		warn("[ToastParticleFX] Unknown effect: " .. effectName)
		return nil
	end

	if not ParticleEngine.IsReady() then
		warn("[ToastParticleFX] Particle engine not ready")
		return nil
	end

	_emitterIdCounter += 1
	local emitterId = "ToastFX_" .. tostring(_emitterIdCounter)

	local config = table.clone(effect.config)
	config.Parent = parent

	local ok, err = ParticleEngine.CreateEmitter(emitterId, config)
	if not ok then
		warn("[ToastParticleFX] Failed to create emitter: " .. tostring(err))
		return nil
	end

	_activeEmitters[emitterId] = true

	-- Burst or sustained
	if effect.burstAmount then
		ParticleEngine.EmitBurst(emitterId, effect.burstAmount)
	end

	-- Auto-cleanup
	local duration = effect.duration or 2
	task.delay(duration, function()
		ParticleEngine.DestroyEmitter(emitterId)
		_activeEmitters[emitterId] = nil
	end)

	return emitterId
end

function ToastParticleFX.Stop(emitterId: string)
	if _activeEmitters[emitterId] then
		ParticleEngine.DestroyEmitter(emitterId)
		_activeEmitters[emitterId] = nil
	end
end

function ToastParticleFX.IsReady(): boolean
	return ParticleEngine.IsReady()
end

return ToastParticleFX
