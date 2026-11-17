--!strict

-- // Game Services Import
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

-- // Packages Import
local Packages = ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("Packages")
local Registry = require(Packages:WaitForChild("Registry"))

local PermissionsService = {
    Category = "Services",
    Priority = 100,
    DebugEnabled = true,

    Whitelist = {
        -- Add developer UserIds and group rank rules here to grant the DeveloperPermissions tag (F3 debug gate).
        PlayerIDs = {},

        -- -1 to -6 are the players of a Studio "local server" test (Player1..Player6). They count ONLY inside Studio, never in a live server.
        StudioPlayerIDs = {-1,-2,-3,-4,-5,-6},

        GroupPermissions = {}
    }
}

local function IsDebugEnabled()
    return RunService:IsStudio() or PermissionsService.DebugEnabled
end

function PermissionsService:IsPlayerWhitelisted(Player: Player)
    for _, id in ipairs(PermissionsService.Whitelist.PlayerIDs) do
        if id == Player.UserId then
            return true
        end
    end
    if RunService:IsStudio() then
        for _, id in ipairs(PermissionsService.Whitelist.StudioPlayerIDs) do
            if id == Player.UserId then
                return true
            end
        end
    end

    -- Group rules: each group id maps to a list of accepted ranks, where an entry is an exact rank number or
    -- a NumberRange (inclusive). Studio test players (negative UserIds) belong to no group.
    if Player.UserId <= 0 then
        return false
    end
    for GroupID, Entries in PermissionsService.Whitelist.GroupPermissions do
        local ok, Rank = pcall(function()
            return Player:GetRankInGroupAsync(GroupID)
        end)
        if ok and typeof(Rank) == "number" then
            local list = if typeof(Entries) == "table" then Entries else { Entries }
            for _, Entry in list do
                if typeof(Entry) == "NumberRange" then
                    if Rank >= Entry.Min and Rank <= Entry.Max then
                        return true
                    end
                elseif Rank == Entry then
                    return true
                end
            end
        end
    end

    return false
end

-- Group lookups yield, so this always runs in its own thread (never inside Init).
local function TagIfWhitelisted(Player: Player)
    if PermissionsService:IsPlayerWhitelisted(Player) and Player.Parent then
        Player:AddTag("DeveloperPermissions")
        Player:SetAttribute("DeveloperPermissions", true)
    end
end

function PermissionsService:Init()
    if IsDebugEnabled() then
        for _, player in ipairs(Players:GetPlayers()) do
            task.spawn(TagIfWhitelisted, player)
        end

        Registry:GetMaid(self):Track(Players.PlayerAdded:Connect(function(Player)
            task.spawn(TagIfWhitelisted, Player)
        end))

    end
end

return PermissionsService