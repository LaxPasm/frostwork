--!strict
--!optimize 2
--[[
	Reuses ImageLabel instances for 2D particles to reduce allocation churn.
]]

local POOL_PREWARM = 64
local POOL_MAX = 512

local ParticlePool = {
	_container = nil :: Frame?,
	_available = {} :: { ImageLabel },
	_activeCount = 0,
}

local function resetLabel(label: ImageLabel)
	label.Visible = false
	label.Image = ""
	label.ImageTransparency = 0
	label.ImageColor3 = Color3.new(1, 1, 1)
	label.ImageRectOffset = Vector2.zero
	label.ImageRectSize = Vector2.zero
	label.Rotation = 0
	label.Size = UDim2.fromOffset(1, 1)
	label.Position = UDim2.fromOffset(0, 0)
	label.ZIndex = 1
	label.AnchorPoint = Vector2.one / 2
	label.BackgroundTransparency = 1

	for _, child in label:GetChildren() do
		if child:IsA("UIAspectRatioConstraint") then
			child:Destroy()
		end
	end
end

local function createLabel(): ImageLabel
	local label = Instance.new("ImageLabel")
	label.Name = "Particle"
	label.AnchorPoint = Vector2.one / 2
	label.BackgroundTransparency = 1
	label.BorderSizePixel = 0
	label.Visible = false
	return label
end

function ParticlePool.init(host: Instance)
	if ParticlePool._container then
		return
	end

	local container = Instance.new("Frame")
	container.Name = "_ParticlePool"
	container.Size = UDim2.fromOffset(0, 0)
	container.BackgroundTransparency = 1
	container.Visible = false
	container.Parent = host

	ParticlePool._container = container

	for _ = 1, POOL_PREWARM do
		local label = createLabel()
		label.Parent = container
		table.insert(ParticlePool._available, label)
	end
end

function ParticlePool.acquire(displayParent: GuiObject): ImageLabel
	local label: ImageLabel

	if #ParticlePool._available > 0 then
		label = table.remove(ParticlePool._available) :: ImageLabel
	else
		label = createLabel()
	end

	resetLabel(label)
	label.Visible = true
	label.Parent = displayParent
	ParticlePool._activeCount += 1

	return label
end

function ParticlePool.release(label: ImageLabel)
	if not label or not label:IsA("ImageLabel") then
		return
	end

	local container = ParticlePool._container
	if not container then
		label:Destroy()
		return
	end

	resetLabel(label)
	label.Parent = container

	ParticlePool._activeCount = math.max(0, ParticlePool._activeCount - 1)

	if #ParticlePool._available < POOL_MAX then
		table.insert(ParticlePool._available, label)
	else
		label:Destroy()
	end
end

function ParticlePool.getStats(): { available: number, active: number }
	return {
		available = #ParticlePool._available,
		active = ParticlePool._activeCount,
	}
end

function ParticlePool.destroy()
	local container = ParticlePool._container
	if container then
		container:Destroy()
	end

	ParticlePool._container = nil
	table.clear(ParticlePool._available)
	ParticlePool._activeCount = 0
end

return ParticlePool
