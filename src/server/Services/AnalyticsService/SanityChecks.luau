--!strict
--!optimize 2

--[[
	AnalyticsService > SanityChecks
	===============================
	Server-run predicates that gate every client-originated funnel step.

	---------------------------------------------------------------------------
	WHY THIS EXISTS
	---------------------------------------------------------------------------

	`ClientTriggerable = true` is an ALLOWLIST, and an allowlist only answers
	"may this step ever come from a client". It does not answer "is this client
	telling the truth right now", and for funnels that second question is the
	one that matters:

	  * Roblox AUTO-COMPLETES steps 1..N-1 when you log step N. So a client that
	    can claim the LAST step of a funnel forges the ENTIRE funnel in one
	    call, and the dashboard shows a 100% conversion rate that never
	    happened. `InOrder` is the check that closes this, and it is the reason
	    this module exists.
	  * The analytics budget is experience-wide (see AnalyticsService). A client
	    spamming a legal step burns other servers' events, not just its own.
	  * Funnel data drives real decisions. Data poisoned by one exploiter is
	    worse than no data, because it looks trustworthy.

	The Roblox funnel docs make the same recommendation: "Add a server check to
	ensure that the step number is valid before logging the event."

	---------------------------------------------------------------------------
	WHERE CHECKS RUN
	---------------------------------------------------------------------------

	ONLY at the client boundary - AnalyticsService:_HandleClientStep. A direct
	server-side :LogFunnelStep / :LogOnboardingStep call does NOT run them,
	because server code is already the authority and a check that could veto it
	would be a bug generator, not a safeguard.

	So: a check may assume it is looking at an untrusted claim, every time.

	---------------------------------------------------------------------------
	DECLARING CHECKS
	---------------------------------------------------------------------------

	In the Config child, on a step, on a funnel, or globally:

		Funnels = {
			Shop = {
				-- applies to every ClientTriggerable step in this funnel
				SanityChecks = { { "Cooldown", 2 } },
				Steps = {
					{ step = 1, name = "Opened", ClientTriggerable = true,
					  SanityChecks = { { "MinTimeInGame", 5 } } },
					{ step = 2, name = "ItemSelected", ClientTriggerable = true,
					  SanityChecks = { "InOrder" } },
				},
			},
		}

	Three spec forms are accepted:

		"InOrder"                  -- a name, no arguments
		{ "Cooldown", 2 }          -- a name plus constructor arguments
		function(ctx) ... end      -- a raw check function

	The chain for a step is  Config.DefaultSanityChecks -> funnel -> step,
	evaluated in that order and SHORT-CIRCUITING on the first failure.

	---------------------------------------------------------------------------
	WRITING YOUR OWN
	---------------------------------------------------------------------------

	A check is `(context) -> (boolean, string?)`. The string is the reason,
	which reaches :GetStats(), the ClientStepBlocked signal and the throttled
	warn - write it for whoever is debugging why a step stopped logging.

	FAIL CLOSED IS THE DEFAULT AND IT IS NOT NEGOTIABLE. Anything other than a
	literal `true` is a rejection, and a check that THROWS is also a rejection.
	A forgotten `return true` therefore closes the gate rather than opening it.

	Register a FACTORY (a function returning the check) so each declaration site
	gets its own closure state:

		SanityChecks.Register("NearShop", function(maxStuds: number)
			local kiosk = workspace:WaitForChild("ShopKiosk")
			return function(ctx)
				local root = ctx.player.Character
					and ctx.player.Character:FindFirstChild("HumanoidRootPart")
				if not root then return false, "no character" end
				local distance = (root.Position - kiosk.Position).Magnitude
				if distance > maxStuds then
					return false, ("%.0f studs from the kiosk"):format(distance)
				end
				return true
			end
		end)

	CALL Register AT MODULE SCOPE, not from :Init or :Start. Funnels resolve
	their check names during AnalyticsService:Init, and ServerServicing requires
	every service module before running ANY lifecycle stage - so module scope is
	early enough and :Init is not. A name that is still unregistered at that
	point costs the step its ClientTriggerable flag (fail-closed, with a warn).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local PlayerState = require(FrostworkStorage:WaitForChild("PlayerState"):WaitForChild("PlayerStateServer"))

export type StepRecord = {
	step: number,
	name: string,
	ClientTriggerable: boolean?,
	SanityChecks: { any }?,
}

export type CheckContext = {
	-- Who is claiming, and what.
	player: Player,
	funnelName: string, -- "" for the onboarding funnel
	stepName: string,
	step: number,
	isOnboarding: boolean,

	-- The funnel this step belongs to, as declared.
	steps: { StepRecord },

	-- Current funnel session, nil for onboarding (which has no session).
	sessionId: string?,

	--[[ Has this player already recorded `stepName`? For a repeatable funnel
	     that means "in the current session"; for onboarding it means "ever",
	     read through the persisted PlayerState record. ]]
	hasLoggedStep: (stepName: string) -> boolean,

	-- Seconds since this player joined THIS server.
	timeInGame: number,

	--[[ Seconds since this player's last ACCEPTED client step in this funnel,
	     or nil if this is the first one. ]]
	timeSinceLastStep: number?,

	now: number, -- os.clock() sampled once for the whole chain
}

export type CheckFunction = (context: CheckContext) -> (boolean, string?)
export type CheckFactory = (...any) -> CheckFunction

local SanityChecks = {}

local Builtin: { [string]: any } = {}
local Custom: { [string]: any } = {}

SanityChecks.Builtin = Builtin

--[[ Per-player state inside a check closure is keyed weakly so a leaving
     player does not pin their own entry. Checks are long-lived (one per
     declaration site, for the life of the server) and there is no cleanup
     hook inside a closure, so this is the only correct shape. ]]
local function weakByPlayer(): any
	return setmetatable({}, { __mode = "k" })
end

-- ===========================================================================
--  BUILT-IN CHECKS
-- ===========================================================================

--[[ InOrder — the important one.

     Refuses a step unless the highest declared step BELOW it has already been
     recorded. Because Roblox auto-completes 1..N-1, without this a client that
     may trigger any single step can fabricate every step beneath it. The first
     declared step passes trivially.

     Note it compares against DECLARED step numbers, not contiguous ones, so a
     funnel numbered 1, 5, 9 behaves the way it reads. ]]
function Builtin.InOrder(): CheckFunction
	return function(context: CheckContext): (boolean, string?)
		local previous: StepRecord? = nil

		for _, step in ipairs(context.steps) do
			if step.step < context.step then
				if previous == nil or step.step > (previous :: StepRecord).step then
					previous = step
				end
			end
		end

		if previous == nil then
			return true
		end

		if context.hasLoggedStep((previous :: StepRecord).name) then
			return true
		end

		return false, ("out of order: '%s' has not been recorded"):format((previous :: StepRecord).name)
	end
end

--[[ RequiresStep — an explicit prerequisite, for funnels where the ordering is
     a graph rather than a line. ]]
function Builtin.RequiresStep(requiredStepName: string): CheckFunction
	assert(typeof(requiredStepName) == "string" and #requiredStepName > 0, "RequiresStep needs a step name")

	return function(context: CheckContext): (boolean, string?)
		if context.hasLoggedStep(requiredStepName) then
			return true
		end
		return false, ("requires step '%s' first"):format(requiredStepName)
	end
end

--[[ Cooldown — minimum seconds between accepted attempts at THIS step by the
     same player.

     The clock is stamped when the check RUNS, not when the step is finally
     accepted, so a claim rejected by a later check in the chain still consumes
     the cooldown. That is deliberate: it rate-limits attempts, which is what
     you want against something making them in bad faith. ]]
function Builtin.Cooldown(seconds: number): CheckFunction
	assert(typeof(seconds) == "number" and seconds >= 0, "Cooldown needs a non-negative number of seconds")

	local lastAttempt = weakByPlayer()

	return function(context: CheckContext): (boolean, string?)
		local previous = lastAttempt[context.player]
		if previous ~= nil then
			local elapsed = context.now - previous
			if elapsed < seconds then
				return false, ("cooldown: %.2fs of %.2fs remaining"):format(seconds - elapsed, seconds)
			end
		end

		lastAttempt[context.player] = context.now
		return true
	end
end

--[[ MinTimeInGame — a client claiming a mid-funnel step moments after joining
     is not reporting something a human did. ]]
function Builtin.MinTimeInGame(seconds: number): CheckFunction
	assert(typeof(seconds) == "number" and seconds >= 0, "MinTimeInGame needs a non-negative number of seconds")

	return function(context: CheckContext): (boolean, string?)
		if context.timeInGame >= seconds then
			return true
		end
		return false, ("only %.1fs in server, needs %.1fs"):format(context.timeInGame, seconds)
	end
end

--[[ MinTimeSincePreviousStep — a funnel walked faster than a human could walk
     it. Passes on the first step of a session, when there is no previous. ]]
function Builtin.MinTimeSincePreviousStep(seconds: number): CheckFunction
	assert(typeof(seconds) == "number" and seconds >= 0, "MinTimeSincePreviousStep needs a non-negative number of seconds")

	return function(context: CheckContext): (boolean, string?)
		local elapsed = context.timeSinceLastStep
		if elapsed == nil or elapsed >= seconds then
			return true
		end
		return false, ("%.2fs since the previous step, needs %.2fs"):format(elapsed, seconds)
	end
end

--[[ MaxPerJoin — a hard ceiling on how many times this player may claim this
     step per server visit. Counts ATTEMPTS reaching this check, for the same
     reason Cooldown stamps on evaluation. ]]
function Builtin.MaxPerJoin(limit: number): CheckFunction
	assert(typeof(limit) == "number" and limit >= 1, "MaxPerJoin needs a limit of at least 1")

	local attempts = weakByPlayer()

	return function(context: CheckContext): (boolean, string?)
		local count = (attempts[context.player] or 0) + 1
		attempts[context.player] = count

		if count <= limit then
			return true
		end
		return false, ("claimed %d times this join, limit is %d"):format(count, limit)
	end
end

-- CharacterAlive — for steps that only make sense while playing.
function Builtin.CharacterAlive(): CheckFunction
	return function(context: CheckContext): (boolean, string?)
		local character = context.player.Character
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")

		if humanoid and (humanoid :: Humanoid).Health > 0 then
			return true
		end
		return false, "no living character"
	end
end

--[[ PlayerStateEquals — gate on authoritative saved data, e.g. requiring
     a tutorial-finished flag before a step that follows it, or a purchased flag
     before a step that only owners can reach.

     Reads the SERVER's copy, so a client cannot influence the answer. ]]
function Builtin.PlayerStateEquals(path: string, expected: any): CheckFunction
	assert(typeof(path) == "string" and #path > 0, "PlayerStateEquals needs a PlayerState path")

	return function(context: CheckContext): (boolean, string?)
		if not PlayerState.IsPlayerDataReady(context.player) then
			return false, "player data not loaded"
		end

		local value = PlayerState.GetPath(context.player, path)
		if value == expected then
			return true
		end
		return false, ("PlayerState '%s' is %s, expected %s"):format(path, tostring(value), tostring(expected))
	end
end

--[[ PlayerStateTruthy — the common case of the above: the path holds anything
     other than nil or false. ]]
function Builtin.PlayerStateTruthy(path: string): CheckFunction
	assert(typeof(path) == "string" and #path > 0, "PlayerStateTruthy needs a PlayerState path")

	return function(context: CheckContext): (boolean, string?)
		if not PlayerState.IsPlayerDataReady(context.player) then
			return false, "player data not loaded"
		end

		if PlayerState.GetPath(context.player, path) then
			return true
		end
		return false, ("PlayerState '%s' is not set"):format(path)
	end
end

-- InServer — the player is still here. Cheap, and a decent chain terminator.
function Builtin.InServer(): CheckFunction
	return function(context: CheckContext): (boolean, string?)
		if context.player:IsDescendantOf(Players) then
			return true
		end
		return false, "player has left"
	end
end

-- ===========================================================================
--  REGISTRY
-- ===========================================================================

--[[ Register a named check FACTORY. Call this at MODULE SCOPE of a server
     service — see the header note on ordering. ]]
function SanityChecks.Register(name: string, factory: CheckFactory): boolean
	if typeof(name) ~= "string" or #name == 0 then
		warn("[SanityChecks]: check name must be a non-empty string")
		return false
	end

	if typeof(factory) ~= "function" then
		warn(("[SanityChecks]: '%s' must be registered with a FACTORY function that RETURNS the check, not the check itself")
			:format(name))
		return false
	end

	if Builtin[name] ~= nil then
		warn(("[SanityChecks]: '%s' is a built-in check and cannot be replaced; pick another name")
			:format(name))
		return false
	end

	if Custom[name] ~= nil then
		warn(("[SanityChecks]: overwriting the existing custom check '%s'"):format(name))
	end

	Custom[name] = factory
	return true
end

function SanityChecks.IsRegistered(name: string): boolean
	return Builtin[name] ~= nil or Custom[name] ~= nil
end

function SanityChecks.GetRegisteredNames(): { string }
	local names: { string } = {}
	for name in pairs(Builtin) do
		table.insert(names, name)
	end
	for name in pairs(Custom) do
		table.insert(names, name)
	end
	table.sort(names)
	return names
end

--[[ Turn one declaration into a callable check. Returns nil plus a reason on
     anything malformed, so the caller can refuse at BOOT rather than at the
     first client packet. ]]
function SanityChecks.Resolve(spec: any): (CheckFunction?, string?)
	if typeof(spec) == "function" then
		return spec :: CheckFunction
	end

	local name: string
	local arguments: { any }

	if typeof(spec) == "string" then
		name = spec :: string
		arguments = {}
	elseif typeof(spec) == "table" then
		if typeof(spec[1]) ~= "string" then
			return nil, "a table spec must start with the check name, e.g. { 'Cooldown', 2 }"
		end
		name = spec[1]
		arguments = table.move(spec, 2, #spec, 1, {})
	else
		return nil, ("a check must be a name, a { name, args... } table, or a function - got %s"):format(typeof(spec))
	end

	local factory = Builtin[name] or Custom[name]
	if factory == nil then
		return nil, ("unknown check '%s'. Known: %s. Custom checks must be registered at MODULE SCOPE, before AnalyticsService:Init runs.")
			:format(name, table.concat(SanityChecks.GetRegisteredNames(), ", "))
	end

	local ok, result = pcall(factory, table.unpack(arguments))
	if not ok then
		return nil, ("check '%s' rejected its arguments: %s"):format(name, tostring(result))
	end

	if typeof(result) ~= "function" then
		return nil, ("check '%s' is registered as a factory but returned %s instead of a function")
			:format(name, typeof(result))
	end

	return result :: CheckFunction
end

--[[ Resolve a whole declaration list. All-or-nothing: one bad entry fails the
     list, because a partially applied gate is worse than a named error. ]]
function SanityChecks.ResolveChain(specs: { any }?, context: string): ({ CheckFunction }?, string?)
	if specs == nil then
		return {}
	end

	if typeof(specs) ~= "table" then
		return nil, ("%s: SanityChecks must be an array of checks, got %s"):format(context, typeof(specs))
	end

	local chain: { CheckFunction } = {}

	for index, spec in ipairs(specs) do
		local check, reason = SanityChecks.Resolve(spec)
		if check == nil then
			return nil, ("%s: check #%d - %s"):format(context, index, tostring(reason))
		end
		table.insert(chain, check :: CheckFunction)
	end

	return chain
end

--[[ Run a chain. Short-circuits on the first refusal and returns its reason.

     FAIL CLOSED: a check that throws, or that returns anything other than
     literal `true`, is a refusal. ]]
function SanityChecks.Run(chain: { CheckFunction }, context: CheckContext): (boolean, string?)
	for index, check in ipairs(chain) do
		local ok, passed, reason = pcall(check, context)

		if not ok then
			return false, ("check #%d threw: %s"):format(index, tostring(passed))
		end

		if passed ~= true then
			return false, if typeof(reason) == "string" and #reason > 0
				then reason :: string
				else ("refused by check #%d"):format(index)
		end
	end

	return true
end

return SanityChecks
