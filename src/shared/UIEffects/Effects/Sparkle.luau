--!strict
--[[
	Sparkle — one small speck fading in and out per cycle: scattered twinkle.

	For rare/legendary-tier decoration - a twinkle over time rather than
	Glint's one moving band. Deliberately ONE speck per cycle: a burst needs
	either several simultaneous tweens per Play or a ParticleEmitter approach
	(a continuous-emission shape that does not fit the cycle contract), while
	one speck per ~1-second cycle reads as a twinkle over time and costs
	exactly what Glint already costs.

	WHY A PLAIN CIRCLE FRAME, NO IMAGE ASSET. The speck is a Frame with a
	UICorner of 0.5 scale - a circle - with zero asset dependency. An earlier
	draft guessed at an rbxasset texture path that was never confirmed to
	resolve in this place; rather than depend on an unverified asset, the
	module draws the speck itself.

	WHY A FRESH SPECK EVERY PLAY. Glint's overlay heals itself across callers
	wiping children because its overlay is a permanent fixture worth healing.
	A speck is not: a Play after any interference simply builds a new one,
	so there is no self-healing case to design for - just rebuild.
]]

local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")

local SPECK_NAME = "UIEffect_Sparkle"
local PEAK_TRANSPARENCY = 0.1 -- speck's brightest point (v1: fixed, not configurable)

local Effect = {}
Effect.Name = "Sparkle"

Effect.Defaults = {
	Enabled = true,
	Interval = 1,
	Jitter = 0,
	Delay = -1,
	Duration = 0.5,
	Size = 0.08,
	Color = Color3.new(1, 1, 1),
}

-- Warn-once-per-element set for transparent backgrounds.
local warnedTransparent: { [GuiObject]: boolean } = setmetatable({}, { __mode = "k" })

--[[ Same structural refusals as Glint: the speck is positioned in the
     target's own coordinate space, so a layout child would lay it out as
     one more cell and padding would shift the space it lives in. ]]
function Effect.Accepts(target: GuiObject): (boolean, string?)
	if target:FindFirstChildWhichIsA("UIGridStyleLayout") then
		return false, "a UIListLayout/UIGridLayout/UIPageLayout/UITableLayout child would lay the sparkle speck out as one more cell. Tag the background Frame instead."
	end
	if target:FindFirstChildWhichIsA("UIPadding") then
		return false, "a UIPadding child shifts the coordinate space the speck is positioned in. Tag the background Frame instead."
	end

	if target.BackgroundTransparency >= 0.99 and RunService:IsStudio() and not warnedTransparent[target] then
		warnedTransparent[target] = true
		warn("[UIEffectKit] Sparkle on " .. target:GetFullName()
			.. " has a fully transparent background, so the speck will twinkle over nothing. Tag the element's visible background frame instead.")
	end

	return true, nil
end

type SparkleState = {
	target: GuiObject,
	speck: Instance?,
	tween: Tween?,
}

local function applyInteractionLock(speck: Instance)
	pcall(function()
		(speck :: any).Interactable = false
	end)
end

local function enclosingScreenGui(target: GuiObject): ScreenGui?
	local node: Instance? = target
	while node ~= nil do
		if node:IsA("ScreenGui") then
			return node
		end
		node = node.Parent
	end
	return nil
end

local function syncZIndex(speck: GuiObject, target: GuiObject)
	local maxZ = 0
	local screenGui = enclosingScreenGui(target)
	if screenGui and screenGui.ZIndexBehavior == Enum.ZIndexBehavior.Sibling then
		for _, child in ipairs(target:GetChildren()) do
			if child:IsA("GuiObject") and child ~= speck then
				maxZ = math.max(maxZ, (child :: GuiObject).ZIndex)
			end
		end
	else
		for _, descendant in ipairs(target:GetDescendants()) do
			if descendant:IsA("GuiObject") and descendant ~= speck then
				maxZ = math.max(maxZ, (descendant :: GuiObject).ZIndex)
			end
		end
	end
	speck.ZIndex = maxZ + 1
end

--===========================================================================
-- Effect contract
--===========================================================================

function Effect.Mount(target: GuiObject): { target: GuiObject, speck: Instance?, tween: Tween? }
	return {
		target = target,
		speck = nil,
		tween = nil,
	}
end

function Effect.Play(state, config: {[string]: any}, onComplete: () -> ())
	local target = state.target

	-- A previous speck still mid-fade (overlapping Play) is simply replaced.
	if state.tween ~= nil then
		state.tween:Destroy()
		state.tween = nil
	end
	if state.speck ~= nil then
		state.speck:Destroy()
		state.speck = nil
	end

	local duration = math.max(tonumber(config.Duration) :: number, 0.01)
	local sizeFraction = math.clamp(tonumber(config.Size) :: number, 0.005, 0.5)

	-- Speck diameter is a fraction of the target's SHORTER side, so the
	-- speck reads the same on wide and tall elements.
	local shortSide = math.min(target.AbsoluteSize.X, target.AbsoluteSize.Y)
	local px = math.max(shortSide * sizeFraction, 2)

	-- Kept inside [0.1, 0.9] so a speck at the very edge never clips.
	local x = 0.1 + math.random() * 0.8
	local y = 0.1 + math.random() * 0.8

	local speck = Instance.new("Frame")
	speck.Name = SPECK_NAME
	speck.BackgroundColor3 = config.Color :: Color3
	speck.BackgroundTransparency = 1
	speck.BorderSizePixel = 0
	speck.AnchorPoint = Vector2.new(0.5, 0.5)
	speck.Position = UDim2.fromScale(x, y)
	speck.Size = UDim2.fromOffset(px, px)
	speck.Active = false
	speck.Selectable = false
	speck.AutoLocalize = false
	applyInteractionLock(speck)

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0.5, 0)
	corner.Parent = speck

	syncZIndex(speck, target)
	speck.Parent = target
	state.speck = speck

	local tween = TweenService:Create(
		speck,
		TweenInfo.new(duration / 2, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, 1, true),
		{ BackgroundTransparency = PEAK_TRANSPARENCY }
	)
	state.tween = tween
	tween.Completed:Once(function(playbackState)
		if state.tween ~= tween then
			return
		end
		state.tween = nil
		tween:Destroy()
		if state.speck ~= nil then
			state.speck:Destroy()
			state.speck = nil
		end
		if playbackState == Enum.PlaybackState.Completed then
			onComplete()
		end
	end)
	tween:Play()
end

function Effect.Stop(state)
	-- Idempotent. A stopped twinkle is simply gone.
	if state.tween ~= nil then
		state.tween:Destroy()
		state.tween = nil
	end
	if state.speck ~= nil then
		state.speck:Destroy()
		state.speck = nil
	end
end

function Effect.Unmount(state)
	if state.tween ~= nil then
		state.tween:Destroy()
		state.tween = nil
	end
	if state.speck ~= nil then
		state.speck:Destroy()
		state.speck = nil
	end
end

return Effect