-- Per-VM table of AgentMover instances, keyed by agent (each worker Actor has its own).
local PathLibrary = setmetatable({}, { __mode = "k" })
return PathLibrary
