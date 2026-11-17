--!strict

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local Players = game:GetService("Players")

local Client = Players.LocalPlayer

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local IrisDebugSuite = require(FrostworkStorage:WaitForChild("Components"):WaitForChild("UIComponents"):WaitForChild("IrisDebugSuite"))

local DebugController = {
	Category = "Controllers",
	_registry = nil :: any,
}

function DebugController:Init(registry: any)
	self._registry = registry
end

function DebugController:Start()
	local maid = self._registry:GetMaid(self)

	maid:Track(UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
		if processed then
			return
		end

		if not Client:HasTag("DeveloperPermissions") then
			return
		end

		if input.KeyCode == Enum.KeyCode.F3 then
			IrisDebugSuite.Toggle()
		end
	end))
end

return DebugController
