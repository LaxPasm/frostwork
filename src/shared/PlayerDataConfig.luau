--!strict
--[[
	PlayerDataConfig — Stock Frostwork Game Framework Scribe v2.7.0 data schema & store configuration.

	Games may override this file without editing Frostwork Storage by placing their own
	ModuleScript at `ReplicatedStorage.GameStorage.Data.PlayerDataConfig` exporting
	`return function(Scribe: any): { [string]: any }`.
]]

return function(Scribe: any): { [string]: any }
	return {
		StoreName = "FrostworkPlayerData_v1",
		StudioStoreName = "FrostworkPlayerData_v1_Studio",
		StudioSaves = true,
		ProfileKeyPrefix = "PlayerData_",

		Template = {
			Cash = Scribe.Number(0, { Min = 0 }),
			Settings = {},
			Server = Scribe.ServerOnly({
				Analytics = {
					Onboarding = {},
				},
				ProcessedReceipts = {},
				Addons = {},
			}),
			session = Scribe.Session({}),
		},
	}
end
