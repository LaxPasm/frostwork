--!strict
--!optimize 2
--[[
	ClockSimulation - Shared interval scheduler for Frostwork SimulationService / SimulationController.
	Consolidates periodic 0.2s / 0.25s / 1s / 2s polling callbacks onto a single RunService.Heartbeat
	connection that automatically disconnects when no listeners are active.
]]

local RunService = game:GetService("RunService")

export type IntervalConnection = {
	Connected: boolean,
	Disconnect: (self: IntervalConnection?) -> (),
}

type Listener = {
	interval: number,
	acc: number,
	fn: (dt: number) -> (),
	conn: IntervalConnection,
}

local ClockSimulation = {
	SimulationEnabled = true,
	_initialized = false,
	_hbConn = nil :: RBXScriptConnection?,
	_listeners = {} :: { Listener },
}

local function stepAll(dt: number)
	local list = ClockSimulation._listeners
	local n = #list
	if n == 0 then
		if ClockSimulation._hbConn then
			ClockSimulation._hbConn:Disconnect()
			ClockSimulation._hbConn = nil
		end
		return
	end
	local snapshot = table.clone(list)
	for i = 1, #snapshot do
		local entry = snapshot[i]
		if entry.conn.Connected then
			entry.acc += dt
			if entry.acc >= entry.interval then
				local elapsed = entry.acc
				entry.acc = 0
				local ok, err = pcall(entry.fn, elapsed)
				if not ok then
					warn("[ClockSimulation] Listener error: " .. tostring(err))
				end
			end
		end
	end
end

local function ensureHeartbeat()
	if ClockSimulation._hbConn == nil and #ClockSimulation._listeners > 0 then
		ClockSimulation._hbConn = RunService.Heartbeat:Connect(stepAll)
	end
end

function ClockSimulation:Initialize()
	if self._initialized then
		return
	end
	self._initialized = true
	ensureHeartbeat()
end

function ClockSimulation:OnInterval(intervalSeconds: number, callback: (dt: number) -> ()): IntervalConnection
	local interval = math.max(0.01, tonumber(intervalSeconds) or 1)
	local conn: IntervalConnection
	local entry: Listener
	local function disconnect()
		if not conn.Connected then
			return
		end
		conn.Connected = false
		local list = ClockSimulation._listeners
		local idx = table.find(list, entry)
		if idx then
			table.remove(list, idx)
		end
		if #list == 0 and ClockSimulation._hbConn then
			ClockSimulation._hbConn:Disconnect()
			ClockSimulation._hbConn = nil
		end
	end
	conn = {
		Connected = true,
		Disconnect = disconnect,
	}
	entry = {
		interval = interval,
		acc = 0,
		fn = callback,
		conn = conn,
	}
	table.insert(self._listeners, entry)
	ensureHeartbeat()
	return conn
end

return ClockSimulation
