-- src/Shared/Registry/PlayerLifecycle/Functions/InvokePlayerAdded.luau
--!strict

local CollectTargets = require("./CollectTargets")
local Types = require("../../Core/Types")
local ErrorManager = require("../../Core/ErrorManager")

export type Target = CollectTargets.Target
export type RegistryState = Types.RegistryState

local InvokePlayerAdded = {}

--[[
	Invokes OnPlayerAdded on every sorted target for one player join.
	Mirrors InvokeStart: xpcall per target with debug.traceback, failures
	recorded under the method name so they surface through GetErrors and
	OnError exactly like a throwing Init does - never silently swallowed,
	never stopping another module's hook from running. The hook event
	fires once, after every module has run.

	@param state RegistryState Passed through for errors and hooks.
	@param targets { Target } Sorted list of targets to invoke.
	@param player: Player
]]
function InvokePlayerAdded.Run(state: RegistryState, targets: { Target }, player: Player)
	for i = 1, #targets do
		local target = targets[i]
		local handler = target.module.OnPlayerAdded
		if handler ~= nil then
			local ok, err = xpcall(handler, debug.traceback, target.module, player)
			if not ok then
				ErrorManager.Record(state, target.module, target.path, "OnPlayerAdded", tostring(err))
			end
		end
	end

	state.Hooks:Fire("PlayerAdded", player)
end

return InvokePlayerAdded
