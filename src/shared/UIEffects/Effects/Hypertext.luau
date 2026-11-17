--!strict
--[[ Hypertext - a label's text re-rendered per character through a
	HyperText markup animation.

	THE KIT'S WINDOW INTO HyperText (lopjoss v4.2.0, Frostwork Storage.
	Packages.HyperText). HyperText rebuilds a label's text as per-character
	spans and animates each one: rainbow hue cycling, letter jitter, shine
	sweeps and the rest of its markup palette. This effect wraps ONE paired
	markup around whatever the label says, so a caller gets the whole
	palette under the standard kit contract:

		UIEffects:Apply(label, "Hypertext")                        -- rainbow
		UIEffects:Apply(label, "Hypertext", { Markup = "shake" })  -- jitter

	and designers retune live the kit way (attribute > override > default):
		label:SetAttribute("HypertextMarkup", "shiny")
		label:SetAttribute("HypertextAttrs", "freq=0.6 offset=0.1")
		label:SetAttribute("HypertextDuration", 6)
		label:SetAttribute("HypertextEnabled", false)  -- rest to plain text

	TEXT OWNERSHIP. HyperText renders INTO the label and never touches
	.Text, so the original glyphs would draw underneath the render: the
	effect blanks the label for as long as it owns it. A caller that must
	change the text later writes the "HypertextText" attribute instead of
	.Text (config carries it straight to the render). While the effect is
	 asleep - Enabled false, globally killed, the element hidden - the
	label rests back to its PLAIN text, re-read from HypertextText so it
	is never stale.

	REFUSALS - invariants of the render model, not taste:
	  * not a TextLabel          - there are no characters to re-render.
	  * TextScaled               - HyperText lays characters out at a FIXED
	                               pixel size while TextScaled recomputes
	                               with the label's area (every board and
	                               billboard label in this place scales, and
	                               fit-to-fill means the size varies with
	                               the text itself). Fixed TextSize only.
	  (No double-render refusal: the kit guarantees one entry per element
	  and effect, so a second Hypertext render cannot exist to fight.)

	FONT AND SIZE are carried from the label (FontFace.Family, TextSize,
	clamped into HyperText's 0-100). Weight and italic variants are NOT
	carried - no label in this place uses them; add <weight>/<italic> to
	Attrs if one ever does. Text containing <, > or & is not escaped:
	Roblox names and every label here are plain, and the parser degrades a
	bad tag to a warning, not a crash.
]]

local HyperText = require(script.Parent.Parent.Parent.Packages.HyperText.Main)

local Effect = {}
Effect.Name = "Hypertext"

-- Interval/Jitter are whole numbers (the scheduler draws rests with
-- math.random, which truncates). Duration is one cycle: this many seconds
-- of animated render before the scheduler's next rest/play decision.
Effect.Defaults = {
	Enabled = true,
	Interval = 0,
	Jitter = 0,
	Delay = -1,
	Duration = 4,
	Markup = "rainbow",
	Attrs = "",
	-- Empty = re-render the label's own text. A non-empty string replaces
	-- it, which is how a caller drives changing text into an owned label.
	-- (Config resolves this straight off the HypertextText attribute.)
	Text = "",
}

function Effect.Accepts(target: GuiObject): (boolean, string?)
	if not target:IsA("TextLabel") then
		return false, "Hypertext re-renders a label's characters, so the target must be a TextLabel."
	end
	if target.TextScaled then
		return false, "HyperText lays characters out at a fixed pixel size; a TextScaled label's size varies with its text and area, so the render would misfit. Use a fixed TextSize."
	end
	return true, nil
end

type HypertextState = {
	target: TextLabel,
	original: string,
	family: string,
	size: number,
	ht: any?,
	token: number,
	blanked: boolean,
	watch: RBXScriptConnection?,
}

-- The label's resting text: the caller's live attribute if it set one,
-- otherwise what the label said when it was first mounted.
local function restText(state: HypertextState): string
	local live = state.target:GetAttribute("HypertextText")
	if type(live) == "string" and live ~= "" then
		return live
	end
	return state.original
end

-- Stand down: kill the cycle timer, clear the render, and hand the label
-- its plain text back. Called by Stop (hidden / killed / removed) and by
-- the HypertextEnabled watcher (the element's own pause gate).
local function rest(state: HypertextState)
	state.token += 1
	if state.ht ~= nil then
		pcall(state.ht.Clear, state.ht, true)
	end
	if state.blanked then
		state.target.Text = restText(state)
		state.blanked = false
	end
end

function Effect.Mount(target: GuiObject): HypertextState
	local label = target :: TextLabel
	local state: HypertextState = {
		target = label,
		original = label.Text,
		family = label.FontFace.Family,
		size = math.clamp(label.TextSize, 4, 100),
		ht = nil,
		token = 0,
		blanked = false,
		watch = nil,
	}
	-- The kit's per-cycle Enabled check does not Stop a playing entry - it
	-- just declines to start the next cycle - so a gate the caller flips
	-- (a button that stops inviting) would leave a frozen render over
	-- re-labelled text. Watching the same attribute the scheduler reads
	-- closes that gap; Unmount owns the disconnection.
	state.watch = label:GetAttributeChangedSignal("HypertextEnabled"):Connect(function()
		if label:GetAttribute("HypertextEnabled") == false then
			rest(state)
		end
	end)
	return state
end

function Effect.Play(state: HypertextState, config: {[string]: any}, onComplete: () -> ())
	local ht = state.ht
	if ht == nil then
		ht = HyperText.new(state.target)
		state.ht = ht
	end
	local plain = config.Text ~= "" and tostring(config.Text) or restText(state)
	state.target.Text = ""
	state.blanked = true
	local markup = tostring(config.Markup)
	local attrs = tostring(config.Attrs)
	local wrapped = string.format(
		"<font=%s><size=%d><%s=true%s>%s</%s></size></font>",
		state.family, state.size, markup, attrs ~= "" and " " .. attrs or "", plain, markup
	)
	ht:Render(wrapped, false, false, false)
	state.token += 1
	local token = state.token
	local duration = math.max(tonumber(config.Duration) or 4, 0.1)
	task.delay(duration, function()
		if state.token == token then
			onComplete()
		end
	end)
end

function Effect.Stop(state: HypertextState)
	-- Idempotent. Hidden, globally killed or removed: stand all the way
	-- down to the plain label rather than freezing mid-animation, because
--	 a frozen render over a re-labelled element reads as the wrong text.
	rest(state)
end

function Effect.Unmount(state: HypertextState)
	if state.watch ~= nil then
		state.watch:Disconnect()
		state.watch = nil
	end
	rest(state)
end

return Effect
