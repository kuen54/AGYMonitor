# AGYMonitor — Developer & Agent Guide

Native macOS (13+) menu bar & notch app monitoring Google Antigravity (`agy` CLI, Desktop, and IDE) usage, active time, live sessions, and plan quota — with opt-in multi-harness ledger support for Codex (`~/.codex`) and Claude Code (`~/.claude`).

## Two-Target Build Architecture

- **App binary (`build.sh`)**: Compiled directly via `swiftc` into a universal macOS binary (`arm64` + `x86_64`), signed, and packaged into `dist/AGYMonitor.dmg` (no `.xcodeproj`). Temporary `build/dmg-staging` is removed automatically so duplicate `.app` bundles are never left behind.
- **Test harness (`Package.swift`)**: Exists **solely** for `swift test` (`AGYCoreTests` using Swift Testing). App files never enter `Package.swift`.
  - Every `Sources/Core_*.swift` file MUST appear in `Package.swift` `sources:`.
  - Every non-`Core_*.swift` file in `Sources/` MUST appear in `Package.swift` `exclude:`.

## Core Purity Rules (`Sources/Core_*.swift`)

1. **`import Foundation` only** — NEVER import `AppKit`, `SwiftUI`, `CoreGraphics`, `Combine`, `SQLite3`, or spawn `Process` / touch `FileManager`. Use `Double` instead of `CGFloat`.
2. **All data-path dates use `AppDate.gregorian`** — never bare `Calendar.current` or shared `DateFormatter`s, so non-Gregorian system locales still match canonical `"yyyy-MM-dd"` keys across the native scanner and Golden Oracle.
3. **Sendable & Equatable** — state and value models in `AGYCore` must remain `Equatable` and `Sendable`.

## Explicit State Machines (No Shadow Booleans)

All non-trivial UI/lifecycle transitions are modeled as pure `AGYCore` state machines with thin app-layer shells (full state/event/effect/invariant spec in `docs/STATE_MACHINES.md`):

| Domain | Pure Reducer / State | App-Layer Shell |
|---|---|---|
| App presentation surface, panel visibility & hotkey | `Core_AppState.swift` (`AppPresentationMachine`) | `AppDelegate.swift`, `NotchController.swift`, `GlobalHotKey.swift` |
| Notch hover, multi-display coordinator, split geometry, fullscreen gate & modal locks | `Core_NotchState.swift` (`NotchMachine`, `NotchGeometryState`, `NotchCoordinatorMachine`, `NotchTiming`) | `NotchController.swift`, `NotchView.swift`, `Views_Menus.swift` |
| Notch Live Wing alert priority & auto-retract | `Core_Telemetry.swift` (`NotchLiveWingMachine`) | `NotchController.swift`, `NotchView.swift` |
| Usage scopes, snapshot completeness, month/year nav, refresh queue & archive gates | `Core_UsageState.swift` (`LoadPhase`, `RefreshQueueState`, `RefreshQueueCompletion`, `MonthNavigationState`, `HistoricalMonthLoadGate`, `YearLoadGate`, `ArchiveSweepGate`, `SnapshotFreshnessPolicy`) | `UsageStore.swift`, `UsageArchive.swift`, `Views.swift`, `Views_Time.swift` |
| Plan quota, auth, 429 cooldown, refresh feedback, fetch generation guard, coalescing & SWR probe | `Core_QuotaState.swift` (`QuotaPhase`, `QuotaCooldownState`, `LiveQuotaHTTPOutcome`, `QuotaStateReducer`, `QuotaFetchGenerationState`, `QuotaFetchGate`, `TokenPresenceProbeState`) | `QuotaService.swift`, `UsageStore.swift`, `Views_Plan.swift` |
| Brain FSEvents watcher, session monitor lifecycle, cadence, done-unseen, jump gate, menu bar panel, anchor & GPU logo | `Core_MonitorState.swift` (`BrainWatcherLifecycleMachine`, `SessionMonitorLifecycleMachine`, `SessionPollCadence`, `FSEventsThrottleState`, `DoneUnseenState`, `MenuBarAnchorState`, `MenuBarAnchorResolver`, `MenuBarPanelMachine`, `PopoverAnchorSessionMode`, `LogoVisualState`) & `Core_Sessions.swift` (`JumpRequestGate`, `SubagentRecord`, `SessionLogic` incl. `extractPresenceLockId`, `SurfaceConversationSummary`, `mergeConversationSummaryRows`, `parseSubagentRecordJSON`, `isSubagentActivelyGenerating`, `shouldProbeRunningSubagentMeta`, `isOrphanSubagentFresh`) | `AppDelegate.swift`, `SessionMonitor.swift`, `SessionStore.swift`, `SessionJumper.swift`, `AITitleReader.swift`, `Views_Common.swift` (`CoreAnimationLogoView`) |
| Live output TPS EMA tracker, turn duration inference, sparkline throttle & Notch/MenuBar display hysteresis | `Core_LiveTelemetry.swift` (`LiveTPSTracker`, `LiveTPSSnapshot` incl. `activeSubagentCount`, `OutputTokenSample` incl. `durationSeconds`, `ContextWindowCatalog`, `SessionContextSnapshot`) & `Core_Transcript.swift` (`TranscriptParse.scan(..., fileMtime:)`) | `SessionMonitor.swift`, `SessionStore.swift`, `AITitleReader.swift`, `AppDelegate.swift`, `NotchView.swift`, `Views_Session.swift`, `Views_InstrumentSession.swift` |
| Black Box mission replay index/timeline store & playback transport | `Core_Replay.swift` (`ReplayStoreMachine`, `ReplayPlaybackMachine`, `ReplayIndexPhase`, `ReplayTimelinePhase`, `ReplayPlayPhase`, `ReplayLogic`) | `SessionStore.swift`, `SessionReplayService.swift`, `Views_Session.swift`, `Views_SessionReplay.swift` |
| Tactile haptics cadence, acoustic engine & trigger, blueprint wallpaper & specimen exporter | `Core_CraftState.swift` (`HapticCadenceMachine`, `AcousticEngineLifecycleMachine`, `AcousticTriggerState`, `BlueprintWallpaperMachine`, `DailyWallpaperGate`, `SpecimenExporterMachine`) | `CraftEngine.swift`, `WallpaperGenerator.swift`, `SpecimenExporter.swift`, `Views_Specimen.swift`, `Views_Menus.swift`, `AppDelegate.swift` |
| Sessions deck & keys, cost drill-down drawer, cursor stack, dual-axis focus, time/chart inspection, panel height, bounded LRU, animation gate, banners & tab transitions | `Core_UIState.swift` (`SessionDeckMachine`, `SessionDeckMode`, `SessionKeyRouter`, `CostDrillDownMachine`, `CostDrillDownState`, `CostDrillDownPhase`, `CursorStackState`, `ModelFocusState`, `TokenFlowFocus`, `ChartInspectionState`, `PolarChronometerInspectionState`, `MonthElevationFocus`, `YearContourHoverTarget`, `PanelHeightState`, `BoundedLRUState`, `TransientBannerState`, `TabTransitionState`, `TelemetryAnimationGate`) | `Views.swift`, `Views_Time.swift`, `Views_Session.swift`, `Views_SessionReplay.swift`, `Views_Instrument*.swift`, `Views_Cards.swift`, `Views_Common.swift`, `UsageStore.swift`, `SessionStore.swift` |
| Read-only local Git outcome parser, period windows & 150 ms probe | `Core_GitOutcome.swift` (`GitOutcomeLogic`) & `Core_Models.swift` (`WorkspaceGitOutcome`, `WorkspaceGitRepoStatus`, `GitOutcomeQueryWindow`) | `GitOutcomeService.swift`, `UsageStore.swift`, `Views_InstrumentCost.swift`, `Views_Cards.swift` |
| GitHub Releases update checker, SemVer parser, manual-check state, skip/notify persistence & one-time system notification | `Core_UpdateState.swift` (`UpdateCheckerMachine`, `UpdateCheckerState`, `SemanticVersion`, `UpdateReleaseParser`, `UpdateBannerDisplay`) | `UpdateService.swift`, `UsageStore.swift`, `AppDelegate.swift`, `Views.swift`, `Views_Menus.swift` |
| Zero-Python native usage scanner, LiteLLM pricing catalog, floor enforcement & pricing refresh/backoff | `Core_NativeScanner.swift` (`NativeScannerLogic`, `NativePricingCatalog`, `PricingRefreshMachine`, `PricingRefreshState`, `PricingRefreshPhase`, `PricingRefreshEvent`, `PricingRefreshEffect`) | `NativeUsageScanner.swift`, `UsageStore.swift` |
| Multi-harness opt-in data source selection, external JSONL parsers, brand glyphs, model bucketing & credential locator | `Core_UsageState.swift` (`DataSourceSelectionMachine`, `DataSourceSelectionState`, `DataSourceSelectionEvent`, `DataSourceSelectionEffect`), `Core_Models.swift` (`AgentSource`, `UsageSourceFilter`, `ExternalModelBucket`), `Core_ExternalParsers.swift` (`ExternalParsersLogic`), `Core_CredentialLocator.swift` (`CredentialLocator`) | `UsageStore.swift`, `ExternalUsageScanner.swift`, `QuotaService.swift`, `SessionStore.swift`, `UsageArchive.swift`, `AgentSourceGlyph.swift`, `Theme.swift`, `Views_Menus.swift`, `Views.swift`, `Views_Cards.swift`, `Views_Plan.swift`, `Views_Session.swift`, `Views_SessionReplay.swift`, `NotchView.swift` |
| Multi-device cloud sync lifecycle, hardware migration prompt gate, debounce/throttle & cross-device aggregation | `Core_SyncState.swift` (`CloudSyncMachine`, `CloudSyncState`, `CloudSyncPhase`, `CloudSyncEvent`, `CloudSyncEffect`, `CloudSyncDestination`, `CloudSyncErrorKind`, `CloudSyncTiming`, `SyncDeviceMeta`, `SyncIdentityRecord`, `PendingHardwareMigration`, `HardwareMigrationResolution`, `SyncExportPolicy`), `Core_UsageArchive.swift` (`UsageArchiveData` v7, `ArchivedWorkspace`, `MultiDeviceArchiveLogic`), `Core_AGYLocator.swift` (sync path helpers & `.icloud` placeholder parsing) | `CloudSyncService.swift`, `UsageArchive.swift`, `UsageStore.swift`, `AppDelegate.swift`, `Views_Menus.swift` |

Never add raw parallel booleans (like `preventClose`, `isStarted`+`fsHealthy`+`pollInterval`, `isPointingCursor`, `isChecking`, `displayedTab`, dead `NotchViewModel.anyBusy`, raw `NSCursor.push/pop`, or shared `isLoading`) in app shells when a state-machine transition belongs in `Core_*State.swift`. See `docs/STATE_MACHINES.md` for both the full registry and intentionally stateless/local boundaries.

## Single Source of Truth (Anti-Split-Brain Rule)

- **Paths & SQLite URIs**: Always call `AGYLocator` (`Core_AGYLocator.swift` — including `AGYLocator.subagentsDir`, `AGYLocator.candidateAnnotationPaths`, `AGYLocator.oauthCredsPaths`, `AGYLocator.conversationSummariesDBPaths`, `AGYLocator.sqliteReadOnlyURIs`, and Cloud Sync path helpers `syncIdentityPath`, `defaultICloudDriveSyncDir`, `syncRoot`, `syncDevicesDir`, `syncDeviceDir`, `syncDeviceMetaPath`, `syncDeviceShardPath`, `icloudPlaceholderUnderlyingName`), never hardcode `~/.gemini/...`, `subagents/`, `annotations/*.pbtxt`, `oauth_creds.json`, `state.vscdb`, `Mobile Documents`, `com~apple~CloudDocs`, `sync-identity.json`, or `devices/` paths in app files.
- **Session / Transcript / Swarm / Subagent / Annotation parsing**: Always call `SessionLogic` (`Core_Sessions.swift`, `Core_MonitorState.swift`) and `TranscriptParse` (`Core_Transcript.swift`). Never duplicate `lsof`/presence lock extraction, `.pbtxt`, `swarm/members.json`, `subagents/*.json`, or status inference in `SessionMonitor.swift`, `AITitleReader.swift`, or `SessionReplayService.swift`.

## Cross-Language & Version Lockstep

- **Zero bundled Python in `.app` (`v3.0.0+`)**: Usage/active-time scanning runs natively in Swift (`Core_NativeScanner.swift` + `NativeUsageScanner.swift` via `mmap`, SWAR UTF-8 pre-filtering, read-only `libsqlite3`, and `scan-cache-v4.bin`). `Sources/UsageScriptClient.swift` and `Resources/analyze_usage.py` are permanently removed; `scripts/check.sh --build` and CI enforce zero `.py` files inside `build/AGYMonitor.app`.
- **Golden Oracle (`Tests/Fixtures/reference_scanner.py`)**: Test-only Python reference scanner used by `Tests/test_native_oracle_parity.py` to verify 100% differential parity (tokens, API-equivalent cost, cache cliffs, top workspaces, DST active time, and diagnostics) against `NativeUsageScanner`. Never bundle it in `.app`.
- **Model tier order & classification**: `ModelClass.allCases` and `ModelClass.classify(_:)` in `Sources/Core_ModelClass.swift` MUST match `MODEL_CLASSES` and `classify_model(raw)` in `Tests/Fixtures/reference_scanner.py`:
  - Tier order (high → low): `carbon`, `argon`, `neon`, `hydrogen`, `flash`, `claude`, `other`.
  - Classification precedence: `hydrogen` / `flash-worker-agy` → `argon` → `neon` (BEFORE `orchestrator`!) → `carbon` / `orchestrator` / `gemini+pro` / `ultra` → `flash` / `lite` → `claude` / `opus` / `sonnet` / `haiku` → `other`.
- **Version lockstep**: `Info.plist` (`CFBundleShortVersionString`), `Sources/Core_NativeScanner.swift` (`NativeScannerLogic.version`), `Sources/QuotaService.swift` (`appVersion` fallback), and `Tests/Fixtures/reference_scanner.py` (`__version__`) must stay identical.
- **Archive & scan-cache schemas (`UsageArchiveData.currentSchema`, `NativeScannerLogic.scanCacheFormatVersion`)**: Bump whenever `ModelClass` keys or aggregation/cache semantics change so stale archive shards and `scan-cache-v4.bin` cleanly rebuild.
- **Brand glyphs & theme parity**: `Sources/AgentSourceGlyph.swift` renders pure-vector monochrome marks for `.antigravity` (delegating to standalone `Sources/AGYLogo.swift`, which must stay dependency-free for `build.sh:63`), `.codex` (OpenAI 6-petal interlocking Blossom), and `.claudeCode` (radial spark); `Tests/test_agent_source_style.py` verifies glyph raster parity and all 7 Studio Theme presets × Light/Dark/Notch (`AGYTheme.bucketStyleRevision`).
- **Delegation manifest & read-only boundary**: See `docs/DELEGATION_MANIFEST_SPEC.md` and `docs/MULTI_HARNESS_UX_SPEC.md` for `agy2codex` `app-server` v2 fields, sandboxed `stream.jsonl` tailing (`O_NOFOLLOW`, `<= 24 KiB`), and validated read-only `codex://threads/<threadId>` deep links.
- **Compatibility floors**: macOS 13+ for Swift; macOS system Python 3.9+ for the test-only Golden Oracle `Tests/Fixtures/reference_scanner.py` and `Tests/test_*.py` (`from __future__ import annotations`, no `match`/`case`).

## Verification Commands

```bash
# Fast daily check (plist + py_compile Golden Oracle & tests + Python unit/parity/oracle tests + swift test)
bash scripts/check.sh

# Full CI-equivalent check including universal app build, zero-Python bundle guard & strict codesign verify
bash scripts/check.sh --build
```
