--!strict
--[[
	BorderGlow — a pulsing outline for "selected" / "equipped" state.

	A UI Effect Kit effect module. It draws ONE cycle and nothing else; the
	controller owns when (and whether) this plays. Interval = 0 and Jitter = 0
	by default, so each breath chains into the next: a continuous breathing
	outline, no rest between breaths.

	WHY THIS IS PULSE'S SIBLING, NOT "PULSE ON A STROKE". Pulse decorates a
	state ("this deserves a look"); Border Glow persists with it (this is the
	selected thing). That persistent meaning is why the stroke is deliberately
	PRESENT AT REST - RestTransparency is faint but visible, so the element
	still reads as "currently selected" between breaths. This is the one
	effect in the kit that draws something while "not playing", and that is
	intentional (decided with the kit's owner, 2026-09-24).

	WHY A SEPARATE STROKE, NOT THE TARGET'S OWN. The target may already carry a
	UIStroke for its own styling (thickness, colour, enabled state we must not
	own). This module builds its own stroke named UIEffect_BorderGlow and
	re-syncs Thickness/Colour from config every cycle, so a designer can
	retune a live element in Studio with no AttributeChanged connections.

	WHY A STUDIO-ONLY WARNING ON EXISTING STROKES, NOT A REFUSAL. Multiple
	UIStroke children on one element are understood to render as compounding
	outlines rather than one silently winning - plausible, not verified
	against this place's own rendering, so the module says so once instead of
	blocking a legitimate layout.
]]

local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")

local STROKE_NAME = "UIEffect_BorderGlow"

local Effect = {}
Effect.Name = "BorderGlow"

Effect.Defaults = {
	Enabled = true,
	Interval = 0,
	Jitter = 0,
	Delay = -1,
	Duration = 1.6,
	RestTransparency = 0.7,
	PeakTransparency = 0.1,
	Thickness = 2,
	Color = Color3.new(1, 1, 1),
}

-- Warn-once-per-element set for targets that already carry their own stroke.
local warnedExistingStroke: { [GuiObject]: boolean } = setmetatable({}, { __mode = "k" })

function Effect.Accepts(target: GuiObject): (boolean, string?)
	-- Nothing is structurally refused: a stroke is a sibling decoration, not
	-- a covering overlay, so layouts and padding do not disturb it.
	if target:FindFirstChildWhichIsA("UIStroke") and RunService:IsStudio() and not warnedExistingStroke[target] then
		warnedExistingStroke[target] = true
		warn("[UIEffectKit] BorderGlow on " .. target:GetFullName()
			.. " already has a UIStroke, so the outlines may compound visually. Give the effect its own inner frame if that reads wrong.")
	end

	return true, nil
end

type BorderGlowState = {
	target: GuiObject,
	stroke: Instance?,
	tween: Tween?,
	rest: number?,
}

local function buildStroke(target: GuiObject): UIStroke
	local stroke = Instance.new("UIStroke")
	stroke.Name = STROKE_NAME
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.LineJoinMode = Enum.LineJoinMode.Round
	stroke.Color = Color3.new(1, 1, 1)
	stroke.Thickness = 2
	stroke.Transparency = 1
	stroke.Enabled = false
	stroke.Parent = target
	return stroke
end

--===========================================================================
-- Effect contract
--===========================================================================

function Effect.Mount(target: GuiObject): BorderGlowState
	return {
		target = target,
		stroke = nil,
		tween = nil,
		rest = nil,
	}
end

function Effect.Play(state: BorderGlowState, config: {[string]: any}, onComplete: () -> ())
	-- Self-healing, same rule as Glint: a wiped target lost our stroke;
	-- rebuild instead of dying silently.
	local stroke = state.stroke
	if stroke == nil or stroke.Parent ~= state.target then
		if stroke ~= nil then
			stroke:Destroy()
		end
		stroke = buildStroke(state.target)
		state.stroke = stroke
	end

	local rest = math.clamp(tonumber(config.RestTransparency) :: number, 0, 1)
	local peak = math.clamp(tonumber(config.PeakTransparency) :: number, 0, 1)
	local duration = math.max(tonumber(config.Duration) :: number, 0.01)

	-- Re-synced every cycle: a designer retuning a live element sees the
	-- change on its next breath with no AttributeChanged connections.
	stroke.Thickness = math.max(tonumber(config.Thickness) :: number, 0)
	stroke.Color = config.Color :: Color3
	stroke.Enabled = true
	state.rest = rest
	stroke.Transparency = rest

	local tween = TweenService:Create(
		stroke,
		TweenInfo.new(duration / 2, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, 1, true),
		{ Transparency = peak }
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

function Effect.Stop(state: BorderGlowState)
	-- Idempotent. Cancels the breath WITHOUT calling onComplete. The stroke
	-- rests at its rest transparency: still present, still legible.
	if state.tween ~= nil then
		state.tween:Destroy()
		state.tween = nil
	end
	if state.stroke ~= nil then
		(state.stroke :: UIStroke).Transparency = state.rest or 1
	end
end

function Effect.Unmount(state: BorderGlowState)
	if state.tween ~= nil then
		state.tween:Destroy()
		state.tween = nil
	end
	if state.stroke ~= nil then
		state.stroke:Destroy()
		state.stroke = nil
	end
end

return Effect