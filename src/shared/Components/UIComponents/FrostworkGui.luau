--!strict
--[[
	Single ScreenGui for all Frostwork client UI. Each feature mounts under its own full-screen Frame layer.
]]

local Players = game:GetService("Players")

local GUI_NAME = "FrostworkGui"

export type LayerName = "Prompt" | "Confetti" | "Particles" | "Notifications" | "Iris"

local LAYER_Z_INDEX: { [LayerName]: number } = {
	Prompt = 10,
	Confetti = 20,
	Particles = 30,
	Notifications = 40,
	Iris = 100,
}

local FrostworkGui = {
	_screenGui = nil :: ScreenGui?,
	_layers = {} :: { [LayerName]: Frame },
}

local function createLayer(screenGui: ScreenGui, name: LayerName, zIndex: number): Frame
	local layer = Instance.new("Frame")
	layer.Name = name
	layer.Size = UDim2.fromScale(1, 1)
	-- Full-screen layer frames must keep BackgroundTransparency = 1 when inactive; a solid/semi-solid
	-- background on a stacked full-screen frame causes unnecessary GPU overdraw, especially on mobile.
	layer.BackgroundTransparency = 1
	layer.BorderSizePixel = 0
	layer.ClipsDescendants = false
	layer.ZIndex = zIndex
	layer.Parent = screenGui
	return layer
end

function FrostworkGui.Ensure(): ScreenGui
	local existing = FrostworkGui._screenGui
	if existing and existing.Parent then
		return existing
	end

	local playerGui = Players.LocalPlayer:FindFirstChild("PlayerGui")
	if not playerGui then
		error("[FrostworkGui]: PlayerGui is not available")
	end

	local screenGui = playerGui:FindFirstChild(GUI_NAME)
	if not screenGui or not screenGui:IsA("ScreenGui") then
		screenGui = Instance.new("ScreenGui")
		screenGui.Name = GUI_NAME
		screenGui.ResetOnSpawn = false
		-- Ignore the GUI inset (the top bar). FRAMEWORK_GUIDE states this
		-- ScreenGui's contract as ResetOnSpawn = false, IgnoreGuiInset = true,
		-- DisplayOrder = 100; IrisRuntime also tells Iris _config.IgnoreGuiInset
		-- = true, so Iris's GuiOffset math already assumes an un-inset GUI and
		-- shifts every window up by the inset when this is false. ScreenInsets is
		-- the modern replacement and takes precedence, so both are set.
		screenGui.IgnoreGuiInset = true
		screenGui.ScreenInsets = Enum.ScreenInsets.None
		screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
		screenGui.DisplayOrder = 100
		screenGui.Parent = playerGui
	end

	local layers = FrostworkGui._layers
	for layerName, zIndex in LAYER_Z_INDEX do
		local layer = screenGui:FindFirstChild(layerName)
		if not layer or not layer:IsA("Frame") then
			layer = createLayer(screenGui :: ScreenGui, layerName, zIndex)
		else
			layer.ZIndex = zIndex
		end
		layers[layerName] = layer :: Frame
	end

	FrostworkGui._screenGui = screenGui :: ScreenGui
	return screenGui :: ScreenGui
end

function FrostworkGui.GetScreenGui(): ScreenGui
	return FrostworkGui.Ensure()
end

function FrostworkGui.GetLayer(layerName: LayerName): Frame
	FrostworkGui.Ensure()
	local layer = FrostworkGui._layers[layerName]
	assert(layer, `[FrostworkGui]: Missing layer "{layerName}"`)
	return layer
end

return FrostworkGui
