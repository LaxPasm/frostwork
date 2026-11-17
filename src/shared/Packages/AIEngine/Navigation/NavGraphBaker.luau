--!strict
--[[
	NavGraphBaker - bakes walkable navigation grids, one per REGION (4.0 M3; 3.5's NavGraphBuilder baked
	one whole-map grid).

	A region is { Name, Origin (centre), Size (X and Z extent), CellSize?, SampleTopY?, SampleDepth? }.
	AIEngineConfig.NavRegions lists the server's regions; when it is empty nothing is baked (4.1.0). A region
	that leaves out CellSize / SampleTopY / SampleDepth takes NavGridCellSize / NavGridSampleTopY /
	NavGridSampleDepth.

	For each region it samples a grid of columns top-down:
	  * several stacked walkable surfaces per column (bridges, floors over basements);
	  * a surface is walkable if its slope is gentle enough (NavSlopeMinNormalY) and an agent of
	    PathAgentHeight fits on it, measured up to the bottom of the solid above it;
	  * per-node lateral clearance, so A* can filter by agent radius with a number compare (a node within
	    the agent's radius of a drop deeper than NavStepDown counts as too tight, so paths keep off the
	    lip of a pit or ledge);
	  * 8-neighbour edges: a WALK edge for rises up to NavStepUp and drops up to NavStepDown, a JUMP edge
	    beyond that up to NavJumpMaxRise / NavJumpMaxDrop (jumps also reach two cells); every edge is
	    checked for obstruction.
	The work yields between chunks (task.wait), so a bake never hitches a frame.

	FIXED IN 4.0 M3 (all were 3.5 bugs):
	  * nodes inside solids: after a hit, the next ray now starts below the hit part's BOTTOM (a ray that
	    starts inside a part ignores it, so 3.5 found "ground" under crates and inside thick walls);
	  * stairs: edges are swept just above NavStepUp over the HIGHER end, so no riser the agent can walk up
	    is ever in the way (3.5 swept from 1 stud above the lower end, so any riser over about 0.4 studs
	    blocked the edge and stairs and curbs were impassable);
	  * jumps through walls: jump edges get the same sweep plus a clear vertical leg (3.5 checked none);
	  * clearance ignores what the agent can step onto (its top within NavStepUp / NavStepDown of the
	    node), so the node in front of a step is not "too tight" to stand on;
	  * jumps also reach TWO cells, so a ledge can be jumped whatever the grid's alignment (with one cell,
	    the only node in front of the face could sit closer to it than the agent's radius);
	  * a failed bake no longer leaves the baker stuck "in progress";
	  * a fractional cell size no longer breaks the summary print.

	API:
	  :Build() -> version?            server: bake every configured region and publish them (NavGraph)
	  :BakeRegion(region, options?) -> (build, stats)   any side: bake one region, publish nothing
	      options: Filter { Instance } (excluded from every ray), AgentHeight, AgentRadius, Yield (default true)
	  :GetRegions() -> { region }     the configured regions (resolved)
	  .LastStats                      { nodes, edges, seconds, version, regions = { [name] = stats } }
]]

local Workspace = game:GetService("Workspace")
local Players = game:GetService("Players")

local Modules = script.Parent
local AIEngine = require(Modules.Parent)
local NavGraph = require(Modules:WaitForChild("NavGraph"))
local AIEngineConfig = AIEngine.Config

local NavGraphBaker = {}

local SMALL = 0.05
local CELLS_PER_YIELD = 384 -- sampling columns processed before yielding a frame
local NODES_PER_YIELD = 512 -- nodes processed during edge build before yielding

local NEIGHBORS = {
	{ 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 },
	{ 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 },
}
-- Two-cell reach, for JUMP edges only.
local JUMP_REACH = {
	{ 2, 0 }, { -2, 0 }, { 0, 2 }, { 0, -2 },
	{ 2, 2 }, { 2, -2 }, { -2, 2 }, { -2, -2 },
}
local DIRS = { Vector3.new(1, 0, 0), Vector3.new(-1, 0, 0), Vector3.new(0, 0, 1), Vector3.new(0, 0, -1) }

export type Region = {
	Name: string,
	Origin: Vector3,
	Size: Vector3,
	CellSize: number?,
	SampleTopY: number?,
	SampleDepth: number?,
}

local _building = false
NavGraphBaker.LastStats = nil :: any

local function cfg(key: string, fallback: any): any
	local v = AIEngineConfig:Get(key)
	if v == nil then
		return fallback
	end
	return v
end

-- Lowest world Y of a part's bounding box (works for rotated parts).
local function partBottomY(part: BasePart): number
	local cf, size = part.CFrame, part.Size
	local ext = math.abs(cf.RightVector.Y) * size.X * 0.5
		+ math.abs(cf.UpVector.Y) * size.Y * 0.5
		+ math.abs(cf.LookVector.Y) * size.Z * 0.5
	return cf.Position.Y - ext
end

local function makeRaycastParams(extraFilter: { Instance }?): RaycastParams
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.RespectCanCollide = true -- only solid (collidable) geometry blocks navigation
	local filter: { Instance } = {}
	local aiWs = AIEngine.FindAgentsFolder()
	if aiWs then
		table.insert(filter, aiWs)
	end
	-- Player characters are never ground or walls (a player standing in the region at bake time would
	-- otherwise become a node).
	for _, player in ipairs(Players:GetPlayers()) do
		if player.Character then
			table.insert(filter, player.Character)
		end
	end
	if extraFilter then
		for _, inst in ipairs(extraFilter) do
			table.insert(filter, inst)
		end
	end
	params.FilterDescendantsInstances = filter
	return params
end

-- Lateral open distance around a point, capped at maxClearance (rays at height y). A hit on something
-- whose top is at or below climbTop is a step the agent can take, not a wall, so it does not count: a
-- ray dropped just beyond the hit from climbTop finds that top (for anything taller the ray starts
-- inside it and finds nothing).
local function probeClearance(x: number, y: number, z: number, maxClearance: number, params: RaycastParams, climbTop: number): number
	local origin = Vector3.new(x, y, z)
	local clearance = maxClearance
	for _, d in ipairs(DIRS) do
		local hit = Workspace:Raycast(origin, d * maxClearance, params)
		if hit and hit.Distance < clearance then
			local beyond = hit.Position + d * 0.05
			local top = Workspace:Raycast(Vector3.new(beyond.X, climbTop + SMALL, beyond.Z), Vector3.new(0, -(climbTop + SMALL - y), 0), params)
			if not top then
				clearance = hit.Distance
			end
		end
	end
	return clearance
end

-- True when the ground falls away by more than `down` within `r` of the point in any of the four
-- directions (an agent standing there would hang part of its body over the drop). The rays start `up`
-- above the ground so a step up within reach is found, not started inside.
local function nearDrop(x: number, groundY: number, z: number, r: number, up: number, down: number, params: RaycastParams): boolean
	for _, d in ipairs(DIRS) do
		if not Workspace:Raycast(Vector3.new(x + d.X * r, groundY + up, z + d.Z * r), Vector3.new(0, -(up + down), 0), params) then
			return true
		end
	end
	return false
end

-- The configured regions (AIEngineConfig.NavRegions); empty when there are none.
function NavGraphBaker:GetRegions(): { Region }
	local list = AIEngineConfig:Get("NavRegions")
	-- AIEngineConfig is a ProxyTable: a table value comes back as a proxy that ipairs sees as empty, so
	-- read its raw table.
	if type(list) == "table" and (list :: any).RawData then
		list = (list :: any).RawData
	end
	local out: { Region } = {}
	if type(list) == "table" then
		for i, r in ipairs(list) do
			if type(r) == "table" and typeof(r.Origin) == "Vector3" and typeof(r.Size) == "Vector3" then
				table.insert(out, {
					Name = if type(r.Name) == "string" then r.Name else ("Region" .. i),
					Origin = r.Origin,
					Size = r.Size,
					CellSize = r.CellSize,
					SampleTopY = r.SampleTopY,
					SampleDepth = r.SampleDepth,
				})
			else
				warn("[NavGraphBaker] NavRegions[" .. i .. "] needs Origin and Size (Vector3); skipped")
			end
		end
	end
	return out
end

-- Bake one region. Yields between chunks unless options.Yield == false. Publishes nothing.
function NavGraphBaker:BakeRegion(region: Region, options: { [string]: any }?): (NavGraph.BuildResult, { [string]: any })
	local startClock = os.clock()
	local opts = options or {}
	local doYield = opts.Yield ~= false

	local cell = region.CellSize or cfg("NavGridCellSize", 3)
	local origin = region.Origin
	local size = region.Size
	local topY = region.SampleTopY or cfg("NavGridSampleTopY", 256)
	local depth = region.SampleDepth or cfg("NavGridSampleDepth", 512)
	local maxSurfaces = cfg("NavGridMaxSurfaces", 3)
	local slopeMin = cfg("NavSlopeMinNormalY", 0.7)
	local clearanceMax = cfg("NavNodeClearanceMax", 4)
	local agentHeight = opts.AgentHeight or cfg("PathAgentHeight", 1.5)
	local agentRadius = opts.AgentRadius or cfg("PathAgentRadius", 0.6)
	local stepUp = cfg("NavStepUp", 1.0)
	local stepDown = cfg("NavStepDown", 2.0)
	local jumpRise = cfg("NavJumpMaxRise", 7)
	local jumpDrop = cfg("NavJumpMaxDrop", 12)
	local jumpCostMul = cfg("NavJumpCostMultiplier", 2)

	-- Edges are swept with a sphere whose bottom sits just above NavStepUp over the HIGHER end, so a riser
	-- the agent can walk up never blocks an edge (not even the next one, which a sphere reaching past the
	-- end node would touch) but a wall does. The sphere fits in the agent's body above the step height:
	-- the agent's radius, or less when that part of the body is shorter than its diameter.
	local sweepRadius = math.clamp((agentHeight - stepUp - SMALL) * 0.5, 0.1, agentRadius)
	local sweepHeight = stepUp + SMALL + sweepRadius
	-- Lateral clearance is probed at the same height, below the agent's top; obstacles the agent can step
	-- onto (top within climbHeight of the node) do not count (probeClearance).
	local clearanceHeight = math.min(sweepHeight, agentHeight - 0.1)
	local climbHeight = math.max(stepUp, stepDown)

	local halfX = size.X * 0.5
	local halfZ = size.Z * 0.5
	local baseX = origin.X - halfX
	local baseZ = origin.Z - halfZ
	local nx = math.floor(size.X / cell)
	local nz = math.floor(size.Z / cell)

	local params = makeRaycastParams(opts.Filter)

	local nodes: { NavGraph.BuildNode } = {}
	-- cellNodes[key] = { nodeIndex, ... }  (key matches NavGraph cellKey: gx*(nz+1)+gz)
	local cellNodes: { [number]: { number } } = {}
	local function key(gx: number, gz: number): number
		return gx * (nz + 1) + gz
	end

	-- ── Pass 1: sample surfaces ──────────────────────────────────────────────────
	local processed = 0
	local rejectedInside = 0
	for gx = 0, nx do
		local wx = baseX + gx * cell
		for gz = 0, nz do
			local wz = baseZ + gz * cell

			local curTop = origin.Y + topY
			local floorY = origin.Y + topY - depth
			local solidAboveBottom = math.huge -- bottom of the solid the previous ray stopped on
			for _ = 1, maxSurfaces do
				if curTop <= floorY then
					break
				end
				local hit = Workspace:Raycast(Vector3.new(wx, curTop, wz), Vector3.new(0, -(curTop - floorY), 0), params)
				if not hit then
					break
				end
				local surfaceY = hit.Position.Y
				-- Headroom is measured to the bottom of the solid above (a ray that started below that
				-- solid's top cannot see it) and by an upward ray for anything else overhead.
				local headroomOK = solidAboveBottom - surfaceY >= agentHeight
				if not headroomOK then
					rejectedInside += 1
				end
				if headroomOK and hit.Normal.Y >= slopeMin then
					local upHit = Workspace:Raycast(Vector3.new(wx, surfaceY + 0.1, wz), Vector3.new(0, agentHeight, 0), params)
					if upHit == nil then
						local clearance = probeClearance(wx, surfaceY + clearanceHeight, wz, clearanceMax, params, surfaceY + climbHeight)
						if nearDrop(wx, surfaceY, wz, agentRadius, stepUp + SMALL, stepDown + SMALL, params) then
							clearance = math.min(clearance, agentRadius * 0.5)
						end
						local idx = #nodes + 1
						nodes[idx] = { pos = Vector3.new(wx, surfaceY, wz), clearance = clearance, gx = gx, gz = gz }
						local k = key(gx, gz)
						local bucket = cellNodes[k]
						if not bucket then
							bucket = {}
							cellNodes[k] = bucket
						end
						table.insert(bucket, idx)
					end
				end
				-- Look for the next surface BELOW this solid (3.5 started 0.5 studs under the surface, i.e.
				-- inside the part, and the ray then ignored the part entirely).
				local inst = hit.Instance
				if inst and inst:IsA("BasePart") then
					local bottom = partBottomY(inst)
					solidAboveBottom = math.min(bottom, surfaceY)
					curTop = math.min(surfaceY, bottom) - SMALL
				else
					break -- Terrain: no surfaces are sampled beneath it
				end
			end

			processed += 1
			if doYield and processed % CELLS_PER_YIELD == 0 then
				task.wait()
			end
		end
	end

	-- ── Pass 2: build directed edges ─────────────────────────────────────────────
	local edges: { NavGraph.BuildEdge } = {}
	local jumpEdges = 0

	-- True if cell (gx,gz) has a node within `band` studs of height y (for the diagonal corner test).
	local function hasNodeNear(gx: number, gz: number, y: number, band: number): boolean
		local bucket = cellNodes[key(gx, gz)]
		if not bucket then
			return false
		end
		for _, id in ipairs(bucket) do
			if math.abs(nodes[id].pos.Y - y) <= band then
				return true
			end
		end
		return false
	end

	-- Try the edge a -> b (dx, dz cells apart). A two-cell candidate (reach) only becomes a JUMP edge.
	local function tryEdge(i: number, j: number, dx: number, dz: number, reach: boolean)
		local a = nodes[i]
		local b = nodes[j]
		local rise = b.pos.Y - a.pos.Y
		local isJump = false
		if rise > SMALL then
			if rise > jumpRise then
				return
			end
			isJump = rise > stepUp
		elseif rise < -SMALL then
			if -rise > jumpDrop then
				return
			end
			isJump = -rise > stepDown
		end
		if reach and not isJump then
			return
		end

		-- Diagonal: both orthogonal cells must be traversable near the lower end, so agents don't clip a
		-- wall corner.
		if not reach and dx ~= 0 and dz ~= 0 then
			local lowerY = math.min(a.pos.Y, b.pos.Y)
			if not (hasNodeNear(a.gx + dx, a.gz, lowerY, cell) and hasNodeNear(a.gx, a.gz + dz, lowerY, cell)) then
				return
			end
		end

		-- The sweep (see sweepHeight): walls block, walkable steps do not.
		local sweepY = math.max(a.pos.Y, b.pos.Y) + sweepHeight
		local from = Vector3.new(a.pos.X, sweepY, a.pos.Z)
		local to = Vector3.new(b.pos.X, sweepY, b.pos.Z)
		if Workspace:Spherecast(from, sweepRadius, to - from, params) then
			return
		end
		-- A jump also needs a clear vertical leg above the LOWER end (no ceiling in the way).
		if isJump then
			local low = if rise > 0 then a.pos else b.pos
			if Workspace:Raycast(low + Vector3.new(0, 0.1, 0), Vector3.new(0, sweepY - low.Y, 0), params) then
				return
			end
		end

		local cost = math.sqrt((dx * cell) ^ 2 + (dz * cell) ^ 2) + math.abs(rise) * 0.5
		if isJump then
			cost *= jumpCostMul
			jumpEdges += 1
		end
		table.insert(edges, { from = i, to = j, cost = cost, jump = isJump })
	end

	local function tryCell(i: number, dx: number, dz: number, reach: boolean)
		local a = nodes[i]
		local nbx, nbz = a.gx + dx, a.gz + dz
		-- Out-of-bounds neighbours would alias into real buckets through the key hash.
		if nbx < 0 or nbx > nx or nbz < 0 or nbz > nz then
			return
		end
		local bucket = cellNodes[key(nbx, nbz)]
		if bucket then
			for _, j in ipairs(bucket) do
				if j ~= i then
					tryEdge(i, j, dx, dz, reach)
				end
			end
		end
	end

	for i = 1, #nodes do
		for _, off in ipairs(NEIGHBORS) do
			tryCell(i, off[1], off[2], false)
		end
		for _, off in ipairs(JUMP_REACH) do
			tryCell(i, off[1], off[2], true)
		end

		if doYield and i % NODES_PER_YIELD == 0 then
			task.wait()
		end
	end

	local build: NavGraph.BuildResult = {
		cellSize = cell,
		origin = origin,
		size = size,
		nx = nx,
		nz = nz,
		nodes = nodes,
		edges = edges,
		version = nil,
	}
	local stats = {
		region = region.Name,
		nodes = #nodes,
		edges = #edges,
		jumpEdges = jumpEdges,
		rejectedNoHeadroom = rejectedInside,
		seconds = os.clock() - startClock,
	}
	return build, stats
end

-- Server: bake every configured region, publish each graph, then the index. Returns the index version,
-- or nil if a bake is already running or it failed.
function NavGraphBaker:Build(): number?
	if _building then
		warn("[NavGraphBaker] Build already in progress")
		return nil
	end
	_building = true
	local startClock = os.clock()

	local ok, result = pcall(function()
		local regions = self:GetRegions()
		local names = {}
		local perRegion = {}
		local totalNodes, totalEdges = 0, 0
		local version = math.floor(os.clock() * 1000)
		for _, region in ipairs(regions) do
			local build, stats = self:BakeRegion(region)
			build.version = version
			NavGraph.Publish(build, region.Name)
			table.insert(names, region.Name)
			perRegion[region.Name] = stats
			totalNodes += stats.nodes
			totalEdges += stats.edges
			print(string.format(
				"[NavGraphBaker] Region %s: %d nodes, %d edges (%d jump) in %.2f s (%.0f x %.0f studs, cell %.2f)",
				region.Name, stats.nodes, stats.edges, stats.jumpEdges, stats.seconds,
				region.Size.X, region.Size.Z, region.CellSize or cfg("NavGridCellSize", 3)
			))
		end
		NavGraph.PublishIndex(names, version)
		NavGraphBaker.LastStats = {
			nodes = totalNodes,
			edges = totalEdges,
			seconds = os.clock() - startClock,
			version = version,
			regions = perRegion,
		}
		return version
	end)

	_building = false -- always released (3.5 left it set after an error, blocking every later bake)
	if not ok then
		warn("[NavGraphBaker] bake failed: " .. tostring(result))
		return nil
	end
	return result
end

return NavGraphBaker
