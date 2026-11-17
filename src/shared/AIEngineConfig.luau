--!strict
--[[
	AIEngineConfig - settings for the AI Engine (Frostwork Storage > Packages > AIEngine), read by
	every VM: the server, each server worker Actor, each client and each client render Actor. One copy
	(3.5 needed this file duplicated by hand into ReplicatedStorage).

	Enabled = false (the default) keeps the whole engine off: AIEngineService and AIEngineController
	do nothing and never require it.

	Set() changes only the VM that calls it (each Actor requires its own copy). Change per-agent
	behaviour through agent attributes instead. Every number is a placeholder until the game's
	balancing pass.

	Numeric stud distances are world-space studs and are not multiplied by an agent's RigScale.
	GetScaled(key, rigScale) returns the same value as Get(key) unless a key is later opted into
	KeyCategory + CategoryScaleWithRig (currently none).
]]
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ProxyTable = require(ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("Packages"):WaitForChild("ProxyTable"))

local AIEngineConfig = {}

-- Per logical group: whether stud-like numeric settings in that group scale with NPC RigScale (off).
local CategoryScaleWithRig: { [string]: boolean } = {}

-- Keys that would scale with rig if their category were enabled in CategoryScaleWithRig.
local KeyCategory: { [string]: string } = {}

local RIG_SCALE_MIN = 0.01

local Settings = ProxyTable({
	-- Master switch. Off: the engine never loads (AIEngineService / AIEngineController return early).
	Enabled                = true, -- the reference project: on for the tourists (local agents, M5). FGF ships false.
	-- Server agents (4.0 M5). false: the server only makes Workspace.AIEngine and the collision groups;
	-- no worker Actors, no nav bake, player characters keep their own collision groups. For a game that
	-- runs local agents only (each client's own agents, AIEngineController:SpawnLocalAgent).
	ServerAgents           = false, -- the reference project: tourists only. FGF ships true.

	-- Local agents (client only, AIEngineController, 4.0 M5)
	LocalAgentHz           = 20,   -- how often each local agent's behaviour Update runs
	-- Per agent Type, for local agents: Radius and Height size the ghost (and Radius the mover), HipHeight
	-- puts its centre above the feet (default Height / 2), WalkSpeed and AnimSpeedRef as the attributes.
	-- SpawnLocalAgent options win over these, and the rig template's size is used when neither is set.
	--   e.g. Tourist = { Radius = 1, Height = 5, WalkSpeed = 6, AnimSpeedRef = 8 }
	AgentTypes             = {},

	-- AIWorkerPool
	-- AIWorkerPool Config
	MaxWorkers             = 6,    -- Max number of parallel Actors to spawn for AI processing
	-- Warm-pool floor: this many worker Actors are kept alive (and NavGraph-decoded) even at
	-- zero NPCs, so a new wave never spins up a COLD worker that must decode the 251k-node /
	-- 2M-edge nav graph in its first parallel frame (the cause of the spawn-time lag spike).
	-- Each warm worker decodes the graph once at spin-up, then reuses it for the match.
	-- For sustained heavy load (100+ NPCs), set this at/near MaxWorkers so the pool, once
	-- warmed, stays warm and no re-decode ever happens mid-match. Clamped to [0, MaxWorkers].
	MinWorkers             = 2,
	NPCsPerWorker          = 8,    -- Target NPC load before adding another server worker
	RebalanceInterval      = 5,     -- Seconds between worker scaling, drain cleanup, and DistributeLoad (orphan repair)

	-- AgentMover Config (Pathing & Tweens)
	WaypointReachedThreshold = 0.75, -- Distance in studs to consider a waypoint "reached"
	GroundcastInterval       = 0,     -- Seconds between ground probes while walking (0 = every step; the mover steps at TweenBaseFPS)
	PathAgentRadius          = 0.6,  -- PATHFINDING: agent radius when path computation is wired (e.g. PathfindingService)
	PathAgentHeight          = 1.5,  -- PATHFINDING: agent height when path computation is wired
	PathWaypointSpacing      = 1.2,  -- PATHFINDING: spacing between generated waypoints when path computation is wired
	-- Horizontal (XZ) delta vs last *accepted* MoveTo goal below this skips recomputing path.
	PathGoalRetargetHorizontalStuds = 0.55,
	-- While a path compute is in flight, ignore goal tweaks smaller than this (was hard-coded 5 vs 2)
	PathGoalRetargetHorizontalWhileComputingStuds = 1,
	-- Horizontal distance to goal under this skips NativePath; straight segment + tweens only.
	ShortGoalNoPathfindStuds         = 10,
	-- NativePath (PathfindingService)
	PathAgentCanJump         = true,
	PathAgentCanClimb        = false,
	PathWaypointSimplifyEnabled = true, -- Merge nearly collinear XZ segments (never removes Jump waypoints)
	PathWaypointMinTurnDot   = 0.985, -- Min |dot| of consecutive XZ segments to allow merging (closer to 1 = stricter)
	-- Custom-path LOS smoothing (PathRouter.smoothLOS) runs Workspace:Spherecast on the MAIN
	-- (synchronized) thread, once per resolved custom path. Under wave load many paths resolve per
	-- frame, so these cap the main-thread cost: PathLOSMaxLookahead bounds how far each waypoint
	-- scans ahead (spreads the budget along the path); PathLOSMaxCasts is a hard per-path ceiling —
	-- once hit, the remaining waypoints are emitted unsmoothed (still valid, just less straightened).
	PathLOSMaxLookahead      = 24,
	PathLOSMaxCasts          = 64,
	TweenBaseFPS             = 30,   -- Baseline FPS for smooth path transitions
	TweenCulledFPS           = 2,    -- Heavily reduced FPS for culled/distant NPCs (Higher = smoother but costlier)

	-- AIService Lifeycle/In-Use Config
	MainInterval             = 0.5,  -- High-priority update loop frequency
	SecondaryInterval        = 1.5,  -- Low-priority update loop frequency (e.g., culling checks)
	InUseMinTime             = 15,   -- Min seconds an NPC must stay "active" before cleanup
	InUseMaxTime             = 30,   -- Max seconds before forced cleanup if unused

	-- Worker Internal Heartbeat
	WorkerHz                 = 19.5, -- Target frequency for the parallel worker loop (Heartbeat)

	-- Client rendering (AIEngineController + render workers, 4.0 M4)
	MaxClientWorkers         = 5,    -- Hard cap on render worker Actors, draining ones included
	NPCsPerClientWorker      = 8,    -- Target ghost-part load before adding another rendering worker
	-- Rig mounting: a render worker clones the rig into AIEngineRigStaging, then the main VM runs every
	-- AIEngineController:AddRigMountHook function (dressing goes there) before the rig is scaled, measured
	-- and animated. A worker waits at most this many seconds for the hooks, then mounts the rig as it is.
	RigMountTimeout          = 8,
	-- Animations: a rig plays the ids in its own Animate script (the standard idle / walk / run
	-- StringValues) when it has one, and the set for its Humanoid.RigType below for anything missing.
	-- These are Roblox's default animations, which any game may load.
	RenderAnimations         = {
		R15 = {
			Idle = "rbxassetid://507766666",
			Walk = "rbxassetid://507777826",
			Run = "rbxassetid://507767714",
		},
		R6 = {
			Idle = "rbxassetid://180435571",
			Walk = "rbxassetid://180426354",
			Run = "rbxassetid://180426354",
		},
	},
	RenderRunSpeed           = 16,   -- Above this WalkSpeed a moving rig plays Run, else Walk; both play at WalkSpeed / 16
	-- Client Culling
	CullDistanceDefault      = 500, -- Maximum distance at Graphics Level 10 to see NPC rigs (scaled down by graphics level)
	CullHysteresisStuds      = 10,   -- A rig hides past cull distance + this and shows again inside cull distance - this
	CullBatchTargetSize      = 15,   -- Max number of NPCs to check for culling per frame
	CullBatchMinInterval     = 8,    -- Minimum frames between culling checks for the same NPC
	CullGroupSampleSize      = 3,    -- Number of NPCs to sample per spatial group for group-culling logic
	CullGroupCheckInterval   = 25,   -- Frames between group-wide distance checks
	CullGroupMargin          = 75,   -- Buffer studs to prevent flickering at the cull boundary
	CullGroupEmaAlpha        = 0.25, -- Smoothing factor for group distance (higher = faster response)
	CullGroupCooldown        = 100,   -- Minimum frames between culling state changes for a group
	CullGroupUnstageRate     = 3,    -- Max rigs per frame to "unstage" (move to workspace) to prevent spikes
	CullBackfaceDotThreshold = -0.2, -- Dot product limit for back-face culling (hides NPCs behind camera)
	CullBackfaceMinDistSq    = 100,  -- Minimum distance squared to SKIP back-face culling (don't cull very close units)
	
	-- Client Update Throttling & Graphics
	GraphicsBaseMultiplier   = .75,  -- Base multiplier applied to all graphics distance calculations
	CullRangeMultiplier      = 1.0,  -- Multiplier specifically for culling distances
	FrameSkipRangeMultiplier = 1.0,  -- Multiplier specifically for frame skip distances
	FrameSkipBaseDistance    = 50,   -- Distance at which max FPS (30) is maintained
	FrameSkipMaxFPS         = 60,   -- Maximum FPS cap when extremely close (standard: 60)
	FrameSkipMinFPS          = 5,    -- The minimum FPS cap at maximum distance
	ThrottleBackfaceInterval = 3,   -- Update interval (frames) for NPCs strictly behind camera
	HybridSmoothness         = 0.14, -- Seconds a rig takes to catch up with its ghost (lower = snappier)
	DisplacementThreshold    = 0.01, -- Studs: a rig closer than this to where it should be is not moved
	BulkMoveEnabled          = true, -- Move each worker's rigs with one Workspace:BulkMoveTo (false: PivotTo per rig)

	-- Performance FPS Budget, nearest first. The counts are for the whole client: each render worker
	-- takes the share matching its part of the shown rigs. All three scale with the graphics quality.
	BudgetMax60FPS           = 20,   -- Max number of NPCs allowed at 60 FPS
	BudgetMax30FPS           = 50,   -- Max number of NPCs allowed at 30 FPS (after BudgetMax60FPS)
	BudgetMax15FPS           = 100,  -- Max number of NPCs allowed at 15 FPS (after BudgetMax30FPS)
	BudgetSortInterval       = 10,   -- Frames between re-sorting a worker's shown rigs nearest first

	-- Health System
	AllowFriendlyFire        = false, -- If true, Factions:IsFriendly checks return false for damage

	-- ── Combat (an OPTIONAL module, 4.1.0) ───────────────────────────────────
	-- false: AIEngineServer.Combat is never required and server agents never fight. true: an agent whose
	-- Type has a row in AIEngineServer.Combat.CombatConfig scans for targets and attacks (Melee / Ranged).
	CombatEnabled            = false,
	-- After an order change (MoveAgentTo / SetWander), skip acquiring combat targets briefly so agents
	-- disengage and walk to the new goal instead of re-aggroing at once.
	OrderChangeCombatSuppressSeconds = 2,

	-- ── Adaptive combat target scanning ───────────────────────────────────────
	-- A targetless NPC does not scan every worker tick. Each NPC keeps its own scan
	-- timer that BACKS OFF when scans come up empty and SNAPS to the minimum when an
	-- enemy is seen / it enters combat. Per-NPC jitter de-syncs the herd so scans
	-- spread across frames. This is the cheap, coordinator-free replacement for a
	-- group-priority "matchmaker": far or idle agents poll less, engaged ones poll more.
	CombatScanMinInterval    = 0.1,  -- Fastest scan cadence (seconds) — engaged / just-saw-enemy
	CombatScanMaxInterval    = 0.6,  -- Slowest scan cadence (seconds) — repeatedly found nothing
	CombatScanBackoffMult    = 1.6,  -- Empty-scan backoff growth factor (Min → ×mult → Max)
	CombatScanJitter         = 0.05, -- Random seconds added to each NextScanAt (spreads CPU)
	-- Defensive stance: clamp the acquisition radius so agents only engage threats near
	-- their post instead of chasing across the map.
	DefensiveLeashRadius     = 35,

	-- ── Custom A* Pathfinding (NavGraph + PathRouter) ──────────────────────
	-- Master kill-switch. false → every request goes to native PathfindingService.
	CustomPathEnabled        = true,
	-- Regions the server bakes at start, one graph each (4.0 M3). Each entry:
	--   { Name = "Plaza", Origin = Vector3 (centre), Size = Vector3 (X and Z extents), CellSize = 3? }
	-- optional per region: SampleTopY, SampleDepth. A request goes to A* only when ONE region covers both
	-- its ends; anything else goes to PathfindingService. Keep regions small: bake time and memory grow
	-- with area / CellSize^2 (a whole 2000x2000 map at cell 3 is ~251k nodes, ~28 MB per worker).
	-- Empty (the default) = nothing is baked: paths go to PathfindingService, or a behaviour walks its own
	-- route (4.1.0; before, an empty list baked a 2000x2000 "Default" region).
	NavRegions               = {},
	-- Defaults for a region that leaves these out (NavRegions entries, BakeLocalRegion):
	NavGridCellSize          = 3,    -- Stud spacing between grid nodes (smaller = finer + costlier)
	NavGridSampleTopY        = 256,  -- Height above the region's origin to start the downward sample ray
	NavGridSampleDepth       = 512,  -- Total downward ray length when sampling surfaces
	NavGridMaxSurfaces       = 3,    -- Max stacked walkable surfaces per column (multi-level support)
	NavSlopeMinNormalY       = 0.7,  -- Min surface normal.Y to count as walkable (slope limit)
	NavSnapMaxStuds          = 8,    -- Max distance a start/goal may snap to a walkable node; else → native
	NavNodeClearanceMax      = 4,    -- Clearance probe cap in studs (also the "fully open" value)
	-- Steps (4.0 M3): a rise up to NavStepUp / a drop up to NavStepDown is walked; beyond is a jump.
	NavStepUp                = 1.0,
	NavStepDown              = 2.0,
	-- Jump links (full vertical traversal)
	NavJumpMaxRise           = 7,    -- Max upward delta to an adjacent node that becomes a Jump edge
	NavJumpMaxDrop           = 12,   -- Max downward delta to an adjacent node that becomes a Jump edge
	NavJumpCostMultiplier    = 2,    -- Edge-cost penalty applied to jump edges (discourages needless jumps)
	-- A* search bounds
	AStarMaxExpansions       = 15000, -- Hard cap on node expansions; exceed → return nil → native fallback
	-- Dynamic agent separation (applied during path-following, not in A*)
	SeparationEnabled        = true,
	SeparationRadius         = 5,    -- Studs: neighbour ghosts within this push the segment target away
	SeparationStrength       = 1.5,  -- Max lateral nudge (studs) applied to a segment target from crowding
})

function AIEngineConfig:Get(key: string): any
	local val = Settings[key]
	if val == nil then
		warn("[AIEngineConfig] Attempt to read non-existent setting: " .. tostring(key))
	end
	return val
end

function AIEngineConfig:Set(key: string, value: any)
	if Settings[key] ~= nil then
		Settings[key] = value
	else
		warn("[AIEngineConfig] Attempt to set non-existent setting: " .. tostring(key))
	end
end

-- The raw settings table (for inspection; iterate this, not the proxy). Read-only by convention.
function AIEngineConfig:GetAll(): {[string]: any}
	return (Settings :: any).RawData
end

function AIEngineConfig:ShouldScaleKey(key: string): boolean
	local cat = KeyCategory[key]
	if not cat then
		return false
	end
	return CategoryScaleWithRig[cat] == true
end

function AIEngineConfig:GetScaled(key: string, rigScale: number): any
	local base = self:Get(key)
	if not self:ShouldScaleKey(key) or type(base) ~= "number" then
		return base
	end
	local s = rigScale
	if type(s) ~= "number" or s ~= s then
		s = 1
	end
	if s < RIG_SCALE_MIN then
		s = RIG_SCALE_MIN
	end
	return base * s
end

function AIEngineConfig:GetRigScaleClamp(rigScale: number?): number
	local s = rigScale
	if type(s) ~= "number" or s ~= s then
		s = 1
	end
	if s < RIG_SCALE_MIN then
		s = RIG_SCALE_MIN
	end
	return s
end

--[[
	savedQualityLevel: UserGameSettings.SavedQualityLevel.Value (0 = Automatic).
	Unified multiplier for legacy animation cull radius and hybrid client cull/update budgets.
]]
function AIEngineConfig:GetClientGraphicsQualityMultiplier(savedQualityLevel: number): number
	local graphicsBase = Settings.GraphicsBaseMultiplier
	if type(graphicsBase) ~= "number" or graphicsBase ~= graphicsBase then
		graphicsBase = 1
	end
	local q = savedQualityLevel
	if type(q) ~= "number" or q ~= q then
		q = 0
	end
	if q == 0 then
		return graphicsBase
	end
	local baseMult = 0.3 + (0.7 * (q - 1) / 9)
	return baseMult * graphicsBase
end

return AIEngineConfig
