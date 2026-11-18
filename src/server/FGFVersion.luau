--!strict

-- ============================================================
--  Frostwork Game Framework (FGF) & Frostwork Addons
--  Copyright (c) 2026 Frostwork Productions. All rights reserved.
--  LICENSE: Proprietary - For Frostwork Productions usage only.
-- ============================================================

return {
	Version = "1.17.1",
	Owner = "Frostwork Productions",
	License = "Proprietary - For Frostwork Productions usage only. All rights reserved.",
}

-- ============================================================
--  CHANGELOG
-- ============================================================

--[[

VERSION 1.17.1
==============

► Core hardening and ergonomics (2026-11-17..2026-11-18)
  • Proprietary licensing: added Frostwork Productions proprietary license headers and metadata
  • Packages > Chrono > Server > Receiver: OnReceive now checks that the incoming buffer is at least 4 bytes before reading the
    client tick header and before opening the debug.profilebegin("Receiver.OnReceive") scope, and verifies inside the entity packet
    loop that at least 3 header bytes plus FULL_BYTES (18) or YAW_BYTES (14) remain before deserializing. A truncated or malformed
    buffer from a client is ignored cleanly without raising an out-of-bounds buffer read error or leaving the profiler stack unbalanced
  • Packages > Chrono > Shared > Stats + Server > Player: Stats checks REPLICATE_PERMISSIONS[plr.UserId] before handling DEBUGGER_OPENED,
    stores boolean true/nil only, and clears HasDebuggerOpened[plr.UserId] on PlayerRemoving; Player validates typeof(id) == "number"
    (non-NaN) on the death remote and relays deathRemote:FireAllClients(id) only when the humanoid transitions to dead
  • Services > MarketService: the built-in TestDevProduct receipt handler is now registered only in Studio and only when TestDevProduct
    resolves in MarketCatalog; added MarketService:HasReceipt(player, purchaseId) to check Server.ProcessedReceipts without yielding;
    converted _ownsCache to a weak-keyed table
  • Services > SettingsService: _validate rejects NaN and +-math.huge on Integer settings (returning Default), SettingsSet checks
    _definitions[key] and #valueJson <= 256 before HttpService:JSONDecode, pending ProfileLoaded listeners disconnect on early leave,
    and per-player tables (_playerSettings, _changeSignals, _anyChangeSignals, _settingConnections) use weak keys
  • Services > PlayerDataService, InputService, ToolEquipService, AnalyticsService, ChronoService, SeedSyncService, AIEngineService +
    PlayerStateServer: converted per-player/per-instance caches to weak keys (__mode = "k"), disconnected PlayerDataService._listenToReady
    on early leave, supported multi-key ActionDefinition.Bindings arrays in InputService:Init(), and tracked runtime connections in Maid
  • Controllers > PromptController, NotificationController, SettingsController, AIEngineController: added maid:Track teardown cleanup for
    tweens, Roact mounts, exit timers, TopbarPlus icons, folder listeners, Heartbeat, and watchdog threads
  • Frostwork Storage > PlayerReady: server PlayerReady.When(player, callback) now disconnects its ProfileLoaded listener if the player
    leaves before their profile finishes loading (closing a per-player connection leak on early leave), and both sides gain
    PlayerReady.Wait(player?) -> data?
  • Packages > Registry + Frostwork Storage > RegistryUtil: added Registry:TryGet(target, caller?) -> Module? (and Lookup.TryGet) plus
    RegistryUtil:TryGetService(name) and RegistryUtil:TryGetController(name) for non-throwing optional dependency lookups
  • Services > DeveloperPermissionsService: Players.PlayerAdded connection in Init is now tracked on the service's Maid


VERSION 1.17.0
==============

► LeaderboardService: the backend moved from Firebase (a Realtime Database over HTTP, through ServerPackages > RobaseWrapper) to Roblox OrderedDataStores (the owner approved the swap, 2026-10-29)
  • Why: every refresh downloaded the WHOLE board (every player's score) with one GetAsync per board, on every server, every 60 s, and sorted it in
    Luau. At 20,000 players a free Firebase plan is past its download cap within hours. A read is now ONE GetSortedAsync per board that returns only the
    top rows, so it costs the same however big the board gets
  • Storage: one ordered data store per board, "LB_{ActiveSeason}_{board}" (for example "LB_S1_Speed"), key = tostring(UserId), value = a whole
    number. Season versioning is unchanged ("S1" live, "S1_Studio" in Studio, "S1_Test" when __MCP_TestRunner exists), so Studio and tests never write
    the live boards. Ordered data stores are permanent: nothing expires, and an old season's stores stay as they were. The Firebase scores are NOT
    copied over: the live boards start empty in the ordered stores (the Firebase database itself is untouched)
  • New per-board option Scale (default 1): a score is stored as math.floor(score * Scale) and handed back divided by Scale (Scale 100 keeps
    hundredths). Stored values are held in [0, 2^53 - 1]: NaN and negatives become 0, infinity the maximum. Never change a Scale within a season
  • Writes: SubmitScore still keeps each player's BEST (Descending: the larger, Ascending: the smaller) in a pending batch, and a value no better than
    what this server already knows (the cached rows, its last write, its pending value) is not queued. Every BatchFlushInterval, at MaxBatchSize pending
    entries and on shutdown (its own BindToClose, up to about 25 s), each entry is one UpdateAsync (keep the better of stored and new), 0.1 s apart,
    while the SetIncrementSortedAsync budget is above 5; the rest stays pending for the next flush (never dropped, never sent twice). A failed write
    stays pending and is retried, MaxWriteRetries times in all, then dropped; the warning repeats at most every 10 minutes. Entries of a player who has
    left are still written. One flush runs at a time, and FlushBatch() waits for a running one. IncrementScore now adds its delta on the store's side
    (stored + delta) instead of writing a total worked out from the cache
  • Reads: GetSortedAsync(ascending, min(TopEntries, 100)) once per board per RefreshInterval, skipped (the old rows kept) while the GetSortedAsync
    budget is 1 or less. TopEntries above 100 is cut to 100 with one warning. A server's FIRST read waits a random 0 to RefreshInterval seconds, so
    servers started together do not read in lockstep; a new server's boards are empty until then. The cache, ListenToUpdate and the LeaderboardSync
    payload keep their shapes, and the LeaderboardRequest handler still answers from the cache with its 10 s per-player cooldown
  • RANKS ONLY INSIDE THE TOP N: GetRank returns a position only for a player in the cached top rows (it used to rank anyone on the whole board) and
    nil otherwise. GetScore returns the cached score, else the best this server has written (UpdateAsync saw the stored value) or has pending
  • Failures: a failed DataStore call warns once (then at most every 10 minutes), keeps the last good rows and the pending scores, and never throws into
    the game. In Studio the first failure (typically Enable Studio Access to API Services is off) turns the store calls off for the session with ONE
    warning: the boards stay empty and nothing is written
  • Config: FirebaseUrl, AuthToken and BasePath removed (no secret ships in the place any more). Default RefreshInterval 60 -> 120 s (0 = off, as
    before). New MaxWriteRetries (5). Kept: ActiveSeason, RefreshInterval, BatchFlushInterval (30), MaxBatchSize (100), Leaderboards. New
    LeaderboardService:GetStats() (reads, writes, failures, skips, pending, budgets)
  • ServerPackages > RobaseWrapper is kept in place, but nothing requires it any more
  • the reference project: GlobalBoardsService no longer waits for Firebase credentials; LeaderboardConfig.Firebase is renamed Backend and each board has a
    Scale (Speed 100, Money 1); a player outside the top 100 gets Rank 0 and their own best score, and session.LB gains Outside (100 when they are
    surely below the 100th row, else 0), which the client footer shows as "YOUR RANK 100+ - 1,234". GetStats().Backend now says "OrderedDataStore"
  • Guide: header version, section 9 (LeaderboardService), section 13 (RobaseWrapper), gotchas 14, 38 and 40
  • NOT tested in a running game: every changed script passes Luau validation, and nothing else has been run (no playtest, no run_test)


VERSION 1.16.8
==============

► Packages > TopbarPlus updated from v3.4.0 to v3.5.0 (owner, 2026-10-28: "I also imported a new version of topbarplus in the workspace. I need you to update our game framework, anything attached to it if need be, and update the frostwork codex.")
  • The v3.5.0 copy the owner imported into Workspace replaced Packages > TopbarPlus in place (same name and path, so every require still resolves). That copy has no PackageLink child; the v3.4.0 one had one, so Packages > TopbarPlus is now a plain module and no longer linked to a package asset
  • New in v3.5.0 (read from the source): icon methods setCloseOnOutsideClick, setDestroyOnRespawn, setNoticeLabel and addInstance; icon fields closeOnOutsideClick and destroyOnRespawn (both true by default); Utility isReducedMotion and getTweenInfo; the version check now reads only the digits of the place name and uses GetProductInfoAsync
  • Changed behaviour: a dropdown now closes when the player clicks or taps outside it (the framework settings menu is a dropdown; setCloseOnOutsideClick(false) turns it off for one icon); a selected icon is a lighter blue tint with no gradient; Studio prints extra theme typo warnings and one donation message
  • No game or framework code changed. Every TopbarPlus call made by SettingsController, SettingsScreenController, SellController, RedeemBoxController and the staff panel (new, getIcon, setName, setLabel, setImage, setCaption, setRight, setTextColor, oneClick, joinDropdown, setEnabled, destroy, selected, widget, isEnabled, topbarEnabled) still exists in v3.5.0 with the same signature
  • NOT tested in a running game: the two versions were compared by reading their sources, and no run_test or playtest has been run for this version
  • No copy of v3.4.0 was kept: the owner had the FrameworkBackups folder removed on 2026-10-28, so the "kept at ServerStorage > FrameworkBackups" lines in the older entries below no longer point at anything


VERSION 1.16.7
==============

► Chrono: the clock a client sends is checked before it is stored or passed on to the other clients (owner, 2026-10-18: "hand off the addons stuff to the framework developer and let him decide whats worth porting and what isnt, and just give him the greenlight to do anything he wants"; item 12 of the fourth security pass)
  • Chrono > Server > Receiver: the ClientHeartbeat remote took any number as the client's clock (NaN, infinity, a negative, 1e300). Replicate then relayed it
    to every client every minute and to everyone when a player joined, and a NaN also poisoned the server's smoothed estimate of that player's clock
    (ServerClock). Now a value that is not finite, is negative or is above 1 billion seconds is ignored, and a value that is not about as far ahead of
    that player's last heartbeat as the server's own clock moved (plus 5 percent for rounding and 10 seconds for the network) is brought back inside that
    window, and never behind the last one. A real client never notices: its heartbeat every 15 seconds is always inside the window
  • Chrono > Shared > ClockUnwrap: seatFull and seatFullFor refuse a clock that is not a clock (they answer nil and leave the state as it was). New
    helpers isSane, clampStep and stateIsSane, and the constants MAX_SECONDS (1 billion), HEARTBEAT_SLACK (10) and HEARTBEAT_RATE (1.05). Server >
    Receiver is the only caller of seatFull; unwrap, unwrapFor and quantize are unchanged
  • The list the server relays to the other clients (Receiver._GetClientClockRaws, used by Replicate) now leaves out any player whose clock state is not
    a finite, in-range one. This also covers a client that walks its own clock up through its ordinary position reports (each report can move it on by
    nearly half a wrap), which the heartbeat checks never see. An honest heartbeat afterwards puts that player back in the list
  • The client side of the relay (Chrono > Client > Receiver) is not changed: the server no longer sends it anything out of range. That client only
    checks that the numbers are numbers, and keeps the highest offset it was ever sent for a player (math.max), so before this one huge value stuck
    until that player left, and (from reading the code, not run on a real client) a NaN left that player's timestamps unreadable on every screen
  • Why 1 billion seconds (31 years): a client's clock is os.clock(). Measured in Studio on Windows on 2026-10-19 it is the seconds since that Roblox
    process started (180,667 s against a process age of 180,670 s); other platforms were not measured. The limit only has to keep out NaN, infinity,
    negatives and numbers too big for the clock arithmetic (exact to about 9e11 s), and no client of any platform stays up for 31 years. A lower limit
    would add nothing, because a lie below any limit is allowed all the same
  • NOT closed: a client that lies inside the window (a first heartbeat anywhere from 0 to 1 billion seconds) is still believed. It can only change how
    the other clients smooth that player's own character, as before. What it can no longer do is send NaN, infinity, a negative or a huge number
  • Tested against a stand-in for Roblox: 20 scenarios (10 proofs that fail on the 1.16.6 scripts and pass on these, 10 behaviour checks that pass on
    both, among them a trace of an honest client that is identical on both) and 10 variants with one layer removed, each turning its proof red.
    NOT yet run in a Studio playtest: a run_test on a throwaway profile is next. A real client sending NaN cannot be tried from run_test
  • The 1.16.6 scripts are kept at ServerStorage > FrameworkBackups > Chrono_ServerReceiver_pre1_16_7, Chrono_ClockUnwrap_pre1_16_7 and FGFVersion_pre1_16_7
  • Verified 2026-10-19 in Studio with a run_test: (Run mode, server only, no player and no profile; two throwaway clones of the Chrono package, made
    and removed in ServerStorage, one with the 1.16.6 scripts from the backups and one with the live 1.16.7 scripts, the real ClientHeartbeat handler
    of each captured and called with player stand-ins): 8 checks passed (version 1.16.7, the live ClockUnwrap and Receiver load, the relay list is a
    table, the RemoteEvent exists, both clones load) and 13 scenarios behaved as expected: the 7 proofs (NaN, infinity, negative and huge clocks; a
    NaN that poisons ServerClock; the step clamp and never-behind; a first heartbeat of 5 billion seconds) fail on the 1.16.6 clone and pass on the
    1.16.7 clone, and the 6 behaviour checks (200 honest heartbeats relayed exactly as sent, non-numbers ignored, players kept separate, seatFull and
    unwrap identical on both) pass on both. The NOT-yet-run note above is done for everything a server script can reach; a real client sending a bad
    clock, a Replicate round trip to a second client and the player-leaves path have not been run

VERSION 1.16.6
==============

► Follow-ups to the 1.16.5 remote fixes (owner, 2026-10-18: "hand off the addons stuff to the framework developer and let him decide whats worth porting and what isnt, and just give him the greenlight to do anything he wants"; from the second and third outside reviews of 1.16.5)
  • PlayerState: the GetOfflineData remote function now answers with a COPY of the save without the server-only roots (Server, and any
    PlayerStateConfig.Server.ServerOnlyRoots) and the runtime-only roots (session, the leaderboard roots, and any RuntimeNonPersistentRoots).
    Before, an authorized client was handed the raw saved profile, Server root included
  • Its one-answer-a-second limit is keyed by UserId in a plain table and removed when the player leaves (a weak Player key is dropped if Roblox
    recycles the Instance wrapper). The config is type-checked before it is indexed, and nothing that goes wrong inside the handler reaches the
    caller's InvokeServer (it answers nil)
  • New server-wide cap on reads of players who are not in this server (each is a DataStore read): 30 a minute by default, changed with
    PlayerStateConfig.Server.OfflineDataRemote.MaxOfflineReadsPerMinute (1 to 600). Reads of players in this server are not counted. Before, there
    was no server-wide cap
  • ModelTools: the activation budget is keyed by UserId and removed when the player leaves. New and optional: a server script can set
    ModelTools.ActivationAuthorizer = function(player, root) -> boolean to decide which client activations are allowed (not set: as in 1.16.5; an
    error, a non-function or any answer but true means no)
  • The older, unused PlayerState > Internal > Shared > OfflineDataRemote module is archived (moved, not deleted) to ServerStorage > FrameworkBackups >
    OfflineDataRemote_archived_1_16_6. It bound the same remote with no checks if anyone had wired it up. Its helper RemoteRegistry stays
  • Tested against a stand-in for Roblox: 37 scenarios (13 proofs that fail on the 1.16.5 scripts and pass on these, 24 behaviour checks that
    pass on both) and 13 variants with one fix removed, each turning its proof red. NOT yet run in a Studio playtest: a run_test on a throwaway
    profile is next
  • The 1.16.5 scripts are kept at ServerStorage > FrameworkBackups > ModelTools_pre1_16_6, GetOfflineDataRemote_pre1_16_6 and FGFVersion_pre1_16_6
  • Verified 2026-10-18 in Studio with a run_test on a throwaway profile (the real PlayerState, DataUtils and ProfileStore mock store, and the module's
    own handler): 18 checks passed (version, the remote function, an answer without Server and session that is a copy, Authorize errors and non-true
    answers, the 30-read cap, the one-a-second limit per user, the ModelTools server API). The "NOT yet run" note above is done for everything a server
    script can reach; a ModelTools request fired from a real client (the UserId budget, ActivationAuthorizer) has not been run

VERSION 1.16.5
==============

► Two client-reachable remotes hardened (owner, 2026-10-17: "d22 recommended"; found in a review by SaF Performance and Security, 2026-10-17)
  • ModelTools: the activation remote now ignores any root the server did not switch off (it must be a Model or BasePart that carries
    ModelTools_HasState) and gives each player a budget of 30 requests at once, refilled at 10 a second. Before, a client that named the
    Workspace made the server scan all of it on every request
  • PlayerState: the GetOfflineData remote function answers only when the game sets PlayerStateConfig.Server.OfflineDataRemote.Authorize and it
    returns true, at most once a second per player, and only for whole ids from 1 up to 2^53. Before, any client could read any player's whole
    save and spend the server's DataStore reads. The server API PlayerState.GetOfflineData is unchanged, and PlayerStateConfig is not edited
  • Tested against a stand-in for Roblox: 23 scenarios on the old and the new code (46 results), each fix failing on the old code and passing
    on the new. NOT yet run in a Studio playtest: fire the ModelTools remote from a client with the Workspace, and call
    PlayerState.GetOfflineData from a client
  • The pre-fix scripts are kept at ServerStorage > FrameworkBackups > ModelTools_pre1_16_5, GetOfflineDataRemote_pre1_16_5 and FGFVersion_pre1_16_5
  • Verified 2026-10-18 in Studio: QA played the server side (everything that was run passed) and the owner ran the two real-client checks above by hand
    (the ModelTools remote fired at the Workspace from a client, and PlayerState.GetOfflineData called from a client) and they passed; the "NOT yet run" note above is now done

VERSION 1.16.4
==============

► MarketService + MarketCatalog hardening (owner, 2026-10-15: "yes fix it"; found in a review by the FGF Framework Developer while building the optional Purchases addon)
  • A client could make the server ask Roblox about ANY number, and every answer was cached. Only game passes listed in MarketCatalog are answered now;
    any other id is false with no web call and no cache entry
  • Two copies of one receipt arriving while a handler yields could both be granted. A receipt whose handler is still running now answers a second copy
    with NotProcessedYet
  • A failure while recording a receipt made Roblox send it again, and the handler granted a second time. Recording is protected now: the answer stays
    PurchaseGranted and a red error says the receipt could not be recorded
  • A failed ownership call was cached as "no" for 5 seconds, so a paying player could be told no. A failed call is not cached any more; the last known
    answer is used
  • A pass bought in the game shows as owned at once, and an owned answer never expires
  • Receipt pruning could drop the NEWEST receipt when two shared a timestamp. It never drops the one just recorded, and ties are ordered the same way every time
  • A granted receipt whose handler was gone answered NotProcessedYet forever. The already-granted check now comes before the handler lookup
  • MarketCatalog refuses negative, NaN, fractional, infinite and huge ids (it said "has id 0" for some)
  • The PlayerRemoving connection (and the new purchase-finished one) is tracked by the service's Maid
  • Docs: the MarketService header now says PurchaseGranted is returned as soon as the profile changes in memory; a crash before the next save loses
    both the item and the receipt, and Roblox will not send it again
  • Tested against a stand-in for Roblox: 47 checks, each of the nine problems failing on the old code and passing on the new. NOT yet run with a real
    purchase: do one Studio Test Mode developer-product purchase after updating
  • The pre-fix scripts are kept at ServerStorage > FrameworkBackups > MarketService_pre1_16_4, MarketCatalog_pre1_16_4 and FGFVersion_pre1_16_4
  • Verified 2026-10-16 with a real Studio Test Mode developer-product purchase; the "not yet run with a real purchase" note above is now done

VERSION 1.16.3
==============

► Config + guide (owner's global leaderboards, 2026-10-13, SaF Developer 2): the owner chose the Firebase LeaderboardService
  • Services > LeaderboardService > Config.ActiveSeason now follows the environment: "S1" on a live server, "S1_Studio" for a
    developer pressing Play, "S1_Test" in an automated run, so Studio never writes the live board. FirebaseUrl and AuthToken
    stay EMPTY on purpose: the owner fills them in (the service stays off, with its boot warning, until then)
  • Guide gotcha 40: what the Firebase service really does (SubmitScore only raises a score, so a board is a BEST board; names
    are "Unknown" for anyone not in the server; every refresh reads the whole board; seasons); gotcha 39 now says SaF uses it
  • No framework code changed

VERSION 1.16.2
==============

► Guide only (owner's global leaderboards, 2026-10-13, SaF Developer 2): two gotchas, no code changed
  • 38: a game module must not reuse a framework service's name. The Registry finds modules by NAME and only warns for
    the same PATH, so GameServer.LeaderboardService beside the framework's Services.LeaderboardService (a Firebase
    one, disabled until credentials are set) made Registry:Get("LeaderboardService") return the framework's, silently
  • 39: PlayerState leaderboards write on every change of a tracked stat, so never track a stat that changes every
    income tick (Cash). Track a SHADOW path under the unsaved "session" root and copy the real value in every 30 s.
    Also: never write a score of 0, hold scores under 9.2e18, keep the store name within 50 characters, and give
    Studio and test runs their own store name so they never write the live board

VERSION 1.16.1
==============

► PlayerState: a server OnChanged callback reads the NEW value (owner, 2026-10-13: "yes fix the framework")
  • The bug (found by Saf JR Developer 1): SetPath, AddToArray, RemoveFromArray, UpdateArrayItem, SetInDict and
    RemoveFromDict updated the replica FIRST, and the replica runs the OnChanged callbacks at once, so a callback
    that read Get / GetPath back got the OLD value (and a parent-path listener was handed the old table).
    SettingsService's mirror fell one change behind and a toggle could stick. Set and SetValues were already right
  • Now profile.Data is written first and the replica second; if the replica write fails the old value is put back,
    so a failed write still changes nothing. SetPath / SetInDict with no parent table fail without touching data
    (as before); UpdateArrayItem with a non-number index now returns false instead of throwing
  • Tested in the reference project: the same 19 checks were 7 of 17 before (every read-back stale), 19 of 19 after,
    and a PotatoMode toggle five times in a row matches every time
  • The pre-fix module is kept at ServerStorage > FrameworkBackups > PlayerStateServer_pre1_16_1
  • Guide: a note in the PlayerState section and gotcha 37 (array items are not readable by a numeric dotted path)

VERSION 1.16.0
==============

► AI Engine 4.1.0 (owner, 2026-10-13: "remove anything rng warfare related, and yes, combat traits should be
  optional module for the ai Engine")
  • Combat is an optional module: AIEngineConfig.CombatEnabled (new, default false). Off, AIEngineServer > Combat
    is never required and server agents never fight; on, an agent whose Type has a row in CombatConfig scans
    and attacks (Melee / Ranged). CombatConfig ships with no rows (two commented examples)
  • An empty NavRegions bakes nothing (paths go to PathfindingService); before, it baked a 2000x2000 "Default"
    region. NavGridOrigin / NavGridSize are gone; NavGridCellSize / SampleTopY / SampleDepth are the defaults for
    a region that leaves them out
  • Everything left from RNG Warfare is gone: the archived AI Engine 3.5 import, its troop rows and its wording
  • Tested in the reference project: server agents with combat off wander and walk to a goal with no errors (M7SRV1 7/7)

► the reference project: tourists every player sees (owner: "Other players should be able to see ur tourist unless u have
  potato mode on. Draw distance scales with graphics setting"); game code, not framework

VERSION 1.15.0
==============

► AI Engine 4.0 (built-in, OFF by default)
  • The owner's AI Engine ported into the framework by SaF Developers 1 and 2
    (2026-10-13, milestones M1-M6): Frostwork Storage > AIEngineConfig, Packages > AIEngine (Navigation,
    Movement, Agents, Rendering), ServerPackages > AIEngineServer, Services > AIEngineService (Priority 50),
    Controllers > AIEngineController. With AIEngineConfig.Enabled = false (the default) nothing loads
  • Server agents everyone sees: SpawnAgent / MoveAgentTo / SetWander on worker Actors; nav regions
    (NavRegions) with stairs, ledges and pits; an honest PathFailed instead of straight lines through walls;
    one Heartbeat mover with ground follow
  • Local agents only one client sees (no network): AIEngineController:SpawnLocalAgent, BakeLocalRegion,
    FollowRoute, behaviours in GameClient > AIBehaviors. ServerAgents = false keeps the server half idle
  • Client rendering: rigs stood on their feet, Idle/Walk/Run plus emotes, culling with hysteresis, a
    client-wide 60/30/15 FPS budget, AddRigMountHook for dressing (FriendslistAppearance)
  • Measured in the reference project: 100 agents drawn for 0.25 ms per frame of render workers; its tourists on
    local agents cost 0.086 ms per frame with 6 (0.133 before the engine)
  • Game sockets: GameStorage > AIRigs > <Type>, GameServer > AIBehaviors, GameClient > AIBehaviors
  • the reference project runs it with Enabled = true and ServerAgents = false (tourists). A new game ships it off
  • Guide: AIEngine in sections 2, 9, 10 and 13, a local-agent recipe in 14, a fork note in gotcha 13,
    gotchas 35 (a ProxyTable config hands back proxies) and 36 (task.synchronize outside an Actor)
  • Reference: the AI Engine Codex and FGF_Docs/ai-engine (plan, changelog)

VERSION 1.14.1
==============

► FPX removed (owner, 2026-10-13: "remove fpx entirely")
  • Gone: Packages > FPX, ServerPackages > FPXServer, Frostwork Storage > FirstPersonConfig, Services > FirstPersonService,
    Controllers > FirstPersonController, and the owner's original import (ServerStorage). Nothing else referenced them
  • Why: measured worse than Roblox's own first person under server authority (1.14.0 entry below)
  • Guide: the FPX entries are out. Gotcha 33 keeps the server-authority first-person facts plus one line on the FPX
    trial; gotcha 34 (measuring mispredictions) is unchanged

VERSION 1.14.0
==============

► FPX: optional first-person controls (New package, EXPERIMENTAL, off by default)
  • Packages > FPX > ControlScript (client) and ServerPackages > FPXServer (server): Yarik_superpro's FPX v1.1,
    Apache-2.0 (the notice stays at the top of each file), imported by the owner on 2026-10-13. FirstPersonService
    and FirstPersonController start it from Frostwork Storage > FirstPersonConfig (Enabled = false). While it is
    off, neither side requires it
  • When on, the whole game is first person: the camera is Scriptable and sits at the head, the local body is hidden,
    movement goes through FPX's own InputActions (Players.<p>.Inputs: Move, Jump), the mouse is locked to the centre
    (FirstPersonController:UnlockMouse / :LockMouse for UI, and they count), and the server turns the root to each
    client's yaw (ReplicatedStorage.CameraRotation, an UnreliableRemoteEvent that FirstPersonService makes)
  • FGF's changes to FPX: the server Script became a ModuleScript and lost its red debug cone Part. The client is
    unchanged. The owner's original import is kept, inert, in ServerStorage
  • NOT READY UNDER SERVER AUTHORITY (FPX1b in the reference project, rollbacks per 4 s): 32 standing and 57 walking with it
    on, against 0 and 0-1 for Roblox's own first person
    - Roblox's server-authority PlayerModule cannot be switched off (this Studio has no
      StarterPlayer.CreateDefaultPlayerModule). It keeps resetting AutoRotate and keeps the camera (CameraType stayed Custom)
    - FPX turns the root with a server PivotTo for every camera packet, outside BindToSimulation
    Guide gotcha 33

► Guide: gotchas 33 (first person under server authority) and 34 (measuring mispredictions from a game script:
  RunService.Misprediction is plugin-only, so count RunService.Rollback or RunService:IsResimulating() steps)

VERSION 1.13.0
==============

► FriendslistAppearance: dress rigs as real users (New package)
  • Packages > FriendslistAppearance, added by the owner and rewritten (2026-10-13). It dresses any Humanoid
    rig in a real user's avatar: a plain R15 or R6 rig dropped in Studio, a clone, or a generated avatar. By
    default the users are a player's friends, for NPC crowds, tourists and visitors
  • Lists: the local player's friends on the client (:Init, :GetFriendUserId, :ApplyNextFriend); .ForUser(userId)
    for anyone's friends on either side; .FromUserIds(ids) for any set of users. A list has round robin and
    random picks, Add/Remove, ApplyNext/ApplyRandom
  • Dressing: :ApplyToRig(rig or Humanoid, userId, scale or { Scale, ResetBodyScale, Verification, Modify }).
    The rig keeps its own scale unless one is given: it is dressed at scale 1 and scaled back, so a rig already
    scaled in Studio stays that size and its new parts match. Waits up to Config.RigWaitSeconds for the rig to
    enter the DataModel, retries a failed apply, and never retries a rig the client may not dress
  • HipHeight follows the new legs: the rig is dressed with AutomaticScalingEnabled ON (Roblox sets HipHeight), and
    with ResetBodyScale it goes off afterwards so a ScaleTo sticks. Found by the reference project's tourists: with it off
    during the apply, HipHeight stayed the old rig's (2.19 against legs of 1.22), so friends floated. FLAHIP2: HipHeight
    equals the dressed legs for 5 friends x 3 options (15/15)
  • Extending: .Config (timings, cache size, ResetBodyScale, and FetchDescription / FetchFriends to swap where
    avatars and friend lists come from), :AddModifier(fn) for every description, :OnDressed(fn) after every
    apply, .GetStats()
  • Fixed from the version that was added: it mutated the shared cached description; it asked the web again
    for every caller of the same user at once; a failed user was retried on every call; it fetched every
    friend's avatar up front (now the first Config.Prefetch, then one ahead); it always scaled the rig to 1
    when no scale was given, shrinking a rig scaled in Studio; it waited 0.5 s after every apply for nothing
    (accessories are on when ApplyDescriptionAsync returns); it worked only on the client
  • Measured on a real client: a client can only dress a rig it created (on a server rig: "can only be called
    by the backend server"; outside the DataModel: "DataModel was not available");
    GetHumanoidDescriptionFromUserIdAsync has no engine cache (~70 ms per call). Tests: FLA1 20/20, FLA2 16/16
    (plain R15 and R6, a rig pre-scaled to 2, the Humanoid passed, every option and extension point, a client
    dressing its own clone of a server rig), FLA3 19/19

► Documentation
  • FRAMEWORK_GUIDE: the package in section 13; section 8 LOST SESSIONS notes that ProfileLoaded fires again;
    new gotchas 30 (handle every ProfileLoaded, found in the reference project), 31 (the four traps of the built-in
    leaderstats key) and 32 (a client can only dress a rig it created)

VERSION 1.12.0
==============

► PlayerState: where data is saved (Changed)
  • Studio is split from the live store. With Scope = "Production":
      - a developer pressing Play saves to a SEPARATE real store, DataStore.Name .. StudioStoreSuffix
        ("_Studio"), so progress carries between your own playtests without touching live players, and an
        unpublished schema migration never reaches your live profile (StudioSaves = true; false = mock)
      - an automated test run uses mock data: the Weppy MCP harness puts ServerScriptService.__MCP_TestRunner
        (DataStore.TestRunnerMarker) in place before anyone joins (measured: present at time 0)
      - StudioUsesRealData = true points Studio at the LIVE store (inspection only)
    Before, Studio used the live store unless Scope was "Testing", so automated tests could write a
    developer's real profile. The boot line names the store: "[PlayerState] Mock data (scope ..., Studio,
    automated test)" or "[PlayerState] Studio playtest saves to the separate store ..."
  • Tested: an automated run is mock (profile.is_mock), the marker is seen, and a real session on the Studio
    store wrote a probe key and read it back (6/6)

► PlayerState: schema migrations (New)
  • PlayerState.SetMigrator(fn), fn(data, player) -> (ok, reason?): runs on a COPY of each profile's saved
    data right after its session opens and BEFORE Reconcile (which would fill new template keys in first and
    hide how old the profile is). true = the copy replaces the data; anything else (or an error) leaves the
    stored data untouched, ends the session and kicks the player, so a half-migrated profile is never saved.
    Set it from a service's Init. Tested with a real profile reload (v1 -> v2 -> v3) and a refused newer
    profile whose stored data stayed untouched

► PlayerState: lost sessions (Fixed)
  • A profile reopened after a lost session is now armed like the first (reopen on the next loss, cross-server
    messages). Before, only the FIRST profile was armed, so a second lost session left the player on a dead
    profile that silently stopped saving

► Tool lock (New)
  • ToolEquipService:SetLock(player, tool) / :GetLock(player): `tool` becomes the only tool the player may
    hold. It is equipped at once, every other held tool goes back, any other request (or none) is answered
    with it, and other changes to the character are undone on the next drain. SetLock(player, nil) unlocks;
    the lock also ends when the tool leaves the game or the player leaves. Generic: the service knows
    nothing about what the tool is
  • The Player attribute "ToolsLocked" mirrors it. ToolEquipController then sends no requests, follows
    ToolEquipState and hides the default hotbar (CoreGui Backpack) until the attribute turns false
  • the reference project locks a carried fossil into the hand until it is secured

► Documentation
  • FRAMEWORK_GUIDE: section 8 WHERE DATA IS SAVED, SCHEMA MIGRATIONS, LOST SESSIONS, SetMigrator in the
    API list, the config keys; the tool lock in sections 9-10 and gotcha 19; gotcha 5 corrected (it still
    said Scope "Testing"); new gotchas 27 (property-changed signals are deferred too), 28 (Studio saves are
    split) and 29 (Luau numbers are doubles)

VERSION 1.11.0
==============

► Chrono: CFrame replication with interpolation (New)
  • Package Packages > Chrono (Parihsz/Chrono v2.2.1), started by two new built-ins:
    ChronoService (server, Priority 1000, Chrono starts in Init) and ChronoController (client).
    Shared settings and entity types: Frostwork Storage > ChronoConfig (both sides apply it)
  • Players: every character is a Chrono entity owned by its player. Other clients draw it from
    the owner's reports, buffered and interpolated. Server authority is unchanged: under
    AuthorityMode = Server, Chrono's SetNetworkOwner is refused, so the server still simulates the
    character (measured). DRIFT GUARD drops a report too far from the server's own position
    (a 500-stud spoof blocked; real walking stays within ~1.5 studs and is never blocked)
  • Server models: tag "ChronoEntity" (+ ChronoType, ChronoWeld) or ChronoService:Track. API:
    Track / Untrack / IsTracked / GetEntity / Teleport (snap) / SetPaused / GetStats.
    Untrack detaches the model before destroying the entity (Chrono's own Destroy would destroy it
    on the server and park it at y = 1e6 on clients)
  • weldParts also UNANCHORS loose parts under an anchored root: an anchored part never follows a
    weld (measured), and a client moves only the PrimaryPart
  • FGF departs from Chrono's defaults: CHECK_NEW_VERSION off (it called the GitHub API from every
    server start) and REPLICATE_DEATHS off (it let a client kill its own character via a remote)
  • Chrono has its own remotes (Chrono > Shared > Remotes): the one exception to NetworkBridge
  • Tested in play: player entity, owner reports, drift guard, Teleport, plain PivotTo snap,
    respawn, ragdoll pause; tracked models (weld, tag path, Untrack keeps the model, Teleport snaps
    in one step, steps sd 0.03 vs 0.25 native). the reference project's guardians run on it

► QuickNet: client lag simulator (New, a developer tool)
  • QuickNet:SetSimulatedLag({ LatencyMs, JitterMs, LossPercent }) / GetSimulatedLag /
    GetSimulatedLagStats: lags ONE client's QuickNet traffic (Studio's setting lags every client).
    Round-trip latency split over both directions, jitter, whole-packet loss, order preserved.
    Developers and Studio only, never saved, one boolean check when off. Server path untouched
  • Measured: 250 ms added 245-249 ms; 50 events in order under jitter; tool equipping converges
    under 250 ms + 10% loss. Delays QuickNet only (not movement, attributes, prompts, Replica)

► Documentation
  • FRAMEWORK_GUIDE: ChronoConfig in the tree, the NetworkBridge exception and SIMULATED LAG in
    section 7, ChronoService / ChronoController in sections 9-10, Chrono in the package list, a
    recipe for a Chrono-drawn model, gotchas 24-26, event count corrected (13 in use)

VERSION 1.10.0
==============

► Traps fixed in code
  • Maid disposes Instances (calls :Destroy). maid:Track(instance) used to do nothing at all
  • RegistryUtil:GetService / GetController work during any module's Init, whatever its Priority:
    the run context is set when RegistryUtil loads (it used to be set only by SimulationService,
    Priority 0, so they returned nil during every other Init)
  • MarketService receipts: a product with no handler returns NotProcessedYet (it used to return
    PurchaseGranted, charging players for nothing); a buyer whose data is not loaded gets
    NotProcessedYet; each PurchaseId is granted once (Server.ProcessedReceipts, newest 100 kept)
  • MarketService ownership used UserOwnsPassAsync, which is not a Roblox method, so every check
    answered false. Now UserOwnsGamePassAsync(userId, gamePassId)
  • Game pass ownership from the client goes through NetworkBridge.MarketOwnsGamePass. The raw
    Market/OwnsGamePass RemoteFunction is gone, and so is MarketController's 120 s wait in Start
  • DeveloperPermissionsService: group ranks work (a list of exact ranks and NumberRanges per group),
    and group lookups no longer yield inside Init
  • SeedSync -> SeedSyncService and LiveConfig -> LiveConfigService, so both are discovered and load
  • The version module is FGFVersion (it was FGF_v1.5.0; the dot broke dot-path tools)

► Gotchas fixed in code (the rest are Roblox behaviour or deliberate design)
  • NetworkBridge.X:Connect / :ConnectAsync / :Once / :Wait work on both sides (aliases of
    .OnServerEvent / .OnClientEvent); a client waiting on an event the server never declared warns
    after 5 s instead of hanging in silence
  • PlayerState: a table of keys works as a path; Set(player, "a.b", v) is SetPath;
    AutoCloneTables on by default (reads and writes are copies; GetAll stays live); GetFromDict
    no longer deep-clones the whole dictionary; a call before the profile loads warns once with
    a traceback; BeforeRelease/BeforeSave hooks are awaited (5 s) and their writes reach the final
    save even after the Player is removed
  • PlayerReady module (When / ForEach / IsReady), the one older guides referred to
  • Boot: FW_Register attribute opts a module in or out; duplicate names are reported; failures
    are red errors plus a summary; a "." in a name warns; a live server on Scope "Testing" errors
  • Startup tags renamed FW_DeactivateOnStart / FW_DeleteOnStart (the bare "Node"/"Delete" only warn)
  • Simulations start at any depth under Simulations
  • ExpressivePrompts skips a prompt with the attribute ExpressivePrompts = false
  • MarketService accepts true/false from handlers; a handler returning nothing is a red error
  • Iris: Table/Slider/Window callbacks skip stale widgets, use unique keys, and one failing
    callback is removed with one warning (it used to error every frame)

► Tool equipping rebuilt (players reported it "very spotty")
  • Measured before: 6 of 10 hotbar patterns left the client holding a tool the server did not.
    A hotbar swap is an unequip and an equip in one frame, and the server silently dropped any
    action within 50 ms of the previous one; a rejected equip also put the client's tool away
  • ToolEquip / ToolUnequip / ToolEquipRejected replaced by ToolEquip(toolName, seq) and
    ToolEquipState(held, seq): the client sends the tool it holds NOW, the server applies only the
    newest seq (one tool, own tools only) and answers with what it holds. No timer drops anything
  • Server-side equips stick: game code can parent a Tool to the character, EquipTool/UnequipTools
    it or destroy it, and the client follows (the old service undid them)
  • Requests apply at PreSimulation so moves and answer reach the client in one drain; the client
    uses that to tell the server's moves from the player's. ToolEquipService:Flush(player) and
    ToolEquipController:Flush() cover a swing sent in the same frame as its equip
  • Tested in play: 13/13 hotbar patterns twice, burst and per-frame spam, server-side changes,
    same-frame and next-frame swings, respawn

► Removed
  • SprintSimulation and its "Sprint" input. Write Humanoid.WalkSpeed from one server service instead
  • Promise package (a Wally shim pointing at an _Index folder that does not exist)

► Added
  • Packages: Tween+ 2.13.2 (named with a plus: Packages["Tween+"]), TaskQueue, ProxyTable, ShortUUID

► Documentation
  • FRAMEWORK_GUIDE corrected: QuickNet listeners (.OnServerEvent / .OnClientEvent), PlayerState
    dot-string paths, PlayerDataService:ListenToReady instead of the non-existent PlayerReady,
    what a write before the profile loads really does, the package list, the UI effect list, and
    every trap above. Registry > PlayerLifecycle comments corrected the same way

┌─────────────────────────────────────────────────────────────┐
│  VERSION 1.9.0                                              │
└─────────────────────────────────────────────────────────────┘

► Task Dispatcher removed
  • The whole layer is gone: Frostwork Storage > TaskDispatcher (core,
    Config, TaskIndex, WorkerCore, Payload shims, Tasks/Echo),
    TaskDispatcherService, TaskDispatcherController, and the
    ServerScriptService.GameServer.DispatcherTasks root with the
    ScoreTargets task
  • CombatService's acquisition A/B switch went with it: _issueAcquire,
    _applyAcquire, SetAcqDispatcher, the _acqDispatcher/_acqGen fields and
    the dispatcher counters in the acquire stats. Serial round-robin
    scoring in this VM is the only path again (it always was the default)

► Iris debug stack: briefly removed, then RESTORED same day
  • Restored from the merge-a-battleship source tree (pre-dispatcher
    snapshot, so it never contained dispatcher tooling): Packages > Iris,
    IrisRuntime, IrisDebugSuite, the F3 keybind, GameDebugController,
    PlotDebugController, ParticleTester, PromptTester, the FrostworkGui
    "Iris" layer, and every debug section that had been stripped
  • The Sept 19 F3 brick fix (flag rises only after init survives) is
    re-applied to the restored IrisDebugSuite and IrisRuntime
  • GameDebugController is the Sept 10 build: armor grade / plate
    preview / fragment-beta controls rebuilt on top; the armor-duel
    button is not rebuilt (its server command no longer exists)

┌─────────────────────────────────────────────────────────────┐
│  VERSION 1.8.0                                              │
└─────────────────────────────────────────────────────────────┘

► Registry: automatic player lifecycle hooks (New)
  • Two new optional module methods: :OnPlayerAdded(player) and
    :OnCharacterAdded(player, character), called for every registered
    module that defines them - no connect, backfill loop or disconnect
    bookkeeping at the call site any more
  • New layer Registry > PlayerLifecycle: CollectTargets (two
    independent lists), InvokePlayerAdded / InvokeCharacterAdded (mirror
    InvokeStart: xpcall per target, ErrorManager.Record under the method
    name), and init.Wire, called as the last line of RunLifecycle
  • Reuses Stages > Start > SortByPriority unchanged; Priority and
    Category order the hooks exactly as they order Start
  • Backfill: a player (or character) already present when the hooks
    wire fires immediately - Play Solo and hot reload are covered
  • Two new HookEvents, "PlayerAdded" and "CharacterAdded", fire AFTER
    every module's hook for that player. BeforeStage/AfterStage are NOT
    reused: they mean boot-time stages and existing listeners assume a
    handful of calls
  • NO data-readiness guarantee, by design. A module that needs profile
    data composes with PlayerReady inside its handler; a write before
    PlayerDataService loads is still dropped silently
    [Corrected in 1.10.0: PlayerReady was never part of the framework - use
    PlayerDataService:ListenToReady - and an early write is not dropped, it
    yields up to DataWaitTimeout (10 s) and then fails.]
  • A throwing hook is recorded via GetErrors()/OnError like any other
    stage error and never stops another module's hook
  • If no module implements either method, Wire connects nothing
  • Purely additive: no existing Players.PlayerAdded call site changed.
    Migration is optional and per-service
  • Edit-mode verification: loadstring sweep; CollectTargets / Sort /
    Invoke / Wire exercised against a fake registry (zero-hook no-op,
    independent lists, backfill, respawn, late join, error isolation and
    hook ordering). Live player events are covered by the playtest


┌─────────────────────────────────────────────────────────────┐
│  VERSION 1.7.0                                              │
└─────────────────────────────────────────────────────────────┘

► Task Dispatcher (New)
  • New framework layer: Frostwork Storage > TaskDispatcher (core, Config,
    TaskIndex, WorkerCore, Payload shims, Tasks/Echo) with thin wrappers
    TaskDispatcherService (server) and TaskDispatcherController (client)
  • Worker pool over parallel Actors: 8 server / 4 client workers, each a
    cloned shim inside its Actor (ParticleController boot order); jobs queue
    until workers report Ready, with an inline fallback after BootTimeout
  • API (identical on both sides): Run, Await, RunMany (input-order results),
    GetStats, SetInlineForced; handles with Cancel/IsDone
  • Task contract: a ModuleScript under a DispatcherTasks root returning a
    table with Parallel (and optional Serial); v1 ships ONE task, Echo
  • Parallel is fan-out inside the frame, NOT background: per-frame batch
    budget (2ms estimated) caps the work; results arrive a frame or more later
  • Data contract enforced in Studio at Run: functions, threads, metatables,
    cycles, mixed and sparse tables are rejected before they are queued
  • Robustness: per-job Timeout, per-batch BatchTimeout, seq-guarded replies,
    WorkerStrikes retires a broken worker
  • Inline mode (Enabled=false / failed boot / all retired / options.Inline)
    runs jobs in the caller VM through the same queue, budget and deep-copy
  • F3 panel "Workers": pool state, per-task counters, Echo x 64 self-test,
    forced-inline toggle
  • No existing service or controller was changed. Actor-transport behaviour
    (SendMessage copies, BindToMessageParallel phases, multicore fan-out) is
    edit-mode-untestable and is covered by the DispatcherProbe (Phase 0) and
    the Phase 2 acceptance pass of fgf-task-dispatcher-plan.md
  • Edit-mode verification: loadstring sweep 429/429; the Loopback sandbox
    suite (40 checks) all green

► Documentation
  • FRAMEWORK_GUIDE: version stamps, stale tree reference fixed, tree layout,
    built-in listings, new section 15 "Task dispatcher" (gotchas now 16)
  • GameDocs Architecture: new note 09-Task-Dispatcher


┌─────────────────────────────────────────────────────────────┐
│  VERSION 1.6.0                                              │
└─────────────────────────────────────────────────────────────┘

► QuickNet v0.3.0 -> v0.3.5 (Changed)
  • Packages > QuickNet swapped to the v0.3.5 module: tunables moved out
    of the body into its Config child; internals renamed, API unchanged
  • Config values restored to the v0.3.0 production constants - DebugMode
    off, 50KB packet cap, 120/s default rate limit, original buffers - the
    downloaded author defaults would have silently changed network posture
  • Zero consumer changes: only NetworkBridge requires QuickNet, by name
  • v0.3.0 kept beside it as 'QuickNet - v0.3.0 (superseded)' until one
    clean playtest

► UI Effect Kit (New)
  • New framework layer: Frostwork Storage > UIEffects (Visibility gate +
    Effects/ modules) and client controller UIEffectController
  • One controller owns EVERYTHING: effect discovery, scheduling (binary
    min-heap + one Heartbeat), visibility gating, lifetime and cleanup.
    Effect modules only ever draw one cycle - no event connections, no
    threads, no visibility checks of their own
  • Elements opt in per element: CollectionService tag "UIEffect_" ..
    effect name, or UIEffectController:Apply(guiObject, effectName,
    overrides?) -> Handle (idempotent :Destroy, plus :Remove / :PlayNow /
    :SetEnabled / :GetStats)
  • One entry per (element, effect) even when tagged AND Apply'd; the
    entry dies only when both sources are gone. Refused targets return a
    working Handle and sit in a REFUSED state that auto-recovers
  • Visibility gate runs at fire time (a ~10-property ancestor walk, never
    stale): visible chain, CanvasGroup fade, clip rects, live + enabled
    enclosing LayerCollector, adornee checks for world GUIs, viewport
    test. ScreenGui elements get the full gate; billboard/surface elements
    a lighter one (liveness split: ScreenGui requires PlayerGui, world
    GUIs also count under Workspace)
  • Scheduling: Interval +/- Jitter rests so grids never fire in lockstep;
    hidden elements recheck every ~0.75-1s; a just-revealed panel scatters
    its restarts instead of stampeding; per-frame budgets 32 gate checks /
    6 cycle starts
  • Config per effect via "<Effect><Key>" attributes (e.g. GlintInterval),
    re-read every cycle - attribute > code override > default; wrong-typed
    attributes fall back with a once-per-(element, key) warning
  • v1 ships ONE effect: Glint - a white band (UIGradient Offset sweep,
    one TweenService tween per cycle, zero Lua per frame in flight) across
    a tagged element, respecting its UICorner, optionally masked to a
    white silhouette asset via GlintMask
  • Refuses (one warning each, auto-recovering) elements with a
    UIGridStyleLayout or UIPadding child, and text-only labels - tag the
    background Frame instead
  • F3 > "Effects" debug panel: entry counts, 10s play/gate-skip counters
    per reason code, global kill switch, "Play all now"
  • Deliberately NOT a look kit: no palettes, fills or bevels; removing the
    kit leaves every screen intact. The "no shared UI kit" rule (Agents/04,
    Design/07) now covers look kits specifically

► Documentation
  • FRAMEWORK_GUIDE updated: tree layout (UIEffects/), built-in controller
    listing, UI stack (UI Effect Kit subsection), and a A NEW UI EFFECT
    recipe

┌─────────────────────────────────────────────────────────────┐
│  VERSION 1.5.0                                              │
└─────────────────────────────────────────────────────────────┘

► AnalyticsService (New)
  • New server service: AnalyticsService (auto-registered via ServerServicing)
  • Priority 190 — after PlayerDataService (200), before everything that reports
  • Covers all of Roblox AnalyticsService: economy, funnel, onboarding funnel,
    progression and custom events
  • Config child declares funnels, onboarding steps and currency types up front.
    Roblox's caps (10 funnels / 100 steps each / 10 currencies / 3 custom fields)
    are validated at BOOT instead of failing quietly on the dashboard
  • Funnel steps are looked up BY NAME. Step numbers live in Config and are
    append-only, because Roblox keys a funnel by name + NUMBER and logging step N
    auto-completes steps 1 through N-1
  • Funnel sessions managed per player: StartFunnel / GetFunnelSession / EndFunnel.
    GUID by default; pass your own id for funnels that span play sessions
  • Per-session step de-duplication — Roblox counts only the first instance of a
    step, so a repeat is suppressed rather than spending budget
  • Onboarding steps are one-time per PLAYER, persisted at the server-only
    PlayerState path "Server.Analytics.Onboarding"
  • Parameter normalisation, because the raw API is not consistent:
    flowType / status take an EnumItem or its name; transactionType takes either
    and is passed as the string the engine actually wants; customFields take
    positional { a, b, c } or canonical CustomFieldNN keys
  • Economy sugar: LogSource / LogSink
    Progression sugar: StartProgression / CompleteProgression / FailProgression
  • Signals: EventLogged, EventDropped
  • Introspection: GetStats / GetRegisteredFunnels / GetOnboardingSteps

► Analytics Rate Limiting
  • One token bucket in front of every call, sized 20/min per player ON THIS
    SERVER plus a 30/min floor, refilled continuously
  • Roblox's allowance is 120 + (20 * CCU) per minute EXPERIENCE-WIDE. Only the
    per-CCU half decomposes per server, so the flat 120 is deliberately NOT
    claimed — N servers each taking it would over-budget by (N-1) * 120
  • Drops are counted and warned, never silent. :GetStats() reports Sent,
    Dropped, Failed, Rejected, Suppressed, budget and tokens remaining

► Studio / Unpublished Behaviour
  • Roblox refuses analytics from Studio and from unpublished places
  • The service still validates, meters and normalises the call, then PRINTS what
    it would have sent — a malformed event surfaces in a playtest instead of as
    an absence in production

► AnalyticsController (New)
  • New client controller: AnalyticsController (auto-registered via ClientServicing)
  • :LogFunnelStep(funnelName, stepName) / :LogOnboardingStep(stepName)
  • Reports UI-only moments; it cannot log an event itself
  • 1s local de-bounce per (funnel, step) pair

► Analytics Sanity Checks (client trust boundary)
  • New module: AnalyticsService > SanityChecks — server-run predicates that
    every CLIENT-originated funnel step must pass before it becomes an event
  • `ClientTriggerable` alone was only an allowlist. It answers "may this step
    ever come from a client", not "is this client telling the truth right now".
    Roblox AUTO-COMPLETES steps 1..N-1, so a client able to claim the LAST step
    of a funnel fabricated the WHOLE funnel in one packet — a 100% conversion
    rate that never happened. "InOrder" closes that, and is why this exists
  • Declared in Config per step, per funnel, or globally (DefaultSanityChecks);
    the chain runs DefaultSanityChecks -> funnel -> step and short-circuits
  • Three declaration forms: "Name", { "Name", args... }, or a raw function
  • Built-ins: InOrder, RequiresStep, Cooldown, MinTimeInGame,
    MinTimeSincePreviousStep, MaxPerJoin, CharacterAlive, PlayerStateEquals,
    PlayerStateTruthy, InServer
  • Custom checks: SanityChecks.Register(name, factory) — call at MODULE SCOPE,
    since funnels resolve check names during AnalyticsService:Init
  • FAIL CLOSED: anything but a literal `true` is a refusal, and a check that
    throws is a refusal. A forgotten `return true` shuts the gate, never opens it
  • Checks run ONLY on the client path. Server-side :LogFunnelStep and
    :LogOnboardingStep skip them — server code is already the authority
  • Config.RequireSanityChecks (default TRUE): a step declaring
    ClientTriggerable with no checks of its own LOSES client triggering at boot,
    with a named warning. It keeps working server-side. Same for a check name
    that will not resolve — fail-closed, and scoped to the one step rather than
    taking the whole funnel down
  • :GetClientTriggerableSteps() reports what actually survived boot gating,
    which is not always what Config asked for
  • Refusals are counted in :GetStats().Blocked and raised on the new
    ClientStepBlocked signal (player, funnel, step, reason) — the hook for an
    anti-cheat or moderation pipeline. Warnings are throttled to the first 3 per
    step per server so a probe cannot flood the log
  • Config gains WarnOnBlockedClientStep, RequireSanityChecks,
    DefaultSanityChecks and OnboardingSanityChecks
  • :RegisterFunnel now takes (name, definition) rather than
    (name, steps, displayName), so a funnel-level check list has a home
  • :RegisterOnboardingSteps takes an optional shared check list
  • New passthrough: :RegisterSanityCheck(name, factory)

► Networking
  • NetworkBridge.AnalyticsFunnelStep — String (funnel), String (step), 5 req/sec
  • The server resolves the step NUMBER; the client never sends one, and only
    steps flagged ClientTriggerable in Config are accepted

► Player Data
  • DefaultData: added Server.Analytics.Onboarding under the server-only "Server"
    root, so the completed-step set never replicates

► Documentation
  • FRAMEWORK_GUIDE updated: version stamp, built-in service and controller
    listings, networking table and a new analytics gotcha

► Cross-cutting
  • --!strict and --!optimize 2 on all new modules
  • All modified scripts passed loadstring syntax validation

┌─────────────────────────────────────────────────────────────┐
│  VERSION 1.4.0                                              │
└─────────────────────────────────────────────────────────────┘

► PlayerState + Replica Integration
  • PlayerStateServer & PlayerStateClient are now the canonical data layer
  • Replaces manual ProfileService session-cache in PlayerDataService
  • Automatic server-to-client state replication via Replica (no custom RemoteEvents)
  • Path-based API: SetPath / GetPath / OnChanged with dot-notation (e.g. "Inventory.Pills")
  • SharedSession replication for round state, timers, phases, etc.
  • Batch operations (BatchSetValues / BatchUpdateValues) for performance
  • Server-only roots ("Server") never replicate; runtime roots ("session") don't save
  • Offline data access: GetOfflineData(userId) for admin/moderation tools
  • Built-in legacy DataStore migration support

► PlayerDataService Refactor
  • Rewritten as a backward-compatible shim over PlayerStateServer
  • Still exposes ListenToReady, GetData, SetData, UpdateData, GetSessionTable, IsReady
  • New direct access: ProfileLoaded, BeforeSave, BeforeRelease signals
  • Auto-initiates PlayerState on player join; PlayerState handles BindToClose internally

► SettingsService Migration
  • Settings now stored in PlayerState at the "Settings" root (replicated automatically)
  • Removed manual NetworkBridge.SettingsSync broadcast — Replica handles client sync
  • Server reconciles defaults against definitions on ProfileLoaded
  • SetSetting writes through PlayerStateServer.SetPath for instant replication
  • SettingsRequest/SettingsSet retained for client→server commands and definitions sync

► SettingsController Migration
  • Reads live settings from PlayerStateClient.Get("Settings")
  • Listens to PlayerStateClient.OnChanged("Settings", ...) for live UI updates
  • No more polling or manual JSON sync for setting values

► PlayerStateController (New)
  • New client controller: PlayerStateController (auto-registered via ClientServicing)
  • Bootstraps PlayerStateClient / ReplicaClient on the client
  • Triggers ReplicaClient.RequestData() so replication begins immediately

► Infrastructure Cleanup
  • Deleted redundant standalone copies:
    - ServerPackages.ReplicaServer
    - ServerPackages.ProfileService
    - StarterPlayerScripts.Frostwork Client.ReplicaClient
    - ReplicatedStorage.Frostwork Storage.ReplicaShared
  • PlayerState.Replica modules (ReplicaServer, ReplicaClient, Signal, Maid, RateLimit, Remote)
    are now the single canonical Replica system
  • DefaultData updated with Settings = {} for framework settings storage
  • PlayerStateConfig updated:
    - DataStore.Name = "FGF_PlayerData_v1"
    - DataStore.Scope = "Testing" (safe Studio default)
    - Leaderboard.Enabled = false (existing Firebase LeaderboardService unaffected)

► Cross-cutting
  • --!strict on all modified modules
  • All modified scripts passed loadstring syntax validation

┌─────────────────────────────────────────────────────────────┐
│  VERSION 1.3.0                                              │
└─────────────────────────────────────────────────────────────┘

► Notification System
  • New client controller: NotificationController (auto-registered via ClientServicing)
  • Built with Roact. Mounts under FrostworkGui's "Notifications" layer (z-index 40)
  • Server-pushed notifications via NetworkBridge.Notification (QuickNet)
  • Four built-in notification types: info, success, warning, error
  • Toast lifecycle: enter animation → hold → exit animation with cleanup
  • NotificationStack manages vertical stacking with proper ordering
  • NotificationToast supports themed styling via NotificationStyles

► Notification Theming & Presets
  • New shared module: NotificationStyles (ReplicatedStorage)
  • Style "dresser" framework: register custom looks with colors, gradients, strokes
  • Built-in styles: default, gold, glass, dark
  • Gold style includes "gold_sparkle" particle effect integration
  • New shared module: NotificationPresets (ReplicatedStorage)
  • Preset API: Register(name, def) → returns Preset with :Send(player) and :Show()
  • Dynamic preset builder: Presets.Custom(message, type, duration, style)

► Toast Particle FX
  • New shared module: ToastParticleFX (ReplicatedStorage)
  • Bridges ParticleEngine into notification toast frames
  • Built-in effects: gold_sparkle, confetti_burst, gentle_float
  • Auto-cleanup after effect lifetime; Play/Stop/IsReady API

► Debug & Developer Tools
  • New client controller: DebugController (auto-registered via ClientServicing)
  • IrisDebugSuite integration built on the Iris immediate-mode GUI package
  • F3 toggle for developer debug overlay (requires DeveloperPermissions tag)
  • Tool panels: RegisterToolSection for always-visible tools (e.g. NotificationSender)
  • Analytics panels: RegisterSection for performance/memory debug panels
  • Built-in stats: instant FPS, EMA-averaged FPS, elapsed time, Lua heap, total memory
  • Debug mode checkbox gates heavy analytics panels
  • Iris package added to Frostwork Storage.Packages

► FrostworkGui Layers
  • Added "Notifications" layer (z-index 40) for toast stack rendering
  • Added "Iris" layer (z-index 100) for debug overlay rendering

► Networking
  • NetworkBridge.Notification: QuickNet event for server→client notifications
    - Payload: String (message), String (type), NumberU8 (duration), String (style)
  • LeaderboardSync + LeaderboardRequest: documented in bridge (leverages QuickNet)

► Cross-cutting
  • --!strict and --!optimize 2 on all new modules/controllers
  • Maid pattern used for connection cleanup in NotificationController and DebugController

┌─────────────────────────────────────────────────────────────┐
│  VERSION 1.2.0                                              │
└─────────────────────────────────────────────────────────────┘

► LeaderboardService
  • New server service: LeaderboardService (auto-registered via ServerServicing)
  • Firebase-backed leaderboards via RobaseWrapper (Realtime Database REST API)
  • Config-driven: LeaderboardConfig defines Firebase credentials, intervals, and
    per-leaderboard settings (DisplayName, SortDirection, TopEntries)
  • Auto-refresh from Firebase on configurable interval (default 60s)
  • Batch score updates with configurable flush interval (default 30s)
  • MaxBatchSize threshold forces immediate flush when exceeded
  • Supports both score submission (best-score wins) and cumulative increment
  • Descending (high-score) and Ascending (low-score / best-time) sort directions
  • Local cache with pre-sorted entries for fast GetTop / GetRank / GetScore queries
  • Server-side Signal API: ListenToUpdate(leaderboardName, callback)
  • Runtime registration: RegisterLeaderboard(name, config)

┌─────────────────────────────────────────────────────────────┐
│  VERSION 1.1.0                                              │
└─────────────────────────────────────────────────────────────┘

► TopbarPlus Settings Menu
  • New client controller: SettingsController
  • TopbarPlus gear icon (right-aligned) with dropdown menu
  • Supports Boolean (toggle ON/OFF) and Preset (cycle values)
  • Data-driven display via DisplayName + DisplayValues metadata
  • Green text for ON, red text for OFF
  • Server-authoritative: client requests → server validates → syncs back

► SettingsService Enhancements
  • New setting type: Preset (enumerated string values)
  • Added DisplayName and DisplayValues fields to SettingDefinition
  • Full validation for Preset registration and runtime changes

► Networking
  • NetworkBridge populated with QuickNet events:
    - SettingsSync  (server→client, StringLong)
    - SettingsSet   (client→server)
    - SettingsRequest (client→server)
  • SettingsSet rate limit: 10 req/sec
  • SettingsRequest rate limit: 5 req/sec

► Security & Hardening
  • MarketService.OwnsGamePass: 5-second per-player cooldown added
  • PlayerDataService: all public methods now validate player is in-game
  • SettingsController: 0.15s client-side click throttle
  • DeveloperPermissions: fixed GetRankInRole → GetRankInGroup


┌─────────────────────────────────────────────────────────────┐
│  VERSION 1.0.0                                              │
└─────────────────────────────────────────────────────────────┘

► Boot
  • Server and client servicing scripts auto-discover Services/Controllers
  • Server modules match names ending in "Service"

► QuickNet
  • DEBUG_MODE off, MAX_PAYLOAD_SIZE 50000
  • Default rate limit: 120 req/sec per client

► ParticleEngine
  • Mobile vs PC queue limits documented
  • Runner reuses tables to reduce per-frame garbage
  • PublicAPI uses --!optimize 2
  • ParticleController startup wait is one-time only

► SprintSimulation
  • Server caches player list, character parts, and sprint input
  • BindToSimulation does less work each step

► SeedSync
  • Seed updates at most every 0.15s to limit replication

► PromptController
  • fadeDriver connection cleaned up on destroy

► NetworkBridge
  • Stub documented with register pattern
  • Market still uses RemoteFunction for now

► InputUtil
  • Public APIs must not yield
  • Use non-blocking lookups in simulation callbacks

► Cross-cutting
  • --!strict and --!optimize 2 on all services/controllers
  • Removed duplicate requires in servicing scripts
► UIEffects (2026-09-24)
  • Kit extended: Pulse, BorderGlow, ReadyFlash, Shake, Sparkle
  • Scheduler: fractional math.random draws fixed (GlintJitter now active)
  • First callers: BoardTitle plates (Glint), PortUpgrade rows (ReadyFlash),
    BattleController Sortie button + helm (Pulse/Shake/BorderGlow),
    WealthBoard rank-1 row (Sparkle)

]]