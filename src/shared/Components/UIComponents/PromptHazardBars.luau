--!strict
--[[
	Diagonal caution-style stripes that scroll while the prompt backdrop is visible.
	Uses two identical tiles and wraps scroll offset so the pattern never pops.
]]

local GuiService = game:GetService("GuiService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Packages = ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("Packages")
local RoactFolder = Packages:WaitForChild("Roact")
local Roact = require(RoactFolder)
local Binding = require(RoactFolder:WaitForChild("Binding"))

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

export type FadeBinding = typeof(Roact.createBinding(0))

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
	fade: FadeBinding,
	tileStripeCount: number,
	fieldSize: number,
	namePrefix: string
): { [string]: any }
	local children: { [string]: any } = {}
	for i = 0, tileStripeCount - 1 do
		local isYellow = i % 2 == 0
		children[`{namePrefix}{i}`] = Roact.createElement("Frame", {
			Size = UDim2.fromOffset(STRIPE_WIDTH, fieldSize),
			Position = UDim2.fromOffset(i * STRIPE_WIDTH, 0),
			BackgroundColor3 = if isYellow then HAZARD_YELLOW else HAZARD_BLACK,
			BackgroundTransparency = fade:map(stripeTransparency),
			BorderSizePixel = 0,
		})
	end
	return children
end

local PromptHazardBars = Roact.Component:extend("PromptHazardBars")

function PromptHazardBars:init()
	self._contentRef = Roact.createRef()
	self._clipRef = Roact.createRef()
	self._scrollConnection = nil :: RBXScriptConnection?
	self._fadeDisconnect = nil :: (() -> ())?
	self._sizeConnection = nil :: RBXScriptConnection?
	self._scrollOffset = 0
	self._layout = computeLayout(getFallbackViewport())
end

function PromptHazardBars:_refreshLayout()
	local clip = self._clipRef:getValue()
	local viewport = if clip and clip.AbsoluteSize.X > 1 and clip.AbsoluteSize.Y > 1
		then clip.AbsoluteSize
		else getFallbackViewport()

	local layout = computeLayout(viewport)
	if layout.fieldSize == self._layout.fieldSize and layout.tileWidth == self._layout.tileWidth then
		return
	end

	self._layout = layout
	self:setState({})
end

function PromptHazardBars:_stopScroll()
	if self._scrollConnection then
		self._scrollConnection:Disconnect()
		self._scrollConnection = nil
	end
end

function PromptHazardBars:_startScroll()
	self:_stopScroll()

	local content = self._contentRef:getValue()
	if content == nil then
		return
	end

	content.Position = UDim2.fromOffset(-self._scrollOffset, 0)

	local tileWidth = self._layout.tileWidth
	-- RenderStepped: active only while hazard bars are mounted (started in didMount/_syncScroll, stopped in willUnmount/_stopScroll).
	self._scrollConnection = RunService.RenderStepped:Connect(function(dt: number)
		local offset = self._scrollOffset + SCROLL_SPEED * dt
		if offset >= tileWidth then
			offset -= tileWidth * math.floor(offset / tileWidth)
		end
		self._scrollOffset = offset
		content.Position = UDim2.fromOffset(-offset, 0)
	end)
end

function PromptHazardBars:_syncScroll(fade: number)
	if fade > FADE_VISIBLE_EPSILON then
		self:_startScroll()
	else
		self:_stopScroll()
	end
end

function PromptHazardBars:didMount()
	local fade = self.props.fade
	self:_refreshLayout()

	local clip = self._clipRef:getValue()
	if clip then
		self._sizeConnection = clip:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
			self:_refreshLayout()
		end)
	end

	self:_syncScroll(fade:getValue())

	self._fadeDisconnect = Binding.subscribe(fade, function(amount: number)
		self:_syncScroll(amount)
	end)
end

function PromptHazardBars:willUnmount()
	local disconnect = self._fadeDisconnect
	if disconnect then
		disconnect()
		self._fadeDisconnect = nil
	end

	if self._sizeConnection then
		self._sizeConnection:Disconnect()
		self._sizeConnection = nil
	end

	self:_stopScroll()
end

function PromptHazardBars:render()
	local fade = self.props.fade
	local layout = self._layout
	local fieldSize = layout.fieldSize
	local tileWidth = layout.tileWidth
	local tileStripeCount = layout.tileStripeCount

	local stripesWidth = math.max(tileWidth * 2, fieldSize)

	return Roact.createElement("Frame", {
		Name = "HazardBarsClip",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		ClipsDescendants = true,
		Visible = fade:map(function(amount: number)
			return amount > FADE_VISIBLE_EPSILON
		end),
		ZIndex = 11,
		BorderSizePixel = 0,
		[Roact.Ref] = self._clipRef,
	}, {
		Stripes = Roact.createElement("Frame", {
			Name = "HazardStripes",
			Size = UDim2.fromOffset(stripesWidth, fieldSize),
			Position = UDim2.fromScale(0.5, 0.5),
			AnchorPoint = Vector2.new(0.5, 0.5),
			BackgroundTransparency = 1,
			Rotation = ROTATION,
		}, {
			Content = Roact.createElement("Frame", {
				Name = "HazardContent",
				Size = UDim2.fromOffset(stripesWidth, fieldSize),
				BackgroundTransparency = 1,
				[Roact.Ref] = self._contentRef,
			}, {
				TileA = Roact.createElement("Frame", {
					Name = "TileA",
					Size = UDim2.fromOffset(tileWidth, fieldSize),
					BackgroundTransparency = 1,
				}, buildTileStripes(fade, tileStripeCount, fieldSize, "A")),
				TileB = Roact.createElement("Frame", {
					Name = "TileB",
					Size = UDim2.fromOffset(tileWidth, fieldSize),
					Position = UDim2.fromOffset(tileWidth, 0),
					BackgroundTransparency = 1,
				}, buildTileStripes(fade, tileStripeCount, fieldSize, "B")),
			}),
		}),
	})
end

return PromptHazardBars
