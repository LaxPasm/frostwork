--!strict

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Client = Players.LocalPlayer

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local UIComponents = FrostworkStorage:WaitForChild("Components"):WaitForChild("UIComponents")
local MarketCatalog = require(FrostworkStorage:WaitForChild("MarketCatalog"))
local PurchaseConfetti = require(UIComponents:WaitForChild("PurchaseConfetti"))
local NetworkBridge = require(FrostworkStorage:WaitForChild("NetworkBridge"))

local MarketController = {
	Category = "Controllers",
	_registry = nil :: any,
}

function MarketController:Init(registry: any)
	self._registry = registry
end

-- (Before 1.10.0, Start waited up to 120 s for a RemoteFunction folder, holding up every controller started
-- after it. Ownership now goes through NetworkBridge.MarketOwnsGamePass, so there is nothing to wait for.)
function MarketController:Start() end

function MarketController:_getPromptController(): any
	return self._registry:GetByName("PromptController")
end

function MarketController:_promptWithBackdrop(
	promptFn: () -> (),
	finishedEvent: RBXScriptSignal,
	isLocalPlayer: (...any) -> boolean,
	didSucceed: (...any) -> boolean
)
	local promptController = self:_getPromptController()
	promptController:Show()

	local connection: RBXScriptConnection?
	connection = finishedEvent:Connect(function(...)
		if not isLocalPlayer(...) then
			return
		end
		if connection then
			connection:Disconnect()
			connection = nil
		end
		if didSucceed(...) then
			PurchaseConfetti.Play(self._registry)
		end
		promptController:Hide()
	end)

	local ok, err = pcall(promptFn)
	if not ok then
		if connection then
			connection:Disconnect()
			connection = nil
		end
		promptController:Hide()
		error(err, 2)
	end
end

local function didPurchaseDeveloperProduct(_userId: number, _productId: number, isPurchased: boolean): boolean
	return isPurchased
end

local function didPurchaseGamePass(_player: Player, _gamePassId: number, wasPurchased: boolean): boolean
	return wasPurchased
end

local function isLocalPlayerFromUserId(userId: number): boolean
	return userId == Client.UserId
end

local function isLocalPlayerFromInstance(player: Player): boolean
	return player == Client
end

function MarketController:PromptDeveloperProduct(productId: number)
	assert(typeof(productId) == "number" and productId > 0, "[MarketController]: Invalid developer product id")
	MarketplaceService:PromptProductPurchase(Client, productId)
end

function MarketController:PromptDeveloperProductNamed(catalogKey: string)
	self:PromptDeveloperProduct(MarketCatalog.ResolveDeveloperProduct(catalogKey))
end

function MarketController:PromptGamePass(gamePassId: number)
	assert(typeof(gamePassId) == "number" and gamePassId > 0, "[MarketController]: Invalid game pass id")
	MarketplaceService:PromptGamePassPurchase(Client, gamePassId)
end

function MarketController:PromptGamePassNamed(catalogKey: string)
	self:PromptGamePass(MarketCatalog.ResolveGamePass(catalogKey))
end

function MarketController:PromptDeveloperProductWithBackdrop(productId: number)
	self:_promptWithBackdrop(function()
		self:PromptDeveloperProduct(productId)
	end, MarketplaceService.PromptProductPurchaseFinished, isLocalPlayerFromUserId, didPurchaseDeveloperProduct)
end

function MarketController:PromptDeveloperProductNamedWithBackdrop(catalogKey: string)
	self:_promptWithBackdrop(function()
		self:PromptDeveloperProductNamed(catalogKey)
	end, MarketplaceService.PromptProductPurchaseFinished, isLocalPlayerFromUserId, didPurchaseDeveloperProduct)
end

function MarketController:PromptGamePassWithBackdrop(gamePassId: number)
	self:_promptWithBackdrop(function()
		self:PromptGamePass(gamePassId)
	end, MarketplaceService.PromptGamePassPurchaseFinished, isLocalPlayerFromInstance, didPurchaseGamePass)
end

function MarketController:PromptGamePassNamedWithBackdrop(catalogKey: string)
	self:_promptWithBackdrop(function()
		self:PromptGamePassNamed(catalogKey)
	end, MarketplaceService.PromptGamePassPurchaseFinished, isLocalPlayerFromInstance, didPurchaseGamePass)
end

function MarketController:GetOwnsGamePass(gamePassId: number): boolean
	if typeof(gamePassId) ~= "number" or gamePassId <= 0 then
		return false
	end

	local success, ownsPass = pcall(function()
		return NetworkBridge.MarketOwnsGamePass:InvokeServer(gamePassId)
	end)

	return success == true and ownsPass == true
end

function MarketController:GetCatalog()
	return MarketCatalog
end

return MarketController
