--!strict
--[[
	ReadyFlash — one-shot, triggered: "this just became available".

	An upgrade finishing, a repair completing, a reward becoming claimable -
	the instant something transitions from locked to ready.

	A UI Effect Kit effect module. It draws ONE cycle and nothing else. This is
	a TRIGGERED effect: Interval is set very large so the entry never
	meaningfully self-refires, and callers drive it with PlayNow at the exact
	moment the state flips:

	    UIEffectController:Apply(card, "ReadyFlash")   -- once, e.g. in Init
	    UIEffectController:PlayNow(card, "ReadyFlash") -- when the state flips

	AUTHORING RULE (decided 2026-09-24): only call PlayNow on an element that
	is ALREADY VISIBLE. The scheduler defers a cycle that lands on a hidden
	element to a hidden-recheck, and a triggered effect's huge Interval means
	that recovery reschedule lands ~days out - the flash would be silently
	swallowed. Fire the flash from inside the same code path that just made
	the panel visible, never from a state event that can fire while closed.
]]

local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")

local OVERLAY_NAME = "UIEffect_ReadyFlash"

local Effect = {}
Effect.Name = "ReadyFlash"

Effect.Defaults = {
	Enabled = true,
	Interval = 1000000,
	Jitter = 0,
	Delay = -1,
	Duration = 0.5,
	Color = Color3.new(1, 0.9, 0.4),
	Intensity = 0.85,
}

local warnedTransparent: { [GuiObject]: boolean } = setmetatable({}, { __mode = "k" })

function Effect.Accepts(target: GuiObject): (boolean, string?)
	if target:FindFirstChildWhichIsA("UIGridStyleLayout") then
		return false, "a UIListLayout/UIGridLayout/UIPageLayout/UITableLayout child would lay the flash overlay out as one more cell. Tag the background Frame instead."
	end
	if target:FindFirstChildWhichIsA("UIPadding") then
		return false, "a UIPadding child insets the overlay so it would no longer cover the element. Tag the background Frame instead."
	end

	if target.BackgroundTransparency >= 0.99 and RunService:IsStudio() and not warnedTransparent[target] then
		warnedTransparent[target] = true
		warn("[UIEffectKit] ReadyFlash on " .. target:GetFullName()
			.. " has a fully transparent background, so the flash will draw as a bare rectangle. Tag the element's visible background frame instead.")
	end

	return true, nil
end

type ReadyFlashState = {
	target: GuiObject,
	overlay: Instance?,
	corner: UICorner?,
	tween: Tween?,
}

local function applyInteractionLock(overlay: Instance)
	pcall(function()
		(overlay :: any).Interactable = false
	end)
end

local function buildOverlay(target: GuiObject): (Instance, UICorner)
	local overlay = Instance.new("Frame")
	overlay.Name = OVERLAY_NAME
	overlay.BackgroundColor3 = Color3.new(1, 1, 1)
	overlay.BackgroundTransparency = 1
	overlay.BorderSizePixel = 0
	overlay.AnchorPoint = Vector2.new(0, 0)
	overlay.Position = UDim2.fromScale(0, 0)
	overlay.Size = UDim2.fromScale(1, 1)
	overlay.Visible = false
	overlay.Active = false
	overlay.Selectable = false
	overlay.AutoLocalize = false
	applyInteractionLock(overlay)

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 0)
	corner.Parent = overlay

	overlay.Parent = target
	return overlay, corner
end

local function syncCorner(state: ReadyFlashState, target: GuiObject)
	local corner = state.corner
	if corner == nil then
		return
	end
	local targetCorner = target:FindFirstChildOfClass("UICorner")
	corner.CornerRadius = if targetCorner then targetCorner.CornerRadius else UDim.new(0, 0)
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

local function syncZIndex(state: ReadyFlashState, target: GuiObject)
	local overlay = state.overlay
	if overlay == nil then
		return
	end
	local maxZ = 0
	local screenGui = enclosingScreenGui(target)
	if screenGui and screenGui.ZIndexBehavior == Enum.ZIndexBehavior.Sibling then
		for _, child in ipairs(target:GetChildren()) do
			if child:IsA("GuiObject") and child ~= overlay then
				maxZ = math.max(maxZ, (child :: GuiObject).ZIndex)
			end
		end
	else
		for _, descendant in ipairs(target:GetDescendants()) do
			if descendant:IsA("GuiObject") and descendant ~= overlay then
				maxZ = math.max(maxZ, (descendant :: GuiObject).ZIndex)
			end
		end
	end
	overlay.ZIndex = maxZ + 1
end

--===========================================================================
-- Effect contract
--===========================================================================

function Effect.Mount(target: GuiObject): ReadyFlashState
	return {
		target = target,
		overlay = nil,
		corner = nil,
		tween = nil,
	}
end

function Effect.Play(state: ReadyFlashState, config: {[string]: any}, onComplete: () -> ())
	local target = state.target

	-- Self-healing, same rule as Glint.
	local overlay = state.overlay
	if overlay == nil or overlay.Parent ~= target then
		if overlay ~= nil then
			overlay:Destroy()
		end
		local built, corner = buildOverlay(target)
		state.overlay = built
		state.corner = corner
		overlay = built
	end

	syncCorner(state, target)
	syncZIndex(state, target)

	local duration = math.max(tonumber(config.Duration) :: number, 0.01)
	local intensity = math.clamp(tonumber(config.Intensity) :: number, 0, 1)

	-- Instant-on, tweened-off, no reversing: a flash is an arrival, not a
	-- breath. The gold lands at full strength on the first frame it plays.
	overlay.BackgroundColor3 = config.Color :: Color3
	overlay.BackgroundTransparency = 1 - intensity
	overlay.Visible = true

	local tween = TweenService:Create(
		overlay,
		TweenInfo.new(duration, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ BackgroundTransparency = 1 }
	)
	if state.tween ~= nil then
		state.tween:Destroy()
	end
	state.tween = tween
	tween.Completed:Once(function(playbackState)
		if state.tween ~= tween then
			return
		end
		state.tween = nil
		tween:Destroy()
		if state.overlay ~= nil then
			state.overlay.Visible = false
		end
		if playbackState == Enum.PlaybackState.Completed then
			onComplete()
		end
	end)
	tween:Play()
end

function Effect.Stop(state: ReadyFlashState)
	-- Idempotent. A stopped flash is simply gone.
	if state.tween ~= nil then
		state.tween:Destroy()
		state.tween = nil
	end
	if state.overlay ~= nil then
		state.overlay.Visible = false
		state.overlay.BackgroundTransparency = 1
	end
end

function Effect.Unmount(state: ReadyFlashState)
	if state.tween ~= nil then
		state.tween:Destroy()
		state.tween = nil
	end
	if state.overlay ~= nil then
		state.overlay:Destroy()
		state.overlay = nil
		state.corner = nil
	end
end

return Effect