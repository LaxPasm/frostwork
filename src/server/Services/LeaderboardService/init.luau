--!strict
--[[
	LeaderboardService - the framework's global leaderboards (Registry:Get("LeaderboardService"), priority 120).

	BACKEND (FGF 1.17.0): one Roblox OrderedDataStore per board, named "LB_{ActiveSeason}_{board}" (for example "LB_S1_Speed"),
	key = tostring(UserId), value = the player's score as a whole number. Until 1.16.8 it was a Firebase Realtime Database over
	HTTP (which nothing uses any more). WHY THE SWAP (owner-approved, 2026-10-29): every refresh
	downloaded the WHOLE board, every player's score, on every server every 60 s, and sorted it in Luau; at 20,000 players that
	is past a free Firebase plan's download cap within hours. An ordered data store sorts on Roblox's side and hands back only
	the top rows, so a read costs the same however big the board gets, and there is no URL, token or HTTP to set up.

	WHAT THAT CHANGES FOR A CALLER:
	  * A read returns at most 100 rows (one GetSortedAsync page): TopEntries above 100 is cut to 100, with one warning.
	  * RANKS ARE KNOWN ONLY INSIDE THE TOP N. GetRank answers a position only for a player in the cached top rows, nil for
	    everyone else. GetScore answers the cached score, else the best this server has written or has pending for that player.
	  * Ordered stores hold integers only. A board may declare Scale (default 1): a score is stored as math.floor(score * Scale)
	    and handed back divided by Scale (Scale 100 keeps hundredths). Never change a board's Scale within a season. Stored
	    values are held in [0, 2^53 - 1]: NaN and negatives become 0, infinity the maximum.
	  * Ordered data stores are PERMANENT: nothing expires and this service never deletes one. A new season (Config.ActiveSeason)
	    reads and writes new stores and leaves the old ones as they were. A bad score has to be removed by hand (RemoveAsync on
	    that store and key, from a server script or Open Cloud).
	  * Every call spends this server's DataStore request budget, which grows with the player count. Writes are UpdateAsync
	    (budget SetIncrementSortedAsync), reads GetSortedAsync (budget GetSortedAsync). A call waits while its budget is nearly
	    used up, so the leaderboards never take the last requests from anything else on the server that uses ordered stores.

	HOW IT RUNS:
	  * SubmitScore keeps each player's BEST in memory (Descending: the larger, Ascending: the smaller) and does not queue a value
	    that is no better than what this server already knows for them. IncrementScore queues a delta. Nothing is written yet.
	  * Every BatchFlushInterval, at once when MaxBatchSize entries are pending, and at shutdown, the pending entries are written
	    one by one, a short pause apart: UpdateAsync(key, keep the better of stored and new). The budget is checked before each
	    write; when it is low the flush stops and the rest stays pending for the next one (never dropped, never sent twice). A
	    failed write stays pending and is retried on later flushes, MaxWriteRetries times in all, then dropped with a warning.
	    Pending entries are keyed by UserId, so a player who has left is still written.
	  * Every RefreshInterval (default 120 s) each board's top rows are read with one GetSortedAsync. A server's FIRST read waits
	    a random 0 to RefreshInterval seconds, so hundreds of servers started together (an update restarts them all) do not read
	    in lockstep for the rest of their lives; a new server's boards are empty until then. The result replaces the cache, fires
	    ListenToUpdate and goes to every client through LeaderboardSync, in the same shapes as before.
	  * A DataStore call that fails is warned about once (then at most every 10 minutes while it keeps failing); the service keeps
	    its last good rows and its pending scores and tries again later. It never throws into the game. In Studio the usual cause
	    is a setting (Enable Studio Access to API Services off), so there the first failure switches the store calls off for the
	    session with ONE warning: the boards stay empty and nothing is written.
	  * Studio and automated test runs use their own season ("S1_Studio" / "S1_Test", Config.ActiveSeason): they never write the
	    live boards.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local HttpService = game:GetService("HttpService")
local DataStoreService = game:GetService("DataStoreService")

local Packages = ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("Packages")
local Registry = require(Packages:WaitForChild("Registry"))
local Signal = require(Packages:WaitForChild("Signal"))

local NetworkBridge = require(ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("NetworkBridge"))
local Config = require(script:WaitForChild("Config"))

export type LeaderboardEntry = {
	UserId: number,
	Score: number,
	DisplayName: string?,
}

export type LeaderboardData = {
	Entries: {LeaderboardEntry},
	ByUserId: {[number]: number},
	LastRefresh: number,
	Config: Config.LeaderboardConfigEntry,
}

-- A score waiting for the next flush, in STORED units (already multiplied by the board's Scale and floored). Best is the
-- SubmitScore value (the better of everything queued), Add the sum of IncrementScore deltas, Tries the failed writes so far.
type PendingEntry = {
	Best: number?,
	Add: number?,
	Tries: number,
}

local LeaderboardService = {
	Category = "Services",
	Priority = 120,
	_registry = nil :: typeof(Registry)?,
}

-- Limits of the backend: GetSortedAsync hands back at most 100 rows a page, a data store name is at most 50 characters, and
-- 2^53 - 1 is the largest whole number a Luau number holds exactly (ordered stores take integers only).
local MAX_PAGE_SIZE = 100
local MAX_STORE_NAME = 50
local MAX_STORED_VALUE = 9007199254740991
-- Budget left untouched for everything else on this server that uses ordered data stores (Scribe leaderboards, game
-- code): a flush stops while the SetIncrementSortedAsync budget is at or under WRITE_BUDGET_RESERVE, and a read is skipped while
-- the GetSortedAsync budget is at or under READ_BUDGET_RESERVE.
local WRITE_BUDGET_RESERVE = 5
local READ_BUDGET_RESERVE = 1
-- Seconds between two writes of a flush (a trickle, not a burst), and the same while the server shuts down and time is short.
local WRITE_SPACING = 0.1
local CLOSE_WRITE_SPACING = 0.03
-- Shutdown: Roblox gives all BindToClose callbacks 30 s together. The flush gives up after CLOSE_FLUSH_SECONDS, and first waits
-- CLOSE_SETTLE_SECONDS so the game's own BindToClose and PlayerRemoving handlers can submit the last scores.
local CLOSE_FLUSH_SECONDS = 25
local CLOSE_SETTLE_SECONDS = 1
-- A failure that keeps happening on a live server is warned about at most this often (the first one at once).
local WARN_REPEAT_SECONDS = 600
local IS_STUDIO = RunService:IsStudio()

local _cache: {[string]: LeaderboardData} = {}
local _pendingBatch: {[string]: {[number]: PendingEntry}} = {}
local _written: {[string]: {[number]: number}} = {} -- board -> UserId -> what the store held after this server's last write to it (stored units)
local _stores: {[string]: any} = {} -- board -> its OrderedDataStore, opened on first use
local _refreshThread: thread? = nil
local _batchFlushThread: thread? = nil
local _updateSignals: {[string]: any} = {}
local _refreshing: {[string]: boolean} = {} -- boards being read right now (a ForceRefresh during a tick does not read twice)
local _firstRefreshDone = false -- this server's first (jittered) read has started
local _flushing = false
local _flushAgain = false
local _closing = false
local _unavailable = false -- Studio only: a DataStore call failed, so the store calls are off for this session
local _warnedOnce: {[string]: boolean} = {}
local _lastWarnAt: {[string]: number} = {}
local _rng = Random.new()
local _stats = {
	Reads = 0, -- board reads that came back
	ReadFailures = 0,
	ReadsSkipped = 0, -- reads skipped because the GetSortedAsync budget was low (the board kept its rows)
	Writes = 0, -- UpdateAsync calls that went through
	WriteFailures = 0,
	FlushesDeferred = 0, -- flushes stopped early by a low write budget (the rest stayed pending)
	Dropped = 0, -- pending entries given up after MaxWriteRetries failed writes
	SubmitsSkipped = 0, -- SubmitScore values no better than what this server already knew (nothing to write)
}
local REQUEST_COOLDOWN = 10 -- seconds between two answered LeaderboardRequests from one player (2026-10-29)
local _lastRequestAt: {[Player]: number} = {} -- player -> os.clock() of their last answered request

local function DeepCopyTable<T>(source: T): T
	if typeof(source) ~= "table" then
		return source
	end
	local copy = {} :: any
	for key, value in pairs(source :: any) do
		if typeof(value) == "table" then
			copy[key] = DeepCopyTable(value)
		else
			copy[key] = value
		end
	end
	return copy :: T
end

local function WarnOnce(key: string, message: string)
	if _warnedOnce[key] then
		return
	end
	_warnedOnce[key] = true
	warn("[LeaderboardService]: " .. message)
end

-- The first warning of a kind at once, then at most one every WARN_REPEAT_SECONDS while it keeps happening: never one per
-- entry or per tick.
local function WarnThrottled(key: string, message: string)
	local now = os.clock()
	local last = _lastWarnAt[key]
	if last ~= nil and now - last < WARN_REPEAT_SECONDS then
		return
	end
	_lastWarnAt[key] = now
	warn("[LeaderboardService]: " .. message)
end

local function MaxWriteRetries(): number
	local n = (Config :: any).MaxWriteRetries
	return if typeof(n) == "number" and n >= 1 then n else 5
end

local function ScaleOf(entryConfig: any): number
	local scale = if typeof(entryConfig) == "table" then entryConfig.Scale else nil
	if typeof(scale) == "number" and scale > 0 and scale < math.huge then
		return scale
	end
	return 1
end

local function IsAscending(entryConfig: any): boolean
	return typeof(entryConfig) == "table" and entryConfig.SortDirection == "Ascending"
end

-- Is a better than b on this board? (Descending: higher is better; Ascending: lower is better.)
local function IsBetter(a: number, b: number, ascending: boolean): boolean
	if ascending then
		return a < b
	end
	return a > b
end

local function Better(a: number, b: number, ascending: boolean): number
	return if IsBetter(a, b, ascending) then a else b
end

-- A score as the store keeps it: a whole number in [0, MAX_STORED_VALUE] (NaN and negatives 0, infinity the maximum). The
-- 1e-6 stops a score like 12.34 * 100 = 1233.9999999 from being floored a hundredth short.
local function ToStored(score: number, scale: number): number
	if typeof(score) ~= "number" or score ~= score then
		return 0
	end
	local value = math.floor(score * scale + 1e-6)
	if value ~= value or value <= 0 then
		return 0
	end
	return math.min(value, MAX_STORED_VALUE)
end

local function FromStored(value: number, scale: number): number
	if scale == 1 then
		return value
	end
	return value / scale
end

-- The season is part of every name, so Studio ("S1_Studio"), automated tests ("S1_Test") and each season have their own stores.
local function StoreNameOf(boardName: string): string
	return "LB_" .. Config.ActiveSeason .. "_" .. boardName
end

-- How many rows one read asks for: TopEntries, cut to the 100 an ordered data store page can hold (warned once per board).
local function PageSizeOf(boardName: string, entryConfig: any): number
	local top = math.floor(tonumber(entryConfig.TopEntries) or MAX_PAGE_SIZE)
	if top > MAX_PAGE_SIZE then
		WarnOnce(
			"page:" .. boardName,
			("board '%s' asks for TopEntries = %d, but one ordered data store read returns at most %d rows: it shows the top %d"):format(
				boardName,
				top,
				MAX_PAGE_SIZE,
				MAX_PAGE_SIZE
			)
		)
		return MAX_PAGE_SIZE
	end
	return math.max(1, top)
end

-- This server's budget for one request type right now (0 when it cannot be read, so nothing is spent blind).
local function BudgetFor(requestType: Enum.DataStoreRequestType): number
	local ok, budget = pcall(function()
		return DataStoreService:GetRequestBudgetForRequestType(requestType)
	end)
	return if ok and typeof(budget) == "number" then budget else 0
end

-- What a failed DataStore call means. In Studio the usual cause is a setting (Enable Studio Access to API Services is off, or
-- the place is not published), which no retry fixes: the store calls stop for the session with ONE warning and the boards stay
-- empty. On a live server a failure is a hiccup (throttling, an outage): warn rarely, keep the last good rows, try again later.
local function OnStoreError(action: string, boardName: string, err: any)
	if IS_STUDIO then
		if not _unavailable then
			_unavailable = true
			warn(
				("[LeaderboardService]: DataStores failed in Studio (a %s of board '%s': %s). The leaderboards stay empty and write nothing for the rest of this session. To test them, publish the place and turn on Game Settings > Security > Enable Studio Access to API Services."):format(
					action,
					boardName,
					tostring(err)
				)
			)
		end
		return
	end
	WarnThrottled(
		action,
		("a %s of board '%s' failed (%s). The last good rows and every pending score are kept and it is tried again later (this warning repeats at most every %d s)."):format(
			action,
			boardName,
			tostring(err),
			WARN_REPEAT_SECONDS
		)
	)
end

local function GetStore(boardName: string): any
	if _unavailable then
		return nil
	end
	local store = _stores[boardName]
	if store ~= nil then
		return store
	end
	local storeName = StoreNameOf(boardName)
	if #storeName > MAX_STORE_NAME then
		WarnOnce(
			"name:" .. boardName,
			("the data store name '%s' is longer than %d characters, so board '%s' is not read or written. Shorten the board name or Config.ActiveSeason"):format(
				storeName,
				MAX_STORE_NAME,
				boardName
			)
		)
		return nil
	end
	local ok, result = pcall(function()
		return DataStoreService:GetOrderedDataStore(storeName)
	end)
	if not ok then
		OnStoreError("open", boardName, result)
		return nil
	end
	_stores[boardName] = result
	return result
end

-- One GetSortedAsync page ({ { key = "123", value = 4567 }, ... }, best first) -> the cache shape the rest of the service uses.
-- The store has already sorted it, so a row's position is its rank; scores come back divided by the board's Scale.
local function BuildLeaderboardData(page: any, entryConfig: Config.LeaderboardConfigEntry): LeaderboardData
	local entries: {LeaderboardEntry} = {}
	local byUserId: {[number]: number} = {}
	local scale = ScaleOf(entryConfig)

	if typeof(page) == "table" then
		for _, item in ipairs(page) do
			if typeof(item) ~= "table" then
				continue
			end
			local userId = tonumber(item.key)
			local value = item.value
			if userId and typeof(value) == "number" and byUserId[userId] == nil then
				local score = FromStored(value, scale)
				table.insert(entries, {
					UserId = userId,
					Score = score,
					DisplayName = nil,
				})
				byUserId[userId] = score
			end
		end
	end

	return {
		Entries = entries,
		ByUserId = byUserId,
		LastRefresh = os.clock(),
		Config = entryConfig,
	}
end

local function GetPlayerName(userId: number): string
	local player = Players:GetPlayerByUserId(userId)
	if player then
		return player.DisplayName
	end
	return "Unknown"
end

local function RefreshLeaderboard(name: string)
	local entryConfig = Config.Leaderboards[name]
	if not entryConfig or _refreshing[name] then
		return
	end
	local store = GetStore(name)
	if not store then
		return
	end
	-- Reads share this server's GetSortedAsync budget with every other ordered-store reader: when it is low, skip this tick and
	-- keep the old cache (the next tick tries again).
	if BudgetFor(Enum.DataStoreRequestType.GetSortedAsync) <= READ_BUDGET_RESERVE then
		_stats.ReadsSkipped += 1
		return
	end

	-- ONE request for the top rows, however many players the board holds (the old backend downloaded all of them).
	_refreshing[name] = true
	local ascending = IsAscending(entryConfig)
	local pageSize = PageSizeOf(name, entryConfig)
	local success, page = pcall(function()
		return store:GetSortedAsync(ascending, pageSize):GetCurrentPage()
	end)
	_refreshing[name] = nil

	if not success or typeof(page) ~= "table" then
		_stats.ReadFailures += 1
		OnStoreError("read", name, if success then "no page came back" else page)
		return
	end
	_stats.Reads += 1

	local data = BuildLeaderboardData(page, entryConfig)
	_cache[name] = data

	local signal = _updateSignals[name]
	if signal then
		signal:Fire(DeepCopyTable(data))
	end

	local payload = {
		name = name,
		season = Config.ActiveSeason,
		refreshSeconds = Config.RefreshInterval,
		entries = {},
	}

	local topN = math.min(entryConfig.TopEntries, #data.Entries)
	for i = 1, topN do
		local entry = data.Entries[i]
		table.insert(payload.entries, {
			userId = entry.UserId,
			score = entry.Score,
			displayName = GetPlayerName(entry.UserId),
			rank = i,
		})
	end

	NetworkBridge.LeaderboardSync:FireAllClients(name, HttpService:JSONEncode(payload))
end

local function RefreshAll()
	for name, _ in pairs(Config.Leaderboards) do
		task.spawn(RefreshLeaderboard, name)
	end
end

local function CountPending(): number
	local count = 0
	for _, users in pairs(_pendingBatch) do
		for _ in pairs(users) do
			count += 1
		end
	end
	return count
end

-- The best value this server knows a player has on a board (stored units): what the store held after its last write for them
-- (earlier sessions included: UpdateAsync saw the stored value), or the one it has pending. nil when it knows nothing.
local function KnownStored(boardName: string, userId: number, ascending: boolean): number?
	local writtenByUser = _written[boardName]
	local written = if writtenByUser then writtenByUser[userId] else nil
	local users = _pendingBatch[boardName]
	local entry = if users then users[userId] else nil
	local pending = if entry then entry.Best else nil
	if written == nil then
		return pending
	elseif pending == nil then
		return written
	end
	return Better(written, pending, ascending)
end

-- The value a pending entry leaves in the store, given what the store holds (old; nil for a player not on the board yet).
local function ApplyEntry(old: any, entry: PendingEntry, ascending: boolean): number
	local value: number? = if typeof(old) == "number" and old == old then old else nil
	if entry.Add ~= nil then
		value = (value or 0) + entry.Add
	end
	local best = entry.Best
	if best ~= nil then
		value = if value == nil then best else Better(value, best, ascending)
	end
	local result = value or 0
	if result ~= result or result <= 0 then
		return 0
	end
	return math.min(math.floor(result), MAX_STORED_VALUE)
end

-- A write failed: put the entry back. When a newer submit for the same player arrived while the write was out, the failed one
-- is folded into it, so nothing is lost and nothing is sent twice.
local function Requeue(boardName: string, userId: number, entry: PendingEntry, ascending: boolean)
	local users = _pendingBatch[boardName]
	if not users then
		users = {}
		_pendingBatch[boardName] = users
	end
	local newer = users[userId]
	if newer == nil then
		users[userId] = entry
		return
	end
	local failedBest = entry.Best
	if failedBest ~= nil then
		newer.Best = if newer.Best ~= nil then Better(newer.Best, failedBest, ascending) else failedBest
	end
	if entry.Add ~= nil then
		newer.Add = (newer.Add or 0) + entry.Add
	end
	newer.Tries = math.max(newer.Tries, entry.Tries)
end

-- One pass over what is pending now. Returns true when it stopped early (the write budget ran low, the deadline passed, or the
-- store calls are off), with everything it did not reach still pending.
local function FlushPass(deadline: number?): boolean
	-- the work list is taken first: SubmitScore can add entries while a write yields, and a table must not gain keys while
	-- pairs() walks it
	local work: {{ Board: string, UserId: number }} = {}
	for boardName, users in pairs(_pendingBatch) do
		for userId in pairs(users) do
			table.insert(work, { Board = boardName, UserId = userId })
		end
	end

	local failed, dropped = 0, 0
	local lastError: any = nil
	local stopped = false
	for _, item in ipairs(work) do
		local boardName, userId = item.Board, item.UserId
		local users = _pendingBatch[boardName]
		local entry = if users then users[userId] else nil
		if users == nil or entry == nil then
			continue -- written by an earlier pass already
		end
		local entryConfig = Config.Leaderboards[boardName]
		if not entryConfig then
			users[userId] = nil -- the board is not registered any more: there is nothing to write it to
			continue
		end
		if _unavailable or (deadline ~= nil and os.clock() >= deadline) then
			stopped = true
			break
		end
		local store = GetStore(boardName)
		if not store then
			if _unavailable then
				stopped = true
				break
			end
			continue -- this board's store cannot be opened (its name is too long, warned once): its entries wait
		end
		-- the write budget belongs to the whole server: stop while it is low, and the rest stays pending for the next flush
		if BudgetFor(Enum.DataStoreRequestType.SetIncrementSortedAsync) <= WRITE_BUDGET_RESERVE then
			_stats.FlushesDeferred += 1
			stopped = true
			break
		end

		-- out for writing: a SubmitScore during the write starts a fresh entry, and a failed write is folded into it (Requeue)
		users[userId] = nil
		local ascending = IsAscending(entryConfig)
		local committed: number? = nil
		local ok, err = pcall(function()
			store:UpdateAsync(tostring(userId), function(old: any): number
				-- keep the better of stored and new. Roblox may run this more than once (a conflicting write); the last run is stored
				local value = ApplyEntry(old, entry, ascending)
				committed = value
				return value
			end)
		end)
		if ok then
			_stats.Writes += 1
			if committed ~= nil then
				local written = _written[boardName]
				if not written then
					written = {}
					_written[boardName] = written
				end
				written[userId] = committed
			end
		else
			_stats.WriteFailures += 1
			failed += 1
			lastError = err
			entry.Tries += 1
			if entry.Tries >= MaxWriteRetries() then
				_stats.Dropped += 1
				dropped += 1
			else
				Requeue(boardName, userId, entry, ascending)
			end
			if IS_STUDIO then
				OnStoreError("write", boardName, err) -- switches the store calls off for this session, with one warning
			end
		end
		task.wait(if _closing then CLOSE_WRITE_SPACING else WRITE_SPACING)
	end

	-- forget the board tables that are empty now (setting an existing key to nil is safe while pairs() walks the table)
	for boardName, users in pairs(_pendingBatch) do
		if next(users) == nil then
			_pendingBatch[boardName] = nil
		end
	end

	if failed > 0 and not IS_STUDIO then
		WarnThrottled(
			"write",
			("%d leaderboard write(s) failed in one flush (%d given up after %d tries; the rest stay pending and are retried). Last error: %s"):format(
				failed,
				dropped,
				MaxWriteRetries(),
				tostring(lastError)
			)
		)
	end
	return stopped
end

-- Only one flush runs at a time. A flush asked for while one is running (the timer, MaxBatchSize, a player leaving, shutdown)
-- makes the running one do one more pass for what arrived meanwhile.
local function DoFlushBatch(deadline: number?)
	if _flushing then
		_flushAgain = true
		return
	end
	if _unavailable or CountPending() == 0 then
		return
	end
	_flushing = true
	local ok, err = pcall(function()
		repeat
			_flushAgain = false
			local stopped = FlushPass(deadline)
		until stopped or not _flushAgain
	end)
	_flushing = false
	if not ok then
		WarnThrottled("flush", "a flush stopped on an error (" .. tostring(err) .. "); what it had not written stays pending")
	end
end

-- Shutdown: the last scores, and whatever a failed write left, are written for up to CLOSE_FLUSH_SECONDS. Roblox starts every
-- BindToClose callback at once, so this first lets the game's own BindToClose and PlayerRemoving submit their last scores.
local function FlushOnClose()
	_closing = true
	if _unavailable then
		return
	end
	local deadline = os.clock() + CLOSE_FLUSH_SECONDS
	task.wait(CLOSE_SETTLE_SECONDS)
	while os.clock() < deadline and not _unavailable do
		if _flushing then
			task.wait(0.25) -- another flush is running (a player leaving, the game's own BindToClose): let it finish first
		elseif CountPending() == 0 then
			break
		else
			DoFlushBatch(deadline)
			if CountPending() > 0 then
				task.wait(1) -- the budget ran low or writes failed: give the budget a moment to refill, then go on
			end
		end
	end
end

local function RunRefreshLoop()
	-- START JITTER: servers started together (an update restarts all of them) would otherwise read every board in the same
	-- second, every RefreshInterval, for as long as they live. A random first wait spreads them over the whole interval. The
	-- price: a new server shows empty boards until its first read.
	if Config.RefreshInterval > 0 then
		task.wait(_rng:NextNumber(0, Config.RefreshInterval))
	end
	_firstRefreshDone = true
	RefreshAll()
	if Config.RefreshInterval <= 0 then
		return -- 0 = no auto-refresh: the boards were read once, now
	end
	while true do
		task.wait(math.max(Config.RefreshInterval, 1))
		if Config.RefreshInterval <= 0 then
			continue
		end
		RefreshAll()
	end
end

local function RunBatchFlushLoop()
	while true do
		task.wait(math.max(Config.BatchFlushInterval, 1))
		if Config.BatchFlushInterval <= 0 then
			continue
		end
		DoFlushBatch()
	end
end

function LeaderboardService:Init(registry: typeof(Registry), _path: string)
	self._registry = registry

	-- Nothing to check since 1.17.0: no credentials and no HTTP. Each board's store is opened on first use (GetStore), so a
	-- Studio session without API access costs one warning and nothing else.
	for name, entryConfig in pairs(Config.Leaderboards) do
		_cache[name] = {
			Entries = {},
			ByUserId = {},
			LastRefresh = 0,
			Config = entryConfig,
		}
	end
end

function LeaderboardService:Start()
	local maid = Registry:GetMaid(self)

	-- The first read waits a random 0 to RefreshInterval seconds (RunRefreshLoop); with RefreshInterval 0 the boards are read
	-- once, now, and never again.
	_refreshThread = task.spawn(RunRefreshLoop)
	if Config.RefreshInterval > 0 then
		maid:Track(_refreshThread)
	end

	if Config.BatchFlushInterval > 0 then
		_batchFlushThread = task.spawn(RunBatchFlushLoop)
		maid:Track(_batchFlushThread)
	end

	game:BindToClose(FlushOnClose)

	maid:Track(Players.PlayerRemoving:Connect(function(player: Player)
		_lastRequestAt[player] = nil
	end))

	maid:Track(NetworkBridge.LeaderboardRequest.OnServerEvent:Connect(function(player: Player, leaderboardName: string)
		if typeof(leaderboardName) ~= "string" then
			return
		end

		local data = _cache[leaderboardName]
		if not data then
			return
		end

		-- 2026-10-29 (security audit): at most one answer per player every REQUEST_COOLDOWN seconds, and from the CACHE only.
		-- This used to block the reply on a backend read (a Firebase GetAsync, before 1.17.0) while LastRefresh was 0 (the cold-boot race), once per request.
		-- A request before the first refresh lands now gets the empty placeholder; that refresh (spawned by Start) pushes the
		-- real board to every client through LeaderboardSync when it lands.
		local now = os.clock()
		local last = _lastRequestAt[player]
		if last ~= nil and now - last < REQUEST_COOLDOWN then
			return
		end
		_lastRequestAt[player] = now

		local payload = {
			name = leaderboardName,
			season = Config.ActiveSeason,
			refreshSeconds = Config.RefreshInterval,
			entries = {},
		}

		local topN = math.min(data.Config.TopEntries, #data.Entries)
		for i = 1, topN do
			local entry = data.Entries[i]
			table.insert(payload.entries, {
				userId = entry.UserId,
				score = entry.Score,
				displayName = GetPlayerName(entry.UserId),
				rank = i,
			})
		end

		NetworkBridge.LeaderboardSync:FireClient(player, leaderboardName, HttpService:JSONEncode(payload))
	end))
end

function LeaderboardService:RegisterLeaderboard(name: string, entryConfig: Config.LeaderboardConfigEntry)
	assert(typeof(name) == "string" and #name > 0, "[LeaderboardService]: Name must be a non-empty string")
	assert(typeof(entryConfig) == "table", "[LeaderboardService]: Config must be a table")
	assert(
		entryConfig.SortDirection == "Descending" or entryConfig.SortDirection == "Ascending",
		"[LeaderboardService]: SortDirection must be 'Descending' or 'Ascending'"
	)
	assert(
		typeof(entryConfig.TopEntries) == "number" and entryConfig.TopEntries > 0,
		"[LeaderboardService]: TopEntries must be a positive number"
	)
	assert(
		typeof(entryConfig.DisplayName) == "string" and #entryConfig.DisplayName > 0,
		"[LeaderboardService]: DisplayName must be a non-empty string"
	)

	assert(
		entryConfig.Scale == nil
			or (typeof(entryConfig.Scale) == "number" and entryConfig.Scale > 0 and entryConfig.Scale < math.huge),
		"[LeaderboardService]: Scale must be a positive number (or nil for 1)"
	)
	assert(
		#StoreNameOf(name) <= MAX_STORE_NAME,
		"[LeaderboardService]: the data store name '"
			.. StoreNameOf(name)
			.. "' is longer than "
			.. MAX_STORE_NAME
			.. " characters: shorten the board name or the season"
	)

	Config.Leaderboards[name] = entryConfig
	_cache[name] = {
		Entries = {},
		ByUserId = {},
		LastRefresh = 0,
		Config = entryConfig,
	}

	-- Before this server's first read (it waits a random part of RefreshInterval) a new board is simply part of that read; after
	-- it, the board is read now.
	if _firstRefreshDone then
		task.spawn(RefreshLeaderboard, name)
	end
end

--[[ Queue a player's score. The board keeps each player's BEST (Descending: the larger of stored and new; Ascending: the
     smaller), so a worse score never replaces a better one. A value no better than what this server already knows for the
     player (the cached top rows, its last write, what it has pending) is not queued at all: it could not change the store. The
     write happens on the next flush. Returns true when the score is queued or already on the board, false for an unknown board. ]]
function LeaderboardService:SubmitScore(player: Player, leaderboardName: string, score: number): boolean
	assert(player and player:IsDescendantOf(Players), "[LeaderboardService]: Invalid player")
	assert(typeof(leaderboardName) == "string", "[LeaderboardService]: leaderboardName must be a string")
	assert(typeof(score) == "number", "[LeaderboardService]: score must be a number")

	local entryConfig = Config.Leaderboards[leaderboardName]
	if not entryConfig then
		warn("[LeaderboardService]: Attempted to submit to unregistered leaderboard '" .. tostring(leaderboardName) .. "'")
		return false
	end

	local userId = player.UserId
	local ascending = IsAscending(entryConfig)
	local scale = ScaleOf(entryConfig)
	local value = ToStored(score, scale)

	local known = KnownStored(leaderboardName, userId, ascending)
	local cachedData = _cache[leaderboardName]
	local cached = if cachedData then cachedData.ByUserId[userId] else nil
	if cached ~= nil then
		local cachedStored = ToStored(cached, scale)
		known = if known == nil then cachedStored else Better(known, cachedStored, ascending)
	end
	if known ~= nil and not IsBetter(value, known, ascending) then
		_stats.SubmitsSkipped += 1
		return true
	end

	local users = _pendingBatch[leaderboardName]
	if not users then
		users = {}
		_pendingBatch[leaderboardName] = users
	end
	local entry = users[userId]
	if entry then
		entry.Best = if entry.Best ~= nil then Better(entry.Best, value, ascending) else value
	else
		users[userId] = { Best = value, Tries = 0 }
	end

	if CountPending() >= Config.MaxBatchSize then
		task.spawn(DoFlushBatch)
	end

	return true
end

--[[ Add a delta to a player's score (lifetime totals). The delta is scaled like a score and added ON THE STORE'S SIDE when the
     flush writes it (UpdateAsync: stored + delta), so two servers adding to the same player never overwrite each other. The
     total never goes below 0. ]]
function LeaderboardService:IncrementScore(player: Player, leaderboardName: string, delta: number): boolean
	assert(player and player:IsDescendantOf(Players), "[LeaderboardService]: Invalid player")
	assert(typeof(leaderboardName) == "string", "[LeaderboardService]: leaderboardName must be a string")
	assert(typeof(delta) == "number", "[LeaderboardService]: delta must be a number")

	local entryConfig = Config.Leaderboards[leaderboardName]
	if not entryConfig then
		warn("[LeaderboardService]: Attempted to increment unregistered leaderboard '" .. tostring(leaderboardName) .. "'")
		return false
	end

	local step = delta * ScaleOf(entryConfig)
	if step ~= step then
		return false -- NaN
	end
	step = math.clamp(math.round(step), -MAX_STORED_VALUE, MAX_STORED_VALUE)
	if step == 0 then
		return true
	end

	local userId = player.UserId
	local users = _pendingBatch[leaderboardName]
	if not users then
		users = {}
		_pendingBatch[leaderboardName] = users
	end
	local entry = users[userId]
	if entry then
		entry.Add = math.clamp((entry.Add or 0) + step, -MAX_STORED_VALUE, MAX_STORED_VALUE)
	else
		users[userId] = { Add = step, Tries = 0 }
	end

	if CountPending() >= Config.MaxBatchSize then
		task.spawn(DoFlushBatch)
	end

	return true
end

function LeaderboardService:GetLeaderboard(leaderboardName: string): LeaderboardData?
	local data = _cache[leaderboardName]
	if not data then
		return nil
	end
	return DeepCopyTable(data)
end

function LeaderboardService:GetTop(leaderboardName: string, count: number): {LeaderboardEntry}
	local data = _cache[leaderboardName]
	if not data then
		return {}
	end

	local result: {LeaderboardEntry} = {}
	count = math.max(0, math.min(count, #data.Entries))
	for i = 1, count do
		table.insert(result, DeepCopyTable(data.Entries[i]))
	end
	return result
end

--[[ The player's 1-based position on the board, ONLY when they are inside the cached top rows (TopEntries, at most 100:
     one ordered data store page). Anyone else gets nil, even with a score on the board: since 1.17.0 the service reads only
     the top N (before, it downloaded the whole Firebase board and could rank everyone). ]]
function LeaderboardService:GetRank(player: Player, leaderboardName: string): number?
	if not player:IsDescendantOf(Players) then
		return nil
	end

	local data = _cache[leaderboardName]
	if not data then
		return nil
	end

	local userId = player.UserId
	for rank, entry in ipairs(data.Entries) do
		if entry.UserId == userId then
			return rank
		end
	end

	return nil
end

--[[ The player's score on the board as far as this server knows. The cached top rows know only the top N, so for anyone else
     it is the value the store held after this server's last write for them (earlier sessions included) or the value it has
     pending, whichever is better; nil when it knows nothing. ]]
function LeaderboardService:GetScore(player: Player, leaderboardName: string): number?
	if not player:IsDescendantOf(Players) then
		return nil
	end

	local data = _cache[leaderboardName]
	if not data then
		return nil
	end

	local cached = data.ByUserId[player.UserId]
	local ascending = IsAscending(data.Config)
	local known = KnownStored(leaderboardName, player.UserId, ascending)
	if known == nil then
		return cached
	end
	local knownScore = FromStored(known, ScaleOf(data.Config))
	if cached == nil then
		return knownScore
	end
	return Better(cached, knownScore, ascending)
end

function LeaderboardService:ForceRefresh(leaderboardName: string?)
	if leaderboardName then
		task.spawn(RefreshLeaderboard, leaderboardName)
	else
		RefreshAll()
	end
end

--[[ Write everything pending now and return once it has been tried. If a flush is already running (the timer, MaxBatchSize,
     another caller) that one makes one more pass for what is pending now and this call waits for it (at most 30 s). What the
     write budget did not reach stays pending for the next flush. ]]
function LeaderboardService:FlushBatch()
	DoFlushBatch()
	local waitUntil = os.clock() + 30
	while _flushing and os.clock() < waitUntil do
		task.wait(0.1)
	end
end

--[[ The currently active season. Read-only accessor: rotation happens by
     bumping Config.ActiveSeason (a deliberate restart op, not a hot swap -
     each board's ordered data store "LB_{season}_{board}" is opened once, on
     first use, so a runtime change to the config value is picked up on the
     next server boot), and the value rides every sync payload so boards can
     display it. ]]
function LeaderboardService:GetActiveSeason(): string
	return Config.ActiveSeason
end

--[[ Counters for health checks and the dev menu (1.17.0): reads, writes, failures and skips so far, what is pending now,
     whether the store calls are off (Studio), the season, and this server's current budget for the two request types used. ]]
function LeaderboardService:GetStats(): {[string]: any}
	local stats: {[string]: any} = table.clone(_stats) :: any
	stats.Pending = CountPending()
	stats.Unavailable = _unavailable
	stats.Season = Config.ActiveSeason
	stats.ReadBudget = BudgetFor(Enum.DataStoreRequestType.GetSortedAsync)
	stats.WriteBudget = BudgetFor(Enum.DataStoreRequestType.SetIncrementSortedAsync)
	return stats
end

function LeaderboardService:ListenToUpdate(leaderboardName: string, callback: (LeaderboardData) -> ()): any
	if not _updateSignals[leaderboardName] then
		_updateSignals[leaderboardName] = Signal()
	end
	return _updateSignals[leaderboardName]:Connect(callback)
end

function LeaderboardService:GetRegisteredLeaderboards(): {string}
	local names: {string} = {}
	for name in pairs(Config.Leaderboards) do
		table.insert(names, name)
	end
	return names
end

return LeaderboardService
