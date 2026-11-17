--[[
	Server-side path computation via PathfindingService. One Path object per NPC follower;
	call Compute(start, goal) to get PathWaypoint-shaped tables for AgentMover.
]]

local PathfindingService = game:GetService("PathfindingService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local AIEngine = require(script.Parent.Parent)
local AStar = require(script.Parent:WaitForChild("AStar", 10) or error("[NativePath] Navigation.AStar not found"))
local AIEngineConfig = AIEngine.Config

export type AgentOptions = {
	AgentRadius: number,
	AgentHeight: number,
	WaypointSpacing: number,
	AgentCanJump: boolean,
	AgentCanClimb: boolean,
}

export type WaypointLike = { Position: Vector3, Action: Enum.PathWaypointAction }

local NativePath = {}
NativePath.__index = NativePath

local function copyWaypoint(wp: any): WaypointLike
	return {
		Position = wp.Position,
		Action = wp.Action,
	}
end

local function ensureEndpoints(wps: { WaypointLike }, startPos: Vector3, goalPos: Vector3): { WaypointLike }
	local first = wps[1].Position
	if (Vector3.new(first.X - startPos.X, 0, first.Z - startPos.Z)).Magnitude > 0.75 then
		table.insert(wps, 1, {
			Position = startPos,
			Action = Enum.PathWaypointAction.Walk,
		})
	end

	local last = wps[#wps].Position
	if (Vector3.new(last.X - goalPos.X, 0, last.Z - goalPos.Z)).Magnitude > 0.75 then
		table.insert(wps, {
			Position = goalPos,
			Action = Enum.PathWaypointAction.Walk,
		})
	end

	return wps
end

function NativePath.new(opts: AgentOptions)
	local self = setmetatable({}, NativePath)
	self._path = PathfindingService:CreatePath({
		AgentRadius = opts.AgentRadius,
		AgentHeight = opts.AgentHeight,
		AgentCanJump = opts.AgentCanJump,
		AgentCanClimb = opts.AgentCanClimb,
		WaypointSpacing = opts.WaypointSpacing,
	})
	return self
end

-- Returns (waypoints, err). err is Enum.PathStatus name, "ShortPath", or pcall message.
function NativePath:Compute(startPos: Vector3, goalPos: Vector3): ({ WaypointLike }?, string?)
	local path = self._path
	if not path then
		return nil, "NoPathObject"
	end

	-- Restored in 4.0 M3: 3.5 had this call commented out, so every request that missed the custom A*
	-- "failed" here and the router walked a straight line through walls. Yields; runs in the mover's
	-- request queue, which may yield.
	local ok, pcallErr = pcall(function()
		path:ComputeAsync(startPos, goalPos)
	end)

	if not ok then
		local err = tostring(pcallErr)
		warn(string.format(
			"[NativePath] ComputeAsync pcall failed status=%s start=%s goal=%s err=%s",
			tostring(path.Status),
			tostring(startPos),
			tostring(goalPos),
			err
		))
		return nil, err
	end

	if path.Status ~= Enum.PathStatus.Success then
		local err = tostring(path.Status)
		return nil, err
	end

	local raw = path:GetWaypoints()
	if #raw < 2 then
		warn(string.format(
			"[NativePath] ShortPath rawWaypoints=%d start=%s goal=%s",
			#raw,
			tostring(startPos),
			tostring(goalPos)
		))
		return nil, "ShortPath"
	end

	local wps: { WaypointLike } = {}
	for _, wp in ipairs(raw) do
		table.insert(wps, copyWaypoint(wp))
	end

	wps = ensureEndpoints(wps, startPos, goalPos)

	if AIEngineConfig:Get("PathWaypointSimplifyEnabled") == true then
		local minDot = tonumber(AIEngineConfig:Get("PathWaypointMinTurnDot")) or 0.985
		-- Below ~0.75, most corners would incorrectly merge.
		minDot = math.clamp(minDot, 0.75, 0.9999)
		-- Height-aware (4.0 M3): 3.5's XZ-only merge dropped step and landing waypoints.
		wps = AStar.Simplify(wps, minDot)
	end

	if #wps < 2 then
		warn(string.format(
			"[NativePath] ShortPath after simplify=%d start=%s goal=%s",
			#wps,
			tostring(startPos),
			tostring(goalPos)
		))
		return nil, "ShortPath"
	end

	return wps, nil
end

function NativePath:Destroy()
	self._path = nil
end

return NativePath
