--!strict
--[[
	IrisDebugSuite — the F3 developer panel shell.

	ONE WINDOW, A WRAPPING TAB STRIP, AND ONLY THE SELECTED TAB DRAWN. Before
	this the panel drew all five sections stacked in a single non-resizable
	scroll column - ~1,100 lines of render code with no navigation layer, and a
	290-line Game section carrying eight subsections none of which could be
	collapsed or reached directly.

	WHY NOT Iris.TabBar. It lays its tabs out in ONE horizontal row that does
	not wrap, so eleven sections run off the side of the window. The strip here
	is rows of Iris.RadioButton instead, TABS_PER_ROW to a row, which wraps to
	as many rows as there are sections. RadioButton is built for exactly this
	("one value from multiple options"), highlights the active choice itself,
	and its Index argument is typed `any` - so each tab is keyed by its section
	ID STRING rather than by a position, and adding or reordering sections can
	never silently move the selection to a different tab.

	ONLY THE SELECTED SECTION'S BODY RUNS. An Iris.Tab would not have given us
	this: an unselected Tab only sets its container invisible and still executes
	its body every frame (widgets/Tab.luau), so a tabbed panel costs exactly
	what the old single column cost. Here the other ten bodies are not called at
	all, which is what keeps the Perf readout - and everything else - from
	sampling while you are looking at something else.

	THE PRICE, AND HOW IT IS PAID. A body that is not drawn has its widgets
	discarded, so anything typed into an InputText would be lost on every tab
	switch. Sections that own text boxes must therefore hold their own
	Iris.State and pass it in ({ text = someState }); a game's own debug
	sections do the same. This is safe from the stale-widget callback
	bug only because nothing here uses Table, Combo or any Slider - those four
	register per-frame callbacks in Iris._postCycleCallbacks, and a widget
	garbage-collected out of the weak _lastVDOM before it is discarded keeps
	firing one against a destroyed Instance, erroring every frame forever.

	EVERY SECTION RENDERS INSIDE ITS OWN ID SCOPE (Iris.PushId / Iris.PopId).
	Iris keys widgets by call-order position within their parent, so without
	this, swapping which body is drawn would hand section B the recycled
	instances of section A. A pushed id derives each section's widget ids
	from its NAME, so
	the bodies cannot collide no matter which one is showing. The rule still
	stands INSIDE a section: conditional CONTENT is fine, conditional COUNT is
	not.

	AN ERRORING SECTION CANNOT TAKE THE WINDOW DOWN. Each render is pcall'd
	*and* unwound afterwards. A section that throws half way through leaves
	Iris.End() calls unbalanced and the id stack dirty, and Internal turns both
	into a whole-CYCLE error ("Too few calls to Iris.End()") on that frame - so
	without the unwind one bad section blanks the entire panel rather than just
	its own tab.

	WIDGETS TO BUILD SECTIONS FROM. Text, SeparatorText, Separator, Button,
	SmallButton, Checkbox, RadioButton, InputText, Tree, SameLine. NOT Table,
	Combo or any Slider, for the reason above. It needs a GC pass to land in the
	wrong window, so it does not reproduce on demand - the defence is the
	allowlist, not testing.

	Registering (unchanged - no caller had to move):
		IrisDebugSuite.RegisterToolSection("MyTools", 10, function(Iris) … end)

	F3 toggles the panel; Frostwork Client's DebugController owns the keybind.
]]

local IrisRuntime = require(script.Parent.IrisRuntime)

export type IrisLike = any
export type SectionRender = (Iris: IrisLike) -> ()

type SectionEntry = {
	id: string,
	order: number,
	render: SectionRender,
}

local Iris: IrisLike = nil
local irisInitialized = false
local warnedBroken = false

-- F3 toggles overlay content. After the first open Iris stays initialized and
-- renderSuite early-outs while closed.
local overlayOpen = false

--[[ Window and selection state, held at module level so the panel reopens at
	 the size, in the place and on the tab you left it. Iris.State cannot be
	 built before Iris exists, so these are created lazily in ensureIris. ]]
local windowOpenedState: any = nil
local windowSizeState: any = nil
local windowPositionState: any = nil
local selectedState: any = nil

local DEFAULT_SIZE = Vector2.new(580, 470)
local DEFAULT_POSITION = Vector2.new(120, 110)

-- How many tabs before the strip wraps onto another row.
local TABS_PER_ROW = 5

--[[ Sections registered from `Frostwork Storage` are framework testers rather
	 than game tools and belong after everything the game registers.

	 Named here rather than renumbered at their call sites, because those are
	 framework files and this is a cosmetic ordering fix: "Game" and "Particle"
	 both sat at order 20, and the tie broke on id alphabetically - stable, but
	 by accident rather than by intent. ]]
local FRAMEWORK_BAND = 1000
local FRAMEWORK_IDS: { [string]: boolean } = {
	Prompt = true,
	Particle = true,
}

--[[ RegisterSection used to mean "analytics panel, hidden behind the Debug mode
	 checkbox". The checkbox is gone and the game has never had a single
	 RegisterSection caller, so rather than keep a second registry for an empty
	 set these land in the same list, in a band after the framework testers. ]]
local ANALYTICS_BAND = 2000

-- The built-in performance readout, registered like any other section so it is
-- subject to the same "only the selected body runs" rule as everything else.
local PERF_ID = "Perf"
local PERF_ORDER = 900

local sections: { SectionEntry } = {}

--[[ True once the panel has drawn a frame. A section registering after that
	 changes the number of RadioButtons and Iris.SameLine rows in the strip,
	 which is a widget-count change in the one part of the window that is NOT
	 inside a pushed id scope. Every caller registers from :Start(), long before
	 F3 can be pressed, so this is a tripwire rather than a live risk. ]]
local hasDrawn = false

-- Written via string.char so the escape survives round-tripping through the
-- MCP plugin bridge, which turns a literal backslash-n into a real newline.
local NEWLINE = string.char(10)

--[[ Perf sampling state. None of this advances unless the Perf tab is the one
	 being drawn - which is the whole point of it being a section rather than a
	 permanent header. The EMA therefore warms up over the first ~40 frames each
	 time you open the tab instead of tracking the whole session. ]]
local STATS_UI_INTERVAL_SEC = 0.25
local nextStatsUiAt = 0
local statsUiText = {
	fps = "FPS: —",
	avgFps = "Avg FPS (EMA): —",
	elapsed = "Elapsed: —",
	memory = "Lua heap: —",
}

local sessionStart = os.clock()
local avgFpsEma = 60
local EMA_ALPHA = 0.08

local function effectiveOrder(id: string, order: number?, band: number): number
	local base = if order ~= nil then order else 0
	if FRAMEWORK_IDS[id] then
		return base + FRAMEWORK_BAND
	end
	return base + band
end

local function sortSections()
	table.sort(sections, function(a, b)
		if a.order ~= b.order then
			return a.order < b.order
		end
		return a.id < b.id
	end)
end

local function register(id: string, order: number?, render: SectionRender, band: number)
	for i = 1, #sections do
		if sections[i].id == id then
			-- Re-registering replaces in place, so the strip never changes size.
			sections[i].order = effectiveOrder(id, order, band)
			sections[i].render = render
			sortSections()
			return
		end
	end

	if hasDrawn then
		warn(
			`[IrisDebugSuite] Section "{id}" registered after the panel had already drawn. `
				.. `The tab strip is positional, so this can corrupt an open window - register from :Start().`
		)
	end

	table.insert(sections, {
		id = id,
		order = effectiveOrder(id, order, band),
		render = render,
	})
	sortSections()
end

local function findSection(id: any): SectionEntry?
	if type(id) ~= "string" then
		return nil
	end
	for _, entry in sections do
		if entry.id == id then
			return entry
		end
	end
	return nil
end

--[[ Draw one section in its own id scope, and leave Iris exactly as balanced as
	 we found it whatever the section does. See the header for why both the
	 container depth and the id stack have to be restored by hand. ]]
local function renderSection(entry: SectionEntry)
	local internal = Iris.Internal
	local depth: number = internal._stackIndex
	local pushed: number = #internal._pushedIds

	Iris.PushId(entry.id)

	local ok, err = pcall(entry.render, Iris)
	if not ok then
		warn(`[IrisDebugSuite] Section "{entry.id}" errored: {err}`)
	end

	-- Iris.End() below a depth of 1 is itself an error, and `depth` is never
	-- less than 1, so this can only ever unwind what the section left open.
	while internal._stackIndex > depth do
		Iris.End()
	end
	while #internal._pushedIds > pushed do
		Iris.PopId()
	end
end

local function formatMemoryLines(): string
	local lines = {}

	local luaHeapKb = gcinfo()
	table.insert(lines, string.format("Lua heap: %.2f MB", luaHeapKb / 1024))

	local stats = game:GetService("Stats")
	local ok, totalMb = pcall(function()
		return (stats :: any):GetTotalMemoryUsageMb()
	end)
	if ok and typeof(totalMb) == "number" then
		table.insert(lines, string.format("Total (Stats): %.1f MB", totalMb))
	end

	--[[ ONE string in ONE Text widget, never a line per entry. Whether Stats
		 answers decides how many LINES this returns, and a widget count that
		 depends on a pcall succeeding is the corruption bug waiting to happen. ]]
	return table.concat(lines, NEWLINE)
end

--[[ Only ever called while the Perf tab is the selected one, so neither the EMA
	 nor GetTotalMemoryUsageMb costs anything the rest of the time. The 0.25s
	 throttle stays: the EMA wants every frame, the labels do not. ]]
local function renderPerf()
	local now = os.clock()
	local dt = (Iris :: any).Internal._deltaTime :: number
	local instFps = if dt > 1e-6 then 1 / dt else 0
	avgFpsEma += EMA_ALPHA * (instFps - avgFpsEma)

	if now >= nextStatsUiAt then
		nextStatsUiAt = now + STATS_UI_INTERVAL_SEC
		statsUiText.fps = string.format("FPS: %.1f", instFps)
		statsUiText.avgFps = string.format("Avg FPS (EMA): %.1f", avgFpsEma)
		statsUiText.elapsed = string.format("Elapsed: %.1f s", now - sessionStart)
		statsUiText.memory = formatMemoryLines()
	end

	Iris.Text({ "Sampling only while this tab is open - the EMA restarts each time you come back." })
	Iris.Separator()
	Iris.Text({ statsUiText.fps })
	Iris.Text({ statsUiText.avgFps })
	Iris.Text({ statsUiText.elapsed })
	Iris.Text({ statsUiText.memory })
end

--[[ The tab strip: RadioButtons in rows of TABS_PER_ROW, each keyed by its
	 section id. Row count follows from the section count, which is fixed once
	 startup finishes - see hasDrawn. ]]
local function renderStrip()
	local column = 0

	for _, entry in sections do
		if column == 0 then
			Iris.SameLine()
		end

		Iris.RadioButton({ entry.id, entry.id }, { index = selectedState })

		column += 1
		if column == TABS_PER_ROW then
			Iris.End()
			column = 0
		end
	end

	-- Close a partly-filled final row.
	if column > 0 then
		Iris.End()
	end
end

local function renderSuite()
	if not overlayOpen then
		return
	end
	hasDrawn = true

	Iris.SetNextWidgetID("FrostworkDebugSuite_MainWindow")
	--[[ Resizable now, and sized. It was NoResize on content several screens
		 tall, so the only way through the panel was a scrollbar in a fixed box.

		 Deliberately NOT given a scrollDistance state: that is the one Window
		 state that arms a per-frame callback in Iris._postCycleCallbacks, and
		 the panel has no need to read its own scroll position. ]]
	local win = Iris.Window({ "Frostwork debug (F3)" }, {
		isOpened = windowOpenedState,
		size = windowSizeState,
		position = windowPositionState,
	})

	renderStrip()
	Iris.Separator()

	--[[ Falls back to the first tab when the selection names nothing - the very
		 first frame, or a section that never registered. Keyed by id rather
		 than index precisely so this is the only case that can happen. ]]
	local entry = findSection(selectedState.value)
	if not entry and #sections > 0 then
		entry = sections[1]
		selectedState:set(entry.id)
	end

	if entry then
		renderSection(entry)
	end

	if not win.state.isOpened.value then
		overlayOpen = false
	end

	Iris.End() -- Window
end

local function ensureIris()
	if irisInitialized then
		return
	end

	local ok, initErr = pcall(function()
		-- Iris.Init is owned by IrisRuntime so the F3 suite and other Iris menus
		-- (e.g. the command menu) can share one Iris instance without double-init.
		Iris = IrisRuntime.Get()

		windowOpenedState = Iris.State(true)
		windowSizeState = Iris.State(DEFAULT_SIZE)
		windowPositionState = Iris.State(DEFAULT_POSITION)
		selectedState = Iris.State(if #sections > 0 then sections[1].id else PERF_ID)

		-- Registered here rather than at the top so it sorts alongside whatever the
		-- game registered at :Start(), and so it is subject to the same rules.
		register(PERF_ID, PERF_ORDER, renderPerf, 0)

		Iris:Connect(renderSuite)
	end)
	-- FIXED 2026-09-19: the flag only rises AFTER init survives. Raising it
	-- first meant a failed init poisoned every later press.
	if ok then
		irisInitialized = true
	end
	if not ok then
		warn("[IrisDebugSuite] Iris init error: " .. tostring(initErr))
	end
end

local IrisDebugSuite = {}

function IrisDebugSuite.RegisterToolSection(id: string, order: number?, render: SectionRender)
	assert(type(id) == "string" and id ~= "", "RegisterToolSection: id must be a non-empty string")
	assert(type(render) == "function", "RegisterToolSection: render must be a function")
	register(id, order, render, 0)
end

--[[ Kept so FRAMEWORK_GUIDE and FGF's own docs stay honest and no caller has to
	 move. It no longer means "hidden behind a checkbox" - it means "sorts after
	 the framework testers". ]]
function IrisDebugSuite.RegisterSection(id: string, order: number?, render: SectionRender)
	assert(type(id) == "string" and id ~= "", "RegisterSection: id must be a non-empty string")
	assert(type(render) == "function", "RegisterSection: render must be a function")
	register(id, order, render, ANALYTICS_BAND)
end

--[[ DEPRECATED. The "Debug mode" checkbox these backed is gone: the performance
	 readout is a tab that only samples while it is open, and the analytics
	 registry it gated never had a caller. Kept as shims so nothing outside this
	 module breaks. ]]
function IrisDebugSuite.IsDebugEnabled(): boolean
	return true
end

function IrisDebugSuite.SetDebugEnabled(_enabled: boolean) end

function IrisDebugSuite.Toggle()
	-- Ensure BEFORE the state write, or the very first toggle has no state to
	-- write to and relies on Iris.State's default to open the window instead.
	ensureIris()
	-- FIXED 2026-09-19: if init failed, the states are absent; warn once and
	-- return so the NEXT press retries cleanly instead of error-spamming.
	if Iris == nil or windowOpenedState == nil then
		if not warnedBroken then
			warnedBroken = true
			warn("[IrisDebugSuite] Iris init failed - F3 panel unavailable; press F3 again to retry.")
		end
		return
	end


	overlayOpen = not overlayOpen
	windowOpenedState:set(overlayOpen)

	--[[ Cleared, never set. Iris.Disabled is GLOBAL and IrisRuntime hands the
		 same Iris instance to every feature that draws with it, so setting it
		 true when this panel closes would silently take the command menu down
		 as well. Closing is already free: overlayOpen gates renderSuite, which
		 returns before touching a single widget. ]]
	Iris.Disabled = false
end

return IrisDebugSuite
