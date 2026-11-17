local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")

local AIEngine = require(ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("Packages"):WaitForChild("AIEngine"))
local Agents = AIEngine.Package:WaitForChild("Agents")
local Tags = AIEngine.Tags

local Factions = require(Agents:WaitForChild("Factions"))
local Health = require(Agents:WaitForChild("Health"))
local SpatialHash = require(AIEngine.Package:WaitForChild("Movement"):WaitForChild("SpatialHash"))

local BehaviorModule = {}

local function GetEntityPosition(entity: Instance): Vector3?
	if entity:IsA("Model") then
		return entity.PrimaryPart and entity.PrimaryPart.Position
	elseif entity:IsA("BasePart") then
		return entity.Position
	end
	return nil
end

local RandomSeed = Random.new()

function BehaviorModule:ComprehendTarget(NPC:Model,Target:Model,Data:{})
	if NPC and Target and Data then
		local Flags = Data.ComprehensionFlags
		local Level = Data.ComprehensionLevel

		local MaxLevel = 100
		local BasePoint = 2 + Flags.Sensitivity

		if Flags.Moving then
			BasePoint += 2
		end 

		if Flags and Level then
			Level += BasePoint
			Level = math.clamp(Level,0,MaxLevel)
		end

		return Level
	else
		return nil
	end
end

function BehaviorModule:AlertRegion(NPC:Instance, Enemy:Instance, Radius:number, Ignores:{}, TagName:string?)
	debug.setmemorycategory("SwarmMemory1")
	local NPCPos = GetEntityPosition(NPC)
	if NPCPos and Radius and AIEngine.FindAgentsFolder() then
		if not Ignores then
			Ignores = {}
		end
		
		local tag = TagName or Tags.Agent
		local Targets = {}
		
		-- Use SpatialHash instead of full O(n) iteration
		local ActiveEntities = SpatialHash:QueryRadius(NPCPos, Radius)
		
		for _,Target:Instance in ipairs(ActiveEntities) do
			if not Target:HasTag(tag) then
				continue
			end

			local Continue = true
			
			if Target == NPC then
				continue
			end
			
			for i,v in ipairs(Ignores) do
				if Target:HasTag(v) then
					Continue = false
					break
				end
			end
			
			if Continue then
				local TargetPos = GetEntityPosition(Target)
				if TargetPos then
					-- Faction Hostility Check
					if not Factions:IsHostile(NPC, Target) then
						continue
					end

					table.insert(Targets,Target)
				end
			else
				continue
			end
		end
		
		return Targets
	end
end

function BehaviorModule:GenerateSerial()
	local NewSerial = tostring(RandomSeed:NextInteger(0, 9) .. RandomSeed:NextInteger(0, 9) .. RandomSeed:NextInteger(0, 9) .. RandomSeed:NextInteger(0, 9) .. RandomSeed:NextInteger(0, 9))

	if AIEngine.GetAgentsFolder():FindFirstChild(NewSerial) then
		repeat task.wait(1)
			NewSerial = tostring(RandomSeed:NextInteger(0, 9) .. RandomSeed:NextInteger(0, 9) .. RandomSeed:NextInteger(0, 9) .. RandomSeed:NextInteger(0, 9) .. RandomSeed:NextInteger(0, 9))
		until not AIEngine.GetAgentsFolder():FindFirstChild(NewSerial)
	end

	RandomSeed = Random.new()
	return NewSerial
end

-- maxCandidates: optional cap on how many hostiles to return after sorting (default 3). Omit or pass nil for default.
function BehaviorModule:ReturnTargetsInRange(NPC:Instance, Range:number, Ignores:{}, TargetTags:{}, maxCandidates: number?)
	if NPC and Range and TargetTags then
		local Scored: { { any } } = {}
		local Final = {}

		local NPCPos = GetEntityPosition(NPC)
		if not NPCPos then return {} end

		local cap = maxCandidates or 3
		if cap < 1 then
			cap = 1
		end

		local ActiveEntities = SpatialHash:QueryRadius(NPCPos, Range)

		for _, Item in ipairs(ActiveEntities) do
			local hasTag = false
			for _, tag in ipairs(TargetTags) do
				if Item:HasTag(tag) then
					hasTag = true
					break
				end
			end

			if not hasTag then continue end

			local Insert = true
			for _, Ignore in ipairs(Ignores) do
				if Item:HasTag(Ignore) then
					Insert = false
					break
				end
			end

			if Insert and Item:IsDescendantOf(workspace) and (Item:IsA("Model") or Item:IsA("BasePart")) then
				-- Faction Hostility Check
				if Factions:IsHostile(NPC, Item) then
					local TargetPos = GetEntityPosition(Item)
					if TargetPos then
						local Magnitude = (NPCPos - TargetPos).Magnitude
						local Relationship = Factions:GetEntityRelationship(NPC, Item)
						table.insert(Scored, { Item, Magnitude, Relationship })
					end
				end
			end
		end

		if #Scored > 0 then
			table.sort(Scored, function(a, b)
				-- Priority Score = Distance / Absolute Relationship
				local scoreA = a[2] / math.max(0.001, math.abs(a[3]))
				local scoreB = b[2] / math.max(0.001, math.abs(b[3]))

				return scoreA < scoreB
			end)

			for i, v in ipairs(Scored) do
				if i <= cap then
					table.insert(Final, v[1])
				end
			end

			return Final
		else
			return {}
		end
	end
	
	return {}
end

function BehaviorModule:ReturnNormalTable(SharedTable:SharedTable)
	local NormalTable = {}

	if SharedTable then
		for key, value in SharedTable do
			NormalTable[key] = value
		end
	end

	return NormalTable
end

function BehaviorModule:InLOS(Sender:Instance, StartPosition:Vector3, Target:Instance, Range:number)
	if Sender and StartPosition and Target and Target:GetAttribute("Class") then
		local TargetPos = GetEntityPosition(Target)
		if not TargetPos then return false end

		local Vector = (StartPosition - TargetPos)
		local Unit = Vector.Unit
		local Magnitude = Vector.Magnitude

		if not Range then
			Range = 500
		end

		if Magnitude > Range or Sender == Target or Target:HasTag(Tags.Stasis) then -- Guardian Clause
			return false
		end

		local Params = RaycastParams.new()
		Params.FilterType = Enum.RaycastFilterType.Exclude

		local Ignores = {Sender,workspace:FindFirstChild("InvisibleWalls")}

		if workspace:FindFirstChild("InvisibleWalls") then
			table.insert(Ignores,workspace.InvisibleWalls)
		end

		if Target:HasTag(Tags.Agent) and AIEngine.FindAgentsFolder() then
			for _,v in ipairs(AIEngine.GetAgentsFolder():GetChildren()) do
				if v ~= Sender and v ~= Target then
					table.insert(Ignores,v)
				end
			end
		else
			if AIEngine.FindAgentsFolder() then
				table.insert(Ignores,AIEngine.GetAgentsFolder())
			end
		end

		for _, Player:Player in ipairs(Players:GetPlayers()) do
			if Player.Character and Player.Character ~= Target then
				table.insert(Ignores,Player.Character)
			end
		end

		for _, DebugPart:PVInstance in ipairs(CollectionService:GetTagged(Tags.DebugIgnore)) do
			if DebugPart:IsA("BasePart") then
				table.insert(Ignores,DebugPart)
			end
		end

		Params:AddToFilter(Ignores)

		local Raycast = workspace:Raycast(StartPosition,Unit*-Range,Params)
		
		if Raycast and Raycast.Instance then
			if Raycast.Instance:IsDescendantOf(Target) then
				return true
			else
				return false
			end
		else
			return false
		end
	else
		return false
	end
end

function BehaviorModule:IsInFOV(Sender:Instance, FOV:number, Target:Instance, Debug:boolean)
	if Sender and FOV and Target then
		local SenderPos = GetEntityPosition(Sender)
		local TargetPos = GetEntityPosition(Target)

		if not SenderPos or not TargetPos or typeof(FOV) ~= "number" then
			return false
		end
		
		-- LookVector requires a CFrame, which we can get from Model:GetPivot() or Part.CFrame
		local SenderCF = if Sender:IsA("Model") then Sender:GetPivot() else (Sender:IsA("BasePart") and Sender.CFrame)
		if not SenderCF then return false end

		if FOV >= 360 then
			return true
		end

		local Unit = (TargetPos - SenderPos).Unit
		local LookVector = SenderCF.LookVector
		local DotProduct = Unit:Dot(LookVector)

		if DotProduct then
			-- Calculate the cosine of half the FOV angle
			local CosHalfFOV = math.cos(math.rad(FOV) / 2)

			-- Debugging: Visualize the FOV
			if Debug then
				local inFOV = DotProduct >= CosHalfFOV
				BehaviorModule:DebugFOV(Sender, FOV, inFOV)
			end

			-- Check if the dot product falls within the FOV
			return DotProduct >= CosHalfFOV
		else
			return false
		end
	else
		return false
	end
end

function BehaviorModule:DebugFOV(SenderRoot, FOV, inFOV)
	-- Create or get existing FOV parts
	if not SenderRoot:FindFirstChild("FOVPartLeft") then
		local PartLeft = Instance.new("Part")
		PartLeft.Name = "FOVPartLeft"
		PartLeft.Size = Vector3.new(0.1, 0.1, FOV * 1.5)
		PartLeft.Anchored = true
		PartLeft.CanCollide = false
		PartLeft.Material = Enum.Material.Neon
		PartLeft.Parent = SenderRoot
	end

	if not SenderRoot:FindFirstChild("FOVPartRight") then
		local PartRight = Instance.new("Part")
		PartRight.Name = "FOVPartRight"
		PartRight.Size = Vector3.new(0.1, 0.1, FOV * 1.5)
		PartRight.Anchored = true
		PartRight.CanCollide = false
		PartRight.Material = Enum.Material.Neon
		PartRight.Parent = SenderRoot
	end

	local PartLeft = SenderRoot:FindFirstChild("FOVPartLeft")
	local PartRight = SenderRoot:FindFirstChild("FOVPartRight")

	-- Set color based on whether the target is in FOV
	local color = inFOV and BrickColor.new("Bright green") or BrickColor.new("Bright red")
	PartLeft.BrickColor = color
	PartRight.BrickColor = color

	-- Calculate the angle for the parts
	local HalfFOV = math.rad(FOV) / 2
	local LeftAngle = CFrame.Angles(0, -HalfFOV, 0)
	local RightAngle = CFrame.Angles(0, HalfFOV, 0)

	-- Position and orient the parts
	local distance = FOV * 1.5 / 2
	local SenderCF = if SenderRoot:IsA("Model") then SenderRoot:GetPivot() else SenderRoot.CFrame
	PartLeft.CFrame = SenderCF * LeftAngle * CFrame.new(0, 0, -distance)
	PartRight.CFrame = SenderCF * RightAngle * CFrame.new(0, 0, -distance)
end

function BehaviorModule:DealDamage(attacker: Instance, target: Model, amount: number)
	if not target then return end
	Health:ApplyDamage(target, amount, attacker)
end

return BehaviorModule
