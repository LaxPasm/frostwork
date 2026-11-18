--!strict

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local Packages = FrostworkStorage:WaitForChild("Packages")
local UIComponents = FrostworkStorage:WaitForChild("Components"):WaitForChild("UIComponents")
local PromptTester = require(UIComponents:WaitForChild("PromptTester"))

local Roact = require(Packages:WaitForChild("Roact"))
local FrostworkGui = require(UIComponents:WaitForChild("FrostworkGui"))
local PromptBackground = require(UIComponents:WaitForChild("PromptBackground"))
local PromptLightingBlur = require(UIComponents:WaitForChild("PromptLightingBlur"))

local FADE_DRIVER_NAME = "PromptFadeDriver"

local TWEEN_INFO = TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)

local PromptController = {
	Category = "Controllers",
	_registry = nil :: any,
	_shown = false,
	_setFade = nil :: ((number) -> ())?,
	_fadeDriver = nil :: NumberValue?,
	_fadeTween = nil :: Tween?,
	_roactHandle = nil :: any,
}

function PromptController:Init(registry: any)
	self._registry = registry
end

function PromptController:_cancelFadeTween()
	local tween = self._fadeTween
	if tween then
		tween:Cancel()
		self._fadeTween = nil
	end
	PromptLightingBlur.CancelTween()
end

function PromptController:_applyFade(amount: number)
	local setFade = self._setFade
	if setFade then
		setFade(amount)
	end
end

function PromptController:_tweenFade(target: number, onComplete: (() -> ())?)
	self:_cancelFadeTween()

	local driver = self._fadeDriver
	if driver == nil then
		return
	end

	local fadeTween = TweenService:Create(driver, TWEEN_INFO, { Value = target })
	self._fadeTween = fadeTween

	PromptLightingBlur.TweenTo(target)

	if onComplete then
		fadeTween.Completed:Once(function(playbackState: Enum.PlaybackState)
			if playbackState == Enum.PlaybackState.Completed then
				onComplete()
			end
		end)
	end

	fadeTween:Play()
end

function PromptController:Start()
	local promptLayer = FrostworkGui.GetLayer("Prompt")

	local fadeBinding, setFade = Roact.createBinding(0)
	self._setFade = setFade

	local fadeDriver = Instance.new("NumberValue")
	fadeDriver.Name = FADE_DRIVER_NAME
	fadeDriver.Value = 0
	fadeDriver.Parent = promptLayer
	self._fadeDriver = fadeDriver

	local maid = self._registry:GetMaid(self)
	maid:Track(fadeDriver.Changed:Connect(function(value: number)
		self:_applyFade(value)
	end))

	local element = Roact.createElement(PromptBackground, {
		fade = fadeBinding,
	})

	self._roactHandle = Roact.mount(element, promptLayer)
	maid:Track(function()
		self:_cancelFadeTween()
		if self._roactHandle then
			Roact.unmount(self._roactHandle)
			self._roactHandle = nil
		end
		if fadeDriver.Parent then
			fadeDriver:Destroy()
		end
		self._fadeDriver = nil
	end)

	if self._registry then
		PromptTester.Bind(self._registry)
	end

end

function PromptController:Show()
	self._shown = true
	self:_tweenFade(1)
end

function PromptController:Hide()
	if not self._shown then
		return
	end

	self:_tweenFade(0, function()
		self._shown = false
	end)
end

function PromptController:IsVisible(): boolean
	return self._shown
end

return PromptController
