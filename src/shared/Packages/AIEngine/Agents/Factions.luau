--[[
	Factions - who is hostile to whom. An entity (an agent, a player character, anything) belongs to a
	faction through its "Faction" attribute; relationships are Hostile -1 / Neutral 0 / Friendly 1 and
	symmetric.

	WHERE THE STATE LIVES:
	  * relationships: SharedTable AIEngine/Factions, so worker Actors read the same graph (combat target
	    acquisition calls IsHostile in parallel);
	  * the Faction attribute: on the entity, so every VM sees it;
	  * the faction list and member lists (CreateFaction, GetAllFactionNPCs): THIS VM only. Create factions
	    and read members on the server's main VM (AIEngineService calls SetEntityFaction there for
	    args.Faction).
	A member leaves its list when it is destroyed (3.5 watched every instance removed in the whole
	game for this, in every VM).
]]

local CollectionService = game:GetService("CollectionService")
local SharedTableRegistry = game:GetService("SharedTableRegistry")
local AIEngine = require(script.Parent.Parent)
local FrostworkPackages = AIEngine.Packages

local ShortUUID = require(FrostworkPackages:WaitForChild("ShortUUID"))
local Signal = require(FrostworkPackages:WaitForChild("Signal"))
local AgentEvents = require(script.Parent:WaitForChild("AgentEvents"))

local Factions = {}

-- Relationship Constants
Factions.Relationships = {
	Hostile = -1,
	Neutral = 0,
	Friendly = 1,
}

-- Events
Factions.EntityFactionChanged = Signal() -- (entity: Instance, newFaction: string, oldFaction: string?)
Factions.RelationshipChanged = Signal() -- (factionA: string, factionB: string, level: number)

local factions = {}
local factionMembers: { [string]: { [Instance]: boolean } } = {} -- factionID -> members (this VM)
local memberConnections: { [Instance]: RBXScriptConnection } = {} -- entity -> its Destroying hook

-- Relationship data is read in the parallel Worker VMs (via BehaviorKit:ReturnTargetsInRange
-- → IsHostile during target acquisition), but written only on the main thread (by the game).
-- A plain Lua table here would be a separate, empty copy in each Worker VM, so IsHostile would
-- always return false there and no agent would ever acquire a target. Back it with a registered
-- SharedTable so every VM reads the same relationship graph. Shape: rel[factionA][factionB] = level.
local REL_KEY = AIEngine.Keys.Factions
local function getRelTable(): SharedTable
	return SharedTableRegistry:GetSharedTable(REL_KEY)
end

--[[
	Resolves an input (Instance or UUID string) to an Instance.
	Uses ShortUUID to find the item if a string is provided.
]]
local function resolveEntity(entityOrUUID: Instance | string): Instance?
	if typeof(entityOrUUID) == "string" then
		local item = ShortUUID.ReturnItem(entityOrUUID)
		if typeof(item) == "Instance" then
			return item
		end
		-- Fallback to Tag if it's not in the registry
		return CollectionService:GetTagged(entityOrUUID)[1]
	end
	return entityOrUUID
end

--[[
	Registers a new faction.
	@param factionID The unique identifier for the faction.
	@param data Optional configuration for the faction.
]]
function Factions:CreateFaction(factionID: string, data: { [any]: any }?)
	if factions[factionID] then
		warn("[Factions] Faction already exists: " .. factionID)
		return
	end
	
	factions[factionID] = data or {}

	-- Ensure this faction's nested SharedTable row exists so SetRelationship's symmetric
	-- writes (rel[A][B] and rel[B][A]) never index nil.
	local rel = getRelTable()
	if not rel[factionID] then
		rel[factionID] = SharedTable.new()
	end

	factionMembers[factionID] = {}
	
	-- By default, a faction is friendly to itself
	self:SetRelationship(factionID, factionID, self.Relationships.Friendly)
end

--[[
	Sets the relationship level between two factions.
	Relationships are symmetrical by default in this implementation.
]]
function Factions:SetRelationship(factionA: string, factionB: string, level: number)
	local rel = getRelTable()
	if not rel[factionA] then
		rel[factionA] = SharedTable.new()
	end
	if not rel[factionB] then
		rel[factionB] = SharedTable.new()
	end

	rel[factionA][factionB] = level
	rel[factionB][factionA] = level

	self.RelationshipChanged:Fire(factionA, factionB, level)
end

--[[
	Gets the relationship level between two factions.
	Defaults to Neutral (0) if no relationship is defined.
]]
function Factions:GetRelationship(factionA: string, factionB: string): number
	local rel = getRelTable()
	local row = rel[factionA]
	if not row then
		return self.Relationships.Neutral
	end
	local level = row[factionB]
	if level == nil then
		return self.Relationships.Neutral
	end
	return level
end

--[[
	Helper to get the faction of an entity.
	Checks for the "Faction" attribute.
	@param entityOrUUID Instance or UUID string.
]]
function Factions:GetEntityFaction(entityOrUUID: Instance | string): string?
	local entity = resolveEntity(entityOrUUID)
	return entity and entity:GetAttribute("Faction")
end

--[[
	Checks if two entities are hostile towards each other based on their factions.
	@param entityA Instance or UUID string.
	@param entityB Instance or UUID string.
]]
function Factions:IsHostile(entityA: Instance | string, entityB: Instance | string): boolean
	local factionA = self:GetEntityFaction(entityA)
	local factionB = self:GetEntityFaction(entityB)
	
	if not factionA or not factionB then
		return false
	end
	
	return self:GetRelationship(factionA, factionB) < 0
end

--[[
	Returns the relationship level between two entities.
	@param entityA Instance or UUID string.
	@param entityB Instance or UUID string.
]]
function Factions:GetEntityRelationship(entityA: Instance | string, entityB: Instance | string): number
	local factionA = self:GetEntityFaction(entityA)
	local factionB = self:GetEntityFaction(entityB)
	
	if not factionA or not factionB then
		return self.Relationships.Neutral
	end
	
	return self:GetRelationship(factionA, factionB)
end

--[[
	Checks if two entities are friendly towards each other based on their factions.
	@param entityA Instance or UUID string.
	@param entityB Instance or UUID string.
]]
function Factions:IsFriendly(entityOrUUIDA: Instance | string, entityOrUUIDB: Instance | string): boolean
	local factionA = self:GetEntityFaction(entityOrUUIDA)
	local factionB = self:GetEntityFaction(entityOrUUIDB)
	
	if not factionA or not factionB then
		return false
	end
	
	return self:GetRelationship(factionA, factionB) == self.Relationships.Friendly
end

--[[
	Assigns a faction to an entity via attribute and manages member tracking.
	@param entityOrUUID Instance or UUID string.
]]
function Factions:SetEntityFaction(entityOrUUID: Instance | string, factionID: string)
	local entity = resolveEntity(entityOrUUID)
	if not entity then return end

	local oldFaction = entity:GetAttribute("Faction")
	if oldFaction == factionID then return end

	-- Remove from old faction members if it exists
	if oldFaction and factionMembers[oldFaction] then
		factionMembers[oldFaction][entity] = nil
	end

	-- Update attribute
	entity:SetAttribute("Faction", factionID)

	-- Add to new faction members if it exists (in this VM)
	if factionMembers[factionID] then
		factionMembers[factionID][entity] = true
		if not memberConnections[entity] then
			memberConnections[entity] = entity.Destroying:Connect(function()
				local conn = memberConnections[entity]
				memberConnections[entity] = nil
				if conn then
					conn:Disconnect()
				end
				for _, members in pairs(factionMembers) do
					members[entity] = nil
				end
			end)
		end
	else
		warn("[Factions] Setting entity to non-existent faction: " .. factionID .. " (create it on this VM first)")
	end

	self.EntityFactionChanged:Fire(entity, factionID, oldFaction)
	AgentEvents.FactionChanged:Fire(entity, factionID, oldFaction)
end

--[[
	Returns all NPCs belonging to a specific faction.
	Returns an array of Instances.
]]
function Factions:GetAllFactionNPCs(factionID: string): {Instance}
	local members = factionMembers[factionID]
	if not members then return {} end

	local result = {}
	for entity, _ in pairs(members) do
		table.insert(result, entity)
	end
	return result
end

--[[
	Removes a faction and its relationships.
	@param factionID The unique identifier for the faction.
]]
function Factions:RemoveFaction(factionID: string)
	if not factions[factionID] then
		return
	end
	
	-- Members leave the faction: clear their attribute too (3.5 left it behind).
	local members = factionMembers[factionID]
	if members then
		for entity in pairs(members) do
			if entity:GetAttribute("Faction") == factionID then
				entity:SetAttribute("Faction", nil)
			end
		end
	end
	factions[factionID] = nil
	factionMembers[factionID] = nil

	-- Cleanup relationships referencing this faction in the shared graph.
	local rel = getRelTable()
	rel[factionID] = nil
	for otherFaction in rel do
		local row = rel[otherFaction]
		if row then
			row[factionID] = nil
		end
	end
end

return Factions
