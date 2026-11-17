-- // Live Config Service
-- // Updates Global Configurations, and force refreshes connected systems

-- # STRUCTURE #
--[[
-    ## Server Sided
    1. Master Service(This script)
    2. Config Scripts, can be refreshed, send signals, etc.
     ## Client Sided
    1. Controller Reciever(Recieves changes from server)
    2. Config Scripts
     ## Replicated Storage
    1. Global Methods; keeps signals, refreshing, and usage code the same for server and client configs
]]

-- // Game Services Import
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

-- // Packages Import
local Packages = ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("Packages")

local LCS = {
    Category = "Services",
    Priority = 110,
    DebugEnabled = false,
}

function LCS:Init()
    
end

return LCS