--!strict
--[[
	PlayerData — Frostwork Game Framework Scribe v2.7.0 data facade.

	Constructs the game's single Scribe bundle from `ReplicatedStorage.GameStorage.Data.PlayerDataConfig`
	(when present) or `Frostwork Storage.PlayerDataConfig`, and exposes the shared Server/Client
	API, plain default template, dot-path helpers, and player lifecycle hooks.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local FrostworkStorage = script.Parent
local Packages = FrostworkStorage:WaitForChild("Packages")
local Scribe = require(Packages:WaitForChild("Scribe")) :: any

export type Connection = {
	Connected: boolean,
	Disconnect: (self: any) -> (),
}

local function noopConnection(): Connection
	local conn: any
	conn = {
		Connected = false,
		Disconnect = function(self: any)
			if self ~= nil then
				self.Connected = false
			end
			conn.Connected = false
		end,
	}
	return conn
end

local function deepClone(value: any): any
	if type(value) ~= "table" then
		return value
	end
	local out = {}
	for k, v in pairs(value) do
		out[k] = deepClone(v)
	end
	return out
end

local function stripMarkers(value: any): any
	if type(value) ~= "table" then
		return value
	end
	local markerKind = rawget(value, "__scribeMarker")
	if markerKind ~= nil then
		if
			markerKind == "ArrayOf"
			or markerKind == "DictOf"
			or markerKind == "SetOf"
			or markerKind == "MapOf"
			or markerKind == "Flags"
		then
			return {}
		end
		return stripMarkers(rawget(value, "Default"))
	end
	local out = {}
	for k, child in pairs(value) do
		out[k] = stripMarkers(child)
	end
	return out
end

local function deepMerge(target: { [any]: any }, extra: { [any]: any })
	for k, v in pairs(extra) do
		if type(v) == "table" and type(target[k]) == "table" then
			deepMerge(target[k], v)
		else
			target[k] = deepClone(v)
		end
	end
end

local function deepFreeze(value: any): any
	if type(value) ~= "table" then
		return value
	end
	for _, child in pairs(value) do
		if type(child) == "table" then
			deepFreeze(child)
		end
	end
	if not table.isfrozen(value) then
		table.freeze(value)
	end
	return value
end

local function resolveConfigModule(): ModuleScript
	local gameStorage = ReplicatedStorage:FindFirstChild("GameStorage")
	local dataFolder = if gameStorage then gameStorage:FindFirstChild("Data") else nil
	local customConfig = if dataFolder then dataFolder:FindFirstChild("PlayerDataConfig") else nil
	if customConfig and customConfig:IsA("ModuleScript") then
		return customConfig
	end
	return FrostworkStorage:WaitForChild("PlayerDataConfig") :: ModuleScript
end

local configExport = require(resolveConfigModule()) :: any
local cfg: { [string]: any } = if type(configExport) == "function" then configExport(Scribe) else configExport

local isServer = RunService:IsServer()
local isRunning = RunService:IsRunning()
local isRunningServer = isServer and isRunning
local isStudio = RunService:IsStudio()

local isMcpTest = false
if isStudio and isServer then
	isMcpTest = game:GetService("ServerScriptService"):FindFirstChild("__MCP_TestRunner") ~= nil
end

local resolvedMode: string = if isMcpTest
	then "Mock"
	else (cfg.Mode or (if isStudio and cfg.StudioSaves == false then "Mock" else "Live"))

local resolvedStoreName: string = if isStudio and type(cfg.StudioStoreName) == "string" and cfg.StudioStoreName ~= ""
	then cfg.StudioStoreName
	else tostring(cfg.StoreName or "FrostworkPlayerData_v1")

local resolvedKeyPrefix: string = if type(cfg.ProfileKeyPrefix) == "string"
	then cfg.ProfileKeyPrefix
	else "PlayerData_"

local plainTemplate = stripMarkers(cfg.Template)
if type(cfg.PlainDefaults) == "table" then
	deepMerge(plainTemplate, cfg.PlainDefaults)
end
if type(cfg.PlainTemplateOverride) == "table" then
	deepMerge(plainTemplate, cfg.PlainTemplateOverride)
end
local frozenPlainTemplate = deepFreeze(plainTemplate)

local initFailedPlayers: { [Player]: string } = {}
if isRunningServer then
	Players.PlayerRemoving:Connect(function(leaving: Player)
		initFailedPlayers[leaving] = nil
	end)
end
local initListeners: { any } = {}
local leavingListeners: { any } = {}

local PASSTHROUGH_SCRIBE_KEYS = {
	"ServerStore",
	"Exchangeable",
	"Transport",
	"TransportChannel",
	"Migrations",
	"ImportLegacyData",
	"MigrationConcurrency",
	"SaveInterval",
	"LoadFailurePolicy",
	"LoadTimeout",
	"EraseJoinTimeout",
	"VersionAheadPolicy",
	"KickOnSessionEnd",
	"LoadFailureMessage",
	"LegacyImportFailureMessage",
	"MigrationFailureMessage",
	"VersionAheadMessage",
	"SchemaFailureMessage",
	"RateLimitedMessage",
	"ErasingMessage",
	"SessionEndMessage",
	"SessionStolenMessage",
	"SessionInterruptedMessage",
	"Leaderboards",
	"PeriodReset",
	"Products",
	"RetiredProducts",
	"Passes",
	"Perks",
	"OwnReceipts",
	"PurchaseLog",
	"GiftCooldown",
	"GiftMaxPending",
	"GiftIntentTTL",
	"PurchaseIdTTL",
	"MaxProcessedPurchaseIds",
	"MaxReceiptHistoryBytes",
	"PurchaseClaimTTL",
	"MaxPurchaseClaims",
	"AllowDuplicateGifts",
	"NoGiftIntentPolicy",
	"Economy",
	"CommandRateLimit",
	"RequestTimeout",
	"MaxInboundBytes",
	"MaxInboundRetainedBytes",
	"MaxOutboundBytes",
	"MaxInboundFrameRate",
	"BoundsPolicy",
	"WipeGuardPolicy",
	"SchemaPolicy",
	"BudgetPolicy",
	"WipeGuardShrinkRatio",
	"LogLevel",
	"LogRingLevel",
	"LogRingSize",
	"StatusThresholds",
	"Banner",
	"StudioHook",
}

local scribeOptions: { [string]: any } = {
	Template = cfg.Template,
}

if type(cfg.ScribeOptions) == "table" then
	for _, key in ipairs(PASSTHROUGH_SCRIBE_KEYS) do
		if cfg.ScribeOptions[key] ~= nil then
			scribeOptions[key] = cfg.ScribeOptions[key]
		end
	end
end

for _, key in ipairs(PASSTHROUGH_SCRIBE_KEYS) do
	if cfg[key] ~= nil then
		scribeOptions[key] = cfg[key]
	end
end

if isServer then
	scribeOptions.ProfileStoreIndex = resolvedStoreName
	scribeOptions.ProfileKeyPrefix = resolvedKeyPrefix
	scribeOptions.Mode = resolvedMode
end

if isRunningServer then
	scribeOptions.OnPlayerInit = function(player: Player, rawData: { [string]: any }, isNewProfile: boolean, migrationCtx: any)
		initFailedPlayers[player] = nil

		if type(cfg.OnPlayerInit) == "function" then
			local ok, initOk, reason = pcall(cfg.OnPlayerInit, player, rawData, isNewProfile, migrationCtx)
			if not ok or initOk == false then
				local errMsg = tostring(if not ok then initOk else (reason or "migration-failed"))
				initFailedPlayers[player] = errMsg
				warn(("[PlayerData] OnPlayerInit failed for %s (%d): %s"):format(player.Name, player.UserId, errMsg))
				if player.Parent == Players then
					player:Kick("We couldn't update your data to this version of the game. Please rejoin!")
				end
				return false, errMsg
			end
		end

		for _, listener in ipairs(table.clone(initListeners)) do
			if listener.Connected then
				local ok, err = pcall(listener._fn, player, rawData, isNewProfile, migrationCtx)
				if not ok then
					warn(("[PlayerData] Init hook errored for %s: %s"):format(player.Name, tostring(err)))
				end
			end
		end
		return true
	end

	scribeOptions.OnPlayerLeaving = function(player: Player, treeAccessor: any, reason: string)
		if initFailedPlayers[player] ~= nil then
			return
		end

		if type(cfg.OnPlayerLeaving) == "function" then
			local ok, err = pcall(cfg.OnPlayerLeaving, player, treeAccessor, reason)
			if not ok then
				warn(("[PlayerData] cfg.OnPlayerLeaving errored for %s: %s"):format(player.Name, tostring(err)))
			end
		end

		for _, listener in ipairs(table.clone(leavingListeners)) do
			if listener.Connected then
				local ok, err = pcall(listener._fn, player, treeAccessor, reason)
				if not ok then
					warn(("[PlayerData] OnPlayerLeaving callback errored for %s: %s"):format(player.Name, tostring(err)))
				end
			end
		end
	end
end

local bundle = Scribe(scribeOptions)

local PlayerData = {}

PlayerData.Scribe = Scribe
PlayerData.Server = bundle.Server
PlayerData.Client = bundle.Client
PlayerData.Template = frozenPlainTemplate
PlayerData.Mode = resolvedMode
PlayerData.StoreName = resolvedStoreName
PlayerData.KeyPrefix = resolvedKeyPrefix

function PlayerData.IsMock(): boolean
	return resolvedMode ~= "Live"
end

function PlayerData.IsReady(player: Player?): boolean
	if isRunningServer then
		return typeof(player) == "Instance"
			and player:IsA("Player")
			and initFailedPlayers[player] == nil
			and bundle.Server.GetState(player) == "Ready"
	end
	return bundle.Client.IsReady() == true
end

function PlayerData.TryGet(player: Player): any?
	if not isRunningServer then
		return nil
	end
	if not PlayerData.IsReady(player) then
		return nil
	end
	local ok, tree = pcall(bundle.Server.Get, player)
	if ok then
		return tree
	end
	return nil
end

function PlayerData.WaitForData(player: Player?, timeout: number?): (any?, string?)
	if isRunningServer then
		if typeof(player) ~= "Instance" or not player:IsA("Player") then
			return nil, "invalid-player"
		end
		local tree, reason = bundle.Server.WaitForData(player, timeout)
		if initFailedPlayers[player] ~= nil then
			return nil, "migration-failed"
		end
		return tree, reason
	end
	local ok = bundle.Client.WaitForData(timeout)
	if ok then
		return bundle.Client, nil
	end
	return nil, "timeout"
end

local function stepChildSegment(curr: any, seg: string | number): any?
	if curr == nil then
		return nil
	end
	if type(seg) == "string" then
		local num = tonumber(seg)
		if num ~= nil and tostring(num) == seg then
			local okGet, curVal = pcall(curr.Get)
			if okGet and type(curVal) == "table" and curVal[seg] == nil and (curVal[num] ~= nil or #curVal > 0) then
				local okNum, numNode = pcall(curr.Child, num)
				if okNum and numNode ~= nil then
					return numNode
				end
			end
		end
	end
	local ok, nextNode = pcall(function()
		return curr.Child(seg)
	end)
	if ok and nextNode ~= nil then
		return nextNode
	end
	if type(seg) == "string" then
		local num = tonumber(seg)
		if num ~= nil then
			local okNum, numNode = pcall(function()
				return curr.Child(num)
			end)
			if okNum and numNode ~= nil then
				return numNode
			end
		end
	end
	return nil
end

function PlayerData.Resolve(rootAccessor: any, path: string | { string | number }): any?
	if rootAccessor == nil then
		return nil
	end
	if path == "" or path == "." then
		return rootAccessor
	end

	local curr = rootAccessor
	if type(path) == "string" then
		for _, seg in ipairs(string.split(path, ".")) do
			if seg ~= "" then
				curr = stepChildSegment(curr, seg)
				if curr == nil then
					return nil
				end
			end
		end
		return curr
	elseif type(path) == "table" then
		for _, seg in ipairs(path) do
			if seg ~= "" then
				curr = stepChildSegment(curr, seg)
				if curr == nil then
					return nil
				end
			end
		end
		return curr
	end

	return nil
end

function PlayerData.GetPath(player: Player, path: string | { string | number }): any
	local tree = PlayerData.TryGet(player)
	local node = PlayerData.Resolve(tree, path)
	if node == nil then
		return nil
	end
	local ok, value = pcall(function()
		return node.Get()
	end)
	return if ok then value else nil
end

function PlayerData.ClonePath(player: Player, path: string | { string | number }): any
	local tree = PlayerData.TryGet(player)
	local node = PlayerData.Resolve(tree, path)
	if node == nil then
		return nil
	end
	local ok, value = pcall(function()
		return node.Clone()
	end)
	return if ok then value else nil
end

function PlayerData.SetPath(player: Player, path: string | { string | number }, value: any): boolean
	local tree = PlayerData.TryGet(player)
	local node = PlayerData.Resolve(tree, path)
	if node == nil then
		return false
	end
	local ok = pcall(function()
		node.Set(value)
	end)
	return ok
end

function PlayerData.OnPlayerReady(callback: (player: Player, tree: any) -> ()): Connection
	if not isRunningServer then
		return noopConnection()
	end

	local firedFor: { [Player]: boolean } = {}
	local playerAddedConn: RBXScriptConnection? = nil
	local playerRemovingConn: RBXScriptConnection? = nil
	local conn: any
	conn = {
		Connected = true,
		Disconnect = function(self: any)
			if self ~= nil then
				self.Connected = false
			end
			conn.Connected = false
			if playerAddedConn then
				playerAddedConn:Disconnect()
				playerAddedConn = nil
			end
			if playerRemovingConn then
				playerRemovingConn:Disconnect()
				playerRemovingConn = nil
			end
			table.clear(firedFor)
		end,
	}

	local function watchPlayer(p: Player)
		if not conn.Connected or firedFor[p] then
			return
		end
		if PlayerData.IsReady(p) then
			local tree = PlayerData.TryGet(p)
			if tree ~= nil then
				firedFor[p] = true
				task.spawn(callback, p, tree)
				return
			end
		end
		task.spawn(function()
			local tree = PlayerData.WaitForData(p)
			if conn.Connected and not firedFor[p] and tree ~= nil and PlayerData.IsReady(p) and p.Parent == Players then
				firedFor[p] = true
				callback(p, tree)
			end
		end)
	end

	playerRemovingConn = Players.PlayerRemoving:Connect(function(leaving: Player)
		firedFor[leaving] = nil
	end)
	playerAddedConn = Players.PlayerAdded:Connect(watchPlayer)
	for _, p in ipairs(Players:GetPlayers()) do
		watchPlayer(p)
	end

	return conn
end

function PlayerData.OnPlayerInit(callback: (player: Player, rawData: { [string]: any }, isNewProfile: boolean, migrationCtx: any) -> ()): Connection
	if not isRunningServer then
		return noopConnection()
	end

	local entry: any
	entry = {
		Connected = true,
		_fn = callback,
		Disconnect = function(self: any)
			if self ~= nil then
				self.Connected = false
			end
			entry.Connected = false
			local idx = table.find(initListeners, entry)
			if idx ~= nil then
				table.remove(initListeners, idx)
			end
		end,
	}
	table.insert(initListeners, entry)
	return entry
end

function PlayerData.OnPlayerLeaving(callback: (player: Player, tree: any, reason: string) -> ()): Connection
	if not isRunningServer then
		return noopConnection()
	end

	local entry: any
	entry = {
		Connected = true,
		_fn = callback,
		Disconnect = function(self: any)
			if self ~= nil then
				self.Connected = false
			end
			entry.Connected = false
			local idx = table.find(leavingListeners, entry)
			if idx ~= nil then
				table.remove(leavingListeners, idx)
			end
		end,
	}
	table.insert(leavingListeners, entry)
	return entry
end

function PlayerData.ClientReady(callback: (clientData: any) -> ()): Connection
	if isRunningServer then
		return noopConnection()
	end

	local conn: any
	conn = {
		Connected = true,
		Disconnect = function(self: any)
			if self ~= nil then
				self.Connected = false
			end
			conn.Connected = false
		end,
	}

	if bundle.Client.IsReady() then
		task.spawn(function()
			if conn.Connected then
				callback(bundle.Client)
			end
		end)
	else
		task.spawn(function()
			while conn.Connected and not bundle.Client.IsReady() do
				if bundle.Client.WaitForData(60) then
					break
				end
			end
			if conn.Connected and bundle.Client.IsReady() then
				callback(bundle.Client)
			end
		end)
	end

	return conn
end

return PlayerData
