--!strict
-- Frostwork Game Framework — Proprietary (Frostwork Productions usage only. All rights reserved.)

-- // Game Services Import
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local FrostworkClient = script.Parent
local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")

-- // Packages Import
local Packages = FrostworkStorage:WaitForChild("Packages")
local Registry = require(Packages:WaitForChild("Registry"))

--[[ // Discovery (FGF 1.10+), the same rules as ServerServicing:
	* registers names ending in "Controller", or any ModuleScript with the attribute FW_Register = true;
	  FW_Register = false keeps a "...Controller" module out.
	* a second module with an already-registered name is reported and skipped.
	* failures are red ERRORS and repeated in the summary; a "." in a name warns. ]]
local function report(message: string)
	task.spawn(error, message, 0)
end

-- // Boot PlayerData (Scribe Client) immediately so the Hello handshake starts right away
local pdOk, pdErr = pcall(function()
	require(FrostworkStorage:WaitForChild("PlayerData"))
end)
if not pdOk then
	report("[ClientServicing] Failed to initialize PlayerData (Scribe): " .. tostring(pdErr))
end

local function shouldRegister(module: ModuleScript): boolean
	local flag = module:GetAttribute("FW_Register")
	if flag == false then
		return false
	end
	return flag == true or string.match(module.Name, "Controller$") ~= nil
end

-- // Register Controllers
local registeredCount = 0
local failedCount = 0
local failedNames: { string } = {}
local seenNames: { [string]: string } = {}

for _, Service in ipairs(FrostworkClient.Parent:GetDescendants()) do
	if Service:IsA("ModuleScript") and shouldRegister(Service) then
		local fullName = Service:GetFullName()
		if seenNames[Service.Name] then
			failedCount += 1
			table.insert(failedNames, Service.Name)
			report("[ClientServicing] Two modules are named '" .. Service.Name .. "': " .. seenNames[Service.Name] .. " and " .. fullName .. ". Only the first was registered; rename one.")
			continue
		end
		seenNames[Service.Name] = fullName

		if string.find(Service.Name, ".", 1, true) then
			warn("[ClientServicing] '" .. fullName .. "' has a '.' in its name; dot-path tools cannot address it. Rename it.")
		end

		local ok, ControllerModule = pcall(require, Service)
		if ok then
			local regOk, regErr = pcall(Registry.Register, Registry, Service.Name, ControllerModule)
			if regOk then
				registeredCount += 1
			else
				failedCount += 1
				table.insert(failedNames, Service.Name)
				report("[ClientServicing] Failed to register '" .. fullName .. "': " .. tostring(regErr))
			end
		else
			failedCount += 1
			table.insert(failedNames, Service.Name)
			report("[ClientServicing] Failed to require '" .. fullName .. "': " .. tostring(ControllerModule))
		end
	end
end

if failedCount > 0 then
	report("[ClientServicing] " .. failedCount .. " controller(s) did NOT load: " .. table.concat(failedNames, ", ") .. ". See the errors above.")
end

-- // Register Util - Registry Utilities Module
local utilOk, utilErr = pcall(function()
	Registry:Register("RegistryUtil", require(FrostworkStorage:WaitForChild("RegistryUtil")))
end)
if not utilOk then
	report("[ClientServicing] Failed to register RegistryUtil: " .. tostring(utilErr))
end

--[[ // Expressive Prompts Init.

     THIS IS LOAD-BEARING, NOT COSMETIC. ExpressivePrompts is the renderer for
     every Style = Custom ProximityPrompt. Roblox draws nothing at all for a
     Custom prompt - that is the whole meaning of Custom - so with no renderer
     registered, every Custom prompt in the game is invisible and
     un-actionable, with no error anywhere to say why.

     A PROMPT YOU RENDER YOURSELF: give that ProximityPrompt the attribute
     ExpressivePrompts = false (FGF 1.10) and ExpressivePrompts leaves it alone,
     so your renderer is the only one drawing it (and a Default-style prompt
     with that attribute keeps Roblox's stock UI). Without the attribute both
     renderers would draw it - two panels on the same pixels. Only comment this
     block out if you replace the renderer for EVERY prompt.

     KNOWN LIMITATION: ExpressivePrompts reads ActionText once when a prompt
     appears and never re-reads it, so a price that changes while the prompt
     is open shows stale. A replacement renderer should fix that. ]]
local epOk, epErr = pcall(function()
	local EP = require(Packages:WaitForChild("ExpressivePrompts"))
	EP.Init()
end)
if not epOk then
	report("[ClientServicing] ExpressivePrompts init failed (Custom-style prompts will be invisible): " .. tostring(epErr))
end

-- // Run Lifecycle
local lifeOk, lifeErr = pcall(Registry.RunLifecycle, Registry)
if not lifeOk then
	report("[ClientServicing] RunLifecycle failed: " .. tostring(lifeErr))
end
