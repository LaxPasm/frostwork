--!strict
--[[
	Visibility — the UI Effect Kit's visibility gate. ONE pure function.

	WHY CHECK AT FIRE TIME INSTEAD OF MAINTAINING A LISTENER CHAIN. Roblox has
	no "effectively visible" property. A listener design needs a Visible-changed
	connection on every ancestor, rebuilt on every reparent - a lot of
	bookkeeping, and any one piece can go stale. A fire-time check is a
	~10-property upward walk, run roughly every 4s per element - nearly free,
	and it can never be stale because it is computed fresh.

	WHY playerGui IS A PARAMETER, NOT A LOOKUP. Edit mode has no LocalPlayer,
	so an internal lookup would make this gate untestable outside play. The
	controller passes Players.LocalPlayer.PlayerGui; a test harness passes a
	stand-in Folder.

	SCOPE, STATED PLAINLY. ScreenGui elements get the full gate (visible chain,
	enabled + live layer, clip rects, viewport). World-space GUIs get a lighter
	one: visible, enabled, live, adorned - no rect tests, because descendant
	AbsolutePosition on a billboard or surface is in that GUI's own local
	space, NOT screen space, so rect tests there produce wrong answers rather
	than imprecise ones. Occlusion is not checked: no engine API reports it,
	and the cost of a miss is one wasted tween, not a visible bug.

	LIVENESS SPLIT. ScreenGui must be a descendant of playerGui - that single
	check is also what keeps ReplicatedStorage/StarterGui templates from ever
	playing. BillboardGui/SurfaceGui also count as live under Workspace,
	because Frostwork is shared across games and other games keep world GUIs
	parented directly in Workspace; requiring PlayerGui alone would silently
	break every effect there.

	REASON CODES. The second return feeds the debug panel, which renders one
	fixed line per code so its widget count never varies frame to frame.
]]

local Visibility = {}

-- Generous margin on the viewport test: ScreenGui's top-bar inset setting can
-- shift AbsolutePosition, and the only cost of a loose margin is an occasional
-- glint just off the visible edge. 64 is a safety margin, not a measurement.
local VIEWPORT_MARGIN = 64

local function firstLayerCollector(from: Instance): Instance?
	local node: Instance? = from
	while node ~= nil do
		-- GuiObject derives from LayerCollector; the enclosing layer is the
		-- first LayerCollector that is NOT itself a GuiObject (ScreenGui,
		-- BillboardGui, SurfaceGui).
		if node:IsA("LayerCollector") and not node:IsA("GuiObject") then
			return node
		end
		node = node.Parent
	end
	return nil
end

--[[
	Returns true when a play cycle may start on target right now.

	On false, the reason is one of: "hidden", "gui-disabled", "not-live",
	"clipped", "offscreen", "no-adornee", "faded".
]]
function Visibility.IsPlayable(target: GuiObject, playerGui: Instance): (boolean, string?)
	local clipRects: {{number}} = {}

	-- 1 + 2 + 3. One upward walk: visible chain, faded CanvasGroups, and the
	-- clip rects everything later tests against. Non-GuiObject ancestors
	-- (Folders etc.) pass through - they do not hide anything.
	local node: Instance? = target
	while node ~= nil do
		if node:IsA("GuiObject") then
			local gui: GuiObject = node
			if not gui.Visible then
				return false, "hidden"
			end
			if gui:IsA("CanvasGroup") and (gui :: any).GroupTransparency >= 0.99 then
				return false, "faded"
			end
			if node ~= target and (node:IsA("ScrollingFrame") or gui.ClipsDescendants) then
				local pos = gui.AbsolutePosition
				local size = gui.AbsoluteSize
				table.insert(clipRects, {pos.X, pos.Y, pos.X + size.X, pos.Y + size.Y})
			end
		elseif node:IsA("LayerCollector") then
			break
		end
		node = node.Parent
	end

	-- 4. The enclosing layer must exist, be enabled, and be live.
	local layer = firstLayerCollector(target)
	if layer == nil then
		return false, "not-live"
	end
	if not (layer :: any).Enabled then
		return false, "gui-disabled"
	end
	local live: boolean = layer:IsDescendantOf(playerGui)
	if not live and (layer:IsA("BillboardGui") or layer:IsA("SurfaceGui")) then
		live = layer:IsDescendantOf(workspace)
	end
	if not live then
		return false, "not-live"
	end

	-- 5. Per-LayerCollector-class final checks.
	if layer:IsA("ScreenGui") then
		local pos = target.AbsolutePosition
		local size = target.AbsoluteSize
		local tx0, ty0 = pos.X, pos.Y
		local tx1, ty1 = pos.X + size.X, pos.Y + size.Y

		for _, rect in ipairs(clipRects) do
			local x0 = math.max(tx0, rect[1])
			local y0 = math.max(ty0, rect[2])
			local x1 = math.min(tx1, rect[3])
			local y1 = math.min(ty1, rect[4])
			if x1 <= x0 or y1 <= y0 then
				return false, "clipped"
			end
		end

		local viewport = Vector2.new(1, 1)
		local camera = workspace.CurrentCamera
		if camera then
			viewport = camera.ViewportSize
		end
		local x0 = math.max(tx0, -VIEWPORT_MARGIN)
		local y0 = math.max(ty0, -VIEWPORT_MARGIN)
		local x1 = math.min(tx1, viewport.X + VIEWPORT_MARGIN)
		local y1 = math.min(ty1, viewport.Y + VIEWPORT_MARGIN)
		if x1 <= x0 or y1 <= y0 then
			return false, "offscreen"
		end

		return true, nil
	end

	-- BillboardGui / SurfaceGui: adorned or not. Rect tests are skipped
	-- entirely - see the header for why they would be wrong, not imprecise.
	local parent = layer.Parent
	if layer:IsA("BillboardGui") then
		local adorned = (layer :: any).Adornee ~= nil
			or (parent ~= nil and (parent:IsA("BasePart") or parent:IsA("Attachment")))
		if not adorned then
			return false, "no-adornee"
		end
	elseif layer:IsA("SurfaceGui") then
		if parent == nil or not parent:IsA("BasePart") then
			return false, "no-adornee"
		end
	end

	return true, nil
end

return Visibility