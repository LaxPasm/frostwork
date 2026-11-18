--!strict

--[[
	SettingsService
	Defines, validates, and stores per-player settings.
	Backs settings into PlayerState (replicated to client automatically via Replica).
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local Packages = FrostworkStorage:WaitForChild("Packages")
local Registry = require(Packages:WaitForChild("Registry"))
local Signal = require(Packages:WaitForChild("Signal"))

local PlayerState = require(FrostworkStorage:WaitForChild("PlayerState"):WaitForChild("PlayerStateServer"))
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
	Priority = 150, -- After PlayerDataService (200), before services that consume settings
	_registry = nil :: typeof(Registry)?,
}

-- // Internal state
local _definitions: { [string]: SettingDefinition } = {}
local _presets: { [string]: PresetValues } = {}
local _playerSettings: { [Player]: { [string]: any } } = setmetatable({}, { __mode = "k" }) :: any
local _changeSignals: { [Player]: { [string]: any } } = setmetatable({}, { __mode = "k" }) :: any
local _anyChangeSignals: { [Player]: any } = setmetatable({}, { __mode = "k" }) :: any
local _settingConnections: { [Player]: { any } } = setmetatable({}, { __mode = "k" }) :: any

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
	local savedSettings = PlayerState.Get(player, "Settings")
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

	PlayerState.Set(player, "Settings", reconciled)
	_playerSettings[player] = reconciled
end

-- // Internal: hook into PlayerState changes for a player

function SettingsService:_hookPlayerState(player: Player)
	if _settingConnections[player] then
		return
	end

	local conns: { any } = {}

	-- Re-reads the stored settings and tells the listeners about every key that differs from the mirror.
	-- PlayerState.SetPath runs the replica callbacks BEFORE it commits the write to profile.Data, so this must NOT run inside
	-- the callback: a read there returns the OLD value, which left the mirror one change behind and made SetSetting drop
	-- real changes (found 2026-10-13 by SaF JR while wiring Potato Mode).
	local function refresh()
		if player.Parent ~= Players then
			return
		end
		local settings = PlayerState.Get(player, "Settings")
		if typeof(settings) ~= "table" then
			return
		end
		local previous = _playerSettings[player]
		_playerSettings[player] = settings
		if previous == nil then
			return
		end

		local changed = false
		local playerSignals = _changeSignals[player]
		for key, newSetting in pairs(settings) do
			local oldSetting = previous[key]
			if oldSetting ~= newSetting then
				changed = true
				local signal = if playerSignals then playerSignals[key] else nil
				if signal then
					signal:Fire(newSetting, oldSetting)
				end
			end
		end
		if changed then
			local anySignal = _anyChangeSignals[player]
			if anySignal then
				anySignal:Fire("Settings", settings, previous)
			end
		end
	end

	-- Listen to any change under Settings root
	local conn = PlayerState.OnChanged(player, "Settings", function()
		task.defer(refresh)
	end)

	if conn then
		table.insert(conns, conn)
	end

	_settingConnections[player] = conns
end

function SettingsService:_unhookPlayerState(player: Player)
	local conns = _settingConnections[player]
	if conns then
		for _, conn in ipairs(conns) do
			pcall(function() conn:Disconnect() end)
		end
		_settingConnections[player] = nil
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

	local function onPlayerReady(player: Player)
		self:_reconcilePlayerSettings(player)
		self:_hookPlayerState(player)
	end

	-- Handle players already in-game
	for _, player in ipairs(Players:GetPlayers()) do
		if PlayerState.IsPlayerDataReady(player) then
			task.spawn(onPlayerReady, player)
		else
			local loadConn: any = nil
			local leaveConn: any = nil
			local function cleanUp()
				if loadConn then
					loadConn:Disconnect()
					loadConn = nil
				end
				if leaveConn then
					leaveConn:Disconnect()
					leaveConn = nil
				end
			end
			loadConn = PlayerState.ProfileLoaded:Connect(function(loadedPlayer: Player)
				if loadedPlayer == player then
					cleanUp()
					task.spawn(onPlayerReady, player)
				end
			end)
			leaveConn = Players.PlayerRemoving:Connect(function(leavingPlayer: Player)
				if leavingPlayer == player then
					cleanUp()
				end
			end)
			maid:Track(loadConn)
			maid:Track(leaveConn)
		end
	end

	maid:Track(Players.PlayerAdded:Connect(function(player)
		if PlayerState.IsPlayerDataReady(player) then
			task.spawn(onPlayerReady, player)
		else
			local loadConn: any = nil
			local leaveConn: any = nil
			local function cleanUp()
				if loadConn then
					loadConn:Disconnect()
					loadConn = nil
				end
				if leaveConn then
					leaveConn:Disconnect()
					leaveConn = nil
				end
			end
			loadConn = PlayerState.ProfileLoaded:Connect(function(loadedPlayer: Player)
				if loadedPlayer == player then
					cleanUp()
					task.spawn(onPlayerReady, player)
				end
			end)
			leaveConn = Players.PlayerRemoving:Connect(function(leavingPlayer: Player)
				if leavingPlayer == player then
					cleanUp()
				end
			end)
			maid:Track(loadConn)
			maid:Track(leaveConn)
		end
	end))

	maid:Track(Players.PlayerRemoving:Connect(function(player)
		self:_unhookPlayerState(player)
		_playerSettings[player] = nil
		_changeSignals[player] = nil
		_anyChangeSignals[player] = nil
	end))

	-- Client requests definitions (values are replicated via PlayerState / Replica)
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
	local definition = _definitions[key]
	return definition and definition.Default or nil
end

function SettingsService:GetAllSettings(player: Player): { [string]: any }
	local settings = _playerSettings[player]
	if not settings then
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

	local settings = _playerSettings[player]
	if not settings then
		warn("[SettingsService]: Player settings not ready for " .. player.Name)
		return false
	end

	-- Compare against the STORED value, not the local mirror: the mirror used to lag one change behind (see _hookPlayerState),
	-- and an "already that value" early return on a stale mirror silently dropped real changes.
	local stored = PlayerState.GetPath(player, "Settings." .. key)
	local oldValue = if stored ~= nil then stored else settings[key]
	if oldValue == validated then
		return true
	end

	-- Write through PlayerState so Replica replicates to client
	local success = PlayerState.SetPath(player, "Settings." .. key, validated)
	if not success then
		warn("[SettingsService]: Failed to write setting '" .. key .. "' for " .. player.Name)
		return false
	end

	-- Keep the mirror right straight away (the PlayerState hook refreshes it a step later, once the write is committed) and
	-- fire the signals here; the hook only fires them for changes made by anyone else.
	local mirror = _playerSettings[player] or settings
	mirror[key] = validated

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
