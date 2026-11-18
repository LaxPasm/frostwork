--!strict
--!optimize 2

--[[
	AnalyticsService
	================
	Server-side wrapper over Roblox's AnalyticsService (Creator Dashboard
	analytics). Covers everything the engine exposes: economy events, funnel
	events (repeatable + onboarding), progression events and custom events.

	Docs: create.roblox.com/docs/production/analytics/event-types
	      create.roblox.com/docs/production/analytics/funnel-events

	---------------------------------------------------------------------------
	WHY A WRAPPER AND NOT DIRECT CALLS
	---------------------------------------------------------------------------

	1. THE BUDGET IS SHARED, AND GOING OVER IT IS SILENT.
	   Roblox allows `120 + (20 * CCU)` analytics requests per MINUTE for the
	   whole EXPERIENCE, and an over-budget call is dropped with no error and
	   no return value. One loop that logs per-kill or per-tick quietly starves
	   every other event in the game, and you find out weeks later from a hole
	   in the dashboard. Every call here goes through one token bucket that
	   COUNTS what it drops, so the loss shows up in :GetStats() instead.

	   The bucket is sized `20 * (players on THIS server)` per minute, plus a
	   small floor. The per-CCU half of Roblox's formula decomposes cleanly
	   because each player sits on exactly one server. The flat 120 does NOT,
	   so this service deliberately does not claim it - N servers each granting
	   themselves 120 would over-budget the experience by (N-1) * 120.

	2. THE PARAMETER TYPES ARE NOT CONSISTENT, AND THE MISMATCH IS SILENT TOO.
	   In the raw API `flowType` and `status` are EnumItems, but
	   `transactionType` is a STRING, and customField keys are the string NAMES
	   of Enum.AnalyticsCustomFieldKeys. Passing the enum where a string is
	   wanted throws; passing a friendly key name like "platform" does not
	   throw, it just never produces a breakdown. Every public method here
	   accepts either form and normalises it.

	3. FUNNEL STEP NUMBERS ARE HISTORY, NOT ARGUMENTS.
	   Roblox keys a funnel by name + step NUMBER, and logging step N silently
	   marks steps 1..N-1 complete. Renumbering a step rewrites past data.
	   Steps are therefore declared ONCE in the Config child and looked up by
	   NAME, so no call site ever writes a magic number, and the numbers in
	   Config are append-only.

	4. EVENTS CANNOT BE SENT FROM STUDIO OR AN UNPUBLISHED PLACE.
	   Rather than no-op early - which would hide your bugs until production -
	   this service runs the full validate -> meter -> normalise path in Studio
	   and skips only the final engine call, printing what would have been sent.

	---------------------------------------------------------------------------
	CLIENT ACCESS IS GATED TWICE
	---------------------------------------------------------------------------

	Analytics events can only be sent from the server, and a client that can log
	freely can both forge funnels and burn the experience-wide budget. There is
	exactly ONE client entry point - NetworkBridge.AnalyticsFunnelStep, rate
	limited at the QuickNet layer - and everything arriving on it passes two
	gates before it becomes an event:

	  GATE 1, the allowlist: the step must be declared `ClientTriggerable` in
	  Config. The client sends a step NAME; the server resolves the NUMBER.

	  GATE 2, the sanity chain: server-side predicates that judge whether this
	  particular claim is plausible right now - ordering, cooldown, time in
	  server, live PlayerState. See the SanityChecks child module, which
	  explains why the allowlist alone is not enough (short version: Roblox
	  auto-completes steps 1..N-1, so a client able to claim the LAST step of a
	  funnel forges the WHOLE funnel in one call).

	A ClientTriggerable step that declares no checks of its own is refused
	CLIENT TRIGGERING at boot, with a warning - it keeps working server-side.
	That is Config.RequireSanityChecks, and it defaults to on.

	Sanity checks run ONLY on the client path. Direct server calls to
	:LogFunnelStep / :LogOnboardingStep skip them, because server code is
	already the authority.

	---------------------------------------------------------------------------
	QUICK REFERENCE
	---------------------------------------------------------------------------

		local Analytics = Registry:Get("AnalyticsService")

		-- economy
		Analytics:LogSource(player, "Cash", 250, newBalance, "Gameplay", "QuestReward")
		Analytics:LogSink(player, "Cash", 100, newBalance, "Shop", "Upgrade_L2")

		-- funnels (repeatable; session is managed for you)
		Analytics:StartFunnel(player, "Shop")
		Analytics:LogFunnelStep(player, "Shop", "PurchaseCompleted")
		Analytics:EndFunnel(player, "Shop")

		-- onboarding (one-time per player, persisted in PlayerState)
		Analytics:LogOnboardingStep(player, "TutorialCompleted")

		-- progression
		Analytics:CompleteProgression(player, "Campaign", 3, "Chapter3")

		-- custom
		Analytics:LogCustom(player, "BossDefeated", 1, { "Kraken", "Hard" })

		-- a custom sanity check (MODULE SCOPE of a server service, see below)
		local SanityChecks = require(<...>.AnalyticsService.SanityChecks)
		SanityChecks.Register("HasItemInBag", function()
			return function(ctx)
				local bag = PlayerState.GetPath(ctx.player, "Bag")
				if bag and #bag > 0 then return true end
				return false, "nothing in the bag"
			end
		end)
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local HttpService = game:GetService("HttpService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RobloxAnalytics = game:GetService("AnalyticsService")

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local Packages = FrostworkStorage:WaitForChild("Packages")
local Registry = require(Packages:WaitForChild("Registry"))
local Signal = require(Packages:WaitForChild("Signal"))

local PlayerState = require(FrostworkStorage:WaitForChild("PlayerState"):WaitForChild("PlayerStateServer"))
local NetworkBridge = require(FrostworkStorage:WaitForChild("NetworkBridge"))

local Config = require(script:WaitForChild("Config"))
local SanityChecks = require(script:WaitForChild("SanityChecks"))

-- // Types

export type FunnelStepDefinition = {
	step: number,
	name: string,
	ClientTriggerable: boolean?,
	SanityChecks: { any }?,
}

export type FunnelDefinition = {
	DisplayName: string?,
	SanityChecks: { any }?,
	Steps: { FunnelStepDefinition },
}

type CheckFunction = SanityChecks.CheckFunction

type RegisteredFunnel = {
	DisplayName: string,
	Steps: { FunnelStepDefinition },
	ByName: { [string]: FunnelStepDefinition },
	ByNumber: { [number]: FunnelStepDefinition },

	--[[ EFFECTIVE client permission. A step name is present here only if it
	     declared ClientTriggerable AND its sanity chain resolved. Presence in
	     this map is the authorisation - there is no separate boolean to fall
	     out of step with it. ]]
	ClientSteps: { [string]: { CheckFunction } },
}

type FunnelSession = {
	id: string,
	logged: { [number]: boolean },
}

export type AnalyticsStats = {
	Sent: number,
	Dropped: number,
	Failed: number,
	Rejected: number,
	Blocked: number,
	Suppressed: number,
	BudgetPerMinute: number,
	TokensAvailable: number,
	IsLive: boolean,
	DistinctCustomEventNames: number,
}

-- // Engine-imposed limits (see the event-types doc)

local MAX_CUSTOM_FIELDS = 3
local MAX_FUNNELS = 10
local MAX_STEPS_PER_FUNNEL = 100
local MAX_STEP_NUMBER = 100
local MAX_CURRENCY_TYPES = 10

--[[ Custom event names are unlimited, but everything past the first 100 is
     bucketed as "Other" on the dashboard, which is the same as losing it.
     We warn once when the server crosses the line. ]]
local SOFT_MAX_CUSTOM_EVENT_NAMES = 100

--[[ The wire value the client sends to mean "the onboarding funnel". An empty
     string is not a legal funnel name, so it cannot collide with a real one. ]]
local ONBOARDING_FUNNEL_KEY = ""

--[[ Server-only root: never replicates (PlayerStateConfig.ServerOnlyRoots), so
     a client cannot read which onboarding steps it has already burned. Missing
     intermediate tables are created by DataUtils.SetNestedValue, and
     CleanExtraFields is false, so this survives without a DefaultData entry -
     but DefaultData declares it anyway so the shape is documented in one place. ]]
local ONBOARDING_STATE_PATH = "Server.Analytics.Onboarding"

--[[ A refused client step warns at most this many times per step per server.
     Someone probing the remote would otherwise flood the log, which both hides
     real problems and is itself a cheap denial of attention. The counter in
     :GetStats().Blocked keeps counting after the warnings stop. ]]
local MAX_BLOCK_WARNINGS = 3

-- // Enum tables, built once

local CUSTOM_FIELD_KEY_NAMES: { string } = {}
local CUSTOM_FIELD_KEY_SET: { [string]: boolean } = {}
do
	local items = Enum.AnalyticsCustomFieldKeys:GetEnumItems()
	table.sort(items, function(a, b)
		return a.Value < b.Value
	end)
	for _, item in ipairs(items) do
		table.insert(CUSTOM_FIELD_KEY_NAMES, item.Name)
		CUSTOM_FIELD_KEY_SET[item.Name] = true
	end
end

local TRANSACTION_TYPE_NAMES: { [string]: boolean } = {}
local TRANSACTION_TYPE_LIST: { string } = {}
do
	for _, item in ipairs(Enum.AnalyticsEconomyTransactionType:GetEnumItems()) do
		TRANSACTION_TYPE_NAMES[item.Name] = true
		table.insert(TRANSACTION_TYPE_LIST, item.Name)
	end
end

-- // Service

local AnalyticsService = {
	Category = "Services",

	--[[ 190: below PlayerDataService (200) because onboarding de-duplication
	     reads PlayerState, above everything that might want to report during
	     its own :Start(). ]]
	Priority = 190,

	--[[ The check library, re-exported so game code can reach it without
	     knowing where it lives. See its header for how to write one. ]]
	SanityChecks = SanityChecks,

	--[[ Fired after an event reaches the engine (or, in Studio, after it would
	     have). (kind: string, player: Player) ]]
	EventLogged = Signal(),

	--[[ Fired when the rate limiter refuses an event.
	     (kind: string, player: Player, reason: string) ]]
	EventDropped = Signal(),

	--[[ Fired when a CLIENT-originated step fails its sanity chain. This is the
	     hook to feed an anti-cheat or moderation pipeline: a player tripping it
	     repeatedly is either exploiting or hitting a bug in your checks, and
	     both are worth knowing about.
	     (player: Player, funnelName: string, stepName: string, reason: string) ]]
	ClientStepBlocked = Signal(),

	_registry = nil :: typeof(Registry)?,
}

-- // Internal state

local _funnels: { [string]: RegisteredFunnel } = {}
local _funnelCount = 0
local _onboardingSteps: { FunnelStepDefinition } = {}
local _onboardingByName: { [string]: FunnelStepDefinition } = {}
local _onboardingClientSteps: { [string]: { CheckFunction } } = {}
local _currencies: { [string]: boolean } = {}
local _currencyCount = 0

local _sessions: { [Player]: { [string]: FunnelSession } } = setmetatable({}, { __mode = "k" }) :: any
local _onboardingCache: { [Player]: { [string]: boolean } } = setmetatable({}, { __mode = "k" }) :: any

-- Sanity-check bookkeeping
local _joinTimes: { [Player]: number } = setmetatable({}, { __mode = "k" }) :: any
local _lastClientStepAt: { [Player]: { [string]: number } } = setmetatable({}, { __mode = "k" }) :: any
local _blockWarnings: { [string]: number } = {}

local _customEventNames: { [string]: boolean } = {}
local _customEventNameCount = 0
local _warnedCustomEventCap = false

local _stats = {
	Sent = 0,
	Dropped = 0,
	Failed = 0,
	Rejected = 0,
	Blocked = 0,
	Suppressed = 0,
}

-- // Rate limiter (token bucket, continuous refill)

local _tokens = 0
local _capacity = 0
local _lastRefill = os.clock()

local function _recomputeCapacity()
	local playerCount = #Players:GetPlayers()
	local capacity = math.max(
		Config.RateLimit.FloorPerMinute,
		Config.RateLimit.PerPlayerPerMinute * playerCount
	)

	_capacity = capacity
	if _tokens > capacity then
		_tokens = capacity
	end
end

--[[ Refill is computed lazily against the CURRENT capacity rather than the
     capacity that was in force across the elapsed window. That is an
     approximation, and a deliberate one: the alternative is a per-second
     stepper thread for an allowance that is already conservative. ]]
local function _takeToken(): boolean
	local now = os.clock()
	local elapsed = now - _lastRefill
	_lastRefill = now

	if elapsed > 0 then
		_tokens = math.min(_capacity, _tokens + elapsed * (_capacity / 60))
	end

	if _tokens >= 1 then
		_tokens -= 1
		return true
	end

	return false
end

-- // Internal helpers

local function _isLive(): boolean
	return not RunService:IsStudio() and game.GameId ~= 0
end

local function _verbose(message: string)
	if Config.Verbose then
		print("[AnalyticsService]: " .. message)
	end
end

local function _reject(context: string, message: string)
	_stats.Rejected += 1
	warn(("[AnalyticsService]: %s - %s"):format(context, message))
end

local function _validatePlayer(player: any, context: string): boolean
	if typeof(player) ~= "Instance" or not (player :: Instance):IsA("Player") then
		_reject(context, ("expected a Player, got %s"):format(typeof(player)))
		return false
	end

	--[[ Not a rejection worth warning about: a player leaving mid-flow is
	     normal, and the engine call would throw on a parentless Player. ]]
	if not (player :: Player):IsDescendantOf(Players) then
		return false
	end

	return true
end

local function _summarise(args: { any }, argc: number): string
	local parts = table.create(argc)
	for index = 1, argc do
		local value = args[index]
		if typeof(value) == "table" then
			local pairsOut = {}
			for key, fieldValue in pairs(value) do
				table.insert(pairsOut, ("%s=%s"):format(tostring(key), tostring(fieldValue)))
			end
			table.sort(pairsOut)
			table.insert(parts, "{" .. table.concat(pairsOut, ",") .. "}")
		else
			table.insert(parts, tostring(value))
		end
	end
	return table.concat(parts, ", ")
end

--[[ The single choke point. Everything public lands here, so the budget, the
     Studio short-circuit, the error handling and the counters exist once. ]]
local function _dispatch(kind: string, methodName: string, player: Player, argc: number, args: { any }): boolean
	if not Config.Enabled then
		_stats.Rejected += 1
		return false
	end

	if not _takeToken() then
		_stats.Dropped += 1
		AnalyticsService.EventDropped:Fire(kind, player, "RateLimited")
		if Config.WarnOnDrop then
			warn(("[AnalyticsService]: rate limit exhausted, dropped %s event for %s (budget %d/min for %d players). Check :GetStats().")
				:format(kind, player.Name, _capacity, #Players:GetPlayers()))
		end
		return false
	end

	if not _isLive() then
		_stats.Sent += 1
		AnalyticsService.EventLogged:Fire(kind, player)
		return true
	end

	local method = (RobloxAnalytics :: any)[methodName]
	local ok, err = pcall(method, RobloxAnalytics, player, table.unpack(args, 1, argc))

	if not ok then
		_stats.Failed += 1
		warn(("[AnalyticsService]: %s failed for %s: %s"):format(methodName, player.Name, tostring(err)))
		return false
	end

	_stats.Sent += 1
	AnalyticsService.EventLogged:Fire(kind, player)
	return true
end

--[[ Accepts three shapes and returns the one the engine wants:
       { "premium", "mobile" }                  -> positional, CustomField01..03
       { CustomField01 = "premium" }            -> canonical string keys
       { [Enum.AnalyticsCustomFieldKeys.CustomField01] = "premium" }

     Anything else is dropped WITH a warning rather than passed through. A
     non-canonical key does not error at the engine, it just never appears as a
     dashboard breakdown, which is the failure mode this whole service exists
     to make loud. ]]
local function _normalizeCustomFields(fields: any, context: string): { [string]: string }?
	if fields == nil then
		return nil
	end

	if typeof(fields) ~= "table" then
		warn(("[AnalyticsService]: %s - customFields must be a table, got %s (ignored)")
			:format(context, typeof(fields)))
		return nil
	end

	local normalized: { [string]: string } = {}
	local count = 0

	-- Positional form
	if fields[1] ~= nil then
		for index = 1, MAX_CUSTOM_FIELDS do
			local value = fields[index]
			if value ~= nil then
				normalized[CUSTOM_FIELD_KEY_NAMES[index]] = tostring(value)
				count += 1
			end
		end

		if #fields > MAX_CUSTOM_FIELDS then
			warn(("[AnalyticsService]: %s - Roblox supports %d custom fields; %d were given and the extras were dropped.")
				:format(context, MAX_CUSTOM_FIELDS, #fields))
		end

		return if count > 0 then normalized else nil
	end

	-- Keyed form
	for key, value in pairs(fields) do
		local keyName: string? = nil

		if typeof(key) == "EnumItem" and (key :: EnumItem).EnumType == Enum.AnalyticsCustomFieldKeys then
			keyName = (key :: EnumItem).Name
		elseif typeof(key) == "string" and CUSTOM_FIELD_KEY_SET[key :: string] then
			keyName = key :: string
		end

		if keyName == nil then
			warn(("[AnalyticsService]: %s - custom field key '%s' is not one of %s. Roblox only breaks down by those keys, so it was dropped; pass values positionally instead.")
				:format(context, tostring(key), table.concat(CUSTOM_FIELD_KEY_NAMES, "/")))
		elseif count >= MAX_CUSTOM_FIELDS then
			warn(("[AnalyticsService]: %s - more than %d custom fields; '%s' was dropped.")
				:format(context, MAX_CUSTOM_FIELDS, keyName))
		else
			normalized[keyName] = tostring(value)
			count += 1
		end
	end

	return if count > 0 then normalized else nil
end

--[[ Accepts an EnumItem of `enum` or the string Name of one. Returns the
     EnumItem, or nil. ]]
local function _coerceEnum(value: any, enum: Enum): EnumItem?
	if typeof(value) == "EnumItem" and (value :: EnumItem).EnumType == enum then
		return value :: EnumItem
	end

	if typeof(value) == "string" then
		for _, item in ipairs(enum:GetEnumItems()) do
			if item.Name == value then
				return item
			end
		end
	end

	return nil
end

local function _isValidStepName(name: any): boolean
	if typeof(name) ~= "string" or #name == 0 or #name > 64 then
		return false
	end

	--[[ Step names double as PlayerState path segments for onboarding
	     persistence, and PlayerState splits paths on ".", so a dotted name
	     would silently write to the wrong place. ]]
	return string.find(name :: string, ".", 1, true) == nil
end

-- // Sanity chain assembly

local function _appendChecks(target: { CheckFunction }, specs: { any }?, label: string): (number, string?)
	local resolved, reason = SanityChecks.ResolveChain(specs, label)
	if resolved == nil then
		return 0, reason
	end

	for _, check in ipairs(resolved :: { CheckFunction }) do
		table.insert(target, check)
	end

	return #(resolved :: { CheckFunction }), nil
end

--[[ Builds the effective chain for one client-triggerable step:
       Config.DefaultSanityChecks  ->  funnel-level  ->  step-level

     Returns nil plus a reason when the declaration is unusable, and the caller
     turns that into "this step is not client-triggerable after all". Failing
     at BOOT with a named reason beats discovering it from a packet later.

     The DEFAULT chain does not count towards Config.RequireSanityChecks. A
     global floor is not a decision about this step, and the point of that flag
     is to force one. ]]
local function _buildClientChain(label: string, funnelChecks: { any }?, step: FunnelStepDefinition): ({ CheckFunction }?, string?)
	local chain: { CheckFunction } = {}

	local _, defaultsError = _appendChecks(chain, Config.DefaultSanityChecks, label .. " / DefaultSanityChecks")
	if defaultsError then
		return nil, defaultsError
	end

	local funnelCount, funnelError = _appendChecks(chain, funnelChecks, label .. " / funnel SanityChecks")
	if funnelError then
		return nil, funnelError
	end

	local stepCount, stepError = _appendChecks(chain, step.SanityChecks, label .. " / step SanityChecks")
	if stepError then
		return nil, stepError
	end

	if Config.RequireSanityChecks and (funnelCount + stepCount) == 0 then
		return nil, "it declares ClientTriggerable but its own SanityChecks list is absent or empty. An empty list is refused as deliberately as a missing one - Config.DefaultSanityChecks is a global floor, not a decision about this step, and forcing that decision is what the flag is for. Add at least one check on the step ('InOrder' is the usual floor), put a shared list on the funnel, or set Config.RequireSanityChecks = false to opt out globally."
	end

	return chain
end

local function _warnClientTriggerRefused(label: string, reason: string)
	warn(("[AnalyticsService]: CLIENT TRIGGERING REFUSED for %s - %s The step still works when logged from the server.")
		:format(label, reason))
end

-- // Registration API

function AnalyticsService:RegisterCurrency(currencyType: string): boolean
	if typeof(currencyType) ~= "string" or #currencyType == 0 then
		_reject("RegisterCurrency", "currency type must be a non-empty string")
		return false
	end

	if _currencies[currencyType] then
		return true
	end

	if _currencyCount >= MAX_CURRENCY_TYPES then
		_reject("RegisterCurrency", ("Roblox supports %d currency types; '%s' was refused. Merge or drop one in the Config child.")
			:format(MAX_CURRENCY_TYPES, currencyType))
		return false
	end

	_currencies[currencyType] = true
	_currencyCount += 1
	return true
end

-- Convenience passthrough; see the SanityChecks module for the contract.
function AnalyticsService:RegisterSanityCheck(name: string, factory: SanityChecks.CheckFactory): boolean
	return SanityChecks.Register(name, factory)
end

--[[ Steps carry EXPLICIT numbers rather than being derived from array order.
     Roblox keys a funnel by name + number, so inserting a step in the middle
     of an ordered list would renumber everything after it and rewrite months
     of history. Numbers here are append-only. ]]
local function _registerFunnelInternal(funnelName: string, definition: FunnelDefinition): boolean
	if typeof(funnelName) ~= "string" or #funnelName == 0 then
		_reject("RegisterFunnel", "funnel name must be a non-empty string")
		return false
	end

	if funnelName == ONBOARDING_FUNNEL_KEY then
		_reject("RegisterFunnel", "the empty string is reserved for the onboarding funnel")
		return false
	end

	if typeof(definition) ~= "table" then
		_reject("RegisterFunnel", ("funnel '%s' must be a table of { DisplayName?, SanityChecks?, Steps }"):format(funnelName))
		return false
	end

	local steps = definition.Steps
	if typeof(steps) ~= "table" or #steps == 0 then
		_reject("RegisterFunnel", ("funnel '%s' must define at least one step"):format(funnelName))
		return false
	end

	if #steps > MAX_STEPS_PER_FUNNEL then
		_reject("RegisterFunnel", ("funnel '%s' declares %d steps; Roblox allows %d")
			:format(funnelName, #steps, MAX_STEPS_PER_FUNNEL))
		return false
	end

	if _funnels[funnelName] == nil and _funnelCount >= MAX_FUNNELS then
		_reject("RegisterFunnel", ("Roblox supports %d funnels; '%s' was refused")
			:format(MAX_FUNNELS, funnelName))
		return false
	end

	local byName: { [string]: FunnelStepDefinition } = {}
	local byNumber: { [number]: FunnelStepDefinition } = {}
	local clientSteps: { [string]: { CheckFunction } } = {}

	for _, step in ipairs(steps) do
		if typeof(step) ~= "table" then
			_reject("RegisterFunnel", ("funnel '%s' has a step that is not a table"):format(funnelName))
			return false
		end

		local number = step.step
		if typeof(number) ~= "number" or number ~= math.floor(number) or number < 1 or number > MAX_STEP_NUMBER then
			_reject("RegisterFunnel", ("funnel '%s' step '%s' has an invalid step number (%s); expected an integer 1..%d")
				:format(funnelName, tostring(step.name), tostring(number), MAX_STEP_NUMBER))
			return false
		end

		if not _isValidStepName(step.name) then
			_reject("RegisterFunnel", ("funnel '%s' step %d has an invalid name (non-empty, <= 64 chars, no '.')")
				:format(funnelName, number))
			return false
		end

		if byNumber[number] then
			_reject("RegisterFunnel", ("funnel '%s' declares step number %d twice"):format(funnelName, number))
			return false
		end

		if byName[step.name] then
			_reject("RegisterFunnel", ("funnel '%s' declares step name '%s' twice"):format(funnelName, step.name))
			return false
		end

		byNumber[number] = step
		byName[step.name] = step

		if step.ClientTriggerable == true then
			local label = ("funnel '%s' step '%s'"):format(funnelName, step.name)
			local chain, reason = _buildClientChain(label, definition.SanityChecks, step)

			if chain == nil then
				--[[ Fail CLOSED, and only for this step. Refusing the whole
				     funnel over one bad check declaration would take the
				     server-side steps down with it, which is a much larger
				     blast radius than the mistake deserves. ]]
				_warnClientTriggerRefused(label, tostring(reason))
			else
				clientSteps[step.name] = chain :: { CheckFunction }
			end
		end
	end

	if _funnels[funnelName] == nil then
		_funnelCount += 1
	end

	_funnels[funnelName] = {
		DisplayName = definition.DisplayName or funnelName,
		Steps = steps,
		ByName = byName,
		ByNumber = byNumber,
		ClientSteps = clientSteps,
	}

	return true
end

--[[ Registering a funnel is ALL OR NOTHING: everything is built into locals and
     committed at the end, so a refusal cannot leave a half-applied funnel.

     What that means for a RUNTIME re-registration is worth saying out loud,
     because the safe behaviour is also the surprising one - a declaration that
     fails validation does not disable the funnel, it silently leaves the
     PREVIOUS steps and the previous client permissions serving traffic. The
     specific validation error is warned by the rejection itself; this adds the
     part a caller cannot infer from it. ]]
function AnalyticsService:RegisterFunnel(funnelName: string, definition: FunnelDefinition): boolean
	local existed = _funnels[funnelName] ~= nil
	local ok = _registerFunnelInternal(funnelName, definition)

	if not ok and existed then
		warn(("[AnalyticsService]: funnel '%s' was already registered and KEEPS ITS PREVIOUS DEFINITION - the declaration above was refused, not applied.")
			:format(funnelName))
	end

	return ok
end

--[[ The onboarding funnel is the engine's single built-in one-time funnel.
     There is exactly one per experience, so it is registered rather than named.
     `sharedChecks` is the onboarding equivalent of a funnel-level chain. ]]
function AnalyticsService:RegisterOnboardingSteps(steps: { FunnelStepDefinition }, sharedChecks: { any }?): boolean
	if typeof(steps) ~= "table" then
		_reject("RegisterOnboardingSteps", "steps must be a table")
		return false
	end

	local byName: { [string]: FunnelStepDefinition } = {}
	local byNumber: { [number]: boolean } = {}
	local clientSteps: { [string]: { CheckFunction } } = {}

	for _, step in ipairs(steps) do
		local number = if typeof(step) == "table" then step.step else nil

		if typeof(number) ~= "number" or number ~= math.floor(number) or number < 1 or number > MAX_STEP_NUMBER then
			_reject("RegisterOnboardingSteps", ("step '%s' has an invalid step number (%s)")
				:format(if typeof(step) == "table" then tostring(step.name) else "?", tostring(number)))
			return false
		end

		if not _isValidStepName(step.name) then
			_reject("RegisterOnboardingSteps", ("step %d has an invalid name (non-empty, <= 64 chars, no '.')"):format(number))
			return false
		end

		if byNumber[number] then
			_reject("RegisterOnboardingSteps", ("step number %d declared twice"):format(number))
			return false
		end

		byNumber[number] = true
		byName[step.name] = step

		if step.ClientTriggerable == true then
			local label = ("onboarding step '%s'"):format(step.name)
			local chain, reason = _buildClientChain(label, sharedChecks, step)

			if chain == nil then
				_warnClientTriggerRefused(label, tostring(reason))
			else
				clientSteps[step.name] = chain :: { CheckFunction }
			end
		end
	end

	_onboardingSteps = steps
	_onboardingByName = byName
	_onboardingClientSteps = clientSteps
	return true
end

-- // Funnel session API

function AnalyticsService:StartFunnel(player: Player, funnelName: string, sessionId: string?): string?
	if not _validatePlayer(player, "StartFunnel") then
		return nil
	end

	if _funnels[funnelName] == nil then
		_reject("StartFunnel", ("funnel '%s' is not registered; declare it in the Config child"):format(tostring(funnelName)))
		return nil
	end

	local sessions = _sessions[player]
	if not sessions then
		sessions = {}
		_sessions[player] = sessions
	end

	--[[ A GUID by default. Pass an explicit id when the funnel spans sessions
	     or servers - the docs' example for item upgrades is "<userId>-<itemId>". ]]
	local id = if typeof(sessionId) == "string" and #sessionId > 0
		then sessionId
		else HttpService:GenerateGUID(false)

	sessions[funnelName] = { id = id, logged = {} }
	_verbose(("started funnel '%s' for %s (session %s)"):format(funnelName, player.Name, id))

	return id
end

function AnalyticsService:GetFunnelSession(player: Player, funnelName: string): string?
	local sessions = _sessions[player]
	local session = sessions and sessions[funnelName]
	return session and session.id or nil
end

function AnalyticsService:EndFunnel(player: Player, funnelName: string)
	local sessions = _sessions[player]
	if sessions then
		sessions[funnelName] = nil
	end
end

--[[ Logs a step BY NAME. The step number comes from the registration, never
     from the call site.

     SERVER-TRUSTED. This runs no sanity checks - it is the authority. The
     client path is :_HandleClientStep, which gates first and then calls this.

     Returns false (without warning) when the step has already been logged in
     this funnel session: Roblox counts only the first instance of a step, so a
     repeat is pure budget spend.

     The de-duplication is scoped to the SESSION, not the player, so the same
     player walking the funnel again is fine - either :StartFunnel a new one, or
     :EndFunnel and let the next step auto-start it. ]]
function AnalyticsService:LogFunnelStep(player: Player, funnelName: string, stepName: string, customFields: any?): boolean
	if not _validatePlayer(player, "LogFunnelStep") then
		return false
	end

	local funnel = _funnels[funnelName]
	if not funnel then
		_reject("LogFunnelStep", ("funnel '%s' is not registered; declare it in the Config child"):format(tostring(funnelName)))
		return false
	end

	local stepDefinition = funnel.ByName[stepName]
	if not stepDefinition then
		_reject("LogFunnelStep", ("funnel '%s' has no step named '%s'"):format(funnelName, tostring(stepName)))
		return false
	end

	local sessions = _sessions[player]
	if not sessions then
		sessions = {}
		_sessions[player] = sessions
	end

	local session = sessions[funnelName]
	if not session then
		--[[ Auto-start rather than refuse. A funnel whose first step IS the
		     trigger (opening a shop) would otherwise need a StartFunnel call
		     immediately before it at every call site. ]]
		session = { id = HttpService:GenerateGUID(false), logged = {} }
		sessions[funnelName] = session
		_verbose(("auto-started funnel '%s' for %s at step '%s'"):format(funnelName, player.Name, stepName))
	end

	if session.logged[stepDefinition.step] then
		_stats.Suppressed += 1
		return false
	end

	local fields = _normalizeCustomFields(customFields, ("LogFunnelStep(%s.%s)"):format(funnelName, stepName))

	local ok = _dispatch("Funnel", "LogFunnelStepEvent", player, 5, {
		funnelName,
		session.id,
		stepDefinition.step,
		stepName,
		fields,
	})

	if ok then
		session.logged[stepDefinition.step] = true
	end

	return ok
end

-- // Onboarding funnel API

function AnalyticsService:HasCompletedOnboardingStep(player: Player, stepName: string): boolean
	local cache = _onboardingCache[player]
	if cache then
		return cache[stepName] == true
	end

	if not PlayerState.IsPlayerDataReady(player) then
		return false
	end

	local stored = PlayerState.GetPath(player, ONBOARDING_STATE_PATH)
	local resolved: { [string]: boolean } = {}
	if typeof(stored) == "table" then
		for key, value in pairs(stored :: { [string]: any }) do
			resolved[key] = value == true
		end
	end

	_onboardingCache[player] = resolved
	return resolved[stepName] == true
end

--[[ One-time per PLAYER, not per session: the completed set is persisted under
     the server-only "Server.Analytics.Onboarding" root, so a rejoin does not
     re-log. Roblox would ignore the duplicate anyway; what this saves is the
     rate-limit budget, which is the scarce resource.

     SERVER-TRUSTED, like :LogFunnelStep - no sanity checks run here.

     If the player's profile has not loaded yet the event is still sent - an
     onboarding step is worth more than the de-duplication - but it cannot be
     recorded, so it may repeat on a later join. ]]
function AnalyticsService:LogOnboardingStep(player: Player, stepName: string, customFields: any?): boolean
	if not _validatePlayer(player, "LogOnboardingStep") then
		return false
	end

	local stepDefinition = _onboardingByName[stepName]
	if not stepDefinition then
		_reject("LogOnboardingStep", ("no onboarding step named '%s'; declare it in the Config child"):format(tostring(stepName)))
		return false
	end

	if self:HasCompletedOnboardingStep(player, stepName) then
		_stats.Suppressed += 1
		return false
	end

	local fields = _normalizeCustomFields(customFields, ("LogOnboardingStep(%s)"):format(stepName))

	local ok = _dispatch("Onboarding", "LogOnboardingFunnelStepEvent", player, 3, {
		stepDefinition.step,
		stepName,
		fields,
	})

	if ok then
		local cache = _onboardingCache[player]
		if cache then
			cache[stepName] = true
		end

		if PlayerState.IsPlayerDataReady(player) then
			PlayerState.SetPath(player, ONBOARDING_STATE_PATH .. "." .. stepName, true)
		else
			_verbose(("onboarding step '%s' for %s was sent but not persisted (profile not ready)")
				:format(stepName, player.Name))
		end
	end

	return ok
end

-- // Economy API

--[[ `flowType` takes the EnumItem or its name; `transactionType` is a STRING at
     the engine but this accepts the enum too, because mixing them up is the
     single most common mistake against this API. ]]
function AnalyticsService:LogEconomy(
	player: Player,
	flowType: any,
	currencyType: string,
	amount: number,
	endingBalance: number,
	transactionType: any,
	itemSku: string,
	customFields: any?
): boolean
	if not _validatePlayer(player, "LogEconomy") then
		return false
	end

	local flow = _coerceEnum(flowType, Enum.AnalyticsEconomyFlowType)
	if not flow then
		_reject("LogEconomy", ("flowType must be Enum.AnalyticsEconomyFlowType.Sink/.Source (or its name), got %s")
			:format(tostring(flowType)))
		return false
	end

	if typeof(currencyType) ~= "string" or not _currencies[currencyType] then
		_reject("LogEconomy", ("currency '%s' is not registered; add it to Currencies in the Config child (Roblox allows %d)")
			:format(tostring(currencyType), MAX_CURRENCY_TYPES))
		return false
	end

	if typeof(amount) ~= "number" or amount ~= amount or math.abs(amount) == math.huge then
		_reject("LogEconomy", ("amount must be a finite number, got %s"):format(tostring(amount)))
		return false
	end

	if typeof(endingBalance) ~= "number" or endingBalance ~= endingBalance or math.abs(endingBalance) == math.huge then
		_reject("LogEconomy", ("endingBalance must be a finite number, got %s"):format(tostring(endingBalance)))
		return false
	end

	--[[ Direction is carried by flowType, so the amount is a MAGNITUDE. A sink
	     logged as -100 would show as a negative sink on the dashboard. ]]
	if amount < 0 then
		_verbose(("LogEconomy received a negative amount (%s); direction comes from flowType, using the magnitude")
			:format(tostring(amount)))
		amount = math.abs(amount)
	end

	local transaction = _coerceEnum(transactionType, Enum.AnalyticsEconomyTransactionType)
	local transactionName: string? = if transaction then transaction.Name else nil

	if transactionName == nil then
		_reject("LogEconomy", ("transactionType must be one of %s, got %s")
			:format(table.concat(TRANSACTION_TYPE_LIST, "/"), tostring(transactionType)))
		return false
	end

	if typeof(itemSku) ~= "string" or #itemSku == 0 then
		_reject("LogEconomy", ("itemSku must be a non-empty string, got %s"):format(tostring(itemSku)))
		return false
	end

	local fields = _normalizeCustomFields(customFields, ("LogEconomy(%s)"):format(itemSku))

	return _dispatch("Economy", "LogEconomyEvent", player, 7, {
		flow,
		currencyType,
		amount,
		math.max(endingBalance, 0),
		transactionName,
		itemSku,
		fields,
	})
end

function AnalyticsService:LogSource(
	player: Player,
	currencyType: string,
	amount: number,
	endingBalance: number,
	transactionType: any,
	itemSku: string,
	customFields: any?
): boolean
	return self:LogEconomy(
		player,
		Enum.AnalyticsEconomyFlowType.Source,
		currencyType,
		amount,
		endingBalance,
		transactionType,
		itemSku,
		customFields
	)
end

function AnalyticsService:LogSink(
	player: Player,
	currencyType: string,
	amount: number,
	endingBalance: number,
	transactionType: any,
	itemSku: string,
	customFields: any?
): boolean
	return self:LogEconomy(
		player,
		Enum.AnalyticsEconomyFlowType.Sink,
		currencyType,
		amount,
		endingBalance,
		transactionType,
		itemSku,
		customFields
	)
end

-- // Progression API

function AnalyticsService:LogProgression(
	player: Player,
	progressionPathName: string,
	status: any,
	level: number,
	levelName: string,
	customFields: any?
): boolean
	if not _validatePlayer(player, "LogProgression") then
		return false
	end

	if typeof(progressionPathName) ~= "string" or #progressionPathName == 0 then
		_reject("LogProgression", "progressionPathName must be a non-empty string")
		return false
	end

	local progressionStatus = _coerceEnum(status, Enum.AnalyticsProgressionType)
	if not progressionStatus then
		_reject("LogProgression", ("status must be Enum.AnalyticsProgressionType.Start/.Complete/.Fail/.Custom (or its name), got %s")
			:format(tostring(status)))
		return false
	end

	if typeof(level) ~= "number" or level ~= level or math.abs(level) == math.huge then
		_reject("LogProgression", ("level must be a finite number, got %s"):format(tostring(level)))
		return false
	end

	if typeof(levelName) ~= "string" or #levelName == 0 then
		_reject("LogProgression", "levelName must be a non-empty string")
		return false
	end

	local fields = _normalizeCustomFields(customFields, ("LogProgression(%s)"):format(progressionPathName))

	return _dispatch("Progression", "LogProgressionEvent", player, 5, {
		progressionPathName,
		progressionStatus,
		math.max(math.floor(level), 0),
		levelName,
		fields,
	})
end

function AnalyticsService:StartProgression(player: Player, progressionPathName: string, level: number, levelName: string, customFields: any?): boolean
	return self:LogProgression(player, progressionPathName, Enum.AnalyticsProgressionType.Start, level, levelName, customFields)
end

function AnalyticsService:CompleteProgression(player: Player, progressionPathName: string, level: number, levelName: string, customFields: any?): boolean
	return self:LogProgression(player, progressionPathName, Enum.AnalyticsProgressionType.Complete, level, levelName, customFields)
end

function AnalyticsService:FailProgression(player: Player, progressionPathName: string, level: number, levelName: string, customFields: any?): boolean
	return self:LogProgression(player, progressionPathName, Enum.AnalyticsProgressionType.Fail, level, levelName, customFields)
end

-- // Custom event API

function AnalyticsService:LogCustom(player: Player, eventName: string, value: number?, customFields: any?): boolean
	if not _validatePlayer(player, "LogCustom") then
		return false
	end

	if typeof(eventName) ~= "string" or #eventName == 0 then
		_reject("LogCustom", "eventName must be a non-empty string")
		return false
	end

	local resolvedValue = if value == nil then 1 else value
	if typeof(resolvedValue) ~= "number" or resolvedValue ~= resolvedValue or math.abs(resolvedValue) == math.huge then
		_reject("LogCustom", ("value must be a finite number, got %s"):format(tostring(value)))
		return false
	end

	if not _customEventNames[eventName] then
		_customEventNames[eventName] = true
		_customEventNameCount += 1

		if _customEventNameCount > SOFT_MAX_CUSTOM_EVENT_NAMES and not _warnedCustomEventCap then
			_warnedCustomEventCap = true
			warn(("[AnalyticsService]: this server has now used %d distinct custom event names. Roblox charts the first %d and buckets the rest as 'Other' - names are probably being generated rather than enumerated.")
				:format(_customEventNameCount, SOFT_MAX_CUSTOM_EVENT_NAMES))
		end
	end

	local fields = _normalizeCustomFields(customFields, ("LogCustom(%s)"):format(eventName))

	return _dispatch("Custom", "LogCustomEvent", player, 3, {
		eventName,
		resolvedValue,
		fields,
	})
end

-- // Introspection

function AnalyticsService:GetStats(): AnalyticsStats
	return {
		Sent = _stats.Sent,
		Dropped = _stats.Dropped,
		Failed = _stats.Failed,
		Rejected = _stats.Rejected,
		Blocked = _stats.Blocked,
		Suppressed = _stats.Suppressed,
		BudgetPerMinute = _capacity,
		TokensAvailable = math.floor(_tokens),
		IsLive = _isLive(),
		DistinctCustomEventNames = _customEventNameCount,
	}
end

function AnalyticsService:GetRegisteredFunnels(): { [string]: FunnelDefinition }
	local copy: { [string]: FunnelDefinition } = {}
	for name, funnel in pairs(_funnels) do
		copy[name] = { DisplayName = funnel.DisplayName, Steps = funnel.Steps }
	end
	return copy
end

function AnalyticsService:GetOnboardingSteps(): { FunnelStepDefinition }
	return table.clone(_onboardingSteps)
end

--[[ What the client can ACTUALLY trigger, after boot-time gating - which is
     not the same as what Config asked for, since a step whose sanity chain did
     not resolve loses the permission. Read this when a client step is silently
     doing nothing. Maps funnel name ("" = onboarding) to step names. ]]
function AnalyticsService:GetClientTriggerableSteps(): { [string]: { string } }
	local result: { [string]: { string } } = {}

	local onboarding: { string } = {}
	for stepName in pairs(_onboardingClientSteps) do
		table.insert(onboarding, stepName)
	end
	table.sort(onboarding)
	result[ONBOARDING_FUNNEL_KEY] = onboarding

	for funnelName, funnel in pairs(_funnels) do
		local names: { string } = {}
		for stepName in pairs(funnel.ClientSteps) do
			table.insert(names, stepName)
		end
		table.sort(names)
		result[funnelName] = names
	end

	return result
end

-- // Internal: the one client entry point

local function _describeStep(funnelName: string, stepName: string): string
	return if funnelName == ONBOARDING_FUNNEL_KEY
		then ("onboarding:%s"):format(stepName)
		else ("%s.%s"):format(funnelName, stepName)
end

local function _warnBlocked(player: Player, funnelName: string, stepName: string, reason: string)
	if not Config.WarnOnBlockedClientStep then
		return
	end

	local key = funnelName .. "\0" .. stepName
	local count = (_blockWarnings[key] or 0) + 1
	_blockWarnings[key] = count

	if count > MAX_BLOCK_WARNINGS then
		return
	end

	warn(("[AnalyticsService]: refused client step %s from %s - %s%s"):format(
		_describeStep(funnelName, stepName),
		player.Name,
		reason,
		if count == MAX_BLOCK_WARNINGS
			then (" (further refusals of this step will not be warned; the count continues in :GetStats().Blocked)")
			else ""
	))
end

--[[ THE CLIENT BOUNDARY. Everything arriving from NetworkBridge lands here and
     nothing else does.

     Gate 1 is the allowlist: the step must appear in ClientSteps, which it only
     does if Config declared it ClientTriggerable AND its sanity chain resolved
     at boot. The client never supplies a step NUMBER.

     Gate 2 is that chain, run against the live server-side picture of this
     player. A refusal is counted and signalled, never logged as an event.

     So the worst a forged call can do is re-announce a step the player was
     genuinely allowed to reach, at a moment the checks find plausible - and the
     per-session de-duplication below absorbs the repeat. ]]
function AnalyticsService:_HandleClientStep(player: Player, funnelName: any, stepName: any)
	if typeof(player) ~= "Instance" or not (player :: Instance):IsA("Player") then
		_stats.Rejected += 1
		return
	end

	if typeof(funnelName) ~= "string" or typeof(stepName) ~= "string" then
		_stats.Rejected += 1
		return
	end

	if #funnelName > 64 or #stepName > 64 then
		_stats.Rejected += 1
		return
	end

	local isOnboarding = funnelName == ONBOARDING_FUNNEL_KEY

	local stepDefinition: FunnelStepDefinition?
	local steps: { FunnelStepDefinition }
	local chain: { CheckFunction }?
	local sessionId: string? = nil

	if isOnboarding then
		stepDefinition = _onboardingByName[stepName]
		steps = _onboardingSteps
		chain = _onboardingClientSteps[stepName]
	else
		local funnel = _funnels[funnelName]
		if not funnel then
			_stats.Rejected += 1
			return
		end

		stepDefinition = funnel.ByName[stepName]
		steps = funnel.Steps
		chain = funnel.ClientSteps[stepName]

		local sessions = _sessions[player]
		local session = sessions and sessions[funnelName]
		sessionId = session and session.id or nil
	end

	-- Unknown step, or one the client is not allowed to trigger.
	if stepDefinition == nil or chain == nil then
		_stats.Rejected += 1
		return
	end

	local now = os.clock()

	--[[ A missing join time means we never saw the PlayerAdded for this player,
	     which should not happen. Seeding it NOW reads as "just joined", so
	     MinTimeInGame refuses rather than waves them through - the conservative
	     direction for a check that exists to catch instant claims. ]]
	local joinedAt = _joinTimes[player]
	if joinedAt == nil then
		joinedAt = now
		_joinTimes[player] = joinedAt
	end

	local perFunnel = _lastClientStepAt[player]
	local lastStepAt = perFunnel and perFunnel[funnelName]

	local context: SanityChecks.CheckContext = {
		player = player,
		funnelName = funnelName,
		stepName = stepName,
		step = (stepDefinition :: FunnelStepDefinition).step,
		isOnboarding = isOnboarding,
		steps = steps,
		sessionId = sessionId,

		hasLoggedStep = function(otherStepName: string): boolean
			if isOnboarding then
				return AnalyticsService:HasCompletedOnboardingStep(player, otherStepName)
			end

			local funnel = _funnels[funnelName]
			local other = funnel and funnel.ByName[otherStepName]
			if not other then
				return false
			end

			local sessions = _sessions[player]
			local session = sessions and sessions[funnelName]
			return session ~= nil and session.logged[other.step] == true
		end,

		timeInGame = now - joinedAt,
		timeSinceLastStep = if lastStepAt then now - lastStepAt else nil,
		now = now,
	}

	local passed, reason = SanityChecks.Run(chain :: { CheckFunction }, context)
	if not passed then
		_stats.Blocked += 1
		AnalyticsService.ClientStepBlocked:Fire(player, funnelName, stepName, reason)
		_warnBlocked(player, funnelName, stepName, tostring(reason))
		return
	end

	local logged = if isOnboarding
		then self:LogOnboardingStep(player, stepName)
		else self:LogFunnelStep(player, funnelName, stepName)

	--[[ Only an ACCEPTED step advances the clock MinTimeSincePreviousStep reads.
	     Stamping on a refusal would let a spammer push their own next window
	     forward and, worse, would make a legitimate retry after a rejection
	     look too fast. ]]
	if logged then
		if not perFunnel then
			perFunnel = {}
			_lastClientStepAt[player] = perFunnel
		end
		(perFunnel :: { [string]: number })[funnelName] = now
	end
end

-- // Lifecycle

function AnalyticsService:Init(registry: typeof(Registry), _path: string?)
	self._registry = registry

	for _, currencyType in ipairs(Config.Currencies) do
		self:RegisterCurrency(currencyType)
	end

	--[[ Caps are checked HERE, at boot, and not at call time. A developer who
	     declares an eleventh funnel should find out from the output window on
	     the next playtest, not from a dashboard three weeks later. The same
	     applies to sanity chains: an unknown check name costs its step the
	     client permission right here, loudly. ]]
	for funnelName, definition in pairs(Config.Funnels) do
		self:RegisterFunnel(funnelName, definition)
	end

	self:RegisterOnboardingSteps(Config.OnboardingFunnel, Config.OnboardingSanityChecks)

	_recomputeCapacity()
	_tokens = _capacity

	local clientStepCount = 0
	for _, names in pairs(self:GetClientTriggerableSteps()) do
		clientStepCount += #names
	end

end

function AnalyticsService:Start()
	local maid = Registry:GetMaid(self)

	local function primeOnboardingCache(player: Player)
		if not player:IsDescendantOf(Players) then
			return
		end

		local stored = PlayerState.GetPath(player, ONBOARDING_STATE_PATH)
		local resolved: { [string]: boolean } = {}
		if typeof(stored) == "table" then
			for key, value in pairs(stored :: { [string]: any }) do
				resolved[key] = value == true
			end
		end

		_onboardingCache[player] = resolved
	end

	for _, player in ipairs(Players:GetPlayers()) do
		_joinTimes[player] = os.clock()
		if PlayerState.IsPlayerDataReady(player) then
			task.spawn(primeOnboardingCache, player)
		end
	end

	maid:Track(PlayerState.ProfileLoaded:Connect(primeOnboardingCache))

	maid:Track(Players.PlayerAdded:Connect(function(player)
		_joinTimes[player] = os.clock()
		_recomputeCapacity()
	end))

	maid:Track(Players.PlayerRemoving:Connect(function(player)
		_sessions[player] = nil
		_onboardingCache[player] = nil
		_joinTimes[player] = nil
		_lastClientStepAt[player] = nil
		_recomputeCapacity()
	end))

	maid:Track(NetworkBridge.AnalyticsFunnelStep.OnServerEvent:Connect(function(player: Player, funnelName: string, stepName: string)
		self:_HandleClientStep(player, funnelName, stepName)
	end))
end

return AnalyticsService
