--[[
	Server-authoritative ranged hitscan (no projectiles): async queues when in range; sync validates LOS and applies damage.
]]

local CollectionService = game:GetService("CollectionService")

local AIEngine = require(game:GetService("ReplicatedStorage"):WaitForChild("Frostwork Storage"):WaitForChild("Packages"):WaitForChild("AIEngine"))
local Modules = AIEngine.Package:WaitForChild("Agents")
local CombatRuntime = require(script.Parent.Parent:WaitForChild("CombatRuntime"))
local CombatLOS = require(script.Parent.Parent:WaitForChild("CombatLOS"))
local CombatConfig = require(script.Parent.Parent:WaitForChild("CombatConfig"))
local TargetPolicy = require(script.Parent.Parent:WaitForChild("TargetPolicy"))

local Health
local RangedTrait = {}

-- Trait-specific target acquisition + per-shot re-pick (the resolver calls this before
-- TargetPolicy.Select). Opt-in via cfg.targetPolicy == "Random": an archer picks a RANDOM enemy
-- within attackRange so a row of archers spreads its fire instead of every bow loosing at the same
-- nearest target. `currentTarget` is supplied only on a per-shot re-pick (cfg.retargetEachShot) and
-- is weighted higher (cfg.retargetStickiness) so fire mostly stays put but occasionally shifts.
-- Returns nil to defer to TargetPolicy when this class isn't using the Random policy.
--
-- NO RAYCASTS HERE: this runs on the parallel worker thread, where RaycastParams /
-- FilterDescendantsInstances cannot be modified — so line of sight is NOT a selection criterion.
-- LOS is enforced at fire time in ResolvePending (on the synchronized thread): a shot with no
-- clear line becomes a RangedMiss, so damage never passes through walls. If the random pick is
-- behind cover the unit just spends that shot and the next per-shot re-pick rolls toward a clear
-- target. Parallel-safe: read-only positions + per-actor math.random only.
function RangedTrait.PickTarget(npc: Instance, candidates: { Instance }, cfg: any, currentTarget: Instance?): Instance?
	if cfg.targetPolicy ~= "Random" then
		return nil
	end
	if not candidates or #candidates == 0 then
		return nil
	end

	local origin = CombatRuntime.GetWorldPosition(npc)
	local inRange: { Instance } = {}
	for _, inst in ipairs(candidates) do
		if inst and inst.Parent and (origin - CombatRuntime.GetWorldPosition(inst)).Magnitude <= cfg.attackRange then
			table.insert(inRange, inst)
		end
	end

	-- Prefer enemies in shooting range; while still closing (none in range yet) fall back to all
	-- candidates so the approach still fans out across the line. The weighted draw keeps fire on
	-- currentTarget most of the time when it's supplied (per-shot re-pick).
	local pool = if #inRange > 0 then inRange else candidates
	return TargetPolicy.PickWeighted(pool, currentTarget, cfg.retargetStickiness or 2)
end

function RangedTrait.EvaluateInCombat(currentValue: any, npc: Instance, combatTargetUUID: string, cfg: any)
	local combatTarget = CollectionService:GetTagged(combatTargetUUID)[1]
	-- IsTargetAlive handles player characters (Humanoid health, no Health attribute).
	-- The old `(GetAttribute("Health") or 0) <= 0` idiom counted players as dead, so
	-- rangers never queued a shot against a player target.
	if not CombatRuntime.IsTargetAlive(combatTarget) then
		return
	end

	local myPos = CombatRuntime.GetWorldPosition(npc)
	local targetPos = CombatRuntime.GetWorldPosition(combatTarget)
	local dist = (myPos - targetPos).Magnitude

	if time() - (currentValue.Timers.CombatTimer or 0) > cfg.cooldown then
		if dist <= cfg.attackRange then
			if not currentValue.Targetting then
				currentValue.Targetting = {}
			end
			currentValue.Targetting.PendingCombatAction = {
				Kind = "Ranged",
				-- A per-agent Damage attribute (set by the game at spawn) wins; cfg.damage is the fallback.
				BaseDamage = (npc:GetAttribute("Damage") :: number?) or cfg.damage,
				TargetUUID = combatTargetUUID,
			}
			currentValue.Timers.CombatTimer = time()
		end
	end
end

function RangedTrait.ResolvePending(
	npc: Instance,
	npcData: any,
	dataKey: string,
	dataTable: SharedTable,
	className: string,
	opts: { applyDamageMultiplier: ((npc: Instance, damage: number) -> number)? }?
)
	local targeting = npcData.Targetting
	local pending = targeting and targeting.PendingCombatAction
	if not pending or pending.Kind ~= "Ranged" then
		return
	end

	local combatTargetUUID = npc:GetAttribute("CombatTargetUUID")
	if not combatTargetUUID or combatTargetUUID ~= pending.TargetUUID then
		SharedTable.update(dataTable, dataKey, function(CurrentValue: any)
			if CurrentValue.Targetting then
				CurrentValue.Targetting.PendingCombatAction = nil
			end
			return CurrentValue
		end)
		return
	end

	local target = CollectionService:GetTagged(combatTargetUUID)[1]
	if not target then
		SharedTable.update(dataTable, dataKey, function(CurrentValue: any)
			if CurrentValue.Targetting then
				CurrentValue.Targetting.PendingCombatAction = nil
			end
			return CurrentValue
		end)
		return
	end

	local cfg = CombatConfig.GetCombat(className)
	if not cfg then
		SharedTable.update(dataTable, dataKey, function(CurrentValue: any)
			if CurrentValue.Targetting then
				CurrentValue.Targetting.PendingCombatAction = nil
			end
			return CurrentValue
		end)
		return
	end

	local origin = CombatRuntime.GetWorldPosition(npc)
	if not CombatLOS.HasLineOfSight(npc, origin, target, cfg.attackRange) then
		-- LOS failed: consume action without damage (cooldown already spent)
		CombatRuntime.EmitCombatCue(npc, "RangedMiss", combatTargetUUID, cfg.variant)
		SharedTable.update(dataTable, dataKey, function(CurrentValue: any)
			if CurrentValue.Targetting then
				CurrentValue.Targetting.PendingCombatAction = nil
			end
			return CurrentValue
		end)
		return
	end

	local damage: number = pending.BaseDamage
	if opts and opts.applyDamageMultiplier then
		damage = opts.applyDamageMultiplier(npc, damage)
	end

	if not Health then
		Health = require(Modules:WaitForChild("Health"))
	end
	Health:ApplyDamage(target, damage, npc)

	-- Snap to face the target on the shot. Runs on the sync thread (PivotTo is
	-- main-thread safe); while standing in the shoot band the pathfollower isn't
	-- driving orientation, so the facing holds until the unit next moves.
	CombatRuntime.FaceCombatTarget(npc, target)

	CombatRuntime.EmitCombatCue(npc, "Ranged", combatTargetUUID, cfg.variant)

	SharedTable.update(dataTable, dataKey, function(CurrentValue: any)
		if CurrentValue.Targetting then
			CurrentValue.Targetting.PendingCombatAction = nil
			CurrentValue.Targetting.PendingDamage = nil
		end
		return CurrentValue
	end)
end

-- Kiting with a limited flee budget. A unit may retreat up to cfg.maxFleeDistance
-- studs in a single episode; once that's spent, fleeing locks for cfg.fleeCooldown
-- seconds and the unit stands its ground (shoots point-blank if it must). The
-- budget/cooldown live in currentValue.Flee (SharedTable-safe: numbers + Vector3),
-- mutated here on the parallel worker the same way Targetting/Combat are.
function RangedTrait.ComputeGoalPosition(
	npcPos: Vector3,
	targetPos: Vector3,
	cfg: any,
	_npcUUID: string?,
	_npc: Instance?,
	currentValue: any?
): Vector3?
	local preferred = cfg.preferredRange or (cfg.attackRange * 0.7)
	local fleeRange = cfg.fleeRange or preferred
	local maxFlee = cfg.maxFleeDistance or 30
	local fleeCooldown = cfg.fleeCooldown or 4
	local now = time()

	local offset = npcPos - targetPos
	local dist = offset.Magnitude
	local dir = if dist < 1 then Vector3.new(1, 0, 0) else offset.Unit

	-- Out of shooting range: close in to standoff. This is an approach, not a
	-- flee, so it never spends budget — and it ends any in-progress flee episode.
	if dist > cfg.attackRange then
		if currentValue and currentValue.Flee then
			currentValue.Flee.Active = false
		end
		return targetPos + dir * preferred
	end

	-- Within shooting range. currentValue is always supplied by the resolver, but
	-- guard anyway so a missing table degrades to "hold and shoot".
	if not currentValue then
		return if dist < fleeRange then targetPos + dir * preferred else nil
	end

	local flee = currentValue.Flee
	if not flee then
		flee = { CooldownUntil = 0, Active = false }
		currentValue.Flee = flee
	end

	local enemyClose = dist < fleeRange
	local onCooldown = now < (flee.CooldownUntil or 0)

	if enemyClose and not onCooldown then
		-- Begin a fresh episode the first tick we start backing up.
		if not flee.Active then
			flee.Active = true
			flee.AnchorPos = npcPos
		end
		local fledSoFar = if flee.AnchorPos then (npcPos - flee.AnchorPos).Magnitude else 0
		if fledSoFar >= maxFlee then
			-- Budget spent: lock fleeing and stand ground for the cooldown.
			flee.Active = false
			flee.CooldownUntil = now + fleeCooldown
			return nil
		end
		return targetPos + dir * preferred
	end

	-- Enemy is at a comfortable distance again — reset the episode so the next
	-- close-in gets a full budget (cooldown, if any, still counts down).
	if not enemyClose then
		flee.Active = false
	end

	-- In the shoot band, or fleeing is on cooldown: hold position and fire.
	return nil
end

return RangedTrait
