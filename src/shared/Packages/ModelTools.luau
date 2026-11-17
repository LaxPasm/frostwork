local TweenService      = game:GetService("TweenService")
local RunService        = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")
local HttpService       = game:GetService("HttpService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players           = game:GetService("Players")

local ModelTools = {}
ModelTools._cache             = setmetatable({}, { __mode = "k" })
ModelTools._targetCache       = setmetatable({}, { __mode = "k" })
ModelTools._targetConnections = setmetatable({}, { __mode = "k" })
ModelTools._tweenInfoCache        = {}
ModelTools._transparencyGoalCache = {}
ModelTools._activationRemote  = nil

local STATE_ATTRIBUTE      = "ModelTools_State"
local ROOT_STATE_ATTRIBUTE = "ModelTools_HasState"
local REMOTE_EVENT_NAME    = "ModelToolsActivationRequest"

local MODE_DEACTIVATE = "Deactivate"
local MODE_ACTIVATE   = "Activate"
local MODE_FADE_OUT   = "FadeOut"
local MODE_FADE_IN    = "FadeIn"

local HANDLED_CLASS_ORDER = {
	"BasePart", "Decal", "Light", "Beam",
	"ParticleEmitter", "BillboardGui", "SurfaceGui", "ProximityPrompt",
}

-- FGF 1.16.5: the activation remote answers only a model the SERVER switched off (it carries ROOT_STATE_ATTRIBUTE), and every player
-- has a small budget of requests, so one client cannot make the server scan the workspace in a loop. A client that fades in or
-- activates a few models at a time never notices the budget.
-- FGF 1.16.6: see activationBuckets and ModelTools.ActivationAuthorizer below.
local ACTIVATION_BURST             = 30 -- requests one player may send at once
local ACTIVATION_REFILL_PER_SECOND = 10 -- and how many requests come back every second

local GatherTargets

-- ── Helpers ──────────────────────────────────────────────────────────────────

-- FGF 1.16.6: the budgets are keyed by UserId in a plain table and removed when the player leaves. A weak Player key can be dropped if
-- Roblox recycles the Instance wrapper, which would hand that player a fresh budget.
local activationBuckets: { [number]: { tokens: number, at: number } } = {}

-- A server script may set ModelTools.ActivationAuthorizer = function(player: Player, root: Instance): boolean to decide which client
-- activations are allowed, after the checks below. Not set (nil): every request that passes them is allowed, as in 1.16.5. Anything
-- that is not a function, an error, or an answer other than true means no.
ModelTools.ActivationAuthorizer = nil

local function TakeActivationToken(player: Player): boolean
	local now    = os.clock()
	local bucket = activationBuckets[player.UserId]
	if not bucket then
		bucket = { tokens = ACTIVATION_BURST, at = now }
		activationBuckets[player.UserId] = bucket
	end
	bucket.tokens = math.min(ACTIVATION_BURST, bucket.tokens + (now - bucket.at) * ACTIVATION_REFILL_PER_SECOND)
	bucket.at     = now
	if bucket.tokens < 1 then
		return false
	end
	bucket.tokens -= 1
	return true
end

local function IsActivationRequestValid(root: any): boolean
	return typeof(root) == "Instance"
		and (root:IsA("Model") or root:IsA("BasePart"))
		and root:GetAttribute(ROOT_STATE_ATTRIBUTE) == true
end

local function IsActivationAllowed(player: Player, root: Instance): boolean
	local authorizer = ModelTools.ActivationAuthorizer
	if authorizer == nil then
		return true
	end
	if type(authorizer) ~= "function" then
		return false
	end
	local ok, allowed = pcall(authorizer, player, root)
	return ok and allowed == true
end

local function GetActivationRemote(): RemoteEvent?
	if ModelTools._activationRemote then
		return ModelTools._activationRemote
	end

	local remote
	if RunService:IsServer() then
		remote = ReplicatedStorage:FindFirstChild(REMOTE_EVENT_NAME)
		if not remote then
			remote = Instance.new("RemoteEvent")
			remote.Name   = REMOTE_EVENT_NAME
			remote.Parent = ReplicatedStorage
		end
		remote.OnServerEvent:Connect(function(player, root)
			if TakeActivationToken(player) and IsActivationRequestValid(root) and IsActivationAllowed(player, root) then
				ModelTools:ActivateModel(root)
			end
		end)
		Players.PlayerRemoving:Connect(function(player)
			activationBuckets[player.UserId] = nil
		end)
	else
		remote = ReplicatedStorage:FindFirstChild(REMOTE_EVENT_NAME)
			or ReplicatedStorage:WaitForChild(REMOTE_EVENT_NAME, 2)
	end

	ModelTools._activationRemote = remote
	return remote
end

local function GetTweenInfo(duration: number): TweenInfo
	if not ModelTools._tweenInfoCache[duration] then
		ModelTools._tweenInfoCache[duration] = TweenInfo.new(duration)
	end
	return ModelTools._tweenInfoCache[duration]
end

local function GetTransparencyGoal(transparency: number): { Transparency: number }
	if not ModelTools._transparencyGoalCache[transparency] then
		ModelTools._transparencyGoalCache[transparency] = table.freeze({ Transparency = transparency })
	end
	return ModelTools._transparencyGoalCache[transparency]
end

local function StoreReplicatedState(root: Instance, partStates)
	if not RunService:IsServer() then return end
	for inst, props in pairs(partStates) do
		local ok, encoded = pcall(HttpService.JSONEncode, HttpService, props)
		if ok then
			-- SetAttribute silently ignored if value exceeds engine string limit;
			-- in-memory cache (_cache) is the authoritative path for server usage.
			pcall(inst.SetAttribute, inst, STATE_ATTRIBUTE, encoded)
		else
			warn("ModelTools: Failed to encode state for", inst)
		end
	end
	root:SetAttribute(ROOT_STATE_ATTRIBUTE, true)
end

local function ClearReplicatedState(root: Instance, partStates)
	if not RunService:IsServer() then return end
	for inst in pairs(partStates) do
		inst:SetAttribute(STATE_ATTRIBUTE, nil)
	end
	root:SetAttribute(ROOT_STATE_ATTRIBUTE, nil)
end

local function HydrateCacheFromAttributes(root: Instance)
	local partStates = {}
	local found = false
	for _, inst in ipairs(GatherTargets(root)) do
		local encoded = inst:GetAttribute(STATE_ATTRIBUTE)
		if typeof(encoded) == "string" then
			local ok, decoded = pcall(HttpService.JSONDecode, HttpService, encoded)
			if ok and type(decoded) == "table" then
				partStates[inst] = decoded
				found = true
			end
		end
	end
	if found then
		ModelTools._cache[root] = partStates
		return partStates
	end
end

-- Tween transparency if tweenInfo + goal are present, otherwise set directly.
local function TweenOrSetTransparency(inst, tweenInfo, goal, fallback)
	if tweenInfo and goal then
		TweenService:Create(inst, tweenInfo, goal):Play()
	else
		inst.Transparency = fallback
	end
end

if RunService:IsServer() then
	GetActivationRemote()
end

-- ── Target gathering ─────────────────────────────────────────────────────────

GatherTargets = function(root: Instance): { Instance }
	local cached = ModelTools._targetCache[root]
	if cached then return cached end

	if not root:IsA("Model") and not root:IsA("BasePart") then
		error("ModelTools: expected Model or BasePart, got " .. root.ClassName)
	end

	local list = {}
	local function Collect(inst: Instance)
		for _, className in ipairs(HANDLED_CLASS_ORDER) do
			if inst:IsA(className) then
				list[#list + 1] = inst
				break
			end
		end
	end

	if root:IsA("BasePart") then Collect(root) end
	for _, desc in ipairs(root:GetDescendants()) do Collect(desc) end

	local connections = {}
	local function Invalidate()
		ModelTools._targetCache[root] = nil
		local stored = ModelTools._targetConnections[root]
		ModelTools._targetConnections[root] = nil
		for _, conn in ipairs(stored or connections) do
			conn:Disconnect()
		end
	end

	connections[#connections + 1] = root.DescendantAdded:Connect(Invalidate)
	connections[#connections + 1] = root.DescendantRemoving:Connect(Invalidate)
	if root:IsA("BasePart") then
		connections[#connections + 1] = root.ChildAdded:Connect(Invalidate)
		connections[#connections + 1] = root.ChildRemoved:Connect(Invalidate)
	end

	ModelTools._targetConnections[root] = connections
	ModelTools._targetCache[root] = list
	return list
end

-- ── Class handlers ───────────────────────────────────────────────────────────

local CLASS_HANDLERS = {}

do
	CLASS_HANDLERS.BasePart = {
		capture = function(inst: BasePart)
			return {
				CanCollide   = inst.CanCollide,
				CanTouch     = inst.CanTouch,
				CanQuery     = inst.CanQuery,
				CastShadow   = inst.CastShadow,
				Transparency = inst.Transparency,
			}
		end,
		mutate = function(inst: BasePart, props, mode, ctx)
			if mode == MODE_DEACTIVATE or mode == MODE_FADE_OUT then
				if ctx.disableCollisions then inst.CanCollide = false end
				if ctx.disableTouch      then inst.CanTouch   = false end
				if ctx.disableQuery      then inst.CanQuery    = false end
				if ctx.disableShadows    then inst.CastShadow  = false end
				TweenOrSetTransparency(
					inst,
					mode == MODE_FADE_OUT and ctx.tweenInfo or nil,
					ctx.transparencyGoal,
					ctx.targetTransparency or inst.Transparency
				)
			elseif mode == MODE_ACTIVATE then
				inst.CanCollide   = props.CanCollide
				inst.CanTouch     = props.CanTouch
				inst.CanQuery     = props.CanQuery
				inst.CastShadow   = props.CastShadow
				inst.Transparency = props.Transparency
			elseif mode == MODE_FADE_IN then
				inst.CanCollide = props.CanCollide
				inst.CanTouch   = props.CanTouch
				inst.CanQuery   = props.CanQuery
				inst.CastShadow = props.CastShadow
				TweenOrSetTransparency(inst, ctx.tweenInfo, GetTransparencyGoal(props.Transparency), props.Transparency)
			end
		end,
	}

	CLASS_HANDLERS.Decal = {
		capture = function(inst) return { Transparency = inst.Transparency } end,
		mutate  = function(inst, props, mode, ctx)
			if mode == MODE_DEACTIVATE then
				inst.Transparency = ctx.targetTransparency or inst.Transparency
			elseif mode == MODE_FADE_OUT then
				TweenOrSetTransparency(inst, ctx.tweenInfo, ctx.transparencyGoal, ctx.targetTransparency or inst.Transparency)
			elseif mode == MODE_ACTIVATE then
				inst.Transparency = props.Transparency
			elseif mode == MODE_FADE_IN then
				TweenOrSetTransparency(inst, ctx.tweenInfo, GetTransparencyGoal(props.Transparency), props.Transparency)
			end
		end,
	}

	local EnabledHandler = {
		capture = function(inst) return { Enabled = inst.Enabled } end,
		mutate  = function(inst, props, mode)
			if mode == MODE_DEACTIVATE or mode == MODE_FADE_OUT then
				inst.Enabled = false
			elseif mode == MODE_ACTIVATE or mode == MODE_FADE_IN then
				inst.Enabled = props.Enabled
			end
		end,
	}

	for _, className in ipairs({ "Light", "Beam", "ParticleEmitter", "BillboardGui", "SurfaceGui", "ProximityPrompt" }) do
		CLASS_HANDLERS[className] = EnabledHandler
	end
end

local function GetHandler(inst)
	for _, className in ipairs(HANDLED_CLASS_ORDER) do
		if CLASS_HANDLERS[className] and inst:IsA(className) then
			return CLASS_HANDLERS[className]
		end
	end
end

-- ── State capture / apply ────────────────────────────────────────────────────

local function CaptureAndMutateState(root: Instance, mode: string, ctx)
	ctx = ctx or {}
	local partStates = {}
	for _, inst in ipairs(GatherTargets(root)) do
		local handler = GetHandler(inst)
		if handler then
			local props = handler.capture(inst)
			if props then
				partStates[inst] = props
				handler.mutate(inst, props, mode, ctx)
			end
		end
	end
	return partStates
end

local function ApplyState(partStates, mode: string, ctx)
	ctx = ctx or {}
	for inst, props in pairs(partStates) do
		if inst and inst.Parent then
			local handler = GetHandler(inst)
			if handler then
				handler.mutate(inst, props, mode, ctx)
			end
		end
	end
end

local function ParseOptions(options)
	return {
		disableCollisions  = options.DisableCollisions ~= false,
		disableTouch       = options.DisableTouch      ~= false,
		disableQuery       = options.DisableQuery       ~= false,
		disableShadows     = options.DisableShadows     ~= false,
		targetTransparency = options.Transparency or 1,
	}
end

-- ── Public API ───────────────────────────────────────────────────────────────

function ModelTools:DeactivateModel(root, options)
	assert(typeof(root) == "Instance", "ModelTools:DeactivateModel expects an Instance")
	if ModelTools._cache[root] then return end

	local ctx = ParseOptions(options or {})
	local partStates = CaptureAndMutateState(root, MODE_DEACTIVATE, ctx)
	ModelTools._cache[root] = partStates
	StoreReplicatedState(root, partStates)
end

function ModelTools:ActivateModel(root)
	assert(typeof(root) == "Instance", "ModelTools:ActivateModel expects an Instance")
	local partStates = ModelTools._cache[root] or HydrateCacheFromAttributes(root)
	if not partStates then return end

	if RunService:IsClient() and root:GetAttribute(ROOT_STATE_ATTRIBUTE) == true then
		local remote = GetActivationRemote()
		if remote then remote:FireServer(root) end
	end

	ApplyState(partStates, MODE_ACTIVATE)
	ModelTools._cache[root] = nil
	ClearReplicatedState(root, partStates)
end

function ModelTools:FadeOutModel(root, duration, options)
	if RunService:IsServer() then
		warn("ModelTools: FadeOutModel cannot be called from the server.")
		return
	end
	assert(type(duration) == "number" and duration > 0, "ModelTools:FadeOutModel expects a positive duration")
	if ModelTools._cache[root] then
		warn("ModelTools:FadeOutModel called on an already cached model", root)
		return
	end

	local ctx = ParseOptions(options or {})
	ctx.tweenInfo        = GetTweenInfo(duration)
	ctx.transparencyGoal = GetTransparencyGoal(ctx.targetTransparency)
	ModelTools._cache[root] = CaptureAndMutateState(root, MODE_FADE_OUT, ctx)
end

function ModelTools:FadeInModel(root, duration)
	if RunService:IsServer() then
		warn("ModelTools: FadeInModel cannot be called from the server.")
		return
	end
	assert(typeof(root) == "Instance", "ModelTools:FadeInModel expects an Instance")

	local partStates = ModelTools._cache[root] or HydrateCacheFromAttributes(root)
	if not partStates then
		warn("ModelTools: No cached state found for:", root)
		return
	end

	local remote = GetActivationRemote()
	if remote and root:GetAttribute(ROOT_STATE_ATTRIBUTE) == true then
		remote:FireServer(root)
	end

	ApplyState(partStates, MODE_FADE_IN, { tweenInfo = GetTweenInfo(duration) })
	task.delay(duration, function() ModelTools._cache[root] = nil end)
end

function ModelTools:IsDeactivated(root)
	return ModelTools._cache[root] ~= nil
		or (typeof(root) == "Instance" and root:GetAttribute(ROOT_STATE_ATTRIBUTE) == true)
end

function ModelTools:ClearCache()
	for root, partStates in pairs(ModelTools._cache) do
		ClearReplicatedState(root, partStates)
	end
	for _, connList in pairs(ModelTools._targetConnections) do
		for _, conn in ipairs(connList) do
			conn:Disconnect()
		end
	end
	ModelTools._cache             = setmetatable({}, { __mode = "k" })
	ModelTools._targetCache       = setmetatable({}, { __mode = "k" })
	ModelTools._targetConnections = setmetatable({}, { __mode = "k" })
end

if RunService:IsServer() then
	for _, item in ipairs(CollectionService:GetTagged("DeactivateOnStartup")) do
		ModelTools:DeactivateModel(item)
		item:RemoveTag("DeactivateOnStartup")
	end
end

return ModelTools
