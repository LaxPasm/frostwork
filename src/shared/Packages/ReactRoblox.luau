--!strict
--[[
	Frostwork Game Framework — ReactRoblox 17 entry point.
	Re-exports @jsdotlua/react-roblox from Packages.ReactLua.ReactRoblox along with RootType.
]]

local ReactLua = script.Parent:WaitForChild("ReactLua")
local ReactRoblox = require(ReactLua:WaitForChild("ReactRoblox")) :: any

export type RootType = {
	render: (self: RootType, children: any) -> (),
	unmount: (self: RootType) -> (),
}

export type ReactRobloxModule = {
	createRoot: (container: Instance, options: { [string]: any }?) -> RootType,
	createLegacyRoot: (container: Instance, options: { [string]: any }?) -> RootType,
	createBlockingRoot: (container: Instance, options: { [string]: any }?) -> RootType,
	createPortal: (children: any, containerInfo: Instance, implementation: any?, key: string?) -> any,
	act: (callback: () -> any) -> any,
	batchedUpdates: <A..., R...>(fn: (A...) -> R..., A...) -> R...,
	Event: { [string]: any },
	Change: { [string]: any },
	Tag: any,
	[string]: any,
}

return ReactRoblox :: ReactRobloxModule
