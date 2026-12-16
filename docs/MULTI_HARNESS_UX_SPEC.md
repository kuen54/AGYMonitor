# AGYMonitor Multi-Harness UX & Visual Architecture (`v3.4.0`)

This document records the shipped architectural and visual design decisions for **AGYMonitor v3.4.0** across Antigravity (`AGY`), OpenAI Codex (`agy2codex` `app-server` v2), and Claude Code.

---

## 1. Design Principles

1. **Craft & Theme Integrity**: Every glyph, swatch, focus indicator, and chart layer obeys the active Studio Theme preset (`Monolith`, `Google`, `Blueprint`, `Risograph`, `Amber`, `Racing`, `Volt` × Light / Dark / Notch). No macOS default focus rings bleed through custom chrome, no alien third hues break 2-ink palettes, and no redundant prefixes (`≈`) clutter narrow telemetry wings.
2. **Glanceable & Zero Redundant Chrome**: As a menu bar / notch instrument, core status must be readable in under one second — flat stacked multi-source quotas on Plan, one unified `26pt` source filter strip on Cost / Tokens, and one unified `28pt` range + source toolbar on Time.
3. **Tactile & Physical Honesty**: Hovering discrete daily data on smooth ridge plots snaps magnetically to exact daily data coordinates (`crosshair elevation === HUD readout === clicked drill-down day`), pairing silky transitions with crisp haptic detents.
4. **Strict Read-Only Security Boundary**: AGYMonitor never executes shell commands on behalf of the user, never injects keystrokes into terminal panes, and never writes to `agy2codex` control sockets.

---

## 2. Shipped Modules (`M1–M8` + Final Polish)

### M1 — Zero System Blue Focus Rings
- All custom macOS 14+ `.focusable(...)` controls (`TelemetryStaticSafeActionModifier` in `Views_Common.swift`, `PlanStaticSafeTapModifier` in `Views_InstrumentPlan.swift`, `LiveFocusableActionModifier` in `Views_Session.swift`) apply `.focusEffectDisabled(true)`.
- macOS 13 fallback (`LegacyKeyboardActionNSView`) uses `focusRingType = .none` and a no-op `drawFocusRingMask()`.
- Full keyboard navigation (`↑/↓/←/→/↵/Esc`), VoiceOver traits/actions, and `isStaticRender` purity remain intact.

### M2 — Pure-Vector Monochrome Brand Marks (`AgentSourceGlyph.swift`)
- `.antigravity` delegates to standalone `AGYLogo.cgPath` (keeping `AGYLogo.swift` dependency-free for `build.sh:63`).
- `.codex` renders a faithful 6-fold interlocking **OpenAI Blossom** geometry with consistent `.winding` / `.evenOdd` fill parity and crisp apertures at `11–14pt @2x`.
- `.claudeCode` renders a balanced radial spark glyph.
- Verified automatically across sizes and coordinate flips by `Tests/test_agent_source_style.py`.

### M3 — Flat Stacked Multi-Source Plan Tab (`Views_Plan.swift`, `Views_InstrumentPlan.swift`, `Core_QuotaState.swift`)
- Removed the master-detail overview switcher (`PlanSourceOverviewRows`) so all enabled sources stack directly in canonical order (`AGY`, `Codex`, `Claude Code`), separated by subtle tinted `28pt` source bands (with no redundant `05.x` numbering in multi-source mode and a single `FIG. 05` colophon at the bottom).
- Removed the meaningless `1.5pt` blue balance progress bar from `aiCreditsSection` across both Instrument and Classic modes, collapsing multi-source AI Credits into a clean `28pt` inline strip.
- **Real-world Codex `7D` Promotion**: Shared `PlanSummaryBuilder.partitionCodexInstrumentWindows` promotes observed main `"codex"` `5H` (`300m`) and `7D` (`10080m`, ±60s tolerance via `QuotaPaceLogic.isWeeklyWindowDuration`) windows:
  - Single main window (`7D`-only, matching current Codex Pro accounts): renders **one centered 270° `OrbitalQuotaDial`** on the `420pt` midline with zero filler columns.
  - Dual main windows (`5H` + `7D`): renders symmetric 50/50 dual 270° dials aligned to AGY's centerline.
  - Additional scoped windows render in a 2-column compact vernier strip below.
- Independent per-source `.loading` / `.failed` / `.noAccount` / `.unobserved` strips with scoped Retry and finite multi-source `PlanFlatLayoutBucket` / `PanelHeightKey` memory (synced in `docs/STATE_MACHINES.md`).

### M4 — Live Tab `agy2codex` `app-server` v2 & `codex://threads/<id>` Deep Link
- Canvas-connected parent→child delegation trees with direct left-click controls and a left-clickable `/compact` chip.
- Additive `app-server` v2 manifest ingestion (`backend`, `phase`, `activeTurnId`, `controlSocketPath` [read-only signal], `managedWorktree`, `timings`) and `phase == "finalizing"` stalled suppression.
- **Sandboxed Live Stream Preview (`DelegationTailReader`)**: On-demand async tailing of the last `<= 24 KiB` of `<delegationsDir>/jobs/<safeJobId>/stream.jsonl` (fallback `events.jsonl`) only while a drawer is expanded — ignoring untrusted JSON `jobDir`, enforcing `O_NOFOLLOW` symlink rejection and `O_NONBLOCK` + `S_IFREG` regular-file checks, stripping secrets, and isolating rounds.
- **One-Click `Codex ↗` Deep Link (Option A Read-Only)**: Strictly validated `SessionLogic.buildCodexThreadDeepLink(threadId:)` (`[A-Za-z0-9._-]`, 8–128 bytes, non-synthetic) launches `codex://threads/<threadId>` when a registered handler (`com.openai.codex`) is installed — for both delegated Codex child rows and standalone Codex top-level sessions (`SessionJumper.swift`), alongside `Parent ↗`, `[AGY]→[CDX]` Black Box Replay, and read-only `Copy Watch` / `Copy Steer` / `Copy Takeover` / `Copy Resume`. See `docs/DELEGATION_MANIFEST_SPEC.md`.

### M5 — Theme-Native Multi-Harness Palette (`Theme.swift`, `bucketStyleRevision = 4`)
- Eliminated hardcoded alien cyan/purple colors across `externalBucketColor` and `replayHarnessAccent`.
- Dual-ink presets map Codex onto `accentSecondary` tonal steps + distinct patterns/lithologies and Claude onto neutral graphite steps; `Monolith` stays purely monochrome + cobalt/slate; `Google` stays inside the 4-color spectrum; single-source views (`CDX` / `CC`) promote their primary model to `theme.accent` via `AGYTheme.singleSourcePrimary`.

### M6 — Global TPS `≈` Cleanup
- Removed redundant `≈` prefixes across `NotchView.swift`, `Views_InstrumentSession.swift`, and `Views_Session.swift`, preserving estimation disclosures in hover tooltips (`liveTpsHelp`).

### M7 — Unified Single-Layer Source Switching & Single-Row `28pt` Time Toolbar
- Deleted the redundant below-Hero `UsageSourceSplitBar`.
- Cost & Tokens share a single fixed `26pt` `UsageSourceFilterStrip` with uniform selection rules (`surfaceRaised` plate + `1.5pt theme.accent` bottom rule on the selected cell only, zero overlapping ribbon) and conserved source share percentages + amber partial indicator.
- Time merges range tabs (`WEEK | MONTH | YEAR`, left primary underline) and compact source pills (`ALL / AGY / CDX / CC`, right subordinate capsule pills without a second underline) into a single `28pt` toolbar row verified across all 4 locales (`en`, `zh-Hans`, `zh-Hant`, `ja`).

### M8 — Physically Honest Magnetic Node-Snap Hover (`Core_Instruments.swift`, `Views_SignalPlot.swift`)
- `InstrumentMath.magneticSnapDayPosition` locks the reticle dead-center on precomputed daily anchors (`dayAnchorPoints`) within a `±34%` deadzone and glides smoothly via cubic smoothstep across day midpoints into the neighbor node, backed by `nodeDotsLayer`, `snapHaloLayer`, haptic detents, and zero warm-frame heap allocations.

### Storage & Concurrency Foundations
- **Archive Schema v7** (`Core_UsageArchive.swift`): Persisted optional `utcIntervals` & `extraTimeLayers` (DST spring-forward/fall-back & ±2-day date-line safe), non-cascading two-phase persistence with `dirtyPendingMonths` retry.
- **Native Scan Cache v4** (`scan-cache-v4.bin`): Exact `stem` + `memcmp` snapshot verification, `.abortIOError` WAL guard, and atomic `ExternalAuthGuard` revocation.
