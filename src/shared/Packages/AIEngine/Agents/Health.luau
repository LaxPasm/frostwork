--!strict
--[[
	Health - damage, heal and kill for agents: hybrid ghosts keep their health in the "Health" attribute
	(MaxHealth attribute, default 100); Humanoid agents and player characters use their Humanoid.

	Used by the combat traits (inside worker Actors) and by game code. A kill only marks the agent
	(Health 0, Dead = true, NPCDied); AgentSpawner sees Health reach 0 and despawns it.

	  :ApplyDamage(target, amount, source?)   honours friendly fire (AIEngineConfig.AllowFriendlyFire),
	                                          Invincible and DamageReduction (0..1)
	  :ApplyHeal(target, amount, source?)     up to MaxHealth (a Humanoid's MaxHealth for Humanoids)
	  :GetHP(target) / :GetMaxHP(target)      :Kill(target, reason?, killer?)    :SetInvincible(target, on)
	Amounts must be positive finite numbers; anything else is ignored. Targets outside Workspace are ignored.
]]

local CollectionService = game:GetService("CollectionService")
local Workspace = game:GetService("Workspace")

local AIEngine = require(script.Parent.Parent)
local Modules = script.Parent

local AgentEvents = require(Modules:WaitForChild("AgentEvents"))
local Factions = require(Modules:WaitForChild("Factions"))
local AIEngineConfig = AIEngine.Config

local Health = {}

local function validAmount(amount: any): boolean
	return type(amount) == "number" and amount == amount and amount > 0 and amount < math.huge
end

local function inWorld(npc: Instance?): boolean
	return npc ~= nil and npc:IsDescendantOf(Workspace)
end

function Health:ApplyDamage(npc: Instance, amount: number, source: Instance?)
	if not inWorld(npc) or not validAmount(amount) then return end
	if npc:GetAttribute("Invincible") then return end

	-- Friendly fire check
	if source and (source:IsA("Model") or source:IsA("BasePart") or source:IsA("Player")) then
		local allowFF = AIEngineConfig:Get("AllowFriendlyFire")
		if not allowFF and Factions:IsFriendly(npc, source) then
			return
		end
	end

	local damageReduction = npc:GetAttribute("DamageReduction")
	if typeof(damageReduction) == "number" and damageReduction > 0 then
		amount = amount * (1 - math.clamp(damageReduction, 0, 1))
	end

	-- Humanoid targets (Humanoid agents, player characters): damage the Humanoid itself. TakeDamage
	-- respects ForceFields. A Humanoid AGENT's death is reported by AgentSpawner (NPCDied) when its
	-- health reaches 0; a player's death belongs to the game.
	local humanoid = npc:FindFirstChildOfClass("Humanoid")
	if humanoid then
		if humanoid.Health <= 0 then return end
		humanoid:TakeDamage(amount)
		AgentEvents.NPCDamaged:Fire(npc, amount, source, humanoid.Health)
		return
	end

	local currentHP = self:GetHP(npc)
	if currentHP <= 0 then return end -- already dead

	local newHP = math.max(0, currentHP - amount)
	npc:SetAttribute("Health", newHP)
	AgentEvents.NPCDamaged:Fire(npc, amount, source, newHP)

	if newHP == 0 then
		self:Kill(npc, "Damage", source)
	end
end

function Health:ApplyHeal(npc: Instance, amount: number, source: Instance?)
	if not inWorld(npc) or not validAmount(amount) then return end

	-- 3.5 wrote the attribute even on Humanoids, so the Humanoid never healed and GetHP then
	-- returned the stale attribute.
	local humanoid = npc:FindFirstChildOfClass("Humanoid")
	if humanoid then
		if humanoid.Health <= 0 then return end
		humanoid.Health = math.min(humanoid.MaxHealth, humanoid.Health + amount)
		AgentEvents.NPCHealed:Fire(npc, amount, source, humanoid.Health)
		return
	end

	local currentHP = self:GetHP(npc)
	if currentHP <= 0 then return end

	local newHP = math.min(self:GetMaxHP(npc), currentHP + amount)
	npc:SetAttribute("Health", newHP)
	AgentEvents.NPCHealed:Fire(npc, amount, source, newHP)
end

function Health:GetHP(npc: Instance): number
	local humanoid = npc:FindFirstChildOfClass("Humanoid")
	if humanoid then
		return humanoid.Health
	end
	local attr = npc:GetAttribute("Health")
	if typeof(attr) == "number" then
		return attr
	end
	return self:GetMaxHP(npc)
end

function Health:GetMaxHP(npc: Instance): number
	local humanoid = npc:FindFirstChildOfClass("Humanoid")
	if humanoid then
		return humanoid.MaxHealth
	end
	local attr = npc:GetAttribute("MaxHealth")
	return if typeof(attr) == "number" then attr else 100
end

function Health:Kill(npc: Instance, reason: string?, killer: Instance?)
	if not inWorld(npc) then return end
	if npc:GetAttribute("Dead") then return end

	npc:SetAttribute("Dead", true)
	local humanoid = npc:FindFirstChildOfClass("Humanoid")
	if humanoid then
		humanoid.Health = 0
	else
		npc:SetAttribute("Health", 0)
	end

	AgentEvents.NPCDied:Fire(npc, reason or "Unknown", killer)
	CollectionService:AddTag(npc, AIEngine.Tags.Dying)
end

function Health:SetInvincible(npc: Instance, invincible: boolean)
	if not npc then return end
	npc:SetAttribute("Invincible", invincible)
end

return Health
