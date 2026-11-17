--!strict

export type LeaderboardConfigEntry = {
	DisplayName: string,
	SortDirection: "Descending" | "Ascending",
	TopEntries: number,
	-- Optional, default 1. An ordered data store holds WHOLE numbers only, so a score is stored as math.floor(score * Scale) and
	-- handed back divided by Scale: Scale 100 keeps hundredths. Never change it within a season (bump ActiveSeason instead):
	-- the numbers already stored would be read with the wrong divisor.
	Scale: number?,
}

return {
	--[[ BACKEND (FGF 1.17.0): Roblox OrderedDataStores, one per board, named "LB_{ActiveSeason}_{board}" (for example
	     "LB_S1_Speed"), key = the player's UserId, value = their score as a whole number. Nothing to configure: no URL, no
	     token, no HTTP. (Before 1.17.0 it was a Firebase Realtime Database; FirebaseUrl, AuthToken and BasePath are gone.)
	     A read returns the TOP TopEntries rows of a board and never more than 100, so a rank is known only inside those rows.
	     In Studio the stores need Game Settings > Security > Enable Studio Access to API Services; without it the boards stay
	     empty with one warning. ]]

	--[[ SEASON VERSIONING. Every board of this game lives in its own ordered data store "LB_{ActiveSeason}_{board}", so
	     rotating to a new season is a ONE-LINE change: bump ActiveSeason here and every leaderboard starts reading and writing
	     fresh stores. Ordered data stores are PERMANENT: an old season's stores are never deleted or expired, only no longer
	     read. Names are free-form strings ("S1", "S2", "S2026Q3", ...) but the whole store name must stay within 50 characters
	     (keep the season short); keep them stable within a season or the boards start empty. The active season is also stamped
	     into every sync payload so world boards can display it. ]]

	--[[ STUDIO AND AUTOMATED TEST RUNS HAVE THEIR OWN SEASON, so they never write the live board (SaF Developer 2, 2026-10-13):
	     "S1" on a live server, "S1_Studio" for a developer pressing Play, "S1_Test" when ServerScriptService.__MCP_TestRunner
	     exists (the same marker the profile store uses). Bump the base to "S2" for a new season. ]]
	ActiveSeason = (function(): string
		local base = "S1"
		if not game:GetService("RunService"):IsStudio() then
			return base
		end
		if game:GetService("ServerScriptService"):FindFirstChild("__MCP_TestRunner") then
			return base .. "_Test"
		end
		return base .. "_Studio"
	end)(),

	-- Global auto-refresh interval (seconds). Set to 0 to disable (each board is then read once, when the server starts).
	-- Each refresh is ONE GetSortedAsync per board (the top rows only, whatever the board's size). The first one on a server
	-- waits a random 0 to RefreshInterval seconds, so servers started together do not read in lockstep.
	RefreshInterval = 120,

	-- Batch flush interval (seconds). How often pending score updates are written to the ordered data stores (one UpdateAsync
	-- per pending player and board, a short pause apart, while the server's write budget lasts).
	-- Set to 0 to disable auto-flush (you must call LeaderboardService:FlushBatch() manually; shutdown still flushes).
	BatchFlushInterval = 30,

	-- Maximum pending updates across all leaderboards before forced flush
	MaxBatchSize = 100,

	-- A write that fails stays pending and is tried again on later flushes, this many times in all; then it is dropped with a
	-- warning (the next better score of that player queues a fresh one).
	MaxWriteRetries = 5,

	-- Leaderboard definitions
	-- Example:
	-- Leaderboards = {
	-- 	GlobalKills = {
	-- 		DisplayName = "Global Kills",
	-- 		SortDirection = "Descending",
	-- 		TopEntries = 100, -- at most 100 (one ordered data store page)
	-- 		Scale = 1, -- optional: 100 stores hundredths
	-- 	},
	-- } :: {[string]: LeaderboardConfigEntry},
	Leaderboards = {

	} :: {[string]: LeaderboardConfigEntry},
}
