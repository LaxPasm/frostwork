--[[
	The data row HybridRig keeps per agent in SharedTable AIEngine/Agents[agent.Name] (every nested
	table becomes a SharedTable, so the parallel phase can read and update it).
	  Stats        WalkSpeed, MaxHealth defaults
	  Timers       CombatTimer (last attack time, read by the combat traits)
	  Targetting   GoalPosition (this tick's movement goal) and the combat staging fields
	  Orders       Goal (an explicit ground point) or Wander { Center, Radius, PauseMin, PauseMax,
	               Leg, GiveUpAt, NextAt }; set at spawn or by AIEngineService:MoveAgentTo / SetWander
]]

local BehaviorTemplates = {}

function BehaviorTemplates:NewStatTemplate()
	local FinalStructure = {
		Stats = {
			WalkSpeed = 16,
			MaxHealth = 150,
		},
		Timers = {
			CombatTimer = 0,
		},
		Targetting = {
			GoalPosition = nil,
			PendingDamage = nil,
			PendingCombatTarget = nil,
			PendingCombatAction = nil,
			ShouldDisengage = nil,
		},
		Orders = {},
		Flags = {},
	}
	return FinalStructure
end

return BehaviorTemplates
