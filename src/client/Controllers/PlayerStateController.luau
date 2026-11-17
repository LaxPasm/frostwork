--!strict

--[[
	PlayerStateController
	Bootstraps PlayerStateClient on the client so Replica data begins flowing.
	Other controllers can access player data through PlayerStateClient directly.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local PlayerState = require(FrostworkStorage:WaitForChild("PlayerState"):WaitForChild("PlayerStateClient"))

local PlayerStateController = {
	Category = "Controllers",
	_registry = nil :: any,
}

function PlayerStateController:Init(registry: any)
	self._registry = registry
end

function PlayerStateController:Start()
	-- Requiring PlayerStateClient automatically triggers ReplicaClient.RequestData()
	-- and sets up all client-side listeners. No further work needed here.
end

--[[
	Returns the PlayerStateClient module for controllers that need direct access.
	Usage:
		local PlayerState = require(game.ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("PlayerState"):WaitForChild("PlayerStateClient"))
--]]
function PlayerStateController:GetClient()
	return PlayerState
end

return PlayerStateController
