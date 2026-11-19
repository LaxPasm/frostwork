--!strict
-- Frostwork Game Framework — Proprietary (Frostwork Productions usage only. All rights reserved.)

-- // Game Services Import
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CollectionService = game:GetService("CollectionService")
local ServerScriptService = game:GetService("ServerScriptService")
local RunService = game:GetService("RunService")

local FrostworkServer = ServerScriptService:WaitForChild("Frostwork Server")
local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")

-- // Packages Import
local Packages = FrostworkStorage:WaitForChild("Packages")
local Registry = require(Packages:WaitForChild("Registry"))

--[[ // Discovery (FGF 1.10+)
	* A ModuleScript anywhere under ServerScriptService registers when its name ends in "Service", OR when it has
	  the attribute FW_Register = true. FW_Register = false keeps a "...Service" module out (an imported helper).
	* Two modules with the same name: the first registers, the second is reported (they used to make lookups
	  pick one unpredictably).
	* Every failure is a red ERROR, not a yellow warning, and the summary repeats it, so a missing system shows.
	* A name containing "." still registers but warns: dot-path tools cannot address it. ]]
local function report(message: string)
	task.spawn(error, message, 0)
end

-- // Boot PlayerData (Scribe) immediately before service discovery & lifecycle
local pdOk, PlayerData = pcall(function()
	return require(FrostworkStorage:WaitForChild("PlayerData"))
end)
if not pdOk then
	report("[ServerServicing] Failed to initialize PlayerData (Scribe): " .. tostring(PlayerData))
end

local function shouldRegister(module: ModuleScript): boolean
	local flag = module:GetAttribute("FW_Register")
	if flag == false then
		return false
	end
	return flag == true or string.match(module.Name, "Service$") ~= nil
end

-- // Register Services
local registeredCount = 0
local failedCount = 0
local failedNames: { string } = {}
local seenNames: { [string]: string } = {}

for _, Service in ipairs(ServerScriptService:GetDescendants()) do
	if Service:IsA("ModuleScript") and shouldRegister(Service) then
		local fullName = Service:GetFullName()
		if seenNames[Service.Name] then
			failedCount += 1
			table.insert(failedNames, Service.Name)
			report(("[ServerServicing] Two modules are named '%s': %s and %s. Only the first was registered; rename one."):format(Service.Name, seenNames[Service.Name], fullName))
			continue
		end
		seenNames[Service.Name] = fullName

		if string.find(Service.Name, ".", 1, true) then
			warn("[ServerServicing] '" .. fullName .. "' has a '.' in its name; dot-path tools cannot address it. Rename it.")
		end

		local ok, ServiceModule = pcall(require, Service)
		if ok then
			local regOk, regErr = pcall(Registry.Register, Registry, Service.Name, ServiceModule)
			if regOk then
				registeredCount += 1
			else
				failedCount += 1
				table.insert(failedNames, Service.Name)
				report("[ServerServicing] Failed to register '" .. fullName .. "': " .. tostring(regErr))
			end
		else
			failedCount += 1
			table.insert(failedNames, Service.Name)
			report("[ServerServicing] Failed to require '" .. fullName .. "': " .. tostring(ServiceModule))
		end
	end
end

if failedCount > 0 then
	report("[ServerServicing] " .. failedCount .. " service(s) did NOT load and are missing from the game: " .. table.concat(failedNames, ", ") .. ". See the errors above.")
end

-- // Register Util - Registry Utilities Module
local utilOk, utilErr = pcall(function()
	Registry:Register("RegistryUtil", require(FrostworkStorage:WaitForChild("RegistryUtil")))
end)
if not utilOk then
	report("[ServerServicing] Failed to register RegistryUtil: " .. tostring(utilErr))
end

-- // Run Lifecycle
local lifeOk, lifeErr = pcall(Registry.RunLifecycle, Registry)
if not lifeOk then
	report("[ServerServicing] RunLifecycle failed: " .. tostring(lifeErr))
end

-- // Check Game Framework Info
local ModelTools = require(Packages:WaitForChild("ModelTools"))

local FGF = require(FrostworkServer:WaitForChild("FGFVersion"))

-- // A live server must not run on a non-Live data store mode
if pdOk and not RunService:IsStudio() and PlayerData.IsMock() then
	report(('[ServerServicing] PlayerData.Mode is "%s" on a LIVE server: player data is not saving to the live DataStore. Set Mode = "Live" before release.'):format(tostring(PlayerData.Mode)))
end

--[[ // Startup tags (FGF 1.10: namespaced)
	FW_DeactivateOnStart: a Model or BasePart is switched off (ModelTools:DeactivateModel) when the server starts.
	FW_DeleteOnStart: the instance is destroyed when the server starts.
	These were the bare tags "Node" and "Delete", which ordinary content could carry for its own reasons and then
	vanish. The old names are no longer acted on; if anything still carries them, a warning says so. ]]
local DEACTIVATE_TAG = "FW_DeactivateOnStart"
local DELETE_TAG = "FW_DeleteOnStart"

for _, node in ipairs(CollectionService:GetTagged(DEACTIVATE_TAG)) do
	if node:IsA("Model") or node:IsA("BasePart") then
		ModelTools:DeactivateModel(node)
	end
end

for _, Item in ipairs(CollectionService:GetTagged(DELETE_TAG)) do
	Item:Destroy()
end

for oldTag, newTag in { Node = DEACTIVATE_TAG, Delete = DELETE_TAG } do
	local count = #CollectionService:GetTagged(oldTag)
	if count > 0 then
		warn(("[ServerServicing] %d instance(s) carry the old startup tag '%s', which FGF 1.10 no longer acts on. Use '%s' if they should still be affected at startup."):format(count, oldTag, newTag))
	end
end
