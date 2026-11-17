--!strict
--[[
	Full purchase-flow tester: dim backdrop + Roblox marketplace prompt.

	Set DEFAULT_PROMPT_ID to a MarketCatalog key (e.g. "TestDevProduct") or a numeric id.
	F3 → Tools → Prompt (no Debug mode required).
]]

local IrisDebugSuite = require(script.Parent.IrisDebugSuite)

-- Catalog key (MarketCatalog) or numeric Roblox id:
local DEFAULT_PROMPT_ID = "TestDevProduct"

export type ProductKind = "DeveloperProduct" | "GamePass"

local testState = {
	promptId = DEFAULT_PROMPT_ID,
	productKind = "DeveloperProduct" :: ProductKind,
}

local PromptTester = {}

function PromptTester.GetPromptId(): string
	return testState.promptId
end

function PromptTester.GetProductKind(): ProductKind
	return testState.productKind
end

local function resolveNumericId(idText: string): number?
	local numericId = tonumber(idText)
	if numericId == nil or numericId <= 0 then
		return nil
	end
	return numericId
end

local function runFullPrompt(registry: any)
	local idText = testState.promptId
	if idText == "" then
		warn("[PromptTester]: Enter a catalog key or numeric id")
		return
	end

	local marketController = registry:GetByName("MarketController")
	local numericId = resolveNumericId(idText)
	local kind = testState.productKind

	if kind == "GamePass" then
		if numericId then
			marketController:PromptGamePassWithBackdrop(numericId)
		else
			marketController:PromptGamePassNamedWithBackdrop(idText)
		end
	else
		if numericId then
			marketController:PromptDeveloperProductWithBackdrop(numericId)
		else
			marketController:PromptDeveloperProductNamedWithBackdrop(idText)
		end
	end
end

function PromptTester.Bind(registry: any)
	IrisDebugSuite.RegisterToolSection("Prompt", 15, function(Iris)
		Iris.Tree({ "Prompt (full flow)" })
		Iris.Text({ "Backdrop + Roblox purchase dialog. Use a MarketCatalog key or numeric id." })

		Iris.RadioButton({ "Developer product", "DeveloperProduct" }, {
			index = Iris.TableState(testState, "productKind"),
		})
		Iris.RadioButton({ "Game pass", "GamePass" }, {
			index = Iris.TableState(testState, "productKind"),
		})

		Iris.InputText({ "Catalog key or id" }, {
			text = Iris.TableState(testState, "promptId"),
		})

		if Iris.Button({ "Prompt player" }).clicked() then
			runFullPrompt(registry)
		end

		Iris.Separator()
		Iris.Text({ "Backdrop only:" })

		local promptController = registry:GetByName("PromptController")

		if Iris.Button({ "Show backdrop" }).clicked() then
			promptController:Show()
		end
		if Iris.Button({ "Hide backdrop" }).clicked() then
			promptController:Hide()
		end

		Iris.Text({ `Backdrop visible: {promptController:IsVisible()}` })
		Iris.Text({ `Kind: {testState.productKind}` })
		if testState.promptId ~= "" then
			Iris.Text({ `Id: {testState.promptId}` })
		end
		Iris.End()
	end)
end

return PromptTester
