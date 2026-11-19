--!strict
--[[
	Shimmer — a colour band sweeping across an element's fill or its text.

	THE TEXT PATH GLINT REFUSES. Glint draws a white FRAME over its target,
	which is meaningless on a transparent TextLabel (v1 refuses those
	outright). This is the other path: a UIGradient whose COLOR sequence
	carries the band, tweened across Offset. On a TextLabel the gradient
	tints the glyphs, so a band of colour slides through the letters.

	ONE GRADIENT, ONE OWNER. Shimmer CREATES its gradient and REFUSES a
	target that already carries a foreign UIGradient: two gradients modulate
	one object, and whether they compound or one silently wins was never
	verified in this place. The fix is one line at the caller - drop the old
	gradient and let the effect own the label.

	THE SWEEP RANGE IS +/- (1 + Width), NOT +/- 1. Glint's header flags its
	+/-1 range as unverified for wide bands: a band wider than the remaining
	offset never fully clears an edge. One extra term removes the question.

	THE GRADIENT IS NEVER HIDDEN. Unlike the overlay effects there is no
	Visible to toggle - the band is the resting state between sweeps too, so
	every Play re-syncs config and re-arms the offset. A zero-rest schedule
	(Interval = 0, the default) chains sweeps into a continuous shimmer.
]]

local TweenService = game:GetService("TweenService")

local GRADIENT_NAME = "UIEffect_Shimmer"
local OVERSHOOT = 1

local Effect = {}
Effect.Name = "Shimmer"

-- Interval/Jitter are whole numbers: the scheduler draws rest periods with
-- math.random(m, n), which truncates.
Effect.Defaults = {
	Enabled = true,
	Interval = 0,
	Jitter = 0,
	Delay = -1,
	Duration = 2.4,
	-- The resting tint, multiplied over the target's own colour. White keeps
	-- whatever the caller set; a tint recolours the whole element.
	ColorA = Color3.new(1, 1, 1),
	-- The band that crosses. The whole escalation of a caller's look is
	-- these two colours plus Duration and Width.
	ColorB = Color3.new(1, 1, 1),
	Width = 0.25,
	Angle = 0,
}

--[[ Same structural refusals as every other overlay-shaped effect: the
     gradient is a child of the target, so a layout child would treat it as
     one more cell and padding would inset the space it sweeps. The
     transparent-text-label refusal is Glint's and does NOT apply here -
     a text label is this effect's primary target. ]]
function Effect.Accepts(target: GuiObject): (boolean, string?)
	if target:FindFirstChildWhichIsA("UIGridStyleLayout") then
		return false, "a UIListLayout/UIGridLayout/UIPageLayout/UITableLayout child would lay the shimmer gradient out as one more child. Tag the background Frame instead."
	end
	if target:FindFirstChildWhichIsA("UIPadding") then
		return false, "a UIPadding child insets the space the gradient sweeps. Tag the background Frame instead."
	end
	for _, child in ipairs(target:GetChildren()) do
		if child:IsA("UIGradient") and child.Name ~= GRADIENT_NAME then
			return false, "the target already has a UIGradient (" .. child.Name .. "); two gradients modulate one object and may compound. Remove the old one and let Shimmer own the label."
		end
	end
	return true, nil
end

type ShimmerState = {
	target: GuiObject,
	gradient: UIGradient?,
	tween: Tween?,
	from: Vector2?,
	to: Vector2?,
	band: number,
}

--[[ WHICH BAND IS SHOWING.

     ColorB is either a single Color3 - the original shape, and what every
     caller passed before this - or an ARRAY of them, in which case each Play
     advances one entry and wraps. That is the whole multi-colour mechanism: a
     caller with two colours hands both over and they alternate, and there
     is no queue, no callback and no per-frame state outside the band counter.

     THE 0.1s BETWEEN SWEEPS IS NOT HERE. The controller that schedules plays
     already floors every gap at 0.1s (UIEffectController, the floorDue line in
     _evaluate), so a two-band cycle takes 2 x (Duration + 0.1) on its own. This
     module only has to say WHICH colour, never WHEN. ]]
local function bandColor(state: ShimmerState, config): Color3
	local b = config.ColorB
	if type(b) ~= "table" then
		return b :: Color3
	end
	local list = b :: { Color3 }
	if #list == 0 then
		-- An empty list is a caller with nothing to show. Fall back to the
		-- resting tint rather than indexing nil: a band of ColorA is simply no
		-- band, which is the honest reading.
		return config.ColorA :: Color3
	end
	state.band = state.band % #list + 1
	return list[state.band]
end

local function ensureGradient(state: ShimmerState): UIGradient?
	local target = state.target
	local gradient = state.gradient
	if gradient ~= nil and gradient.Parent == target then
		return gradient
	end
	if state.tween ~= nil then
		state.tween:Destroy()
		state.tween = nil
	end
	if gradient ~= nil then
		gradient:Destroy()
	end
	gradient = Instance.new("UIGradient")
	gradient.Name = GRADIENT_NAME
	gradient.Parent = target
	state.gradient = gradient
	return gradient
end

local function syncGradient(state: ShimmerState, config: {[string]: any})
	local gradient = state.gradient
	if gradient == nil then
		return
	end
	-- Clamped here, not in the controller: the clamp is what keeps the five
	-- keypoints strictly ordered, which ColorSequence requires.
	local width = math.clamp(tonumber(config.Width) :: number, 0.02, 0.9)
	local a = config.ColorA :: Color3
	local b = bandColor(state, config)
	gradient.Rotation = tonumber(config.Angle) :: number
	gradient.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, a),
		ColorSequenceKeypoint.new(0.5 - width / 2, a),
		ColorSequenceKeypoint.new(0.5, b),
		ColorSequenceKeypoint.new(0.5 + width / 2, a),
		ColorSequenceKeypoint.new(1, a),
	})
	local reach = 1 + width + OVERSHOOT * width
	state.from = Vector2.new(-reach, 0)
	state.to = Vector2.new(reach, 0)
end

--===========================================================================
-- Effect contract
--===========================================================================

function Effect.Mount(target: GuiObject): ShimmerState
	return {
		target = target,
		gradient = nil,
		tween = nil,
		from = nil,
		to = nil,
		band = 0,
	}
end

function Effect.Play(state: ShimmerState, config: {[string]: any}, onComplete: () -> ())
	-- Self-healing, same rule as Glint: a caller that wiped the target's
	-- children destroyed the gradient; rebuild instead of dying silently.
	local gradient = ensureGradient(state)
	if gradient == nil then
		onComplete()
		return
	end
	syncGradient(state, config)

	local from = state.from :: Vector2
	local to = state.to :: Vector2
	local duration = math.max(tonumber(config.Duration) :: number, 0.01)

	gradient.Offset = from
	local tween = TweenService:Create(
		gradient,
		TweenInfo.new(duration, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut),
		{ Offset = to }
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

function Effect.Stop(state: ShimmerState)
	-- Idempotent. Cancels the sweep WITHOUT calling onComplete. The gradient
	-- keeps its resting tint; Unmount owns removing it.
	if state.tween ~= nil then
		state.tween:Destroy()
		state.tween = nil
	end
end

function Effect.Unmount(state: ShimmerState)
	if state.tween ~= nil then
		state.tween:Destroy()
		state.tween = nil
	end
	if state.gradient ~= nil then
		state.gradient:Destroy()
		state.gradient = nil
		state.from = nil
		state.to = nil
	end
end

return Effect