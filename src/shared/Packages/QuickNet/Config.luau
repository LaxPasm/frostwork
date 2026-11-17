--[[
	QuickNet v0.3.5 tunables.

	VALUES RESTORED 2026-09-24 to the v0.3.0 production constants the framework
	shipped with. The file as downloaded carried author defaults that would
	have silently changed network posture: DebugMode on, a 100x larger packet
	cap, a halved default rate limit, and 4x smaller client buffer. This file
	is now the knob location - change numbers HERE, never in the module body.

	MaxPacketSize and MaxCallsPerFrame cap ONE packet (one frame of calls) the
	SERVER receives from a client; nothing the server sends is limited by them.
	2026-10-29 lowered from 50000 / 100000: the largest real packet is a
	SellRequest of 100 ids (about 3.7 KB, 6.5 KB at the 64-character id cap),
	and a real client sends a dozen calls in a frame at most (a settings bundle
	is 10). Raise them deliberately, not by accident.
	DefaultRateLimit throttles events without their own SetRateLimit; every
	client->server event in NetworkBridge sets one explicitly, so this is a
	backstop only.
]]

local Config = {
	DebugMode = false,
	DefaultRateLimit = {Max = 120, Time = 1},
	DefaultResponseTimeout = 10,
	MaxCallsPerFrame = 512,
	MaxPacketSize = 16384,
	ClientAllocationSize = 20000000,
	ServerAllocationSize = 2000000,
}

return Config