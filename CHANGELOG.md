# Changelog — Frostwork Game Framework (FGF)

## [1.17.1] - 2026-11-17

### Fixed & Hardened
- **`Packages > Chrono > Server > Receiver` (`OnReceive` buffer bounds):** `OnReceive` now verifies `buffer.len(data) >= 4` before reading the 4-byte client tick header and before opening `debug.profilebegin("Receiver.OnReceive")`, and checks inside the packet loop that at least 3 header bytes plus `FULL_BYTES` (18) or `YAW_BYTES` (14) remain before calling `DeserializeEntityPacket`. Truncated or malformed buffers from a client are dropped cleanly without throwing out-of-bounds buffer read errors or leaving the profiler stack unbalanced.
- **`Packages > Chrono > Shared > Stats` & `Server > Player`:** `Stats` checks `REPLICATE_PERMISSIONS[plr.UserId]` before handling `DEBUGGER_OPENED`, stores boolean `true`/`nil` only, and clears `HasDebuggerOpened[plr.UserId]` on `PlayerRemoving`; `Player` validates `typeof(id) == "number"` (non-NaN) on `Death` and calls `deathRemote:FireAllClients(id)` only when the humanoid transitions to dead.
- **`Services > MarketService` (`TestDevProduct` guard & `:HasReceipt`):** Gated the built-in `TestDevProduct` receipt handler behind `RunService:IsStudio()` and `pcall(Catalog.ResolveDeveloperProduct, "TestDevProduct")`, and added `MarketService:HasReceipt(player, purchaseId) -> boolean` to inspect `Server.ProcessedReceipts` without yielding.
- **`Services > SettingsService`:** `_validate` rejects `NaN` and `±math.huge` on `Integer` settings (falling back to `Default`), `SettingsSet` checks `_definitions[key]` and `#valueJson <= 256` before `HttpService:JSONDecode`, pending `ProfileLoaded` listeners disconnect if the player leaves early, and per-player dictionaries use weak keys (`__mode = "k"`).
- **`Services > PlayerDataService` & `InputService`:** `PlayerDataService._listenToReady` disconnects `ProfileLoaded` on early player leave and returns an idempotent `{ Disconnect }` handle; `InputService:Init()` supports multi-key `Bindings` arrays alongside `Binding`.
- **Weak-Keyed Caches & Maid Teardown Hardening:** Converted per-player/per-instance dictionaries (`_ownsCache`, `_lastSeq`..`_lockConn`, `_sessions`..`_lastClientStepAt`, `_tracked`, `UseTimers`, `replicas`/`profiles` in `PlayerStateServer`) to weak keys (`__mode = "k"`), and tracked runtime tweens, Roact handles, timers, TopbarPlus icons, folder listeners, `Heartbeat`, and `watchdogThread` in `Maid` across `SeedSyncService`, `AIEngineService`, `PromptController`, `NotificationController`, `SettingsController`, and `AIEngineController`.
- **Licensing & Docs:** Added Frostwork Productions proprietary `LICENSE` ("For Frostwork Productions usage only"), proprietary headers in core entrypoints and `FGFVersion`, and `docs/frostwork-codex.html`.
- **`Frostwork Storage > PlayerReady` (early-leave leak fix & `PlayerReady.Wait`):** `PlayerReady.When(player, callback)` on the server now disconnects its `ProfileLoaded` listener if `player` leaves before their profile loads (closing a per-player connection leak when a player disconnects during DataStore load), and added `PlayerReady.Wait(player?) -> data?` on both server and client.
- **`Packages > Registry` & `Frostwork Storage > RegistryUtil` (`TryGet` helpers):** Added `Registry:TryGet(target, caller?) -> Module?` (and `Lookup.TryGet`), `RegistryUtil:TryGetService(name)`, and `RegistryUtil:TryGetController(name)` for non-throwing optional module lookups.
- **`Services > DeveloperPermissionsService`:** Tracked the `Players.PlayerAdded` connection in `:Init()` via `Registry:GetMaid(self)`.

---

## [1.17.0] - 2026-10-29

### Changed
- **`Services > LeaderboardService`:** Replaced the Firebase HTTP backend with Roblox `OrderedDataStore` (`LB_{ActiveSeason}_{board}`). Added per-board `Scale` (default `1`), budget-gated batched `UpdateAsync` writes (`MaxWriteRetries = 5`), jittered initial `GetSortedAsync` reads (`RefreshInterval = 120`), and `LeaderboardService:GetStats()`. Removed `FirebaseUrl`, `AuthToken`, and `BasePath` from `LeaderboardService > Config`.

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
- **`PlayerState > Internal > Shared > Remotes > GetOfflineDataRemote`:** Strips `ServerOnlyRoots` and `RuntimeNonPersistentRoots` from returned copies, and caps cross-server offline reads to 30 per minute.

---

## [1.16.5] - 2026-10-17

### Fixed & Hardened
- **`Packages > ModelTools`:** `ModelToolsActivationRequest` requires the `ModelTools_HasState` marker attribute stamped by `DeactivateModel`, and replaces the unbounded `PrimaryPart` wait with a bounded timeout.
- **`PlayerState`:** `GetOfflineData` remote requires `PlayerStateConfig.Server.OfflineDataRemote.Authorize` to return `true`.

---

## [1.16.4] - 2026-10-15

### Fixed & Hardened
- **`Services > MarketService` & `MarketCatalog`:** Restricted client game-pass queries to IDs declared in `MarketCatalog`; added per-`PurchaseId` in-flight guard (`_inFlight`); protected `_recordReceipt` in `pcall` so a recording error still returns `PurchaseGranted` and logs a red error; stopped caching failed `UserOwnsGamePassAsync` calls as `false`; cached in-game pass purchases immediately on `PromptGamePassPurchaseFinished`; made receipt history pruning deterministic; validated catalog IDs as finite integers in `1..2^53-1`.

---

## [1.16.1] - 2026-10-13

### Fixed
- **`PlayerState > PlayerStateServer`:** `SetPath`, `AddToArray`, `RemoveFromArray`, `UpdateArrayItem`, `SetInDict`, and `RemoveFromDict` now update `profile.Data` before firing Replica `OnChanged` callbacks (rolling back if the replica write fails), so `OnChanged` listeners reading `Get`/`GetPath` always see the new value.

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
- **`PlayerState`:** Separate Studio DataStore (`_Studio` suffix when `StudioSaves = true`), automatic mock store in automated test runs (`__MCP_TestRunner`), `PlayerState.SetMigrator(fn)` before `Reconcile`, and re-arming of reopened lost-session profiles.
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
- Enabled `AutoCloneTables = true` by default in `PlayerStateConfig`.
- Fixed `Maid:Track(instance)` to call `:Destroy()`, and initialized `RegistryUtil` run context at module load time so `GetService` / `GetController` work during `Init`.
