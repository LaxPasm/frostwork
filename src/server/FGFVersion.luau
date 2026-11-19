--!strict

-- ============================================================
--  Frostwork Game Framework (FGF) & Frostwork Addons
--  Copyright (c) 2026 Frostwork Productions. All rights reserved.
--  LICENSE: Proprietary - For Frostwork Productions usage only.
-- ============================================================

return {
	Version = "2.0.0",
	Owner = "Frostwork Productions",
	License = "Proprietary - For Frostwork Productions usage only. All rights reserved.",
}

-- ============================================================
--  CHANGELOG
-- ============================================================

--[[

VERSION 2.0.0
==============

► Scribe v2.7.0 player data architecture & legacy data stack retirement (2026-11-18)
  • Packages > Scribe: installed Scribe v2.7.0 as the framework's single typed, session-locked,
    automatically-replicated player data engine over ProfileStore
  • Frostwork Storage > PlayerDataConfig & GameStorage > Data > PlayerDataConfig: stock Frostwork
    Scribe schema/store factory (`FrostworkPlayerData_v1` / `FrostworkPlayerData_v1_Studio`,
    `ProfileKeyPrefix = "PlayerData_"`) with automatic zero-edit game override lookup at
    `ReplicatedStorage.GameStorage.Data.PlayerDataConfig`
  • Frostwork Storage > PlayerData: unified shared facade constructing the single Scribe bundle,
    automatically selecting `"Mock"` under `__MCP_TestRunner` or `StudioSaves = false` and separate
    Studio DataStore in Studio playtests, exposing `PlayerData.Scribe`, `PlayerData.Server`,
    `PlayerData.Client`, frozen plain `PlayerData.Template`, `IsReady`, `TryGet`, `WaitForData`,
    `Resolve`, `GetPath`, `ClonePath`, `SetPath`, `OnPlayerReady`, `OnPlayerLeaving` (synchronous
    pre-save hooks while `State == "Ready"`), and `ClientReady`
  • Frostwork Storage > PlayerReady: rewritten directly on top of `PlayerData` (`IsReady`, `When`,
    `Wait`, `ForEach` on server; `IsReady`, `When`, `Wait` on client)
  • Boot & Built-in Services / Controllers: `ServerServicing` and `ClientServicing` require
    `PlayerData` immediately at boot (with live-server non-`Live` mode error guard); migrated
    `SettingsService`, `SettingsController`, `MarketService`, `AnalyticsService`, and
    `AnalyticsService > SanityChecks` (`PlayerDataEquals`, `PlayerDataTruthy`) to Scribe accessors;
    deleted all legacy data folders, shims, and unused wrappers


VERSION 1.18.0
==============

► React-Lua 17 integration, FrostworkGui.MountReact & UI stack migration (2026-11-18)
  • Packages > ReactLua, Packages > React & Packages > ReactRoblox: installed React-Lua 17 (@jsdotlua/react and
    @jsdotlua/react-roblox) under Frostwork Storage > Packages > ReactLua with clean top-level entry points
    Packages.React (re-exporting Binding<T>, BindingUpdater<T>, ReactElement, ReactNode, FC<P>, Ref<T>) and
    Packages.ReactRoblox (re-exporting RootType), and retired the legacy declarative UI library and compat layer
  • Components > UIComponents > FrostworkGui: added FrostworkGui.MountReact(target, element, opts?) ->
    { Root, Render, Unmount }, resolving a layer name (via FrostworkGui.GetLayer) or Instance, mounting via
    synchronous ReactRoblox.createLegacyRoot by default (or ReactRoblox.createRoot when opts.concurrent == true),
    and providing idempotent Render(nextEl) and Unmount() helpers
  • Components > UIComponents & Controllers: migrated PromptBackground, PromptHazardBars, NotificationToast,
    NotificationStack, NotificationStyles, PromptController, and NotificationController to functional React-Lua 17
    components, hooks (useState, useLayoutEffect, useRef, useMemo), React.createBinding, and FrostworkGui.MountReact


VERSION 1.17.1
==============

► Core hardening and ergonomics (2026-11-17..2026-11-18)
  • Proprietary licensing: added Frostwork Productions proprietary license headers and metadata
  • Packages > Chrono > Server > Receiver: OnReceive now checks that the incoming buffer is at least 4 bytes before reading the
    client tick header and before opening the debug.profilebegin("Receiver.OnReceive") scope, and verifies inside the entity packet
    loop that at least 3 header bytes plus FULL_BYTES (18) or YAW_BYTES (14) remain before deserializing
  • Packages > Chrono > Shared > Stats + Server > Player: Stats checks REPLICATE_PERMISSIONS[plr.UserId] before handling DEBUGGER_OPENED,
    stores boolean true/nil only, and clears HasDebuggerOpened[plr.UserId] on PlayerRemoving; Player validates typeof(id) == "number"
    (non-NaN) on the death remote and relays deathRemote:FireAllClients(id) only when the humanoid transitions to dead
  • Services > MarketService: the built-in TestDevProduct receipt handler is now registered only in Studio and only when TestDevProduct
    resolves in MarketCatalog; added MarketService:HasReceipt(player, purchaseId) to check Server.ProcessedReceipts without yielding;
    converted _ownsCache to a weak-keyed table
  • Services > SettingsService: _validate rejects NaN and +-math.huge on Integer settings (returning Default), SettingsSet checks
    _definitions[key] and #valueJson <= 256 before HttpService:JSONDecode, pending ready listeners disconnect on early leave,
    and per-player tables use weak keys
  • Services & Controllers: converted per-player/per-instance caches to weak keys (__mode = "k"), supported multi-key
    ActionDefinition.Bindings arrays in InputService:Init(), and tracked runtime tweens, UI mounts, timers, TopbarPlus icons,
    folder listeners, Heartbeat, and watchdog threads in Maid
  • Frostwork Storage > PlayerReady: server PlayerReady.When(player, callback) disconnects on early leave, and both sides provide
    PlayerReady.Wait(player?) -> data?
  • Packages > Registry + Frostwork Storage > RegistryUtil: added Registry:TryGet(target, caller?) -> Module? plus
    RegistryUtil:TryGetService(name) and RegistryUtil:TryGetController(name) for non-throwing optional dependency lookups
  • Services > DeveloperPermissionsService: Players.PlayerAdded connection in Init is now tracked on the service's Maid


VERSION 1.17.0
==============

► LeaderboardService: backend migrated from Firebase Realtime Database over HTTP to Roblox OrderedDataStores (2026-10-29)
  • Storage: one ordered data store per board, "LB_{ActiveSeason}_{board}" (for example "LB_S1_Speed"), key = tostring(UserId), value = a whole
    number. Season versioning ("S1" live, "S1_Studio" in Studio, "S1_Test" when __MCP_TestRunner exists) keeps Studio and tests separate from live boards
  • New per-board option Scale (default 1): a score is stored as math.floor(score * Scale) and handed back divided by Scale
  • Writes: SubmitScore keeps each player's BEST in a pending batch and flushes via budget-gated UpdateAsync calls; IncrementScore adds deltas atomically
  • Reads: GetSortedAsync(ascending, min(TopEntries, 100)) once per board per RefreshInterval with jittered initial fetch
  • Added LeaderboardService:GetStats() (reads, writes, failures, skips, pending, budgets)


VERSION 1.16.8
==============

► Packages > TopbarPlus updated from v3.4.0 to v3.5.0 (2026-10-28)
  • Added setCloseOnOutsideClick, setDestroyOnRespawn, setNoticeLabel, addInstance, Utility.isReducedMotion, and Utility.getTweenInfo


VERSION 1.16.7
==============

► Chrono: client heartbeat clock validation and clamping (2026-10-19)
  • Chrono > Shared > ClockUnwrap & Server > Receiver: added isSane, clampStep, and stateIsSane (MAX_SECONDS = 1e9, HEARTBEAT_SLACK = 10,
    HEARTBEAT_RATE = 1.05) so non-finite or out-of-range client clocks are rejected and forward jumps are clamped

]]
