--!strict
--[[
	AStar - pure, parallel-safe A* over a NavGraph.

	Reads ONLY the immutable per-VM NavGraph (no DataModel access), so it is safe to call from a
	desynchronized worker thread (task.desynchronize). Output is the waypoint shape NativePath produces,
	{ Position: Vector3, Action: Enum.PathWaypointAction }, at GROUND height (AgentMover adds HipHeight).

	Jumps: edges crossing a step or ledge beyond NavStepUp / NavStepDown are flagged at bake time. The
	take-off waypoint gets Action = Jump (the PathfindingService convention); AgentMover flies the arc.

	4.0 M3:
	  * search scratch (g-scores, parents, closed set) is reused per VM and graph with a generation stamp
	    (3.5 allocated three hash tables per search), and the path is reversed once (3.5 inserted at the
	    front for every node, O(n^2));
	  * endpoints snap only to nodes whose clearance fits the agent (3.5 could snap a goal by a wall to a
	    node the agent could not use, then fail with NoPath);
	  * simplifying keeps a waypoint whose height leaves the straight line (steps, ramps' ends) and the
	    landing after a jump (3.5 compared XZ only and dropped them), and checks every dropped waypoint
	    against the new line, not just its neighbours (the error used to add up along a ramp's foot).
]]

local AStar = {}

local Walk = Enum.PathWaypointAction.Walk
local Jump = Enum.PathWaypointAction.Jump

-- Localized hot-loop ops. AStar reads the NavGraph's `buffer` fields directly (CSR adjacency + packed
-- node records; see NavGraph.Decode). The min-heap is two parallel arrays (no per-push table) and the
-- heuristic is computed from raw f32 components (no Vector3 per push).
local b_readf32 = buffer.readf32
local b_readu32 = buffer.readu32
local b_readu8 = buffer.readu8
local sqrt = math.sqrt
local min = math.min

-- Per-VM search scratch, one set per graph (weak keys: a replaced graph lets its scratch go).
-- An Actor runs its parallel work on one thread at a time, so one set per graph is never shared.
type Scratch = { gen: number, stamp: { number }, g: { number }, came: { number }, jump: { boolean }, closed: { number } }
local scratchByGraph: { [any]: Scratch } = setmetatable({}, { __mode = "k" }) :: any

local function scratchFor(graph: any): Scratch
	local s = scratchByGraph[graph]
	if not s then
		s = { gen = 0, stamp = {}, g = {}, came = {}, jump = {}, closed = {} }
		scratchByGraph[graph] = s
	end
	return s
end

-- ── Core search ────────────────────────────────────────────────────────────────────
-- Returns (nodePath, err, jumpInto). nodePath lists node ids start→goal; jumpInto[k] is true when the
-- edge used to reach nodePath[k] was a jump edge.
function AStar.Search(
	graph: any,
	startId: number,
	goalId: number,
	agentRadius: number,
	maxExpansions: number
): ({ number }?, string?, { boolean }?)
	if startId == goalId then
		return { startId }, nil, { false }
	end

	local nodeBuf = graph.nodeBuf
	local adjStart = graph.adjStart
	local edgeTo = graph.edgeTo
	local edgeCost = graph.edgeCost
	local edgeJump = graph.edgeJump
	local NODE_REC = graph.NODE_REC

	local s = scratchFor(graph)
	local gen = s.gen + 1
	s.gen = gen
	local stamp, gScore, cameFrom, cameJump, closed = s.stamp, s.g, s.came, s.jump, s.closed

	local goff = (goalId - 1) * NODE_REC
	local goalX = b_readf32(nodeBuf, goff)
	local goalY = b_readf32(nodeBuf, goff + 4)
	local goalZ = b_readf32(nodeBuf, goff + 8)

	stamp[startId] = gen
	gScore[startId] = 0
	cameFrom[startId] = 0
	cameJump[startId] = false

	local hid: { number } = {}
	local hf: { number } = {}
	local hn = 0
	do
		local so = (startId - 1) * NODE_REC
		local dx = b_readf32(nodeBuf, so) - goalX
		local dy = b_readf32(nodeBuf, so + 4) - goalY
		local dz = b_readf32(nodeBuf, so + 8) - goalZ
		hn = 1
		hid[1] = startId
		hf[1] = sqrt(dx * dx + dy * dy + dz * dz)
	end

	local expansions = 0
	while hn > 0 do
		-- ── pop min (root) ──
		local current = hid[1]
		local lastId = hid[hn]
		local lastF = hf[hn]
		hid[hn] = nil
		hf[hn] = nil
		hn -= 1
		if hn > 0 then
			hid[1] = lastId
			hf[1] = lastF
			local i = 1
			while true do
				local l = i * 2
				local r = l + 1
				local sm = i
				if l <= hn and hf[l] < hf[sm] then
					sm = l
				end
				if r <= hn and hf[r] < hf[sm] then
					sm = r
				end
				if sm == i then
					break
				end
				hid[sm], hid[i] = hid[i], hid[sm]
				hf[sm], hf[i] = hf[i], hf[sm]
				i = sm
			end
		end

		if current == goalId then
			-- Walk the parents back, then reverse once.
			local rev: { number } = {}
			local revJump: { boolean } = {}
			local node = goalId
			while node ~= 0 do
				table.insert(rev, node)
				table.insert(revJump, cameJump[node])
				node = cameFrom[node]
			end
			local n = #rev
			local path = table.create(n)
			local jumpInto = table.create(n)
			for k = 1, n do
				path[k] = rev[n - k + 1]
				jumpInto[k] = revJump[n - k + 1]
			end
			return path, nil, jumpInto
		end

		if closed[current] ~= gen then
			closed[current] = gen
			expansions += 1
			if expansions > maxExpansions then
				return nil, "Expansions", nil
			end
			local curClear = b_readf32(nodeBuf, (current - 1) * NODE_REC + 12)
			local curG = gScore[current]
			local estart = b_readu32(adjStart, current * 4)
			local estop = b_readu32(adjStart, (current + 1) * 4)
			for k = estart, estop - 1 do
				local nb = b_readu32(edgeTo, k * 4)
				if closed[nb] ~= gen then
					local nbOff = (nb - 1) * NODE_REC
					-- corners pinch: an edge is only passable if BOTH endpoints clear the radius
					if min(curClear, b_readf32(nodeBuf, nbOff + 12)) >= agentRadius then
						local tentative = curG + b_readf32(edgeCost, k * 4)
						local fresh = stamp[nb] ~= gen
						if fresh or tentative < gScore[nb] then
							stamp[nb] = gen
							gScore[nb] = tentative
							cameFrom[nb] = current
							cameJump[nb] = b_readu8(edgeJump, k) == 1
							local dx = b_readf32(nodeBuf, nbOff) - goalX
							local dy = b_readf32(nodeBuf, nbOff + 4) - goalY
							local dz = b_readf32(nodeBuf, nbOff + 8) - goalZ
							local f = tentative + sqrt(dx * dx + dy * dy + dz * dz)
							-- ── push(nb, f) ──
							hn += 1
							local i = hn
							hid[i] = nb
							hf[i] = f
							while i > 1 do
								local p = i // 2
								if hf[p] <= hf[i] then
									break
								end
								hid[p], hid[i] = hid[i], hid[p]
								hf[p], hf[i] = hf[i], hf[p]
								i = p
							end
						end
					end
				end
			end
		end
	end

	return nil, "NoPath", nil
end

-- Drop intermediate waypoints that lie on the straight line from the last kept waypoint to the next
-- one: no sharp turn at the waypoint (dot >= minDot), and EVERY waypoint dropped since the last kept one
-- within LINE_TOLERANCE of that line in XZ and HEIGHT_TOLERANCE of its height. Never drops a Jump
-- take-off or the landing right after it.
local HEIGHT_TOLERANCE = 0.3
local LINE_TOLERANCE = 0.5

-- Does every waypoint wps[from..to] lie on the segment a -> c (within the tolerances)?
local function onLine(wps: { any }, from: number, to: number, a: Vector3, c: Vector3): boolean
	local dx, dz = c.X - a.X, c.Z - a.Z
	local lenSq = dx * dx + dz * dz
	for k = from, to do
		local p = wps[k].Position
		local t = 0
		if lenSq > 1e-6 then
			t = math.clamp(((p.X - a.X) * dx + (p.Z - a.Z) * dz) / lenSq, 0, 1)
		end
		local ox, oz = p.X - (a.X + dx * t), p.Z - (a.Z + dz * t)
		if ox * ox + oz * oz > LINE_TOLERANCE * LINE_TOLERANCE then
			return false
		end
		if math.abs(p.Y - (a.Y + (c.Y - a.Y) * t)) > HEIGHT_TOLERANCE then
			return false
		end
	end
	return true
end

function AStar.Simplify(wps: { any }, minDot: number): { any }
	local n = #wps
	if n <= 2 then
		return wps
	end
	local out = { wps[1] }
	local anchor = 1 -- index (in wps) of the last kept waypoint
	for i = 2, n - 1 do
		local w = wps[i]
		local keep = w.Action == Jump or wps[i - 1].Action == Jump
		if not keep then
			local a = wps[anchor].Position
			local b = w.Position
			local c = wps[i + 1].Position
			local u = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
			local v = Vector3.new(c.X - b.X, 0, c.Z - b.Z)
			local ul, vl = u.Magnitude, v.Magnitude
			keep = not (ul > 1e-3 and vl > 1e-3 and u.Unit:Dot(v.Unit) >= minDot and onLine(wps, anchor + 1, i, a, c))
		end
		if keep then
			table.insert(out, w)
			anchor = i
		end
	end
	table.insert(out, wps[n])
	return out
end

export type ComputeOptions = {
	agentRadius: number,
	snapMax: number,
	maxExpansions: number,
	minTurnDot: number?,
}

-- Snap endpoints to the graph (nodes the agent fits on), search, and emit NativePath-shaped waypoints.
-- Returns (waypoints, err). err is a short code on failure: NoStartNode, NoGoalNode, Expansions, NoPath,
-- ShortPath.
function AStar.ComputePath(graph: any, startPos: Vector3, goalPos: Vector3, opts: ComputeOptions): ({ any }?, string?)
	local startId = graph:GetNearestWalkableNode(startPos, opts.snapMax, opts.agentRadius)
	if not startId then
		return nil, "NoStartNode"
	end
	local goalId = graph:GetNearestWalkableNode(goalPos, opts.snapMax, opts.agentRadius)
	if not goalId then
		return nil, "NoGoalNode"
	end

	local path, err, jumpInto = AStar.Search(graph, startId, goalId, opts.agentRadius, opts.maxExpansions)
	if not path or not jumpInto then
		return nil, err
	end

	local wps = table.create(#path + 2)
	table.insert(wps, { Position = startPos, Action = Walk })
	for k, nodeId in ipairs(path) do
		-- The take-off waypoint carries Jump when the NEXT edge is a jump.
		local action = if jumpInto[k + 1] then Jump else Walk
		table.insert(wps, { Position = graph:GetNodePos(nodeId), Action = action })
	end
	table.insert(wps, { Position = goalPos, Action = Walk })

	wps = AStar.Simplify(wps, opts.minTurnDot or 0.9995)
	if #wps < 2 then
		return nil, "ShortPath"
	end
	return wps, nil
end

return AStar
