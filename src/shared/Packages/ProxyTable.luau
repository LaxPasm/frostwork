--!strict

type Connection = {
	Disconnect: (self: Connection) -> (),
}
type Signal<T...> = {
	Connect: (self: Signal<T...>, callback: (T...) -> ()) -> Connection,
	DisconnectAll: (self: Signal<T...>) -> (),
}

type _ConnectionImpl = {
	_signal   : any,
	Callback  : (...any) -> (),
	Disconnect: (self: _ConnectionImpl) -> (),
}
type _SignalImpl = {
	Connections  : { [_ConnectionImpl]: boolean },
	Connect      : (self: _SignalImpl, callback: (...any) -> ()) -> Connection,
	DisconnectAll: (self: _SignalImpl) -> (),
	Fire         : (self: _SignalImpl, ...any) -> (),
}

type Index    = any
type Value    = any
type OldValue = any

export type Proxy<T> = {
	RawData         : T,
	IndexAdded      : Signal<Index, Value>,
	IndexRemoved    : Signal<Index>,
	IndexChanged    : Signal<Index, Value, OldValue>,
	GetValueChanged : (self: Proxy<T>, key: any) -> Signal<Value, OldValue>,
	DestroyProxy    : (self: Proxy<T>) -> (),
} & T

local PROXY_MARKER = {}

local function NewSignal(): _SignalImpl
	local connections: { [_ConnectionImpl]: boolean } = {}
	local signal = {} :: _SignalImpl
	signal.Connections = connections

	signal.Connect = function(_self: _SignalImpl, callback: (...any) -> ()): Connection
		local conn: _ConnectionImpl = {
			_signal  = signal,
			Callback = callback,
			Disconnect = function(self: _ConnectionImpl)
				self._signal.Connections[self] = nil
			end,
		}
		connections[conn] = true
		return conn :: Connection
	end

	signal.DisconnectAll = function(_self: _SignalImpl)
		table.clear(connections)
	end

	signal.Fire = function(_self: _SignalImpl, ...)
		local args = table.pack(...)
		for conn in connections do
			task.spawn(conn.Callback, table.unpack(args, 1, args.n))
		end
	end

	return signal
end

local function IsProxy(value: any): boolean
	if type(value) ~= "table" then return false end
	local mt = getmetatable(value)
	return mt ~= nil and (mt :: any)[PROXY_MARKER] == true
end

local RESERVED: { [string]: boolean } = {
	RawData         = true,
	IndexAdded      = true,
	IndexRemoved    = true,
	IndexChanged    = true,
	GetValueChanged = true,
	DestroyProxy    = true,
}

local function NewProxy<T>(RawData: T, _onDestroy: (() -> ())?): Proxy<T>
	assert(type(RawData) == "table", "RawData is not a table")

	local destroyed           = false
	local childProxies        : { [any]: any }         = {}
	local valueChangedSignals : { [any]: _SignalImpl } = {}

	local function GetKeySignal(key: any): _SignalImpl
		if not valueChangedSignals[key] then
			valueChangedSignals[key] = NewSignal()
		end
		return valueChangedSignals[key]
	end

	local function WrapIfNeeded(value: any, key: any): any
		if type(value) ~= "table" then return nil end
		if IsProxy(value) then
			childProxies[key] = value
			return value
		end
		local proxy = NewProxy(value, function()
			childProxies[key] = nil
		end)
		childProxies[key] = proxy
		return proxy
	end

	local sigAdded   = NewSignal()
	local sigRemoved = NewSignal()
	local sigChanged = NewSignal()

	local Proxy: any

	local function DestroyProxy()
		if destroyed then return end
		destroyed = true
		if _onDestroy then _onDestroy() end
		for _, child in childProxies do
			if not IsProxy(child) then continue end
			child:DestroyProxy()
		end
		table.clear(childProxies)
		for _, sig in valueChangedSignals do
			sig:DisconnectAll()
		end
		table.clear(valueChangedSignals)
		sigAdded:DisconnectAll()
		sigRemoved:DisconnectAll()
		sigChanged:DisconnectAll()
		setmetatable(Proxy, nil)
	end

	Proxy = setmetatable({}, {
		[PROXY_MARKER] = true,

		__index = function(_, key): any
			if key == "RawData"         then return RawData end
			if key == "IndexAdded"      then return sigAdded end
			if key == "IndexRemoved"    then return sigRemoved end
			if key == "IndexChanged"    then return sigChanged end
			if key == "GetValueChanged" then
				return function(_self: any, k: any): _SignalImpl
					return GetKeySignal(k)
				end
			end
			if key == "DestroyProxy" then return DestroyProxy end

			local child = childProxies[key]
			if child then return child end

			local value = (RawData :: any)[key]
			if type(value) == "table" then
				local wrapped = WrapIfNeeded(value, key)
				if wrapped then return wrapped end
			end

			return value
		end,

		__newindex = function(_, key, value)
			if RESERVED[key] then
				error(`Cannot overwrite reserved proxy key: "{key}"`, 2)
			end

			local OldValue = (RawData :: any)[key]
			if OldValue == value then return end
			(RawData :: any)[key] = value

			if OldValue == nil then
				local proxy = WrapIfNeeded(value, key)
				sigAdded:Fire(key, proxy or value)
				local perKey = valueChangedSignals[key]
				if perKey then perKey:Fire(proxy or value, nil) end

			elseif value == nil then
				sigRemoved:Fire(key)
				local perKey = valueChangedSignals[key]
				if perKey then perKey:Fire(nil, OldValue) end
				local c = childProxies[key]
				if c and not IsProxy(c) then
					c:DestroyProxy()
				end
				childProxies[key] = nil

			else
				local c = childProxies[key]
				if c and not IsProxy(c) then
					c:DestroyProxy()
				end
				childProxies[key] = nil
				local proxy = WrapIfNeeded(value, key)
				sigChanged:Fire(key, proxy or value, OldValue)
				local perKey = valueChangedSignals[key]
				if perKey then perKey:Fire(proxy or value, OldValue) end
			end
		end,
	})

	return Proxy :: Proxy<T>
end

return NewProxy :: typeof(NewProxy)
