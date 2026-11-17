--!strict
--[[
	PlayerStateConfig - Configuration settings for PlayerState system
	
	Documentation: https://playerstate.netlify.app/setup.html#playerstateconfig-module
--]]

-- Libraries
local DefaultData = require(script.Parent.DefaultData)

local Config = {
	Server = {
		Profile = {
			-- Unique key for ProfileStore data identification
			Key = "PlayerData",
			
			-- Data template/structure (automatically pulled from DefaultData)
			Template = DefaultData,
		},

		-- Shared, non-persistent data replicated to every client in this server.
		-- Example:
		-- SharedSession = {
		--     round = {
		--         phase = "Waiting",
		--         endsAt = 0,
		--     },
		-- },
		SharedSession = {
			round = {
				phase = "Waiting",
				endsAt = 0,
			},
		},
		
		DataStore = {
			--[[ This game's own keyspace, off the framework default
			     (FGF_PlayerData_v1). Renaming after real players have saved is
			     a migration, not an edit, so settle it before launch.

			     Bump the _v suffix only for a deliberate wipe. It abandons every
			     existing profile rather than migrating it. ]]
			Name = "FGF_PlayerData_v1",

			--[[ "Testing" replaces profileStore with profileStore.Mock - writes go
			     to memory and die with the server. Anything else uses the real
			     DataStore on LIVE servers.

			     Switch to "Production" deliberately, when the game should save.
			     STUDIO never uses the live store by default:
			       * pressing Play saves to a SEPARATE store, Name .. StudioStoreSuffix
			         (StudioSaves true), so your progress carries between your own
			         playtests while live players and your live profile stay untouched.
			       * automated test runs (the Weppy MCP harness, recognised by the script
			         ServerScriptService[TestRunnerMarker]) always use mock data: they
			         give, hatch, spend and reload profiles on purpose.
			     ProfileStore holds a session lock per profile, so the same user cannot
			     be loaded in two servers at once; a rejoin immediately after leaving
			     may wait on the old lock. ]]
			-- Switched to "Production" on 2026-10-12 with the owner's OK ("Yes, switch it on"): live servers save.
			Scope = "Testing",

			-- Owner 2026-10-12: "i need it to save for me too". Studio playtests (not automated tests) save
			-- to the separate store below. false = Studio playtests use throwaway mock data again.
			StudioSaves = true,
			StudioStoreSuffix = "_Studio", -- the Studio store is "FGF_PlayerData_v1_Studio"
			TestRunnerMarker = "__MCP_TestRunner", -- present in ServerScriptService only during an automated test run

			-- true makes Studio playtests load and save the LIVE profile (to inspect real data). Leave false.
			StudioUsesRealData = false,
		},

		-- Check documentation migration instructions for info
		LegacyDataStore = {
			enabled = false,
			store = "OldStore",
			strategy = "Auto", -- Auto | Overwrite | KeepNew | Manual | ContinuousOverwrite
			keys = {
				"{UserId}",
				"PlayerData_{UserId}",
			},
			advanced = {
				scope = nil,
				marker = {
					path = "_Migration.LegacyDataStoreV1",
					writeOnNoData = true,
				},
				payload = {
					mode = "auto", -- auto | profileStore
				},
				manual = {
					transform = nil, -- function(legacyData, template, player) -> table
				},
				fetch = {
					custom = nil, -- function(keyCandidates, userId, player) -> payload, keyUsed
				},
			},
		},

		-- Allows you to load another user's data profile in Studio for debugging purposes
		ViewedUser = {
			-- Studio-only debug profile override:
			-- 0 = disabled, any other value loads that user's profile key in Studio
			ViewedUserId = 0,

			-- If true, blocks all data mutation APIs while viewing another user's data
			ReadOnly = true,
		},

		-- If it will remove fields not in template during data reconciliation
		CleanExtraFields = false,

		-- On (FGF 1.10 default): Get/GetPath/GetFromDict return deep COPIES of tables, and a table you write is copied
		-- on the way in. Off, they hand out the profile's own tables: editing one changes saved data without
		-- replicating it, which was a standing trap. GetAll() always returns the live table (fast read-only scans).
		-- Cost: one deep copy per table read or write; only big tables read every frame would notice.
		AutoCloneTables = true,

		-- How long to wait for player data to load before timing out (in seconds)
		DataWaitTimeout = 10,

		RuntimeNonPersistentRoots = {
			"session",
			"_LeaderboardRanks",
			"_Leaderboards",
			"_Leaderboard",
		},

		ServerOnlyRoots = {
			"Server",
		},

		-- Batch processing settings
		BatchDelay = 0.03,      -- Seconds to wait before processing batch (lower = faster, higher = more efficient)
		BatchSize = 20,         -- Auto-flush batch when this many operations are queued
		MaxCacheSize = 1000,    -- Maximum number of cached path keys

		Leaderboard = {
			Enabled = false,

			-- DataStore name for leaderboards
			DataStoreName = "PlayerState_Leaderboards",

			-- Which data fields should have leaderboards (auto-updated when values change)
			TrackedStats = {
				"Cash",
				-- Add stat names here to create leaderboards
				-- Examples: "Cash", "Stats.Wins"
			},

			-- How often to refresh each player's rank and top-100 list from DataStores (seconds, min 60)
			SyncInterval = 60,
			-- Full leaderboard write sweep (seconds): every online player × tracked stats. 0 = off; min 60 when enabled. Join, stat changes, leave, and shutdown still update scores.
			FullLeaderboardWriteInterval = 600,
			UpdateOnPlayerLeave = true,
		},
	},
	
	Client = {
		-- How long to cache values (in seconds)
		CacheDuration = 0.1,
		
		-- How often to clean up expired cache entries (in seconds)  
		CacheCleanupInterval = 30,
		
		-- Maximum number of cached values before cleanup
		MaxCacheSize = 1000,
		
		-- Maximum number of cached path strings before cleanup
		MaxPathCacheSize = 1000,

		-- On (FGF 1.10 default): Get/GetPath/GetFromDict return deep copies, so editing a result cannot desync
		-- the local mirror. GetAll() still returns the live replica data.
		AutoCloneTables = true,
	},
}

return Config 