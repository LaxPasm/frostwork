# Frostwork Game Framework (FGF v2.0.0)

A single-registry, lifecycle-driven Roblox game framework written in `--!strict` Luau.

Write small `...Service` and `...Controller` modules; Frostwork discovers them automatically, runs their lifecycle in deterministic `Priority` order, persists and replicates typed player data through **PlayerData** (**Scribe v2.7.0** over ProfileStore), multiplexes custom networking over **NetworkBridge** (QuickNet), interpolates player and NPC movement via **Chrono**, renders declarative client UI through **React-Lua 17** (`Packages.React` & `Packages.ReactRoblox` + `FrostworkGui.MountReact`), and runs parallel NPC navigation/rendering through the optional **AI Engine 4.1**.

> **License:** Proprietary — Copyright (c) 2026 Frostwork Productions. For Frostwork Productions usage only. See [LICENSE](LICENSE).

---

## Installation

### Rojo (`default.project.json`)

This repository is structured as a Rojo project mapping the three Frostwork folders directly into the Roblox `DataModel`:

| Repo folder | Roblox Studio path | Purpose |
|---|---|---|
| `src/shared/` | `ReplicatedStorage > Frostwork Storage` | Shared packages (`Registry`, `Scribe`, `QuickNet`, `Chrono`, `AIEngine`, `FriendslistAppearance`, `ModelTools`, `Signal`, `Maid`, `TopbarPlus`, `Iris`, `React`, `ReactRoblox`, `ReactLua`), `PlayerData`, `PlayerDataConfig`, `PlayerReady`, `RegistryUtil`, `NetworkBridge`, `MarketCatalog`, `UIEffects`, `UIComponents`, `FRAMEWORK_GUIDE`. |
| `src/server/` | `ServerScriptService > Frostwork Server` | `ServerServicing` bootstrapper, `FGFVersion`, `Services/` (12 built-in services), and `ServerPackages/` (`AIEngineServer`). |
| `src/client/` | `StarterPlayer > StarterPlayerScripts > Frostwork Client` | `ClientServicing` bootstrapper and `Controllers/` (12 built-in controllers). |

### Your Game Sockets

Create three folders for your own game code (Frostwork never overwrites them):

- **`ServerScriptService > GameServer`** — your `*Service` ModuleScripts
- **`ReplicatedStorage > GameStorage`** — your shared configs (`GameStorage > Data > PlayerDataConfig`), pure logic, and UI modules (names must not end in `Service` or `Controller`)
- **`StarterPlayer > StarterPlayerScripts > GameClient`** — your `*Controller` ModuleScripts

---

## Core API Reference

### 1. Discovery, Lifecycle & Registry (`Frostwork Storage > Packages > Registry`)

- **Auto-discovery:** Any `ModuleScript` under `ServerScriptService` whose name ends in `Service` (or under `StarterPlayerScripts` ending in `Controller`, or carrying attribute `FW_Register = true`) is registered automatically under its bare name. Set `FW_Register = false` to exclude a helper module.
- **Lifecycle stages:** Every registered module runs `Setup()`, `Init(registry, path)`, and `Start()` in order. Every module finishes a stage before any module starts the next, sorted by `Priority` (higher runs first, default `0`).
- **Player hooks (FGF 1.8+):** Implement `:OnPlayerAdded(player)` and/or `:OnCharacterAdded(player, character)` on any registered service or controller; the Registry wires and backfills them automatically after `Start`.
- **Lookups & Maids:**
  - `Registry:Get(nameOrPath)` — returns the registered module (throws if missing).
  - `Registry:TryGet(nameOrPath)` — returns the registered module or `nil` if not registered.
  - `Registry:IsRegistered(nameOrPath) -> boolean`
  - `Registry:GetMaid(self) -> Maid` — per-module cleanup container (`maid:Track(connection | instance | thread | fn)`).
  - `RegistryUtil:GetService(name)` / `RegistryUtil:TryGetService(name)` (server) and `RegistryUtil:GetController(name)` / `RegistryUtil:TryGetController(name)` (client).

### 2. Player Data (`Frostwork Storage > PlayerData`, `PlayerDataConfig` & `PlayerReady` over `Scribe v2.7.0`)

- **Configuration (`GameStorage > Data > PlayerDataConfig` or stock `Frostwork Storage > PlayerDataConfig`):**
  - Exports `return function(Scribe) return { StoreName = "...", StudioStoreName = "..._Studio", StudioSaves = true, ProfileKeyPrefix = "PlayerData_", Template = { ... }, OnPlayerInit = ... } end`.
  - Normal roots save to DataStore and replicate to the owning client; `Scribe.ServerOnly({ ... })` saves and never replicates; `Scribe.Session({ ... })` replicates to the owner and never saves.
  - Automatically runs in `"Mock"` mode during automated test runs (`ServerScriptService.__MCP_TestRunner`), `"StudioStoreName"` in Studio playtests (`StudioSaves = true`), and `"Live"` on production servers.
- **Server (`require(FrostworkStorage.PlayerData)`):**
  - `PlayerData.Server` — Scribe `ServerData` (`Get(player)`, `WaitForData(player, timeout?)`, `GetState(player)`, `Batch(player, fn)`, `Transaction(player, fn)`, `Flush(player, opts?)`, `GetOffline(userId)`, `UpdateOffline(userId, fn)`, `Erase(userId)`).
  - `PlayerData.IsReady(player) -> boolean` / `PlayerData.TryGet(player) -> tree?`
  - `PlayerData.Resolve(tree, path)` / `PlayerData.GetPath(player, path)` / `PlayerData.ClonePath(player, path)` / `PlayerData.SetPath(player, path, value)`
  - `PlayerData.OnPlayerReady(cb(player, tree)) -> Connection`
  - `PlayerData.OnPlayerLeaving(cb(player, tree, reason)) -> Connection` — runs synchronously before the final ProfileStore save while `tree` is still `"Ready"` and writable.
- **Client (`PlayerData.Client`):**
  - `PlayerData.Client.IsReady()` / `PlayerData.Client.WaitForData(timeout?)` / `PlayerData.ClientReady(cb(clientData)) -> Connection`
  - Typed Scribe reactive mirror (`PlayerData.Client.Cash.Get()`, `PlayerData.Client.Cash.Observe(fn)`, `PlayerData.Client.Settings.Changed(fn)`).
- **Readiness helper (`require(FrostworkStorage.PlayerReady)`):**
  - Server: `PlayerReady.When(player, callback(tree)) -> Connection`, `PlayerReady.ForEach(callback(player, tree)) -> Connection`, `PlayerReady.IsReady(player) -> boolean`, `PlayerReady.Wait(player, timeout?) -> tree?`.
  - Client: `PlayerReady.When(callback(clientData)) -> Connection`, `PlayerReady.IsReady() -> boolean`, `PlayerReady.Wait(timeout?) -> clientData?`.

### 3. Networking (`Frostwork Storage > NetworkBridge` over `QuickNet`)

Declare custom remote events in `Frostwork Storage > NetworkBridge`:

```luau
MyEvent = QuickNet:register("MyEvent", QuickNetData.String, QuickNetData.NumberU16):SetRateLimit(10, 1),
MyQuery = QuickNet:register("MyQuery", QuickNetData.String):Response(QuickNetData.Boolean):SetRateLimit(5, 1),
```

- **Send:** `:FireServer(...)`, `:FireClient(player, ...)`, `:FireClients(players, ...)`, `:FireAllClients(...)`, `:FireAllExcept(player, ...)`, `:InvokeServer(...)`.
- **Listen:** `NetworkBridge.MyEvent:Connect(fn)` (or `.OnServerEvent:Connect` / `.OnClientEvent:Connect`).
- **Lag Simulator (FGF 1.11+):** `QuickNet:SetSimulatedLag({ LatencyMs = 150, JitterMs = 25, LossPercent = 2 })`.

### 4. Built-in Services & Priorities

| Service | Priority | Responsibility |
|---|---|---|
| `ChronoService` | `1000` | Starts Chrono CFrame replication & interpolation (`Track`, `Untrack`, `Teleport`, `SetPaused`, `GetStats`). |
| `AnalyticsService` | `190` | Budget-metered funnel, onboarding, economy, and progression telemetry with client `SanityChecks` (`PlayerDataEquals`, `PlayerDataTruthy`). |
| `SettingsService` | `150` | Server-authoritative player settings stored under `Settings` in `PlayerData` (Scribe). |
| `LeaderboardService` | `120` | OrderedDataStore global leaderboards (`LB_{ActiveSeason}_{board}`, `SubmitScore`, `IncrementScore`, `GetTop`, `GetRank`). |
| `LiveConfigService` | `110` | Live configuration sync. |
| `InputService` | `100` | Server input action mapping. |
| `SeedSyncService` | `100` | Shared deterministic RNG seed sync. |
| `DeveloperPermissionsService` | `100` | Stamps `DeveloperPermissions` tag and attribute on whitelisted UserIds / group ranks (`F3` debug gate). |
| `ToolEquipService` | `90` | Server-authoritative tool equipping (`SetLock`, `GetLock`, `Flush`). |
| `MarketService` | `75` | Idempotent `ProcessReceipt` handler registry (`RegisterProductReceiptHandler`, `HasReceipt`), game pass cache (`UserOwnsGamePass`). |
| `AIEngineService` | `50` | Parallel worker-Actor NPC navigation, spawning, and optional combat (`AIEngineConfig.Enabled`). |
| `SimulationService` | `0` | Initializes shared `Simulations` modules via `RegistryUtil:InitializeSimulations`. |

### 5. Declarative UI (`Packages > React`, `Packages > ReactRoblox`, & `FrostworkGui.MountReact`)

- **`Packages.React` & `Packages.ReactRoblox`:** Clean entry points into `Packages.ReactLua` (`@jsdotlua/react` and `@jsdotlua/react-roblox` 17.x), re-exporting key Luau types (`Binding<T>`, `BindingUpdater<T>`, `ReactElement`, `ReactNode`, `FC<P>`, `Ref<T>`, `RootType`).
- **`FrostworkGui.MountReact(target: Instance | LayerName, element: any, opts: { concurrent: boolean? }?)`:** Resolves a named `FrostworkGui` layer (`"Prompt"`, `"Confetti"`, `"Particles"`, `"Notifications"`, `"Iris"`) or arbitrary `Instance`, mounts `element` via `ReactRoblox.createLegacyRoot` by default (synchronous commit) or `ReactRoblox.createRoot` when `opts.concurrent == true`, and returns `{ Root = root, Render = function(nextEl) ... end, Unmount = function() ... end }`.

---

## Version Table

| Version | Date | Highlights |
|---|---|---|
| **2.0.0** | 2026-11-18 | Migrated player persistence & replication to **Scribe v2.7.0** (`Packages > Scribe`, `Frostwork Storage > PlayerData`, `PlayerDataConfig`, `GameStorage > Data > PlayerDataConfig` socket, `PlayerReady`), migrated `SettingsService`, `SettingsController`, `MarketService`, and `AnalyticsService` / `SanityChecks`, and retired the legacy data layer. |
| **1.18.0** | 2026-11-18 | Installed React-Lua 17 (`Packages > ReactLua`, `Packages > React`, `Packages > ReactRoblox`), retired legacy `Roact` and `RoactCompat`, added `FrostworkGui.MountReact(target, element, opts?)`, and migrated all built-in UI components and controllers to functional React-Lua 17 + hooks + `React.createBinding`. |
| **1.17.1** | 2026-11-17 | Chrono `Receiver.OnReceive` buffer bounds hardening; `MarketService` Studio-only `TestDevProduct` guard + `:HasReceipt`; `PlayerReady.When` early-leave cleanup + `PlayerReady.Wait`; `Registry:TryGet` & `RegistryUtil:TryGetService` / `:TryGetController`; `DeveloperPermissionsService` Maid tracking. |
| **1.17.0** | 2026-10-29 | `LeaderboardService` migrated from Firebase HTTP to Roblox `OrderedDataStore` (`LB_{ActiveSeason}_{board}`) with `Scale` support and budget-aware batched `UpdateAsync` / `GetSortedAsync`. |
| **1.16.8** | 2026-10-28 | Updated `Packages > TopbarPlus` from v3.4.0 to v3.5.0. |
| **1.16.7** | 2026-10-19 | Chrono `ClientHeartbeat` and `ClockUnwrap` clock sanity clamping (`isSane`, `clampStep`, `stateIsSane`). |
| **1.16.4** | 2026-10-15 | `MarketService` + `MarketCatalog` hardening (catalog-only pass queries, in-flight receipt lock, protected receipt recording, deterministic pruning). |
| **1.16.0** | 2026-10-13 | `AIEngine` 4.1.0 (`CombatEnabled` optional toggle, clean `NavRegions` defaults). |
| **1.15.0** | 2026-10-13 | Built-in `AIEngine` 4.0 (parallel worker Actors, navmesh baker, client render worker pool, local agents). |
| **1.13.0** | 2026-10-13 | Added `Packages > FriendslistAppearance` for dressing R15/R6 rigs as player friends with scale and `HipHeight` preservation. |
| **1.11.0** | 2026-10-11 | Added `Packages > Chrono` (`ChronoService`, `ChronoController`) with server drift guard and `QuickNet` client lag simulator. |
| **1.10.0** | 2026-10-10 | Rebuilt `ToolEquipService` / `ToolEquipController` state sync; added `PlayerReady`; `Maid` disposes `Instance`s; `RegistryUtil` works in `Init`. |
| **1.8.0** | 2026-09-25 | Added automatic `:OnPlayerAdded` and `:OnCharacterAdded` lifecycle hooks to `Registry`. |
| **1.6.0** | 2026-09-24 | Upgraded `QuickNet` to v0.3.5; added `UIEffects` and `UIEffectController`. |
| **1.5.0** | 2026-09-20 | Added `AnalyticsService`, `SanityChecks`, and `AnalyticsController`. |
| **1.3.0** | 2026-09-10 | Added `NotificationController`, `NotificationStyles`, `NotificationPresets`, `ToastParticleFX`, and `DebugController` (`IrisDebugSuite`). |
| **1.2.0** | 2026-09-05 | Added `LeaderboardService`. |
| **1.1.0** | 2026-09-02 | Added `SettingsController` (TopbarPlus dropdown) and `Preset` setting type. |
| **1.0.0** | 2026-09-01 | Initial Frostwork Game Framework release (`Registry`, `ServerServicing`, `ClientServicing`, `QuickNet`, `ParticleEngine`). |
