--!strict

--[[
	SettingsService
	Defines, validates, and stores per-player settings.
	Backs settings into PlayerData (Scribe, replicated to the owning client automatically).
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local Packages = FrostworkStorage:WaitForChild("Packages")
local Registry = require(Packages:WaitForChild("Registry"))
local Signal = require(Packages:WaitForChild("Signal"))

local PlayerData = require(FrostworkStorage:WaitForChild("PlayerData"))
local NetworkBridge = require(FrostworkStorage:WaitForChild("NetworkBridge"))

export type SettingType = "Integer" | "Boolean" | "Preset"

export type SettingDefinition = {
	Type: SettingType,
	Default: any,
	Min: number?,
	Max: number?,
	Category: string?,
	Presets: { string }?,
	DisplayName: string?,
	DisplayValues: { [string]: string }?,
}

export type PresetValues = { [string]: any }

local SettingsService = {
	Category = "Services",
	Priority = 150, -- Before services that consume per-player settings
	_registry = nil :: typeof(Registry)?,
}

-- // Internal state
local _definitions: { [string]: SettingDefinition } = {}
local _presets: { [string]: PresetValues } = {}
local _playerSettings: { [Player]: { [string]: any } } = setmetatable({}, { __mode = "k" }) :: any
local _changeSignals: { [Player]: { [string]: any } } = setmetatable({}, { __mode = "k" }) :: any
local _anyChangeSignals: { [Player]: any } = setmetatable({}, { __mode = "k" }) :: any
local _settingDisconnects: { [Player]: () -> () } = setmetatable({}, { __mode = "k" }) :: any

-- // Validation

function SettingsService:_validate(key: string, value: any): any
	local definition = _definitions[key]
	if not definition then
		return nil
	end

	if definition.Type == "Integer" then
		if typeof(value) ~= "number" or value ~= value or math.abs(value) == math.huge then
			return definition.Default
		end
		local clamped = math.floor(value + 0.5)
		if definition.Min ~= nil then
			clamped = math.max(clamped, definition.Min)
		end
		if definition.Max ~= nil then
			clamped = math.min(clamped, definition.Max)
		end
		return clamped
	elseif definition.Type == "Boolean" then
		if typeof(value) ~= "boolean" then
			return definition.Default
		end
		return value
	elseif definition.Type == "Preset" then
		if typeof(value) ~= "string" then
			return definition.Default
		end
		local allowed = definition.Presets
		if allowed then
			local valid = false
			for _, presetName in ipairs(allowed) do
				if presetName == value then
					valid = true
					break
				end
			end
			if not valid then
				return definition.Default
			end
		end
		return value
	else
		return definition.Default
	end
end

-- // Internal: reconcile saved settings against defaults and definitions

function SettingsService:_reconcilePlayerSettings(player: Player)
	local tree = PlayerData.TryGet(player)
	if not tree then
		return
	end

	local savedSettings = tree.Settings.Clone()
	if typeof(savedSettings) ~= "table" then
		savedSettings = {}
	end

	local reconciled: { [string]: any } = {}

	for key, definition in pairs(_definitions) do
		reconciled[key] = definition.Default
	end

	for key, value in pairs(savedSettings) do
		if _definitions[key] then
			reconciled[key] = self:_validate(key, value)
		end
	end

	tree.Settings.Set(reconciled)
	_playerSettings[player] = table.clone(reconciled)
end

-- // Internal: hook into Scribe Settings changes for a player

function SettingsService:_hookPlayerData(player: Player)
	if _settingDisconnects[player] then
		return
	end

	local tree = PlayerData.TryGet(player)
	if not tree then
		return
	end

	local function refresh()
		if player.Parent ~= Players or not PlayerData.IsReady(player) then
			return
		end
		local currentTree = PlayerData.TryGet(player)
		if not currentTree then
			return
		end
		local settings = currentTree.Settings.Clone()
		if typeof(settings) ~= "table" then
			return
		end
		local previous = _playerSettings[player]
		_playerSettings[player] = settings
		if previous == nil then
			return
		end

		local playerSignals = _changeSignals[player]
		local anySignal = _anyChangeSignals[player]
		for key, newSetting in pairs(settings) do
			local oldSetting = previous[key]
			if oldSetting ~= newSetting then
				local signal = if playerSignals then playerSignals[key] else nil
				if signal then
					signal:Fire(newSetting, oldSetting)
				end
				if anySignal then
					anySignal:Fire(key, newSetting, oldSetting)
				end
			end
		end
	end

	local disconnect = tree.Settings.Changed(function()
		refresh()
	end)

	_settingDisconnects[player] = disconnect
end

function SettingsService:_unhookPlayerData(player: Player)
	local disconnect = _settingDisconnects[player]
	if disconnect then
		_settingDisconnects[player] = nil
		pcall(disconnect)
	end
end

-- // Lifecycle

function SettingsService:Init(registry: typeof(Registry), _path: string)
	self._registry = registry

	self:RegisterSetting("MusicVolume", {
		Type = "Preset",
		Default = "medium",
		Category = "Audio",
		Presets = {
			"off",
			"very_low",
			"low",
			"medium",
			"high",
		},
		DisplayName = "Music Volume",
		DisplayValues = {
			off = "Off",
			very_low = "Very Low",
			low = "Low",
			medium = "Medium",
			high = "High",
		},
	})

	self:RegisterSetting("PotatoMode", {
		Type = "Boolean",
		Default = false,
		DisplayName = "Potato Mode",
		DisplayValues = {
			["true"] = "ON",
			["false"] = "OFF",
		},
	})
end

function SettingsService:Start()
	local maid = Registry:GetMaid(self)

	maid:Track(PlayerData.OnPlayerReady(function(player: Player)
		self:_reconcilePlayerSettings(player)
		self:_hookPlayerData(player)
	end))

	maid:Track(Players.PlayerRemoving:Connect(function(player)
		self:_unhookPlayerData(player)
		_playerSettings[player] = nil
		local sigs = _changeSignals[player]
		if sigs then
			for _, sig in pairs(sigs) do
				if type(sig) == "table" and type(sig.Destroy) == "function" then
					sig:Destroy()
				end
			end
			_changeSignals[player] = nil
		end
		local anySig = _anyChangeSignals[player]
		if anySig then
			if type(anySig) == "table" and type(anySig.Destroy) == "function" then
				anySig:Destroy()
			end
			_anyChangeSignals[player] = nil
		end
	end))

	maid:Track(function()
		for player in pairs(_settingDisconnects) do
			self:_unhookPlayerData(player)
		end
	end)

	-- Client requests definitions (values are replicated via PlayerData / Scribe)
	maid:Track(NetworkBridge.SettingsRequest.OnServerEvent:Connect(function(player: Player)
		local payload = {
			definitions = {},
		}
		for k, v in pairs(_definitions) do
			payload.definitions[k] = v
		end
		NetworkBridge.SettingsSync:FireClient(player, HttpService:JSONEncode(payload))
	end))

	-- Client requests a setting change
	maid:Track(NetworkBridge.SettingsSet.OnServerEvent:Connect(function(player: Player, key: string, valueJson: string)
		if typeof(key) ~= "string" or not _definitions[key] or typeof(valueJson) ~= "string" or #valueJson > 256 then
			return
		end
		local success, decoded = pcall(HttpService.JSONDecode, HttpService, valueJson)
		if not success then
			warn("[SettingsService]: Failed to decode SettingsSet value for key '" .. key .. "'")
			return
		end
		self:SetSetting(player, key, decoded)
	end))
end

-- // Registration API

function SettingsService:RegisterSetting(key: string, definition: SettingDefinition)
	assert(typeof(key) == "string" and #key > 0, "[SettingsService]: Setting key must be a non-empty string")
	assert(typeof(definition) == "table", "[SettingsService]: Setting definition must be a table")
	assert(definition.Type == "Integer" or definition.Type == "Boolean" or definition.Type == "Preset", "[SettingsService]: Setting type must be 'Integer', 'Boolean', or 'Preset'")
	assert(definition.Default ~= nil, "[SettingsService]: Setting must have a Default value")

	if definition.Type == "Integer" then
		assert(typeof(definition.Default) == "number", "[SettingsService]: Integer setting Default must be a number")
		if definition.Min ~= nil then
			assert(typeof(definition.Min) == "number", "[SettingsService]: Min must be a number")
		end
		if definition.Max ~= nil then
			assert(typeof(definition.Max) == "number", "[SettingsService]: Max must be a number")
		end
	elseif definition.Type == "Boolean" then
		assert(typeof(definition.Default) == "boolean", "[SettingsService]: Boolean setting Default must be a boolean")
	elseif definition.Type == "Preset" then
		assert(typeof(definition.Default) == "string", "[SettingsService]: Preset setting Default must be a string")
		assert(typeof(definition.Presets) == "table" and #definition.Presets > 0, "[SettingsService]: Preset setting must define a non-empty Presets array")
		local defaultValid = false
		for _, presetName in ipairs(definition.Presets) do
			assert(typeof(presetName) == "string", "[SettingsService]: All Preset values must be strings")
			if presetName == definition.Default then
				defaultValid = true
			end
		end
		assert(defaultValid, "[SettingsService]: Preset Default must be one of the defined Presets")
	end

	_definitions[key] = definition
end

function SettingsService:RegisterPreset(name: string, values: PresetValues)
	assert(typeof(name) == "string" and #name > 0, "[SettingsService]: Preset name must be a non-empty string")
	assert(typeof(values) == "table", "[SettingsService]: Preset values must be a table")
	_presets[name] = values
end

-- // Per-player read API

function SettingsService:GetSetting(player: Player, key: string): any
	local settings = _playerSettings[player]
	if settings and settings[key] ~= nil then
		return settings[key]
	end
	if PlayerData.IsReady(player) then
		local tree = PlayerData.TryGet(player)
		if tree then
			local stored = tree.Settings.Child(key).Get()
			if stored ~= nil then
				return stored
			end
		end
	end
	local definition = _definitions[key]
	return definition and definition.Default or nil
end

function SettingsService:GetAllSettings(player: Player): { [string]: any }
	local settings = _playerSettings[player]
	if not settings then
		local tree = PlayerData.TryGet(player)
		if tree then
			local cloned = tree.Settings.Clone()
			if typeof(cloned) == "table" then
				return cloned
			end
		end
		return {}
	end
	local copy: { [string]: any } = {}
	for k, v in pairs(settings) do
		copy[k] = v
	end
	return copy
end

function SettingsService:GetSettingDefinition(key: string): SettingDefinition?
	return _definitions[key]
end

-- // Per-player write API

function SettingsService:SetSetting(player: Player, key: string, value: any): boolean
	local definition = _definitions[key]
	if not definition then
		warn("[SettingsService]: Attempt to set unregistered setting '" .. tostring(key) .. "'")
		return false
	end

	local validated = self:_validate(key, value)
	if validated == nil then
		return false
	end

	local tree = PlayerData.TryGet(player)
	local settings = _playerSettings[player]
	if not tree or not settings then
		warn("[SettingsService]: Player settings not ready for " .. player.Name)
		return false
	end

	local stored = tree.Settings.Child(key).Get()
	local oldValue = if stored ~= nil then stored else settings[key]
	if oldValue == validated then
		return true
	end

	local previousMirrorValue = settings[key]
	settings[key] = validated

	local success, writeErr = pcall(function()
		tree.Settings.Child(key).Set(validated)
	end)
	if not success then
		settings[key] = previousMirrorValue
		warn("[SettingsService]: Failed to write setting '" .. key .. "' for " .. player.Name .. ": " .. tostring(writeErr))
		return false
	end

	local playerSignals = _changeSignals[player]
	if playerSignals and playerSignals[key] then
		playerSignals[key]:Fire(validated, oldValue)
	end

	local anySignal = _anyChangeSignals[player]
	if anySignal then
		anySignal:Fire(key, validated, oldValue)
	end

	return true
end

function SettingsService:ApplyPreset(player: Player, presetName: string): boolean
	local preset = _presets[presetName]
	if not preset then
		warn("[SettingsService]: Preset '" .. tostring(presetName) .. "' not found")
		return false
	end

	for key, value in pairs(preset) do
		self:SetSetting(player, key, value)
	end

	return true
end

-- // Change notification API

function SettingsService:ListenToChange(player: Player, key: string, callback: (newValue: any, oldValue: any) -> ()): any
	if not _changeSignals[player] then
		_changeSignals[player] = {}
	end
	if not _changeSignals[player][key] then
		_changeSignals[player][key] = Signal()
	end
	return _changeSignals[player][key]:Connect(callback)
end

function SettingsService:ListenToAnyChange(player: Player, callback: (key: string, newValue: any, oldValue: any) -> ()): any
	if not _anyChangeSignals[player] then
		_anyChangeSignals[player] = Signal()
	end
	return _anyChangeSignals[player]:Connect(callback)
end

-- // Utility API

function SettingsService:GetPreset(name: string): PresetValues?
	return _presets[name]
end

function SettingsService:GetRegisteredSettings(): { [string]: SettingDefinition }
	local copy: { [string]: SettingDefinition } = {}
	for k, v in pairs(_definitions) do
		copy[k] = v
	end
	return copy
end

function SettingsService:GetRegisteredPresets(): { [string]: PresetValues }
	local copy: { [string]: PresetValues } = {}
	for k, v in pairs(_presets) do
		copy[k] = v
	end
	return copy
end

return SettingsService
