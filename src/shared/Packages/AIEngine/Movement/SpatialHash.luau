local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")
local SharedTableRegistry = game:GetService("SharedTableRegistry")

local AIEngine = require(script.Parent.Parent)

local CELL_SIZE = 50
local REGISTRY_KEY = AIEngine.Keys.SpatialHash
-- Membership tag for grid tracking. This is AITargetable, NOT AIAgent: the grid indexes
-- everything combat can target (agents, player characters, future structures), which
-- is a superset of AI agents. Agents carry both tags; players/structures carry only this.
local MEMBERSHIP_TAG = AIEngine.Tags.Targetable

local SpatialHash = {}

-- Lazily resolved: nil until Initialize() (main thread) creates + registers the SharedTable,
-- or until a Worker VM fetches the already-registered one on first query.
local sharedGrid: SharedTable? = nil
local entityCells = {}
local connections = {}
local isInitialized = false

local function getSharedGrid(): SharedTable
	if not sharedGrid then
		sharedGrid = SharedTableRegistry:GetSharedTable(REGISTRY_KEY)
	end
	return sharedGrid :: SharedTable
end

-- Integer cell key (4.0 M3; 3.5 built a "x,y,z" string with string.format for every entity every frame
-- and up to 27 per query). SharedTable number keys must be integers in [0, 2^32), so X and Z get 11 bits
-- and Y 10: cells -1024..1023 across (-512..511 up and down), about 51,000 studs each way at 50-stud
-- cells. Anything further shares the edge cell, which stays correct (QueryRadius checks real distances).
local function CellKeyOf(cx: number, cy: number, cz: number): number
	cx = math.clamp(cx, -1024, 1023) + 1024
	cy = math.clamp(cy, -512, 511) + 512
	cz = math.clamp(cz, -1024, 1023) + 1024
	return (cx * 1024 + cy) * 2048 + cz
end

local function GetCellKey(position: Vector3): number
	return CellKeyOf(
		math.floor(position.X / CELL_SIZE),
		math.floor(position.Y / CELL_SIZE),
		math.floor(position.Z / CELL_SIZE)
	)
end

local function GetEntityPosition(entity: Instance): Vector3?
	if entity:IsA("Model") then
		return entity.PrimaryPart and entity.PrimaryPart.Position
	elseif entity:IsA("BasePart") then
		return entity.Position
	end
	return nil
end

function SpatialHash:Initialize()
	if isInitialized then return end
	if not RunService:IsServer() then return end
	isInitialized = true

	-- Create and register the SharedTable so Worker VMs can fetch it by name.
	if not SharedTableRegistry:GetSharedTable(REGISTRY_KEY) then
		SharedTableRegistry:SetSharedTable(REGISTRY_KEY, SharedTable.new())
	end
	sharedGrid = SharedTableRegistry:GetSharedTable(REGISTRY_KEY)

	for _, npc in ipairs(CollectionService:GetTagged(MEMBERSHIP_TAG)) do
		self:AddEntity(npc)
	end

	connections.added = CollectionService:GetInstanceAddedSignal(MEMBERSHIP_TAG):Connect(function(npc)
		self:AddEntity(npc)
	end)

	connections.removed = CollectionService:GetInstanceRemovedSignal(MEMBERSHIP_TAG):Connect(function(npc)
		self:RemoveEntity(npc)
	end)

	connections.heartbeat = RunService.Heartbeat:Connect(function()
		self:UpdateEntities()
	end)
end

function SpatialHash:AddEntity(npc: Instance)
	local position = GetEntityPosition(npc)
	if not position then return end

	local g = getSharedGrid()
	if not g then return end

	local cellKey = GetCellKey(position)
	entityCells[npc] = cellKey

	local npcId = npc:GetAttribute("UUID") or npc.Name
	if not npcId then return end

	if not g[cellKey] then
		g[cellKey] = SharedTable.new()
	end
	g[cellKey][npcId] = true
end

function SpatialHash:RemoveEntity(npc: Instance)
	local g = getSharedGrid()
	local cellKey = entityCells[npc]
	if g and cellKey and g[cellKey] then
		local npcId = npc:GetAttribute("UUID") or npc.Name
		if npcId then
			g[cellKey][npcId] = nil
		end
	end
	entityCells[npc] = nil
end

function SpatialHash:UpdateEntities()
	local g = getSharedGrid()
	if not g then return end

	for npc, oldCellKey in pairs(entityCells) do
		if npc.Parent then
			local position = GetEntityPosition(npc)
			if position then
				local newCellKey = GetCellKey(position)
				if newCellKey ~= oldCellKey then
					local npcId = npc:GetAttribute("UUID") or npc.Name
					if npcId then
						if g[oldCellKey] then
							g[oldCellKey][npcId] = nil
						end
						if not g[newCellKey] then
							g[newCellKey] = SharedTable.new()
						end
						g[newCellKey][npcId] = true
					end
					entityCells[npc] = newCellKey
				end
			else
				self:RemoveEntity(npc)
			end
		else
			self:RemoveEntity(npc)
		end
	end
end

function SpatialHash:QueryRadius(position: Vector3, radius: number)
	local g = getSharedGrid()
	local results = {}
	if not g then return results end

	local minX = math.floor((position.X - radius) / CELL_SIZE)
	local maxX = math.floor((position.X + radius) / CELL_SIZE)
	local minY = math.floor((position.Y - radius) / CELL_SIZE)
	local maxY = math.floor((position.Y + radius) / CELL_SIZE)
	local minZ = math.floor((position.Z - radius) / CELL_SIZE)
	local maxZ = math.floor((position.Z + radius) / CELL_SIZE)

	local radiusSq = radius * radius

	for cx = minX, maxX do
		for cy = minY, maxY do
			for cz = minZ, maxZ do
				local cell = g[CellKeyOf(cx, cy, cz)]

				if cell then
					-- SharedTable does not support pairs(); use generic for iteration.
					for entityId, _ in cell do
						local entity = CollectionService:GetTagged(entityId)[1]
						if entity then
							local entityPos = GetEntityPosition(entity)
							if entityPos then
								local d = entityPos - position
								if d:Dot(d) <= radiusSq then
									table.insert(results, entity)
								end
							end
						end
					end
				end
			end
		end
	end

	return results
end

return SpatialHash
