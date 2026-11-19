--!strict
--[[
	Shake — one-shot, triggered: the standard rejected-input cue ("no",
	"can't afford it", "invalid").

	A UI Effect Kit effect module. It draws ONE cycle and nothing else. This is
	a TRIGGERED effect (huge Interval, never self-refires); callers drive it:

	    UIEffectController:Apply(panel, "Shake")   -- once, e.g. in Init
	    UIEffectController:PlayNow(panel, "Shake") -- on the rejection event

	AUTHORING RULES (decided 2026-09-24):
	  1. Only call PlayNow on an element that is ALREADY VISIBLE - the
	     scheduler defers a cycle that lands on a hidden element to a
	     hidden-recheck, and a triggered effect's huge Interval means that
	     recovery reschedule lands ~days out; the shake would be swallowed.
	  2. Shake v1 is restricted, BY CONVENTION, to elements with no other
	     Position-owning behaviour (hover-scale tweens, drag handlers). There
	     is no house-wide "who owns Position" rule; if one grows, revisit.

	WHY THIS MOVES THE TARGET ITSELF, UNLIKE EVERY OTHER EFFECT. A shake is
	meaningless as an overlay - the pixels that move must be the element's
	own content. That breaks the isolation the overlay effects enjoy, so this
	module carries the kit's only Stop-that-restores: Stop snaps the target
	back to where Play found it, because Position is a property other code
	may also depend on.

	WHY THE PARENT'S LAYOUT IS REFUSED, NOT THE TARGET'S OWN CHILDREN. A
	UIGridStyleLayout in the target's parent may rewrite target.Position on
	recalculation, fighting the shake. (Whether a layout recalculates
	mid-shake or only on membership change is not verified; the refusal is
	the safe default either way.) The fix is structural: shake an inner
	content frame that sits one level INSIDE the laid-out cell.
]]

local TweenService = game:GetService("TweenService")

local Effect = {}
Effect.Name = "Shake"

Effect.Defaults = {
	Enabled = true,
	Interval = 1000000,
	Jitter = 0,
	Delay = -1,
	Duration = 0.35,
	Amplitude = 6,
	Cycles = 4,
}

function Effect.Accepts(target: GuiObject): (boolean, string?)
	-- The PARENT's layout, not the target's own children: a layout above the
	-- target is what owns target.Position and would fight the shake.
	if target.Parent and target.Parent:FindFirstChildWhichIsA("UIGridStyleLayout") then
		return false, "the target's parent has a UIListLayout/UIGridLayout/UIPageLayout/UITableLayout, which owns target.Position. Shake an inner content frame inside the laid-out cell instead."
	end
	return true, nil
end

type ShakeState = {
	target: GuiObject,
	tween: Tween?,
	legs: { UDim2 }?,
	legIndex: number,
	legDuration: number?,
	basePosition: UDim2?,
	chainId: number,
}

--===========================================================================
-- Effect contract
--===========================================================================

function Effect.Mount(target: GuiObject): ShakeState
	return {
		target = target,
		tween = nil,
		legs = nil,
		legIndex = 0,
		legDuration = nil,
		basePosition = nil,
		chainId = 0,
	}
end

--[[ Legs are built FRESH every cycle from the position captured at that
     moment - a pooled/reused card may have moved between mounts, so nothing
     is cached across cycles ("recompute, don't cache", same discipline as
     Visibility.IsPlayable). ]]
function Effect.Play(state: ShakeState, config: {[string]: any}, onComplete: () -> ())
	-- Kill any chain still running from a previous cycle.
	state.chainId += 1
	local chainId = state.chainId
	if state.tween ~= nil then
		state.tween:Destroy()
		state.tween = nil
	end

	local base = state.target.Position
	state.basePosition = base

	local duration = math.max(tonumber(config.Duration) :: number, 0.01)
	local amplitude = math.max(tonumber(config.Amplitude) :: number, 0)
	local cycles = math.max(math.floor(tonumber(config.Cycles) :: number), 1)

	local legs: { UDim2 } = {}
	for i = 1, cycles do
		local decay = 1 - (i - 1) / cycles
		local offset = amplitude * decay * (if i % 2 == 1 then 1 else -1)
		legs[i] = UDim2.fromOffset(offset, 0)
	end
	legs[cycles + 1] = UDim2.new() -- final leg: exactly back to base
	state.legs = legs
	state.legIndex = 0
	state.legDuration = duration / (cycles + 1)

	-- Each leg is one engine tween; the next starts on Completed. Only a
	-- naturally-completed leg advances the chain, so a Stop (or a newer
	-- chain) silently retires every stale completion.
	local function playNext()
		if state.chainId ~= chainId then
			return
		end
		state.legIndex += 1
		local leg = state.legs ~= nil and state.legs[state.legIndex] or nil
		if leg == nil then
			onComplete()
			return
		end
		local tween = TweenService:Create(
			state.target,
			TweenInfo.new(state.legDuration :: number, Enum.EasingStyle.Linear),
			{ Position = base + leg }
		)
		state.tween = tween
		tween.Completed:Once(function(playbackState)
			if state.tween == tween then
				state.tween = nil
			end
			tween:Destroy()
			if playbackState == Enum.PlaybackState.Completed then
				playNext()
			end
		end)
		tween:Play()
	end

	playNext()
end

function Effect.Stop(state: ShakeState)
	-- The kit's only Stop that must actively restore a property: Shake is the
	-- one effect that mutates something other code may depend on.
	state.chainId += 1
	if state.tween ~= nil then
		state.tween:Destroy()
		state.tween = nil
	end
	state.legs = nil
	state.legIndex = 0
	if state.basePosition ~= nil then
		state.target.Position = state.basePosition
	end
end

function Effect.Unmount(state: ShakeState)
	state.chainId += 1
	if state.tween ~= nil then
		state.tween:Destroy()
		state.tween = nil
	end
	state.legs = nil
	state.legIndex = 0
	state.basePosition = nil
end

return Effect