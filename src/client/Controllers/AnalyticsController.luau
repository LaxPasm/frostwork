--!strict
--!optimize 2

--[[
	AnalyticsController
	===================
	The client half of AnalyticsService, and deliberately the thinnest thing
	that could work.

	Analytics events can ONLY be sent from the server - Roblox refuses them
	from a client outright - so this controller does not log anything. It
	reports that a UI-only step happened and lets the server decide whether
	that is a real funnel step.

	It exists for the handful of steps the server genuinely cannot observe: a
	menu opened, a tab viewed, a confirmation dismissed. Anything the server
	can see for itself should be logged on the server, where it cannot be
	forged and does not cost a remote.

	The step must be marked `ClientTriggerable = true` in the AnalyticsService
	Config child AND pass that step's server-side sanity chain (ordering,
	cooldown, time in server, live PlayerState). The server resolves the step
	NUMBER from that Config - this side never sends one.

	SO A `true` FROM THESE METHODS MEANS "SENT", NOT "COUNTED". The server may
	still refuse, and it deliberately does not tell you - a client that learned
	which claims are being rejected would learn how to shape one that is not.
	When a step is not showing up, look at the SERVER: :GetStats().Blocked, the
	ClientStepBlocked signal, and :GetClientTriggerableSteps().

		local Analytics = Registry:Get("AnalyticsController")
		Analytics:LogFunnelStep("Shop", "Opened")
		Analytics:LogOnboardingStep("TutorialStarted")
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local NetworkBridge = require(FrostworkStorage:WaitForChild("NetworkBridge"))

--[[ The empty funnel name is the reserved wire value for the onboarding
     funnel. It is not a legal funnel name, so it cannot collide with one. ]]
local ONBOARDING_FUNNEL_KEY = ""

--[[ Local de-bounce, per (funnel, step) pair.

     Not a security measure - the server has its own gate and QuickNet has its
     own rate limit. This is here because a step fired from a Roact render or a
     MouseEnter would otherwise burn the experience-wide analytics budget on
     events Roblox discards anyway (only the first instance of a step in a
     funnel session counts). ]]
local REPEAT_WINDOW = 1

local AnalyticsController = {
	Category = "Controllers",
	_registry = nil :: any,
}

local _lastSent: { [string]: number } = {}

local function _send(funnelName: string, stepName: string): boolean
	if typeof(funnelName) ~= "string" or typeof(stepName) ~= "string" or #stepName == 0 then
		warn("[AnalyticsController]: funnel and step names must be strings")
		return false
	end

	local key = funnelName .. "\0" .. stepName
	local now = os.clock()
	local last = _lastSent[key]

	if last and (now - last) < REPEAT_WINDOW then
		return false
	end

	_lastSent[key] = now
	NetworkBridge.AnalyticsFunnelStep:FireServer(funnelName, stepName)
	return true
end

function AnalyticsController:Init(registry: any)
	self._registry = registry
end

--[[ Report a repeatable funnel step. Silently ignored by the server unless the
     step is declared ClientTriggerable. ]]
function AnalyticsController:LogFunnelStep(funnelName: string, stepName: string): boolean
	return _send(funnelName, stepName)
end

-- Report a one-time onboarding step. Same rules.
function AnalyticsController:LogOnboardingStep(stepName: string): boolean
	return _send(ONBOARDING_FUNNEL_KEY, stepName)
end

return AnalyticsController
