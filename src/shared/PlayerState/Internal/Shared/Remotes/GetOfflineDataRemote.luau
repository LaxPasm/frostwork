--!strict

local Players = game:GetService("Players")

local Registry = require(script.Parent.Registry)

local REMOTE_NAME = "GetOfflineData"

-- FGF 1.16.5: this remote lets a CLIENT ask the server for another player's saved data, and for an offline player every call is a
-- DataStore read. It is OFF unless the game opts in. To opt in, a server script sets a function in the config:
--     require(ReplicatedStorage["Frostwork Storage"].PlayerState.PlayerStateConfig).Server.OfflineDataRemote = {
--         Authorize = function(player: Player, userId: number): boolean ... end, -- e.g. staff only
--     }
-- Even then a player gets at most one answer per MIN_SECONDS_BETWEEN_CALLS. The server API PlayerState.GetOfflineData(userId) is unchanged.
--
-- FGF 1.16.6:
--  * the answer is a COPY without the server-only roots (PlayerStateConfig.Server.ServerOnlyRoots, "Server" always) and the runtime-only roots
--    (RuntimeNonPersistentRoots, "session" and the leaderboard roots always), so an authorized client never sees economy or anti-cheat data;
--  * the per-player limit is keyed by UserId in a plain table and removed when the player leaves (a weak Player key can be dropped if Roblox
--    recycles the Instance wrapper, which would hand that player a fresh limit);
--  * the config is type-checked before it is indexed, and nothing that goes wrong inside the handler reaches the caller's InvokeServer;
--  * a server-wide cap on reads of players who are NOT in this server (each is a DataStore read). Default MaxOfflineReadsPerMinute = 30; a game
--    can set OfflineDataRemote.MaxOfflineReadsPerMinute (1 to 600). Reads of players in this server are not counted.
local MIN_SECONDS_BETWEEN_CALLS = 1
local MAX_USER_ID = 2 ^ 53
local DEFAULT_OFFLINE_READS_PER_MINUTE = 30
local MAX_OFFLINE_READS_PER_MINUTE = 600

local lastCallAt: { [number]: number } = {}
local leaveConnection: RBXScriptConnection? = nil
local offlineBucket: { tokens: number?, at: number } = { tokens = nil, at = 0 }
local warnedHandlerError = false

local function _ServerConfig(): { [any]: any }?
	local requireOk, config = pcall(function()
		return require(script.Parent.Parent.Parent.Parent.PlayerStateConfig) :: any
	end)
	if not requireOk or type(config) ~= "table" then
		return nil
	end
	local serverConfig = (config :: any).Server
	if type(serverConfig) ~= "table" then
		return nil
	end
	return serverConfig
end

-- The game's own settings table, or nil when the game has not opted in.
local function _Settings(serverConfig: { [any]: any }): { [any]: any }?
	local settings = serverConfig.OfflineDataRemote
	if type(settings) ~= "table" then
		return nil
	end
	return settings
end

local function _Authorize(settings: { [any]: any }, player: Player, userId: number): boolean
	local authorize = settings.Authorize
	if type(authorize) ~= "function" then
		return false
	end

	local ok, allowed = pcall(authorize, player, userId)
	return ok and allowed == true
end

local function _IsInThisServer(userId: number): boolean
	for _, player in Players:GetPlayers() do
		if player.UserId == userId then
			return true
		end
	end
	return false
end

-- One server-wide bucket for reads of players who are not here: burst = a minute's worth, refilled evenly.
local function _TakeOfflineRead(settings: { [any]: any }, now: number): boolean
	local configured = settings.MaxOfflineReadsPerMinute
	local perMinute = DEFAULT_OFFLINE_READS_PER_MINUTE
	if type(configured) == "number" and configured == configured and configured >= 1 then
		perMinute = math.min(configured, MAX_OFFLINE_READS_PER_MINUTE)
	end

	local tokens = offlineBucket.tokens
	if tokens == nil then
		tokens = perMinute
	else
		tokens = math.min(perMinute, tokens + (now - offlineBucket.at) * perMinute / 60)
	end
	offlineBucket.at = now
	if tokens < 1 then
		offlineBucket.tokens = tokens
		return false
	end
	offlineBucket.tokens = tokens - 1
	return true
end

-- A copy of the save without the roots a client must never see.
local function _ClientCopy(dataUtils: any, serverConfig: { [any]: any }, data: any): any?
	if type(data) ~= "table" then
		return nil
	end
	local roots: { string } = {}
	for _, root in dataUtils.ResolveServerOnlyRoots(serverConfig.ServerOnlyRoots) do
		table.insert(roots, root)
	end
	for _, root in dataUtils.ResolveRuntimeNonPersistentRoots(serverConfig.RuntimeNonPersistentRoots) do
		table.insert(roots, root)
	end
	return dataUtils.CloneWithoutRoots(data, roots)
end

local function _Handle(playerState: any, dataUtils: any, player: Player, userId: unknown): any?
	if typeof(userId) ~= "number" then
		return nil
	end

	local id = userId :: number
	if id ~= id or id <= 0 or id >= MAX_USER_ID or id % 1 ~= 0 then
		return nil
	end

	local now = os.clock()
	local key = player.UserId
	local last = lastCallAt[key]
	if last and now - last < MIN_SECONDS_BETWEEN_CALLS then
		return nil
	end
	lastCallAt[key] = now

	local serverConfig = _ServerConfig()
	if serverConfig == nil then
		return nil
	end
	local settings = _Settings(serverConfig)
	if settings == nil or not _Authorize(settings, player, id) then
		return nil
	end

	if not _IsInThisServer(id) and not _TakeOfflineRead(settings, now) then
		return nil
	end

	return _ClientCopy(dataUtils, serverConfig, playerState.GetOfflineData(id))
end

local OfflineDataRemote = {}

function OfflineDataRemote.SetupServer(playerState: any): ()
	-- required here and not at module scope: the client requires this module too and never needs it
	local dataUtils = require(script.Parent.Parent.Parent.Server.DataUtils) :: any

	if leaveConnection then
		leaveConnection:Disconnect()
	end
	leaveConnection = Players.PlayerRemoving:Connect(function(player: Player)
		lastCallAt[player.UserId] = nil
	end)

	Registry.BindRemoteFunction(REMOTE_NAME, function(player: Player, userId: unknown): any?
		-- the Registry does not pcall handlers: nothing that goes wrong in here may reach the caller's InvokeServer
		local ok, reply = pcall(_Handle, playerState, dataUtils, player, userId)
		if ok then
			return reply
		end
		if not warnedHandlerError then
			warnedHandlerError = true
			warn("[PlayerState] GetOfflineData remote: the handler failed and answered nil: " .. tostring(reply))
		end
		return nil
	end)
end

function OfflineDataRemote.Invoke(userId: number): any?
	return Registry.InvokeRemoteFunction(REMOTE_NAME, userId)
end

return OfflineDataRemote
