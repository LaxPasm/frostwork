--!strict
--[[
	MarketService - monetization: developer product receipts, game pass checks and server-side prompts.

	RECEIPTS ARE SAFE BY DEFAULT (fixed in 1.10.0; this service used to grant blindly):
	  * A product with NO registered handler is NOT granted. It returns NotProcessedYet, so Roblox retries
	    the receipt later and refunds the player if it is never granted. (It used to return PurchaseGranted
	    "to avoid retries", which charged players for nothing whenever a handler failed to load.)
	  * A buyer whose data has not loaded gets NotProcessedYet too, so handlers can write PlayerData safely.
	  * A PurchaseId is granted at most ONCE. Granted ids are recorded in the buyer's profile under
	    Server.ProcessedReceipts (the newest RECEIPT_HISTORY are kept); a repeat is acknowledged without
	    calling the handler again.
	Handlers are (player, receiptInfo) -> Enum.ProductPurchaseDecision (or true / false) and only have to grant the
	item. A handler that returns nothing is reported as a red error and treated as NotProcessedYet.

	WHAT "GRANTED" MEANS (read this before selling anything you cannot afford to lose): PurchaseGranted is returned
	as soon as the profile changes IN MEMORY. If the server crashes before the profile's next save, the item AND the
	receipt are both lost, and Roblox will not send that purchase again. A game that cannot accept that must flush its
	profile (`PlayerData.Server.Flush(player)`) before the handler returns.

	GAME PASS OWNERSHIP from the client goes through NetworkBridge.MarketOwnsGamePass (request/response),
	with the answer cached per player and pass for OWNS_CACHE_SECONDS. (It used to be a raw RemoteFunction
	at Frostwork Storage > Market > OwnsGamePass, the one remote outside NetworkBridge.)

	Fixed in 1.16.4:
	  1. The client can only ask about passes in MarketCatalog; any other id is false with no web call and no cache entry.
	  2. Two copies of one receipt delivered while the handler yields: the second gets NotProcessedYet (in-flight guard).
	  3. If recording a granted receipt fails, it is a red error and the receipt is still PurchaseGranted (never twice).
	  4. A failed ownership call is no longer cached as false; the last known answer is used instead.
	  5. A pass bought in the game is cached as owned at once, and an owned answer never expires.
	  6. Receipt pruning never evicts the receipt just recorded, and ties are ordered deterministically.
	  7. A repeat of an already-granted receipt is acknowledged even if its handler is no longer registered.
	  8. MarketCatalog refuses negative, NaN, fractional and over-large ids (see MarketCatalog).
	  9. The PlayerRemoving connection is tracked by the service's Maid; a leaving player's cache and in-flight entries are cleared.
]]

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local Packages = FrostworkStorage:WaitForChild("Packages")
local Registry = require(Packages:WaitForChild("Registry"))
local Catalog = require(FrostworkStorage:WaitForChild("MarketCatalog"))
local NetworkBridge = require(FrostworkStorage:WaitForChild("NetworkBridge"))
local PlayerData = require(FrostworkStorage:WaitForChild("PlayerData"))

export type ProductReceiptHandler = (player: Player, receiptInfo: any) -> Enum.ProductPurchaseDecision | boolean

local RECEIPT_HISTORY = 100 -- granted PurchaseIds remembered per player
local OWNS_CACHE_SECONDS = 5

local MarketService = {
	Category = "Services",
	Priority = 75,
	_productHandlers = {} :: { [number]: ProductReceiptHandler },
	_warnedUnknown = {} :: { [number]: boolean },
	_warnedBadReturn = {} :: { [number]: boolean },
	_inFlight = {} :: { [string]: Player }, -- PurchaseIds whose handler is running right now, and who bought them
}

local _ownsCache: { [Player]: { [number]: { owns: boolean, at: number } } } = setmetatable({}, { __mode = "k" }) :: any
local _catalogPasses: { [number]: boolean } = {} -- the game pass ids in MarketCatalog, filled once in Start

function MarketService:RegisterProductReceiptHandler(productId: number, handler: ProductReceiptHandler)
	assert(typeof(productId) == "number" and productId > 0, "Invalid developer product id")
	assert(typeof(handler) == "function", "Handler must be a function")

	if self._productHandlers[productId] ~= nil then
		warn(("[MarketService]: Overwriting receipt handler for product %d"):format(productId))
	end

	self._productHandlers[productId] = handler
end

--[[ Optional sugar over catalog keys ]]
function MarketService:RegisterDeveloperProductReceiptHandler(catalogKey: string, handler: ProductReceiptHandler)
	local id = Catalog.ResolveDeveloperProduct(catalogKey)
	self:RegisterProductReceiptHandler(id, handler)
end

-- One Roblox web call. Returns (ok, owns): ok is false when the call itself failed, so a caller can tell "no" from
-- "could not ask".
function MarketService:_lookupOwns(player: Player, gamePassId: number): (boolean, boolean)
	local ok, owns = pcall(function()
		return MarketplaceService:UserOwnsGamePassAsync(player.UserId, gamePassId)
	end)
	return ok == true, ok == true and owns == true
end

-- (Before 1.10.0 this called UserOwnsPassAsync, which is not a Roblox method: the pcall swallowed the error
-- and every check answered false.)
function MarketService:UserOwnsGamePass(player: Player, gamePassId: number): boolean
	local ok, owns = self:_lookupOwns(player, gamePassId)
	return ok and owns
end

function MarketService:GetCatalog()
	return Catalog
end

--[[ Server-side purchase prompt ]]
function MarketService:PromptDeveloperProduct(player: Player, productId: number)
	assert(player and player:IsDescendantOf(Players))
	assert(typeof(productId) == "number" and productId > 0, "Invalid developer product id")
	MarketplaceService:PromptProductPurchase(player, productId)
end

function MarketService:PromptGamePass(player: Player, gamePassId: number)
	assert(player and player:IsDescendantOf(Players))
	assert(typeof(gamePassId) == "number" and gamePassId > 0, "Invalid game pass id")
	MarketplaceService:PromptGamePassPurchase(player, gamePassId)
end

-- The client's ownership question. Only passes in MarketCatalog are answered (anything else is false with no web call
-- and no cache entry), so the cache holds at most one entry per catalog pass per player. An owned answer never
-- expires; a "no" is trusted for OWNS_CACHE_SECONDS. A failed web call is not cached: the last known answer (or false)
-- is returned and the next question asks again.
function MarketService:_ownsForClient(player: Player, gamePassId: any): boolean
	if typeof(gamePassId) ~= "number" or not _catalogPasses[gamePassId] then
		return false
	end
	local cache = _ownsCache[player]
	if not cache then
		cache = {}
		_ownsCache[player] = cache
	end
	local hit = cache[gamePassId]
	local now = os.clock()
	if hit and (hit.owns or now - hit.at < OWNS_CACHE_SECONDS) then
		return hit.owns
	end
	local ok, owns = self:_lookupOwns(player, gamePassId)
	if not ok then
		return if hit then hit.owns else false
	end
	cache[gamePassId] = { owns = owns, at = now }
	return owns
end

-- Remember a granted PurchaseId; keep only the newest RECEIPT_HISTORY. The id just recorded is never evicted; the
-- others are ordered by (time ascending, id ascending), so a tie is always settled the same way.
function MarketService:HasReceipt(player: Player, purchaseId: string): boolean
	if not player or typeof(purchaseId) ~= "string" or purchaseId == "" then
		return false
	end
	local data = PlayerData.TryGet(player)
	if not data then
		return false
	end
	local history = data.Server.ProcessedReceipts.Get()
	return typeof(history) == "table" and history[purchaseId] ~= nil
end

function MarketService:_recordReceipt(player: Player, purchaseId: string)
	local data = PlayerData.TryGet(player)
	if not data then
		error("Player data is not ready for " .. player.Name)
	end

	local receipts = data.Server.ProcessedReceipts
	receipts.Child(purchaseId).Set(os.time())

	local history = receipts.Get()
	if typeof(history) ~= "table" then
		return
	end
	local others = {}
	local total = 0
	for id, at in pairs(history) do
		total += 1
		if id ~= purchaseId then
			table.insert(others, { id = id, at = if typeof(at) == "number" then at else 0 })
		end
	end
	if total <= RECEIPT_HISTORY then
		return
	end
	table.sort(others, function(a, b)
		if a.at ~= b.at then
			return a.at < b.at
		end
		return tostring(a.id) < tostring(b.id)
	end)
	for i = 1, math.min(total - RECEIPT_HISTORY, #others) do
		receipts.Remove(others[i].id)
	end
end

-- Runs the handler and turns its answer into a decision. Called by _HandleReceipt with the receipt marked in flight.
-- (Written with an explicit `self: any` only so that the strict type checker does not try to unify the self types of
-- two methods that call each other; it is called as self:_runHandler(...) like any method.)
function MarketService._runHandler(
	self: any,
	buyingPlayer: Player,
	handler: ProductReceiptHandler,
	receiptInfo: any,
	productId: number,
	purchaseId: string
): Enum.ProductPurchaseDecision
	local ok, decision = pcall(handler :: ProductReceiptHandler, buyingPlayer, receiptInfo)

	if not ok then
		warn("[MarketService]: Receipt handler threw: " .. tostring(decision))
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	-- FGF 1.10: true / false are accepted as PurchaseGranted / NotProcessedYet. Anything else (most often a handler
	-- that forgot its return) is NotProcessedYet, reported as a red error once per product, because Roblox will
	-- keep re-sending that receipt and a handler that DID grant would grant again.
	if decision == true then
		decision = Enum.ProductPurchaseDecision.PurchaseGranted
	elseif decision == false then
		decision = Enum.ProductPurchaseDecision.NotProcessedYet
	end
	if typeof(decision) ~= "EnumItem" or decision.EnumType ~= Enum.ProductPurchaseDecision then
		if not self._warnedBadReturn[productId] then
			self._warnedBadReturn[productId] = true
			task.spawn(error, "[MarketService]: The receipt handler for product " .. tostring(productId) .. " returned " .. tostring(decision) .. ". Return Enum.ProductPurchaseDecision.PurchaseGranted after granting (or true). Treated as NotProcessedYet, so Roblox will send it again.", 0)
		end
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	if decision == Enum.ProductPurchaseDecision.PurchaseGranted then
		-- The item is already granted. If the receipt cannot be recorded, say so loudly but still answer PurchaseGranted:
		-- answering NotProcessedYet would make Roblox send it again and the handler would grant a second time.
		local recorded, recordError = pcall(function()
			self:_recordReceipt(buyingPlayer, purchaseId)
		end)
		if not recorded then
			task.spawn(error, "[MarketService]: Purchase " .. purchaseId .. " of product " .. tostring(productId) .. " WAS granted to " .. buyingPlayer.Name .. ", but its receipt could not be recorded (" .. tostring(recordError) .. "). It is still answered PurchaseGranted so it is not granted twice; if the server stops before the profile saves, the item may be lost.", 0)
		end
	end
	return decision
end

function MarketService:_HandleReceipt(receiptInfo: any): Enum.ProductPurchaseDecision
	-- Coexistence bridge: if Scribe owns this developer product (registered in PlayerDataConfig.Products
	-- or RetiredProducts with OwnReceipts = false), let Scribe's durable transaction/AwaitSave handler
	-- process it first. Unregistered products return nil and fall through to MarketService handlers.
	local serverApi: any = (PlayerData :: any).Server
	if type(serverApi) == "table" and type(serverApi.TryHandleReceipt) == "function" then
		local okScribe, scribeDecision = pcall(serverApi.TryHandleReceipt, receiptInfo)
		if okScribe and typeof(scribeDecision) == "EnumItem" and scribeDecision.EnumType == Enum.ProductPurchaseDecision then
			return scribeDecision
		end
	end

	local productId = receiptInfo.ProductId
	local purchaseId = tostring(receiptInfo.PurchaseId)
	local handler = self._productHandlers[productId]
	local buyingPlayer = Players:GetPlayerByUserId(receiptInfo.PlayerId :: number)

	if not buyingPlayer then
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	-- Never yields: a buyer whose profile is not loaded yet is simply asked again later.
	local data = PlayerData.TryGet(buyingPlayer)
	if not data then
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	-- Before the handler lookup on purpose: a repeat of a receipt that was granted is always acknowledged, even if the
	-- handler for that product is no longer registered.
	local history = data.Server.ProcessedReceipts.Get()
	if typeof(history) == "table" and history[purchaseId] ~= nil then
		return Enum.ProductPurchaseDecision.PurchaseGranted -- already granted once; do not grant again
	end

	if handler == nil then
		if not self._warnedUnknown[productId] then
			self._warnedUnknown[productId] = true
			warn(("[MarketService]: No receipt handler for developer product %s; leaving purchase %s unprocessed so Roblox retries or refunds it"):format(tostring(productId), purchaseId))
		end
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	-- A second copy of this receipt while the first one's handler is still running (a handler can yield) must not
	-- reach the handler too. Roblox sends it again later, by which time the first copy has been recorded.
	if self._inFlight[purchaseId] ~= nil then
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	self._inFlight[purchaseId] = buyingPlayer
	local ok, decision = pcall(function()
		return self:_runHandler(buyingPlayer, handler, receiptInfo, productId, purchaseId)
	end)
	self._inFlight[purchaseId] = nil -- always cleared, also when the handler threw

	if not ok then
		warn("[MarketService]: Receipt processing failed: " .. tostring(decision))
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	return decision :: Enum.ProductPurchaseDecision
end

function MarketService:Init()
	-- Clean up the old raw RemoteFunction folder if an older place still has one.
	local legacy = FrostworkStorage:FindFirstChild("Market")
	if legacy then
		legacy:Destroy()
	end
end

function MarketService:Start()
	local maid = Registry:GetMaid(self)

	-- The game pass ids the client may ask about: the ones in MarketCatalog, and no others.
	for _, id in pairs(Catalog.GetGamePasses()) do
		if typeof(id) == "number" and id > 0 then
			_catalogPasses[id] = true
		end
	end

	maid:Track(Players.PlayerRemoving:Connect(function(player)
		_ownsCache[player] = nil
		for purchaseId, buyer in pairs(self._inFlight) do
			if buyer == player then
				self._inFlight[purchaseId] = nil
			end
		end
	end))

	-- A pass bought in the game is owned from this moment; do not wait for the cache to expire.
	maid:Track(MarketplaceService.PromptGamePassPurchaseFinished:Connect(function(player: Player, gamePassId: number, wasPurchased: boolean)
		if wasPurchased ~= true or not _catalogPasses[gamePassId] or not player:IsDescendantOf(Players) then
			return
		end
		local cache = _ownsCache[player]
		if not cache then
			cache = {}
			_ownsCache[player] = cache
		end
		cache[gamePassId] = { owns = true, at = os.clock() }
	end))

	NetworkBridge.MarketOwnsGamePass.OnServerInvoke = function(player: Player, gamePassId: number): boolean
		return MarketService:_ownsForClient(player, gamePassId)
	end

	MarketplaceService.ProcessReceipt = function(receiptInfo)
		return MarketService:_HandleReceipt(receiptInfo)
	end

	if game:GetService("RunService"):IsStudio() and pcall(Catalog.ResolveDeveloperProduct, "TestDevProduct") then
		self:RegisterDeveloperProductReceiptHandler("TestDevProduct", function(player: Player, receiptInfo: any)
			print(
				("[MarketService]: TestDevProduct granted for %s (Purchase %s)"):format(
					player.Name,
					tostring(receiptInfo.PurchaseId)
				)
			)
			return Enum.ProductPurchaseDecision.PurchaseGranted
		end)
	end
end

return MarketService
