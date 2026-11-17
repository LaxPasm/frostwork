--!strict
--[[
	AgentEvents - engine events, as FGF Signals (DEFERRED: a handler runs at the next resumption point,
	so an agent passed to NPCDespawned / NPCDied may already be destroyed by then; its attributes are
	still readable).

	LISTEN ON THE SERVER'S MAIN VM (a game service): every event reaches it.
	Each VM that requires this module gets its own Signals, and much of the engine runs inside worker
	Actors (the mover fires PathStarted / PathFailed there, and combat damage goes through Health there).
	So each worker calls AgentEvents.UseRelay(relay) at load: from then on, firing any event in that VM
	sends it through one BindableEvent (AIEngineServer.AgentEventRelay), and AIEngineService
	(AgentEvents.ListenToRelay) fires it again on the main VM's Signal. Connecting in a worker VM after
	UseRelay is an error.

	Events (arguments):
	  NPCSpawned(agent, faction?)                 NPCDespawned(agent, reason)
	  StasisChanged(agent, active)                FactionChanged(entity, newFaction, oldFaction?)
	  PathStarted(agent, goal)                    PathFailed(agent, goal, err)
	  NPCDamaged(agent, amount, source?, newHP)   NPCHealed(agent, amount, source?, newHP)
	  NPCDied(agent, reason, killer?)
	(3.5's WorkerReassigned was never fired and is gone.)
]]

local AIEngine = require(script.Parent.Parent)
local Signal = require(AIEngine.Packages:WaitForChild("Signal", 10) or error("[AgentEvents] Packages.Signal not found"))

local EVENT_NAMES = {
	"NPCSpawned", "NPCDespawned", "StasisChanged", "FactionChanged",
	"PathStarted", "PathFailed",
	"NPCDamaged", "NPCHealed", "NPCDied",
}

local AgentEvents: { [string]: any } = {}

local signals: { [string]: any } = {}
for _, name in ipairs(EVENT_NAMES) do
	local signal = Signal()
	signals[name] = signal
	AgentEvents[name] = signal
end

local relayed = false

-- Worker VMs: forward every event to the main VM through `relay` (a BindableEvent).
function AgentEvents.UseRelay(relay: BindableEvent)
	if relayed then
		return
	end
	relayed = true
	for _, name in ipairs(EVENT_NAMES) do
		AgentEvents[name] = {
			Fire = function(_self: any, ...: any)
				relay:Fire(name, ...)
			end,
			Connect = function()
				error("[AgentEvents] " .. name .. " is relayed from this worker VM; connect on the server's main VM", 2)
			end,
		}
	end
end

-- Main VM: re-fire relayed events on this VM's Signals. Returns the connection.
function AgentEvents.ListenToRelay(relay: BindableEvent): RBXScriptConnection
	return relay.Event:Connect(function(name: string, ...: any)
		local signal = signals[name]
		if signal then
			signal:Fire(...)
		end
	end)
end

return AgentEvents
