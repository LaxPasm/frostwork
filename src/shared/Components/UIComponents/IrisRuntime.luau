--!strict
--[[
	IrisRuntime
	====================================================================
	Shared Iris bootstrap for the client.

	Iris.Init may only be called ONCE per client. Multiple features (the F3
	debug suite, the Q command menu, etc.) need to draw with Iris, so this
	module owns the single Init and lets each feature attach its own render
	callback via Connect(). Calling Get()/Connect() repeatedly is safe.
]]

local RunService = game:GetService("RunService")

local FrostworkGui = require(script.Parent.FrostworkGui)
local Packages = script.Parent.Parent.Parent:WaitForChild("Packages")

local IrisRuntime = {}

local _iris: any = nil
local _started = false

-- Ensures Iris is initialized exactly once and returns the singleton.
function IrisRuntime.Get(): any
	if _started then
		return _iris
	end

	_iris = require(Packages:WaitForChild("Iris"))
	local irisLayer = FrostworkGui.GetLayer("Iris")
	_iris.UpdateGlobalConfig({
		UseScreenGUIs = false,
		IgnoreGuiInset = true,
	})
	-- Iris runs its full widget cycle every Heartbeat once started; individual
	-- render callbacks early-out while their own window is closed.
	_iris.Init(irisLayer, RunService.Heartbeat, false)
	-- FIXED 2026-09-19: the flag rises only AFTER init survives. Raising it
	-- first meant one failed init bricked every later press.
	_started = true

	return _iris
end

-- Ensures Iris is running and attaches a per-frame render callback.
function IrisRuntime.Connect(render: (Iris: any) -> ()): any
	local iris = IrisRuntime.Get()
	iris:Connect(render)
	return iris
end

return IrisRuntime
