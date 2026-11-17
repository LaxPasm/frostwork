--!strict
--[[
	NavGraph — compact serialized navigation graph + per-actor read-only query object.

	Baked by NavGraphBaker (one graph per nav REGION, 4.0 M3), encoded to a binary string and published:
	  SharedTable AIEngine/NavGraph               the index: Regions = { name, ... }, Version
	  SharedTable AIEngine/NavGraph/<region>      that region's graph (string chunks, Chunks, Version)
	Each VM decodes a region once (NavGraph.FromShared(region)) into an immutable Luau object and keeps it
	until the region's Version changes. All A* queries read ONLY that object (no DataModel, no SharedTable
	writes), so they are safe to run desynchronized (task.desynchronize): that is what makes the custom
	pathfinder multithreaded. A client can bake and use a graph without publishing it at all (M5).

	Binary layout (little-endian, via `buffer`):
		Header (44 bytes):
			u32 magic, u32 version, f32 cellSize,
			f32 originX, originY, originZ, f32 sizeX, sizeZ,
			u32 nx, u32 nz, u32 nodeCount(N)
		N node records (24 bytes): f32 x,y,z,clearance, i32 gx, i32 gz
		u32 edgeCount(M)
		M edge records (13 bytes): u32 from(0-based), u32 to(0-based), f32 cost, u8 isJump
]]

local SharedTableRegistry = game:GetService("SharedTableRegistry")

local AIEngine = require(script.Parent.Parent)

-- Localized buffer ops (hot in Decode and the query accessors).
local b_readf32 = buffer.readf32
local b_readu32 = buffer.readu32
local b_readi32 = buffer.readi32
local b_readu8 = buffer.readu8
local b_writef32 = buffer.writef32
local b_writeu32 = buffer.writeu32
local b_writeu8 = buffer.writeu8

local NavGraph = {}
NavGraph.__index = NavGraph

NavGraph.SHARED_KEY = AIEngine.Keys.NavGraph -- the region index

function NavGraph.RegionKey(region: string): string
	return AIEngine.Keys.NavGraph .. "/" .. region
end

local MAGIC = 0x4E415631 -- "NAV1"
local FORMAT_VERSION = 1

-- Loop iterations between optional yields during a chunked decode (see Decode's `yieldFn`).
-- ~200k buffer ops per slice ≈ ~1 ms, so a 2M-edge graph spreads over a handful of frames
-- instead of hitching one frame when a new worker actor warms up.
local DECODE_YIELD_EVERY = 200000

local HEADER = 44
local NODE_REC = 24
local EDGE_REC = 13
local STRING_CHUNK = 200 * 1024 -- keep individual SharedTable string values modest

export type BuildNode = { pos: Vector3, clearance: number, gx: number, gz: number }
export type BuildEdge = { from: number, to: number, cost: number, jump: boolean }
export type BuildResult = {
	cellSize: number,
	origin: Vector3,
	size: Vector3,
	nx: number,
	nz: number,
	nodes: { BuildNode },
	edges: { BuildEdge }, -- directed; from/to are 1-based indices into nodes
	version: number?,
}

-- ── Encode / Decode ────────────────────────────────────────────────────────────
function NavGraph.Encode(build: BuildResult): string
	local N = #build.nodes
	local M = #build.edges
	local b = buffer.create(HEADER + N * NODE_REC + 4 + M * EDGE_REC)

	buffer.writeu32(b, 0, MAGIC)
	buffer.writeu32(b, 4, FORMAT_VERSION)
	buffer.writef32(b, 8, build.cellSize)
	buffer.writef32(b, 12, build.origin.X)
	buffer.writef32(b, 16, build.origin.Y)
	buffer.writef32(b, 20, build.origin.Z)
	buffer.writef32(b, 24, build.size.X)
	buffer.writef32(b, 28, build.size.Z)
	buffer.writeu32(b, 32, build.nx)
	buffer.writeu32(b, 36, build.nz)
	buffer.writeu32(b, 40, N)

	local off = HEADER
	for _, n in ipairs(build.nodes) do
		buffer.writef32(b, off, n.pos.X)
		buffer.writef32(b, off + 4, n.pos.Y)
		buffer.writef32(b, off + 8, n.pos.Z)
		buffer.writef32(b, off + 12, n.clearance)
		buffer.writei32(b, off + 16, n.gx)
		buffer.writei32(b, off + 20, n.gz)
		off += NODE_REC
	end

	buffer.writeu32(b, off, M)
	off += 4
	for _, e in ipairs(build.edges) do
		buffer.writeu32(b, off, e.from - 1)
		buffer.writeu32(b, off + 4, e.to - 1)
		buffer.writef32(b, off + 8, e.cost)
		buffer.writeu8(b, off + 12, e.jump and 1 or 0)
		off += EDGE_REC
	end

	return buffer.tostring(b)
end

-- Decode the published binary into a fully buffer-backed graph. The old representation built
-- ~N node tables + ~M edge tables + per-cell bucket tables (millions of Lua allocations → the
-- multi-hundred-ms decode hitch on a cold worker). This version allocates a fixed handful of
-- `buffer`s instead:
--   • nodeBuf            — the raw N×24-byte node region, block-copied; fields read on demand
--   • adjStart/edgeTo/   — CSR adjacency: node i's out-edges are edge indices
--     edgeCost/edgeJump      [adjStart[i], adjStart[i+1]) into the parallel edge arrays
--   • cellStart/cellNodes — dense column index (CSR over cellKey) for nearest-node snapping
-- No per-element Lua tables, so "decode" on a fresh worker VM is now a few block writes.
--
-- `yieldFn` (optional): when provided, it is called every DECODE_YIELD_EVERY iterations of the two
-- heavy edge passes so a chunked/background decode can spread the cost across frames instead of
-- hitching the frame a new worker actor is born. Pass nil for a synchronous one-shot decode.
function NavGraph.Decode(data: string, yieldFn: (() -> ())?)
	local b = buffer.fromstring(data)
	assert(buffer.len(b) >= HEADER, "[NavGraph] truncated data")
	assert(b_readu32(b, 0) == MAGIC, "[NavGraph] bad magic")
	assert(b_readu32(b, 4) == FORMAT_VERSION, "[NavGraph] format version mismatch")

	local self = setmetatable({}, NavGraph)
	self.cellSize = b_readf32(b, 8)
	self.origin = Vector3.new(b_readf32(b, 12), b_readf32(b, 16), b_readf32(b, 20))
	self.size = Vector3.new(b_readf32(b, 24), 0, b_readf32(b, 28))
	local nx = b_readu32(b, 32)
	local nz = b_readu32(b, 36)
	self.nx = nx
	self.nz = nz
	self.halfX = self.size.X * 0.5
	self.halfZ = self.size.Z * 0.5
	self.NODE_REC = NODE_REC

	local N = b_readu32(b, 40)
	self.N = N

	-- ── Nodes: keep the raw record block; fields are read by arithmetic offset. ──
	local nodeBuf = buffer.create(N * NODE_REC)
	buffer.copy(nodeBuf, 0, b, HEADER, N * NODE_REC)
	self.nodeBuf = nodeBuf

	local edgeBase = HEADER + N * NODE_REC
	local M = b_readu32(b, edgeBase)
	local eoff = edgeBase + 4

	-- ── CSR adjacency. adjStart has N+2 slots: slot i (1-based) = start edge index of node i,
	--    slot N+1 = M (sentinel). Counting-sort the directed edges by their `from` node. ──
	local adjStart = buffer.create((N + 2) * 4)
	for e = 0, M - 1 do
		local from = b_readu32(b, eoff + e * EDGE_REC) + 1 -- 1-based
		local o = from * 4
		b_writeu32(adjStart, o, b_readu32(adjStart, o) + 1) -- temp: degree at slot `from`
		if yieldFn and e % DECODE_YIELD_EVERY == 0 then yieldFn() end
	end
	local acc = 0
	for i = 1, N do
		local o = i * 4
		local deg = b_readu32(adjStart, o)
		b_writeu32(adjStart, o, acc) -- slot i now holds node i's start index
		acc += deg
		if yieldFn and i % DECODE_YIELD_EVERY == 0 then yieldFn() end
	end
	b_writeu32(adjStart, (N + 1) * 4, acc) -- sentinel == M
	self.adjStart = adjStart

	local edgeTo = buffer.create(M * 4)
	local edgeCost = buffer.create(M * 4)
	local edgeJump = buffer.create(M)
	-- Fill cursor starts at each node's start index and advances as edges are placed.
	local cursor = buffer.create((N + 1) * 4)
	for i = 1, N do
		b_writeu32(cursor, i * 4, b_readu32(adjStart, i * 4))
		if yieldFn and i % DECODE_YIELD_EVERY == 0 then yieldFn() end
	end
	for e = 0, M - 1 do
		local rec = eoff + e * EDGE_REC
		local from = b_readu32(b, rec) + 1
		local o = from * 4
		local pos = b_readu32(cursor, o)
		b_writeu32(cursor, o, pos + 1)
		b_writeu32(edgeTo, pos * 4, b_readu32(b, rec + 4) + 1) -- to (1-based)
		b_writef32(edgeCost, pos * 4, b_readf32(b, rec + 8))
		b_writeu8(edgeJump, pos, b_readu8(b, rec + 12))
		if yieldFn and e % DECODE_YIELD_EVERY == 0 then yieldFn() end
	end
	self.edgeTo = edgeTo
	self.edgeCost = edgeCost
	self.edgeJump = edgeJump

	-- ── Dense column index (CSR over cellKey). gx∈[0,nx], gz∈[0,nz] (guaranteed by builder),
	--    so cellKey ∈ [0, CELLS-1] with CELLS = (nx+1)*(nz+1). ──
	local CELLS = (nx + 1) * (nz + 1)
	self.CELLS = CELLS
	local cellStart = buffer.create((CELLS + 1) * 4)
	for i = 1, N do
		local no = (i - 1) * NODE_REC
		local k = b_readi32(nodeBuf, no + 16) * (nz + 1) + b_readi32(nodeBuf, no + 20)
		local o = k * 4
		b_writeu32(cellStart, o, b_readu32(cellStart, o) + 1) -- temp: count per cell
		if yieldFn and i % DECODE_YIELD_EVERY == 0 then yieldFn() end
	end
	local cacc = 0
	for k = 0, CELLS - 1 do
		local o = k * 4
		local cnt = b_readu32(cellStart, o)
		b_writeu32(cellStart, o, cacc)
		cacc += cnt
		if yieldFn and k % DECODE_YIELD_EVERY == 0 then yieldFn() end
	end
	b_writeu32(cellStart, CELLS * 4, cacc) -- sentinel == N
	local cellNodes = buffer.create(N * 4)
	local cellCursor = buffer.create(CELLS * 4)
	for k = 0, CELLS - 1 do
		b_writeu32(cellCursor, k * 4, b_readu32(cellStart, k * 4))
		if yieldFn and k % DECODE_YIELD_EVERY == 0 then yieldFn() end
	end
	for i = 1, N do
		local no = (i - 1) * NODE_REC
		local k = b_readi32(nodeBuf, no + 16) * (nz + 1) + b_readi32(nodeBuf, no + 20)
		local o = k * 4
		local pos = b_readu32(cellCursor, o)
		b_writeu32(cellCursor, o, pos + 1)
		b_writeu32(cellNodes, pos * 4, i) -- 1-based node id
		if yieldFn and i % DECODE_YIELD_EVERY == 0 then yieldFn() end
	end
	self.cellStart = cellStart
	self.cellNodes = cellNodes

	return self
end

-- ── SharedTable transport ────────────────────────────────────────────────────────
-- Main thread: encode + publish one region's graph, then list it in the index. Returns the version.
function NavGraph.Publish(build: BuildResult, region: string?): number
	local name = region or "Default"
	local data = NavGraph.Encode(build)
	local st = SharedTable.new()
	local chunks = math.max(1, math.ceil(#data / STRING_CHUNK))
	for i = 1, chunks do
		st[i] = string.sub(data, (i - 1) * STRING_CHUNK + 1, i * STRING_CHUNK)
	end
	st.Chunks = chunks
	local version = build.version or os.time()
	st.Version = version
	SharedTableRegistry:SetSharedTable(NavGraph.RegionKey(name), st)
	return version
end

-- Main thread: replace the index with `regions` (names whose graphs are published). Bumping Version
-- tells every VM to refresh.
function NavGraph.PublishIndex(regions: { string }, version: number)
	local index = SharedTable.new()
	local list = SharedTable.new()
	for i, name in ipairs(regions) do
		list[i] = name
	end
	index.Regions = list
	index.Version = version
	SharedTableRegistry:SetSharedTable(NavGraph.SHARED_KEY, index)
end

-- Any VM: (regions, version) from the index, or nil if nothing is published yet.
function NavGraph.ReadIndex(): ({ string }?, number?)
	local index = SharedTableRegistry:GetSharedTable(NavGraph.SHARED_KEY)
	if not index or not index.Version or not index.Regions then
		return nil, nil
	end
	local out = {}
	for i, name in index.Regions do
		out[i] = name
	end
	return out, index.Version
end

-- Per-VM decode cache, per region: each VM keeps the last decoded graph and only rebuilds it when
-- that region's published Version changes.
local cachedGraphs: { [string]: any } = {}
local cachedVersions: { [string]: any } = {}

-- Worker thread: load + decode the published graph. Returns nil if not yet published.
-- Returns the per-VM cached graph instantly when the published Version is unchanged.
--
-- `yieldFn` (optional): forwarded to Decode so a background warm-up can spread the decode across
-- frames (pass task.wait from a coroutine that can yield). The new graph is only committed to the
-- per-VM cache AFTER it fully decodes, so concurrent readers never observe a half-built graph.
function NavGraph.FromShared(region: string?, yieldFn: (() -> ())?)
	local name = region or "Default"
	local cachedGraph = cachedGraphs[name]
	local st = SharedTableRegistry:GetSharedTable(NavGraph.RegionKey(name))
	if not st then
		return cachedGraph
	end
	local chunks = st.Chunks
	local version = st.Version
	if type(chunks) ~= "number" or not version then
		return cachedGraph
	end
	if cachedGraph and version == cachedVersions[name] then
		return cachedGraph
	end
	local parts = table.create(chunks)
	for i = 1, chunks do
		local c = st[i]
		if type(c) ~= "string" then
			return nil
		end
		parts[i] = c
	end
	local ok, graph = pcall(NavGraph.Decode, table.concat(parts), yieldFn)
	if not ok then
		warn("[NavGraph] decode of region " .. name .. " failed: " .. tostring(graph))
		return cachedGraph
	end
	graph.version = version
	graph.region = name
	cachedGraphs[name] = graph
	cachedVersions[name] = version
	return graph
end

-- ── Read-only queries (parallel-safe) ─────────────────────────────────────────────
function NavGraph:NodeCount(): number
	return self.N
end

-- Zero-alloc position read (hot path): returns the three components, no Vector3 allocation.
function NavGraph:GetNodeXYZ(id: number): (number, number, number)
	local o = (id - 1) * NODE_REC
	local nb = self.nodeBuf
	return b_readf32(nb, o), b_readf32(nb, o + 4), b_readf32(nb, o + 8)
end

function NavGraph:GetNodePos(id: number): Vector3
	local o = (id - 1) * NODE_REC
	local nb = self.nodeBuf
	return Vector3.new(b_readf32(nb, o), b_readf32(nb, o + 4), b_readf32(nb, o + 8))
end

function NavGraph:GetClearance(id: number): number
	return b_readf32(self.nodeBuf, (id - 1) * NODE_REC + 12)
end

-- CSR neighbour range for node `id`: edge indices [start, stop) into the edge buffers.
-- Zero-alloc; the A* hot loop reads the buffers directly (see AStar.Search).
function NavGraph:NeighborRange(id: number): (number, number)
	local as = self.adjStart
	return b_readu32(as, id * 4), b_readu32(as, (id + 1) * 4)
end

function NavGraph:EdgeTo(k: number): number
	return b_readu32(self.edgeTo, k * 4)
end

function NavGraph:EdgeCost(k: number): number
	return b_readf32(self.edgeCost, k * 4)
end

function NavGraph:EdgeJump(k: number): boolean
	return b_readu8(self.edgeJump, k) == 1
end

-- Compatibility helper for NON-hot callers (e.g. the debug overlay): materialises node `id`'s
-- out-edges as { to, cost, jump } tables. Allocates — never call this from A*.
function NavGraph:GetNeighbors(id: number)
	local s, e = self:NeighborRange(id)
	local out = table.create(e - s)
	local edgeTo, edgeCost, edgeJump = self.edgeTo, self.edgeCost, self.edgeJump
	local oi = 0
	for k = s, e - 1 do
		oi += 1
		out[oi] = { to = b_readu32(edgeTo, k * 4), cost = b_readf32(edgeCost, k * 4), jump = b_readu8(edgeJump, k) == 1 }
	end
	return out
end

function NavGraph:IsInCoverage(pos: Vector3): boolean
	return math.abs(pos.X - self.origin.X) <= self.halfX and math.abs(pos.Z - self.origin.Z) <= self.halfZ
end

function NavGraph:_worldToGrid(pos: Vector3): (number, number)
	local gx = math.floor((pos.X - (self.origin.X - self.halfX)) / self.cellSize + 0.5)
	local gz = math.floor((pos.Z - (self.origin.Z - self.halfZ)) / self.cellSize + 0.5)
	return gx, gz
end

-- Nearest walkable node to a world position within maxStuds (3D distance) whose clearance is at
-- least minClearance (the agent radius; 3.5 ignored it, so a goal against a wall snapped to a node the
-- agent could not use and the search failed with NoPath).
-- Snaps to the query column first; on a miss, expands outward ring-by-ring. Because
-- columns can hold stacked nodes (multi-level), selection is by true 3D distance, and we
-- scan one ring past the first hit so a closer node on a neighbouring column isn't missed.
function NavGraph:GetNearestWalkableNode(pos: Vector3, maxStuds: number, minClearance: number?): number?
	local needClear = minClearance or 0
	local gx, gz = self:_worldToGrid(pos)
	local nx, nz = self.nx, self.nz
	local cellStart, cellNodes, nodeBuf = self.cellStart, self.cellNodes, self.nodeBuf
	local px, py, pz = pos.X, pos.Y, pos.Z
	local best: number? = nil
	local bestSq = maxStuds * maxStuds
	local maxRing = math.max(1, math.ceil(maxStuds / self.cellSize))
	local hitRing: number? = nil

	for r = 0, maxRing do
		for ox = -r, r do
			for oz = -r, r do
				-- perimeter cells of this ring only (interior scanned on earlier rings)
				if r == 0 or math.abs(ox) == r or math.abs(oz) == r then
					local cgx, cgz = gx + ox, gz + oz
					-- Dense index requires in-range cells (negatives/overflow would alias a real cell).
					if cgx >= 0 and cgx <= nx and cgz >= 0 and cgz <= nz then
						local k = cgx * (nz + 1) + cgz
						local s = b_readu32(cellStart, k * 4)
						local e = b_readu32(cellStart, (k + 1) * 4)
						for ci = s, e - 1 do
							local id = b_readu32(cellNodes, ci * 4)
							local no = (id - 1) * NODE_REC
							if b_readf32(nodeBuf, no + 12) >= needClear then
								local dx = b_readf32(nodeBuf, no) - px
								local dy = b_readf32(nodeBuf, no + 4) - py
								local dz = b_readf32(nodeBuf, no + 8) - pz
								local dsq = dx * dx + dy * dy + dz * dz
								if dsq < bestSq then
									bestSq = dsq
									best = id
								end
							end
						end
					end
				end
			end
		end
		if best and not hitRing then
			hitRing = r
		end
		if hitRing and r >= hitRing + 1 then
			break
		end
	end

	return best
end

return NavGraph
