--!strict
--[[
	ToolEquipController
	====================================================================
	Client-side counterpart to ToolEquipService.

	Watches the local character and, whenever the PLAYER changes the tool it holds (the hotbar, a client
	script), tells the server the tool it holds NOW: ToolEquip(toolName, seq), "" for none. The server applies
	only the newest seq and answers ToolEquipState(held, seq); it also sends ToolEquipState when game code
	changes the held tool on the server. See ToolEquipService for the protocol (FGF 1.10).

	Telling the server's moves from the player's:
	  ToolEquipService applies requests at PreSimulation, so its tool moves replicate here in the same deferred
	  drain as its ToolEquipState, just before it (measured in play). Tool events are therefore classified at
	  the end of their drain: if an answer arrived in between, they were the server's moves and the answer
	  decides; otherwise they were the player's and are sent.
	  * The answer to our NEWEST request is final: the character is set to it (normally a no-op; it differs
	    when the tool no longer exists or game code changed it).
	  * An answer to an OLDER request means its moves just replayed an old state while newer requests are
	    in flight: the newest state is restored locally and never sent back.
	  * No answer within RETRY_SECONDS (QuickNet drops calls over its rate limit) -> the current state is
	    sent again.
	A hotbar swap (unequip then equip, same frame) lands in one drain, so it is sent once, as the end state.
	Code that fires a remote in the same drain as an equip (a tool's Activated -> swing) calls :Flush() first,
	so the equip reaches the server before the action.

	TOOL LOCK (FGF 1.12): while the Player attribute "ToolsLocked" is true (ToolEquipService:SetLock) the server
	decides which tool is held, so this controller sends no equip requests and just follows ToolEquipState,
	and the default hotbar (CoreGui Backpack) is hidden. It comes back when the attribute turns false.

	No game logic lives here.
]]

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterGui        = game:GetService("StarterGui")

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local Packages         = FrostworkStorage:WaitForChild("Packages")
local Registry         = require(Packages:WaitForChild("Registry"))
local NetworkBridge    = require(FrostworkStorage:WaitForChild("NetworkBridge"))

local ToolEquipController = {
	Category  = "Controllers",
	_registry = nil :: any,
	_flush    = nil :: (() -> ())?,
}

local SEQ_SPACE = 65536
local RETRY_SECONDS = 0.6
local MAX_RETRIES = 5
local LOCK_ATTRIBUTE = "ToolsLocked"
local COREGUI_RETRY_SECONDS = 0.25
local COREGUI_MAX_TRIES = 40

-- Is `a` newer than `b` in a wrapping 16-bit counter?
local function isNewer(a: number, b: number): boolean
	local d = (a - b) % SEQ_SPACE
	return d > 0 and d < SEQ_SPACE / 2
end

-- // FGF Lifecycle ------------------------------------------------------------

function ToolEquipController:Init(registry: any)
	self._registry = registry
end

function ToolEquipController:Start()
	local localPlayer = Players.LocalPlayer
	if not localPlayer then return end

	local maid = Registry:GetMaid(self)

	local seq = 0
	local answered = 0 -- newest seq the server has answered
	local desired: string? = nil -- the newest state we asked for (or the server's answer to it)
	local character: Model? = nil
	local suppressing = false -- our own corrective moves (only matters under immediate signals)
	local toolEvents = false -- tool events waiting to be classified
	local answerArrived = false -- a ToolEquipState arrived since those events
	local classifyQueued = false
	local characterConns: { RBXScriptConnection } = {}

	local function locked(): boolean
		return localPlayer:GetAttribute(LOCK_ATTRIBUTE) == true
	end

	local function held(): string
		if character then
			for _, child in ipairs(character:GetChildren()) do
				if child:IsA("Tool") then
					return child.Name
				end
			end
		end
		return ""
	end

	-- Make the local character hold exactly `name`, without reporting it.
	local function apply(name: string)
		local char = character
		local backpack = localPlayer:FindFirstChildOfClass("Backpack")
		if not char or not backpack then return end
		suppressing = true
		for _, child in ipairs(char:GetChildren()) do
			if child:IsA("Tool") and child.Name ~= name then
				child.Parent = backpack
			end
		end
		if name ~= "" and not char:FindFirstChild(name) then
			local tool = backpack:FindFirstChild(name)
			local humanoid = char:FindFirstChildOfClass("Humanoid")
			if tool and tool:IsA("Tool") then
				if humanoid then
					humanoid:EquipTool(tool)
				else
					tool.Parent = char
				end
			end
		end
		suppressing = false
	end

	local function send(name: string, retries: number)
		seq = (seq + 1) % SEQ_SPACE
		local mySeq = seq
		desired = name
		NetworkBridge.ToolEquip:FireServer(name, mySeq)
		task.delay(RETRY_SECONDS, function()
			if seq == mySeq and isNewer(mySeq, answered) and retries < MAX_RETRIES then
				send(held(), retries + 1) -- unanswered: say it again
			end
		end)
	end

	local function classify()
		classifyQueued = false
		local byServer = answerArrived
		toolEvents, answerArrived = false, false
		if byServer then return end -- the server's moves; the answer already handled them
		if locked() then
			-- The server picks the tool: nothing is sent, and a local change (a script equipping something) is undone.
			local want = desired
			if want ~= nil and held() ~= want then
				apply(want)
			end
			return
		end
		local now = held()
		if now ~= desired then
			send(now, 0) -- the player's choice
		end
	end

	self._flush = function()
		if classifyQueued then
			classify()
		end
	end

	local function onToolEvent()
		if suppressing then return end
		toolEvents = true
		if not classifyQueued then
			classifyQueued = true
			task.defer(classify)
		end
	end

	maid:Track(NetworkBridge.ToolEquipState.OnClientEvent:Connect(function(applied: unknown, ackSeq: unknown)
		if typeof(applied) ~= "string" or typeof(ackSeq) ~= "number" then return end
		if isNewer(ackSeq, answered) then
			answered = ackSeq
		end
		if toolEvents then
			answerArrived = true -- the tool events of this drain were this answer's moves
		end
		if locked() then
			-- The server's word is final while locked, whatever request it answers.
			desired = applied
			if held() ~= applied then
				apply(applied)
			end
		elseif ackSeq == seq then
			desired = applied -- final word on our newest request (or a server-side change after it)
			if held() ~= applied then
				apply(applied)
			end
		elseif desired ~= nil and held() ~= desired then
			apply(desired) -- an older request's moves replayed an old state: restore the newest
		end
	end))

	local function setupCharacter(char: Model)
		for _, conn in characterConns do
			conn:Disconnect()
		end
		table.clear(characterConns)
		character = char
		desired = nil
		table.insert(characterConns, char.ChildAdded:Connect(function(child: Instance)
			if child:IsA("Tool") then onToolEvent() end
		end))
		table.insert(characterConns, char.ChildRemoved:Connect(function(child: Instance)
			if child:IsA("Tool") then onToolEvent() end
		end))
		onToolEvent() -- report what it holds at spawn
	end

	if localPlayer.Character then
		setupCharacter(localPlayer.Character)
	end
	maid:Track(localPlayer.CharacterAdded:Connect(setupCharacter))
	maid:Track(function()
		for _, conn in characterConns do
			conn:Disconnect()
		end
	end)

	-- The default hotbar follows the lock. SetCoreGuiEnabled fails until the core scripts have registered it
	-- (early in boot), so a failed call is retried; a newer value makes the older retry loop give up.
	local hotbarWanted = true
	local hotbarGeneration = 0
	local function syncHotbar()
		local want = not locked()
		hotbarWanted = want
		hotbarGeneration += 1
		local generation = hotbarGeneration
		task.spawn(function()
			for _ = 1, COREGUI_MAX_TRIES do
				if generation ~= hotbarGeneration then return end
				local ok = pcall(StarterGui.SetCoreGuiEnabled, StarterGui, Enum.CoreGuiType.Backpack, hotbarWanted)
				if ok then return end
				task.wait(COREGUI_RETRY_SECONDS)
			end
		end)
	end
	maid:Track(localPlayer:GetAttributeChangedSignal(LOCK_ATTRIBUTE):Connect(syncHotbar))
	if locked() then
		syncHotbar()
	end
end

-- // Public API ---------------------------------------------------------------

-- Send an equip the player made THIS drain right away. An action fired in the same drain as the equip (a
-- tool's Activated -> swing remote) otherwise reaches the server before it; call this just before such a send.
function ToolEquipController:Flush()
	local flush = self._flush
	if flush then
		flush()
	end
end

return ToolEquipController
