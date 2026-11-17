--[[
	Server-authoritative melee: async queues PendingCombatAction, sync resolves damage + combat cue attributes.
]]

local CollectionService = game:GetService("CollectionService")

local AIEngine = require(game:GetService("ReplicatedStorage"):WaitForChild("Frostwork Storage"):WaitForChild("Packages"):WaitForChild("AIEngine"))
local Modules = AIEngine.Package:WaitForChild("Agents")
local CombatRuntime = require(script.Parent.Parent:WaitForChild("CombatRuntime", 10) or error("[MeleeTrait] CombatRuntime not found"))
local CombatConfig = require(script.Parent.Parent:WaitForChild("CombatConfig", 10) or error("[MeleeTrait] CombatConfig not found"))
local TargetPolicy = require(script.Parent.Parent:WaitForChild("TargetPolicy", 10) or error("[MeleeTrait] TargetPolicy not found"))
local CombatLOS = require(script.Parent.Parent:WaitForChild("CombatLOS", 10) or error("[MeleeTrait] CombatLOS not found"))

-- Below this attacker→target distance we skip the fire-time obstruction check: at point-blank the
-- units are effectively touching (and, being anchored kinematic ghosts, may overlap in a blob), so a
-- torso-to-torso ray can degenerate to ~zero length and report a false block. No wall fits in that
-- gap anyway. Above it, the LOS check stops melee from connecting through walls (parity with ranged).
local MELEE_LOS_MIN_DISTANCE = 2

local Health

local MeleeTrait = {}

-- Trait-specific target acquisition + per-attack re-pick (the resolver calls this before
-- TargetPolicy.Select). Opt-in via cfg.targetPolicy == "Random". Acquisition (no currentTarget):
-- random within the targetRandomRange "near" band so a melee push fans into a blob instead of a
-- dogpile on the closest enemy. Per-attack re-pick (currentTarget supplied, gated on cooldown by
-- the resolver): random among enemies actually in reach right now, weighted toward the current one
-- (cfg.retargetStickiness) so swings spread across the scrum without twitchy target flicker. No
-- LOS needed for melee. Returns nil to defer to TargetPolicy for non-Random classes.
-- Parallel-safe: read-only positions + per-actor math.random.
function MeleeTrait.PickTarget(npc: Instance, candidates: { Instance }, cfg: any, currentTarget: Instance?): Instance?
	if cfg.targetPolicy ~= "Random" then
		return nil
	end
	if not candidates or #candidates == 0 then
		return nil
	end

	if currentTarget then
		local origin = CombatRuntime.GetWorldPosition(npc)
		local reach: { Instance } = {}
		for _, inst in ipairs(candidates) do
			if inst and inst.Parent and (origin - CombatRuntime.GetWorldPosition(inst)).Magnitude < cfg.attackRange then
				table.insert(reach, inst)
			end
		end
		if #reach > 0 then
			return TargetPolicy.PickWeighted(reach, currentTarget, cfg.retargetStickiness or 2)
		end
		-- Nobody in melee reach (current target stepped out): fall through to the near-band
		-- acquisition pick so the unit re-closes on a fresh nearby enemy.
	end

	return TargetPolicy.Select(npc, candidates, "Random", cfg)
end

--[[
	Yaw the NPC toward its combat target (horizontal only). Safe to call every frame while moving:
	uses current world position so path tweens stay correct on XZ.
	Requires CombatTargetUUID; no-op if target missing or dead.
]]
function MeleeTrait.ApplyFacingTowardCombatTarget(npc: Instance)
	local combatTargetUUID = npc:GetAttribute("CombatTargetUUID") :: string?
	if not combatTargetUUID or combatTargetUUID == "" then
		return
	end
	local combatTarget = CollectionService:GetTagged(combatTargetUUID)[1]
	if not CombatRuntime.IsTargetAlive(combatTarget) then
		return
	end
	CombatRuntime.FaceCombatTarget(npc, combatTarget)
end

function MeleeTrait.EvaluateInCombat(currentValue: any, npc: Instance, combatTargetUUID: string, cfg: any)
	local combatTarget = CollectionService:GetTagged(combatTargetUUID)[1]
	-- IsTargetAlive handles player characters (Humanoid health, no Health attribute).
	if not CombatRuntime.IsTargetAlive(combatTarget) then
		return
	end

	local myPos = CombatRuntime.GetWorldPosition(npc)
	local targetPos = CombatRuntime.GetWorldPosition(combatTarget)
	local dist = (myPos - targetPos).Magnitude

	if not currentValue.Targetting then
		currentValue.Targetting = {}
	end
	if dist < cfg.attackRange then
		currentValue.Targetting.InMeleeRange = true
	else
		currentValue.Targetting.InMeleeRange = nil
	end

	if not currentValue.Timers then
		currentValue.Timers = {}
	end
	if time() - (currentValue.Timers.CombatTimer or 0) > cfg.cooldown then
		if dist < cfg.attackRange then
			currentValue.Targetting.PendingCombatAction = {
				Kind = "Melee",
				-- A per-agent Damage attribute (set by the game at spawn) wins; cfg.damage is the fallback.
				BaseDamage = (npc:GetAttribute("Damage") :: number?) or cfg.damage,
				TargetUUID = combatTargetUUID,
			}
			currentValue.Timers.CombatTimer = time()
		end
	end
end

function MeleeTrait.ResolvePending(
	npc: Instance,
	npcData: any,
	dataKey: string,
	dataTable: SharedTable,
	className: string,
	opts: { applyDamageMultiplier: ((npc: Instance, damage: number) -> number)? }?
)
	local targeting = npcData.Targetting
	local pending = targeting and targeting.PendingCombatAction
	if not pending or pending.Kind ~= "Melee" then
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

	local cfg = CombatConfig.GetScaledCombatConfig(className, npc:GetAttribute("RigScale") :: number?)
	if cfg then
		local myPos = CombatRuntime.GetWorldPosition(npc)
		local targetPos = CombatRuntime.GetWorldPosition(target)
		local dist = (myPos - targetPos).Magnitude
		-- Out of reach (target moved since the swing was queued): drop the hit.
		if dist >= cfg.attackRange then
			SharedTable.update(dataTable, dataKey, function(CurrentValue: any)
				if CurrentValue.Targetting then
					CurrentValue.Targetting.PendingCombatAction = nil
				end
				return CurrentValue
			end)
			return
		end
		-- Obstruction check (parity with ranged): no swinging through walls. Runs on the
		-- synchronized thread, so the raycast here is safe (unlike target selection, which is
		-- parallel). CombatLOS ignores AI/player bodies, so a packed blob still connects — only
		-- real world geometry blocks. A blocked swing is consumed as a MeleeMiss. Skipped at
		-- point-blank (see MELEE_LOS_MIN_DISTANCE) to avoid degenerate-ray false blocks.
		if dist > MELEE_LOS_MIN_DISTANCE and not CombatLOS.HasLineOfSight(npc, myPos, target, cfg.attackRange) then
			CombatRuntime.EmitCombatCue(npc, "MeleeMiss", combatTargetUUID, cfg.variant)
			SharedTable.update(dataTable, dataKey, function(CurrentValue: any)
				if CurrentValue.Targetting then
					CurrentValue.Targetting.PendingCombatAction = nil
				end
				return CurrentValue
			end)
			return
		end
	end

	local damage: number = pending.BaseDamage
	if opts and opts.applyDamageMultiplier then
		damage = opts.applyDamageMultiplier(npc, damage)
	end

	if not Health then
		Health = require(Modules:WaitForChild("Health", 10) or error("[MeleeTrait] Health not found"))
	end
	Health:ApplyDamage(target, damage, npc)

	local variant = cfg and cfg.variant
	CombatRuntime.EmitCombatCue(npc, "Melee", combatTargetUUID, variant)

	SharedTable.update(dataTable, dataKey, function(CurrentValue: any)
		if CurrentValue.Targetting then
			CurrentValue.Targetting.PendingCombatAction = nil
			CurrentValue.Targetting.PendingDamage = nil
		end
		return CurrentValue
	end)
end

function MeleeTrait.ComputeGoalPosition(
	npcPos: Vector3,
	targetPos: Vector3,
	cfg: any,
	_npcUUID: string?,
	_npc: Instance?,
	_currentValue: any?
): Vector3?
	local dist = (npcPos - targetPos).Magnitude

	if dist < cfg.attackRange then
		-- In melee range: no path goal override; clear GoalPosition via nil.
		return nil
	end

	return targetPos
end

return MeleeTrait
