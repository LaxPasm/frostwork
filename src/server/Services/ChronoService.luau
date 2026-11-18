--!strict
--[[
	ChronoService - starts Chrono (Packages.Chrono, a CFrame replication library) on the server, and is the one
	place game code asks it to replicate something. Its client half is ChronoController; both read
	Frostwork Storage > ChronoConfig.

	WHAT CHRONO DOES. It sends the CFrame of "entities" (a Model or a BasePart) at a fixed tick rate over its OWN
	remotes (Packages.Chrono.Shared.Remotes: the one allowed exception to "every remote is declared in
	NetworkBridge"), throttled by distance, and every client draws each entity a short buffer in the past,
	interpolated between snapshots. Roblox still replicates the model itself (Chrono's NATIVE mode): Chrono only
	decides where a client DRAWS its PrimaryPart.

	PLAYERS (ChronoConfig.Settings.PLAYER_REPLICATION = "AUTOMATIC"). Every character becomes an entity owned by
	its player: the owning client reports its root CFrame up to 20 times a second (only while it moves) and
	everyone else draws the character from those reports. SERVER AUTHORITY STAYS: under
	Workspace.AuthorityMode = Server, Chrono's SetNetworkOwner call is refused (measured), the server still
	simulates the character, and hits, catches and zones use the server's position. DRIFT GUARD drops any report
	further than ChronoConfig.MaxClientDrift + speed x (2 x ping + DriftSlack) studs from where the server has
	that part, so a cheater can only nudge where other players DRAW them, never where they are. A server
	PivotTo of a character reaches everyone as a snap (REPLICATE_CFRAME_SETTERS).

	SERVER-OWNED MODELS (NPCs, guardians, moving platforms): :Track(model, typeName?) or tag the model
	ChronoConfig.TrackTag ("ChronoEntity") with an optional ChronoConfig.TypeAttribute ("ChronoType"). Keep moving
	it on the server as before (PivotTo or physics): Chrono samples its PrimaryPart every tick. A client moves
	ONLY that part, so the model must be one rigid assembly rooted at it. weldParts = true (or the attribute
	ChronoWeld = true on a tagged model) welds every loose part to the PrimaryPart AND, when the PrimaryPart is
	anchored, unanchors that part: an anchored part never follows a weld (measured), and the anchored root
	still holds the whole model in place. Use :Teleport for jumps, so clients snap instead of sliding. A tracked
	model gets the attribute ChronoConfig.IdAttribute ("ChronoId"): a client script that also moves models (a
	smoother, a tween) must leave those alone.

	PAUSE (:SetPaused). A paused entity is drawn by Roblox's own replication again. Use it while something the
	root CFrame cannot describe is happening (a ragdoll: the limbs are simulated separately, so a game's
	knockdown code pauses the body while it is down and resumes it on get-up).

	API:
	  :IsRunning() -> boolean
	  :Track(model, typeName?, weldParts?) -> entity?    :Untrack(model) -> boolean    :IsTracked(model) -> boolean
	  :Teleport(modelOrPlayer, cframe)    :SetPaused(modelOrPlayer, paused)
	  :GetEntity(modelOrPlayer) -> entity?    :GetStats() -> table
	  .Chrono   the package (Entity, Config, Events, ReplicationRules, Stats ...) for anything not wrapped here.
]]

local Players = game:GetService("Players")
local CollectionService = game:GetService("CollectionService")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local Registry = require(FrostworkStorage:WaitForChild("Packages"):WaitForChild("Registry"))
local ChronoConfig = require(FrostworkStorage:WaitForChild("ChronoConfig"))

-- Required lazily in Init, so a game with ChronoConfig.Enabled = false never loads the package.
local Chrono: any = nil

type Tracked = { entity: any, conn: RBXScriptConnection }

local ChronoService = {
	Category = "Services",
	-- Highest in the framework: Chrono must be started before any other service's Init/Start can track a model.
	Priority = 1000,
	Chrono = nil :: any,
	_running = false,
	_tracked = setmetatable({}, { __mode = "k" }) :: { [Instance]: Tracked },
	_warned = {} :: { [string]: boolean },
	_stats = { tracked = 0, untracked = 0, driftBlocked = 0, driftMax = 0 },
}

local function warnOnce(self: any, key: string, msg: string)
	if self._warned[key] then
		return
	end
	self._warned[key] = true
	warn("[ChronoService] " .. msg)
end

local function rootOf(model: Instance): BasePart?
	if model:IsA("BasePart") then
		return model
	elseif model:IsA("Model") then
		return model.PrimaryPart
	end
	return nil
end

function ChronoService:Init()
	if not ChronoConfig.Enabled then
		return
	end
	Chrono = require(FrostworkStorage.Packages:WaitForChild("Chrono"))
	self.Chrono = Chrono
	ChronoConfig.Apply(Chrono.Config)
	Chrono.Start()
	self._running = true

	if ChronoConfig.DriftGuard then
		Chrono.ServerReceiver.RegisterMiddleMan("FGF_DriftGuard", 100, function(player: Player, entity: any, cframe: CFrame)
			local part = Chrono.Entity.GetPrimaryPart(entity)
			if not part then
				return false
			end
			local drift = (cframe.Position - part.Position).Magnitude
			local speed = part.AssemblyLinearVelocity.Magnitude
			local ping = math.max(player:GetNetworkPing(), 0)
			local allowed = ChronoConfig.MaxClientDrift + speed * (2 * ping + ChronoConfig.DriftSlack)
			if drift > allowed then
				self._stats.driftBlocked += 1
				if drift > self._stats.driftMax then
					self._stats.driftMax = drift
				end
				return true
			end
			return false
		end)
	end
end

function ChronoService:Start()
	if not self._running then
		return
	end
	local maid = Registry:GetMaid(self)
	local tag = ChronoConfig.TrackTag
	local function fromTag(instance: Instance)
		if instance:IsDescendantOf(Workspace) then
			local typeName = instance:GetAttribute(ChronoConfig.TypeAttribute)
			self:Track(instance, if typeof(typeName) == "string" then typeName else nil, instance:GetAttribute("ChronoWeld") == true)
		end
	end
	maid:Track(CollectionService:GetInstanceAddedSignal(tag):Connect(fromTag))
	maid:Track(CollectionService:GetInstanceRemovedSignal(tag):Connect(function(instance: Instance)
		self:Untrack(instance)
	end))
	for _, instance in ipairs(CollectionService:GetTagged(tag)) do
		fromTag(instance)
	end
end

function ChronoService:IsRunning(): boolean
	return self._running
end

function ChronoService:Track(model: Instance, typeName: string?, weldParts: boolean?): any
	if not self._running then
		warnOnce(self, "notRunning", "Track called but Chrono is not running (ChronoConfig.Enabled = false?)")
		return nil
	end
	local existing = self._tracked[model]
	if existing then
		return existing.entity
	end
	local root = rootOf(model)
	if not root or not model:IsDescendantOf(Workspace) then
		warn("[ChronoService] Track: " .. model:GetFullName() .. " needs a PrimaryPart and must be in Workspace")
		return nil
	end
	if typeName and not Chrono.Config._EntityConfigs[typeName] then
		warn("[ChronoService] Track: unknown entity type " .. typeName .. " (add it to ChronoConfig.EntityTypes); using DEFAULT")
		typeName = nil
	end
	if model:IsA("Model") then
		-- "Rigid" = same assembly as the root. An ANCHORED part is always its own assembly root, even when welded
		-- (measured: a welded anchored part does not follow a CFrame write on its partner), so welding alone is
		-- not enough: the loose part is unanchored too. The root stays anchored, which keeps the whole model
		-- anchored, so nothing falls.
		local loose = 0
		for _, d in ipairs(model:GetDescendants()) do
			if d:IsA("BasePart") and d ~= root and d.AssemblyRootPart ~= root.AssemblyRootPart then
				if weldParts then
					local weld = Instance.new("WeldConstraint")
					weld.Name = "ChronoWeld"
					weld.Part0 = root
					weld.Part1 = d
					weld.Parent = d
					if root.Anchored then
						d.Anchored = false
					end
				else
					loose += 1
				end
			end
		end
		if loose > 0 then
			warn(("[ChronoService] Track: %d part(s) of %s are not rigidly attached to its PrimaryPart (unwelded, or anchored); clients will move only the PrimaryPart (pass weldParts = true)"):format(loose, model:GetFullName()))
		end
	end

	local entity = Chrono.Entity.new(typeName or "DEFAULT", model)
	model:SetAttribute(ChronoConfig.IdAttribute, entity.id)
	local conn = model.AncestryChanged:Connect(function()
		if not model:IsDescendantOf(Workspace) then
			self:Untrack(model)
		end
	end)
	self._tracked[model] = { entity = entity, conn = conn }
	self._stats.tracked += 1
	return entity
end

function ChronoService:Untrack(model: Instance): boolean
	local rec = self._tracked[model]
	if not rec then
		return false
	end
	self._tracked[model] = nil
	rec.conn:Disconnect()
	pcall(function()
		model:SetAttribute(ChronoConfig.IdAttribute, nil)
	end)
	self._stats.untracked += 1
	local entity = rec.entity
	if entity.destroyed then
		return true
	end
	-- Chrono's Entity.Destroy destroys the model on the server and parks a NATIVE model at y = 1e6 on every
	-- client. Detach the model first (keeping it), and destroy the entity only once clients have heard that:
	-- a removal and a model change sent in the same frame arrive removal-first.
	Chrono.Entity.SetModel(entity, nil, nil, true)
	task.delay(0.5, function()
		if not entity.destroyed then
			Chrono.Entity.Destroy(entity)
		end
	end)
	return true
end

function ChronoService:IsTracked(model: Instance): boolean
	return self._tracked[model] ~= nil
end

function ChronoService:GetEntity(target: Instance): any
	if not self._running then
		return nil
	end
	if target:IsA("Player") then
		return Chrono.Holder.GetEntityFromPlayer(target)
	end
	local rec = self._tracked[target]
	if rec then
		return rec.entity
	end
	local player = Players:GetPlayerFromCharacter(target)
	if player then
		local entity = Chrono.Holder.GetEntityFromPlayer(player)
		if entity and entity.model == target then
			return entity
		end
	end
	return nil
end

-- Moves the model (or the player's character) and makes every client snap to it instead of sliding. A plain
-- PivotTo of a CHARACTER snaps too (ChronoConfig REPLICATE_CFRAME_SETTERS); a plain PivotTo of a tracked model is
-- interpolated from the old spot to the new one over one tick (a fast slide).
function ChronoService:Teleport(target: Instance, cframe: CFrame)
	local model: Instance? = if target:IsA("Player") then target.Character else target
	if not model then
		return
	end
	if model:IsA("Model") then
		model:PivotTo(cframe)
	elseif model:IsA("BasePart") then
		model.CFrame = cframe
	end
	-- Chrono stores the PRIMARY PART's CFrame, which is not the pivot when the model has a pivot offset. For a
	-- character Chrono's setter hook then sees the same CFrame and does nothing more.
	local entity = self:GetEntity(model)
	local root = rootOf(model)
	if entity and not entity.destroyed and root then
		Chrono.Entity.SetCFrame(entity, root.CFrame)
	end
end

function ChronoService:SetPaused(target: Instance, paused: boolean)
	local entity = self:GetEntity(target)
	if not entity or entity.destroyed then
		return
	end
	if paused then
		Chrono.Entity.PauseReplication(entity)
	else
		Chrono.Entity.ResumeReplication(entity)
	end
end

function ChronoService:GetStats()
	local players = 0
	if self._running then
		for _ in pairs(Chrono.Holder._playerChars) do
			players += 1
		end
	end
	local trackedNow = 0
	for _ in pairs(self._tracked) do
		trackedNow += 1
	end
	local server = if self._running then Chrono.Stats.SERVER else {}
	return {
		running = self._running,
		players = players,
		tracked = trackedNow,
		trackedTotal = self._stats.tracked,
		untracked = self._stats.untracked,
		driftBlocked = self._stats.driftBlocked,
		driftMax = self._stats.driftMax,
		bytesSentPerSec = server.BYTES_SENT_PER_SEC or 0,
		bytesReceivedPerSec = server.BYTES_RECEIVED_PER_SEC or 0,
		entities = server.NUMBER_OF_ENTITIES or 0,
	}
end

return ChronoService
