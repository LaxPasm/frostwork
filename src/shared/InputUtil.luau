--!strict
-- // Frostwork Storage
-- Read-only helpers for resolving InputMaps and InputAction Instances (RBXSignals: .Pressed / .Released).
-- All Instance creation/removal/cloning belongs on the server InputService.
-- Sim-safe: all public functions contain no yielding calls and are safe for use
-- inside RunService:BindToSimulation. Use the NonBlocking / GetX variants
-- (not WaitForChild / WaitForX) from simulation callbacks.

-- // Game Services Import
local ReplicatedStorage = game:GetService("ReplicatedStorage")

-- // Packages Import
local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local Packages = FrostworkStorage:WaitForChild("Packages")
local Signal = require(Packages:WaitForChild("Signal"))

-- Mirrors InputService.InputData. Give Binding (one key) or Bindings (several
-- keys driving one action); Bindings wins if both are present.
export type InputData = {
    Enabled: boolean,
    Type: Enum.InputActionType,
    Binding: Enum.KeyCode?,
    Bindings: { Enum.KeyCode }?,
}

export type InputSignal = typeof(Signal())
export type PlayerInputSignals = {
    [Instance]: InputSignal,
}

local INPUT_MAP_NAME = "InputMap"

local InputUtil = {
    Category = "Frostwork Storage",
}

-- // Internal Functions
-- Resolves a player's InputAction from a template InputMap folder using FindFirstChild only (no yielding).
-- Required for callers inside RunService:BindToSimulation — WaitForChild is not allowed there.
local function ResolvePlayerInputFromTemplateMap(Player: Player, InputName: string, TemplateMap: Instance?): Instance?
	if not TemplateMap then
		return nil
	end

	local TemplateAction = TemplateMap:FindFirstChild(InputName, true)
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
		return nil
	end

	local ExistingAction = PlayerContext:FindFirstChild(InputName)
	if ExistingAction and ExistingAction:IsA("InputAction") then
		return ExistingAction
	end

	return nil
end

-- // Shared API
-- Returns the Frostwork Storage folder from ReplicatedStorage (already awaited at module load).
function InputUtil:WaitForFrostworkStorage(): Folder
    return FrostworkStorage :: Folder
end

-- Waits for the canonical InputMap under Frostwork Storage (source template players clone from).
function InputUtil:WaitForTemplateInputMap(): Instance
    return FrostworkStorage:WaitForChild(INPUT_MAP_NAME)
end

-- Same map as WaitForTemplateInputMap, non-yielding. Use from BindToSimulation or other simulation callbacks.
function InputUtil:GetTemplateInputMap(): Instance?
	local Map = FrostworkStorage:FindFirstChild(INPUT_MAP_NAME)
	return Map
end

-- Returns the player's cloned InputMap folder if present and class Folder; otherwise nil.
function InputUtil:GetPlayerInputMap(Player: Player): Folder?
    local Map = Player:FindFirstChild(INPUT_MAP_NAME)
    return if Map and Map:IsA("Folder") then Map :: Folder else nil
end

-- Blocks until Player has an InputMap child folder (typically after server clones the template onto them).
function InputUtil:WaitForPlayerInputMap(Player: Player): Folder
    return Player:WaitForChild(INPUT_MAP_NAME) :: Folder
end

-- Depth-first finds the first descendant named InputName that is an InputAction instance under MapRoot.
function InputUtil:FindInputActionUnderMap(MapRoot: Instance, InputName: string): Instance?
    local Candidate = MapRoot:FindFirstChild(InputName, true)

    if Candidate and Candidate:IsA("InputAction") then
        return Candidate
    end

    return nil
end

-- Returns the player's InputAction named InputName under the InputContext listed on the template for that binding.
function InputUtil:ResolvePlayerInput(Player: Player, InputName: string): Instance?
	return ResolvePlayerInputFromTemplateMap(Player, InputName, InputUtil:WaitForTemplateInputMap())
end

-- ResolvePlayerInput without yielding. Mandatory inside RunService:BindToSimulation (WaitForChild is disallowed).
function InputUtil:ResolvePlayerInputNonBlocking(Player: Player, InputName: string): Instance?
	return ResolvePlayerInputFromTemplateMap(Player, InputName, InputUtil:GetTemplateInputMap())
end

return InputUtil
