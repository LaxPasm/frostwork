--!strict
--[[
	NotificationStyles
	====================================================================
	Client-side notification styling and theming framework.

	Each style is a "dresser" function that receives the base toast props
	and returns a modified render function + extra children.

	Usage — register a style:
		local Styles = require(...NotificationStyles)
		Styles.Register("gold", {
			BackgroundColor3 = Color3.fromRGB(30, 25, 15),
			AccentColor = Color3.fromRGB(255, 215, 0),
			HeaderColor = Color3.fromRGB(255, 215, 0),
			TextColor = Color3.fromRGB(255, 248, 220),
			StrokeColor = Color3.fromRGB(180, 140, 50),
			Gradient = ColorSequence.new({
				ColorSequenceKeypoint.new(0, Color3.fromRGB(40, 32, 18)),
				ColorSequenceKeypoint.new(1, Color3.fromRGB(22, 18, 10)),
			}),
			ExtraChildren = function(opacity) return {
				Shimmer = Roact.createElement("Frame", { ... }),
			} end,
		})

	Usage — apply to a preset:
		Presets.Register("YouWon", {
			message = "You won!",
			type = "success",
			duration = 4,
			style = "gold",
		})

	Built-in styles: "default", "gold", "rainbow", "glass", "dark"
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("Packages")
local Roact = require(Packages:WaitForChild("Roact"))

export type StyleDef = {
	BackgroundColor3: Color3,
	AccentColor: Color3,
	HeaderColor: Color3,
	TextColor: Color3,
	StrokeColor: Color3,
	Gradient: ColorSequence,
	ParticleEffect: string?,
}

local _styles: { [string]: StyleDef } = {}

local NotificationStyles = {}

function NotificationStyles.Register(name: string, def: StyleDef)
	_styles[name] = def
end

function NotificationStyles.Get(name: string): StyleDef?
	return _styles[name]
end

function NotificationStyles.Has(name: string): boolean
	return _styles[name] ~= nil
end

-- ============================================================================
-- BUILT-IN STYLES
-- ============================================================================

-- Default: sleek dark grey with type-colored accent
NotificationStyles.Register("default", {
	BackgroundColor3 = Color3.fromRGB(30, 30, 36),
	AccentColor = Color3.fromRGB(59, 130, 246),
	HeaderColor = Color3.fromRGB(59, 130, 246),
	TextColor = Color3.fromRGB(243, 244, 246),
	StrokeColor = Color3.fromRGB(55, 55, 65),
	Gradient = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(35, 35, 42)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(25, 25, 30)),
	}),
	ParticleEffect = nil,
})

-- Gold: premium victory feel
NotificationStyles.Register("gold", {
	BackgroundColor3 = Color3.fromRGB(30, 25, 15),
	AccentColor = Color3.fromRGB(255, 215, 0),
	HeaderColor = Color3.fromRGB(255, 215, 0),
	TextColor = Color3.fromRGB(255, 248, 220),
	StrokeColor = Color3.fromRGB(180, 140, 50),
	Gradient = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(45, 36, 18)),
		ColorSequenceKeypoint.new(0.5, Color3.fromRGB(35, 28, 14)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(22, 18, 10)),
	}),
	ParticleEffect = "gold_sparkle",
})

-- Glass: frosted translucent look
NotificationStyles.Register("glass", {
	BackgroundColor3 = Color3.fromRGB(20, 20, 25),
	AccentColor = Color3.fromRGB(150, 200, 255),
	HeaderColor = Color3.fromRGB(200, 220, 255),
	TextColor = Color3.fromRGB(230, 240, 255),
	StrokeColor = Color3.fromRGB(100, 130, 180),
	Gradient = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(30, 35, 50)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(15, 18, 28)),
	}),
	ParticleEffect = nil,
})

-- Dark: minimal, no accent color
NotificationStyles.Register("dark", {
	BackgroundColor3 = Color3.fromRGB(15, 15, 18),
	AccentColor = Color3.fromRGB(80, 80, 90),
	HeaderColor = Color3.fromRGB(180, 180, 190),
	TextColor = Color3.fromRGB(200, 200, 210),
	StrokeColor = Color3.fromRGB(40, 40, 48),
	Gradient = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(22, 22, 26)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(12, 12, 14)),
	}),
	ParticleEffect = nil,
})

return NotificationStyles
