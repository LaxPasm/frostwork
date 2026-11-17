--!strict
--[[
	FriendslistAppearance (FGF package) - dress Humanoid rigs in the avatars of real users: by default the friends of
	a player, for NPC crowds, tourists and visitors that look like people you know. Works on any rig with a Humanoid:
	a plain R15 or R6 rig you dropped in Studio (Rig Builder), a cloned template, or a generated avatar.

	WHO CAN DRESS WHAT (measured on a real client, 2026-10-13):
	  * The SERVER can dress any rig in the DataModel, and every player sees it.
	  * A CLIENT can only dress a rig it created itself (a clone it made of a template or of a rig in Workspace, or one
	    from Players:CreateHumanoidModelFromDescriptionAsync). On a rig the server owns it gets "Humanoid::
	    ApplyDescription() can only be called by the backend server"; ApplyToRig then returns false at once. Use a
	    client-made rig to show each player THEIR OWN friends.
	  * The rig must be in the DataModel ("DataModel was not available" otherwise); ApplyToRig waits Config.RigWaitSeconds.
	  * Players:GetHumanoidDescriptionFromUserIdAsync has no engine cache (about 70 ms on every call, a new instance
	    each time), so one description per UserId is kept here and one request is shared by callers asking at once.
	  * Accessories are on the rig when ApplyDescriptionAsync returns; no extra wait is needed.

	SCALE. A rig keeps the scale it had (Model:GetScale()) unless options.Scale is given. The rig is dressed at
	scale 1 and scaled back afterwards, because the parts a description adds come in unscaled. It is dressed with the
	Humanoid's AutomaticScalingEnabled ON, so Roblox sets HipHeight for the new legs (a rig stands on its feet, also an
	unanchored one). With ResetBodyScale (default true) the friend's height/width/depth/head scales are set to 1 and
	AutomaticScalingEnabled is turned off afterwards, so every rig of one size looks the same size and a later ScaleTo
	sticks; false keeps the friend's own proportions (and automatic scaling on).

	API. Module calls work with a colon or a dot. The "local list" is the local player's friends (client only).
	  Dressing
	  :ApplyToRig(rig, userId, options?) -> boolean     yields. rig: a Model with a Humanoid, or the Humanoid.
	        options: a number (the scale) or { Scale: number?, ResetBodyScale: boolean?,
	        Verification: Enum.AssetTypeVerification?, Modify: ((description, userId, rig) -> ())? }
	  :GetDescription(userId) -> HumanoidDescription?    yields; a fresh copy every call (safe to change)
	  :GetName(userId) -> string?                        display name of anyone on a loaded list
	  The local list (client)
	  :Init(options?)   start loading it (once; the calls below start it too). options.Prefetch overrides Config.Prefetch
	  :IsReady()  :WaitUntilReady(timeout?)  :FriendCount()  :GetFriendUserId(index?)  (nil index = round robin)
	  :ApplyNextFriend(rig, options?) -> (userId?, dressed)
	  Lists (any side)
	  .ForUser(userId, options?) -> AvatarList    the friends of ANY user (the server passes a player's UserId); kept
	  .FromUserIds(userIds, options?) -> AvatarList   any set of users: group members, top players, a fixed cast
	  .Forget(userId)                              drop a ForUser list (e.g. on PlayerRemoving); descriptions stay cached
	  AvatarList: :IsReady() :WaitUntilReady(t) :Count() :Ids() :Get(index?) :Random(rng?) :Add(userId, name?)
	              :Remove(userId) :ApplyNext(rig, options?) :ApplyRandom(rig, options?, rng?)
	  Extending
	  .Config                       defaults, change before use (see CONFIG); Config.FetchDescription and
	                                Config.FetchFriends replace where descriptions and friend lists come from
	                                (outfits, a test stub, another source)
	  :AddModifier(fn) -> remove    fn(description, userId, rig) runs on every description before it is applied
	                                (strip accessories, a team colour, a costume); errors are caught and warned
	  :OnDressed(fn) -> remove      fn(rig, userId, dressed) after every ApplyToRig (a name tag, an effect)
	  .GetStats() -> { Requests, CacheHits, Cached, Failed, Lists }
]]

local Players = game:GetService("Players")

local LOG = "[FriendslistAppearance] "

export type ApplyOptions = {
	Scale: number?,
	ResetBodyScale: boolean?,
	Verification: Enum.AssetTypeVerification?,
	Modify: ((HumanoidDescription, number, Model) -> ())?,
}
export type Friend = { Id: number, Name: string? }

-- ============================================================
-- CONFIG (change before use)
-- ============================================================

local Config = {
	Prefetch = 8, -- descriptions fetched ahead when a list loads, one a frame
	FailRetrySeconds = 60, -- a UserId whose avatar failed is not asked for again sooner
	RigWaitSeconds = 2, -- how long ApplyToRig waits for the rig to enter the DataModel
	ApplyAttempts = 3, -- tries of ApplyDescriptionAsync (not repeated when the client may not dress the rig)
	ApplyRetryDelay = 0.5,
	MaxCached = 400, -- descriptions kept; past this the oldest is dropped
	ResetBodyScale = true, -- see SCALE
	Verification = Enum.AssetTypeVerification.Default,
	-- Where a user's avatar comes from. Yields; return nil (or error) when there is none.
	FetchDescription = function(userId: number): HumanoidDescription?
		return Players:GetHumanoidDescriptionFromUserIdAsync(userId)
	end,
	-- Where a user's friend list comes from. Yields; may error.
	FetchFriends = function(userId: number): { Friend }
		local out: { Friend } = {}
		local pages = Players:GetFriendsAsync(userId)
		while true do
			for _, entry in ipairs(pages:GetCurrentPage()) do
				table.insert(out, { Id = entry.Id, Name = entry.DisplayName or entry.Username })
			end
			if pages.IsFinished then
				break
			end
			pages:AdvanceToNextPageAsync()
		end
		return out
	end,
}

-- ============================================================
-- Descriptions: one cache for every list
-- ============================================================

local cache: { [number]: HumanoidDescription } = {}
local cacheOrder: { number } = {}
local failedAt: { [number]: number } = {}
local inflight: { [number]: { thread } } = {}
local warned: { [number]: boolean } = {}
local names: { [number]: string } = {}
local stats = { Requests = 0, CacheHits = 0, Failed = 0 }
local modifiers: { (HumanoidDescription, number, Model) -> () } = {}
local dressedHandlers: { (Model, number, boolean) -> () } = {}

local function validId(userId: any): boolean
	return typeof(userId) == "number" and userId > 0 and userId == math.floor(userId)
end

local function remember(userId: number, description: HumanoidDescription)
	if cache[userId] == nil then
		table.insert(cacheOrder, userId)
		while #cacheOrder > Config.MaxCached do
			local oldest = table.remove(cacheOrder, 1)
			if oldest then
				cache[oldest] = nil
			end
		end
	end
	cache[userId] = description
end

-- The cached description (never handed out: callers get a Clone). One request per UserId at a time; anyone asking
-- meanwhile waits for that request instead of starting another.
local function fetch(userId: number): HumanoidDescription?
	local hit = cache[userId]
	if hit then
		stats.CacheHits += 1
		return hit
	end
	local failed = failedAt[userId]
	if failed and os.clock() - failed < Config.FailRetrySeconds then
		return nil
	end
	local waiting = inflight[userId]
	if waiting then
		table.insert(waiting, coroutine.running())
		return coroutine.yield()
	end
	local queue: { thread } = {}
	inflight[userId] = queue
	stats.Requests += 1
	local ok, result = pcall(Config.FetchDescription, userId)
	local description: HumanoidDescription? = nil
	if ok and typeof(result) == "Instance" and result:IsA("HumanoidDescription") then
		description = result
		remember(userId, result)
		failedAt[userId] = nil
	else
		stats.Failed += 1
		failedAt[userId] = os.clock()
		if not warned[userId] then
			warned[userId] = true
			warn(LOG .. ("no avatar for UserId %d: %s"):format(userId, tostring(result)))
		end
	end
	inflight[userId] = nil
	for _, thread in ipairs(queue) do
		task.spawn(thread, description)
	end
	return description
end

-- ============================================================
-- Dressing a rig
-- ============================================================

local function readOptions(value: any): ApplyOptions
	if typeof(value) == "number" then
		return { Scale = value }
	end
	if typeof(value) == "table" then
		return value :: ApplyOptions
	end
	return {}
end

-- A Model and its Humanoid from either.
local function resolveRig(target: any): (Model?, Humanoid?)
	if typeof(target) ~= "Instance" then
		return nil, nil
	end
	if target:IsA("Humanoid") then
		local parent = target.Parent
		local model: Model? = if parent and parent:IsA("Model") then parent :: Model else nil
		return model, target :: Humanoid
	end
	if target:IsA("Model") then
		return target :: Model, target:FindFirstChildOfClass("Humanoid")
	end
	return nil, nil
end

local function scaleRig(rig: Model, scale: number)
	if rig.Parent and math.abs(rig:GetScale() - scale) > 1e-4 then
		local ok, err = pcall(function()
			rig:ScaleTo(scale)
		end)
		if not ok then
			warn(LOG .. ("could not scale %s to %s: %s"):format(rig.Name, tostring(scale), tostring(err)))
		end
	end
end

local function notify(rig: Model, userId: number, dressed: boolean)
	for _, handler in ipairs(dressedHandlers) do
		task.spawn(handler, rig, userId, dressed)
	end
end

local function apply(target: any, userId: any, optionsValue: any): boolean
	local rig, humanoid = resolveRig(target)
	if not rig then
		warn(LOG .. "ApplyToRig needs a Model with a Humanoid, or the Humanoid; got " .. tostring(target))
		return false
	end
	local options = readOptions(optionsValue)
	local finalScale = options.Scale or rig:GetScale()
	if not humanoid then
		warn(LOG .. "no Humanoid in " .. rig:GetFullName())
		scaleRig(rig, finalScale)
		notify(rig, userId, false)
		return false
	end
	local base = if validId(userId) then fetch(userId) else nil
	if not base then
		scaleRig(rig, finalScale)
		notify(rig, userId, false)
		return false
	end
	-- the fetch may have yielded: the rig must be (or soon be) in the DataModel
	local deadline = os.clock() + Config.RigWaitSeconds
	while not rig:IsDescendantOf(game) and os.clock() < deadline do
		task.wait()
	end
	if not rig:IsDescendantOf(game) then
		warn(LOG .. ("%s is not in the DataModel, so UserId %d's avatar was not applied"):format(rig.Name, userId))
		notify(rig, userId, false)
		return false
	end
	-- a copy, so the cached description is never changed
	local description = base:Clone()
	local resetScale = if options.ResetBodyScale == nil then Config.ResetBodyScale else options.ResetBodyScale
	if resetScale then
		description.HeightScale = 1
		description.WidthScale = 1
		description.DepthScale = 1
		description.HeadScale = 1
	end
	for _, modifier in ipairs(modifiers) do
		local ok, err = pcall(modifier, description, userId, rig)
		if not ok then
			warn(LOG .. "a modifier failed: " .. tostring(err))
		end
	end
	if options.Modify then
		local ok, err = pcall(options.Modify, description, userId, rig)
		if not ok then
			warn(LOG .. "options.Modify failed: " .. tostring(err))
		end
	end
	-- dress at scale 1 (the parts a description adds come in unscaled), then scale back
	scaleRig(rig, 1)
	-- dress with automatic scaling ON, so Roblox works out HipHeight for the new body. With it off, the old HipHeight
	-- stays and a friend with shorter legs floats (measured: 0.65 studs above the floor once physics settles).
	humanoid.AutomaticScalingEnabled = true
	local verification = options.Verification or Config.Verification
	local ok, err = false, nil :: any
	for attempt = 1, math.max(1, Config.ApplyAttempts) do
		ok, err = pcall(function()
			humanoid:ApplyDescriptionAsync(description, verification)
		end)
		if ok or not rig:IsDescendantOf(game) then
			break
		end
		if string.find(tostring(err), "backend server", 1, true) then
			warn(LOG .. "a client can only dress a rig it created itself (clone it first), or dress it on the server")
			break
		end
		if attempt < Config.ApplyAttempts then
			task.wait(Config.ApplyRetryDelay)
		end
	end
	if not ok then
		warn(LOG .. ("could not dress %s as UserId %d: %s"):format(rig.Name, userId, tostring(err)))
	end
	-- with ResetBodyScale, automatic scaling goes off again so it can never undo the ScaleTo below
	if resetScale then
		humanoid.AutomaticScalingEnabled = false
	end
	scaleRig(rig, finalScale)
	notify(rig, userId, ok)
	return ok
end

-- ============================================================
-- Avatar lists
-- ============================================================

local AvatarList = {}
AvatarList.__index = AvatarList

type AvatarListData = {
	Owner: number, -- the user whose friends these are (0 for FromUserIds)
	_ids: { number },
	_ready: boolean,
	_next: number,
	_prefetch: number,
}
export type AvatarList = typeof(setmetatable({} :: AvatarListData, AvatarList))
export type FriendList = AvatarList -- the earlier name

local lists: { [number]: AvatarList } = {}

local function newList(owner: number, prefetch: number?, ready: boolean): AvatarList
	local data: AvatarListData = { Owner = owner, _ids = {}, _ready = ready, _next = 0, _prefetch = prefetch or Config.Prefetch }
	return setmetatable(data, AvatarList)
end

local function prefetchFirst(list: AvatarList)
	for i = 1, math.min(list._prefetch, #list._ids) do
		fetch(list._ids[i])
		task.wait()
	end
end

local function loadFriends(list: AvatarList)
	local ok, result = pcall(Config.FetchFriends, list.Owner)
	if ok and typeof(result) == "table" then
		for _, friend in ipairs(result) do
			if validId(friend.Id) then
				table.insert(list._ids, friend.Id)
				if friend.Name then
					names[friend.Id] = friend.Name
				end
			end
		end
	else
		warn(LOG .. ("could not load UserId %d's friends: %s"):format(list.Owner, tostring(result)))
	end
	list._ready = true
	prefetchFirst(list)
end

local function friendsOf(userId: any, prefetch: number?): AvatarList
	if not validId(userId) then
		return newList(0, prefetch, true) -- not a real user (a Studio test player): an empty, ready list
	end
	local list = lists[userId]
	if not list then
		list = newList(userId, prefetch, false)
		lists[userId] = list
		task.spawn(loadFriends, list)
	end
	return list
end

function AvatarList.IsReady(self: AvatarList): boolean
	return self._ready
end

function AvatarList.WaitUntilReady(self: AvatarList, timeout: number?): boolean
	local deadline = os.clock() + (timeout or math.huge)
	while not self._ready and os.clock() < deadline do
		task.wait()
	end
	return self._ready
end

function AvatarList.Count(self: AvatarList): number
	return #self._ids
end

function AvatarList.Ids(self: AvatarList): { number }
	return table.clone(self._ids)
end

-- A UserId: index 1..Count (clamped), or with no index the next one in turn (the one after it is fetched in the
-- background, so a crowd dresses without waits).
function AvatarList.Get(self: AvatarList, index: number?): number?
	local count = #self._ids
	if count == 0 then
		return nil
	end
	if index ~= nil then
		return self._ids[math.clamp(math.floor(index), 1, count)]
	end
	self._next = self._next % count + 1
	local ahead = self._ids[self._next % count + 1]
	if ahead and cache[ahead] == nil and inflight[ahead] == nil then
		task.spawn(fetch, ahead)
	end
	return self._ids[self._next]
end

function AvatarList.Random(self: AvatarList, rng: Random?): number?
	local count = #self._ids
	if count == 0 then
		return nil
	end
	local i = if rng then rng:NextInteger(1, count) else math.random(1, count)
	return self._ids[i]
end

function AvatarList.Add(self: AvatarList, userId: number, name: string?)
	if validId(userId) and not table.find(self._ids, userId) then
		table.insert(self._ids, userId)
		if name then
			names[userId] = name
		end
	end
end

function AvatarList.Remove(self: AvatarList, userId: number)
	local i = table.find(self._ids, userId)
	if i then
		table.remove(self._ids, i)
		if self._next >= i then
			self._next = math.max(self._next - 1, 0)
		end
	end
end

-- The next user onto the rig: (their UserId, or nil when the list is empty; whether the rig was dressed).
function AvatarList.ApplyNext(self: AvatarList, rig: any, options: any): (number?, boolean)
	local userId = self:Get()
	if userId == nil then
		return nil, false
	end
	return userId, apply(rig, userId, options)
end

function AvatarList.ApplyRandom(self: AvatarList, rig: any, options: any, rng: Random?): (number?, boolean)
	local userId = self:Random(rng)
	if userId == nil then
		return nil, false
	end
	return userId, apply(rig, userId, options)
end

-- ============================================================
-- Module API
-- ============================================================

local FriendslistAppearance = { Config = Config }

local localList: AvatarList? = nil

-- Accept both Module.F(x) and Module:F(x): drops the module itself from the front of the arguments.
local function args(...: any): ...any
	local first = ...
	if first == FriendslistAppearance then
		return select(2, ...)
	end
	return ...
end

local function theLocalList(options: { Prefetch: number? }?): AvatarList
	local list = localList
	if list then
		return list
	end
	local player = Players.LocalPlayer
	if not player then
		warn(LOG .. "the local list is the LOCAL player's friends, so it is client only; on the server use FriendslistAppearance.ForUser(player.UserId)")
		list = newList(0, nil, true)
	else
		list = friendsOf(player.UserId, options and options.Prefetch)
	end
	localList = list
	return list
end

function FriendslistAppearance.Init(...: any)
	local options = args(...)
	theLocalList(options)
end

function FriendslistAppearance.IsReady(...: any): boolean
	return theLocalList():IsReady()
end

function FriendslistAppearance.WaitUntilReady(...: any): boolean
	local timeout = args(...)
	return theLocalList():WaitUntilReady(timeout)
end

function FriendslistAppearance.FriendCount(...: any): number
	return theLocalList():Count()
end

function FriendslistAppearance.GetFriendUserId(...: any): number?
	local index = args(...)
	return theLocalList():Get(index)
end

function FriendslistAppearance.ApplyNextFriend(...: any): (number?, boolean)
	local rig, options = args(...)
	return theLocalList():ApplyNext(rig, options)
end

function FriendslistAppearance.GetName(...: any): string?
	local userId = args(...)
	return names[userId]
end

function FriendslistAppearance.GetDescription(...: any): HumanoidDescription?
	local userId = args(...)
	local description = if validId(userId) then fetch(userId) else nil
	return if description then description:Clone() else nil
end

function FriendslistAppearance.ApplyToRig(...: any): boolean
	local rig, userId, options = args(...)
	return apply(rig, userId, options)
end

function FriendslistAppearance.ForUser(...: any): AvatarList
	local userId, options = args(...)
	return friendsOf(userId, options and options.Prefetch)
end

function FriendslistAppearance.FromUserIds(...: any): AvatarList
	local userIds, options = args(...)
	local list = newList(0, options and options.Prefetch, true)
	for _, userId in ipairs(userIds or {}) do
		list:Add(userId)
	end
	task.spawn(prefetchFirst, list)
	return list
end

function FriendslistAppearance.Forget(...: any)
	local userId = args(...)
	lists[userId] = nil
	if localList and localList.Owner == userId then
		localList = nil
	end
end

-- fn(description, userId, rig) runs on every description before it is applied. Returns a function that removes it.
function FriendslistAppearance.AddModifier(...: any): () -> ()
	local fn = args(...)
	table.insert(modifiers, fn)
	return function()
		local i = table.find(modifiers, fn)
		if i then
			table.remove(modifiers, i)
		end
	end
end

-- fn(rig, userId, dressed) after every ApplyToRig. Returns a function that removes it.
function FriendslistAppearance.OnDressed(...: any): () -> ()
	local fn = args(...)
	table.insert(dressedHandlers, fn)
	return function()
		local i = table.find(dressedHandlers, fn)
		if i then
			table.remove(dressedHandlers, i)
		end
	end
end

function FriendslistAppearance.GetStats(...: any): { [string]: number }
	local listCount = 0
	for _ in pairs(lists) do
		listCount += 1
	end
	return { Requests = stats.Requests, CacheHits = stats.CacheHits, Cached = #cacheOrder, Failed = stats.Failed, Lists = listCount }
end

return FriendslistAppearance
