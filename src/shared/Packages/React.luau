--!strict
--[[
	Frostwork Game Framework — React-Lua 17 entry point.
	Re-exports @jsdotlua/react from Packages.ReactLua.React along with key React types.
]]

local ReactLua = script.Parent:WaitForChild("ReactLua")
local React = require(ReactLua:WaitForChild("React")) :: any

export type Binding<T> = {
	getValue: (self: Binding<T>) -> T,
	map: <U>(self: Binding<T>, predicate: (T) -> U) -> Binding<U>,
}

export type BindingUpdater<T> = (newValue: T) -> ()

export type ReactElement<Props = any, ElementType = any> = {
	type: ElementType,
	props: Props,
	key: any,
	ref: any,
	[string]: any,
}

export type ReactNode = any

export type FC<P = any> = (props: P) -> ReactNode

export type Ref<T = any> = {
	current: T?,
} | ((current: T?) -> ())

export type ReactModule = {
	createElement: (component: any, props: { [any]: any }?, ...any) -> ReactElement<any, any>,
	cloneElement: (element: any, props: { [any]: any }?, ...any) -> ReactElement<any, any>,
	createBinding: <T>(initialValue: T) -> (Binding<T>, BindingUpdater<T>),
	useBinding: <T>(initialValue: T) -> (Binding<T>, BindingUpdater<T>),
	joinBindings: (bindings: { [any]: any }) -> Binding<any>,
	createRef: () -> { current: any },
	forwardRef: (render: (props: any, ref: any) -> ReactNode) -> any,
	createContext: <T>(defaultValue: T) -> any,
	memo: <P>(component: FC<P>, compare: ((prevProps: P, nextProps: P) -> boolean)?) -> FC<P>,
	useState: (initialState: any) -> (any, (newState: any) -> ()),
	useEffect: (effect: () -> ...any, deps: { any }?) -> (),
	useLayoutEffect: (effect: () -> ...any, deps: { any }?) -> (),
	useMemo: <T>(factory: () -> T, deps: { any }?) -> T,
	useCallback: <T>(callback: T, deps: { any }?) -> T,
	useRef: <T>(initialValue: T) -> { current: T },
	useContext: (context: any) -> any,
	useReducer: (reducer: any, initialArg: any, init: any?) -> (any, (action: any) -> ()),
	Fragment: any,
	StrictMode: any,
	Suspense: any,
	Component: any,
	PureComponent: any,
	Children: any,
	None: any,
	Event: { [string]: any },
	Change: { [string]: any },
	Tag: any,
	[string]: any,
}

return React :: ReactModule
