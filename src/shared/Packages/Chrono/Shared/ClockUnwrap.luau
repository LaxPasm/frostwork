--!native

const CLOCK_SCALE = 10000
const TWO32 = 2 ^ 32
const TWO31 = 2 ^ 31
const CLOCK_WRAP = TWO32 / CLOCK_SCALE

export type State = { lastRaw: number?, offset: number }
export type Store = { [any]: State }

const ClockUnwrap = {}
ClockUnwrap.SCALE = CLOCK_SCALE
ClockUnwrap.WRAP = CLOCK_WRAP

function ClockUnwrap.quantize(seconds: number): number
	return math.floor(seconds * CLOCK_SCALE) % TWO32
end

function ClockUnwrap.new(): State
	return { lastRaw = nil, offset = 0 }
end

-- for u32
function ClockUnwrap.unwrap(state: State, raw: number): number
	raw %= TWO32
	const lastRaw = state.lastRaw
	if lastRaw then
		const diff = (raw - lastRaw) % TWO32
		if diff < TWO31 then
			if raw < lastRaw then
				state.offset += CLOCK_WRAP
			end
			state.lastRaw = raw
		else
			return (lastRaw + state.offset * CLOCK_SCALE - (TWO32 - diff)) / CLOCK_SCALE
		end
	else
		state.lastRaw = raw
	end
	return raw / CLOCK_SCALE + state.offset
end

function ClockUnwrap.unwrapFor(store: Store, key: any, raw: number): number
	local state = store[key]
	if not state then
		state = ClockUnwrap.new()
		store[key] = state
	end
	return ClockUnwrap.unwrap(state, raw)
end

-- FGF 1.16.7: a client's heartbeat clock is whatever number the client sends, and from here it is stored and relayed to every other client.
-- A real client clock is os.clock() on that client (seconds since it started): never negative, never NaN or infinite, and far below
-- MAX_SECONDS (1 billion seconds, 31 years). Anything else is refused. Two heartbeats of one player also cannot be further apart than the
-- time that passed between them on the server (plus HEARTBEAT_SLACK for network delay): see clampStep.
const MAX_SECONDS = 1e9
const HEARTBEAT_SLACK = 10
const HEARTBEAT_RATE = 1.05
ClockUnwrap.MAX_SECONDS = MAX_SECONDS
ClockUnwrap.HEARTBEAT_SLACK = HEARTBEAT_SLACK
ClockUnwrap.HEARTBEAT_RATE = HEARTBEAT_RATE

function ClockUnwrap.isSane(seconds: any): boolean
	return type(seconds) == "number" and seconds == seconds and seconds >= 0 and seconds <= MAX_SECONDS
end

-- A heartbeat clock that follows the one before it: never behind it, and ahead by no more than the server time that passed (HEARTBEAT_RATE
-- for rounding, HEARTBEAT_SLACK for delay in the network). A clock inside that window comes back unchanged.
function ClockUnwrap.clampStep(previous: number, elapsedServerSeconds: number, seconds: number): number
	const highest = previous + math.max(elapsedServerSeconds, 0) * HEARTBEAT_RATE + HEARTBEAT_SLACK
	return math.clamp(seconds, previous, highest)
end

-- True when a state is something the server may relay: a raw u32 and a whole number of wraps, both finite and in range.
function ClockUnwrap.stateIsSane(state: State): boolean
	const raw = state.lastRaw
	const offset = state.offset
	if type(raw) ~= "number" or raw ~= raw or raw < 0 or raw >= TWO32 or raw % 1 ~= 0 then
		return false
	end
	return type(offset) == "number" and offset == offset and offset >= 0 and offset <= MAX_SECONDS + CLOCK_WRAP
end

-- for f64 syncing. nil (and the state is left as it was) when `seconds` is not a sane clock.
function ClockUnwrap.seatFull(state: State, seconds: number): number?
	if not ClockUnwrap.isSane(seconds) then
		return nil
	end
	const scaled = math.floor(seconds * CLOCK_SCALE)
	const raw = scaled % TWO32
	state.lastRaw = raw
	state.offset = (scaled - raw) / CLOCK_SCALE
	return scaled / CLOCK_SCALE
end

function ClockUnwrap.seatFullFor(store: Store, key: any, seconds: number): number?
	local state = store[key]
	if not state then
		state = ClockUnwrap.new()
		store[key] = state
	end
	return ClockUnwrap.seatFull(state, seconds)
end

return ClockUnwrap
