--!strict
--[[
	ToolEquipService
	====================================================================
	Server-authority workaround for tool equipping.

	Under Roblox server authority, equipping a Tool on the client (Backpack -> Character) does not replicate to
	the server. The client counterpart, ToolEquipController, tells this service which tool it now holds and
	this service makes the server character match, so other players see it and game code (a bat swing, a held
	fossil) finds it.

	PROTOCOL (FGF 1.10; the old per-action events were "very spotty")
	  client -> ToolEquip(toolName, seq)       the tool the client holds NOW ("" = none), seq counts up
	  server -> ToolEquipState(held, seq)      what the server character holds; sent after applying a request,
	                                           and whenever something else changes it (seq = newest applied)
	  * State, not actions: a lost or late message cannot leave the two sides disagreeing about which tool is
	    out, because the newest message carries the whole answer.
	  * Only the newest request is applied (stale ones are ignored, several in one frame collapse to the last),
	    and nothing is dropped by a timer. The old service silently dropped any equip within 50 ms of the
	    previous action, so a hotbar swap (an unequip and an equip in the same frame) left the client holding a
	    tool the server still had in the Backpack.
	  * One tool at a time, like Humanoid:EquipTool: applying "Bat" puts every other held tool back.
	  * A player can only hold their own tools (from their Backpack or already in their character).
	  * Server-side changes stick: when game code parents a Tool to the character, unequips it or destroys it,
	    the client is told the new state and follows it. The old service undid server-side equips.

	TOOL LOCK (FGF 1.12; generic, this service knows nothing about what the tool is)
	  :SetLock(player, tool)   `tool` becomes the ONLY tool the player may hold, and it is kept in their hand:
	                           it is equipped at once, every other held tool goes back to the Backpack, a request
	                           for any other tool (or for none) is answered with the locked tool, and anything else
	                           that changes the character (server code, a client unequip) is undone on the next
	                           drain. :SetLock(player, nil) unlocks; nothing is equipped or unequipped on release.
	  :GetLock(player) -> Tool?
	  The lock ends by itself when the locked tool leaves the game (destroyed, or its owner's Backpack or
	  character is) and when the player leaves. The Player attribute "ToolsLocked" (boolean) mirrors it for
	  the client, whose ToolEquipController hides the default hotbar while it is true. The tool must be inside
	  the player's Backpack or character when the lock is set.

	TIMING (measured in play, and why requests wait for PreSimulation)
	  The controller tells this service's moves from the player's own by their answer arriving in the SAME
	  deferred drain as the moves. A Parent change and a FireClient made in one frame reach the client together,
	  but QuickNet batches FireClient until PostSimulation, and a request handled when it arrives would have its
	  moves sent a frame before its answer. So requests are queued and applied at PreSimulation: the moves and
	  the answer then leave in the same send. (Attributes are no use as a marker: they reach the client
	  ~10 frames BEFORE a Parent change made in the same server frame.)
	  Game code that needs the requested tool THIS frame (a swing handler) calls ToolEquipService:Flush(player).
	  QuickNet rate-limits ToolEquip (30/s); the controller sends at most one message per drain and retries if
	  an answer does not come, so a dropped message heals itself.
]]

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService        = game:GetService("RunService")

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local Packages         = FrostworkStorage:WaitForChild("Packages")
local Registry         = require(Packages:WaitForChild("Registry"))
local NetworkBridge    = require(FrostworkStorage:WaitForChild("NetworkBridge"))

-- // Service ------------------------------------------------------------------

local ToolEquipService = {
	Category  = "Services",
	Priority  = 90,
	_registry = nil :: any,
}

type Request = { name: string, seq: number }

local MAX_NAME_LEN = 50
local SEQ_SPACE = 65536
local LOCK_ATTRIBUTE = "ToolsLocked"
local _lastSeq: { [Player]: number } = setmetatable({}, { __mode = "k" }) :: any -- newest seq received
local _appliedSeq: { [Player]: number } = setmetatable({}, { __mode = "k" }) :: any -- newest seq applied
local _pending: { [Player]: Request } = setmetatable({}, { __mode = "k" }) :: any -- newest request waiting for PreSimulation
local _told: { [Player]: string } = setmetatable({}, { __mode = "k" }) :: any -- the held tool the client was last told about
local _checkQueued: { [Player]: boolean } = setmetatable({}, { __mode = "k" }) :: any
local _lock: { [Player]: Tool } = setmetatable({}, { __mode = "k" }) :: any -- the only tool a locked player may hold
local _lockConn: { [Player]: RBXScriptConnection } = setmetatable({}, { __mode = "k" }) :: any
local _charConns: { [Player]: { RBXScriptConnection } } = setmetatable({}, { __mode = "k" }) :: any

-- Is `a` newer than `b` in a wrapping 16-bit counter?
local function isNewer(a: number, b: number): boolean
	local d = (a - b) % SEQ_SPACE
	return d > 0 and d < SEQ_SPACE / 2
end

local function heldToolName(character: Model?): string
	if character then
		for _, child in ipairs(character:GetChildren()) do
			if child:IsA("Tool") then
				return child.Name
			end
		end
	end
	return ""
end

local function tell(player: Player, held: string, seq: number)
	_told[player] = held
	NetworkBridge.ToolEquipState:FireClient(player, held, seq)
end

-- // Lock ---------------------------------------------------------------------

local function releaseLock(player: Player)
	local conn = _lockConn[player]
	if conn then
		conn:Disconnect()
		_lockConn[player] = nil
	end
	if _lock[player] ~= nil then
		_lock[player] = nil
		if player.Parent ~= nil then
			player:SetAttribute(LOCK_ATTRIBUTE, false)
		end
	end
end

-- The locked tool, if it still exists in the game (otherwise the lock is released).
local function lockedTool(player: Player): Tool?
	local tool = _lock[player]
	if tool and not tool:IsDescendantOf(game) then
		releaseLock(player)
		return nil
	end
	return tool
end

-- Make the character hold the locked tool and nothing else. Returns true if it could (a living body and a Backpack).
local function enforce(player: Player): boolean
	local tool = lockedTool(player)
	if not tool then
		return false
	end
	local char = player.Character
	local hum = if char then char:FindFirstChildWhichIsA("Humanoid") else nil
	local backpack = player:FindFirstChildOfClass("Backpack")
	if not char or not hum or hum.Health <= 0 or not backpack then
		return false
	end
	for _, child in ipairs(char:GetChildren()) do
		if child:IsA("Tool") and child ~= tool then
			child.Parent = backpack
		end
	end
	if tool.Parent ~= char then
		tool.Parent = char
	end
	if _told[player] ~= tool.Name then
		tell(player, tool.Name, _appliedSeq[player] or 0)
	end
	return true
end

-- Make the server character hold `name` (one of the player's own tools, or nothing) and answer.
local function apply(player: Player, name: string, s: number)
	_appliedSeq[player] = s
	local char = player.Character
	local hum = if char then char:FindFirstChildWhichIsA("Humanoid") else nil
	local backpack = player:FindFirstChildOfClass("Backpack")
	if not char or not hum or hum.Health <= 0 or not backpack then
		tell(player, heldToolName(char), s)
		return
	end

	-- Locked: the request is ignored, the locked tool is the answer.
	local locked = lockedTool(player)
	if locked then
		for _, child in ipairs(char:GetChildren()) do
			if child:IsA("Tool") and child ~= locked then
				child.Parent = backpack
			end
		end
		if locked.Parent ~= char then
			locked.Parent = char
		end
		tell(player, locked.Name, s)
		return
	end

	local target: Instance? = nil
	if name ~= "" then
		local found = char:FindFirstChild(name) or backpack:FindFirstChild(name)
		if found and found:IsA("Tool") then
			target = found
		end
	end

	for _, child in ipairs(char:GetChildren()) do
		if child:IsA("Tool") and child ~= target then
			child.Parent = backpack
		end
	end
	if target and target.Parent ~= char then
		target.Parent = char
	end

	tell(player, if target then target.Name else "", s)
end

-- // Handler ------------------------------------------------------------------

local function handleEquip(player: Player, toolName: unknown, seq: unknown)
	if typeof(toolName) ~= "string" or #toolName > MAX_NAME_LEN then return end
	if typeof(seq) ~= "number" or seq ~= seq then return end
	local s = (seq :: number) % SEQ_SPACE

	local last = _lastSeq[player]
	if last ~= nil and not isNewer(s, last) then
		return -- an older message overtaken by a newer one
	end
	_lastSeq[player] = s
	_pending[player] = { name = toolName :: string, seq = s }
end

-- A tool entered or left the character. Our own moves are already told (this runs deferred, after them);
-- anything else (game code equipping, unequipping or destroying a tool) is reported once per drain, or undone
-- when the player is locked to a tool.
local function queueCheck(player: Player)
	if _checkQueued[player] then return end
	_checkQueued[player] = true
	task.defer(function()
		_checkQueued[player] = nil
		if player.Parent == nil then return end
		if lockedTool(player) and enforce(player) then
			return
		end
		local held = heldToolName(player.Character)
		if held ~= _told[player] then
			tell(player, held, _appliedSeq[player] or 0)
		end
	end)
end

-- // FGF Lifecycle ------------------------------------------------------------

function ToolEquipService:Init(registry: any)
	self._registry = registry
end

function ToolEquipService:Start()
	local maid = Registry:GetMaid(self)

	maid:Track(NetworkBridge.ToolEquip.OnServerEvent:Connect(handleEquip))

	maid:Track(RunService.PreSimulation:Connect(function()
		for player, request in pairs(_pending) do
			_pending[player] = nil
			apply(player, request.name, request.seq)
		end
	end))

	maid:Track(Players.PlayerRemoving:Connect(function(player: Player)
		releaseLock(player)
		local conns = _charConns[player]
		if conns then
			for _, c in ipairs(conns) do
				c:Disconnect()
			end
			_charConns[player] = nil
		end
		_lastSeq[player] = nil
		_appliedSeq[player] = nil
		_pending[player] = nil
		_told[player] = nil
		_checkQueued[player] = nil
	end))
end

-- Registry hook: watch each new character for tool changes (connections die with the character).
function ToolEquipService:OnCharacterAdded(player: Player, character: Model)
	local prev = _charConns[player]
	if prev then
		for _, c in ipairs(prev) do
			c:Disconnect()
		end
	end
	_told[player] = heldToolName(character)
	local c1 = character.ChildAdded:Connect(function(child: Instance)
		if child:IsA("Tool") then queueCheck(player) end
	end)
	local c2 = character.ChildRemoved:Connect(function(child: Instance)
		if child:IsA("Tool") then queueCheck(player) end
	end)
	_charConns[player] = { c1, c2 }
	if _lock[player] then
		queueCheck(player) -- a lock set while the body was gone takes hold on the new one
	end
end

-- // Public API ---------------------------------------------------------------

-- Apply the player's waiting equip request now instead of at the next PreSimulation. Call it before reading the
-- held tool in a handler that may arrive in the same frame as the equip (e.g. a swing right after equipping).
function ToolEquipService:Flush(player: Player)
	local request = _pending[player]
	if request then
		_pending[player] = nil
		apply(player, request.name, request.seq)
	end
end

-- Debug read: the newest seq applied for a player.
function ToolEquipService:GetLastSeq(player: Player): number?
	return _appliedSeq[player]
end

-- Lock the player to `tool` (see TOOL LOCK in the header), or unlock with nil. `tool` must be in their Backpack or
-- character. Setting a lock replaces an earlier one. Returns whether the call was accepted.
function ToolEquipService:SetLock(player: Player, tool: Tool?): boolean
	if typeof(player) ~= "Instance" or not player:IsA("Player") or player.Parent == nil then
		return false
	end
	if tool == nil then
		releaseLock(player)
		return true
	end
	if typeof(tool) ~= "Instance" or not tool:IsA("Tool") then
		return false
	end
	local backpack = player:FindFirstChildOfClass("Backpack")
	local char = player.Character
	if not (backpack and tool:IsDescendantOf(backpack)) and not (char and tool:IsDescendantOf(char)) then
		warn("[ToolEquipService] SetLock: " .. tool:GetFullName() .. " is not in " .. player.Name .. "'s Backpack or character")
		return false
	end
	releaseLock(player)
	_lock[player] = tool
	_lockConn[player] = tool.AncestryChanged:Connect(function()
		if not tool:IsDescendantOf(game) then
			if _lock[player] == tool then
				releaseLock(player)
			end
		end
	end)
	player:SetAttribute(LOCK_ATTRIBUTE, true)
	enforce(player) -- no body yet (mid-respawn)? OnCharacterAdded takes hold on the new one
	return true
end

function ToolEquipService:GetLock(player: Player): Tool?
	return lockedTool(player)
end

return ToolEquipService
