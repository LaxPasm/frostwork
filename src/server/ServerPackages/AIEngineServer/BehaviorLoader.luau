--!strict
--[[
	BehaviorLoader - requires every agent behaviour once per VM, keyed by module name.

	Sources, in order (a game behaviour with the same name as an engine one replaces it, with a
	warning):
	  AIEngineServer > Behaviors          the engine's own (HybridRig; BehaviorKit is a helper, skipped)
	  GameServer > AIBehaviors            the game's

	A behaviour is a ModuleScript. A Folder is skipped (3.5 tried require(Folder), which throws and
	killed every worker at load).

	Used by AgentSpawner (main VM) and AIWorker (each worker Actor VM): each VM keeps its own copy.
]]

local AIEngine = require(game:GetService("ReplicatedStorage"):WaitForChild("Frostwork Storage"):WaitForChild("Packages"):WaitForChild("AIEngine"))

local BehaviorLoader = {}

-- Engine modules under Behaviors that are helpers, not behaviours.
local NOT_BEHAVIORS = { BehaviorKit = true }

local cache: { [string]: any }? = nil

local function loadFrom(folder: Instance?, into: { [string]: any }, isGame: boolean)
	if not folder then
		return
	end
	for _, child in ipairs(folder:GetChildren()) do
		if child:IsA("ModuleScript") and not (not isGame and NOT_BEHAVIORS[child.Name]) then
			if into[child.Name] and isGame then
				warn("[BehaviorLoader] GameServer.AIBehaviors." .. child.Name .. " replaces the engine behaviour of the same name")
			end
			local ok, result = pcall(require, child)
			if ok then
				into[child.Name] = result
			else
				warn("[BehaviorLoader] " .. child:GetFullName() .. " failed to load: " .. tostring(result))
			end
		end
	end
end

-- Returns { [name]: behaviourModule }. Loads on the first call (serial phase only: require is not
-- allowed in parallel).
function BehaviorLoader.GetAll(): { [string]: any }
	if cache then
		return cache
	end
	local loaded = {}
	local server = AIEngine.GetServerPackage()
	loadFrom(server:FindFirstChild("Behaviors"), loaded, false)
	loadFrom(AIEngine.GetGameBehaviorsFolder(), loaded, true)
	cache = loaded
	return loaded
end

function BehaviorLoader.Get(name: string): any
	return BehaviorLoader.GetAll()[name]
end

return BehaviorLoader
