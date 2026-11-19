# Changelog — Frostwork Game Framework (FGF)

## [2.0.0] - 2026-11-18

### Added, Changed & Removed
- **Scribe v2.7.0 Player Data Architecture (`Packages > Scribe`, `Frostwork Storage > PlayerData`, `PlayerDataConfig`, `PlayerReady`):**
  - Installed **Scribe v2.7.0** as Frostwork's single typed, session-locked, automatically-replicated player data engine over ProfileStore.
  - Added stock `Frostwork Storage > PlayerDataConfig` (`FrostworkPlayerData_v1` / `FrostworkPlayerData_v1_Studio`, `ProfileKeyPrefix = "PlayerData_"`) with automatic game-socket override lookup at `ReplicatedStorage.GameStorage.Data.PlayerDataConfig`.
  - Added `Frostwork Storage > PlayerData` exposing `Scribe`, `Server`, `Client`, frozen marker-stripped `Template`, `Mode`, `StoreName`, `KeyPrefix`, `IsMock()`, `IsReady(player?)`, `TryGet(player)`, `WaitForData(player?, timeout?)`, `Resolve(root, path)`, `GetPath`, `ClonePath`, `SetPath`, `OnPlayerReady`, `OnPlayerLeaving` (synchronous pre-save callbacks while `State == "Ready"`), and `ClientReady`.
  - Rewrote `Frostwork Storage > PlayerReady` directly on top of `PlayerData`.
- **Boot & Framework Services Migrated to Scribe:**
  - `ServerServicing` and `ClientServicing` initialize `PlayerData` immediately at boot, with a live-server error banner if `PlayerData.IsMock()` is active outside Studio.
  - Migrated `SettingsService`, `SettingsController`, `MarketService`, `AnalyticsService`, and `AnalyticsService > SanityChecks` (`Builtin.PlayerDataEquals`, `Builtin.PlayerDataTruthy`) to `PlayerData` and Scribe accessors.
  - Deleted the entire legacy data layer, shims, and unused database wrappers.

---

## [1.18.0] - 2026-11-18

### Added & Changed
- **React-Lua 17 Integration (`Packages > ReactLua`, `Packages > React`, `Packages > ReactRoblox`):** Installed React-Lua 17 (`@jsdotlua/react` and `@jsdotlua/react-roblox`) under `Frostwork Storage > Packages > ReactLua` and added clean top-level entry points `Packages.React` (re-exporting `Binding<T>`, `BindingUpdater<T>`, `ReactElement`, `ReactNode`, `FC<P>`, `Ref<T>`) and `Packages.ReactRoblox` (re-exporting `RootType`). Retired legacy `Roact` and removed `RoactCompat` / `roact-compat`.
- **`Components > UIComponents > FrostworkGui` (`FrostworkGui.MountReact`):** Added `FrostworkGui.MountReact(target: Instance | string, element: any, opts: { concurrent: boolean? }?) -> { Root, Render, Unmount }`, resolving a named `FrostworkGui` layer or arbitrary `Instance`, mounting synchronously via `ReactRoblox.createLegacyRoot` by default (or `ReactRoblox.createRoot` when `opts.concurrent == true`), and providing idempotent `Render` and `Unmount` controls.
- **Built-in UI Components & Controllers Migrated to React-Lua 17:** Migrated `PromptBackground`, `PromptHazardBars`, `NotificationToast`, `NotificationStack`, `NotificationStyles`, `PromptController`, and `NotificationController` from legacy `Roact` to functional React-Lua 17 components, hooks (`useState`, `useLayoutEffect`, `useRef`, `useMemo`), `React.createBinding`, and `FrostworkGui.MountReact`.

---

## [1.17.1] - 2026-11-17

### Fixed & Hardened
- **`Packages > Chrono > Server > Receiver` (`OnReceive` buffer bounds):** `OnReceive` now verifies `buffer.len(data) >= 4` before reading the 4-byte client tick header and before opening `debug.profilebegin("Receiver.OnReceive")`, and checks inside the packet loop that at least 3 header bytes plus `FULL_BYTES` (18) or `YAW_BYTES` (14) remain before calling `DeserializeEntityPacket`.
- **`Packages > Chrono > Shared > Stats` & `Server > Player`:** `Stats` checks `REPLICATE_PERMISSIONS[plr.UserId]` before handling `DEBUGGER_OPENED`, stores boolean `true`/`nil` only, and clears `HasDebuggerOpened[plr.UserId]` on `PlayerRemoving`; `Player` validates `typeof(id) == "number"` (non-NaN) on `Death` and calls `deathRemote:FireAllClients(id)` only when the humanoid transitions to dead.
- **`Services > MarketService` (`TestDevProduct` guard & `:HasReceipt`):** Gated the built-in `TestDevProduct` receipt handler behind `RunService:IsStudio()` and `pcall(Catalog.ResolveDeveloperProduct, "TestDevProduct")`, and added `MarketService:HasReceipt(player, purchaseId) -> boolean` to inspect `Server.ProcessedReceipts` without yielding.
- **`Services > SettingsService`:** `_validate` rejects `NaN` and `±math.huge` on `Integer` settings (falling back to `Default`), `SettingsSet` checks `_definitions[key]` and `#valueJson <= 256` before `HttpService:JSONDecode`, pending ready listeners disconnect if the player leaves early, and per-player dictionaries use weak keys (`__mode = "k"`).
- **Weak-Keyed Caches & Maid Teardown Hardening:** Converted per-player/per-instance dictionaries to weak keys (`__mode = "k"`), supported multi-key `Bindings` arrays alongside `Binding` in `InputService:Init()`, and tracked runtime tweens, UI mount handles, timers, TopbarPlus icons, folder listeners, `Heartbeat`, and `watchdogThread` in `Maid` across `SeedSyncService`, `AIEngineService`, `PromptController`, `NotificationController`, `SettingsController`, and `AIEngineController`.
- **Licensing & Docs:** Added Frostwork Productions proprietary `LICENSE` ("For Frostwork Productions usage only"), proprietary headers in core entrypoints and `FGFVersion`, and `docs/frostwork-codex.html`.
- **`Frostwork Storage > PlayerReady`:** Server `PlayerReady.When(player, callback)` disconnects on early leave, and added `PlayerReady.Wait(player?) -> data?` on both server and client.
- **`Packages > Registry` & `Frostwork Storage > RegistryUtil` (`TryGet` helpers):** Added `Registry:TryGet(target, caller?) -> Module?` (and `Lookup.TryGet`), `RegistryUtil:TryGetService(name)`, and `RegistryUtil:TryGetController(name)` for non-throwing optional module lookups.
- **`Services > DeveloperPermissionsService`:** Tracked the `Players.PlayerAdded` connection in `:Init()` via `Registry:GetMaid(self)`.

---

## [1.17.0] - 2026-10-29

### Changed
- **`Services > LeaderboardService`:** Replaced the Firebase HTTP backend with Roblox `OrderedDataStore` (`LB_{ActiveSeason}_{board}`). Added per-board `Scale` (default `1`), budget-gated batched `UpdateAsync` writes (`MaxWriteRetries = 5`), jittered initial `GetSortedAsync` reads (`RefreshInterval = 120`), and `LeaderboardService:GetStats()`.

---

## [1.16.8] - 2026-10-28

### Changed
- **`Packages > TopbarPlus`:** Updated from v3.4.0 to v3.5.0 (`setCloseOnOutsideClick`, `setDestroyOnRespawn`, `setNoticeLabel`, `addInstance`, `isReducedMotion`, `getTweenInfo`).

---

## [1.16.7] - 2026-10-19

### Fixed & Hardened
- **`Packages > Chrono > Shared > ClockUnwrap` & `Server > Receiver`:** Added `ClockUnwrap.isSane`, `clampStep`, and `stateIsSane` (`MAX_SECONDS = 1e9`, `HEARTBEAT_SLACK = 10`, `HEARTBEAT_RATE = 1.05`). `ClientHeartbeat` rejects non-finite/out-of-range clocks and clamps forward jumps to the elapsed server time window; `_GetClientClockRaws` excludes unsane clock states.

---

## [1.16.6] - 2026-10-18

### Fixed & Hardened
- **`Packages > ModelTools`:** Per-UserId activation rate limiting (`10/s`, max `30` tracked models) that persists across reconnects, plus optional `ModelTools.ActivationAuthorizer(player, model)` hook.

---

## [1.16.5] - 2026-10-17

### Fixed & Hardened
- **`Packages > ModelTools`:** `ModelToolsActivationRequest` requires the `ModelTools_HasState` marker attribute stamped by `DeactivateModel`, and replaces the unbounded `PrimaryPart` wait with a bounded timeout.

---

## [1.16.4] - 2026-10-15

### Fixed & Hardened
- **`Services > MarketService` & `MarketCatalog`:** Restricted client game-pass queries to IDs declared in `MarketCatalog`; added per-`PurchaseId` in-flight guard (`_inFlight`); protected `_recordReceipt` in `pcall` so a recording error still returns `PurchaseGranted` and logs a red error; stopped caching failed `UserOwnsGamePassAsync` calls as `false`; cached in-game pass purchases immediately on `PromptGamePassPurchaseFinished`; made receipt history pruning deterministic; validated catalog IDs as finite integers in `1..2^53-1`.

---

## [1.16.0] - 2026-10-13

### Changed
- **`AIEngine` 4.1.0:** Added `AIEngineConfig.CombatEnabled` (default `false`) so `AIEngineServer > Combat` is optional; empty `NavRegions` no longer bakes a default 2000×2000 region.

---

## [1.15.0] - 2026-10-13

### Added
- **Built-in `AIEngine` 4.0:** `AIEngineConfig`, `Packages > AIEngine` (`Navigation`, `Movement`, `Agents`, `Rendering`), `ServerPackages > AIEngineServer`, `Services > AIEngineService`, and `Controllers > AIEngineController` (off by default via `AIEngineConfig.Enabled = false`).

---

## [1.13.0] - 2026-10-13

### Added
- **`Packages > FriendslistAppearance`:** Dresses R15/R6 Humanoid rigs as a player's friends (`:ApplyToRig`, `.ForUser`, `.FromUserIds`, `:AddModifier`, `:OnDressed`) while preserving studio rig scale and recalculating `HipHeight`.

---

## [1.12.0] - 2026-10-12

### Added & Fixed
- **`Services > ToolEquipService`:** Added `:SetLock(player, tool)` and `:GetLock(player)` with `ToolsLocked` player attribute mirror.

---

## [1.11.0] - 2026-10-11

### Added
- **`Packages > Chrono` (`ChronoService` & `ChronoController`):** CFrame replication and snapshot interpolation with server drift guard (`ChronoConfig`).
- **`Packages > QuickNet`:** Client-only network lag simulator (`SetSimulatedLag`, `GetSimulatedLag`, `GetSimulatedLagStats`).

---

## [1.10.0] - 2026-10-10

### Changed & Fixed
- Rebuilt `ToolEquipService` and `ToolEquipController` around desired-state sequence numbers (`ToolEquip(toolName, seq)` / `ToolEquipState(held, seq)`).
- Added `Frostwork Storage > PlayerReady` (`When`, `ForEach`, `IsReady`).
- Fixed `Maid:Track(instance)` to call `:Destroy()`, and initialized `RegistryUtil` run context at module load time so `GetService` / `GetController` work during `Init`.
