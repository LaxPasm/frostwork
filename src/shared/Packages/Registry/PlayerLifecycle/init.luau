-- src/Shared/Registry/PlayerLifecycle/init.luau
--!strict

local Players = game:GetService("Players")

--[[
	Require forms, as this place's engine actually resolves them: string
	paths resolve from the PARENT of the calling module, so "./" is the
	Registry level and "../" would climb past it to Packages. "@self" names
	the calling module itself, which is how this module reaches its own
	Functions children - the same shape Stages/Start/init.luau uses.
	SortByPriority is reused from the Start stage rather than copied; the
	Target shape is identical.
]]
local CollectTargets = require("@self/Functions/CollectTargets")
local SortByPriority = require("./Stages/Start/Functions/SortByPriority")
local InvokePlayerAdded = require("@self/Functions/InvokePlayerAdded")
local InvokeCharacterAdded = require("@self/Functions/InvokeCharacterAdded")
local Maid = require("./Core/Maid")


local PlayerLifecycle = {}

--[[
	Wires the persistent PlayerAdded/CharacterAdded listeners once, after
	the module set is closed (called at the end of RunLifecycle, after
	Start). Collects OnPlayerAdded/OnCharacterAdded targets ONCE - mirrors
	CollectTargets for Setup/Init/Start, safe because both boot scripts
	finish registering every module before RunLifecycle ever runs.

	The two hook families are independent: a module implementing only
	OnCharacterAdded still receives character events, and vice versa. If
	no registered module implements either hook, nothing is connected and
	this costs nothing.

	CONTRACT: these fire on the RAW Roblox events. There is no
	data-readiness guarantee - a module that needs loaded player data
	uses PlayerData.OnPlayerReady(cb) or PlayerReady.When(player, cb) inside its
	own handler, exactly as it would with a hand-rolled Players.PlayerAdded
	connection. Priority orders the ORDER modules see each player in, nothing more.

	@param state RegistryState The registry (state + hooks).
]]
function PlayerLifecycle.Wire(state)
	local playerTargets, characterTargets = CollectTargets.Run(state)
	if #playerTargets == 0 and #characterTargets == 0 then
		return -- nothing implements either hook; connect nothing, cost nothing
	end
	local sortedPlayer = SortByPriority.Run(state, playerTargets)
	local sortedCharacter = SortByPriority.Run(state, characterTargets)

	if state.LifecycleMaid then
		state.LifecycleMaid:CleanUp()
		state.LifecycleMaid = nil
	end

	local maid = Maid.New()
	state.LifecycleMaid = maid
	local characterConns: { [Player]: RBXScriptConnection } = setmetatable({}, { __mode = "k" }) :: any

	local function hookCharacter(player: Player)
		local prev = characterConns[player]
		if prev then
			prev:Disconnect()
		end
		-- An existing character (Play Solo / hot reload) fires immediately.
		if player.Character then
			InvokeCharacterAdded.Run(state, sortedCharacter, player, player.Character)
		end
		characterConns[player] = player.CharacterAdded:Connect(function(character)
			InvokeCharacterAdded.Run(state, sortedCharacter, player, character)
		end)
	end

	local function hookPlayer(player: Player)
		InvokePlayerAdded.Run(state, sortedPlayer, player)
		if #sortedCharacter > 0 then
			hookCharacter(player)
		end
	end

	-- Everyone already here (Play Solo / hot reload), then everyone who
	-- joins later.
	for _, player in ipairs(Players:GetPlayers()) do
		hookPlayer(player)
	end
	maid:Track(Players.PlayerAdded:Connect(hookPlayer))

	maid:Track(Players.PlayerRemoving:Connect(function(player: Player)
		local conn = characterConns[player]
		if conn then
			conn:Disconnect()
			characterConns[player] = nil
		end
	end))

	maid:Track(function()
		for player, conn in pairs(characterConns) do
			conn:Disconnect()
			characterConns[player] = nil
		end
	end)
end

return PlayerLifecycle
