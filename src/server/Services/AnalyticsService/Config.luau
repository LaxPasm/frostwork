--!strict

--[[
	AnalyticsService > Config

	Everything the analytics layer needs declared UP FRONT, so that the caps
	Roblox enforces (10 funnels, 100 steps each, 10 currency types, 3 custom
	fields) are checked at boot instead of discovered from a dashboard weeks
	later. AnalyticsService:Init reads this file and warns about anything that
	would not fit.

	It is also where the CLIENT TRUST BOUNDARY is declared: which steps a client
	may report at all, and what has to be true for the server to believe it.
	See the SanityChecks sibling module.
]]

export type FunnelStepDefinition = {
	--[[ THE STEP NUMBER IS PERMANENT.

	     Roblox keys a funnel by name + step NUMBER, and logging step N marks
	     steps 1..N-1 complete automatically. So renumbering a step rewrites
	     every past funnel that used it, and inserting one in the middle
	     silently reinterprets months of history.

	     Numbers are APPEND-ONLY. To add a step in the middle of a flow, give
	     it the next unused number and leave the order in this list as
	     documentation. To retire one, delete the row and never reuse the
	     number. ]]
	step: number,

	--[[ What the player actually did, in words. Shows up on the dashboard, so
	     write it for whoever reads the funnel chart, not for the call site.
	     No "." (the onboarding record persists under a PlayerState path and
	     PlayerState splits paths on dots), max 64 characters. ]]
	name: string,

	--[[ Opt in to being fired from the client via
	     AnalyticsController:LogFunnelStep. Off by default, and it should stay
	     off for anything the server can observe itself.

	     Turn it on only for steps that exist purely in the UI - a menu opened,
	     a tab viewed - where the server has no way to know. The client still
	     never sends a step NUMBER, so the worst a forged call can do is
	     re-announce a step the player was already allowed to reach.

	     A step that turns this on MUST also declare SanityChecks (its own or
	     its funnel's) unless RequireSanityChecks below is off. If it does not,
	     it LOSES this permission at boot with a warning - it keeps working
	     when the server logs it. ]]
	ClientTriggerable: boolean?,

	--[[ Server-run predicates that must all pass before a CLIENT-reported
	     claim of this step becomes an event. Ignored for server-side calls,
	     which are already authoritative.

	         SanityChecks = { "InOrder", { "Cooldown", 2 } }

	     Three forms: a name, a { name, args... } table, or a raw function.
	     Built-ins and how to write your own: the SanityChecks module. ]]
	SanityChecks: { any }?,
}

export type FunnelDefinition = {
	DisplayName: string?,

	-- Applied to EVERY ClientTriggerable step in this funnel, before each
	-- step's own list. Use it for the rule that is true of the whole flow.
	SanityChecks: { any }?,

	Steps: { FunnelStepDefinition },
}

return {
	--[[ Master switch. False rejects every event before the rate limiter, so
	     the counters in :GetStats() still show you what was suppressed. ]]
	Enabled = true,

	--[[ Roblox refuses analytics from Studio and from unpublished places. With
	     this on, the service still validates, meters and normalises the call
	     and then PRINTS what it would have sent - so a malformed event is
	     caught in a playtest rather than by its absence in production. ]]
	StudioLogging = true,

	-- Extra prints for funnel session bookkeeping and non-fatal oddities.
	Verbose = false,

	-- Warn when the rate limiter drops an event. Leave on: a silent drop is
	-- exactly the failure this service exists to surface.
	WarnOnDrop = true,

	--[[ Warn when a client-reported step fails its sanity chain. Throttled to
	     the first few per step per server, so someone probing the remote cannot
	     flood the log; :GetStats().Blocked keeps counting either way. ]]
	WarnOnBlockedClientStep = true,

	RateLimit = {
		--[[ Roblox's experience-wide allowance is `120 + (20 * CCU)` requests
		     per MINUTE. Only the per-CCU half decomposes across servers - each
		     player is on exactly one - so that is the half this server claims.

		     The flat 120 is deliberately NOT claimed: if every server granted
		     itself 120, an experience running N servers would over-budget by
		     (N-1) * 120 and the overflow would be dropped by Roblox with no
		     error anywhere. ]]
		PerPlayerPerMinute = 20,

		--[[ A small allowance that survives an empty server, so join-time and
		     shutdown events still get through before anyone is counted. ]]
		FloorPerMinute = 30,
	},

	-- ========================================================================
	--  CLIENT TRUST BOUNDARY
	-- ========================================================================

	--[[ Refuse client triggering to any step that declares ClientTriggerable
	     without declaring at least one SanityCheck of its own (or inheriting
	     one from its funnel). DefaultSanityChecks below do NOT satisfy this -
	     a global floor is not a decision about a specific step, and forcing
	     that decision is the entire point of the flag.

	     Turning this off means "I accept any client claim about an allowlisted
	     step, whenever it arrives". Roblox auto-completes steps 1..N-1, so for
	     any step past the first that also means accepting a fabricated funnel. ]]
	RequireSanityChecks = true,

	--[[ Prepended to every client-triggerable step's chain, in every funnel.
	     Keep it to rules that are true everywhere; per-step rules belong on
	     the step.

	     One second is a floor under the client's own de-bounce and QuickNet's
	     5/sec limit, neither of which is trustworthy - both live on or are
	     addressable from the client. ]]
	DefaultSanityChecks = {
		{ "Cooldown", 1 },
	} :: { any },

	--[[ Applied to every ClientTriggerable ONBOARDING step. The onboarding
	     funnel has no per-funnel table of its own, so this is its equivalent. ]]
	OnboardingSanityChecks = {
		--[[ Onboarding is one-time per player and persisted, so a second claim
		     in the same visit is either a bug or someone poking the remote. ]]
		{ "MaxPerJoin", 2 },
	} :: { any },

	--[[ Every currency name that may appear in an economy event. Roblox charts
	     at most 10, so this list is the cap made visible; an unregistered
	     currency is refused with a warning rather than quietly wasted.

	     These are the names that appear on the dashboard - keep them stable. ]]
	Currencies = {
		"Cash",
	},

	--[[ THE ONBOARDING FUNNEL - the engine's one built-in one-time funnel.

	     One per experience, and one pass per PLAYER, not per session: the
	     service persists completed steps under the server-only PlayerState
	     root "Server.Analytics.Onboarding", so a rejoin does not re-log.

	     Use this for the things a player only ever does once - first join,
	     tutorial, first purchase. Anything repeatable belongs in Funnels. ]]
	OnboardingFunnel = {
		-- Example: { step = 1, name = "Joined Game" },
	},

	--[[ REPEATABLE FUNNELS. Each pass is one session, identified by a
	     funnelSessionId the service generates for you (:StartFunnel returns
	     it; :LogFunnelStep auto-starts one if you skipped that).

	     Pass your own id to :StartFunnel when a funnel spans more than a play
	     session - the docs' example for a multi-day item upgrade is
	     "<userId>-<itemId>".

	     None are declared yet. Add one as { DisplayName = "...", Steps = {
	     { step = 1, name = "..." }, ... } }. Step numbers are permanent and
	     the cap is hard (10 funnels), so spend a slot when a flow has earned
	     one, not in advance for flows that might exist. A step logged only by
	     server code needs no SanityChecks: those only run on the client path. ]]
	Funnels = {} :: { [string]: FunnelDefinition },
}
