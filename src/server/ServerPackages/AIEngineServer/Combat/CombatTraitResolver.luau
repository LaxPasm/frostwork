--[[
	Central combat-trait dispatcher. Part of the optional combat module (AIEngineConfig.CombatEnabled, 4.1.0):
	HybridRig calls it from UpdateAsync / UpdateSync only when combat is on.
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

-- Combat transition debug: toggle live from the command bar with
--   workspace:SetAttribute("AI_Combat_Debug", true)
-- Logs ACQUIRE/DISENGAGE transitions only (not per-tick state), main thread only.
local function dbgCombat(npc: Instance, msg: string)
	if Workspace:GetAttribute("AI_Combat_Debug") == true then
		print(string.format("[CombatDBG] %s (%s) %s", npc.Name, tostring(npc:GetAttribute("Type")), msg))
	end
end

local AIEngine = require(ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("Packages"):WaitForChild("AIEngine"))
local Modules = AIEngine.Package:WaitForChild("Agents")

local AIEngineConfig = AIEngine.Config

local CombatConfig = require(script.Parent:WaitForChild("CombatConfig", 10) or error("[CombatTraitResolver] CombatConfig not found"))
local CombatRuntime = require(script.Parent:WaitForChild("CombatRuntime", 10) or error("[CombatTraitResolver] CombatRuntime not found"))
local BehaviorKit = require(script.Parent.Parent:WaitForChild("Behaviors"):WaitForChild("BehaviorKit", 10) or error("[CombatTraitResolver] Behaviors.BehaviorKit not found"))
local TargetPolicy = require(script.Parent:WaitForChild("TargetPolicy", 10) or error("[CombatTraitResolver] TargetPolicy not found"))
local Factions = require(Modules:WaitForChild("Factions", 10) or error("[CombatTraitResolver] Factions not found"))

local TraitsFolder = script.Parent:WaitForChild("Traits", 10) or error("[CombatTraitResolver] Combat/Traits not found")

export type ResolveOpts = {
	applyDamageMultiplier: ((npc: Instance, damage: number) -> number)?,
}

local CombatTraitResolver = {}
local LoadedTraits: { [string]: any } = {}

-- Pre-require every trait module on the main thread at load time.
-- require() is forbidden on the parallel worker thread (EvaluateAsync), so lazy
-- loading inside getTraitModule would crash the first time a new trait is needed.
for _, child in ipairs(TraitsFolder:GetChildren()) do
	if child:IsA("ModuleScript") then
		local name = child.Name:match("^(.+)Trait$")
		if name then
			local ok, result = pcall(require, child)
			if ok then
				LoadedTraits[name] = result
			else
				warn("[CombatTraitResolver] Failed to pre-require trait " .. child.Name .. ": " .. tostring(result))
			end
		end
	end
end

local function getTraitModule(traitName: string)
	return LoadedTraits[traitName]
end

local function resolveTarget(uuid: string): Instance?
	local tagged = CollectionService:GetTagged(uuid)
	return tagged[1]
end

-- Tag must uniquely identify the instance so CombatTargetUUID + GetTagged round-trips.
local function resolveCombatTargetId(target: Instance): string?
	local fromAttr = target:GetAttribute("UUID") :: string?
	if fromAttr and fromAttr ~= "" then
		return fromAttr
	end
	local fromShort = target:GetAttribute("_ShortUUID") :: string?
	if fromShort and fromShort ~= "" then
		return fromShort
	end
	for _, tag in CollectionService:GetTags(target) do
		if tag == "" then
			continue
		end
		local tagged = CollectionService:GetTagged(tag)
		if #tagged == 1 and tagged[1] == target then
			return tag
		end
	end
	return nil
end

-- Returns true iff a hostile was acquired and staged. scanRadius overrides
-- cfg.detectionRange (used by the stance gate to leash Defensive agents).
-- Candidates come from the "Targetable" tag, not "AI": agents, players, and any future
-- structure tagged Targetable + given a faction are all eligible without code changes.
local function _scanForTarget(npc: Instance, currentValue: any, cfg: any, scanRadius: number?): boolean
	local range = scanRadius or cfg.detectionRange
	local limit = cfg.targetCandidateLimit or 3
	local targets = BehaviorKit:ReturnTargetsInRange(npc, range, {}, { AIEngine.Tags.Targetable }, limit)
	
	if not targets or #targets == 0 then
		return false
	end

	local traitModule = getTraitModule(cfg.trait)
	local target: Instance? = nil
	if traitModule and traitModule.PickTarget then
		target = traitModule.PickTarget(npc, targets, cfg)
	end
	if not target then
		target = TargetPolicy.Select(npc, targets, cfg.targetPolicy, cfg)
	end

	if not target or not target.Parent then
		return false
	end

	if not Factions:IsHostile(npc, target) then
		return false
	end

	if not CombatRuntime.IsTargetAlive(target) then
		return false
	end

	local targetUUID = resolveCombatTargetId(target)
	if not targetUUID then
		return false
	end

	if not currentValue.Targetting then
		currentValue.Targetting = {}
	end
	currentValue.Targetting.PendingCombatTarget = targetUUID
	return true
end

-- Adaptive, coordinator-free scan scheduling. Instead of scanning every worker tick,
-- each targetless NPC scans on its own timer kept in cv.Combat (SharedTable-safe):
--   • Stance gates whether/how far it scans (Passive skips; Defensive is leashed).
--   • Empty scans back the timer off (Min → ×mult, capped at Max); a hit resets to Min.
--   • Per-NPC jitter spreads scans across frames so co-located agents don't all fire
--     on the same tick. This is the cheap replacement for a group-priority matchmaker:
--     idle/far agents poll slowly, agents near enemies poll fast — emergently.
local function maybeScanForTarget(npc: Instance, currentValue: any, cfg: any)
	local stance = npc:GetAttribute("Stance")
	if stance == "Passive" then
		return
	end

	local now = os.clock()
	local minI = AIEngineConfig:Get("CombatScanMinInterval") or 0.1
	local maxI = AIEngineConfig:Get("CombatScanMaxInterval") or 0.6

	local combat = currentValue.Combat
	
	if not combat then
		combat = { NextScanAt = now + math.random() * maxI, ScanBackoff = minI }
		currentValue.Combat = combat
		return
	end
	
	if combat.NextScanAt and now < combat.NextScanAt then
		return
	end

	local found = _scanForTarget(npc, currentValue, cfg, cfg.detectionRange)

	local mult = AIEngineConfig:Get("CombatScanBackoffMult") or 1.6
	local jitterMax = AIEngineConfig:Get("CombatScanJitter") or 0.05
	local backoff = if found then minI else math.min(maxI, (combat.ScanBackoff or minI) * mult)
	combat.ScanBackoff = backoff
	combat.NextScanAt = now + backoff + math.random() * jitterMax
end

-- EvaluateAsync runs under parallel Luau (worker Heartbeat); never call SetAttribute there.
-- Stage desired value; ResolveSync applies it on the main thread after task.synchronize().
local function stageCombatFaceTarget(currentValue: any, wantFace: boolean)
	if not currentValue.Targetting then
		currentValue.Targetting = {}
	end
	currentValue.Targetting.SyncCombatFaceTarget = wantFace
end

function CombatTraitResolver.EvaluateAsync(npc: Instance, currentValue: any, className: string)
	debug.profilebegin("CombatTraitResolver")
	
	if not CombatConfig.GetCombat(className) then
		stageCombatFaceTarget(currentValue, false)
		debug.profileend()
		return
	end

	local cfg = CombatConfig.GetScaledCombatConfig(className, npc:GetAttribute("RigScale") :: number?)
	if not cfg then
		stageCombatFaceTarget(currentValue, false)
		debug.profileend()
		return
	end

	local combatTargetUUID: string? = npc:GetAttribute("CombatTargetUUID")

	-- Host order change staged ShouldDisengage: skip combat AI this tick (goal already set by behavior).
	if currentValue.Targetting and currentValue.Targetting.ShouldDisengage == true then
		stageCombatFaceTarget(currentValue, false)
		debug.profileend()
		return
	end

	if not combatTargetUUID or combatTargetUUID == "" then
		stageCombatFaceTarget(currentValue, false)
		if currentValue.Targetting then
			currentValue.Targetting.InMeleeRange = nil
		end
		local suppressUntil = npc:GetAttribute("SuppressCombatScanUntil") :: number?
		if typeof(suppressUntil) == "number" and os.clock() < suppressUntil then
			debug.profileend()
			return
		end
		maybeScanForTarget(npc, currentValue, cfg)
		debug.profileend()
		return
	end

	local target = resolveTarget(combatTargetUUID)
	-- IsTargetAlive, NOT `(GetAttribute("Health") or 0) <= 0`: player characters
	-- have Humanoid health and no Health attribute — the old idiom counted them
	-- as dead, disengaging one tick after acquire (target/follow oscillation).
	if not CombatRuntime.IsTargetAlive(target) then
		stageCombatFaceTarget(currentValue, false)
		if not currentValue.Targetting then
			currentValue.Targetting = {}
		end
		currentValue.Targetting.InMeleeRange = nil
		currentValue.Targetting.ShouldDisengage = true
		currentValue.Targetting.DisengageReason = "TargetDeadOrGone"
		debug.profileend()
		return
	end

	local traitModule = getTraitModule(cfg.trait)
	if not traitModule then
		stageCombatFaceTarget(currentValue, false)
		debug.profileend()
		return
	end

	local npcUUID = npc:GetAttribute("UUID") :: string?

	-- Per-shot retargeting (opt-in: cfg.retargetEachShot + a trait PickTarget). When the attack
	-- is off cooldown AND the current target is within attack range (i.e. we're in firing/swinging
	-- posture, not still closing), re-pick a weighted-random valid target so repeated fire spreads
	-- across nearby enemies instead of emptying into the one acquired first. PickTarget weights the
	-- current target higher (cfg.retargetStickiness), so units mostly stay put but occasionally
	-- switch — the spread stays even without flicker. Gated on the shared cooldown timer so this is
	-- one candidate query per actual shot, not per tick. The new pick is staged as PendingCombatTarget
	-- (ResolveSync writes it to the CombatTargetUUID attribute) and redirects this tick's shot.
	if cfg.retargetEachShot and traitModule.PickTarget then
		local lastShot = (currentValue.Timers and currentValue.Timers.CombatTimer) or 0
		local curDist = (CombatRuntime.GetWorldPosition(npc) - CombatRuntime.GetWorldPosition(target)).Magnitude
		if curDist <= cfg.attackRange and (time() - lastShot) > cfg.cooldown then
			local pool = BehaviorKit:ReturnTargetsInRange(npc, cfg.attackRange, {}, { AIEngine.Tags.Targetable }, cfg.targetCandidateLimit or 3)
			if pool and #pool > 0 then
				local picked = traitModule.PickTarget(npc, pool, cfg, target)
				if picked and picked ~= target and picked.Parent
					and Factions:IsHostile(npc, picked)
					and CombatRuntime.IsTargetAlive(picked)
				then
					local pickedUUID = resolveCombatTargetId(picked)
					if pickedUUID then
						if not currentValue.Targetting then
							currentValue.Targetting = {}
						end
						currentValue.Targetting.PendingCombatTarget = pickedUUID
						combatTargetUUID = pickedUUID
						target = picked
					end
				end
			end
		end
	end

	traitModule.EvaluateInCombat(currentValue, npc, combatTargetUUID, cfg)

	if traitModule.ComputeGoalPosition then
		local npcPos = CombatRuntime.GetWorldPosition(npc)
		local targetPos = CombatRuntime.GetWorldPosition(target)
		local goalPos = traitModule.ComputeGoalPosition(npcPos, targetPos, cfg, npcUUID, npc, currentValue)
		if not currentValue.Targetting then
			currentValue.Targetting = {}
		end
		-- Single assignment: falsy goalPos clears stale GoalPosition from prior ticks.
		currentValue.Targetting.GoalPosition = goalPos
	end

	do
		local npcPos = CombatRuntime.GetWorldPosition(npc)
		local targetPos = CombatRuntime.GetWorldPosition(target)
		local dist = (npcPos - targetPos).Magnitude
		local maxRange = cfg.disengageRange or (cfg.detectionRange * 1.1)
		if dist > maxRange then
			if not currentValue.Targetting then
				currentValue.Targetting = {}
			end
			currentValue.Targetting.InMeleeRange = nil
			currentValue.Targetting.ShouldDisengage = true
			currentValue.Targetting.DisengageReason = string.format("OutOfMaxRange(%.1f>%.1f)", dist, maxRange)
		end
	end

	local disengagePending = currentValue.Targetting and currentValue.Targetting.ShouldDisengage
	if cfg.trait == "Melee" and disengagePending ~= true then
		stageCombatFaceTarget(currentValue, true)
	else
		stageCombatFaceTarget(currentValue, false)
	end

	debug.profileend()
end

function CombatTraitResolver.ResolveSync(
	npc: Instance,
	npcData: any,
	dataKey: string,
	dataTable: SharedTable,
	className: string,
	resolveOpts: ResolveOpts?
)
	debug.profilebegin("CombatTraitResolver")

	local targeting = npcData.Targetting
	if targeting then
		local syncFace = targeting.SyncCombatFaceTarget
		if syncFace == true then
			npc:SetAttribute("CombatFaceTarget", true)
		elseif syncFace == false then
			npc:SetAttribute("CombatFaceTarget", nil)
		end
	end

	if targeting and targeting.ShouldDisengage then
		local droppedTarget = npc:GetAttribute("CombatTargetUUID")
		npc:SetAttribute("CombatTargetUUID", nil)
		npc:SetAttribute("CombatFaceTarget", nil)
		local reason: string
		if targeting.DisengageForOrders == true then
			reason = "Orders"
			local dur = AIEngineConfig:Get("OrderChangeCombatSuppressSeconds")
			if typeof(dur) == "number" and dur > 0 then
				npc:SetAttribute("SuppressCombatScanUntil", os.clock() + dur)
			end
		else
			reason = targeting.DisengageReason or "Unknown"
			-- Brief suppress after natural disengage (range/death) to damp boundary oscillation.
			local minI = AIEngineConfig:Get("CombatScanMinInterval") or 0.1
			npc:SetAttribute("SuppressCombatScanUntil", os.clock() + minI * 3)
		end
		dbgCombat(npc, string.format("DISENGAGE %s reason=%s -> resume cmd=%s",
			tostring(droppedTarget), reason, tostring(npc:GetAttribute("Command"))))
		SharedTable.update(dataTable, dataKey, function(cv: any)
			if cv.Targetting then
				cv.Targetting.ShouldDisengage = nil
				cv.Targetting.DisengageForOrders = nil
				cv.Targetting.DisengageReason = nil
				cv.Targetting.PendingCombatTarget = nil
				cv.Targetting.PendingCombatAction = nil
			end
			return cv
		end)
		debug.profileend()
		return
	end

	if targeting and targeting.PendingCombatTarget then
		local pendingTarget = targeting.PendingCombatTarget
		if npc:GetAttribute("CombatTargetUUID") ~= pendingTarget then
			local target = resolveTarget(pendingTarget)
			local dist = if target
				then (CombatRuntime.GetWorldPosition(npc) - CombatRuntime.GetWorldPosition(target)).Magnitude
				else -1
			dbgCombat(npc, string.format("ACQUIRE %s dist=%.1f cmd=%s stance=%s",
				tostring(pendingTarget), dist,
				tostring(npc:GetAttribute("Command")), tostring(npc:GetAttribute("Stance"))))
		end
		npc:SetAttribute("CombatTargetUUID", pendingTarget)
		SharedTable.update(dataTable, dataKey, function(cv: any)
			if cv.Targetting then
				cv.Targetting.PendingCombatTarget = nil
			end
			return cv
		end)
	end

	local cfg = CombatConfig.GetCombat(className)
	if not cfg then
		debug.profileend()
		return
	end

	local traitModule = getTraitModule(cfg.trait)
	if traitModule and traitModule.ResolvePending then
		traitModule.ResolvePending(npc, npcData, dataKey, dataTable, className, resolveOpts)
	end

	debug.profileend()
end

return CombatTraitResolver
