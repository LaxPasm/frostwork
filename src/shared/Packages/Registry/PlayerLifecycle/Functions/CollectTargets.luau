-- src/Shared/Registry/PlayerLifecycle/Functions/CollectTargets.luau
--!strict

local Types = require("../../Core/Types")

export type Module = Types.Module
export type RegistryState = Types.RegistryState

export type Target = {
	module: Module,
	path: string,
}

local CollectTargets = {}

--[[
	Walks the registered modules once and returns every one whose
	OnPlayerAdded / OnCharacterAdded method is defined, as two independent
	lists - a module implementing only one of the two hooks is collected
	for that hook alone. Non-table modules are skipped. Same traversal as
	Stages/Start/Functions/CollectTargets, checked against two method
	names instead of one; collected once at Wire-time because both boot
	scripts close the module set before RunLifecycle runs.

	@param state RegistryState The registry state to scan.
	@return { Target } Targets defining OnPlayerAdded.
	@return { Target } Targets defining OnCharacterAdded.
]]
function CollectTargets.Run(state: RegistryState): ({ Target }, { Target })
	local playerTargets: { Target } = {}
	local characterTargets: { Target } = {}

	for module, path in pairs(state.ModulePaths) do
		if type(module) ~= "table" then
			continue
		end
		local target: Target? = nil
		if module.OnPlayerAdded ~= nil then
			target = { module = module, path = path }
			playerTargets[#playerTargets + 1] = target
		end
		if module.OnCharacterAdded ~= nil then
			target = target or { module = module, path = path }
			characterTargets[#characterTargets + 1] = target
		end
	end

	return playerTargets, characterTargets
end

return CollectTargets
