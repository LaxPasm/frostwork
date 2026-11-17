--!strict

-- // Game Services Import
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

-- // Packages Import
local Packages = ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("Packages")
local Registry = require(Packages:WaitForChild("Registry"))

local Simulations = ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("Simulations")

-- The side is known when this module loads, so GetService/GetController work from ANY module's Init or Start,
-- whatever its Priority. (Before 1.10.0 it was set only by InitializeSimulations, which SimulationService runs
-- last at Priority 0, so both returned nil, silently, during every other module's Init.)
local RegistryUtil = {
    Category = "Frostwork Storage",
    _registry = Registry :: typeof(Registry), -- the Registry module returns its one shared instance
    _runContext = (if RunService:IsServer() then "Server" else "Client") :: string?
}

-- // Internal Functions
local function CheckContext(context: string)
    return RegistryUtil._runContext == context
end

-- // Initialization
function RegistryUtil:Init(registry: typeof(Registry), _path: string)
    self._registry = registry
end

-- // Client API
function RegistryUtil:GetController(name: string)
    if not CheckContext("Client") then
        return nil
    end
    return self._registry:Get(name)
end

function RegistryUtil:TryGetController(name: string)
    if not CheckContext("Client") then
        return nil
    end
    return self._registry:TryGet(name)
end

-- // Server API
function RegistryUtil:GetService(name: string)
    if not CheckContext("Server") then
        return nil
    end
    return self._registry:Get(name)
end

function RegistryUtil:TryGetService(name: string)
    if not CheckContext("Server") then
        return nil
    end
    return self._registry:TryGet(name)
end

-- // Shared API
function RegistryUtil:GetSimulation(name: string)
    local Simulations = ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("Simulations")
    local simulation = Simulations:FindFirstChild(name)
    if simulation and simulation:IsA("ModuleScript") then
        return require(simulation)
    end
    return nil
end

function RegistryUtil:InitializeSimulations(RunContext:string)
    local RegistryCache = ReplicatedStorage:WaitForChild("Frostwork Storage"):WaitForChild("RegistryCache")

    RegistryUtil._runContext = RunContext
	
    if RegistryCache:FindFirstChild(RunContext.."_Bootstrapped") then
        return
    end

    local Bootstrapped = Instance.new("BoolValue", RegistryCache)
    Bootstrapped.Name = RunContext.."_Bootstrapped"
    Bootstrapped.Value = true

    local initCount = 0
    -- Any depth under Simulations (FGF 1.10; it used to be direct children only, so a simulation filed in a
    -- subfolder never started). A simulation's own helper modules must not end in "Simulation".
    for _, Simulation in ipairs(Simulations:GetDescendants()) do
        if Simulation:IsA("ModuleScript") and Simulation.Name:match("Simulation$") then
            local SimulationModule = require(Simulation)

            if not SimulationModule.SimulationEnabled then
                continue
            end

            SimulationModule:Initialize()
            initCount += 1
        end
    end
    print("[RegistryUtil] Initialized " .. initCount .. " simulations on " .. RunContext)
end

return RegistryUtil
