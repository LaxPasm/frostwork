--!strict
--[[
	Client prompt backdrop blur via Lighting.BlurEffect.
]]

local Lighting = game:GetService("Lighting")
local TweenService = game:GetService("TweenService")

local BLUR_NAME = "FrostworkPromptBlur"
local BLUR_SIZE = 24

local TWEEN_INFO = TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)

local PromptLightingBlur = {
	_blur = nil :: BlurEffect?,
	_tween = nil :: Tween?,
}

local function getBlur(): BlurEffect
	local existing = PromptLightingBlur._blur
	if existing and existing.Parent == Lighting then
		return existing
	end

	local blur = Lighting:FindFirstChild(BLUR_NAME)
	if blur and blur:IsA("BlurEffect") then
		PromptLightingBlur._blur = blur
		return blur
	end

	local created = Instance.new("BlurEffect")
	created.Name = BLUR_NAME
	created.Size = 0
	created.Enabled = true
	created.Parent = Lighting
	PromptLightingBlur._blur = created
	return created
end

function PromptLightingBlur.GetSize(): number
	return getBlur().Size
end

function PromptLightingBlur.CancelTween()
	local tween = PromptLightingBlur._tween
	if tween then
		tween:Cancel()
		tween:Destroy()
		PromptLightingBlur._tween = nil
	end
end

function PromptLightingBlur.TweenTo(fade: number)
	PromptLightingBlur.CancelTween()

	local blur = getBlur()
	local targetSize = fade * BLUR_SIZE
	local tween = TweenService:Create(blur, TWEEN_INFO, { Size = targetSize })
	PromptLightingBlur._tween = tween
	tween.Completed:Once(function()
		if PromptLightingBlur._tween == tween then
			PromptLightingBlur._tween = nil
		end
		tween:Destroy()
	end)
	tween:Play()
end

return PromptLightingBlur
