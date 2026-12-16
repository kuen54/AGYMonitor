# AGYMonitor Read-Only Delegation Manifest v1 Specification

AGYMonitor observes cross-agent delegations (for example, an Antigravity session delegating work to OpenAI Codex CLI or another external agent harness) through an **open, tool-agnostic, read-only JSON manifest protocol**.

Any orchestrator, wrapper script, or CLI harness can surface live cross-agent progress, 04.1 Radar parent–child links, urgency bubbling, safe takeover commands, and Cross-Harness Combined Black Box Replay in AGYMonitor simply by writing Delegation Manifest v1 files.

> **Strict Read-Only Contract**: AGYMonitor NEVER creates, modifies, or deletes manifest files, NEVER spawns or terminates delegated child processes, and NEVER executes arbitrary commands from manifest JSON.

---

## 1. Storage Location & Atomic Write Discipline

### Canonical Directory

```text
~/.gemini/antigravity-cli/delegations/<jobId>.json
```

Resolved exclusively through `AGYLocator.delegationsDir(home:envDelegationsDir:)` (`Sources/Core_AGYLocator.swift`).

### Environment Override Precedence

When AGYMonitor reads the process environment via `AGYLocator.resolvedDelegationsEnvDir(environment:)`, overrides are checked in order:

1. `AGY_DELEGATIONS_DIR` — tool-agnostic standard override
2. `AGY2CODEX_DIR` — reference harness override
3. `DELEGATE_CODEX_DIR` — legacy compatibility override
4. Default: `~/.gemini/antigravity-cli/delegations`

### File & Atomicity Rules

- **Filename Binding**: `<jobId>.json`, where `jobId` passes `AGYLocator.isSafeConversationId` (non-empty, no leading `.`, no `..`, no `/` or `\`, no NUL or ASCII control characters). Both live monitoring (`SessionMonitor`) and Black Box Replay (`SessionReplayService`) share ONE strict decoder (`SessionLogic.parseDelegationManifestJSON(_:expectedFilename:)`) that rejects any manifest whose filename stem does not match `jobId` (preventing misnamed files from spoofing another job's round or metadata).
- **Atomic writes**: Writers MUST write to a dot-prefixed temporary file in the same directory (e.g., `.tmp-<jobId>-<pid>.json`) and atomically `rename(2)` it over `<jobId>.json`. AGYMonitor ignores dot-prefixed entries and non-`.json` files.
- **Size guard**: Empty files (`0` bytes) and files larger than `256 KiB` are skipped. Reads are stat-cached by `(size, mtime)`.

---

## 2. Manifest JSON Schema (`schemaVersion: 1`)

### Example Payload

```json
{
  "schemaVersion": 1,
  "jobId": "20261215-110210-a1b2c3d4",
  "harness": "agy2codex",
  "parentConversationId": "9aa33225-ae74-4386-9e1a-6bc707509d14",
  "rootConversationId": "51cdf03b-9075-482e-b3ba-9de4b9732b37",
  "parentAppDataDir": "/Users/alice/.gemini/antigravity-cli",
  "parentSource": "antigravity",
  "childSource": "codex",
  "childThreadId": "0199a001-bbbb-7000-8000-000000000001",
  "childPid": 4242,
  "supervisorPid": 4241,
  "repoRoot": "/Users/alice/Developer/project",
  "workDir": "/Users/alice/.codex/worktrees/4ef2/project",
  "isWorktree": true,
  "baseCommit": "abc1234",
  "title": "Implement settings panel",
  "model": "gpt-6.3-astra",
  "effort": "high",
  "mode": "yolo",
  "round": 1,
  "state": "running",
  "lastTool": "edit:SettingsPanel.swift",
  "startedAt": "2026-12-15T11:02:10Z",
  "lastEventAt": "2026-12-15T11:03:02Z",
  "endedAt": null,
  "errorSummary": null,
  "takeoverCommand": "codex resume --all --include-non-interactive 0199a001-bbbb-7000-8000-000000000001"
}
```

### Field Reference

Parsed by `SessionLogic.parseDelegationManifestJSON(_:)` into `DelegationManifestRecord` (`Sources/Core_Models.swift`, `Sources/Core_Sessions.swift`). Unknown fields are ignored safely for forward compatibility.

| Field | Type | Required | Default | Semantics |
|---|---|---|---|---|
| `schemaVersion` | `int` | Recommended | `1` | Must be a positive integer (`>= 1`). Invalid or `<= 0` values reject the manifest. |
| `jobId` | `string` | **Yes** | — | Unique delegation job ID. Must pass `AGYLocator.isSafeConversationId`; takeover commands additionally require `SessionLogic.isSafeShellToken`. |
| `harness` | `string \| null` | Optional | `null` | Orchestrator identifier (trimmed, lowercased, validated as a safe shell token). Used strictly against the takeover allowlist in §4. |
| `parentConversationId` | `string \| null` | Optional | `null` | Immediate parent session ID (e.g., Antigravity `ANTIGRAVITY_CONVERSATION_ID`). Primary Radar & Replay link key. |
| `rootConversationId` | `string \| null` | Optional | `null` | Root/coordinator session ID (e.g., `ANTIGRAVITY_ROOT_CONVERSATION_ID`). Fallback link key when an intermediate Swarm worker is offline. |
| `parentAppDataDir` | `string \| null` | Optional | `null` | Parent runtime data directory hint. |
| `parentSource` | `string` | Optional | `"antigravity"` | Parent harness source: `"antigravity"`, `"codex"`, or `"claude_code"`. |
| `childSource` | `string` | Optional | `"codex"` | Child harness source: `"codex"`, `"claude_code"`, or `"antigravity"`. |
| `childThreadId` | `string \| null` | Optional | `null` | Child harness thread/session ID. Primary key for live session binding, takeover resume, and Cross-Harness Replay. |
| `childPid` | `int \| null` | Optional | `null` | Live child process PID (`> 0`). Used for liveness checks and constrained PID fallback when `childThreadId` is not yet known. |
| `supervisorPid` | `int \| null` | Optional | `null` | Live supervisor/orchestrator PID (`> 0`). Used for liveness checks alongside `childPid`. |
| `repoRoot` | `string \| null` | Optional | `null` | Canonical Git repository root path. |
| `workDir` | `string \| null` | Optional | `null` | Effective working directory (defaults to `repoRoot` via `effectiveWorkDir`). |
| `isWorktree` | `bool` | Optional | `false` | When `false`, symlink-equivalent in-place paths (`/private/tmp` ↔ `/tmp`, `/private/var` ↔ `/var`) unify onto the parent's Radar hub; when `true`, the isolated worktree gets its own linked hub. |
| `baseCommit` | `string \| null` | Optional | `null` | Base Git commit SHA captured when delegation started. |
| `title` | `string \| null` | Optional | `null` | Short task title (sanitized via `TranscriptParse.cleaned`). |
| `model` | `string \| null` | Optional | `null` | Delegated model slug (used as fallback model hint for live telemetry and Replay). |
| `effort` | `string \| null` | Optional | `null` | Reasoning effort tier hint (e.g., `"medium"`, `"high"`, `"ultra"`). |
| `mode` | `string \| null` | Optional | `null` | Execution mode hint (e.g., `"yolo"`, `"workspace"`). |
| `round` | `int` | Optional | `1` | Multi-round delegation counter (clamped `>= 1`). Higher rounds supersede earlier snapshots of the same `jobId`. |
| `state` | `string` | Recommended | `"unknown"` | Lifecycle state (see §3). Case-insensitive on parse. |
| `lastTool` | `string \| null` | Optional | `null` | Structured live-activity hint (see §5). |
| `startedAt` | `ISO-8601 \| null` | Optional | `null` | Job start timestamp (RFC 3339 / ISO-8601 UTC). |
| `lastEventAt` | `ISO-8601 \| null` | Optional | `null` | Most recent child event heartbeat. Drives startup grace and `STALLED` detection. |
| `endedAt` | `ISO-8601 \| null` | Optional | `null` | Terminal completion/failure timestamp. |
| `errorSummary` | `string \| null` | Optional | `null` | Short fault summary (redacted before display). |
| `takeoverCommand` | `string \| null` | Optional | `null` | Optional canonical native resume hint (e.g., `codex resume --all --include-non-interactive <threadId>`). Never interpolated verbatim (see §4). |

### Optional app-server v2 fields

The manifest stays at schema version 1. Older writers can omit all of these fields. Missing or null strings and dates have no value. Unknown phase names produce no badge.

| Field | Type | Live behavior |
|---|---|---|
| `backend` | string | `app-server` adds a drawer tag and enables the running Watch fallback. `exec` retains the existing copy action. |
| `phase` | string | While running, `thinking`, `executing_command`, `editing_files`, `responding`, `planning` and `finalizing` display THINK, CMD, EDIT, REPLY, PLAN and FINAL. |
| `activeTurnId` | string | Non-empty turn identity required for Copy Steer. A turn change invalidates old actions. |
| `controlSocketPath` | string | Metadata only. AGYMonitor never opens, connects to or writes to the socket. |
| `managedWorktree` | boolean | Defaults to false. Either worktree flag enables the WORKTREE tag. |
| `jobDir` | string | Informational only. The reader ignores all JSON paths, including any supplied `manifestDir`. |
| `timings` | object | Optional ISO-8601 dates named `spawnedAt`, `initializedAt`, `threadReadyAt`, `turnStartedAt`, `firstEventAt`, `turnCompletedAt` and `finalizedAt`. Startup duration spans spawn to turn start when both exist in order. |

---

## 3. Lifecycle States

`DelegationState` (`Sources/Core_Models.swift`) defines 8 canonical states (unrecognized strings decode safely as `unknown`):

| State | Category | Meaning & AGYMonitor Behavior |
|---|---|---|
| `starting` | Active | Job spawned; child thread or PID may not yet be visible. Treated as live active while `childPid`/`supervisorPid` is alive OR within a **10 s startup grace window** from `lastEventAt ?? startedAt` when PIDs are not yet recorded. |
| `running` | Active | Child actively executing. Treated as live active while `childPid` or `supervisorPid` is present in the OS process table. If neither PID is alive, treated as an unexpected exit (`PROCESS EXITED` fault within the 120 s attention window). |
| `done` | Terminal | Child completed cleanly. Draining child processes remain folded and acoustically suppressed for up to **30 s** after `endedAt ?? lastEventAt`. |
| `need_parent_input` | Terminal (Actionable) | Child paused/exited requesting parent or human input. Surfaces `INPUT` (`waiting` urgency) on the parent row during the **120 s** attention window without adding a phantom exited child node; emits at most one acoustic ping and Notch alert per `jobId:round`, clearing automatically on Round `N+1` or terminal resolution. |
| `blocked` | Terminal (Fault) | Child cannot proceed due to an external blocker. Bubbles `ERR` urgency to the parent within the **120 s** attention window. |
| `failed` | Terminal (Fault) | Child terminated with an error. Bubbles `ERR` urgency to the parent within the **120 s** attention window (suppressed if a non-busy parent has already updated > 30 s after the fault). |
| `human_takeover` | Terminal (Unfolded) | Human explicitly took over the child session. AGYMonitor does **not** fold the resumed interactive session under the parent so the human can monitor it independently. |
| `cancelled` | Terminal | Job cancelled cleanly. Suppresses attention and folds draining teardown. |

When multiple manifests share a `jobId`, `SessionLogic.latestDelegations(_:)` deterministically picks the highest `(round, timestamp, statePrecedence)` version before liveness checks.

---

## 4. Security Model: `harness` Allowlist & Takeover Command Resolution

AGYMonitor offers read-only copy actions in the Live detail drawer that place a normalized shell command on the clipboard without executing it. Before any copy, secondary parent/child focus, or Replay jump executes, `SessionStore` re-verifies the full immutable `DelegationActionFingerprint` (`key`, `parentSessionKey`, `rootSessionKey`, `childSessionKey`, `verifiedThreadId`, `state`, `kind`, `harness`, `actionCapability`, `handoffOnlyCommand`, `expectedCommand`) plus live source authorization against the latest `DelegationResolution` (showing `"taskUpdated"` if ANY field changed instead of silently acting on another item). Because manifest files live on disk and may originate from any third-party script, `SessionLogic.buildFullTakeoverCommand` and `SessionLogic.resolveDelegationActionCapability` enforce strict command construction rules:

1. **Strict Shell-Token, Identity-Type & Harness JobId Validation (`SessionLogic.isSafeShellToken` / `isSafeAgy2CodexJobId`)**:
   - Generic token: ASCII-only, length `1...256`, no `..`, starts with `[A-Za-z0-9]` (blocks leading `-` CLI flag injection), remaining characters `[A-Za-z0-9._:-]`.
   - `agy2codex` / `delegate-codex` harness capability additionally requires `isSafeAgy2CodexJobId`: UTF-8 length `<= 128` bytes and **no `:`** separator.
   - Temporary synthetic IDs (`__agy_synth__\u{001F}*`, `codex-job-*`, `codex-proc-*`, `cc-proc-*`, `proc-*`) are NEVER accepted as verified resume threads.
   - Missing/`null` `childThreadId` is distinct from type-error or blank `childThreadId` (e.g. `42`, `true`, `""`, `"   "`): type-error or blank identity fields (`childThreadId`, `parentConversationId`, `rootConversationId`) are rejected at parse time and NEVER downgraded to `nil` for `takeoverCommand` extraction or PID fallback. Invalid non-empty `childThreadId` strings also return `nil` / `.none` without fallback.
   - Explicit unknown or blank (`""` / `"   "`) `parentSource` or `childSource` values (distinct from omitted/`null` defaults) are rejected at manifest parse time (`SessionLogic.parseManifestSource`) so unrecognized or malformed harnesses never default to Codex or receive `codex resume` commands. Same-round conflicting manifests claiming differing parents for the same `(childSource, jobId, round)` are also rejected.

2. **Strict `harness` Allowlist (`SessionLogic.supportedTakeoverHarnesses`)**:
   - Only explicitly allowlisted lock-aware harnesses may emit a `<harness> takeover <jobId>` prefix:
     ```swift
     public static let supportedTakeoverHarnesses: Set<String> = ["agy2codex", "delegate-codex"]
     ```
   - Any omitted, unknown, third-party, or malicious `harness` value (e.g., `null`, `"custom-third-party"`, `"sh"`, `"rm"`, `"agy2codex; id"`, `"../evil"`) is **never** interpolated into the command.

3. **Canonical Fallback & Never-Interpolate `takeoverCommand`**:
   - Raw `takeoverCommand` JSON values are NEVER copied verbatim to the clipboard.
   - When `childThreadId` is absent for a `.codex` child, AGYMonitor accepts `takeoverCommand` solely to extract a validated trailing token from the exact grammar `codex resume [--all] [--include-non-interactive] <safeToken>` with zero shell metacharacters.

4. **Command & Capability Resolution Matrix (`DelegationActionCapability`)**:

| `harness` | `childSource` | State / Valid `childThreadId` | Primary Capability & Clipboard Command |
|---|---|---|---|
| Any | Any | `need_parent_input` (with live parent) | `.jumpParent` — focuses parent AGY session (no takeover needed) |
| In allowlist (`agy2codex` / `delegate-codex`, valid `<=128` & no `:`) | `codex` | Active/Fault + Verified `tid` | `.copyTakeover`: `<harness> takeover <jobId> && codex resume --all --include-non-interactive <tid>` |
| In allowlist (`agy2codex` / `delegate-codex`, valid `<=128` & no `:`) | `codex` | `starting` + No `tid` yet | `.awaitingThread` (never disguises stop-only as resume; secondary `handoffOnlyCommand` available in detail drawer) |
| In allowlist (`agy2codex` / `delegate-codex`, valid `<=128` & no `:`) | `codex` (no `tid`) or non-`codex` | `running`/Fault | `.copyHandoffOnly`: `<harness> takeover <jobId>` |
| `null`, unknown, or untrusted | `codex` | Active/Fault + Verified `tid` | `.copyResume`: `codex resume --all --include-non-interactive <tid>` |
| Invalid `jobId`/`tid`, `unknown` state/source, or no command | Any | Any | `.none` (no executable text offered) |

Third-party orchestrators therefore work zero-config: omit `harness` (or set any custom name) and populate `childThreadId`, and AGYMonitor automatically provides the universal native `codex resume --all --include-non-interactive <tid>` command.

### Live navigation and command copies

The row prioritizes Parent ↗ for `need_parent_input`. Otherwise Codex ↗ opens an authorized Codex child when its thread ID is valid and LaunchServices reports a handler. The panel refreshes this probe on open. Running app-server jobs fall back to Copy Watch, then the existing capability matrix applies. The drawer keeps navigation and clipboard actions separate.

- For running `agy2codex` jobs, Copy Watch builds `agy2codex watch <jobId>`. Copy Steer also requires `backend == "app-server"` and a non-empty `activeTurnId`. It builds `agy2codex steer <jobId> --message ""`. Both require a shell-safe job ID of at most 128 ASCII characters without a colon. AGYMonitor never executes these commands or inserts them into a terminal.
- The only deep link is `codex://threads/<threadId>`. Accept 8–128 ASCII letters, digits, dots, underscores or hyphens. Reject synthetic process/job IDs, `..`, whitespace, controls, slash, query, fragment and percent escapes. Recheck the enabled child source, authorization epoch and live fingerprint before opening a child. A stale click reports `taskUpdated`. Standalone Codex desktop sessions use the same validation and fall back to app activation if opening fails.
- Opening the thread leaves the running worker and repository lock untouched. Use Codex for observation while it runs. For lock-aware jobs, copy and run Takeover before editing or sending messages.

### Read-only stream preview

The live scanner records its own `AGYLocator` delegations directory. Only the expanded, visible Live drawer for an enabled child source polls once per second. Collapse, tab switch, panel hide, disappearance or authorization change ends the task. Static rendering performs no file reads. The store checks the authorization epoch before reading and again before delivering entries.

A utility queue opens the configured root with `O_NOFOLLOW_ANY` and pins `jobs/<safeJobId>` with directory-relative `openat` calls using `O_DIRECTORY | O_NOFOLLOW`. The reader opens `stream.jsonl` read-only with `O_NOFOLLOW | O_NONBLOCK` and tries `events.jsonl` only if the stream is absent. It requires a regular file via `fstat`. No JSON path participates. For each drawer, the reader caches the last parsed entries by source, job, round, device, inode, nanosecond mtime and size.

On change it seeks to the last 24 KiB at most. Malformed fragments, unrelated metadata and explicitly different rounds are skipped. The latest five structured command, file, agent, reasoning, plan, steer or turn summaries appear in file order. Only adjacent text deltas for the same item are combined when structured entries are absent. The preview uses redacted command heads and basenames, omits steer message bodies and strips controls.

---

## 5. Live Activity Hints, Radar Linking, Folding & Urgency Bubbling

### Structured `lastTool` Prefixes

`SessionLogic.formatLiveActivityFromManifestTool(_:)` formats compact, privacy-scrubbed subtitles (stripping `/Users/...` path segments):

- `thinking` / `thinking:...` → `Thinking…`
- `planning` → `Planning`
- `cmd:<command>` → `Run <sanitized head>` (unwraps `sh/zsh/bash -lc "..."`)
- `edit:<path>` → `Edit <basename>`
- `read:<path>` → `Read <basename>`
- `mcp:<tool>` → `MCP <tool>`
- `search[:<query>]` → `Search [query]`
- `collab[:<op>]` → `Collab [op]`
- `error:<msg>` → `Err <msg>`

### Thread-First Binding, Source-Qualified Keys & Headless Visibility

- **Source-Qualified Identity, Graph Validation & Collision-Free Synthetics (`SessionKey` / `DelegationKey`)**: Live deduplication (`SessionLogic.dedupBySessionKey`), parent–child folding, metadata maps, waiting menu, jump targets, `DoneUnseenKeyedState`, and Radar node positions are keyed structurally by `(source, rawId)` rather than colon-joined strings. Before mutating any `SessionInfo` across both active and 30s draining edges, `reconcileDelegationsDetailed` rejects self-loops, duplicate parent ownership, mutual cycles (`A ↔ B`, keeping both native roots intact), and unsupported multi-hop chains (`A → B → C`). Synthetic delegation IDs use a collision-free `\u{001F}`-delimited namespace (`__agy_synth__\u{001F}<source>\u{001F}<jobId>`) checked against live keys. Parented children live in `itemByChildSessionKey` while authorized orphan roots live exclusively in `orphanBySessionKey` (routing to `.root(sessionKey)` on Live and Radar).
- **Safe Activity Redaction**: If safe command or file extraction fails (`cmd:export SECRET=val`, sensitive paths, URLs with query parameters), `formatLiveActivity` / `formatLiveActivityFromManifestTool` NEVER fall back to raw substrings — they emit generic safe labels (`Run command`, `Edit file`, `Read file`, `MCP tool`, `Search`, `Collab`, `Error`).
- **Order-Independent Thread-First Binding (`SessionLogic.delegationBindings`)**: manifests with `childThreadId` bind exclusively to the live session whose `SessionKey` matches `(childSource, childThreadId)`. PID fallback is forbidden when `childThreadId` is set.
- **Constrained PID Fallback**: when `childThreadId` is `nil`, a manifest binds only if `childPid` matches a **unique**, unreserved live session of `childSource` whose start timestamp is within `±30 s` of `startedAt`.
- **Headless Synthesis & Per-Source Orphan Authorization**: active jobs whose child has not yet opened a rollout file (or when external ledger discovery is disabled) still surface as manifest-backed `DelegationItem` entries under their live parent AGY session. Orphan delegated sessions (no live parent) are authorized per `childSource` (`authorizedOrphanSources`), use reconciled stall/fault status for filtering and Notch, and jump ONLY when `matchedLive` with a verified interactive TTY/GUI target. Exited `need_parent_input` items surface in `DelegationResolution.delegationsByParent` with `.jumpParent` without appending a phantom live `SessionInfo` node.

### 420pt-Safe Tree-Nested Delegation Rows, 04.1 Radar & Urgency Bubbling

- **Tree-Nested Projection (`LiveProjection`)**: Top-level session counts remain strictly rooted on non-folded parent/standalone sessions (`SessionLogic.topLevelSessions`), while `DelegationResolution.delegationsByParent` exposes each active delegation (including exited `need_parent_input`, excluding 30s draining teardown) as a compact tree-nested child row under its parent. Parent rows retain their **own** `OriginalParentState` (`liveActivity` / `waitReason`) without being overwritten by child summaries, while matched live children propagate real `liveStatus` / `waitingToolName` / `waitReason` uniformly across filter, badge, and drawer. All urgent children (`error > stalled > waiting`) are always visible; ordinary running children show up to 2 per parent by default plus a focusable `.more` expand row, stably ordered by `(urgency desc, startedAt asc, jobId asc)` and same-status roots stably ordered without `updatedAt` reshuffling.
- **04.1 Radar**: Linked live/fault child sessions remain plotted on the Radar by `SessionKey` with dashed parent–child connectors. `LiveProjection.radarNodeToVisibleRow` provides an O(1) hover map (visible child beacons highlight that exact child row; collapsed child beacons highlight their parent row; orphan roots map to `.root`; filtered-out or draining children are dimmed and non-interactive). Clicking a parented delegated child beacon reveals/expands/scrolls to that exact delegation row and opens its single inline detail drawer.
- **Stall Detection**: Active delegated processes with no heartbeat (`max(rolloutMtime, manifestLastEventAt)`) for **> 180 s** stay `.busy` and raise `isStalled = true` instead of appearing silently `.idle`. A running job in `finalizing` suppresses heartbeat stalls while the supervisor drains. Faults and waiting signals remain independent.
- **Urgency Bubbling & Per-Candidate Notch Priority**:
  - Child urgency (`DelegatedChildUrgency`, highest wins): `error > stalled > waiting > none`.
  - Top-level alert eligibility is strictly unified across `SessionInfo.needsAttention`, Waiting filter, Notch wing, and acoustic chimes: ordinary non-delegated `idle + hasError` roots show inline fault badges without firing waiting chimes or Notch wings, while faulted orphan delegation roots (`isFaultedDelegationRoot`) alert uniformly across all four surfaces.
  - Notch wing builds ALL active `NotchWingAlertCandidate`s per `(ownerSessionKey, reason, delegationKey?)` ordered `parentConfirm > childError/parentError > childStalled/parentStalled > parentInput > childInput > done`, filters dismissed alerts BEFORE ranking, immediately re-ranks remaining waiting candidates on `.dismissedExactPresentation` (so dismissing Child A under Parent P surfaces Child B immediately without waiting for a new scan), validates full `NotchWingPresentation` identity on dismiss, and re-verifies ownership & round before revealing a delegated row in Live.
- **Acoustic Suppression & Decoupled 120s Dedup**: Folded delegated children never emit independent `doneUnseen` completion chimes while their parent is active. `BoundedAcousticDelegationFilter.stabilizeWaitingIds(resolution:now:)` strictly decouples top-level direct parent waiting (`direct\u{1F}<source>\u{1F}<rawId>`) from 120 s bounded source-qualified delegation attention deduplicated strictly by `(childSource, jobId, round)` (`deleg\u{1F}<childSource>\u{1F}<jobId>\u{1F}<round>`). Thus transient dropouts, reparenting, and same-round urgency transitions (`waiting → stalled → error`) do NOT double-chime, while a new round (`R1 → R2`), a different job/source, or a parent's own direct confirmation within 120 s ALWAYS chimes.

---

## 6. Cross-Harness Combined Black Box Replay

When opening Black Box Replay for an Antigravity mission (`SessionReplayService` + `ReplayLogic.mergeDelegatedTracks`):

1. **Reversible Mission Encoding, Threadless Track Namespace & Parent Track Matching**: Mission IDs use a reversible bijection (`ReplayLogic.replaySessionKey` / `decodeReplayMissionKey`: `cdx:<raw>`, `cc:<raw>`, and `agy:<raw>` when an AGY raw ID starts with `cdx:`/`cc:`/`agy:`/`deleg-job:`, else bare AGY `<raw>`), applied uniformly across AGY roots, native AGY child tracks, `parentId`, and SQLite maps via `ReplayLogic.canonicalizeAGYTimelineInputs`. Threadless manifest jobs use a distinct track namespace (`deleg-job:<source>:<jobId>`) so threadless `jobId == x` NEVER merges with or inherits telemetry from a real thread `threadId == x` (`cdx:x`). Manifests with `parentSource == .antigravity` attach to the exact matching track via `parentConversationId` (including Swarm workers at depth 2) or fall back to the mission root via `rootConversationId`, keyed by `(childSource, jobId)`.
2. **Targeted Delegation Seek & Strict Standalone Open (`ReplayStoreMachine`)**: Opening Replay from a delegation row opens the AGY combined replay (root first, verified parent fallback), resolves the exact spawn beam matching `(childSource, jobId, round)` + destination track `source` + `hasVerifiableRoundDispatch == true` (`ReplayLogic.resolveDelegationFocus`), and seeks directly (`ReplayPlaybackEvent.seekToProgress`). For v1 cumulative snapshots at `round > 1` without a verifiable round-specific dispatch timestamp (`roundDispatchTimestamp == nil`), AGYMonitor reports `replayTargetUnavailable` rather than mis-seeking to R1. If the primary root is readable without the target round and fallback is unreadable, AGYMonitor restores the readable root timeline with `replayTargetUnavailable` (using `replayRootUnavailable` only when both root and parent are unreadable). Standalone child-only replay playability is checked asynchronously on a background queue (`checkStandaloneReplayPlayableAsync`, cached per `(sourceAuthEpoch, source, threadId)` with zero synchronous disk scan during drawer render, and re-verified asynchronously on click) and opens via `.openStrictMission` (preserving strict target across background/⌘R refreshes via `.refreshKeepingTarget` and across source disables via `.enabledSourcesChanged`, NEVER silently redirecting to unrelated `missions[0]`).
3. **Opt-In External Rollout Loading, Monotonic `sourceAuthEpoch` & Immediate Purge**: Detailed child rollout steps and nested sub-threads (`CodexThreadIndex`) are loaded only when the corresponding child source (e.g. `.codex`) is enabled in AGYMonitor; otherwise manifest-only synthetic spans (`isSyntheticManifestOnly = true`, `stepCount = 0`, `estimatedCostUSD = 0`) render explicitly without fabricating measured cost/step counts. Any source enable/disable toggle immediately advances `sourceAuthEpoch`, purges disabled external sessions, external-log child fields, metadata maps, `liveTPS`, and acoustic state synchronously via `SessionLogic.pruneForDisabledSources` (rebuilding allowed parented delegations purely from AGY manifests), and invalidates ALL in-flight scans and Replay loads (including AGY-rooted combined replays).
4. **TimeWarp Alignment & Deduplication**:
   - Child steps are projected directly onto the parent's `TimeWarp` coordinate system (extending compression strictly beyond `parentMaxRaw` so parent timestamps remain bit-identical).
   - Multiple jobs sharing the same `childThreadId` consolidate onto one track clipped to their job windows and deduplicated by `CodexResponseKey` so tokens and costs are never double-counted.
5. **Directional Beams & Combined Totals**:
   - Dispatch beam (`deleg-dispatch-<jobId>`, kind `.spawn`, tagged with `delegationJobId` + `delegationRound`): `AGY → CDX · R<n> [· <title>]`.
   - Terminal return beam (`deleg-return-<jobId>`, kind `.subagentMessage`): `CDX → AGY · <Done|Input Needed|Blocked|Failed|Takeover|Cancelled>`.
   - Upgrades `.solo` missions to `.subagentTree` (preserving `.swarm` topology) and rolls up combined tokens, USD cost, retry loops, and duration.

---

## 7. Optional Reference Implementation

[`agy2codex`](https://github.com/kuen54/agy2codex) is an optional standalone open-source reference implementation for delegating tasks from Antigravity to OpenAI Codex CLI. It writes Delegation Manifest v1 files with `"harness": "agy2codex"` and implements single-writer locking plus atomic `human_takeover` handoffs.

AGYMonitor has **zero runtime dependency** on `agy2codex` — any tool writing compliant JSON files to `~/.gemini/antigravity-cli/delegations/<jobId>.json` automatically receives full Radar, urgency bubbling, native `codex resume` takeover, and Combined Black Box Replay support.
