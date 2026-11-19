--!strict
--[[
	Diagonal caution-style stripes that scroll while the prompt backdrop is visible.
	Uses two identical tiles and wraps scroll offset so the pattern never pops.
]]

local GuiService = game:GetService("GuiService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Packages = ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("Packages")
local React = require(Packages:WaitForChild("React"))

local STRIPE_WIDTH = 18
local SCROLL_SPEED = 22
local ROTATION = 38
local HAZARD_YELLOW = Color3.fromRGB(145, 141, 141)
local HAZARD_BLACK = Color3.fromRGB(14, 14, 14)
local STRIPE_TRANSPARENCY = 0.75
local HIDDEN_TRANSPARENCY = 1
local COVER_SCALE = 1.25
local VIEWPORT_PADDING_STRIPES = 12
local FADE_VISIBLE_EPSILON = 0.001

export type FadeBinding = {
	getValue: (self: FadeBinding) -> number,
	map: <U>(self: FadeBinding, predicate: (number) -> U) -> any,
}

export type Props = {
	fade: FadeBinding,
}

type Layout = {
	fieldSize: number,
	tileStripeCount: number,
	tileWidth: number,
}

local function stripeTransparency(fade: number): number
	return HIDDEN_TRANSPARENCY + (STRIPE_TRANSPARENCY - HIDDEN_TRANSPARENCY) * fade
end

local function getFallbackViewport(): Vector2
	local camera = workspace.CurrentCamera
	local viewport = if camera then camera.ViewportSize else Vector2.new(1920, 1080)
	local topLeft, bottomRight = GuiService:GetGuiInset()
	return Vector2.new(viewport.X + topLeft.X + bottomRight.X, viewport.Y + topLeft.Y + bottomRight.Y)
end

local function computeLayout(viewport: Vector2): Layout
	local width = math.max(viewport.X, 1)
	local height = math.max(viewport.Y, 1)

	local rot = math.rad(ROTATION)
	local cosR = math.abs(math.cos(rot))
	local sinR = math.abs(math.sin(rot))
	local axisSum = cosR + sinR

	-- Square field (side = fieldSize) centered and rotated must cover the viewport.
	local fieldSize = math.ceil(math.max(width / axisSum, height / axisSum) * COVER_SCALE)
	fieldSize += STRIPE_WIDTH * VIEWPORT_PADDING_STRIPES

	local tileStripeCount = math.ceil(fieldSize / STRIPE_WIDTH) + 2
	if tileStripeCount % 2 == 1 then
		tileStripeCount += 1
	end

	return {
		fieldSize = fieldSize,
		tileStripeCount = tileStripeCount,
		tileWidth = tileStripeCount * STRIPE_WIDTH,
	}
end

local function buildTileStripes(
	mappedTransparency: any,
	tileStripeCount: number,
	fieldSize: number,
	namePrefix: string
): { [string]: any }
	local children: { [string]: any } = {}
	for i = 0, tileStripeCount - 1 do
		local isYellow = i % 2 == 0
		local stripeName = `{namePrefix}{i}`
		children[stripeName] = React.createElement("Frame", {
			Name = stripeName,
			Size = UDim2.fromOffset(STRIPE_WIDTH, fieldSize),
			Position = UDim2.fromOffset(i * STRIPE_WIDTH, 0),
			BackgroundColor3 = if isYellow then HAZARD_YELLOW else HAZARD_BLACK,
			BackgroundTransparency = mappedTransparency,
			BorderSizePixel = 0,
		})
	end
	return children
end

local function PromptHazardBars(props: Props)
	local fade = props.fade
	local clipRef = React.useRef(nil :: Frame?)
	local contentRef = React.useRef(nil :: Frame?)
	local scrollOffsetRef = React.useRef(0)

	local layout: Layout, setLayout = React.useState(function()
		return computeLayout(getFallbackViewport())
	end)
	local layoutRef = React.useRef(layout)
	layoutRef.current = layout

	React.useLayoutEffect(function(): (() -> ())?
		local scrollConnection: RBXScriptConnection? = nil
		local sizeConnection: RBXScriptConnection? = nil
		local visibleConnection: RBXScriptConnection? = nil
		local fadeDisconnect: (() -> ())? = nil

		local function refreshLayout()
			local clip = clipRef.current
			local viewport = if clip and clip.AbsoluteSize.X > 1 and clip.AbsoluteSize.Y > 1
				then clip.AbsoluteSize
				else getFallbackViewport()

			local nextLayout = computeLayout(viewport)
			local cur = layoutRef.current
			if nextLayout.fieldSize == cur.fieldSize and nextLayout.tileWidth == cur.tileWidth then
				return
			end
			layoutRef.current = nextLayout
			setLayout(nextLayout)
		end

		local function stopScroll()
			if scrollConnection then
				scrollConnection:Disconnect()
				scrollConnection = nil
			end
		end

		local function startScroll()
			if scrollConnection then
				return
			end
			local content = contentRef.current
			if content == nil then
				return
			end

			content.Position = UDim2.fromOffset(-scrollOffsetRef.current, 0)

			local stepSignal = if RunService:IsClient() then RunService.RenderStepped else RunService.Heartbeat
			scrollConnection = stepSignal:Connect(function(dt: number)
				local currentContent = contentRef.current
				if currentContent == nil then
					return
				end
				local tileWidth = layoutRef.current.tileWidth
				local offset = scrollOffsetRef.current + SCROLL_SPEED * dt
				if tileWidth > 0 and offset >= tileWidth then
					offset -= tileWidth * math.floor(offset / tileWidth)
				end
				scrollOffsetRef.current = offset
				currentContent.Position = UDim2.fromOffset(-offset, 0)
			end)
		end

		local function syncScroll(amount: number)
			if amount > FADE_VISIBLE_EPSILON then
				startScroll()
			else
				stopScroll()
			end
		end

		refreshLayout()

		local clip = clipRef.current
		if clip then
			sizeConnection = clip:GetPropertyChangedSignal("AbsoluteSize"):Connect(refreshLayout)
		end

		syncScroll(fade:getValue())

		local rawReact: { [string]: any } = React :: any
		local subscribeFn = rawReact.__subscribeToBinding
		if type(subscribeFn) == "function" then
			local sub: (any, (number) -> ()) -> (() -> ()) = subscribeFn
			fadeDisconnect = sub(fade, function(amount: number)
				syncScroll(amount)
			end)
		elseif clip then
			visibleConnection = clip:GetPropertyChangedSignal("Visible"):Connect(function()
				syncScroll(if clip.Visible then 1 else 0)
			end)
		end

		return function()
			local disconnect = fadeDisconnect
			if disconnect then
				fadeDisconnect = nil
				disconnect()
			end
			local visConn = visibleConnection
			if visConn then
				visibleConnection = nil
				visConn:Disconnect()
			end
			local szConn = sizeConnection
			if szConn then
				sizeConnection = nil
				szConn:Disconnect()
			end
			stopScroll()
		end
	end, { fade })

	local fieldSize = layout.fieldSize
	local tileWidth = layout.tileWidth
	local tileStripeCount = layout.tileStripeCount

	local stripesWidth = math.max(tileWidth * 2, fieldSize)
	local mappedTransparency = React.useMemo(function()
		return fade:map(stripeTransparency)
	end, { fade })
	local mappedVisible = React.useMemo(function()
		return fade:map(function(amount: number)
			return amount > FADE_VISIBLE_EPSILON
		end)
	end, { fade })

	return React.createElement("Frame", {
		Name = "HazardBarsClip",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		ClipsDescendants = true,
		Visible = mappedVisible,
		ZIndex = 11,
		BorderSizePixel = 0,
		ref = clipRef,
	}, {
		Stripes = React.createElement("Frame", {
			Name = "HazardStripes",
			Size = UDim2.fromOffset(stripesWidth, fieldSize),
			Position = UDim2.fromScale(0.5, 0.5),
			AnchorPoint = Vector2.new(0.5, 0.5),
			BackgroundTransparency = 1,
			Rotation = ROTATION,
		}, {
			Content = React.createElement("Frame", {
				Name = "HazardContent",
				Size = UDim2.fromOffset(stripesWidth, fieldSize),
				BackgroundTransparency = 1,
				ref = contentRef,
			}, {
				TileA = React.createElement("Frame", {
					Name = "TileA",
					Size = UDim2.fromOffset(tileWidth, fieldSize),
					BackgroundTransparency = 1,
				}, buildTileStripes(mappedTransparency, tileStripeCount, fieldSize, "A")),
				TileB = React.createElement("Frame", {
					Name = "TileB",
					Size = UDim2.fromOffset(tileWidth, fieldSize),
					Position = UDim2.fromOffset(tileWidth, 0),
					BackgroundTransparency = 1,
				}, buildTileStripes(mappedTransparency, tileStripeCount, fieldSize, "B")),
			}),
		}),
	})
end

return PromptHazardBars
