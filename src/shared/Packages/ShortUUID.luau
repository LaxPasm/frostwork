--!strict
local ShortUUID = {}

--[[
	ShortUUID Package
	Generates and manages small-length numeric UUIDs.
	Maintains a bidirectional mapping between items (instances/tables) and their UUIDs.
]]

type UUID = string

-- Use weak tables for automatic memory management of GC'able items (tables)
local itemToUUID: {[any]: UUID} = setmetatable({}, {__mode = "k"})
local uuidToItem: {[UUID]: any} = setmetatable({}, {__mode = "v"})

local CHARSET = "0123456789"
local CHAR_ARRAY = CHARSET:split("")
local rng = Random.new()
local DEFAULT_LENGTH = 5

-- Internal function to generate a random string of fixed length
local function generateUUID(length: number): UUID
	local result = table.create(length)
	for i = 1, length do
		result[i] = CHAR_ARRAY[rng:NextInteger(1, #CHAR_ARRAY)]
	end
	return table.concat(result)
end

--[[
	Returns the UUID for a given item. 
	If the item doesn't have one, it generates a new unique UUID.
	If the item is an Instance, it will automatically clean up the mapping when destroyed.
	If the item is a table, weak tables will handle cleanup once no references remain.
]]
function ShortUUID.GetUUID(item: any, length: number?): UUID
	if typeof(item) == "Instance" then
		local existing = item:GetAttribute("_ShortUUID")
		if existing then
			return existing
		end
	end

	if item ~= nil and itemToUUID[item] then
		return itemToUUID[item]
	end

	local uuidLength = length or DEFAULT_LENGTH
	local uuid: UUID
	local attempts = 0
	repeat
		uuid = generateUUID(uuidLength)
		attempts += 1
		if attempts > 200 then
			error("ShortUUID: Failed to generate a unique UUID. Pool might be saturated for " .. uuidLength .. " digits.")
		end
	until not uuidToItem[uuid]

	-- Try to store state. If in parallel, this will fail for Attributes/Events, but module table is fine (per-actor).
	-- If item is provided, handle mapping
	if item ~= nil then
		itemToUUID[item] = uuid
		uuidToItem[uuid] = item

		if typeof(item) == "Instance" then
			-- SetAttribute and Destroying:Once are NOT parallel safe.
			-- We use pcall to skip them if we are in a parallel thread.
			-- Ideally, GetUUID is called in Serial first to "warm up" the attribute.
			pcall(function()
				item:SetAttribute("_ShortUUID", uuid)
				item.Destroying:Once(function()
					ShortUUID.RemoveItem(item)
				end)
			end)
		end
	end

	return uuid
end

--[[
	Returns the item associated with a given UUID.
]]
function ShortUUID.ReturnItem(uuid: UUID): any?
	return uuidToItem[uuid]
end

--[[
	Manually removes an item and its associated UUID from the mapping.
]]
function ShortUUID.RemoveItem(item: any)
	local uuid = itemToUUID[item]
	if uuid then
		itemToUUID[item] = nil
		uuidToItem[uuid] = nil
	end
end

--[[
	Clears all mappings.
]]
function ShortUUID.Clear()
	table.clear(itemToUUID)
	table.clear(uuidToItem)
end

--[[
    Benchmarks the generation and lookup of n UUIDs.
    Reports performance and pool saturation.
]]
function ShortUUID.Benchmark(numItems: number)
	print("--- ShortUUID Benchmark Started ---")
	local start = os.clock()
	
	-- Pre-create items to isolate generation time
	local testItems = table.create(numItems)
	for i = 1, numItems do
		testItems[i] = {id = i}
	end
	
	local genStart = os.clock()
	for i = 1, numItems do
		ShortUUID.GetUUID(testItems[i])
	end
	local genEnd = os.clock()
	
	local lookupStart = os.clock()
	for i = 1, numItems do
		local uuid = itemToUUID[testItems[i]]
		local item = uuidToItem[uuid]
		if not item then
			warn("Lookup failed for item", i)
		end
	end
	local lookupEnd = os.clock()
	
	local activeCount = 0
	for _ in pairs(uuidToItem) do activeCount += 1 end
	
	local genTime = genEnd - genStart
	local lookupTime = lookupEnd - lookupStart
	
	print(string.format("Items: %d", numItems))
	print(string.format("Generation Time: %.4f seconds (%.2f op/s)", genTime, numItems / genTime))
	print(string.format("Lookup Time: %.4f seconds (%.2f op/s)", lookupTime, numItems / lookupTime))
	print(string.format("Pool Usage: %d active UUIDs", activeCount))
	print(string.format("Total Benchmark Time: %.4f seconds", os.clock() - start))
	print("--- End Benchmark ---")
end

return ShortUUID
