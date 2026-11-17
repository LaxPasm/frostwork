--!strict
--[[
	NotificationPresets
	====================================================================
	Frostwork Game Framework — Reusable notification preset library.

	Usage (server):
		local Presets = require(ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("NotificationPresets"))
		Presets.Register("MyPreset", { message = "...", type = "info", duration = 3 })
		Presets.MyPreset:Send(player)

	Usage (client):
		local Presets = require(...)
		Presets.MyPreset:Show()
		Presets.Custom:Show("Hello world", "success", 3, "gold")

	Games should register their own presets during Init or require a game-specific
	preset module that calls Presets.Register for all game notifications.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local NetworkBridge = require(FrostworkStorage:WaitForChild("NetworkBridge"))

export type PresetType = "info" | "success" | "warning" | "error"

export type PresetDef = {
	message: string,
	type: PresetType,
	duration: number,
	style: string?,
}

export type Preset = {
	Send: (self: Preset, player: Player) -> (),
	Show: (self: Preset) -> (),
	Message: string,
	Type: PresetType,
	Duration: number,
	Style: string,
}

local _registry: { [string]: PresetDef } = {}
local _presets: { [string]: Preset } = {}

local function _makePreset(name: string, def: PresetDef): Preset
	local preset: Preset = {
		Message = def.message,
		Type = def.type,
		Duration = def.duration,
		Style = def.style or "default",

		Send = function(self: Preset, player: Player)
			if player and player.Parent then
				NetworkBridge.Notification:FireClient(player, self.Message, self.Type, self.Duration, self.Style)
			end
		end,

		Show = function(self: Preset)
			local localPlayer = Players.LocalPlayer
			if not localPlayer then
				return
			end
			local ctrl = require(FrostworkStorage:WaitForChild("Packages"):WaitForChild("Registry")):Get("NotificationController")
			if ctrl then
				ctrl:Show(self.Message, self.Type, self.Duration, self.Style)
			end
		end,
	}
	return preset
end

local NotificationPresets = {}

function NotificationPresets.Register(name: string, def: PresetDef): Preset
	_registry[name] = def
	_presets[name] = _makePreset(name, def)
	return _presets[name]
end

function NotificationPresets.Get(name: string): Preset?
	return _presets[name]
end

-- ============================================================================
-- DYNAMIC PRESET BUILDER
-- ============================================================================

function NotificationPresets.Custom(message: string, type: PresetType, duration: number, style: string?): Preset
	return _makePreset("_temp", {
		message = message,
		type = type,
		duration = duration,
		style = style,
	})
end

return NotificationPresets