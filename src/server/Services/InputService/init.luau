--!strict
--!optimize 2

-- Essentially, this module/service is registered at runtime using registry. 
-- The goal of the module is to map and create a bridge for other systems to connect to player inputs, which are compliant with the new Server Authority API and server structure
-- All of my games use this module, and it is managed by me(oxide) and is property of Frostwork Productions, under Frostwork Game Framework v1.1.0

-- // Game Services Import
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

-- // Packages Import
local Packages = ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("Packages")
local Registry = require(Packages:WaitForChild("Registry"))
local FrostworkRoot = ReplicatedStorage:WaitForChild("Frostwork Storage")
local InputUtil = require(FrostworkRoot:WaitForChild("InputUtil"))
local Signal = require(Packages:WaitForChild("Signal"))
local Maid = require(Packages.Registry.Core:WaitForChild("Maid"))

--[[ Binding OR Bindings. One action, any number of keys.

     `Binding` is the original single-key form and still works exactly as it
     did - every existing entry in the InputMap module uses it. `Bindings` is
     the list form, for an action that answers to more than one key: a move
     action that takes W and Up-arrow is ONE action with two bindings, not two
     actions that a caller then has to OR together.

     An InputAction has always accepted any number of InputBinding children -
     the one-key limit was this file's, not Roblox's. Give one or the other;
     if both are present, Bindings wins and Binding is ignored. ]]
export type InputData = {
    Enabled: boolean,
    Type: Enum.InputActionType,
    Binding: Enum.KeyCode?,
    Bindings: { Enum.KeyCode }?,
}

export type InputSignal = typeof(Signal())
export type Maid = typeof(Maid.New())
export type Signal = InputSignal
export type PlayerInputSignals = {
    [Instance]: Signal,
}

local InputService = {
    Category = "Services",
    Priority = 100, -- Runs before SimulationService / InitializeSimulations builds InputMap first
    _registry = nil :: typeof(Registry)?,
    Ready = false,
    PlayerMaids = setmetatable({}, { __mode = "k" }) :: any,
    PlayerSignals = setmetatable({}, { __mode = "k" }) :: any,
}

local InputMapDefinition = require(script:WaitForChild("InputMap"))

-- // Template & map mutations

-- Normalises the two binding forms into one list. Returns an empty list for a
-- definition that declares neither, which CreateInputInMap refuses.
local function ResolveBindings(data: InputData): { Enum.KeyCode }
    if data.Bindings then
        local out = {}
        for _, keyCode in ipairs(data.Bindings) do
            if typeof(keyCode) == "EnumItem" then
                table.insert(out, keyCode)
            end
        end
        return out
    end

    if data.Binding then
        return { data.Binding }
    end

    return {}
end

local function CreateInputInMap(MapRoot: Instance, ActionContext: string, InputName: string, data: InputData)
    local ExistingContext = MapRoot:FindFirstChild(ActionContext)

    if not ExistingContext then
        ExistingContext = Instance.new("InputContext")
        ExistingContext.Name = ActionContext
        ExistingContext.Parent = MapRoot
    end

    local ExistingAction = ExistingContext:FindFirstChild(InputName)

    if ExistingAction then
        ExistingAction:Destroy()
    end

    local Bindings = ResolveBindings(data)
    if #Bindings == 0 then
        warn(string.format(
            "[InputService] Input %q declares no Binding or Bindings - skipped.", InputName
        ))
        return
    end

    local NewAction = Instance.new("InputAction")
    NewAction.Name = InputName
    NewAction.Type = data.Type
    NewAction.Parent = ExistingContext

    -- One InputBinding per key. All of them drive the same action, so
    -- :GetState() is true while ANY of them is held.
    for _, keyCode in ipairs(Bindings) do
        local NewBinding = Instance.new("InputBinding")
        NewBinding.KeyCode = keyCode
        NewBinding.Parent = NewAction
    end
end

local function DestroyInputActionInMap(MapRoot: Instance, InputName: string)
    local TargetAction = MapRoot:FindFirstChild(InputName, true)

    if not TargetAction or not TargetAction:IsA("InputAction") then
        return
    end

    local ParentContext = TargetAction.Parent
    local OnlyChildInContext = ParentContext and ParentContext:IsA("InputContext") and #ParentContext:GetChildren() == 1

    TargetAction:Destroy()

    if OnlyChildInContext and ParentContext.Parent then
        ParentContext:Destroy()
    end
end

local function AddInputToPlayerFromTemplate(Player: Player, InputName: string): Instance?
    local TemplateAction = InputUtil:WaitForTemplateInputMap():FindFirstChild(InputName, true)

    if not TemplateAction or not TemplateAction:IsA("InputAction") then
        return nil
    end

    local TemplateContext = TemplateAction.Parent
    if not TemplateContext or not TemplateContext:IsA("InputContext") then
        return nil
    end

    local PlayerMap = InputUtil:GetPlayerInputMap(Player)
    if not PlayerMap then
        return nil
    end

    local PlayerContext = PlayerMap:FindFirstChild(TemplateContext.Name)

    if not PlayerContext then
        PlayerContext = Instance.new("InputContext")
        PlayerContext.Name = TemplateContext.Name
        PlayerContext.Parent = PlayerMap
    end

    local ExistingAction = PlayerContext:FindFirstChild(InputName)

    if ExistingAction then
        ExistingAction:Destroy()
    end

    local ClonedAction = TemplateAction:Clone()
    ClonedAction.Parent = PlayerContext

    return ClonedAction
end

local function EnsurePlayerSignals(Player: Player): PlayerInputSignals
    if not InputService.PlayerSignals[Player] then
        InputService.PlayerSignals[Player] = {}
    end
    return InputService.PlayerSignals[Player] :: PlayerInputSignals
end

local function CleanupSignalForInput(Player: Player, InputAction: Instance)
    local signals = InputService.PlayerSignals[Player]
    if not signals then
        return
    end
    local sig = signals[InputAction]
    if sig then
        sig:Destroy()
        signals[InputAction] = nil
    end
end

-- Attaches a signal to the player input action. Signal can easily be read by other systems.
local function AttachSignalToInputAction(Player: Player, InputAction: Instance)
    if not InputAction:IsA("InputAction") then
        return
    end

    local signals = EnsurePlayerSignals(Player)
    if signals[InputAction] ~= nil then
        return
    end

    if not InputService.PlayerMaids[Player] then
        InputService.PlayerMaids[Player] = Maid.New()
	end
	
    local playerMaid = InputService.PlayerMaids[Player]

    local sig = Signal()
    signals[InputAction] = sig

    playerMaid:Track(InputAction.Pressed:Connect(function()
        sig:Fire(true)
    end))

    playerMaid:Track(InputAction.Released:Connect(function()
        sig:Fire(false)
    end))
end

-- gathers all inputs and attaches signals via the function above ^
local function AttachSignalsToPlayerInputMap(Player: Player)
    local PlayerMap = InputUtil:GetPlayerInputMap(Player)
    if not PlayerMap then
        return
	end
	
    -- One-time walk on player join
    for _, descendant in PlayerMap:GetDescendants() do
        if descendant:IsA("InputAction") then
            AttachSignalToInputAction(Player, descendant)
        end
    end
end

-- // Bootstrapping
-- NOTE: This is a **NOT** a Knit service. We use Registry, found here: 
-- https://devforum.roblox.com/t/v110-registry-a-lightweight-type-safe-module-management-system-for-roblox/4313867
function InputService:Init()
    local FrostworkStorage = InputUtil:WaitForFrostworkStorage()

	-- Destroys any existing maps
    local ExistingInputMap = FrostworkStorage:FindFirstChild("InputMap")
    if ExistingInputMap then
        ExistingInputMap:Destroy()
    end
	
	-- Creating input maps 
    local InputFolder = Instance.new("Folder")
    InputFolder.Name = "InputMap"
    InputFolder.Parent = FrostworkStorage

    for ContextName, ActionsTable in pairs(InputMapDefinition) do
        if typeof(ActionsTable) == "table" then
            for ActionName, ActionDefinition in pairs(ActionsTable) do
                if typeof(ActionDefinition) == "table" and ActionDefinition.Type ~= nil and (ActionDefinition.Binding ~= nil or ActionDefinition.Bindings ~= nil) then
                    CreateInputInMap(InputFolder, ContextName, ActionName, ActionDefinition :: InputData)
                end
            end
        end
    end
end

--[[ Give a player their own copy of the template map, once.

     Idempotent, because it is now called from two places: PlayerAdded, and the
     catch-up loop in Start for anyone who was ALREADY here. That second call
     is not hypothetical - in Studio the local player exists before any service
     reaches :Start, so without it the only player in a playtest got no
     InputMap at all and every InputAction lookup silently returned nil. ]]
local function EnsurePlayerInputMap(Player: Player)
    if not Player:IsDescendantOf(Players) or InputUtil:GetPlayerInputMap(Player) then
        return
    end

    local TemplateMap = InputUtil:WaitForTemplateInputMap()
    if not Player:IsDescendantOf(Players) or InputUtil:GetPlayerInputMap(Player) then
        return
    end

    local NewMap = TemplateMap:Clone()
    NewMap.Parent = Player

    if not InputService.PlayerMaids[Player] then
        InputService.PlayerMaids[Player] = Maid.New()
    end
    if not InputService.PlayerSignals[Player] then
        InputService.PlayerSignals[Player] = {}
    end
    AttachSignalsToPlayerInputMap(Player)
end

function InputService:Start()
    InputService.Maid = Registry:GetMaid(self)
	local MaidInst = InputService.Maid
	
	-- obvious hooks that are tracked by maid, starts the service after init

    -- Anyone already in the game when this service starts. See EnsurePlayerInputMap.
    for _, ExistingPlayer in ipairs(Players:GetPlayers()) do
        EnsurePlayerInputMap(ExistingPlayer)
    end

    MaidInst:Track(Players.PlayerAdded:Connect(function(JoiningPlayer)
        EnsurePlayerInputMap(JoiningPlayer)
    end))

    -- PlayerRemoving disposes per-player Maids and signal tables (no leak after leave).
    MaidInst:Track(Players.PlayerRemoving:Connect(function(LeavingPlayer)
        if InputService.PlayerMaids[LeavingPlayer] then
            InputService.PlayerMaids[LeavingPlayer]:CleanUp()
            InputService.PlayerMaids[LeavingPlayer] = nil
        end

        local actionSignals = InputService.PlayerSignals[LeavingPlayer]

        if actionSignals then
            for _, sig in pairs(actionSignals) do
                sig:Destroy()
            end

            InputService.PlayerSignals[LeavingPlayer] = nil
        end
    end))

    InputService.Ready = true
end

-- // Public API

-- All of below are all very self explanitory, simple public API that uses the above internal functions
--[[ Creates a new input action in the template map AND hands it to everyone
     already playing.

     The propagation is the part that makes this usable as a runtime API. It
     used to mutate the template only, so an action registered after boot
     reached nobody currently in the server - it appeared to work, because the
     NEXT joiner got it, and failed for exactly the person testing it. Any
     caller registering from its own :Start is in that position by definition,
     since InputService:Start has already run and cloned every map. ]]
function InputService:CreateInput(ActionContext: string, InputName: string, data: InputData)
    if not InputService.Ready then
        return
    end

    local InputMap = InputUtil:WaitForTemplateInputMap()
    CreateInputInMap(InputMap, ActionContext, InputName, data)

    if not InputMap:FindFirstChild(InputName, true) then
        -- CreateInputInMap refused it (no bindings); nothing to hand out.
        return
    end

    for _, ExistingPlayer in ipairs(Players:GetPlayers()) do
        EnsurePlayerInputMap(ExistingPlayer)
        InputService:AddInput(ExistingPlayer, InputName)
    end
end

function InputService:DestroyInput(InputName: string)
    if not InputService.Ready then
        return
    end

    local InputMap = InputUtil:WaitForTemplateInputMap()
    DestroyInputActionInMap(InputMap, InputName)
end

function InputService:RemoveInput(Player: Player, InputName: string) -- Removes an input from a player's input map
    if not InputService.Ready then
        return
    end

    local PlayerMap = InputUtil:GetPlayerInputMap(Player)
    if not PlayerMap then
        return
    end

    local Existing = InputUtil:FindInputActionUnderMap(PlayerMap, InputName)
    if Existing then
        CleanupSignalForInput(Player, Existing)
    end

    DestroyInputActionInMap(PlayerMap, InputName)
end

function InputService:AddInput(Player: Player, InputName: string) -- Adds an input to a player's input map
    if not InputService.Ready or not Player:IsDescendantOf(Players) then
        return
    end

    local ExistingMapped = InputUtil:ResolvePlayerInput(Player, InputName)
    if ExistingMapped then
        CleanupSignalForInput(Player, ExistingMapped)
    end

    local Input = AddInputToPlayerFromTemplate(Player, InputName)
    if not Input then
        return
    end
    if not Player:IsDescendantOf(Players) then
        Input:Destroy()
        return
    end

    if not InputService.PlayerMaids[Player] then
        InputService.PlayerMaids[Player] = Maid.New()
    end

    --[[ A closure, not the Instance. Maid.disposeOne handles connections,
         threads, functions and tables with Destroy/Disconnect - there is NO
         Instance branch, so `:Track(Input)` was a silent no-op and this action
         was never actually cleaned up. ]]
    InputService.PlayerMaids[Player]:Track(function()
        if Input.Parent then
            Input:Destroy()
        end
    end)
    AttachSignalToInputAction(Player, Input)
end

function InputService:ReturnPlayerInputSignals(Player: Player): PlayerInputSignals?
    if not InputService.Ready then
        return nil
    end
    return EnsurePlayerSignals(Player)
end

function InputService:ReturnInputSignal(Player: Player, InputName: string): Signal?
    local PlayerMap = InputUtil:GetPlayerInputMap(Player)
    if not PlayerMap then
        return nil
    end

    local InputAction = InputUtil:FindInputActionUnderMap(PlayerMap, InputName)
    if not InputAction then
        return nil
    end

    local Signals = InputService:ReturnPlayerInputSignals(Player)
    if not Signals then
        return nil
    end

    return Signals[InputAction]
end

return InputService
