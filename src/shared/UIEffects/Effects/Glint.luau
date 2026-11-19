--!strict
--[[
	Glint — a white band of light sweeps diagonally across the element.

	A UI Effect Kit effect module. It knows how to draw ONE cycle and nothing
	else: it never schedules itself, never checks visibility, never connects
	to events, never spawns threads. The controller owns when (and whether)
	this plays; this file owns how it looks while playing.

	WHY A GRADIENT OFFSET SWEEP. The overlay is a
	plain white frame whose UIGradient does all the shaping: a 5-keypoint
	transparency band tweens its Offset from (-1,0) to (1,0). One engine-side
	tween per cycle, zero Lua per frame, same technique already shipping in
	ExpressivePrompts.BuildFrames. The +/-1 Offset range is flagged unverified
	in the design doc: if a band ever fails to fully enter/exit its target,
	widen the range to +/- (1 + width) - see SWEEP_FROM/SWEEP_TO below.

	WHY ImageColor3 TINTS ARE NOT USED FOR COLOUR ICONS. ImageColor3 is a
	MULTIPLYING tint - white means "no tint", so copying a colour icon and
	tinting it white just redraws the original colours. A silhouette glint
	needs art authored white, which is what the GlintMask attribute supplies:
	the overlay becomes an ImageLabel showing that white mask, and the
	gradient rides the image alpha.

	WHY PLAY REBUILDS THE OVERLAY WHEN SOMEONE ELSE DESTROYED IT. A caller
	that rebuilds a card by wiping its children will also destroy this
	overlay, and cannot reasonably be blamed for it. One Parent comparison on
	the normal (unbroken) path buys permanent self-healing.

	WHY THE UICORNER IS ONE RE-SYNCED INSTANCE, NOT A FRESH CLONE PER PLAY.
	A clone per cycle would be an instance leak per glint. One instance,
	CornerRadius re-synced each play, tracks the target's styling changes for
	free.

	WHY NO UISTROKE ON THE OVERLAY. Deliberate: the band stays inside the
	target's outline and reads as light on the surface rather than crossing
	the border.
]]

local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")

local OVERLAY_NAME = "UIEffect_Glint"
local SWEEP_FROM = Vector2.new(-1, 0)
local SWEEP_TO = Vector2.new(1, 0)

local Effect = {}

Effect.Name = "Glint"

-- Every key the effect reads, with a typed default. Enabled/Interval/Jitter/
-- Delay are consumed by the controller, not by this module; they are declared
-- here so the attribute table is generated from one source.
Effect.Defaults = {
	Enabled = true,
	Interval = 4,
	Jitter = 1.5,
	Delay = -1,
	Duration = 0.6,
	Width = 0.25,
	Angle = 30,
	Intensity = 0.6,
	Color = Color3.new(1, 1, 1),
	Mask = "",
}

-- Warn-once-per-element set for transparent backgrounds (weak keys: warn
-- once per element lifetime, and let dead elements be collected).
local warnedTransparent: { [GuiObject]: boolean } = setmetatable({}, { __mode = "k" })

--[[
	Refuses targets the v1 drawing path cannot render correctly. Runs at
	registration AND every cycle, so it must stay cheap: two child searches,
	no descendant walks. The fix for every refusal is authoring, not code:
	tag the card's background Frame (the one with no layout and no padding)
	instead of the card root.
]]
function Effect.Accepts(target: GuiObject): (boolean, string?)
	if target:FindFirstChildWhichIsA("UIGridStyleLayout") then
		return false, "a UIListLayout/UIGridLayout/UIPageLayout/UITableLayout child would lay the glint overlay out as one more cell. Tag the background Frame instead."
	end
	if target:FindFirstChildWhichIsA("UIPadding") then
		return false, "a UIPadding child insets the overlay so it would no longer cover the element. Tag the background Frame instead."
	end
	if (target:IsA("TextLabel") or target:IsA("TextBox")) and target.BackgroundTransparency >= 0.99 then
		return false, "text-only glints are not supported in v1 (white text on a heavy stroke cannot take a white band). Glint the element's background frame instead."
	end

	-- A fully transparent surface with no mask still glints - as a bare
	-- rectangle. That is almost never what a designer meant, so say so once,
	-- in Studio only.
	if target.BackgroundTransparency >= 0.99
		and (target:GetAttribute("GlintMask") == nil or target:GetAttribute("GlintMask") == "")
		and RunService:IsStudio()
		and not warnedTransparent[target] then
		warnedTransparent[target] = true
		warn("[UIEffectKit] Glint on "
			.. target:GetFullName()
			.. " has a fully transparent background and no GlintMask, so the band will draw as a bare rectangle. Set GlintMask to a white silhouette asset, or tag the element's visible background frame instead.")
	end

	return true, nil
end

--===========================================================================
-- Overlay construction
--===========================================================================

type GlintState = {
	target: GuiObject,
	overlay: Instance?,
	corner: UICorner?,
	gradient: UIGradient?,
	tween: Tween?,
	overlayIsMask: boolean,
}

local function applyInteractionLock(overlay: Instance)
	-- Interactable's existence could not be confirmed via MCP at design time;
	-- the pcall is the design's stated hedge, everything else is set directly.
	pcall(function()
		(overlay :: any).Interactable = false
	end)
end

local function buildOverlay(target: GuiObject, wantMask: boolean, mask: string): (Instance, UICorner, UIGradient)
	local overlay: Instance
	if wantMask then
		local image = Instance.new("ImageLabel")
		image.Name = OVERLAY_NAME
		image.Image = mask
		image.ImageColor3 = Color3.new(1, 1, 1)
		image.BackgroundTransparency = 1
		if target:IsA("ImageLabel") then
			image.ScaleType = target.ScaleType
			image.SliceCenter = target.SliceCenter
			image.SliceScale = target.SliceScale
			image.TileSize = target.TileSize
		end
		overlay = image
	else
		local frame = Instance.new("Frame")
		frame.Name = OVERLAY_NAME
		frame.BackgroundColor3 = Color3.new(1, 1, 1)
		frame.BackgroundTransparency = 0
		frame.BorderSizePixel = 0
		overlay = frame
	end

	overlay.AnchorPoint = Vector2.new(0, 0)
	overlay.Position = UDim2.fromScale(0, 0)
	overlay.Size = UDim2.fromScale(1, 1)
	overlay.Visible = false
	overlay.Active = false
	overlay.Selectable = false
	overlay.AutoLocalize = false
	applyInteractionLock(overlay)

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 0)
	corner.Parent = overlay

	local gradient = Instance.new("UIGradient")
	gradient.Offset = SWEEP_FROM
	gradient.Parent = overlay

	overlay.Parent = target
	return overlay, corner, gradient
end

local function ensureOverlay(state: GlintState, wantMask: boolean, mask: string)
	local overlay = state.overlay
	if overlay ~= nil and overlay.Parent == state.target then
		local matches = overlay:IsA("ImageLabel") == wantMask
		if matches and (not wantMask or (overlay :: ImageLabel).Image == mask) then
			return
		end
	end
	if overlay ~= nil then
		overlay:Destroy()
	end
	local built, corner, gradient = buildOverlay(state.target, wantMask, mask)
	state.overlay = built
	state.corner = corner
	state.gradient = gradient
	state.overlayIsMask = wantMask
end

--===========================================================================
-- Per-cycle sync
--===========================================================================

local function syncCorner(state: GlintState, target: GuiObject)
	local corner = state.corner
	if corner == nil then
		return
	end
	local targetCorner = target:FindFirstChildOfClass("UICorner")
	corner.CornerRadius = if targetCorner then targetCorner.CornerRadius else UDim.new(0, 0)
end

local function enclosingScreenGui(target: GuiObject): ScreenGui?
	local node: Instance? = target
	while node ~= nil do
		if node:IsA("ScreenGui") then
			return node
		end
		node = node.Parent
	end
	return nil
end

local function syncZIndex(state: GlintState, target: GuiObject)
	local overlay = state.overlay
	if overlay == nil then
		return
	end
	local maxZ = 0
	local screenGui = enclosingScreenGui(target)
	if screenGui and screenGui.ZIndexBehavior == Enum.ZIndexBehavior.Sibling then
		for _, child in ipairs(target:GetChildren()) do
			if child:IsA("GuiObject") and child ~= overlay then
				maxZ = math.max(maxZ, (child :: GuiObject).ZIndex)
			end
		end
	else
		for _, descendant in ipairs(target:GetDescendants()) do
			if descendant:IsA("GuiObject") and descendant ~= overlay then
				maxZ = math.max(maxZ, (descendant :: GuiObject).ZIndex)
			end
		end
	end
	overlay.ZIndex = maxZ + 1
end

local function syncGradient(state: GlintState, config: {[string]: any})
	local gradient = state.gradient
	if gradient == nil then
		return
	end
	-- Clamped here rather than in the controller: the clamp is what keeps the
	-- 5 keypoints strictly ordered, which NumberSequence requires.
	local width = math.clamp(tonumber(config.Width) :: number, 0.02, 0.9)
	local intensity = math.clamp(tonumber(config.Intensity) :: number, 0, 1)
	gradient.Rotation = tonumber(config.Angle) :: number
	gradient.Color = ColorSequence.new(config.Color :: Color3)
	gradient.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(0.5 - width / 2, 1),
		NumberSequenceKeypoint.new(0.5, 1 - intensity),
		NumberSequenceKeypoint.new(0.5 + width / 2, 1),
		NumberSequenceKeypoint.new(1, 1),
	})
end

--===========================================================================
-- Effect contract
--===========================================================================

function Effect.Mount(target: GuiObject): GlintState
	return {
		target = target,
		overlay = nil,
		corner = nil,
		gradient = nil,
		tween = nil,
		overlayIsMask = false,
	}
end

function Effect.Play(state: GlintState, config: {[string]: any}, onComplete: () -> ())
	local target = state.target

	-- 1. Self-healing: a caller that wiped the target's children destroyed
	-- our overlay; rebuild instead of dying silently.
	local mask = tostring(config.Mask or "")
	local wantMask = mask ~= ""
	ensureOverlay(state, wantMask, mask)

	-- 2-4. Re-sync everything the target or the config may have changed since
	-- the last cycle.
	syncCorner(state, target)
	syncZIndex(state, target)
	syncGradient(state, config)

	local overlay = state.overlay
	local gradient = state.gradient
	if overlay == nil or gradient == nil then
		onComplete()
		return
	end

	-- 5. Reset, then show.
	gradient.Offset = SWEEP_FROM
	overlay.Visible = true

	-- 6. One engine-side tween; zero Lua per frame while it runs.
	local duration = math.max(tonumber(config.Duration) :: number, 0.01)
	local tween = TweenService:Create(
		gradient,
		TweenInfo.new(duration, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut),
		{ Offset = SWEEP_TO }
	)
	if state.tween ~= nil then
		state.tween:Destroy()
	end
	state.tween = tween
	tween.Completed:Once(function(playbackState)
		if state.tween ~= tween then
			return
		end
		state.tween = nil
		tween:Destroy()
		if state.overlay ~= nil then
			state.overlay.Visible = false
		end
		-- 7. Only a completed sweep calls onComplete; a Stop-cancelled one
		-- must not (the controller treats that cycle as abandoned).
		if playbackState == Enum.PlaybackState.Completed then
			onComplete()
		end
	end)
	tween:Play()
end

function Effect.Stop(state: GlintState)
	-- Idempotent. Cancels any in-flight cycle WITHOUT calling onComplete.
	if state.tween ~= nil then
		state.tween:Destroy()
		state.tween = nil
	end
	if state.overlay ~= nil then
		state.overlay.Visible = false
	end
end

function Effect.Unmount(state: GlintState)
	-- Idempotent. Destroys everything Mount/Play built.
	if state.tween ~= nil then
		state.tween:Destroy()
		state.tween = nil
	end
	if state.overlay ~= nil then
		state.overlay:Destroy()
		state.overlay = nil
		state.corner = nil
		state.gradient = nil
		state.overlayIsMask = false
	end
end

return Effect