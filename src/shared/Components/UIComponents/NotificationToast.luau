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

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local Packages = FrostworkStorage:WaitForChild("Packages")
local React = require(Packages:WaitForChild("React"))

local NotificationStyles = require(FrostworkStorage:WaitForChild("NotificationStyles"))
local ToastParticleFX = require(FrostworkStorage:WaitForChild("ToastParticleFX"))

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

type StyleDef = {
	BackgroundColor3: Color3,
	AccentColor: Color3,
	HeaderColor: Color3,
	TextColor: Color3,
	StrokeColor: Color3,
	Gradient: ColorSequence,
	ParticleEffect: string?,
}

local function resolveStyle(styleProp: string?): StyleDef
	local styleName = styleProp or "default"
	local style = NotificationStyles.Get(styleName)
	if not style then
		style = NotificationStyles.Get("default") :: any
	end
	return style :: StyleDef
end

local function computeTextHeight(message: string, viewportX: number): number
	local widthPx = math.clamp(viewportX * 0.35, MIN_WIDTH, MAX_WIDTH)
	local textW = widthPx - (PAD_X * 2) - ACCENT_W
	local bounds = TextService:GetTextSize(
		message,
		TEXT_SIZE,
		FONT,
		Vector2.new(math.max(textW, 50), math.huge)
	)
	return bounds.Y
end

local function computeTotalHeight(message: string, viewportX: number): number
	local textH = computeTextHeight(message, viewportX)
	local contentH = HEADER_H + GAP + DIVIDER_H + GAP + textH
	return PAD_Y + contentH + PAD_Y
end

local function destroyTweenRef(tweenRef: { current: Tween? })
	local tw = tweenRef.current
	if tw then
		tweenRef.current = nil
		tw:Cancel()
		tw:Destroy()
	end
end

local function NotificationToast(props: Props)
	local frameRef = React.useRef(nil :: Frame?)
	local driverRef = React.useRef(nil :: NumberValue?)
	local enterTweenRef = React.useRef(nil :: Tween?)
	local exitTweenRef = React.useRef(nil :: Tween?)
	local particleIdRef = React.useRef(nil :: string?)
	local unmountedRef = React.useRef(false)

	local onExitCompleteRef = React.useRef(props.onExitComplete)
	onExitCompleteRef.current = props.onExitComplete

	local stylePropRef = React.useRef(props.style)
	stylePropRef.current = props.style

	local opacityPair = React.useMemo(function()
		local binding, setBinding = React.createBinding(0)
		return {
			binding = binding,
			set = setBinding,
		}
	end, {})

	local viewportX: number, setViewportX = React.useState(function()
		local cam = Workspace.CurrentCamera
		return if cam then cam.ViewportSize.X else 1920
	end)

	-- Mount & unmount lifecycle
	React.useLayoutEffect(function(): (() -> ())?
		unmountedRef.current = false

		local driver = Instance.new("NumberValue")
		driver.Value = 0
		driverRef.current = driver

		local driverConn = driver.Changed:Connect(function(v: number)
			opacityPair.set(v)
		end)

		local enterTw = TweenService:Create(driver, ENTER_TWEEN, { Value = 1 })
		enterTweenRef.current = enterTw
		enterTw.Completed:Once(function()
			if enterTweenRef.current == enterTw then
				enterTweenRef.current = nil
			end
			enterTw:Destroy()
		end)
		enterTw:Play()

		local viewportConn: RBXScriptConnection? = nil
		local cam = Workspace.CurrentCamera
		if cam then
			viewportConn = cam:GetPropertyChangedSignal("ViewportSize"):Connect(function()
				setViewportX(cam.ViewportSize.X)
			end)
		end

		local particleThread = task.delay(0.05, function()
			if unmountedRef.current then
				return
			end
			local frame = frameRef.current
			if not frame then
				return
			end
			local currentStyle = resolveStyle(stylePropRef.current)
			if currentStyle.ParticleEffect and ToastParticleFX.IsReady() then
				local emitterId = ToastParticleFX.Play(currentStyle.ParticleEffect, frame)
				if emitterId then
					particleIdRef.current = emitterId
				end
			end
		end)

		return function()
			unmountedRef.current = true
			pcall(task.cancel, particleThread)
			destroyTweenRef(enterTweenRef)
			destroyTweenRef(exitTweenRef)
			driverConn:Disconnect()
			if viewportConn then
				viewportConn:Disconnect()
				viewportConn = nil
			end
			local emitterId = particleIdRef.current
			if emitterId then
				ToastParticleFX.Stop(emitterId)
				particleIdRef.current = nil
			end
			driverRef.current = nil
			driver:Destroy()
		end
	end, {})

	-- Exit transition when props.isExiting turns true
	React.useLayoutEffect(function(): (() -> ())?
		if not props.isExiting then
			return nil
		end

		destroyTweenRef(enterTweenRef)
		destroyTweenRef(exitTweenRef)

		local driver = driverRef.current
		if not driver then
			return nil
		end

		local exitTw = TweenService:Create(driver, EXIT_TWEEN, { Value = 0 })
		exitTweenRef.current = exitTw
		local toastId = props.id
		exitTw.Completed:Once(function(playbackState: Enum.PlaybackState)
			if exitTweenRef.current == exitTw then
				exitTweenRef.current = nil
			end
			exitTw:Destroy()
			if not unmountedRef.current and playbackState == Enum.PlaybackState.Completed then
				onExitCompleteRef.current(toastId)
			end
		end)
		exitTw:Play()

		return nil
	end, { props.isExiting, props.id } :: { any })

	local headerText = TYPE_HEADERS[props.type] or "Notification"
	local opacity = opacityPair.binding
	local style = resolveStyle(props.style)

	local textH = computeTextHeight(props.message, viewportX)
	local height = computeTotalHeight(props.message, viewportX)

	local headerY = PAD_Y
	local dividerY = headerY + HEADER_H + GAP
	local messageY = dividerY + DIVIDER_H + GAP

	return React.createElement("Frame", {
		Name = "Toast_" .. props.id,
		Size = UDim2.new(0.35, 0, 0, height),
		BackgroundTransparency = opacity:map(function(v: number)
			return 1 - v * 0.92
		end),
		BackgroundColor3 = style.BackgroundColor3,
		BorderSizePixel = 0,
		LayoutOrder = -(tonumber(props.id) or 0),
		ref = frameRef,
	}, {
		UICorner = React.createElement("UICorner", {
			Name = "UICorner",
			CornerRadius = UDim.new(0, 10),
		}),
		Gradient = React.createElement("UIGradient", {
			Name = "Gradient",
			Color = style.Gradient,
			Rotation = 90,
		}),
		Stroke = React.createElement("UIStroke", {
			Name = "Stroke",
			Color = style.StrokeColor,
			Thickness = 1,
			Transparency = opacity:map(function(v: number)
				return 1 - v * 0.7
			end),
		}),
		AccentBar = React.createElement("Frame", {
			Name = "AccentBar",
			Size = UDim2.new(0, ACCENT_W, 1, 0),
			Position = UDim2.new(0, 0, 0, 0),
			BackgroundColor3 = style.AccentColor,
			BackgroundTransparency = opacity:map(function(v: number)
				return 1 - v * 0.9
			end),
			BorderSizePixel = 0,
		}, {
			UICorner = React.createElement("UICorner", {
				Name = "UICorner",
				CornerRadius = UDim.new(0, 10),
			}),
		}),
		Header = React.createElement("TextLabel", {
			Name = "Header",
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
		Divider = React.createElement("Frame", {
			Name = "Divider",
			Position = UDim2.new(0, PAD_X + ACCENT_W, 0, dividerY),
			Size = UDim2.new(1, -(PAD_X * 2 + ACCENT_W), 0, DIVIDER_H),
			BackgroundColor3 = style.StrokeColor,
			BackgroundTransparency = opacity:map(function(v: number)
				return 1 - v * 0.5
			end),
			BorderSizePixel = 0,
		}),
		Message = React.createElement("TextLabel", {
			Name = "Message",
			Position = UDim2.new(0, PAD_X + ACCENT_W, 0, messageY),
			Size = UDim2.new(1, -(PAD_X * 2 + ACCENT_W), 0, textH),
			BackgroundTransparency = 1,
			Text = props.message,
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
