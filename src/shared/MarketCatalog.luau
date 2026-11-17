--!strict
--[[
	Maps catalog keys to Roblox developer product and game pass ids.
	Replace placeholder 0 values with real ids from the Creator Dashboard.
]]

local DEVELOPER_PRODUCTS: { [string]: number } = {
	TestDevProduct = 0,
}

local GAME_PASSES: { [string]: number } = {
	TestGamePass = 0,
}

local function resolve(map: { [string]: number }, key: string, label: string): number
	local id = map[key]
	assert(id ~= nil, (`[MarketCatalog]: Unknown {label} catalog key "{key}"`))
	assert(
		typeof(id) == "number" and id == id and id > 0 and id < 2 ^ 53 and id % 1 == 0,
		(`[MarketCatalog]: {label} "{key}" has the invalid id {tostring(id)} — it must be a whole number from 1 to 2^53 - 1; set a real id in MarketCatalog`)
	)
	return id
end

local MarketCatalog = {}

function MarketCatalog.ResolveDeveloperProduct(catalogKey: string): number
	return resolve(DEVELOPER_PRODUCTS, catalogKey, "developer product")
end

function MarketCatalog.ResolveGamePass(catalogKey: string): number
	return resolve(GAME_PASSES, catalogKey, "game pass")
end

function MarketCatalog.GetDeveloperProducts(): { [string]: number }
	return DEVELOPER_PRODUCTS
end

function MarketCatalog.GetGamePasses(): { [string]: number }
	return GAME_PASSES
end

return MarketCatalog
