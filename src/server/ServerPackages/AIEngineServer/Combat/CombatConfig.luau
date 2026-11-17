--[[
	Data-first tuning for the combat traits. Part of the optional combat module (AIEngineConfig.CombatEnabled,
	4.1.0). Keys are agent Types (the agent's Type attribute); HybridRig looks rows up by Type.

	Stud distances (attackRange, detectionRange, etc.) are world-space studs and are not scaled by RigScale.
	GetScaledCombatConfig keeps the (className, rigScale) signature for call sites; rigScale is ignored for distances.
]]

export type CombatTraitConfig = {
	trait: string,
	damage: number,
	attackRange: number,
	cooldown: number,
	variant: string?,

	detectionRange: number,
	preferredRange: number?,
	minimumRange: number?,
	disengageRange: number?,

	targetPolicy: string?,
	targetCandidateLimit: number?,
	-- targetPolicy == "Random" only:
	targetRandomRange: number?, -- reach band (studs) to randomize within; defaults to attackRange
	retargetEachShot: boolean?, -- re-pick the target whenever the attack is off cooldown (per-shot spread)
	retargetStickiness: number?, -- weight favoring the current target on a re-pick (default 2; higher = stickier)
	-- NOTE: ranged line-of-sight is NOT a selection filter (raycasts are illegal on the parallel
	-- worker where targets are chosen). LOS is enforced at fire time in RangedTrait.ResolvePending —
	-- a blocked shot becomes a RangedMiss, so damage never passes through walls.
}

-- One row per agent Type that fights (the agent's Type attribute, which is its GameStorage.AIRigs folder).
-- The engine ships none: a game adds its own rows here. Examples of the two traits:
--   Guard = { trait = "Melee", damage = 14, attackRange = 8, cooldown = 1.0, variant = "Sword", detectionRange = 55 },
--   Archer = { trait = "Ranged", damage = 11, attackRange = 55, cooldown = 1.1, variant = "Arrow",
--   	detectionRange = 70, preferredRange = 38 },
-- Optional per row: targetPolicy ("Nearest" | "Random"), targetCandidateLimit, targetRandomRange, retargetEachShot,
-- retargetStickiness, minimumRange, disengageRange; Ranged also fleeRange, maxFleeDistance, fleeCooldown.
local CombatByClass: { [string]: CombatTraitConfig } = {}

local CombatConfig = {}

function CombatConfig.GetCombat(className: string): CombatTraitConfig?
	return CombatByClass[className]
end

function CombatConfig.GetScaledCombatConfig(className: string, _rigScale: number?): CombatTraitConfig?
	local base = CombatByClass[className]
	if not base then
		return nil
	end
	return table.clone(base) :: any
end

function CombatConfig.GetTraitModuleName(className: string): string?
	local cfg = CombatByClass[className]
	return cfg and cfg.trait
end

return CombatConfig
