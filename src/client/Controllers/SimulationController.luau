--!strict
--!optimize 2

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Packages = ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("Packages")
local Registry = require(Packages:WaitForChild("Registry"))
local RegistryUtil = require(ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("RegistryUtil"))

local SimulationController = {
	Category = "Controllers",
	_registry = nil :: typeof(Registry)?,
}

function SimulationController:Init()
	RegistryUtil:InitializeSimulations("Client")
end

function SimulationController:Start()
end

return SimulationController