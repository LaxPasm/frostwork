--!strict
--[[
	AgentMover (3.5: HybridPathfollower) - walks one anchored ghost Part along a path.

	4.0 M3 replaced 3.5's per-segment Tween+ tweens with ONE stepper per VM: a Heartbeat connection that
	advances every moving agent and moves them all with a single Workspace:BulkMoveTo.
	  * Speed: the ghost's WalkSpeed attribute (or BaseWalkSpeed, else 16) plus the mover's offset.
	  * Rate: each agent steps TweenBaseFPS times a second (TweenCulledFPS while its Culled attribute is
	    true), like the tweens did; the server replicates each step.
	  * Ground follow: while walking, the feet follow the ground under the ghost (a downward ray every
	    GroundcastInterval, 0 = every step, accepted within NavStepUp above / NavStepDown below the path
	    line). A step up within the agent's radius ahead lifts the feet at once, so the body never cuts
	    into a riser or a ramp; a step down settles quickly, like a short fall. What settles is the offset
	    from the path line, so a slope the line already follows has no lag. 3.5 tweened straight lines
	    between waypoints and only snapped to the ground on arrival, so ramps and stairs were crossed
	    through the air or through the steps.
	  * Jumps: the segment after a Jump waypoint is flown as an arc (at least 0.35 s, rising 1.5 studs
	    plus half the height change above an eased line that climbs early or drops late). 3.5 applied an
	    impulse, which does nothing to an anchored part.
	  * Facing: along the direction of travel; while the ghost's CombatFaceTarget attribute is true the
	    rotation is left to the combat code (server only).
	Waypoints are GROUND points; the ghost's centre is HipHeight above them.

	Path requests go through one per-VM queue (TaskQueue): PathRouter computes them, spending up to 4 ms per
	slice before yielding a frame (3.5 computed one per frame). A new MoveTo cancels the pending one (a
	request token; 3.5 used a Promise). A short goal (under ShortGoalNoPathfindStuds) with a clear, grounded
	straight line skips pathfinding; 3.5 walked it straight even through a wall.

	Any VM: server worker Actors (server agents) and a client's main VM (local agents, 4.0 M5).

	API:
	  AgentMover.new(ghost, walkSpeedOffset?, agentOptions?)   agentOptions: { Radius?, Height? } (M5)
	  :MoveTo(target, opts?) -> boolean (false = ignored as jitter)
	      opts: goalRetargetH, goalRetargetBusyH (studs a new goal must differ by)
	  :FollowRoute(points) -> boolean   walk these ground points in order, straight, no pathfinding (M5)
	  :SetGroundFilter(include?)        ground rays hit ONLY these instances (nil = everything solid) (M5)
	  :Face(direction)                  turn a stopped ghost to face along `direction` (M5)
	  :Update(dt)   :Stop()   :HandoffTeardown()   :Destroy()   :GetLastTargetPos()
	  AgentMover.GetStepStats() -> { Frames, Time, Max }   this VM's stepper, cumulative (seconds)
	  fields: IsMoving, IsComputing, Waypoints, CurrentIndex
	  attributes written: MovementState ("Moving" / "Idle"), PathfinderType ("Custom" / "Native" / "Short" / "Route")
	  AgentEvents: PathStarted(ghost, goal), PathFailed(ghost, goal, err)
]]

local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local AIEngine = require(script.Parent.Parent)
local Package = AIEngine.Package
local Packages = AIEngine.Packages

local ShortUUID = require(Packages:WaitForChild("ShortUUID", 10) or error("[AgentMover] Packages.ShortUUID not found"))
local TaskQueue = require(Packages:WaitForChild("TaskQueue", 10) or error("[AgentMover] Packages.TaskQueue not found"))

local AIEngineConfig = AIEngine.Config
local PathRouter = require(Package:WaitForChild("Navigation"):WaitForChild("PathRouter", 10) or error("[AgentMover] Navigation.PathRouter not found"))
local AgentEvents = require(Package:WaitForChild("Agents"):WaitForChild("AgentEvents", 10) or error("[AgentMover] Agents.AgentEvents not found"))
local SpatialHash = require(Package:WaitForChild("Movement"):WaitForChild("SpatialHash", 10) or error("[AgentMover] Movement.SpatialHash not found"))

-- Melee facing is server combat, an optional module (AIEngineConfig.CombatEnabled, 4.1.0). The mover is shared,
-- so it only reaches for combat on the server, and only when combat is on.
local MeleeTrait: any = nil
if RunService:IsServer() and AIEngine.Config:Get("CombatEnabled") == true then
	MeleeTrait = require(AIEngine.GetServerPackage():WaitForChild("Combat"):WaitForChild("Traits"):WaitForChild("MeleeTrait", 10)
		or error("[AgentMover] AIEngineServer.Combat.Traits.MeleeTrait not found"))
end

-- Set to a ghost Name to print its movement decisions.
local DEBUG_NPC: string? = nil

local function num(key: string, fallback: number): number
	local v = AIEngineConfig:Get(key)
	return if type(v) == "number" then v else fallback
end

local STEP_FPS = math.max(1, num("TweenBaseFPS", 30))
local CULLED_FPS = math.max(0.5, num("TweenCulledFPS", 2))
local GROUNDCAST_INTERVAL = num("GroundcastInterval", 0)
local STEP_UP = num("NavStepUp", 1)
local STEP_DOWN = num("NavStepDown", 2)
local PROBE_UP = STEP_UP + 1.5
local PROBE_DOWN = STEP_DOWN + 2.5
local VERTICAL_RATE = 25 -- per second: how fast the feet settle DOWN onto lower ground (up is immediate)
local SNAP_DELTA = 3 -- a ground change bigger than this is snapped, not smoothed
local JUMP_MIN_TIME = 0.35
local JUMP_EXTRA_HEIGHT = 1.5
local REQUEST_BUDGET = 0.004 -- seconds of path computing per queue slice before yielding a frame
local UP = Vector3.new(0, 1, 0)

-- ── Raycast filter (agents excluded; collidable geometry only) ─────────────────────
local groundParams = RaycastParams.new()
groundParams.FilterType = Enum.RaycastFilterType.Exclude
groundParams.RespectCanCollide = true
local filterSet = false
local function ensureFilter()
	if filterSet then
		return
	end
	local folder = AIEngine.FindAgentsFolder()
	if folder then
		groundParams.FilterDescendantsInstances = { folder }
		filterSet = true
	end
end
ensureFilter()

local function horizontalDistance(a: Vector3, b: Vector3): number
	local dx, dz = a.X - b.X, a.Z - b.Z
	return math.sqrt(dx * dx + dz * dz)
end

local function hipOf(ghost: BasePart): number
	local h = ghost:GetAttribute("HipHeight")
	return if type(h) == "number" then h else 2
end

local function resolveGhostWalkSpeed(ghost: BasePart): number
	return ghost:GetAttribute("WalkSpeed") or ghost:GetAttribute("BaseWalkSpeed") or 16
end

-- `params` is a mover's own ground filter (SetGroundFilter), else the shared one.
local function groundBelow(x: number, y: number, z: number, up: number, down: number, params: RaycastParams?): number?
	ensureFilter()
	local hit = Workspace:Raycast(Vector3.new(x, y + up, z), Vector3.new(0, -(up + down), 0), params or groundParams)
	return hit and hit.Position.Y or nil
end

-- task.synchronize only exists inside an Actor; a client's main VM (local agents) is already serial.
local function synchronize()
	pcall(task.synchronize)
end

-- ── Path request queue (per VM) ─────────────────────────────────────────────────────
local PathcheckingQueue = TaskQueue.new(function(queueBatch)
	local sliceStart = os.clock()
	for _, request in ipairs(queueBatch) do
		local follower = request.Follower
		if not request.IsCancelled() and follower.Ghost and follower.Ghost.Parent then
			local router = follower._router
			local waypoints, computeErr, engineName
			if router then
				-- pcall: a single bad request (LOS smoothing, a decode problem) must not kill the batch.
				local ok, a, b, c = pcall(router.Compute, router, request.StartPos, request.TargetPosition)
				if ok then
					waypoints, computeErr, engineName = a, b, c
				else
					warn("[AgentMover] PathRouter:Compute error:", a)
					waypoints, computeErr, engineName = nil, "RouterError", "Failed"
				end
			else
				waypoints, computeErr, engineName = nil, "NoRouter", "Failed"
			end

			if not request.IsCancelled() then
				local ghost = follower.Ghost
				if ghost and ghost.Parent then
					ghost:SetAttribute("PathfinderType", engineName or "Failed")
				end
				-- A throwing callback must not kill the rest of this batch.
				if waypoints then
					local ok, err = pcall(request.Resolve, waypoints)
					if not ok then
						pcall(request.Reject, err)
					end
				else
					pcall(request.Reject, computeErr)
				end
			end
		end
		if os.clock() - sliceStart > REQUEST_BUDGET then
			task.wait()
			sliceStart = os.clock()
		end
	end
end)

-- ── The stepper (one per VM) ────────────────────────────────────────────────────────
local AgentMover = {}
AgentMover.__index = AgentMover

local active: { [any]: boolean } = {}
local stepperConn: RBXScriptConnection? = nil
local moveParts: { BasePart } = {}
local moveCFrames: { CFrame } = {}
local arrived: { any } = {}
local stepStats = { Frames = 0, Time = 0, Max = 0 } -- frames with movers, seconds, worst frame

local function ensureStepper()
	if stepperConn then
		return
	end
	stepperConn = RunService.Heartbeat:Connect(function(dt)
		if next(active) == nil then
			return
		end
		local started = os.clock()
		table.clear(moveParts)
		table.clear(moveCFrames)
		table.clear(arrived)
		for mover in pairs(active) do
			local ok, cf, done = pcall(mover._step, mover, dt)
			if not ok then
				warn("[AgentMover] step error:", cf)
				active[mover] = nil
			else
				if cf then
					table.insert(moveParts, mover.Ghost)
					table.insert(moveCFrames, cf)
				end
				if done then
					table.insert(arrived, mover)
				end
			end
		end
		if #moveParts > 0 then
			Workspace:BulkMoveTo(moveParts, moveCFrames, Enum.BulkMoveMode.FireCFrameChanged)
		end
		for _, mover in ipairs(arrived) do
			mover:_arrive()
		end
		local took = os.clock() - started
		stepStats.Frames += 1
		stepStats.Time += took
		stepStats.Max = math.max(stepStats.Max, took)
	end)
end

-- Per-VM follower registry: one mover per ghost (a behaviour creating a second one tears the first down).
-- `_G` is per Actor VM, so this does not stop two WORKERS from moving one ghost; the AIWorkerPool handoff
-- (WipePathing, isHandoff) does that.
local function globalFollowerRegistry(): { [BasePart]: any }
	local G = _G :: any
	local r = G.__AIEngine_AgentMovers
	if not r then
		r = {}
		G.__AIEngine_AgentMovers = r
	end
	return r
end

-- agentOptions (M5): Radius and Height of this agent, for its paths and ground probes (default
-- PathAgentRadius / PathAgentHeight).
function AgentMover.new(GhostPart: BasePart, WalkSpeedOffset: number?, agentOptions: { Radius: number?, Height: number? }?)
	local self = setmetatable({}, AgentMover)

	self.Ghost = GhostPart
	self.UUID = GhostPart:GetAttribute("UUID") or ShortUUID.GetUUID(self)
	self.WalkSpeedOffset = WalkSpeedOffset or 0
	self.WalkSpeed = resolveGhostWalkSpeed(GhostPart) + self.WalkSpeedOffset

	self._waypointReachedThreshold = num("WaypointReachedThreshold", 0.75)
	self._goalRetargetH = num("PathGoalRetargetHorizontalStuds", 0.55)
	self._goalRetargetBusyH = num("PathGoalRetargetHorizontalWhileComputingStuds", 1)
	self._shortGoalNoPathfindStuds = num("ShortGoalNoPathfindStuds", 10)
	self._agentRadius = (agentOptions and agentOptions.Radius) or num("PathAgentRadius", 0.6)

	self._router = PathRouter.new({
		AgentRadius = self._agentRadius,
		AgentHeight = (agentOptions and agentOptions.Height) or num("PathAgentHeight", 1.5),
		WaypointSpacing = num("PathWaypointSpacing", 1.2),
		AgentCanJump = AIEngineConfig:Get("PathAgentCanJump") == true,
		AgentCanClimb = AIEngineConfig:Get("PathAgentCanClimb") == true,
	})

	self.Waypoints = {}
	self.CurrentIndex = 1
	self.IsMoving = false
	self.IsComputing = false
	self._lastTargetPos = nil :: Vector3?
	self._pathRequest = nil :: any
	self._seg = nil :: any
	self._feet = nil :: Vector3?
	self._acc = 0
	self._lastProbe = 0
	self._groundOffset = 0 -- feet height above the path line, as followed (settles down, jumps up)
	self._probedOffset = 0 -- the same, as last measured
	self._groundParams = nil :: RaycastParams? -- SetGroundFilter's include list, else the shared filter

	-- Behaviours create movers from UpdateSync (serial); never leave the worker in the wrong phase.
	synchronize()
	local reg = globalFollowerRegistry()
	local prev = reg[GhostPart]
	if prev and prev ~= self then
		prev:_handoffTeardownCore()
	end
	reg[GhostPart] = self

	ensureStepper()
	return self
end

-- ── Internals ─────────────────────────────────────────────────────────────────────

function AgentMover:_cancelPathRequest()
	local request = self._pathRequest
	if request then
		request.Cancelled = true
		self._pathRequest = nil
	end
end

function AgentMover:_halt()
	active[self] = nil
	self._seg = nil
	self._acc = 0
end

-- Put the ghost's feet on the ground under it (used when it stops).
function AgentMover:_groundcast()
	local g = self.Ghost
	if not g or not g.Parent then
		return
	end
	local hip = hipOf(g)
	local pos = g.Position
	local groundY = groundBelow(pos.X, pos.Y - hip, pos.Z, PROBE_UP, PROBE_DOWN, self._groundParams)
	if groundY then
		local expected = groundY + hip
		if math.abs(pos.Y - expected) > 0.05 then
			g.CFrame = CFrame.new(pos.X, expected, pos.Z) * g.CFrame.Rotation
		end
	end
end

-- Separation: nudge an intermediate segment target away from nearby agents (moving units only;
-- static geometry is the nav graph's job). Uses the shared spatial hash.
function AgentMover:_separationOffset(atPos: Vector3): Vector3
	if AIEngineConfig:Get("SeparationEnabled") ~= true then
		return Vector3.zero
	end
	local radius = num("SeparationRadius", 5)
	local neighbors = SpatialHash:QueryRadius(atPos, radius)
	if #neighbors <= 1 then
		return Vector3.zero
	end
	local ghost = self.Ghost
	local push = Vector3.zero
	for _, other in ipairs(neighbors) do
		if other ~= ghost and other:HasTag(AIEngine.Tags.Agent) then
			local opos = if other:IsA("Model") then other:GetPivot().Position elseif other:IsA("BasePart") then other.Position else nil
			if opos then
				local d = Vector3.new(atPos.X - opos.X, 0, atPos.Z - opos.Z)
				local mag = d.Magnitude
				if mag > 1e-3 and mag < radius then
					push += d.Unit * (1 - mag / radius)
				end
			end
		end
	end
	if push.Magnitude < 1e-3 then
		return Vector3.zero
	end
	return push.Unit * (math.min(push.Magnitude, 1) * num("SeparationStrength", 1.5))
end

-- Start the segment toward Waypoints[CurrentIndex]. Returns false when the path is finished.
function AgentMover:_beginSegment(): boolean
	local idx = self.CurrentIndex
	local wps = self.Waypoints
	if idx > #wps then
		return false
	end
	local wp = wps[idx]
	local prev = wps[idx - 1]
	local from = self._feet :: Vector3
	local to = wp.Position
	local isJump = prev ~= nil and prev.Action == Enum.PathWaypointAction.Jump
	-- Spread crowds on intermediate, non-jump waypoints only, so the final arrival stays precise.
	if idx < #wps and not isJump and wp.Action ~= Enum.PathWaypointAction.Jump then
		local sep = self:_separationOffset(to)
		if sep ~= Vector3.zero then
			to += sep
		end
	end
	local len = horizontalDistance(from, to)
	local travel = len
	local rise = 0
	if isJump then
		local speed = math.max(self.WalkSpeed, 1)
		travel = math.max(len, JUMP_MIN_TIME * speed)
		rise = JUMP_EXTRA_HEIGHT + math.abs(to.Y - from.Y) * 0.5
	end
	self._seg = { from = from, to = to, len = len, travel = math.max(travel, 0.01), t = 0, jump = isJump, rise = rise }
	return true
end

-- Advance this mover by its accumulated time. Returns (CFrame to move to or nil, path finished?).
function AgentMover:_step(dt: number): (CFrame?, boolean)
	local g = self.Ghost
	if not g or not g.Parent or not self.IsMoving then
		active[self] = nil
		return nil, false
	end
	self._acc += dt
	local fps = if g:GetAttribute("Culled") == true then CULLED_FPS else STEP_FPS
	if self._acc < 1 / fps then
		return nil, false
	end
	local stepDt = math.min(self._acc, 0.5)
	self._acc = 0

	self.WalkSpeed = resolveGhostWalkSpeed(g) + self.WalkSpeedOffset
	local remaining = math.max(self.WalkSpeed, 0.1) * stepDt
	local finished = false

	while remaining > 0 do
		if not self._seg then
			if not self:_beginSegment() then
				finished = true
				break
			end
		end
		local seg = self._seg
		local left = seg.travel - seg.t
		if remaining >= left then
			remaining -= left
			self._feet = seg.to
			self._seg = nil
			self.CurrentIndex += 1
			-- Consecutive segments meet at the waypoint, so the offset carries over; a jump lands exactly.
			if seg.jump then
				self._groundOffset = 0
				self._probedOffset = 0
			end
		else
			seg.t += remaining
			remaining = 0
		end
	end

	local hip = hipOf(g)
	local feet: Vector3
	local dir: Vector3
	local seg = self._seg
	if seg then
		local f = seg.t / seg.travel
		local flat = seg.from:Lerp(seg.to, f)
		local lineY = seg.from.Y + (seg.to.Y - seg.from.Y) * f
		if seg.jump then
			-- Eased: a jump up gains its height early and a jump down keeps it late, so the arc clears the
			-- ledge's corner even from a take-off close to the face.
			local eased = if seg.to.Y >= seg.from.Y then 1 - (1 - f) * (1 - f) else f * f
			local arcY = seg.from.Y + (seg.to.Y - seg.from.Y) * eased
			feet = Vector3.new(flat.X, arcY + seg.rise * 4 * f * (1 - f), flat.Z)
		else
			local now = os.clock()
			if GROUNDCAST_INTERVAL <= 0 or now - self._lastProbe >= GROUNDCAST_INTERVAL then
				self._lastProbe = now
				local fromY = math.max(lineY, (self._feet :: Vector3).Y)
				local params = self._groundParams
				local groundY = groundBelow(flat.X, fromY, flat.Z, PROBE_UP, PROBE_DOWN, params)
				if groundY and groundY <= lineY + PROBE_UP and groundY >= lineY - PROBE_DOWN then
					-- A step up within the agent's radius ahead counts now, so the body never cuts into it.
					local dx, dz = seg.to.X - seg.from.X, seg.to.Z - seg.from.Z
					local dl = math.sqrt(dx * dx + dz * dz)
					if dl > 1e-3 then
						local k = self._agentRadius / dl
						local aheadY = groundBelow(flat.X + dx * k, fromY, flat.Z + dz * k, PROBE_UP, PROBE_DOWN, params)
						if aheadY and aheadY > groundY and aheadY - groundY <= STEP_UP + 0.1 then
							groundY = aheadY
						end
					end
					self._probedOffset = groundY - lineY
				end
			end
			-- Up at once; down settles (unless it is a big drop, or the agent is culled and steps rarely).
			local target = self._probedOffset
			local current = self._groundOffset
			if target >= current or current - target > SNAP_DELTA or fps < 10 then
				self._groundOffset = target
			else
				self._groundOffset = current + (target - current) * (1 - math.exp(-VERTICAL_RATE * stepDt))
			end
			feet = Vector3.new(flat.X, lineY + self._groundOffset, flat.Z)
		end
		dir = Vector3.new(seg.to.X - seg.from.X, 0, seg.to.Z - seg.from.Z)
		self._feet = Vector3.new(flat.X, feet.Y, flat.Z)
	else
		feet = self._feet :: Vector3
		dir = Vector3.zero
	end

	local pos = feet + UP * hip
	local rot: CFrame
	if MeleeTrait and g:GetAttribute("CombatFaceTarget") == true then
		rot = g.CFrame.Rotation
	elseif dir.Magnitude > 0.01 then
		rot = CFrame.lookAt(Vector3.zero, dir)
	else
		rot = g.CFrame.Rotation
	end
	if DEBUG_NPC == g.Name then
		print(string.format("[AgentMover] %s step idx=%d/%d feet=(%.2f, %.2f, %.2f)", g.Name, self.CurrentIndex, #self.Waypoints, feet.X, feet.Y, feet.Z))
	end
	return CFrame.new(pos) * rot, finished
end

-- Called by the stepper after the move that finished the path.
function AgentMover:_arrive()
	if not self.IsMoving then
		return
	end
	self:Stop()
end

function AgentMover:_startPath(waypoints: { any })
	local g = self.Ghost
	self.Waypoints = waypoints
	self.CurrentIndex = 2
	self.IsMoving = true
	self._seg = nil
	self._feet = g.Position - UP * hipOf(g)
	self._groundOffset = 0
	self._probedOffset = 0
	self._acc = 1 / STEP_FPS -- one normal step on the next frame (1 here walked the 0.5 s cap: an 8-stud jump)
	g:SetAttribute("MovementState", "Moving")
	active[self] = true
	ensureStepper()
end

-- Clear, grounded straight line for a short move?
function AgentMover:_shortLineClear(fromFeet: Vector3, toFeet: Vector3): boolean
	ensureFilter()
	local lift = UP * (self._agentRadius + 0.5)
	local from = fromFeet + lift
	local to = toFeet + lift
	if Workspace:Spherecast(from, self._agentRadius, to - from, groundParams) then
		return false
	end
	local len = horizontalDistance(fromFeet, toFeet)
	local steps = math.max(1, math.floor(len / 2))
	for s = 1, steps - 1 do
		local p = fromFeet:Lerp(toFeet, s / steps)
		if not groundBelow(p.X, p.Y, p.Z, PROBE_UP, PROBE_DOWN, self._groundParams) then
			return false
		end
	end
	return true
end

-- ── Public API ───────────────────────────────────────────────────────────────────

-- Walk to TargetPosition (a ground point). Returns false when the goal is ignored as jitter.
function AgentMover:MoveTo(TargetPosition: Vector3, options: { goalRetargetH: number?, goalRetargetBusyH: number? }?): boolean
	local g = self.Ghost
	if not g or not g.Parent then
		return false
	end
	local hip = hipOf(g)
	local startFeet = g.Position - UP * hip

	local dh = if self._lastTargetPos then horizontalDistance(TargetPosition, self._lastTargetPos) else math.huge
	local retargetH = (options and options.goalRetargetH) or self._goalRetargetH
	local retargetBusyH = (options and options.goalRetargetBusyH) or self._goalRetargetBusyH
	local distToGoal = horizontalDistance(startFeet, TargetPosition)

	-- Ignore small goal jitter while already moving and still near the goal.
	if self.IsMoving and self._lastTargetPos and dh < retargetH and distToGoal < retargetH then
		return false
	end
	-- Don't restart a computation unless the goal moved enough.
	if self.IsComputing and self._lastTargetPos and dh < retargetBusyH and distToGoal < retargetBusyH then
		return false
	end

	self._lastTargetPos = TargetPosition
	self:_cancelPathRequest()
	self:_halt()
	self.IsMoving = false
	self.IsComputing = false

	if distToGoal < self._shortGoalNoPathfindStuds and self:_shortLineClear(startFeet, TargetPosition) then
		g:SetAttribute("PathfinderType", "Short")
		PathRouter._countShort()
		self:_startPath({
			{ Position = startFeet, Action = Enum.PathWaypointAction.Walk },
			{ Position = TargetPosition, Action = Enum.PathWaypointAction.Walk },
		})
		AgentEvents.PathStarted:Fire(g, TargetPosition)
		return true
	end

	self.IsComputing = true

	-- One request token per computation; a new MoveTo, Stop or teardown cancels it.
	local request = { Cancelled = false }
	self._pathRequest = request

	local function onResolved(Waypoints)
		if request.Cancelled then return end
		self._pathRequest = nil
		self.IsComputing = false
		if not (self.Ghost and self.Ghost.Parent) then return end
		self:_startPath(Waypoints)
		AgentEvents.PathStarted:Fire(self.Ghost, TargetPosition)
	end

	local function onFailed(err)
		if request.Cancelled then return end
		self._pathRequest = nil
		self.IsComputing = false
		if self.Ghost and self.Ghost.Parent then
			AgentEvents.PathFailed:Fire(self.Ghost, self._lastTargetPos or self.Ghost.Position, tostring(err))
		end
		self:Stop()
	end

	PathcheckingQueue:Add({
		Follower = self,
		StartPos = startFeet,
		TargetPosition = TargetPosition,
		Resolve = onResolved,
		Reject = onFailed,
		IsCancelled = function() return request.Cancelled end,
	})
	return true
end

function AgentMover:GetLastTargetPos(): Vector3?
	return self._lastTargetPos
end

-- Walk these ground points in order, in straight lines, with no pathfinding: for a route the caller
-- already knows is clear (a tourist's walk round a pen). Ground follow still runs. False = nothing to walk.
function AgentMover:FollowRoute(points: { Vector3 }): boolean
	local g = self.Ghost
	if not g or not g.Parent or #points == 0 then
		return false
	end
	self:_cancelPathRequest()
	self:_halt()
	self.IsComputing = false
	local waypoints = { { Position = g.Position - UP * hipOf(g), Action = Enum.PathWaypointAction.Walk } }
	for _, point in ipairs(points) do
		table.insert(waypoints, { Position = point, Action = Enum.PathWaypointAction.Walk })
	end
	local goal = points[#points]
	self._lastTargetPos = goal
	g:SetAttribute("PathfinderType", "Route")
	self:_startPath(waypoints)
	AgentEvents.PathStarted:Fire(g, goal)
	return true
end

-- Ground rays (ground follow, the stop snap, short-move checks) hit ONLY these instances and their
-- descendants, so the agent never steps onto anything else (props, creatures, players). nil = the shared
-- filter: everything solid except agent ghosts.
function AgentMover:SetGroundFilter(include: { Instance }?)
	if include and #include > 0 then
		local params = RaycastParams.new()
		params.FilterType = Enum.RaycastFilterType.Include
		params.FilterDescendantsInstances = include
		self._groundParams = params
	else
		self._groundParams = nil
	end
end

-- Turn a stopped ghost to face along `direction` (flattened). Walking ghosts face where they walk.
function AgentMover:Face(direction: Vector3)
	local g = self.Ghost
	local flat = Vector3.new(direction.X, 0, direction.Z)
	if not g or not g.Parent or self.IsMoving or flat.Magnitude < 1e-3 then
		return
	end
	g.CFrame = CFrame.new(g.Position) * CFrame.lookAt(Vector3.zero, flat)
end

-- This VM's stepper since it started: frames that moved anyone, total and worst seconds.
function AgentMover.GetStepStats(): { Frames: number, Time: number, Max: number }
	return { Frames = stepStats.Frames, Time = stepStats.Time, Max = stepStats.Max }
end

-- Called by the behaviour every worker tick: keeps a melee fighter turned to its target.
function AgentMover:Update(_deltaTime: number)
	local g = self.Ghost
	if MeleeTrait and g and g.Parent and g:GetAttribute("CombatFaceTarget") == true then
		MeleeTrait.ApplyFacingTowardCombatTarget(g)
	end
end

function AgentMover:Stop()
	self:_cancelPathRequest()
	self:_halt()
	self.IsMoving = false
	self.IsComputing = false
	self.Waypoints = {}
	self.CurrentIndex = 1
	self._lastTargetPos = nil

	local g = self.Ghost
	if g and g.Parent then
		g:SetAttribute("MovementState", "Idle")
		self:_groundcast()
	end
end

function AgentMover:_handoffTeardownCore()
	if not self.Ghost then
		return
	end
	local ghost = self.Ghost
	self:_cancelPathRequest()
	self:_halt()
	self.IsMoving = false
	self.IsComputing = false
	self.Waypoints = {}
	self.CurrentIndex = 1
	if self._router then
		self._router:Destroy()
		self._router = nil
	end
	local reg = globalFollowerRegistry()
	if reg[ghost] == self then
		reg[ghost] = nil
	end
	self.Ghost = nil
end

function AgentMover:HandoffTeardown()
	synchronize()
	self:_handoffTeardownCore()
end

function AgentMover:Destroy()
	synchronize()
	self:Stop()
	if self._router then
		self._router:Destroy()
		self._router = nil
	end
	local ghost = self.Ghost
	if ghost then
		local reg = globalFollowerRegistry()
		if reg[ghost] == self then
			reg[ghost] = nil
		end
	end
	self.Ghost = nil
end

return AgentMover
