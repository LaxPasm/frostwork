--!strict
--[[
	DefaultData — the player data template for Frostwork.

	Adding a key here adds it to every profile (reconciled on load).

	Root choice decides replication, configured in PlayerStateConfig:
		* normal roots ............ save AND replicate to the owning client
		* "Server" (ServerOnlyRoots) ... saves, NEVER replicates. Economy
		  internals, receipt history, and anti-cheat state live here.
		* "session" (RuntimeNonPersistentRoots) ... replicates, never saves,
		  resets on leave.
]]
return {
	SchemaVersion = 1,

	-- Example primary currency (saved + replicated to owner).
	Cash = 0,

	-- Server-only data. Saves normally, but NEVER replicates to clients.
	Server = {
		Analytics = {
			Onboarding = {},
		},
		-- Owned by MarketService: PurchaseId -> os.time() of each developer product already granted.
		ProcessedReceipts = {},
		-- Reserved for Frostwork Addons (Server.Addons.<Addon>).
		Addons = {},
	},

	-- Non-persistent data. Replicates to the owning client, resets on leave.
	session = {},

	-- Settings storage (managed by SettingsService).
	Settings = {},
}
