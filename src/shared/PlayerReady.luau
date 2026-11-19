--!strict
--[[
	PlayerReady — "run this once the player's saved data has loaded".

	Built on `Frostwork Storage.PlayerData` (Scribe v2.7.0) and usable from anywhere,
	including outside the Registry.

	SERVER
		PlayerReady.When(player, callback(tree))      -> connection   runs now if Ready, otherwise once Ready
		PlayerReady.Wait(player, timeout?)            -> tree?
		PlayerReady.IsReady(player)                   -> boolean
		PlayerReady.ForEach(callback(player, tree))   -> connection   every Ready player now, and each later one

	CLIENT (the local player only)
		PlayerReady.When(callback(clientData))        -> connection
		PlayerReady.Wait(timeout?)                    -> clientData?
		PlayerReady.IsReady()                         -> boolean

	Callbacks run on their own thread, so they may yield.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local PlayerData = require(script.Parent:WaitForChild("PlayerData")) :: any

export type Connection = {
	Connected: boolean,
	Disconnect: (self: any) -> (),
}

local PlayerReady = {}

local function noopConnection(): Connection
	local conn: any
	conn = {
		Connected = false,
		Disconnect = function(self: any)
			if self ~= nil then
				self.Connected = false
			end
			conn.Connected = false
		end,
	}
	return conn
end

if RunService:IsServer() and RunService:IsRunning() then
	function PlayerReady.IsReady(player: Player): boolean
		return PlayerData.IsReady(player)
	end

	function PlayerReady.When(player: Player, callback: (data: any) -> ()): Connection
		if PlayerData.IsReady(player) then
			local tree = PlayerData.TryGet(player)
			if tree ~= nil then
				task.spawn(callback, tree)
				return noopConnection()
			end
		end
		if player.Parent ~= Players then
			return noopConnection()
		end

		local leaveConn: RBXScriptConnection? = nil
		local conn: any
		conn = {
			Connected = true,
			Disconnect = function(self: any)
				if self ~= nil then
					self.Connected = false
				end
				conn.Connected = false
				if leaveConn then
					leaveConn:Disconnect()
					leaveConn = nil
				end
			end,
		}

		leaveConn = Players.PlayerRemoving:Connect(function(leavingPlayer: Player)
			if leavingPlayer == player then
				conn:Disconnect()
			end
		end)

		task.spawn(function()
			local tree = PlayerData.WaitForData(player)
			if leaveConn then
				leaveConn:Disconnect()
				leaveConn = nil
			end
			if conn.Connected and tree ~= nil and PlayerData.IsReady(player) then
				conn.Connected = false
				callback(tree)
			else
				conn.Connected = false
			end
		end)

		return conn
	end

	function PlayerReady.Wait(player: Player, timeout: number?): any?
		local tree = PlayerData.WaitForData(player, timeout)
		return tree
	end

	function PlayerReady.ForEach(callback: (player: Player, data: any) -> ()): Connection
		return PlayerData.OnPlayerReady(callback)
	end
else
	function PlayerReady.IsReady(): boolean
		return PlayerData.IsReady()
	end

	function PlayerReady.When(callback: (data: any) -> ()): Connection
		return PlayerData.ClientReady(callback)
	end

	function PlayerReady.Wait(timeout: number?): any?
		if timeout ~= nil then
			local clientData = PlayerData.WaitForData(nil, timeout)
			return clientData
		end
		while not PlayerData.Client.IsReady() do
			if PlayerData.Client.WaitForData(60) then
				break
			end
		end
		return PlayerData.Client
	end
end

return PlayerReady
