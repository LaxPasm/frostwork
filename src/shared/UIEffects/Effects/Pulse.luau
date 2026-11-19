--!strict
--[[
	Pulse — a slow, continuous breathing highlight: fade up, hold, fade down.

	A UI Effect Kit effect module. It draws ONE cycle and nothing else; the
	controller owns when (and whether) this plays. Interval = 0 and Jitter = 0
	by default, so each breath chains straight into the next with no rest -
	"breathing" is a cycle effect whose rest period is zero, not a mechanism.

	WHY THE OVERLAY STAYS VISIBLE ONCE SHOWN. A Pulse that toggled Visible off
	between cycles would pop at every Interval = 0 boundary. The overlay IS the
	resting state here (RestTransparency is high - "just barely there"), so the
	first Play shows it and only Stop/Unmount ever touch visibility. Each
	tween starts and ends at RestTransparency, so back-to-back breaths are
	seamless by construction.

	WHY SINE/INOUT/REVERSES. The exact tween shape LeverPulseController already
	uses for its world-space Highlight. RepeatCount = 1 + Reverses = true
	walks up to the peak and back inside one scheduler cycle; the scheduler
	owns repetition, the tween owns one breath.
]]

local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")

local OVERLAY_NAME = "UIEffect_Pulse"

local Effect = {}
Effect.Name = "Pulse"

-- Enabled/Interval/Jitter/Delay are consumed by the controller; Duration and
-- the two transparencies by this module. Interval/Jitter whole numbers only:
-- the scheduler draws rest periods with math.random(m, n), which truncates.
Effect.Defaults = {
	Enabled = true,
	Interval = 0,
	Jitter = 0,
	Delay = -1,
	Duration = 2.2,
	RestTransparency = 0.85,
	PeakTransparency = 0.15,
	Color = Color3.new(1, 1, 1),
}

-- Warn-once-per-element set for transparent backgrounds (weak keys: warn
-- once per element lifetime, and let dead elements be collected).
local warnedTransparent: { [GuiObject]: boolean } = setmetatable({}, { __mode = "k" })

--[[ Same refusals as Glint: the overlay is a full-size child, so a layout
     child would lay it out as one more cell and a UIPadding child would
     inset it off the target. The fix is the same: tag the background Frame. ]]
function Effect.Accepts(target: GuiObject): (boolean, string?)
	if target:FindFirstChildWhichIsA("UIGridStyleLayout") then
		return false, "a UIListLayout/UIGridLayout/UIPageLayout/UITableLayout child would lay the pulse overlay out as one more cell. Tag the background Frame instead."
	end
	if target:FindFirstChildWhichIsA("UIPadding") then
		return false, "a UIPadding child insets the overlay so it would no longer cover the element. Tag the background Frame instead."
	end

	-- Same one-time Studio warning Glint gives: a transparent surface turns
	-- the resting overlay into a visible soft rectangle nobody asked for.
	if target.BackgroundTransparency >= 0.99 and RunService:IsStudio() and not warnedTransparent[target] then
		warnedTransparent[target] = true
		warn("[UIEffectKit] Pulse on " .. target:GetFullName()
			.. " has a fully transparent background, so the resting overlay will read as a bare rectangle. Tag the element's visible background frame instead.")
	end

	return true, nil
end

type PulseState = {
	target: GuiObject,
	overlay: Instance?,
	corner: UICorner?,
	tween: Tween?,
	rest: number?,
}

local function applyInteractionLock(overlay: Instance)
	-- Interactable's existence could not be confirmed via MCP at design time;
	-- the pcall is the design's stated hedge.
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

local function syncCorner(state: PulseState, target: GuiObject)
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

-- Same rule as Glint: the overlay rides above everything else in the target
-- without ever stealing a child slot from a layout.
local function syncZIndex(state: PulseState, target: GuiObject)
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

function Effect.Mount(target: GuiObject): PulseState
	return {
		target = target,
		overlay = nil,
		corner = nil,
		tween = nil,
		rest = nil,
	}
end

function Effect.Play(state: PulseState, config: {[string]: any}, onComplete: () -> ())
	local target = state.target

	-- Self-healing, same rule as Glint: a caller that wiped the target's
	-- children destroyed our overlay; rebuild instead of dying silently.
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

	local rest = math.clamp(tonumber(config.RestTransparency) :: number, 0, 1)
	local peak = math.clamp(tonumber(config.PeakTransparency) :: number, 0, 1)
	local duration = math.max(tonumber(config.Duration) :: number, 0.01)

	overlay.BackgroundColor3 = config.Color :: Color3
	overlay.Visible = true
	state.rest = rest
	overlay.BackgroundTransparency = rest

	local tween = TweenService:Create(
		overlay,
		TweenInfo.new(duration / 2, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, 1, true),
		{ BackgroundTransparency = peak }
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
		if playbackState == Enum.PlaybackState.Completed then
			onComplete()
		end
	end)
	tween:Play()
end

function Effect.Stop(state: PulseState)
	-- Idempotent. Cancels the breath WITHOUT calling onComplete. The overlay
	-- keeps the look at its rest transparency; Unmount owns hiding.
	if state.tween ~= nil then
		state.tween:Destroy()
		state.tween = nil
	end
	if state.overlay ~= nil then
		state.overlay.BackgroundTransparency = state.rest or 1
	end
end

function Effect.Unmount(state: PulseState)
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