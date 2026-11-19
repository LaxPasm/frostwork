--!strict
--[[
	UIEffectController — the one controller of the Frostwork UI Effect Kit.

	It owns EVERYTHING about UI effects: discovery, scheduling, visibility
	gating, lifetime and cleanup. Effect modules under Frostwork Storage.
	UIEffects.Effects know only how to draw one cycle of themselves; none of
	them schedule, listen, or check visibility. A new effect is a new module
	meeting the effect contract - no edit to this file.

	WHY THIS EXISTS ALONGSIDE ANY UI KIT. A look kit owns the LOOK of every
	screen, and every screen needs it to exist. This kit owns no look: it
	animates elements other files built, opts in per element by tag or one
	call, lives in the framework layer with no GameStorage require, and
	removing it leaves every screen intact. v1 ships one effect (Glint),
	built with no caller ahead of it - the first caller is a deliberate
	choice, not a default.

	WHY REQUIRES HAPPEN AT MODULE SCOPE, NOT IN A CALLBACK. Module scope runs
	once, during the bootstrapper's own require pass, before any other
	controller is on the call stack; a lazy require ties the require to
	whatever thread fires the callback, and some framework threads have been
	known to refuse unsandboxed requires. Module scope is safe regardless of
	whether that is still true. Every effect require is pcall'd so one broken
	effect disables only itself.

	WHY ONE HEARTBEAT AND A HEAP. Idle frames cost a single heap-top
	comparison. Two budgets cap the per-frame work: 32 gate walks (a large
	hidden panel produces many rechecks and few starts - a starts-only cap
	would let it back the queue up unboundedly) and 6 cycle starts. Both
	follow the house rule of spreading expensive work and budgeting it
	explicitly.

	WHY ATTRIBUTES BEAT CODE OVERRIDES. Config is re-resolved at the start of
	every cycle with precedence attribute > override > default, so a designer
	can retune a live element in Studio and see the change on its next glint
	with no AttributeChanged connections anywhere.

	WHY ONE ENTRY PER (ELEMENT, EFFECT). Tagging an element AND Apply-ing the
	same effect yields ONE entry with two tracked sources; two glints stacked
	on one element would double-draw the same pixels. The entry dies only
	when both sources are gone.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local Maid = require(FrostworkStorage.Packages.Maid)
--[[ No IrisDebugSuite require: the "Effects" tool section was removed
     2026-09-30 at Ethan's request. _renderDebug below is its orphaned renderer
     and is dead for the same reason - it is left in place rather than deleted
     because this is framework code someone else may be mid-edit on. ]]

local UIEffectsFolder = FrostworkStorage:WaitForChild("UIEffects")
local Visibility = require(UIEffectsFolder:WaitForChild("Visibility"))
local EffectsFolder = UIEffectsFolder:WaitForChild("Effects")
--===========================================================================
-- Effect discovery (module scope - see header)
--===========================================================================

local function discoverEffects(): ({[string]: any}, {[string]: any}, {[string]: boolean})
	local byName: {[string]: any} = {}
	local byTag: {[string]: any} = {}
	local disabled: {[string]: boolean} = {}
	for _, child in ipairs(EffectsFolder:GetChildren()) do
		if not child:IsA("ModuleScript") then
			continue
		end
		local ok, effect = pcall(require, child)
		if not ok then
			warn("[UIEffectKit] effect module " .. child:GetFullName()
				.. " errored on require and is disabled: " .. tostring(effect))
			disabled[child.Name] = true
			continue
		end
		if type(effect) ~= "table" then
			warn("[UIEffectKit] effect module " .. child:GetFullName() .. " must return a table")
			disabled[child.Name] = true
			continue
		end
		local missing: string? = nil
		if type(effect.Name) ~= "string" then
			missing = "Name (string)"
		elseif type(effect.Defaults) ~= "table" then
			missing = "Defaults (table)"
		elseif type(effect.Accepts) ~= "function" then
			missing = "Accepts (function)"
		elseif type(effect.Mount) ~= "function" then
			missing = "Mount (function)"
		elseif type(effect.Play) ~= "function" then
			missing = "Play (function)"
		elseif type(effect.Stop) ~= "function" then
			missing = "Stop (function)"
		elseif type(effect.Unmount) ~= "function" then
			missing = "Unmount (function)"
		end
		if missing ~= nil then
			warn("[UIEffectKit] effect module " .. child:GetFullName()
				.. " does not meet the effect contract, missing: " .. missing .. " - disabled")
			disabled[child.Name] = true
			continue
		end
		byName[effect.Name] = effect
		byTag["UIEffect_" .. effect.Name] = effect
	end
	return byName, byTag, disabled
end

local effectsByName, tagToEffect, disabledEffects = discoverEffects()
local disabledWarned: {[string]: boolean} = {}

--===========================================================================
-- Scheduler constants
--===========================================================================

local MAX_CHECKS_PER_FRAME = 32
local MAX_STARTS_PER_FRAME = 6
local HIDDEN_RECHECK = 0.75
local HIDDEN_RECHECK_JITTER = 0.25
local STATS_WINDOW = 10

-- Fixed order, fixed count: the debug panel renders one line per code so its
-- widget count never varies frame to frame.
local REASON_CODES = { "hidden", "gui-disabled", "not-live", "clipped", "offscreen", "no-adornee", "faded" }

type Entry = {
	target: GuiObject,
	effect: any,
	maid: any,
	generation: number,
	wasHidden: boolean,
	state: any?,
	mounted: boolean,
	tagged: boolean,
	codeHandles: number,
	refused: boolean,
	refuseReason: string?,
	warnedRefusal: boolean,
	scheduled: boolean,
	playing: boolean,
	dead: boolean,
	typeWarned: {[string]: boolean}?,
	overrides: {[string]: any}?,
	handle: any,
}

type HeapRecord = {
	due: number,
	entry: Entry,
	generation: number,
}

local function heapPush(heap: {HeapRecord}, record: HeapRecord)
	table.insert(heap, record)
	local i = #heap
	while i > 1 do
		local parent = i // 2
		if heap[parent].due <= heap[i].due then
			break
		end
		heap[parent], heap[i] = heap[i], heap[parent]
		i = parent
	end
end

local function heapPop(heap: {HeapRecord}): HeapRecord?
	local top = heap[1]
	local last = table.remove(heap)
	if #heap > 0 and last ~= nil then
		heap[1] = last
		local i = 1
		local n = #heap
		while true do
			local left, right = i * 2, i * 2 + 1
			local smallest = i
			if left <= n and heap[left].due < heap[smallest].due then
				smallest = left
			end
			if right <= n and heap[right].due < heap[smallest].due then
				smallest = right
			end
			if smallest == i then
				break
			end
			heap[smallest], heap[i] = heap[i], heap[smallest]
			i = smallest
		end
	end
	return top
end

local function pruneTimestamps(log: {number}, now: number): number
	local cutoff = now - STATS_WINDOW
	while #log > 0 and log[1] < cutoff do
		table.remove(log, 1)
	end
	return #log
end

--===========================================================================
-- Controller
--===========================================================================

local UIEffectController = {
	Category = "Controllers",
	_registry = nil :: any,
	_enabled = true,
	_entries = {} :: {[GuiObject]: {[string]: Entry}},
	_heap = {} :: {HeapRecord},
	_playLog = {} :: {number},
	_skipLog = {} :: {[string]: {number}},
	_enabledState = nil :: any,
}

function UIEffectController:Init(registry: any)
	self._registry = registry
	self._entries = {}
	self._heap = {}
	self._playLog = {}
	self._skipLog = {}
	for _, reason in ipairs(REASON_CODES) do
		self._skipLog[reason] = {}
	end
	self._enabled = true
end

--===========================================================================
-- Entry lifecycle
--===========================================================================

function UIEffectController:_findEntry(target: GuiObject, effectName: string): Entry?
	local byName = self._entries[target]
	if byName == nil then
		return nil
	end
	return byName[effectName]
end

function UIEffectController:_playerGui(): Instance?
	local player = Players.LocalPlayer
	if player == nil then
		return nil
	end
	return player:FindFirstChildOfClass("PlayerGui")
end

-- "Live enough to sit in the scheduling heap": an enclosing LayerCollector
-- that is enabled and live. Templates (ReplicatedStorage/StarterGui) are NOT
-- live, and stay dormant: two connections, no heap slot, zero ongoing cost.
function UIEffectController:_isLive(target: GuiObject): boolean
	local playerGui = self:_playerGui()
	if playerGui == nil then
		return false
	end
	local _, reason = Visibility.IsPlayable(target, playerGui)
	return reason ~= "not-live"
end

function UIEffectController:_warnBadType(entry: Entry, key: string, value: any)
	if entry.typeWarned == nil then
		entry.typeWarned = {}
	end
	if entry.typeWarned[key] then
		return
	end
	entry.typeWarned[key] = true
	warn("[UIEffectKit] attribute " .. entry.effect.Name .. key .. " on "
		.. entry.target:GetFullName() .. " is a " .. typeof(value)
		.. ", expected a " .. typeof(entry.effect.Defaults[key]) .. " - using the default")
end

-- Attribute > override > default, re-resolved every cycle. No
-- AttributeChanged connections: a retuned element picks up its change on the
-- next cycle for free.
function UIEffectController:_resolveConfig(entry: Entry): {[string]: any}
	local config: {[string]: any} = {}
	local overrides = entry.overrides
	for key, defaultValue in pairs(entry.effect.Defaults) do
		local value = defaultValue
		if overrides ~= nil and overrides[key] ~= nil then
			value = overrides[key]
		end
		local attribute = entry.target:GetAttribute(entry.effect.Name .. key)
		if attribute ~= nil then
			if typeof(attribute) == typeof(defaultValue) then
				value = attribute
			else
				self:_warnBadType(entry, key, attribute)
				value = defaultValue
			end
		end
		config[key] = value
	end
	return config
end

function UIEffectController:_scheduleAt(entry: Entry, due: number)
	entry.generation += 1
	heapPush(self._heap, { due = due, entry = entry, generation = entry.generation })
	entry.scheduled = true
end

-- First schedule after registration: Delay if set, otherwise a random slice
-- of the interval so a grid of elements never fires in lockstep.
function UIEffectController:_scheduleFirst(entry: Entry)
	local config = self:_resolveConfig(entry)
	local interval = math.max(tonumber(config.Interval) :: number, 0)
	local delay = tonumber(config.Delay) :: number
	local now = os.clock()
	if delay >= 0 then
		self:_scheduleAt(entry, now + delay)
	else
		self:_scheduleAt(entry, now + math.random() * interval)
	end
end

function UIEffectController:_createEntry(target: GuiObject, effect: any, viaTag: boolean): Entry
	local entry: Entry = {
		target = target,
		effect = effect,
		maid = Maid.New(),
		generation = 0,
		wasHidden = false,
		state = nil,
		mounted = false,
		tagged = viaTag,
		codeHandles = 0,
		refused = false,
		refuseReason = nil,
		warnedRefusal = false,
		scheduled = false,
		playing = false,
		dead = false,
		typeWarned = nil,
		overrides = nil,
		handle = nil,
	}

	local byName = self._entries[target]
	if byName == nil then
		byName = {}
		self._entries[target] = byName
	end
	byName[effect.Name] = entry

	-- Exactly two connections per entry. AncestryChanged fires on the target
	-- whenever ANY ancestor is reparented - what moves a freshly-cloned panel
	-- from dormant to scheduled the moment it lands somewhere live.
	entry.maid:Track(target.AncestryChanged:Connect(function(_child, parent)
		self:_onAncestryChanged(entry, parent)
	end))

	entry.maid:Track(target.Destroying:Connect(function()
		self:_removeEntry(entry)
	end))

	entry.handle = {
		Destroy = function()
			-- Idempotent: destroying twice drops nothing.
			if entry.dead or entry.codeHandles <= 0 then
				return
			end
			entry.codeHandles -= 1
			if entry.codeHandles <= 0 and not entry.tagged then
				self:_removeEntry(entry)
			end
		end,
	}

	local ok, reason = effect.Accepts(target)
	if not ok then
		entry.refused = true
		entry.refuseReason = reason
		entry.warnedRefusal = true
		warn("[UIEffectKit] " .. effect.Name .. " refused " .. target:GetFullName()
			.. ": " .. tostring(reason))
	end

	if self:_isLive(target) then
		self:_scheduleFirst(entry)
	end

	return entry
end

function UIEffectController:_register(target: Instance, effect: any)
	if not target:IsA("GuiObject") then
		warn("[UIEffectKit] tag UIEffect_" .. effect.Name
			.. " is on " .. target:GetFullName() .. ", which is not a GuiObject - ignored")
		return
	end
	local entry = self:_findEntry(target, effect.Name)
	if entry ~= nil then
		entry.tagged = true
		return
	end
	self:_createEntry(target, effect, true)
end

-- Removal ALWAYS runs, in order: effect.Stop, effect.Unmount, drain the
-- entry's own Maid, bump generation. Generation bumping is what invalidates
-- the entry's stale heap records lazily - nothing hunts them down.
function UIEffectController:_removeEntry(entry: Entry)
	if entry.dead then
		return
	end
	entry.dead = true
	if entry.mounted and entry.state ~= nil then
		local okStop, errStop = pcall(entry.effect.Stop, entry.state)
		if not okStop then
			warn("[UIEffectKit] Stop failed on " .. entry.target:GetFullName() .. ": " .. tostring(errStop))
		end
		local okUnmount, errUnmount = pcall(entry.effect.Unmount, entry.state)
		if not okUnmount then
			warn("[UIEffectKit] Unmount failed on " .. entry.target:GetFullName() .. ": " .. tostring(errUnmount))
		end
		entry.state = nil
	end
	entry.mounted = false
	entry.maid:CleanUp()
	entry.generation += 1
	entry.scheduled = false
	entry.playing = false

	local byName = self._entries[entry.target]
	if byName ~= nil then
		byName[entry.effect.Name] = nil
		if next(byName) == nil then
			self._entries[entry.target] = nil
		end
	end
end

function UIEffectController:_onAncestryChanged(entry: Entry, parent: Instance?)
	if parent == nil or not entry.target:IsDescendantOf(game) then
		self:_removeEntry(entry)
		return
	end
	-- Scheduled/playing entries already have a path forward; dormant and
	-- refused ones retry here.
	if entry.scheduled or entry.playing then
		return
	end
	if entry.refused then
		local ok, reason = entry.effect.Accepts(entry.target)
		if not ok then
			entry.refuseReason = reason
			return
		end
		entry.refused = false
		entry.refuseReason = nil
	end
	if self:_isLive(entry.target) then
		self:_scheduleFirst(entry)
	end
end

--===========================================================================
-- Scheduler
--===========================================================================

-- One popped record, in the order the design fixes: kill switches, Accepts
-- re-run, visibility gate, hidden-recheck, hidden-recovery scatter, play.
function UIEffectController:_evaluate(entry: Entry, now: number)
	if entry.dead then
		return
	end
	local target = entry.target
	if not target:IsDescendantOf(game) then
		self:_removeEntry(entry)
		return
	end

	local config = self:_resolveConfig(entry)
	local interval = math.max(tonumber(config.Interval) :: number, 0)

	-- 1. Global kill switch or the element's own per-effect pause.
	if not self._enabled or config.Enabled == false then
		self:_scheduleAt(entry, now + interval)
		return
	end

	-- 2. Accepts re-runs every cycle: a layout or padding may have been
	-- added since registration (or one removed - refusal recovers here).
	local accepted, acceptReason = entry.effect.Accepts(target)
	if not accepted then
		if not entry.refused then
			entry.refused = true
			entry.refuseReason = acceptReason
			if not entry.warnedRefusal then
				entry.warnedRefusal = true
				warn("[UIEffectKit] " .. entry.effect.Name .. " refused "
					.. target:GetFullName() .. ": " .. tostring(acceptReason))
			end
		end
		self:_scheduleAt(entry, now + interval)
		return
	elseif entry.refused then
		entry.refused = false
		entry.refuseReason = nil
	end

	-- 3. Visibility gate.
	local playable: boolean, gateReason: string? = false, "not-live"
	local playerGui = self:_playerGui()
	if playerGui ~= nil then
		playable, gateReason = Visibility.IsPlayable(target, playerGui)
	end

	-- 4. Not playable. "not-live" drops the entry back to dormant (it left
	-- every live GUI; AncestryChanged will revive it). Everything else is a
	-- hidden-state recheck.
	if not playable then
		local reason = gateReason :: string
		if self._skipLog[reason] ~= nil then
			table.insert(self._skipLog[reason], now)
		end
		if reason == "not-live" then
			entry.scheduled = false
			entry.wasHidden = false
			return
		end
		entry.wasHidden = true
		self:_scheduleAt(entry, now + HIDDEN_RECHECK + math.random() * HIDDEN_RECHECK_JITTER)
		return
	end

	-- 5. Playable right after being hidden: scatter the restarts, or every
	-- card in a just-opened panel would glint in the same second.
	if entry.wasHidden then
		entry.wasHidden = false
		self:_scheduleAt(entry, now + math.random() * interval)
		return
	end

	-- 6. Play. State mounts lazily on the first play, so a dormant template
	-- costs zero effect instances.
	if not entry.mounted then
		entry.state = entry.effect.Mount(target)
		entry.mounted = true
	end
	entry.playing = true
	table.insert(self._playLog, now)
	entry.effect.Play(entry.state, config, function()
		entry.playing = false
	end)

	-- Next cycle: after this sweep, plus the rest interval, de-synced by
	-- jitter; floored so a huge jitter can never overlap a sweep.
	local duration = math.max(tonumber(config.Duration) :: number, 0.01)
	local jitter = tonumber(config.Jitter) :: number
	local due = now + duration + interval + (math.random() * 2 * jitter - jitter)
	local floorDue = now + duration + 0.1
	if due < floorDue then
		due = floorDue
	end
	self:_scheduleAt(entry, due)
end

function UIEffectController:_tick()
	local now = os.clock()
	local checks = 0
	local starts = 0

	while #self._heap > 0 do
		local top = self._heap[1]
		if top.due > now then
			break
		end
		-- Stale records are skipped lazily, never hunted down.
		if top.generation ~= top.entry.generation or top.entry.dead then
			heapPop(self._heap)
			continue
		end
		if checks >= MAX_CHECKS_PER_FRAME then
			break
		end
		heapPop(self._heap)
		checks += 1
		local entry = top.entry
		entry.scheduled = false
		self:_evaluate(entry, now)
		if entry.playing then
			starts += 1
			if starts >= MAX_STARTS_PER_FRAME then
				break
			end
		end
	end
end

--===========================================================================
-- Public API
--===========================================================================

-- Errors on programmer mistakes (wrong target type, unknown effect); warns
-- on content problems (the entry sits in REFUSED, still returning a working
-- Handle so callers need no special-case branch).
function UIEffectController:Apply(target: GuiObject, effectName: string, overrides: {[string]: any}?): any
	if typeof(target) ~= "Instance" or not target:IsA("GuiObject") then
		error("[UIEffectController] Apply expects a GuiObject target, got " .. typeof(target), 2)
	end
	local effect = effectsByName[effectName]
	if effect == nil then
		-- A module that failed discovery is recoverable: its effect is simply
		-- absent, and callers get a working UI without the decoration. A name
		-- that was never a module stays a hard error - that is a typo.
		if disabledEffects[effectName] then
			if not disabledWarned[effectName] then
				disabledWarned[effectName] = true
				warn('[UIEffectController] Apply: effect "' .. tostring(effectName)
					.. '" is disabled (its module failed to load); continuing without it')
			end
			return nil
		end
		error('[UIEffectController] Apply: unknown effect "' .. tostring(effectName) .. '"', 2)
	end
	local entry = self:_findEntry(target, effectName)
	if entry == nil then
		entry = self:_createEntry(target, effect, false)
	end
	entry.codeHandles += 1
	if overrides ~= nil then
		if entry.overrides == nil then
			entry.overrides = {}
		end
		for key, value in pairs(overrides) do
			entry.overrides[key] = value
		end
	end
	return entry.handle
end

function UIEffectController:Remove(target: GuiObject, effectName: string)
	local entry = self:_findEntry(target, effectName)
	if entry == nil or entry.codeHandles <= 0 then
		return
	end
	entry.codeHandles = 0
	if not entry.tagged then
		self:_removeEntry(entry)
	end
end

-- Pulls the next cycle to now. No-op on an entry already playing. The
-- visibility gate still applies: this cannot force a glint on a hidden
-- element.
function UIEffectController:PlayNow(target: GuiObject, effectName: string)
	local entry = self:_findEntry(target, effectName)
	if entry == nil then
		warn("[UIEffectController] PlayNow: no " .. tostring(effectName)
			.. " entry on " .. target:GetFullName())
		return
	end
	if entry.playing then
		return
	end
	self:_scheduleAt(entry, os.clock())
end

-- Global kill switch. Also stops in-flight cycles immediately.
function UIEffectController:SetEnabled(enabled: boolean)
	self._enabled = enabled
	if self._enabledState ~= nil then
		-- Iris 1.9.0's State API is lowercase (:get/:set); :Set stopped existing.
		self._enabledState:set(enabled)
	end
	if enabled then
		return
	end
	for _, byName in pairs(self._entries) do
		for _, entry in pairs(byName) do
			if entry.playing and entry.mounted and entry.state ~= nil then
				local ok, err = pcall(entry.effect.Stop, entry.state)
				if not ok then
					warn("[UIEffectKit] Stop failed on " .. entry.target:GetFullName() .. ": " .. tostring(err))
				end
			end
			entry.playing = false
		end
	end
end

function UIEffectController:GetStats(): {[string]: any}
	local now = os.clock()
	local total, refused, dormant, scheduledCount, playingCount = 0, 0, 0, 0, 0
	for _, byName in pairs(self._entries) do
		for _, entry in pairs(byName) do
			total += 1
			if entry.refused then
				refused += 1
			end
			if entry.playing then
				playingCount += 1
			end
			if entry.scheduled then
				scheduledCount += 1
			elseif not entry.playing and not entry.refused then
				dormant += 1
			end
		end
	end
	local skips: {[string]: number} = {}
	for _, reason in ipairs(REASON_CODES) do
		skips[reason] = pruneTimestamps(self._skipLog[reason] or {}, now)
	end
	return {
		total = total,
		refused = refused,
		dormant = dormant,
		scheduled = scheduledCount,
		playing = playingCount,
		plays = pruneTimestamps(self._playLog, now),
		skips = skips,
	}
end
--===========================================================================
-- Debug panel (F3, "Effects" section)
--===========================================================================

function UIEffectController:_renderDebug(Iris: any)
	local stats = self:GetStats()

	Iris.Text({ string.format(
		"entries: %d total, %d refused, %d dormant, %d scheduled, %d playing",
		stats.total, stats.refused, stats.dormant, stats.scheduled, stats.playing
	) })
	Iris.Text({ string.format("plays (last %ds): %d", STATS_WINDOW, stats.plays) })
	for _, reason in ipairs(REASON_CODES) do
		Iris.Text({ string.format("gate-skipped %-12s (last %ds): %d", reason, STATS_WINDOW, stats.skips[reason]) })
	end
	Iris.Separator()

	-- Fixed widget count every frame: one checkbox, one button.
	self._enabledState = self._enabledState or Iris.State(self._enabled)
	-- lowercase Iris API - see IrisDebugSuite for the full note
	local effectsCheckbox = Iris.Checkbox({ "Effects enabled" }, { isChecked = self._enabledState })
	if effectsCheckbox.checked() or effectsCheckbox.unchecked() then
		self:SetEnabled(self._enabledState.value)
	end
	if Iris.Button({ "Play all now" }).clicked() then
		for _, byName in pairs(self._entries) do
			for _, entry in pairs(byName) do
				if entry.scheduled and not entry.playing and not entry.refused then
					self:PlayNow(entry.target, entry.effect.Name)
				end
			end
		end
	end
end


--===========================================================================
-- Lifecycle
--===========================================================================

function UIEffectController:Start()
	local maid = self._registry:GetMaid(self)

	-- Per tag: existing elements first, then added/removed signals - the
	-- established house idiom.
	for tagName, effect in pairs(tagToEffect) do
		for _, inst in ipairs(CollectionService:GetTagged(tagName)) do
			self:_register(inst, effect)
		end
		maid:Track(CollectionService:GetInstanceAddedSignal(tagName):Connect(function(inst)
			self:_register(inst, effect)
		end))
		maid:Track(CollectionService:GetInstanceRemovedSignal(tagName):Connect(function(inst)
			if not inst:IsA("GuiObject") then
				return
			end
			local entry = self:_findEntry(inst :: GuiObject, effect.Name)
			if entry ~= nil and entry.tagged then
				entry.tagged = false
				if entry.codeHandles <= 0 then
					self:_removeEntry(entry)
				end
			end
		end))
	end

	-- The ONE Heartbeat connection: the scheduler.
	maid:Track(RunService.Heartbeat:Connect(function()
		self:_tick()
	end))

	-- A closure, not an instance: maid:Track(instance) is a silent no-op in
	-- this framework, and the overlay is not an instance we hold anyway.
	maid:Track(function()
		for _, byName in pairs(self._entries) do
			for _, entry in pairs(byName) do
				self:_removeEntry(entry)
			end
		end
		self._heap = {}
		table.clear(self._playLog)
		for _, log in pairs(self._skipLog) do
			table.clear(log)
		end
	end)
end

return UIEffectController