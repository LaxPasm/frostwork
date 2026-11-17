--!strict
--[[
	AnimationIds - which animation a client rig plays for each state (Idle, Walk, Run). Required inside
	every render worker Actor.

	A rig that carries the standard Animate script uses ITS ids (the StringValues idle / walk / run,
	each holding Animation children), so a rig built with a custom pack, or dressed by a mount hook
	that writes a friend's pack into Animate, keeps it. Anything still missing comes from
	AIEngineConfig.RenderAnimations[<Humanoid.RigType name>] (R15 or R6). 3.5 had one empty list here
	and R15 ids for R6 rigs, so no rig ever animated.
]]

local AnimationIds = {}

-- Animate StringValue name -> state name.
local FROM_ANIMATE: { [string]: string } = { idle = "Idle", walk = "Walk", run = "Run" }

-- The value's main animation: the highest Weight (Animate's idle holds Animation1 at 9 and the rare
-- look-around Animation2 at 1), then the first name. Child order is not kept by replication, so 3.5's
-- "first child" was a coin toss on clients.
local function mainAnimationId(value: Instance): string?
	local bestId, bestWeight, bestName = nil, -math.huge, ""
	for _, child in ipairs(value:GetChildren()) do
		if child:IsA("Animation") and child.AnimationId ~= "" then
			local w = child:FindFirstChild("Weight")
			local weight = if w and w:IsA("NumberValue") then w.Value else 1
			if weight > bestWeight or (weight == bestWeight and child.Name < bestName) then
				bestId, bestWeight, bestName = child.AnimationId, weight, child.Name
			end
		end
	end
	return bestId
end

-- The ids in a standard Animate script (missing states are left out).
function AnimationIds.FromAnimate(animate: Instance?): { [string]: string }
	local ids = {}
	if animate then
		for valueName, state in pairs(FROM_ANIMATE) do
			local value = animate:FindFirstChild(valueName)
			local id = value and mainAnimationId(value)
			if id then
				ids[state] = id
			end
		end
	end
	return ids
end

-- AIEngineConfig is a ProxyTable: a table value comes back as a proxy that pairs sees as empty, so read
-- its raw table (4.0 M5: before this, a rig with no Animate script got no animations at all).
local function raw(value: any): any
	if type(value) == "table" and value.RawData then
		return value.RawData
	end
	return value
end

-- State name -> animation id for this rig: its Animate script first, then config by rig type.
function AnimationIds.ForRig(humanoid: Humanoid, animate: Instance?, config: any): { [string]: string }
	local ids = AnimationIds.FromAnimate(animate)
	local sets = raw(config:Get("RenderAnimations"))
	local set = if type(sets) == "table" then raw(sets[humanoid.RigType.Name]) else nil
	if type(set) == "table" then
		for state, id in pairs(set) do
			if ids[state] == nil and type(id) == "string" and id ~= "" then
				ids[state] = id
			end
		end
	end
	return ids
end

return AnimationIds
