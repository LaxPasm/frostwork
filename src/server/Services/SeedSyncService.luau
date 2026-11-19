--!strict
--!optimize 2
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local Packages = FrostworkStorage:WaitForChild("Packages")
local Registry = require(Packages:WaitForChild("Registry"))
local Maid = require(Packages:WaitForChild("Registry"):WaitForChild("Core"):WaitForChild("Maid"))

local SeedSyncService = {
    Category = "Services",
    Priority = 100,
    UpdateInterval = 0.15,
    Maid = Maid.New(),
}

function SeedSyncService:Init()
    local maid = Registry:GetMaid(self)
    local existing = ReplicatedStorage:FindFirstChild("SeedValue")
    if existing then
        existing:Destroy()
    end
    local SeedVal = Instance.new("NumberValue")
    SeedVal.Name = "SeedValue"
    SeedVal.Value = time()
    SeedVal.Parent = ReplicatedStorage

    local LastUpdate = time()

    local conn = RunService:BindToSimulation(function(_deltaTime)
		local CurrentTime = time()
		
        if CurrentTime - LastUpdate < SeedSyncService.UpdateInterval then return end

        LastUpdate = CurrentTime
        SeedVal.Value = CurrentTime
    end)
    maid:Track(conn)
    maid:Track(function()
        if SeedVal.Parent then
            SeedVal:Destroy()
        end
    end)
end

return SeedSyncService