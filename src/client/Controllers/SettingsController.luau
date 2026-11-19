--!strict

local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local LocalPlayer = Players.LocalPlayer
assert(LocalPlayer, "[SettingsController]: LocalPlayer not available")

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local Packages = FrostworkStorage:WaitForChild("Packages")
local TopbarPlus = require(Packages:WaitForChild("TopbarPlus"))
local NetworkBridge = require(FrostworkStorage:WaitForChild("NetworkBridge"))
local PlayerData = require(FrostworkStorage:WaitForChild("PlayerData"))

local COLOR_ON = Color3.fromRGB(0, 255, 100)
local COLOR_OFF = Color3.fromRGB(255, 60, 60)
local COLOR_DEFAULT = Color3.fromRGB(255, 255, 255)

local SettingsController = {
	Category = "Controllers",
	_registry = nil :: any,
	_settings = {} :: { [string]: any },
	_definitions = {} :: { [string]: any },
	_settingIcons = {} :: { [string]: any },
	_mainIcon = nil :: any,
	_initialized = false,
}

function SettingsController:Init(registry: any)
	self._registry = registry
end

function SettingsController:_computeNextValue(_key: string, current: any, definition: any): any
	if definition.Type == "Boolean" then
		return not current
	elseif definition.Type == "Preset" then
		local presets = definition.Presets
		if not presets or #presets == 0 then
			return current
		end
		local idx = table.find(presets, current) or 1
		local nextIdx = idx % #presets + 1
		return presets[nextIdx]
	elseif definition.Type == "Integer" then
		local base = if type(current) == "number" then current else (definition.Default or definition.Min or 0)
		local nextVal = base + 1
		if definition.Max ~= nil and nextVal > definition.Max then
			nextVal = definition.Min or 0
		end
		return nextVal
	end
	return current
end

function SettingsController:_formatValue(value: any, definition: any): string
	local raw = tostring(value)

	if definition.DisplayValues and definition.DisplayValues[raw] then
		return definition.DisplayValues[raw]
	end

	if definition.Type == "Boolean" then
		return value == true and "ON" or "OFF"
	elseif definition.Type == "Preset" then
		return raw:gsub("_", " "):gsub("%f[%a]%l", string.upper)
	end

	return raw
end

function SettingsController:_formatLabel(key: string, value: any): (string, Color3)
	local definition = self._definitions[key]
	if not definition then
		return key .. ": " .. tostring(value), COLOR_DEFAULT
	end

	local name = definition.DisplayName or key:gsub("(%l)(%u)", "%1 %2"):gsub("%f[%a]%l", string.upper)
	local displayValue = self:_formatValue(value, definition)
	local text = name .. ": " .. displayValue

	local color = COLOR_DEFAULT
	if definition.Type == "Boolean" then
		color = value == true and COLOR_ON or COLOR_OFF
	end

	return text, color
end

function SettingsController:_refreshLabel(key: string)
	local icon = self._settingIcons[key]
	if not icon then
		return
	end

	local labelText, color = self:_formatLabel(key, self._settings[key])
	icon:setLabel(labelText)
	icon:setTextColor(color)
end

function SettingsController:_buildDropdown()
	local mainIcon = self._mainIcon
	if not mainIcon then
		return
	end

	for key, definition in pairs(self._definitions) do
		if self._settings[key] == nil and definition.Default ~= nil then
			self._settings[key] = definition.Default
		end

		local icon = TopbarPlus.new()
		icon:setName("Setting_" .. key)
		icon:oneClick()
		icon:joinDropdown(mainIcon)

		icon.selected:Connect(function()
			local now = os.clock()
			if icon._lastClick and (now - icon._lastClick) < 0.15 then
				return
			end
			icon._lastClick = now

			local current = self._settings[key]
			local newValue = self:_computeNextValue(key, current, definition)
			self._settings[key] = newValue
			self:_refreshLabel(key)
			NetworkBridge.SettingsSet:FireServer(key, HttpService:JSONEncode(newValue))
		end)

		self._settingIcons[key] = icon
		self:_refreshLabel(key)
	end
end

function SettingsController:_updateAllLabels()
	for key in pairs(self._definitions) do
		self:_refreshLabel(key)
	end
end

function SettingsController:_applySettingsValues(values: { [string]: any })
	if typeof(values) ~= "table" then
		return
	end
	self._settings = values
	if self._initialized then
		self:_updateAllLabels()
	end
end

function SettingsController:Start()
	local maid = self._registry:GetMaid(self)
	-- Create main settings icon
	local mainIcon = TopbarPlus.new()
	mainIcon:setName("SettingsMenu")
	mainIcon:setLabel("Settings")
	mainIcon:setRight()
	self._mainIcon = mainIcon
	maid:Track(function()
		for k, icon in pairs(self._settingIcons) do
			pcall(function()
				icon:destroy()
			end)
			self._settingIcons[k] = nil
		end
		if self._mainIcon then
			pcall(function()
				self._mainIcon:destroy()
			end)
			self._mainIcon = nil
		end
		self._initialized = false
	end)

	-- Request definitions from server (values come via PlayerData / Scribe replication)
	NetworkBridge.SettingsRequest:FireServer()

	-- Listen for definitions from server
	maid:Track(NetworkBridge.SettingsSync.OnClientEvent:Connect(function(payloadJson: string)
		local success, payload = pcall(HttpService.JSONDecode, HttpService, payloadJson)
		if not success or typeof(payload) ~= "table" then
			warn("[SettingsController]: Failed to decode SettingsSync payload")
			warn("  Raw payload: " .. tostring(payloadJson))
			warn("  Decode error: " .. tostring(payload))
			return
		end

		if payload.definitions then
			self._definitions = payload.definitions
		end

		if PlayerData.Client.IsReady() then
			local latest = PlayerData.Client.Settings.Clone()
			if typeof(latest) == "table" then
				self._settings = latest
			end
		end

		if not self._initialized then
			self:_buildDropdown()
			self._initialized = true
		else
			self:_updateAllLabels()
		end
	end))

	-- Apply initial snapshot once PlayerData.Client is ready
	maid:Track(PlayerData.ClientReady(function(clientData: any)
		local settings = clientData.Settings.Clone()
		if typeof(settings) == "table" then
			self:_applySettingsValues(settings)
		end
	end))

	-- Listen to live Scribe Settings updates (returns a disconnect function)
	local disconnectSettings = PlayerData.Client.Settings.Changed(function()
		local settings = PlayerData.Client.Settings.Clone()
		if typeof(settings) == "table" then
			self:_applySettingsValues(settings)
		end
	end)
	maid:Track(disconnectSettings)
end

return SettingsController
