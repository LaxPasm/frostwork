--!strict
--[[
	NotificationToast
	====================================================================
	Individual notification toast with theming + particle FX support.
	Manually positioned — no UIListLayout. Height computed from text content.
	Scale-based width.
--]]

local TweenService = game:GetService("TweenService")
local TextService = game:GetService("TextService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Packages = ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("Packages")
local RoactFolder = Packages:WaitForChild("Roact")
local Roact = require(RoactFolder)

local NotificationStyles = require(ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("NotificationStyles"))
local ToastParticleFX = require(ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("ToastParticleFX"))

local ENTER_TWEEN = TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local EXIT_TWEEN = TweenInfo.new(0.25, Enum.EasingStyle.Quad, Enum.EasingDirection.In)

local PAD_X = 16
local PAD_Y = 12
local HEADER_H = 18
local DIVIDER_H = 1
local GAP = 8
local TEXT_SIZE = 14
local FONT = Enum.Font.GothamMedium
local MIN_WIDTH = 250
local MAX_WIDTH = 500
local ACCENT_W = 4

local TYPE_HEADERS: { [string]: string } = {
	info = "Information",
	success = "Success",
	warning = "Warning",
	error = "Error",
}

export type Props = {
	id: string,
	message: string,
	type: string,
	style: string?,
	isExiting: boolean,
	onExitComplete: (id: string) -> (),
}

local NotificationToast = Roact.Component:extend("NotificationToast")

function NotificationToast:init()
	self._opacityBinding, self._setOpacity = Roact.createBinding(0)
	self._opacityDriver = Instance.new("NumberValue")
	self._enterTween = nil :: Tween?
	self._exitTween = nil :: Tween?
	self._viewportConn = nil :: RBXScriptConnection?
	self._particleEmitterId = nil :: string?
end

function NotificationToast:_getStyle()
	local styleName = self.props.style or "default"
	local style = NotificationStyles.Get(styleName)
	if not style then
		style = NotificationStyles.Get("default") :: any
	end
	return style
end

function NotificationToast:_textHeight(viewportX: number): number
	local widthPx = math.clamp(viewportX * 0.35, MIN_WIDTH, MAX_WIDTH)
	local textW = widthPx - (PAD_X * 2) - ACCENT_W
	local bounds = TextService:GetTextSize(
		self.props.message,
		TEXT_SIZE,
		FONT,
		Vector2.new(math.max(textW, 50), math.huge)
	)
	return bounds.Y
end

function NotificationToast:_totalHeight(viewportX: number): number
	local textH = self:_textHeight(viewportX)
	local contentH = HEADER_H + GAP + DIVIDER_H + GAP + textH
	return PAD_Y + contentH + PAD_Y
end

function NotificationToast:_cancelTweens()
	if self._enterTween then self._enterTween:Cancel() end
	if self._exitTween then self._exitTween:Cancel() end
	self._enterTween = nil
	self._exitTween = nil
end

function NotificationToast:_playEnter()
	self:_cancelTweens()
	self._opacityDriver.Value = 0
	self._enterTween = TweenService:Create(self._opacityDriver, ENTER_TWEEN, { Value = 1 })
	self._enterTween:Play()
end

function NotificationToast:_playExit()
	self:_cancelTweens()
	self._exitTween = TweenService:Create(self._opacityDriver, EXIT_TWEEN, { Value = 0 })
	self._exitTween.Completed:Once(function(playbackState: Enum.PlaybackState)
		if playbackState == Enum.PlaybackState.Completed then
			self.props.onExitComplete(self.props.id)
		end
	end)
	self._exitTween:Play()
end

function NotificationToast:_spawnParticles(frame: GuiObject)
	local style = self:_getStyle()
	if not style.ParticleEffect then
		return
	end
	if not ToastParticleFX.IsReady() then
		return
	end
	local id = ToastParticleFX.Play(style.ParticleEffect, frame)
	if id then
		self._particleEmitterId = id
	end
end

function NotificationToast:_cleanupParticles()
	if self._particleEmitterId then
		ToastParticleFX.Stop(self._particleEmitterId)
		self._particleEmitterId = nil
	end
end

function NotificationToast:didMount()
	self:_playEnter()
	self._opacityDriver.Changed:Connect(function(v: number)
		self._setOpacity(v)
	end)

	local cam = Workspace.CurrentCamera
	if cam then
		self._viewportConn = cam:GetPropertyChangedSignal("ViewportSize"):Connect(function()
			self:setState({})
		end)
	end

	-- Spawn particles after frame is rendered
	task.delay(0.05, function()
		local frame = self._frameRef and self._frameRef:getValue()
		if frame then
			self:_spawnParticles(frame)
		end
	end)
end

function NotificationToast:didUpdate(prevProps: Props)
	if not prevProps.isExiting and self.props.isExiting then
		self:_playExit()
	end
end

function NotificationToast:willUnmount()
	self:_cancelTweens()
	if self._viewportConn then
		self._viewportConn:Disconnect()
		self._viewportConn = nil
	end
	self:_cleanupParticles()
end

function NotificationToast:render()
	local notifyType = self.props.type
	local headerText = TYPE_HEADERS[notifyType] or "Notification"
	local opacity = self._opacityBinding
	local style = self:_getStyle()

	local viewportX = Workspace.CurrentCamera and Workspace.CurrentCamera.ViewportSize.X or 1920
	local height = self:_totalHeight(viewportX)

	local headerY = PAD_Y
	local dividerY = headerY + HEADER_H + GAP
	local messageY = dividerY + DIVIDER_H + GAP
	local textH = self:_textHeight(viewportX)

	self._frameRef = self._frameRef or Roact.createRef()

	return Roact.createElement("Frame", {
		Name = "Toast_" .. self.props.id,
		Size = UDim2.new(0.35, 0, 0, height),
		BackgroundTransparency = opacity:map(function(v: number)
			return 1 - v * 0.92
		end),
		BackgroundColor3 = style.BackgroundColor3,
		BorderSizePixel = 0,
		LayoutOrder = -(tonumber(self.props.id) or 0),
		[Roact.Ref] = self._frameRef,
	}, {
		UICorner = Roact.createElement("UICorner", {
			CornerRadius = UDim.new(0, 10),
		}),
		Gradient = Roact.createElement("UIGradient", {
			Color = style.Gradient,
			Rotation = 90,
		}),
		Stroke = Roact.createElement("UIStroke", {
			Color = style.StrokeColor,
			Thickness = 1,
			Transparency = opacity:map(function(v: number)
				return 1 - v * 0.7
			end),
		}),
		AccentBar = Roact.createElement("Frame", {
			Size = UDim2.new(0, ACCENT_W, 1, 0),
			Position = UDim2.new(0, 0, 0, 0),
			BackgroundColor3 = style.AccentColor,
			BackgroundTransparency = opacity:map(function(v: number)
				return 1 - v * 0.9
			end),
			BorderSizePixel = 0,
		}, {
			UICorner = Roact.createElement("UICorner", {
				CornerRadius = UDim.new(0, 10),
			}),
		}),
		Header = Roact.createElement("TextLabel", {
			Position = UDim2.new(0, PAD_X + ACCENT_W, 0, headerY),
			Size = UDim2.new(1, -(PAD_X * 2 + ACCENT_W), 0, HEADER_H),
			BackgroundTransparency = 1,
			Text = headerText,
			TextColor3 = style.HeaderColor,
			TextTransparency = opacity:map(function(v: number)
				return 1 - v
			end),
			TextSize = 15,
			Font = Enum.Font.GothamBold,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextYAlignment = Enum.TextYAlignment.Center,
		}),
		Divider = Roact.createElement("Frame", {
			Position = UDim2.new(0, PAD_X + ACCENT_W, 0, dividerY),
			Size = UDim2.new(1, -(PAD_X * 2 + ACCENT_W), 0, DIVIDER_H),
			BackgroundColor3 = style.StrokeColor,
			BackgroundTransparency = opacity:map(function(v: number)
				return 1 - v * 0.5
			end),
			BorderSizePixel = 0,
		}),
		Message = Roact.createElement("TextLabel", {
			Position = UDim2.new(0, PAD_X + ACCENT_W, 0, messageY),
			Size = UDim2.new(1, -(PAD_X * 2 + ACCENT_W), 0, textH),
			BackgroundTransparency = 1,
			Text = self.props.message,
			TextColor3 = style.TextColor,
			TextTransparency = opacity:map(function(v: number)
				return 1 - v
			end),
			TextSize = TEXT_SIZE,
			Font = FONT,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextYAlignment = Enum.TextYAlignment.Top,
			TextWrapped = true,
			LineHeight = 1.2,
		}),
	})
end

return NotificationToast
