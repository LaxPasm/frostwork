--!strict
--[[
	RigMount - builds the client rig for one agent ghost. Render workers call it inside their Actor.

	  RigMount.FindSource(ghost) -> Model?
	      GameStorage.AIRigs.<Type>.<ModelName>; a random model of the Type when ModelName is missing.
	  RigMount.Prepare(source, ghost, stagingFolder, maid) -> Model
	      A clone in AIEngineRigStaging: no collision, group AIVisual, no shadows, scripts disabled.
	      The worker then hands it to the main VM's mount hooks (dressing) and waits for them.
	  RigMount.Finish(rig, ghost) -> Mounted
	      After the hooks: scales the rig by the ghost's RigScale, picks and anchors its root, measures
	      how high the root stands above the feet, and loads its animations.

	PLACEMENT (server ghost -> client rig). The ghost's centre is HipHeight (attribute) above the
	agent's feet and faces the way it walks. The rig's root part (HumanoidRootPart, else PrimaryPart)
	goes FeetToRoot above those feet, with FeetToRoot measured on the rig as it is after dressing and
	scaling, so a rig stands on the ground whatever its pivot, its PrimaryPart or its dressed height.
	3.5 pivoted the rig to the ghost instead. The test rig's pivot is at its feet, so its feet sat at
	hip height and the whole rig floated 3 studs (the Head, its PrimaryPart, read 4.5 studs high).
	3.5 also anchored the PrimaryPart (that rig's Head), so every neck animation swung the body.

	MODES. A rig with a Humanoid and a root ("Root") has only its root anchored, the limbs hang on their
	Motor6Ds and animate, and the worker moves the root (one BulkMoveTo per worker). Anything else
	("Pivot") stays fully anchored and is moved with PivotTo.
]]

local AIEngine = require(script.Parent.Parent)
local AnimationIds = require(script.Parent:WaitForChild("AnimationIds", 10) or error("[RigMount] Rendering.AnimationIds not found"))

local Config = AIEngine.Config
local VISUAL_GROUP = AIEngine.CollisionGroups.Visual

-- States that loop (the default packs are authored looped; this makes sure a custom one is too).
local LOOPED: { [string]: boolean } = { Idle = true, Walk = true, Run = true }

export type Mounted = {
	Mode: "Root" | "Pivot",
	Root: BasePart?, -- the anchored part the worker moves ("Root" mode)
	FeetToRoot: number, -- studs from the feet up to the root's centre (scaled)
	PivotFromRoot: CFrame, -- rig pivot relative to the root frame ("Pivot" mode)
	Animator: Animator?,
	Tracks: { [string]: AnimationTrack },
}

local RigMount = {}

local function rigScaleOf(ghost: Instance): number
	local s = ghost:GetAttribute("RigScale")
	return if type(s) == "number" and s > 0 and s == s then s else 1
end

local function rootOf(rig: Model): BasePart?
	local hrp = rig:FindFirstChild("HumanoidRootPart")
	if hrp and hrp:IsA("BasePart") then
		return hrp
	end
	return rig.PrimaryPart
end

local function strip(part: BasePart)
	part.CanCollide = false
	part.CanTouch = false
	part.Massless = true
	part.CastShadow = false
	part.CollisionGroup = VISUAL_GROUP
end

function RigMount.FindSource(ghost: Instance): Model?
	local rigs = AIEngine.GetRigsFolder()
	local folder = rigs and rigs:FindFirstChild(tostring(ghost:GetAttribute("Type") or "Default"))
	if not folder then
		return nil
	end
	local modelName = ghost:GetAttribute("ModelName")
	local source: Instance? = nil
	if type(modelName) == "string" then
		source = folder:FindFirstChild(modelName)
	else
		local models = folder:GetChildren()
		if #models > 0 then
			source = models[math.random(1, #models)]
		end
	end
	return if source and source:IsA("Model") then source else nil
end

function RigMount.Prepare(source: Model, ghost: BasePart, stagingFolder: Instance, maid: any): Model
	local rig = source:Clone()
	for _, desc in ipairs(rig:GetDescendants()) do
		if desc:IsA("BasePart") then
			strip(desc)
			desc.Anchored = true -- until Finish picks the root
		elseif desc:IsA("BaseScript") then
			-- Kept (a mount hook may write a friend's animation pack into Animate) but never run.
			desc.Enabled = false
		end
	end
	-- Dressing and accessories add parts after the clone.
	maid:Track(rig.DescendantAdded:Connect(function(desc)
		if desc:IsA("BasePart") then
			strip(desc)
			desc.Anchored = rig:GetAttribute("AIRigRoot") == nil or desc.Name == rig:GetAttribute("AIRigRoot")
		elseif desc:IsA("BaseScript") then
			desc.Enabled = false
		end
	end))
	local humanoid = rig:FindFirstChildOfClass("Humanoid")
	if humanoid then
		humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
	end
	rig:SetAttribute("HybridNPC_UUID", ghost:GetAttribute("UUID"))
	rig:PivotTo(ghost.CFrame)
	rig.Parent = stagingFolder
	maid:Track(rig)
	return rig
end

-- Studs from the feet to the root's centre, for the rig as it is now (before scaling).
local function measureFeetToRoot(rig: Model, humanoid: Humanoid?, root: BasePart?): number
	if humanoid and root then
		if humanoid.RigType == Enum.HumanoidRigType.R15 then
			-- Roblox's own standing rule: HipHeight is the gap from the floor to the root's bottom.
			-- ApplyDescription keeps it current, so this holds for a dressed rig.
			return humanoid.HipHeight + root.Size.Y / 2
		end
		local leg = rig:FindFirstChild("Left Leg") or rig:FindFirstChild("Right Leg")
		if leg and leg:IsA("BasePart") then
			return root.Size.Y / 2 + leg.Size.Y
		end
	end
	-- The geometry, as the server measured the template for HipHeight.
	local rootY = if root then root.Position.Y else rig:GetBoundingBox().Position.Y
	local minY = math.huge
	for _, desc in ipairs(rig:GetDescendants()) do
		if desc:IsA("BasePart") then
			minY = math.min(minY, desc.Position.Y - desc.Size.Y / 2)
		end
	end
	return if minY == math.huge then 0 else math.max(0.1, rootY - minY)
end

function RigMount.Finish(rig: Model, ghost: BasePart): Mounted
	local humanoid = rig:FindFirstChildOfClass("Humanoid")
	local root = rootOf(rig)
	local scale = rigScaleOf(ghost)

	local feetToRoot = measureFeetToRoot(rig, humanoid, root)
	if scale ~= 1 then
		-- RigScale is relative to the template, like the server's bounds and HipHeight.
		rig:ScaleTo(rig:GetScale() * scale)
		feetToRoot *= scale
	end

	local mode: "Root" | "Pivot" = if humanoid and root then "Root" else "Pivot"
	if mode == "Root" and root then
		rig:SetAttribute("AIRigRoot", root.Name)
		for _, desc in ipairs(rig:GetDescendants()) do
			if desc:IsA("BasePart") then
				desc.Anchored = desc == root
			end
		end
	end

	local rootFrame = if root then root.CFrame else rig:GetBoundingBox()
	local mounted: Mounted = {
		Mode = mode,
		Root = if mode == "Root" then root else nil,
		FeetToRoot = feetToRoot,
		PivotFromRoot = rootFrame:ToObjectSpace(rig:GetPivot()),
		Animator = nil,
		Tracks = {},
	}

	if humanoid then
		local animator = humanoid:FindFirstChildOfClass("Animator")
		if not animator then
			animator = Instance.new("Animator")
			animator.Parent = humanoid
		end
		mounted.Animator = animator
		for state, id in pairs(AnimationIds.ForRig(humanoid, rig:FindFirstChild("Animate"), Config)) do
			local animation = Instance.new("Animation")
			animation.Name = state -- the track is named after it ("Idle" / "Walk" / "Run"), so tools can read the state
			animation.AnimationId = id
			local ok, track = pcall(function()
				return (animator :: Animator):LoadAnimation(animation)
			end)
			if ok and track then
				if LOOPED[state] then
					track.Looped = true
				end
				mounted.Tracks[state] = track
			end
		end
	end

	return mounted
end

-- Where the rig's root goes for a ghost at `ghostFrame`: FeetToRoot above the feet (the ghost's centre
-- is `hip` above them), facing the ghost's way.
function RigMount.RootFrame(ghostFrame: CFrame, hip: number, feetToRoot: number): CFrame
	return CFrame.new(ghostFrame.Position + Vector3.new(0, feetToRoot - hip, 0)) * ghostFrame.Rotation
end

return RigMount
