--!strict
--!optimize 2

--[[
	NotificationController
	====================================================================
	Frostwork Game Framework — Built-in notification toast system.

	Built with Roact. Mounts under FrostworkGui's "Notifications" layer.

	API:
		NotificationController:Show(message, type, duration, style)
		  type: "info" | "success" | "warning" | "error"
		  duration: seconds (default 3)
		  style: "default" | "gold" | "glass" | "dark" (default "default")

	Server push:
		NetworkBridge.Notification:FireClient(player, msg, type, duration, style)
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local Packages = FrostworkStorage:WaitForChild("Packages")
local Registry = require(Packages:WaitForChild("Registry"))
local Roact = require(Packages:WaitForChild("Roact"))
local NetworkBridge = require(FrostworkStorage:WaitForChild("NetworkBridge"))

local UIComponents = FrostworkStorage:WaitForChild("Components"):WaitForChild("UIComponents")
local FrostworkGui = require(UIComponents:WaitForChild("FrostworkGui"))
local NotificationStack = require(UIComponents:WaitForChild("NotificationStack"))

export type NotificationType = "info" | "success" | "warning" | "error"

export type ActiveNotification = {
	id: string,
	message: string,
	type: NotificationType,
	style: string?,
	isExiting: boolean,
}

local NotificationController = {
	Category = "Controllers",
}

local _notifications: { ActiveNotification } = {}
local _nextId = 0
local _roactHandle: any = nil
local _exitTimers: { [string]: thread } = {}

local function _updateTree()
	local element = Roact.createElement(NotificationStack, {
		notifications = _notifications,
		onExitComplete = function(id: string)
			NotificationController:_onExitComplete(id)
		end,
	})

	if _roactHandle then
		_roactHandle = Roact.update(_roactHandle, element)
	end
end

function NotificationController:_onExitComplete(id: string)
	for i, n in ipairs(_notifications) do
		if n.id == id then
			table.remove(_notifications, i)
			break
		end
	end
	_exitTimers[id] = nil
	_updateTree()
end

function NotificationController:_startExit(id: string)
	for _, n in ipairs(_notifications) do
		if n.id == id then
			if n.isExiting then
				return
			end
			n.isExiting = true
			_updateTree()
			return
		end
	end
end

function NotificationController:Show(message: string, type: NotificationType, duration: number?, style: string?)
	duration = duration or 3
	style = style or "default"
	_nextId += 1
	local id = tostring(_nextId)

	table.insert(_notifications, {
		id = id,
		message = message,
		type = type,
		style = style,
		isExiting = false,
	})
	_updateTree()

	_exitTimers[id] = task.delay(duration :: number, function()
		self:_startExit(id)
	end)
end

function NotificationController:Init()
end

function NotificationController:Start()
	local localPlayer = Players.LocalPlayer
	if not localPlayer then
		return
	end

	local maid = Registry:GetMaid(self)

	-- Mount Roact tree
	local layer = FrostworkGui.GetLayer("Notifications")
	local element = Roact.createElement(NotificationStack, {
		notifications = {},
		onExitComplete = function(id: string)
			self:_onExitComplete(id)
		end,
	})
	_roactHandle = Roact.mount(element, layer)

	maid:Track(function()
		if _roactHandle then
			Roact.unmount(_roactHandle)
			_roactHandle = nil
		end
		for id, timer in pairs(_exitTimers) do
			pcall(task.cancel, timer)
			_exitTimers[id] = nil
		end
		table.clear(_notifications)
	end)

	-- Listen to server-pushed notifications
	maid:Track(NetworkBridge.Notification.OnClientEvent:Connect(
		function(message: string, type: string, duration: number, style: string)
			self:Show(message, type :: NotificationType, duration, style)
		end
	))
end

return NotificationController