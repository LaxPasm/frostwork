--[[
	Target selection policies for combat acquisition (v3.3.1).
	Policy ids: Default, EngineDefault, Nearest (first engine-sorted candidate);
	LowestCurrentHealth, HighestCurrentHealth (Health attribute); Furthest (stud distance);
	Random / RandomNearby (random member of a "can relatively hit" pool — see below).
	Parallel-safe: read-only instance queries + math.random (per-actor RNG) only.
]]

local CombatRuntime = require(script.Parent:WaitForChild("CombatRuntime", 10) or error("[TargetPolicy] CombatRuntime not found"))

local TargetPolicy = {}

local function distSq(npc: Instance, inst: Instance): number
	local a = CombatRuntime.GetWorldPosition(npc)
	local b = CombatRuntime.GetWorldPosition(inst)
	local d = a - b
	return d.X * d.X + d.Y * d.Y + d.Z * d.Z
end

local function currentHealth(inst: Instance): number
	-- Handles Health attribute (NPC ghosts) and Humanoid health (player characters).
	return CombatRuntime.GetTargetHealth(inst) or 0
end

function TargetPolicy.Select(npc: Instance, candidates: { Instance }, policyId: string?, _cfg: any): Instance?
	if not candidates or #candidates == 0 then
		return nil
	end

	local id = if policyId then string.gsub(policyId, "^%s*(.-)%s*$", "%1") else ""
	if id == "" or id == "Default" or id == "EngineDefault" or id == "Nearest" then
		return candidates[1]
	end

	if id == "Random" or id == "RandomNearby" then
		-- Build a "can relatively hit" pool and pick a random member, so a cluster of
		-- NPCs spreads its attacks across nearby enemies instead of every unit diving on
		-- the single closest one. This is what turns a melee fight into a blob that
		-- engages the enemy line evenly (and a row of archers into a spread volley).
		--
		-- targetRandomRange is the reach band in studs (defaults to attackRange). When at
		-- least one candidate is inside the band we randomize among those. When nobody is
		-- in-band yet the unit is still approaching, so we randomize across the whole
		-- candidate list — that fans the approach across the enemy line rather than
		-- funneling everyone onto candidates[1] (the nearest).
		local range = (_cfg and (_cfg.targetRandomRange or _cfg.attackRange)) or 0
		if range > 0 then
			local r2 = range * range
			local inBand: { Instance } = {}
			for _, inst in ipairs(candidates) do
				if inst and inst.Parent and distSq(npc, inst) <= r2 then
					table.insert(inBand, inst)
				end
			end
			if #inBand > 0 then
				return inBand[math.random(1, #inBand)]
			end
		end

		local live: { Instance } = {}
		for _, inst in ipairs(candidates) do
			if inst and inst.Parent then
				table.insert(live, inst)
			end
		end
		if #live == 0 then
			return candidates[1]
		end
		return live[math.random(1, #live)]
	end

	if id == "HighestCurrentHealth" then
		local best: Instance? = nil
		local bestH = -math.huge
		local bestDsq = math.huge
		for _, inst in ipairs(candidates) do
			if inst and inst.Parent then
				local h = currentHealth(inst)
				if h > 0 then
					local dsq = distSq(npc, inst)
					if h > bestH or (h == bestH and dsq < bestDsq) then
						bestH = h
						bestDsq = dsq
						best = inst
					end
				end
			end
		end
		if best then
			return best
		end
		return candidates[1]
	end

	if id == "LowestCurrentHealth" then
		local best: Instance? = nil
		local bestH = math.huge
		local bestDsq = math.huge
		for _, inst in ipairs(candidates) do
			if inst and inst.Parent then
				local h = currentHealth(inst)
				local dsq = distSq(npc, inst)
				if h > 0 and (h < bestH or (h == bestH and dsq < bestDsq)) then
					bestH = h
					bestDsq = dsq
					best = inst
				end
			end
		end
		if best then
			return best
		end
		return candidates[1]
	end

	if id == "Furthest" then
		local best: Instance? = nil
		local bestDsq = -1.0
		for _, inst in ipairs(candidates) do
			if inst and inst.Parent then
				local dsq = distSq(npc, inst)
				if dsq > bestDsq then
					bestDsq = dsq
					best = inst
				end
			end
		end
		if best then
			return best
		end
		return candidates[1]
	end

	return candidates[1]
end

-- Weighted random pick over a pool of already-validated, live instances. `bias` (optional) is
-- favored with `stickiness`× the weight of any other member — used by per-shot retargeting so a
-- unit mostly keeps its current target but occasionally redistributes its fire. Pass bias = nil
-- (or a stickiness <= 1) for a plain uniform draw. Parallel-safe: math.random is per-actor RNG.
function TargetPolicy.PickWeighted(pool: { Instance }, bias: Instance?, stickiness: number?): Instance?
	local n = #pool
	if n == 0 then
		return nil
	end
	if n == 1 then
		return pool[1]
	end

	local w = if stickiness and stickiness > 1 then stickiness else 1
	if w == 1 or not bias then
		return pool[math.random(1, n)]
	end

	local total = 0.0
	for _, inst in ipairs(pool) do
		total += (if inst == bias then w else 1)
	end
	local r = math.random() * total
	local acc = 0.0
	for _, inst in ipairs(pool) do
		acc += (if inst == bias then w else 1)
		if r <= acc then
			return inst
		end
	end
	return pool[n]
end

return TargetPolicy
