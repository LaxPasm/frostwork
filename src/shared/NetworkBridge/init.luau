--!strict

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")

-- // Packages Import
local Packages = FrostworkStorage:WaitForChild("Packages")
local QuickNet = require(Packages:WaitForChild("QuickNet"))

local QuickNetData = QuickNet.Data
local CustomPayloads = require(script:WaitForChild("CustomPayloads"))

--[[
	NetworkBridge — game-facing networking facade over QuickNet.

	ALL remote events are declared here. Do not create ad-hoc RemoteEvents in
	services or controllers.

	Constraints:
		* Names must be globally unique — QuickNet errors on duplicates.
		* Hard cap of 255 events per game.
		* Never declare an event conditionally.
		* Set a rate limit deliberately — client input is untrusted by default.

	Example pattern:
		local data = QuickNet.Data
		-- NetworkBridge.MyEvent = QuickNet:register("MyEvent", data.NumberU8, data.String)
		--								  :SetRateLimit(10, 1)
]]
local NetworkBridge = {
	-- // Frostwork — Per-player settings
	SettingsSync = QuickNet:register("SettingsSync", QuickNetData.StringLong),
	SettingsSet = QuickNet:register("SettingsSet", QuickNetData.String, QuickNetData.String):SetRateLimit(10, 1),
	SettingsRequest = QuickNet:register("SettingsRequest"):SetRateLimit(5, 1),

	-- // Frostwork — Custom leaderboards (LeaderboardService)
	LeaderboardSync = QuickNet:register("LeaderboardSync", QuickNetData.String, QuickNetData.StringLong),
	LeaderboardRequest = QuickNet:register("LeaderboardRequest", QuickNetData.String):SetRateLimit(5, 1),

	-- // Frostwork — Server-pushed notification toasts
	-- FireClient(player, message, type, duration, style) — see NotificationController
	Notification = QuickNet:register("Notification", QuickNetData.String, QuickNetData.String, QuickNetData.NumberU8, QuickNetData.String),

	-- // Frostwork — Tool Equip Authority Sync (FGF 1.10+)
	ToolEquip = QuickNet:register("ToolEquip", QuickNetData.String, QuickNetData.NumberU16):SetRateLimit(30, 1),
	ToolEquipState = QuickNet:register("ToolEquipState", QuickNetData.String, QuickNetData.NumberU16),

	-- // Frostwork — Game pass ownership (MarketService / MarketController)
	MarketOwnsGamePass = QuickNet:register("MarketOwnsGamePass", QuickNetData.NumberF64):Response(QuickNetData.Boolean):SetRateLimit(5, 1),

	-- // Frostwork — Analytics (AnalyticsService / AnalyticsController)
	AnalyticsFunnelStep = QuickNet:register("AnalyticsFunnelStep", QuickNetData.String, QuickNetData.String):SetRateLimit(5, 1),

	-- ========================================================================
	--  Game Events (declare your project's QuickNet events below)
	-- ========================================================================
}

return NetworkBridge
