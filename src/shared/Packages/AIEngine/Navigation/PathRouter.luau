--!strict
--[[
	PathRouter (3.5: PathDispatcher) - picks how to path each request: the custom A* over a baked region,
	else Roblox's PathfindingService (NativePath). One router per mover.

	Routing:
	  1. CustomPathEnabled and a baked region covers BOTH ends -> A* (run desynchronized), then smoothing.
	  2. Otherwise, or when A* finds no path -> NativePath (PathfindingService:ComputeAsync).
	  3. Both failed -> a FAILURE (nil, err): the mover fires PathFailed and stops. 3.5 returned a straight
	     line here, silently, so an unreachable goal meant walking through walls (and ComputeAsync was
	     commented out, so every non-A* request took that line).

	Smoothing (synchronized phase, raycasts): from each committed waypoint, skip ahead to the furthest one
	in clear line of sight, so the grid's staircase becomes straight runs. 4.0 M3 also checks that there is
	GROUND under the shortcut (every ~2 studs, within NavStepDown + 0.5 of the line), so a shortcut never
	crosses a pit or runs off a ledge; 3.5 only checked for obstacles. Jump take-offs and the landing after
	them are never skipped. Budget: PathLOSMaxLookahead waypoints ahead, PathLOSMaxCasts casts per path.

	Graphs: decoded per VM per region (NavGraph.FromShared), refreshed when the index's Version changes
	(the worker calls PathRouter._prewarm() for that, chunked across frames). Until a region is decoded,
	requests in it go native.

	API:
	  PathRouter.new(agentOptions) -> router     router:Compute(start, goal) -> (waypoints?, err?, engine)
	      engine = "Custom" | "Native" | "Short" (straight, used by the mover for short clear goals) | "Failed"
	  router:Destroy()
	  PathRouter.GetStats()   PathRouter.PublishStats(workerName)   PathRouter._prewarm()
	  PathRouter.UseGraph(region, graph)   for a VM that bakes its own graph (clients, M5)
]]

local Workspace = game:GetService("Workspace")
local SharedTableRegistry = game:GetService("SharedTableRegistry")

local AIEngine = require(script.Parent.Parent)
local Modules = script.Parent
local NativePath = require(Modules:WaitForChild("NativePath", 10) or error("[PathRouter] Navigation.NativePath not found"))
local NavGraph = require(Modules:WaitForChild("NavGraph", 10) or error("[PathRouter] Navigation.NavGraph not found"))
local AStar = require(Modules:WaitForChild("AStar", 10) or error("[PathRouter] Navigation.AStar not found"))
local AIEngineConfig = AIEngine.Config

local PathRouter = {}
PathRouter.__index = PathRouter

-- SharedTable key under which every worker publishes its stats (one entry per worker name).
PathRouter.STATS_KEY = AIEngine.Keys.PathStats

local JUMP = Enum.PathWaypointAction.Jump

-- Per-VM graphs by region, and the index version they were decoded for.
local graphs: { [string]: any } = {}
local graphsVersion: any = nil
local refreshing = false
local localGraphs: { [string]: any } = {} -- graphs a VM baked itself (never replaced by the index)

-- Stats (per VM). CustomTimeSum: seconds inside AStar.ComputePath; DecodeSeconds: last decode CPU time.
local Stats = { Custom = 0, Native = 0, CustomFail = 0, NativeFail = 0, Failed = 0, Short = 0, CustomTimeSum = 0 }
local decodeSeconds = 0

-- The region graph covering both points, if any (local graphs first).
local function graphFor(a: Vector3, b: Vector3): any
	for _, g in pairs(localGraphs) do
		if g:IsInCoverage(a) and g:IsInCoverage(b) then
			return g
		end
	end
	for _, g in pairs(graphs) do
		if g:IsInCoverage(a) and g:IsInCoverage(b) then
			return g
		end
	end
	return nil
end

-- Chunked, yielding decode of every published region (re-decodes only regions whose version changed).
-- Commits each graph only when fully decoded. Must run in a thread that can yield.
local function refresh()
	if refreshing then
		return
	end
	local regions, version = NavGraph.ReadIndex()
	if not regions or version == graphsVersion then
		return
	end
	refreshing = true
	local cpuSum = 0
	local sliceStart = os.clock()
	local function yield()
		cpuSum += os.clock() - sliceStart
		task.wait()
		sliceStart = os.clock()
	end
	local fresh: { [string]: any } = {}
	for _, name in ipairs(regions) do
		local g = NavGraph.FromShared(name, yield)
		if g then
			fresh[name] = g
		end
	end
	cpuSum += os.clock() - sliceStart
	graphs = fresh
	graphsVersion = version
	decodeSeconds = cpuSum
	refreshing = false
end

local function makeRaycastParams(): RaycastParams
	local p = RaycastParams.new()
	p.FilterType = Enum.RaycastFilterType.Exclude
	p.RespectCanCollide = true
	local aiWs = AIEngine.FindAgentsFolder()
	if aiWs then
		p.FilterDescendantsInstances = { aiWs }
	end
	return p
end

local UP = Vector3.new(0, 1, 0)

-- Is there ground under the straight run a -> b (ground points)? Samples every ~2 studs and accepts
-- ground within `drop` below or `rise` above the line.
local function groundAlong(a: Vector3, b: Vector3, params: RaycastParams, rise: number, drop: number): boolean
	local flat = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
	local len = flat.Magnitude
	local steps = math.max(1, math.floor(len / 2))
	for s = 1, steps - 1 do
		local t = s / steps
		local p = a:Lerp(b, t)
		local hit = Workspace:Raycast(p + Vector3.new(0, rise, 0), Vector3.new(0, -(rise + drop), 0), params)
		if not hit then
			return false
		end
	end
	return true
end

-- Greedy LOS + ground smoothing (synchronized phase). Never skips over or to a Jump take-off, nor the
-- landing after it.
local function smooth(wps: { any }, params: RaycastParams, agentRadius: number, maxLookahead: number, maxCasts: number, rise: number, drop: number): { any }
	local n = #wps
	if n <= 2 then
		return wps
	end
	local out = { wps[1] }
	local i = 1
	local casts = 0
	while i < n do
		local best = i + 1
		local limit = math.min(n, i + maxLookahead)
		for j = i + 2, limit do
			if wps[best].Action == JUMP or wps[j].Action == JUMP or wps[j - 1].Action == JUMP or wps[i].Action == JUMP then
				break
			end
			if casts >= maxCasts then
				break
			end
			local from = wps[i].Position + UP * (agentRadius + 0.5)
			local to = wps[j].Position + UP * (agentRadius + 0.5)
			casts += 1
			if Workspace:Spherecast(from, agentRadius, to - from, params) then
				break -- an obstacle blocks the direct line
			end
			if not groundAlong(wps[i].Position, wps[j].Position, params, rise, drop) then
				break -- the shortcut would cross a pit or leave a ledge
			end
			best = j
		end
		table.insert(out, wps[best])
		i = best
		if casts >= maxCasts then
			for j = i + 1, n do
				table.insert(out, wps[j])
			end
			break
		end
	end
	return out
end

function PathRouter.GetStats()
	return {
		Custom = Stats.Custom, Native = Stats.Native, CustomFail = Stats.CustomFail,
		NativeFail = Stats.NativeFail, Failed = Stats.Failed, Short = Stats.Short,
		CustomTimeSum = Stats.CustomTimeSum, DecodeSeconds = decodeSeconds,
	}
end

-- Called by the mover for short clear straight moves (no pathfinding).
function PathRouter._countShort()
	Stats.Short += 1
end

-- Publish this VM's stats under `workerName` in SharedTable AIEngine/PathStats (one key per worker).
function PathRouter.PublishStats(workerName: string)
	local root = SharedTableRegistry:GetSharedTable(PathRouter.STATS_KEY)
	if not root then
		root = SharedTable.new()
		SharedTableRegistry:SetSharedTable(PathRouter.STATS_KEY, root)
	end
	local entry = SharedTable.new()
	entry.Custom = Stats.Custom
	entry.Native = Stats.Native
	entry.CustomFail = Stats.CustomFail
	entry.NativeFail = Stats.NativeFail
	entry.Failed = Stats.Failed
	entry.Short = Stats.Short
	entry.CustomTimeSum = Stats.CustomTimeSum
	entry.DecodeSeconds = decodeSeconds
	entry.UpdatedAt = os.clock()
	root[workerName] = entry
end

-- Decode (or refresh) this VM's region graphs, chunked. Call from a coroutine that can yield; the worker
-- calls it when the index Version changes.
function PathRouter._prewarm()
	refresh()
end

-- A VM that baked its own graph (a client, M5) registers it here; it is used before published ones.
function PathRouter.UseGraph(region: string, graph: any?)
	localGraphs[region] = graph
end

function PathRouter.new(opts: NativePath.AgentOptions)
	local self = setmetatable({}, PathRouter)
	self._native = NativePath.new(opts)
	self._astarOpts = {
		agentRadius = opts.AgentRadius,
		snapMax = AIEngineConfig:Get("NavSnapMaxStuds"),
		maxExpansions = AIEngineConfig:Get("AStarMaxExpansions"),
		minTurnDot = nil,
	}
	self._raycastParams = makeRaycastParams()
	self._paramsHaveAgents = AIEngine.FindAgentsFolder() ~= nil
	self._losMaxLookahead = math.max(2, AIEngineConfig:Get("PathLOSMaxLookahead") or 24)
	self._losMaxCasts = math.max(0, AIEngineConfig:Get("PathLOSMaxCasts") or 64)
	self._rise = (AIEngineConfig:Get("NavStepUp") or 1) + 0.5
	self._drop = (AIEngineConfig:Get("NavStepDown") or 2) + 0.5
	return self
end

-- (waypoints, err, engine). waypoints are ground points; on failure waypoints is nil and engine "Failed".
function PathRouter:Compute(startPos: Vector3, goalPos: Vector3): ({ any }?, string?, string)
	if not self._paramsHaveAgents and AIEngine.FindAgentsFolder() then
		-- the agents folder did not exist when this router was made: filter it now
		self._raycastParams = makeRaycastParams()
		self._paramsHaveAgents = true
	end

	local customErr: string? = nil
	if AIEngineConfig:Get("CustomPathEnabled") == true then
		local graph = graphFor(startPos, goalPos)
		if graph then
			local desynced = pcall(task.desynchronize)
			local t0 = os.clock()
			local ok, wps, err = pcall(AStar.ComputePath, graph, startPos, goalPos, self._astarOpts)
			Stats.CustomTimeSum += os.clock() - t0
			if desynced then
				pcall(task.synchronize)
			end
			if ok and wps then
				wps = smooth(wps, self._raycastParams, self._astarOpts.agentRadius, self._losMaxLookahead, self._losMaxCasts, self._rise, self._drop)
				Stats.Custom += 1
				return wps, nil, "Custom"
			end
			Stats.CustomFail += 1
			customErr = if ok then err else ("AStarError: " .. tostring(wps))
		end
	end

	local wps, err = self._native:Compute(startPos, goalPos)
	if wps then
		Stats.Native += 1
		return wps, nil, "Native"
	end
	Stats.NativeFail += 1
	Stats.Failed += 1
	return nil, (customErr and (customErr .. " / ") or "") .. tostring(err), "Failed"
end

function PathRouter:Destroy()
	if self._native then
		self._native:Destroy()
		self._native = nil
	end
end

return PathRouter
