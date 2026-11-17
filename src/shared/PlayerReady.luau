--!strict
--[[
	PlayerReady - "run this once the player's saved data has loaded". Added in FGF 1.10.

	Older guides told you to compose with PlayerReady.When, but no such module shipped (it lived in another game),
	so copied code failed with "PlayerReady is nil". This is that module, built on PlayerState. It does the same job
	as PlayerDataService:ListenToReady and can be required from anywhere, including outside the Registry.

	SERVER
		PlayerReady.When(player, callback(data))  -> connection   runs now if loaded, otherwise once it loads
		PlayerReady.IsReady(player)               -> boolean
		PlayerReady.ForEach(callback(player, data)) -> connection every player already loaded, and each later one

	CLIENT (the local player only)
		PlayerReady.When(callback(data))          -> connection
		PlayerReady.IsReady()                     -> boolean

	`data` is the live profile / replica table: read it, never edit it (write through PlayerState).
	Callbacks run on their own thread, so they may yield.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local PlayerStateFolder = script.Parent:WaitForChild("PlayerState")

export type Connection = { Disconnect: (self: Connection) -> () }

local PlayerReady = {}

local function noopConnection(): Connection
	return { Disconnect = function() end } :: any
end

if RunService:IsServer() then
	local PlayerState = require(PlayerStateFolder:WaitForChild("PlayerStateServer")) :: any

	function PlayerReady.IsReady(player: Player): boolean
		return PlayerState.IsPlayerDataReady(player) == true
	end

	function PlayerReady.When(player: Player, callback: (data: any) -> ()): Connection
		if PlayerState.IsPlayerDataReady(player) then
			task.spawn(callback, PlayerState.GetAll(player))
			return noopConnection()
		end
		if player.Parent ~= Players then
			return noopConnection()
		end
		local loadConn: any = nil
		local leaveConn: any = nil
		local function cleanUp()
			if loadConn then
				loadConn:Disconnect()
				loadConn = nil
			end
			if leaveConn then
				leaveConn:Disconnect()
				leaveConn = nil
			end
		end
		loadConn = PlayerState.ProfileLoaded:Connect(function(loadedPlayer: Player, data: any)
			if loadedPlayer == player then
				cleanUp()
				task.spawn(callback, data)
			end
		end)
		leaveConn = Players.PlayerRemoving:Connect(function(leavingPlayer: Player)
			if leavingPlayer == player then
				cleanUp()
			end
		end)
		return {
			Disconnect = function()
				cleanUp()
			end,
		} :: any
	end

	function PlayerReady.Wait(player: Player): any?
		while player.Parent == Players and not PlayerState.IsPlayerDataReady(player) do
			task.wait(0.05)
		end
		if player.Parent == Players and PlayerState.IsPlayerDataReady(player) then
			return PlayerState.GetAll(player)
		end
		return nil
	end

	function PlayerReady.ForEach(callback: (player: Player, data: any) -> ()): Connection
		local conn = PlayerState.ProfileLoaded:Connect(function(player: Player, data: any)
			task.spawn(callback, player, data)
		end)
		for _, player in Players:GetPlayers() do
			if PlayerState.IsPlayerDataReady(player) then
				task.spawn(callback, player, PlayerState.GetAll(player))
			end
		end
		return conn
	end
else
	local PlayerState = require(PlayerStateFolder:WaitForChild("PlayerStateClient")) :: any

	function PlayerReady.IsReady(): boolean
		return PlayerState.IsReady() == true
	end

	function PlayerReady.When(callback: (data: any) -> ()): Connection
		local cancelled = false
		task.spawn(function()
			while not PlayerState.IsReady() do
				if cancelled then
					return
				end
				task.wait(0.1)
			end
			if not cancelled then
				callback(PlayerState.GetAll())
			end
		end)
		return { Disconnect = function()
			cancelled = true
		end } :: any
	end

	function PlayerReady.Wait(): any
		while not PlayerState.IsReady() do
			task.wait(0.05)
		end
		return PlayerState.GetAll()
	end
end

return PlayerReady
