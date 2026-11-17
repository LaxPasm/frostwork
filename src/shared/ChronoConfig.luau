--!strict
--[[
	ChronoConfig - settings for the Chrono package (Packages.Chrono), read by ChronoService (server) and
	ChronoController (client). Both halves apply the SAME settings and entity types before they start Chrono:
	a client that does not know an entity type the server uses draws that entity with the DEFAULT type.

	Settings     Chrono's own options (Chrono.Config.SetConfig). The comments say why FGF's values differ from
	             Chrono's defaults. Chrono locks them at start: change them here, never at runtime.
	EntityTypes  extra entity types (Chrono.Config.RegisterEntityType), on top of Chrono's DEFAULT / WITH_ROT /
	             PLAYER. Fields: TICK_RATE (seconds between snapshots), BUFFER (seconds a client draws behind,
	             0 = Chrono picks it from the measured jitter), NORMAL_TICK_DISTANCE / HALF_TICK_DISTANCE (studs:
	             beyond NORMAL a viewer gets half the rate; a NATIVE entity is never dropped), FULL_ROTATION
	             (send pitch and roll too, default yaw only).
	DriftGuard   server authority for client-owned entities (player characters): ChronoService drops a client's
	             report when it is further than MaxClientDrift + speed x (2 x ping + DriftSlack) studs from where
	             the SERVER has that part. Turn it off only for a game without server authority.
	TrackTag     tag a server Model/BasePart with this and ChronoService tracks it (attribute TypeAttribute picks
	             the entity type, default DEFAULT).
]]

local ChronoConfig = {
	Enabled = true,

	Settings = {
		-- Chrono's default calls the GitHub API from every server start to look for a newer version.
		CHECK_NEW_VERSION = false,
		-- Every character becomes an entity owned by its player (the owning client reports its position).
		PLAYER_REPLICATION = "AUTOMATIC",
		-- Chrono's default lets the owning client kill its character through Chrono's Death remote. Roblox already
		-- replicates deaths, and the server decides them.
		REPLICATE_DEATHS = "NONE",
		-- A server write to a character's root CFrame (PivotTo, a teleport) reaches its owner and every viewer as a
		-- snap. Server-authority movement itself does not fire it (measured: 0 writes in 1.6 s of walking).
		REPLICATE_CFRAME_SETTERS = "PLAYER_ENTITIES",
		WARNING_SEVERITY = "MEDIUM",
		DEFAULT_NORMAL_TICK_DISTANCE = 50,
		DEFAULT_HALF_TICK_DISTANCE = 100,
	} :: { [string]: any },

	EntityTypes = {
		-- Server-moved characters and creatures (an NPC walked with PivotTo or MoveTo): 30 snapshots a second
		-- up close, half that past 150 studs, never dropped.
		-- BUFFER 0.15 (was 0.1), measured by SaF Developer 2 on the real guardian 1 (catch-up run at 120 studs/s, 3 chases per value):
		-- steadiness (relative spread of the 8-frame speed, lower is smoother) 0.387 at 0.10, 0.326 at 0.12, 0.292 at 0.15; mean speed
		-- 129.3 / 125.6 / 121.0 (server 120); a Reset stays ONE frame step (97 studs). Run to run the spread is large, so treat the
		-- trend, not a single figure. It costs 0.05 s more delay before a guardian is drawn where the server has it.
		NPC = {
			TICK_RATE = 1 / 30,
			BUFFER = 0.15,
			NORMAL_TICK_DISTANCE = 150,
			HALF_TICK_DISTANCE = math.huge,
		},
	} :: { [string]: { [string]: any } },

	DriftGuard = true,
	MaxClientDrift = 8,
	DriftSlack = 0.15,

	TrackTag = "ChronoEntity",
	TypeAttribute = "ChronoType",
	-- Set on every model ChronoService tracks (the entity id), so any script can tell it is Chrono-drawn.
	IdAttribute = "ChronoId",
}

-- Applies Settings and EntityTypes to Chrono's Config. Called by ChronoService/ChronoController before Chrono.Start.
function ChronoConfig.Apply(config: any)
	for key, value in pairs(ChronoConfig.Settings) do
		config.SetConfig(key, value)
	end
	for name, entityType in pairs(ChronoConfig.EntityTypes) do
		local copy = table.clone(entityType)
		copy.NAME = name
		config.RegisterEntityType(name, copy)
	end
end

return ChronoConfig
