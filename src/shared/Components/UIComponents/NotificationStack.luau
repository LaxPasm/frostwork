--!strict
--[[
	NotificationStack
	====================================================================
	Root container for notification toasts. Stacks them vertically at
	top-center of screen with safe margins for mobile.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Packages = ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("Packages")
local Roact = require(Packages:WaitForChild("Roact"))
local NotificationToast = require(script.Parent:WaitForChild("NotificationToast"))

export type NotificationData = {
	id: string,
	message: string,
	type: string,
	style: string?,
	isExiting: boolean,
}

export type Props = {
	notifications: { NotificationData },
	onExitComplete: (id: string) -> (),
}

local function NotificationStack(props: Props)
	local children: { [string]: any } = {
		Layout = Roact.createElement("UIListLayout", {
			Padding = UDim.new(0, 8),
			HorizontalAlignment = Enum.HorizontalAlignment.Center,
			VerticalAlignment = Enum.VerticalAlignment.Top,
			SortOrder = Enum.SortOrder.LayoutOrder,
		}),
		TopPadding = Roact.createElement("UIPadding", {
			PaddingTop = UDim.new(0, 48),
		}),
	}

	for _, notification in ipairs(props.notifications) do
		children["Toast_" .. notification.id] = Roact.createElement(NotificationToast, {
			id = notification.id,
			message = notification.message,
			type = notification.type,
			style = notification.style,
			isExiting = notification.isExiting,
			onExitComplete = props.onExitComplete,
		})
	end

	return Roact.createElement("Frame", {
		Name = "NotificationStack",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
	}, children)
end

return NotificationStack
