--!strict

--[[
	PlayerDataService
	Framework shim over PlayerStateServer. Initializes PlayerState on player join
	and exposes backward-compatible APIs for services that haven't migrated yet.

	New code should require PlayerStateServer directly:
		local PlayerState = require(game.ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("PlayerState"):WaitForChild("PlayerStateServer"))
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local PlayerState = require(FrostworkStorage:WaitForChild("PlayerState"):WaitForChild("PlayerStateServer"))
local Packages = FrostworkStorage:WaitForChild("Packages")
local Registry = require(Packages:WaitForChild("Registry"))

export type SessionData = { [string]: any }
export type ReadyCallback = (SessionData) -> ()

local PlayerDataService = {
	Category = "Services",
	Priority = 200, -- Initialize early so other services can depend on it
	_registry = nil :: typeof(Registry)?,
}

-- // Internal: immediate-or-deferred ready listener
local function _listenToReady(player: Player, callback: ReadyCallback)
	if PlayerState.IsPlayerDataReady(player) then
		task.spawn(callback, PlayerState.GetAll(player) :: SessionData)
		return { Disconnect = function() end }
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
	loadConn = PlayerState.ProfileLoaded:Connect(function(loadedPlayer: Player, data: SessionData)
		if loadedPlayer == player then
			cleanUp()
			callback(data)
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
	}
end

-- // Lifecycle

function PlayerDataService:Init(registry: typeof(Registry), _path: string)
	self._registry = registry
end

function PlayerDataService:Start()
	local maid = (self._registry or Registry):GetMaid(self)

	-- Handle players already in-game (studio hot-reload)
	for _, player in ipairs(Players:GetPlayers()) do
		task.spawn(PlayerState.Init, player)
	end

	maid:Track(Players.PlayerAdded:Connect(function(player)
		PlayerState.Init(player)
	end))

	-- PlayerState handles PlayerRemoving and BindToClose internally;
	-- we only track here for Maid hygiene.
end

-- // Public API — backward-compatible wrappers over PlayerState

function PlayerDataService:GetData(player: Player, key: string): any
	if not player:IsDescendantOf(Players) then
		return nil
	end
	return PlayerState.Get(player, key)
end

function PlayerDataService:SetData(player: Player, key: string, value: any): boolean
	if not player:IsDescendantOf(Players) then
		return false
	end
	return PlayerState.Set(player, key, value)
end

function PlayerDataService:UpdateData(player: Player, key: string, transformFn: (any) -> any): boolean
	if not player:IsDescendantOf(Players) then
		return false
	end
	local current = PlayerState.Get(player, key)
	return PlayerState.Set(player, key, transformFn(current))
end

function PlayerDataService:GetSessionTable(player: Player): SessionData?
	if not player:IsDescendantOf(Players) then
		return nil
	end
	return PlayerState.GetAll(player)
end

function PlayerDataService:ListenToReady(player: Player, callback: ReadyCallback): any
	if not player:IsDescendantOf(Players) then
		return { Disconnect = function() end }
	end
	return _listenToReady(player, callback)
end

function PlayerDataService:IsReady(player: Player): boolean
	if not player:IsDescendantOf(Players) then
		return false
	end
	return PlayerState.IsPlayerDataReady(player)
end

-- // Direct access to PlayerState signals (migration helper)

PlayerDataService.ProfileLoaded = PlayerState.ProfileLoaded
PlayerDataService.BeforeSave = PlayerState.BeforeSave
PlayerDataService.BeforeRelease = PlayerState.BeforeRelease

return PlayerDataService
