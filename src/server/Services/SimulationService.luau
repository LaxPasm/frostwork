--!strict
--!optimize 2

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Packages = ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("Packages")
local Registry = require(Packages:WaitForChild("Registry"))
local RegistryUtil = require(ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("RegistryUtil"))

local SimulationService = {
	Category = "Services",
	Priority = 0, -- After InputService (builds InputMap before InitializeSimulations)
	_registry = nil :: typeof(Registry)?,
}

function SimulationService:Init()
    RegistryUtil:InitializeSimulations("Server")
end

function SimulationService:Start()
end

return SimulationService