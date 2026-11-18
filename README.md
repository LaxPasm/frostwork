# Frostwork Game Framework (FGF v1.17.1)

A single-registry, lifecycle-driven Roblox game framework written in `--!strict` Luau.

Write small `...Service` and `...Controller` modules; Frostwork discovers them automatically, runs their lifecycle in deterministic `Priority` order, replicates and persists player data through **PlayerState** (ProfileStore + Replica), multiplexes all networking over **NetworkBridge** (QuickNet), interpolates player and NPC movement via **Chrono**, and runs parallel NPC navigation/rendering through the optional **AI Engine 4.1**.

> **License:** Proprietary — Copyright (c) 2026 Frostwork Productions. For Frostwork Productions usage only. See [LICENSE](LICENSE).

---

## Installation

### Rojo (`default.project.json`)

This repository is structured as a Rojo project mapping the three Frostwork folders directly into the Roblox `DataModel`:

| Repo folder | Roblox Studio path | Purpose |
|---|---|---|
| `src/shared/` | `ReplicatedStorage > Frostwork Storage` | Shared packages (`Registry`, `QuickNet`, `Chrono`, `AIEngine`, `FriendslistAppearance`, `ModelTools`, `Signal`, `Maid`, `TopbarPlus`, `Iris`, `Roact`), `PlayerState`, `PlayerReady`, `RegistryUtil`, `NetworkBridge`, `MarketCatalog`, `UIEffects`, `UIComponents`, `FRAMEWORK_GUIDE`. |
| `src/server/` | `ServerScriptService > Frostwork Server` | `ServerServicing` bootstrapper, `FGFVersion`, `Services/` (13 built-in services), and `ServerPackages/` (`AIEngineServer`, `RobaseWrapper`). |
| `src/client/` | `StarterPlayer > StarterPlayerScripts > Frostwork Client` | `ClientServicing` bootstrapper and `Controllers/` (13 built-in controllers). |

### Your Game Sockets

Create three folders for your own game code (Frostwork never overwrites them):

- **`ServerScriptService > GameServer`** — your `*Service` ModuleScripts
- **`ReplicatedStorage > GameStorage`** — your shared configs, pure logic, and UI modules (names must not end in `Service` or `Controller`)
- **`StarterPlayer > StarterPlayerScripts > GameClient`** — your `*Controller` ModuleScripts

---

## Core API Reference

### 1. Discovery, Lifecycle & Registry (`Frostwork Storage > Packages > Registry`)

- **Auto-discovery:** Any `ModuleScript` under `ServerScriptService` whose name ends in `Service` (or under `StarterPlayerScripts` ending in `Controller`, or carrying attribute `FW_Register = true`) is registered automatically under its bare name. Set `FW_Register = false` to exclude a helper module.
- **Lifecycle stages:** Every registered module runs `Setup()`, `Init(registry, path)`, and `Start()` in order. Every module finishes a stage before any module starts the next, sorted by `Priority` (higher runs first, default `0`).
- **Player hooks (FGF 1.8+):** Implement `:OnPlayerAdded(player)` and/or `:OnCharacterAdded(player, character)` on any registered service or controller; the Registry wires and backfills them automatically after `Start`.
- **Lookups & Maids:**
  - `Registry:Get(nameOrPath)` — returns the registered module (throws if missing).
  - `Registry:TryGet(nameOrPath)` — returns the registered module or `nil` if not registered (new in `1.17.1`).
  - `Registry:IsRegistered(nameOrPath) -> boolean`
  - `Registry:GetMaid(self) -> Maid` — per-module cleanup container (`maid:Track(connection | instance | thread | fn)`).
  - `RegistryUtil:GetService(name)` / `RegistryUtil:TryGetService(name)` (server) and `RegistryUtil:GetController(name)` / `RegistryUtil:TryGetController(name)` (client).

### 2. Player Data (`Frostwork Storage > PlayerState` & `PlayerReady`)

- **Server (`require(FrostworkStorage.PlayerState.PlayerStateServer)`):**
  - `PlayerState.Get(player, key)` / `PlayerState.Set(player, key, value)`
  - `PlayerState.GetPath(player, "a.b")` / `PlayerState.SetPath(player, "a.b", value)`
  - `PlayerState.SetInDict(player, path, key, value)` / `PlayerState.RemoveFromDict(player, path, key)`
  - `PlayerState.AddToArray(player, path, item)` / `PlayerState.UpdateArrayItem(player, path, index, item)`
  - `PlayerState.IsPlayerDataReady(player) -> boolean`
  - `PlayerState.OnChanged(player, path, callback)`
  - `PlayerState.SetMigrator(fn(data, player) -> (ok, reason?))` — runs on a deep copy before `Reconcile` (FGF 1.12+).
- **Client (`require(FrostworkStorage.PlayerState.PlayerStateClient)`):**
  - `PlayerStateClient.Get(key)` / `PlayerStateClient.GetPath("a.b")` / `PlayerStateClient.OnChanged(path, callback)` / `PlayerStateClient.IsReady()`
- **Readiness helper (`require(FrostworkStorage.PlayerReady)`):**
  - Server: `PlayerReady.When(player, callback(data)) -> Connection`, `PlayerReady.ForEach(callback(player, data)) -> Connection`, `PlayerReady.IsReady(player) -> boolean`, `PlayerReady.Wait(player) -> data?` (new in `1.17.1`).
  - Client: `PlayerReady.When(callback(data)) -> Connection`, `PlayerReady.IsReady() -> boolean`, `PlayerReady.Wait() -> data` (new in `1.17.1`).
- **Data roots (`DefaultData`):**
  - Normal keys save to DataStore and replicate to the owning client.
  - `Server` (`ServerOnlyRoots`) saves to DataStore and **never** replicates to clients.
  - `session` (`RuntimeNonPersistentRoots`) replicates to the owning client and **never** saves.

### 3. Networking (`Frostwork Storage > NetworkBridge` over `QuickNet`)

Declare every remote event in `Frostwork Storage > NetworkBridge`:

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
| `PlayerDataService` | `200` | Boots `PlayerStateServer`, profile lifecycle signals (`ProfileLoaded`, `BeforeSave`, `BeforeRelease`). |
| `AnalyticsService` | `190` | Budget-metered funnel, onboarding, economy, and progression telemetry with client `SanityChecks`. |
| `SettingsService` | `150` | Server-authoritative player settings stored under `Settings` in `PlayerState`. |
| `LeaderboardService` | `120` | OrderedDataStore global leaderboards (`LB_{ActiveSeason}_{board}`, `SubmitScore`, `IncrementScore`, `GetTop`, `GetRank`). |
| `LiveConfigService` | `110` | Live configuration sync. |
| `InputService` | `100` | Server input action mapping. |
| `SeedSyncService` | `100` | Shared deterministic RNG seed sync. |
| `DeveloperPermissionsService` | `100` | Stamps `DeveloperPermissions` tag and attribute on whitelisted UserIds / group ranks (`F3` debug gate). |
| `ToolEquipService` | `90` | Server-authoritative tool equipping (`SetLock`, `GetLock`, `Flush`). |
| `MarketService` | `75` | Idempotent `ProcessReceipt` handler registry (`RegisterProductReceiptHandler`, `HasReceipt`), game pass cache (`UserOwnsGamePass`). |
| `AIEngineService` | `50` | Parallel worker-Actor NPC navigation, spawning, and optional combat (`AIEngineConfig.Enabled`). |
| `SimulationService` | `0` | Initializes shared `Simulations` modules via `RegistryUtil:InitializeSimulations`. |

---

## Version Table

| Version | Date | Highlights |
|---|---|---|
| **1.17.1** | 2026-11-17 | Chrono `Receiver.OnReceive` buffer bounds hardening (`dataLength < 4` + packet header/payload length guards); `MarketService` Studio-only `TestDevProduct` guard + `:HasReceipt(player, purchaseId)`; `PlayerReady.When` early-leave connection cleanup + `PlayerReady.Wait(player?)`; `Registry:TryGet` & `RegistryUtil:TryGetService` / `:TryGetController`; `DeveloperPermissionsService` Maid tracking. |
| **1.17.0** | 2026-10-29 | `LeaderboardService` migrated from Firebase HTTP to Roblox `OrderedDataStore` (`LB_{ActiveSeason}_{board}`) with `Scale` support and budget-aware batched `UpdateAsync` / `GetSortedAsync`. |
| **1.16.8** | 2026-10-28 | Updated `Packages > TopbarPlus` from v3.4.0 to v3.5.0. |
| **1.16.7** | 2026-10-19 | Chrono `ClientHeartbeat` and `ClockUnwrap` clock sanity clamping (`isSane`, `clampStep`, `stateIsSane`). |
| **1.16.6** | 2026-10-18 | `ModelTools` per-UserId activation rate limiting & `ActivationAuthorizer`; `GetOfflineDataRemote` strips server/runtime roots and caps cross-server reads. |
| **1.16.5** | 2026-10-17 | `ModelToolsActivationRequest` `ModelTools_HasState` check & bounded PrimaryPart wait; `GetOfflineData` authorization gate. |
| **1.16.4** | 2026-10-15 | `MarketService` + `MarketCatalog` hardening (catalog-only pass queries, in-flight receipt lock, protected receipt recording, deterministic pruning). |
| **1.16.3** | 2026-10-13 | Environment-aware `LeaderboardService` `ActiveSeason` (`S1`, `S1_Studio`, `S1_Test`). |
| **1.16.2** | 2026-10-13 | `FRAMEWORK_GUIDE` gotchas on service naming collisions and shadow-path leaderboard stats. |
| **1.16.1** | 2026-10-13 | `PlayerStateServer` writes `profile.Data` before firing Replica `OnChanged` callbacks so listeners always read the new value. |
| **1.16.0** | 2026-10-13 | `AIEngine` 4.1.0 (`CombatEnabled` optional toggle, clean `NavRegions` defaults). |
| **1.15.0** | 2026-10-13 | Built-in `AIEngine` 4.0 (parallel worker Actors, navmesh baker, client render worker pool, local agents). |
| **1.14.1** | 2026-10-13 | Removed experimental FPX package after server-authority rollback measurements. |
| **1.14.0** | 2026-10-13 | Experimental `FPX` first-person trial + server-authority rollback diagnostics. |
| **1.13.0** | 2026-10-13 | Added `Packages > FriendslistAppearance` for dressing R15/R6 rigs as player friends with scale and `HipHeight` preservation. |
| **1.12.0** | 2026-10-12 | Split Studio DataStore (`_Studio`) and automated test mock store (`__MCP_TestRunner`); added `PlayerState.SetMigrator`; armed reopened lost-session profiles; added `ToolEquipService:SetLock`. |
| **1.11.0** | 2026-10-11 | Added `Packages > Chrono` (`ChronoService`, `ChronoController`) with server drift guard and `QuickNet` client lag simulator. |
| **1.10.0** | 2026-10-10 | Rebuilt `ToolEquipService` / `ToolEquipController` state sync; added `PlayerReady`; `AutoCloneTables = true` default; `Maid` disposes `Instance`s; `RegistryUtil` works in `Init`. |
| **1.9.0** | 2026-09-28 | Removed `TaskDispatcher`; restored `Iris` F3 debug suite. |
| **1.8.0** | 2026-09-25 | Added automatic `:OnPlayerAdded` and `:OnCharacterAdded` lifecycle hooks to `Registry`. |
| **1.6.0** | 2026-09-24 | Upgraded `QuickNet` to v0.3.5; added `UIEffects` and `UIEffectController`. |
| **1.5.0** | 2026-09-20 | Added `AnalyticsService`, `SanityChecks`, and `AnalyticsController`. |
| **1.4.0** | 2026-09-15 | Integrated `PlayerState` (ProfileStore + Replica) as canonical data layer. |
| **1.3.0** | 2026-09-10 | Added `NotificationController`, `NotificationStyles`, `NotificationPresets`, `ToastParticleFX`, and `DebugController` (`IrisDebugSuite`). |
| **1.2.0** | 2026-09-05 | Added `LeaderboardService`. |
| **1.1.0** | 2026-09-02 | Added `SettingsController` (TopbarPlus dropdown) and `Preset` setting type. |
| **1.0.0** | 2026-09-01 | Initial Frostwork Game Framework release (`Registry`, `ServerServicing`, `ClientServicing`, `QuickNet`, `ParticleEngine`). |
