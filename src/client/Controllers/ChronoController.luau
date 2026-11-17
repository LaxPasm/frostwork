--!strict
--[[
	ChronoController - starts the CLIENT half of Chrono (Packages.Chrono). See ChronoService for what Chrono does
	and what FGF uses it for; settings come from Frostwork Storage > ChronoConfig.

	Once started, Chrono runs by itself on this client: it reports the local character's CFrame (when
	PLAYER_REPLICATION is "AUTOMATIC") and draws every other entity (other players' characters, models the server
	tracks) interpolated a short buffer in the past. Nothing here needs calling for that.

	Do not move a Chrono-drawn model from another client script: Chrono writes its PrimaryPart every frame.
	:IsChronoDrawn(model) tells you (server-tracked models carry the attribute ChronoConfig.IdAttribute,
	"ChronoId").

	API:
	  :IsRunning() -> boolean    :GetEntity(modelOrPlayer) -> entity?    :IsChronoDrawn(model) -> boolean
	  :GetStats() -> table       .Chrono   the package itself
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local FrostworkStorage = ReplicatedStorage:WaitForChild("Frostwork Storage")
local ChronoConfig = require(FrostworkStorage:WaitForChild("ChronoConfig"))

local Chrono: any = nil

local ChronoController = {
	Category = "Controllers",
	-- Highest in the framework, like ChronoService: started before anything could ask for an entity.
	Priority = 1000,
	Chrono = nil :: any,
	_running = false,
}

function ChronoController:Init()
	if not ChronoConfig.Enabled then
		return
	end
	Chrono = require(FrostworkStorage:WaitForChild("Packages"):WaitForChild("Chrono"))
	self.Chrono = Chrono
	ChronoConfig.Apply(Chrono.Config)
	Chrono.Start()
	self._running = true
end

function ChronoController:IsRunning(): boolean
	return self._running
end

function ChronoController:GetEntity(target: Instance): any
	if not self._running then
		return nil
	end
	if target:IsA("Player") then
		return Chrono.Holder.GetEntityFromPlayer(target)
	end
	local player = Players:GetPlayerFromCharacter(target)
	if player then
		local entity = Chrono.Holder.GetEntityFromPlayer(player)
		if entity and entity.model == target then
			return entity
		end
	end
	local id = target:GetAttribute(ChronoConfig.IdAttribute)
	if typeof(id) == "number" then
		return Chrono.Holder.GetEntityFromId(id)
	end
	return nil
end

function ChronoController:IsChronoDrawn(model: Instance): boolean
	return self:GetEntity(model) ~= nil
end

function ChronoController:GetStats()
	local client = if self._running then Chrono.Stats.CLIENT else {}
	return {
		running = self._running,
		entities = client.TOTAL_CLIENT_ENTITIES or 0,
		movedThisFrame = client.ENTITIES_MOVED_THIS_FRAME or 0,
		bytesReceivedPerSec = client.BYTES_RECEIVED_PER_SEC or 0,
		avgInterpolationMs = client.AVG_INTERPOLATION_TIME_MS or 0,
	}
end

return ChronoController
