--[[
	Shared helpers for combat traits: positions, pending-action schema, replicated FX tokens.
]]

local CombatRuntime = {}

function CombatRuntime.GetWorldPosition(entity: Instance): Vector3
	if not entity or not entity.Parent then
		return Vector3.zero
	end
	local ok, pos = pcall(function()
		if entity:IsA("Model") then
			return entity:GetPivot().Position
		elseif entity:IsA("BasePart") then
			return entity.Position
		end
		return Vector3.zero
	end)
	if ok and typeof(pos) == "Vector3" then
		return pos
	end
	return Vector3.zero
end

-- Health for any targetable entity. NPC ghosts carry a "Health" attribute;
-- player characters carry a Humanoid. Returns nil when the entity has neither
-- (e.g. a Targetable structure with no health concept).
-- Parallel-safe: read-only instance access.
function CombatRuntime.GetTargetHealth(target: Instance?): number?
	if not target then
		return nil
	end
	local health = target:GetAttribute("Health")
	if typeof(health) == "number" then
		return health
	end
	local humanoid = target:FindFirstChildOfClass("Humanoid")
	if humanoid then
		return humanoid.Health
	end
	return nil
end

-- Single source of truth for "is this target still fightable". Treats unknown
-- health (no attribute, no Humanoid) as alive so health-less Targetable
-- entities aren't insta-dropped. ALWAYS use this instead of inlining
-- `(GetAttribute("Health") or 0) <= 0` — that idiom counts player characters
-- (Humanoid health, no attribute) as dead and causes acquire/disengage flapping.
function CombatRuntime.IsTargetAlive(target: Instance?): boolean
	if not target or not target.Parent then
		return false
	end
	local health = CombatRuntime.GetTargetHealth(target)
	if health ~= nil then
		return health > 0
	end
	return true
end

function CombatRuntime.StopPathIfMoving(pathFollower: any)
	if pathFollower and pathFollower.IsMoving then
		pathFollower:Stop()
	end
end

function CombatRuntime.FaceCombatTarget(npc: Instance, combatTarget: Instance)
	local myPos = CombatRuntime.GetWorldPosition(npc)
	local tPos = CombatRuntime.GetWorldPosition(combatTarget)
	local dir = Vector3.new(tPos.X - myPos.X, 0, tPos.Z - myPos.Z)
	if dir.Magnitude <= 0.01 then
		return
	end
	local faceCF = CFrame.lookAt(myPos, myPos + dir)
	if npc:IsA("BasePart") then
		npc.CFrame = faceCF
	elseif npc:IsA("Model") then
		npc:PivotTo(faceCF)
	end
end

function CombatRuntime.EmitCombatCue(attacker: Instance, actionType: string, targetUUID: string?, variant: string?)
	if not attacker or not attacker.Parent then
		return
	end
	local nextToken = (attacker:GetAttribute("CombatActionToken") :: number?) or 0
	nextToken += 1
	attacker:SetAttribute("CombatActionType", actionType)
	if targetUUID then
		attacker:SetAttribute("CombatActionTargetUUID", targetUUID)
	else
		attacker:SetAttribute("CombatActionTargetUUID", nil)
	end
	attacker:SetAttribute("CombatActionTimestamp", os.clock())
	if variant and variant ~= "" then
		attacker:SetAttribute("CombatActionVariant", variant)
	else
		attacker:SetAttribute("CombatActionVariant", nil)
	end
	attacker:SetAttribute("CombatActionToken", nextToken)
end

return CombatRuntime
