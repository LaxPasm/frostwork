--!strict
--[[
	Full-screen dim overlay for prompt/dialog UI. Driven by a fade binding (0 = hidden, 1 = shown).
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Packages = ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("Packages")
local UIComponents = ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("Components"):WaitForChild("UIComponents")
local React = require(Packages:WaitForChild("React"))
local PromptHazardBars = require(UIComponents:WaitForChild("PromptHazardBars"))

local DIM_TRANSPARENCY = 0.5
local HIDDEN_TRANSPARENCY = 1

export type FadeBinding = {
	getValue: (self: FadeBinding) -> number,
	map: <U>(self: FadeBinding, predicate: (number) -> U) -> any,
}

export type Props = {
	fade: FadeBinding,
}

local function dimTransparency(fade: number): number
	return HIDDEN_TRANSPARENCY + (DIM_TRANSPARENCY - HIDDEN_TRANSPARENCY) * fade
end

local function PromptBackground(props: Props)
	local fade = props.fade

	return React.createElement("Frame", {
		Name = "PromptBackground",
		Size = UDim2.fromScale(1, 1),
		Position = UDim2.fromScale(0, 0),
		AnchorPoint = Vector2.new(0, 0),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Active = fade:map(function(amount: number)
			return amount > 0
		end),
	}, {
		Dim = React.createElement("Frame", {
			Name = "Dim",
			Size = UDim2.fromScale(1, 1),
			BackgroundColor3 = Color3.new(0, 0, 0),
			BackgroundTransparency = fade:map(dimTransparency),
			ZIndex = 10,
			BorderSizePixel = 0,
			Active = false,
		}),
		HazardBars = React.createElement(PromptHazardBars, {
			fade = fade,
		}),
	})
end

return PromptBackground
