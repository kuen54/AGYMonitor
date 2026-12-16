import Foundation
import Testing
@testable import AGYCore

@Suite("Phase 2 — AGY ↔ Codex Delegation, Live Activity & Cross-Harness Replay")
struct DelegationCollaborationTests {

    // MARK: - Helpers

    private static let baseEpoch: Double = 1_780_000_000 // 2026-06-01T...

    private static func iso(_ epoch: Double) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: Date(timeIntervalSince1970: epoch))
    }

    private static func makeSession(
        pid: Int = 1001,
        id: String,
        cwd: String = "/Users/dev/repo",
        status: SessionStatus = .busy,
        source: AgentSource = .antigravity,
        updatedAtSec: Double? = baseEpoch,
        parentSessionId: String? = nil,
        hasError: Bool = false,
        faultReason: String? = nil,
        liveActivity: String? = nil,
        isStalled: Bool = false,
        delegationJobId: String? = nil,
        delegationRound: Int? = nil,
        delegationHarness: String? = nil,
        delegationTakeoverCommand: String? = nil,
        delegatedChildSummary: DelegatedChildSummary? = nil
    ) -> SessionInfo {
        SessionInfo(
            pid: pid,
            sessionId: id,
            cwd: cwd,
            status: status,
            startedAt: updatedAtSec.map { $0 * 1000.0 },
            updatedAt: updatedAtSec.map { $0 * 1000.0 },
            statusUpdatedAt: updatedAtSec.map { $0 * 1000.0 },
            entrypoint: source == .antigravity ? "cli" : "cli",
            surface: source == .codex ? "codex" : "cli",
            parentSessionId: parentSessionId,
            hasError: hasError,
            faultReason: faultReason,
            source: source,
            liveActivity: liveActivity,
            isStalled: isStalled,
            delegationJobId: delegationJobId,
            delegationRound: delegationRound,
            delegationHarness: delegationHarness,
            delegationTakeoverCommand: delegationTakeoverCommand,
            delegatedChildSummary: delegatedChildSummary
        )
    }

    private static func makeManifest(
        jobId: String = "job-001",
        parentId: String? = "agy-parent-1",
        rootId: String? = "agy-root-1",
        childSource: AgentSource = .codex,
        childThreadId: String? = "thread-cdx-1",
        childPid: Int? = 2002,
        supervisorPid: Int? = 2001,
        repoRoot: String = "/Users/dev/repo",
        workDir: String = "/Users/dev/.codex/worktrees/abcd/repo",
        isWorktree: Bool = true,
        round: Int = 1,
        state: DelegationState = .running,
        title: String? = "Build settings panel",
        model: String? = "gpt-6.2-sol",
        lastTool: String? = "edit:SettingsPanel.swift",
        startedAtSec: Double? = baseEpoch - 30,
        lastEventAtSec: Double? = baseEpoch - 5,
        endedAtSec: Double? = nil,
        errorSummary: String? = nil,
        takeoverCommand: String? = nil,
        harness: String? = nil
    ) -> DelegationManifestRecord {
        let effTakeover = takeoverCommand ?? (childSource == .codex ? childThreadId.map { "codex resume --all --include-non-interactive \($0)" } : nil)
        return DelegationManifestRecord(
            schemaVersion: 1,
            jobId: jobId,
            parentConversationId: parentId,
            rootConversationId: rootId,
            parentAppDataDir: "/Users/dev/.gemini/antigravity-cli",
            parentSource: .antigravity,
            childSource: childSource,
            childThreadId: childThreadId,
            childPid: childPid,
            supervisorPid: supervisorPid,
            repoRoot: repoRoot,
            workDir: workDir,
            isWorktree: isWorktree,
            baseCommit: "deadbeef",
            title: title,
            model: model,
            effort: "high",
            mode: "yolo",
            round: round,
            state: state,
            lastTool: lastTool,
            lastEventAt: lastEventAtSec.map(Date.init(timeIntervalSince1970:)),
            startedAt: startedAtSec.map(Date.init(timeIntervalSince1970:)),
            endedAt: endedAtSec.map(Date.init(timeIntervalSince1970:)),
            errorSummary: errorSummary,
            takeoverCommand: effTakeover,
            harness: harness
        )
    }

    // MARK: - D1: AGYLocator Delegations & Manifest Parsing

    @Test("AGYLocator resolves canonical delegationsDir, custom env override precedence, and rejects unsafe jobIds")
    func locatorDelegationsPaths() {
        let home = "/Users/demo"
        #expect(AGYLocator.delegationsDir(home: home) == "/Users/demo/.gemini/antigravity-cli/delegations")
        #expect(AGYLocator.delegationsDir(home: home, envDelegationsDir: "  ") == "/Users/demo/.gemini/antigravity-cli/delegations")
        #expect(AGYLocator.delegationsDir(home: home, envDelegationsDir: "/tmp/custom-deleg") == "/tmp/custom-deleg")

        // Env precedence: AGY_DELEGATIONS_DIR > AGY2CODEX_DIR > DELEGATE_CODEX_DIR
        #expect(AGYLocator.resolvedDelegationsEnvDir(environment: [:]) == nil)
        #expect(AGYLocator.resolvedDelegationsEnvDir(environment: ["DELEGATE_CODEX_DIR": "/tmp/legacy"]) == "/tmp/legacy")
        #expect(AGYLocator.resolvedDelegationsEnvDir(environment: [
            "DELEGATE_CODEX_DIR": "/tmp/legacy",
            "AGY2CODEX_DIR": "/tmp/agy2codex",
        ]) == "/tmp/agy2codex")
        #expect(AGYLocator.resolvedDelegationsEnvDir(environment: [
            "DELEGATE_CODEX_DIR": "/tmp/legacy",
            "AGY2CODEX_DIR": "/tmp/agy2codex",
            "AGY_DELEGATIONS_DIR": "/tmp/open-spec",
        ]) == "/tmp/open-spec")
        #expect(AGYLocator.resolvedDelegationsEnvDir(environment: [
            "AGY_DELEGATIONS_DIR": "   ",
            "AGY2CODEX_DIR": "/tmp/agy2codex",
        ]) == "/tmp/agy2codex")

        #expect(
            AGYLocator.delegationManifestPath(home: home, jobId: "job_2026-01")
                == "/Users/demo/.gemini/antigravity-cli/delegations/job_2026-01.json"
        )
        #expect(AGYLocator.delegationManifestPath(home: home, jobId: "../escape") == nil)
        #expect(AGYLocator.delegationManifestPath(home: home, jobId: "a/b") == nil)
        #expect(AGYLocator.delegationManifestPath(home: home, jobId: "") == nil)
    }

    @Test("parseDelegationManifestJSON decodes open Delegation Manifest v1 schema, harness allowlist, states, and rejects invalid inputs")
    func parseDelegationManifestSchema() {
        let started = Self.baseEpoch - 60
        let lastEv = Self.baseEpoch - 10
        let json = """
        {
          "schemaVersion": 1,
          "jobId": "job-abc-123",
          "parentConversationId": "conv-parent-1",
          "rootConversationId": "conv-root-1",
          "parentAppDataDir": "/Users/demo/.gemini/antigravity",
          "parentSource": "antigravity",
          "childSource": "codex",
          "childThreadId": "0199a001-bbbb-7000-8000-000000000001",
          "childPid": 4242,
          "supervisorPid": 4241,
          "repoRoot": "/Users/demo/project",
          "workDir": "/Users/demo/.codex/worktrees/4ef2/project",
          "isWorktree": true,
          "baseCommit": "abc1234",
          "title": "Implement Phase 2 monitor",
          "model": "gpt-6.2-sol",
          "effort": "ultra",
          "mode": "yolo",
          "round": 2,
          "state": "running",
          "lastTool": "cmd:zsh -lc \\"swift test\\"",
          "lastEventAt": "\(Self.iso(lastEv))",
          "startedAt": "\(Self.iso(started))",
          "endedAt": null,
          "errorSummary": null,
          "takeoverCommand": "codex resume --all --include-non-interactive 0199a001-bbbb-7000-8000-000000000001"
        }
        """

        let rec = SessionLogic.parseDelegationManifestJSON(Data(json.utf8))
        #expect(rec != nil)
        #expect(rec?.schemaVersion == 1)
        #expect(rec?.jobId == "job-abc-123")
        #expect(rec?.harness == nil)
        #expect(rec?.parentConversationId == "conv-parent-1")
        #expect(rec?.rootConversationId == "conv-root-1")
        #expect(rec?.parentAppDataDir == "/Users/demo/.gemini/antigravity")
        #expect(rec?.parentSource == .antigravity)
        #expect(rec?.childSource == .codex)
        #expect(rec?.childThreadId == "0199a001-bbbb-7000-8000-000000000001")
        #expect(rec?.childPid == 4242)
        #expect(rec?.supervisorPid == 4241)
        #expect(rec?.repoRoot == "/Users/demo/project")
        #expect(rec?.workDir == "/Users/demo/.codex/worktrees/4ef2/project")
        #expect(rec?.effectiveWorkDir == "/Users/demo/.codex/worktrees/4ef2/project")
        #expect(rec?.isWorktree == true)
        #expect(rec?.baseCommit == "abc1234")
        #expect(rec?.title == "Implement Phase 2 monitor")
        #expect(rec?.model == "gpt-6.2-sol")
        #expect(rec?.effort == "ultra")
        #expect(rec?.mode == "yolo")
        #expect(rec?.round == 2)
        #expect(rec?.state == .running)
        #expect(rec?.state.isActive == true)
        #expect(rec?.state.isTerminal == false)
        #expect(rec?.state.isFault == false)
        #expect(rec?.startedAtEpoch == started)
        #expect(rec?.lastEventAtEpoch == lastEv)
        #expect(rec?.endedAt == nil)
        // Without explicit harness -> universal native codex resume (zero private harness dependency)
        #expect(
            rec?.fullTakeoverCommand
                == "codex resume --all --include-non-interactive 0199a001-bbbb-7000-8000-000000000001"
        )

        // Explicit allowlisted harnesses ("agy2codex" normalized & "delegate-codex")
        let agy2Json = #"{"schemaVersion":1,"jobId":"job-a2c","harness":"  AGY2CODEX  ","childThreadId":"tid-a2c","state":"running"}"#
        let agy2 = SessionLogic.parseDelegationManifestJSON(Data(agy2Json.utf8))
        #expect(agy2?.harness == "agy2codex")
        #expect(agy2?.fullTakeoverCommand == "agy2codex takeover job-a2c && codex resume --all --include-non-interactive tid-a2c")

        let legacyJson = #"{"schemaVersion":1,"jobId":"job-leg","harness":"delegate-codex","childThreadId":"tid-leg","state":"running"}"#
        let leg = SessionLogic.parseDelegationManifestJSON(Data(legacyJson.utf8))
        #expect(leg?.harness == "delegate-codex")
        #expect(leg?.fullTakeoverCommand == "delegate-codex takeover job-leg && codex resume --all --include-non-interactive tid-leg")

        // Unknown / third-party harness keeps metadata safely and falls back to native codex resume
        let thirdPartyJson = #"{"schemaVersion":1,"jobId":"job-3p","harness":"custom-third-party","childThreadId":"tid-3p","state":"running"}"#
        let thirdParty = SessionLogic.parseDelegationManifestJSON(Data(thirdPartyJson.utf8))
        #expect(thirdParty?.harness == "custom-third-party")
        #expect(thirdParty?.fullTakeoverCommand == "codex resume --all --include-non-interactive tid-3p")

        // Malicious harness strings in JSON are scrubbed and fall back safely to native codex resume
        let evilHarnessJson = #"{"schemaVersion":1,"jobId":"job-ev","harness":"agy2codex; id","childThreadId":"tid-ev","state":"running"}"#
        let evilHarness = SessionLogic.parseDelegationManifestJSON(Data(evilHarnessJson.utf8))
        #expect(evilHarness?.harness == nil)
        #expect(evilHarness?.fullTakeoverCommand == "codex resume --all --include-non-interactive tid-ev")

        // human_takeover & blocked/failed states
        let htJSON = #"{"schemaVersion":1,"jobId":"job-ht","state":"human_takeover","childThreadId":"tid-9"}"#
        let ht = SessionLogic.parseDelegationManifestJSON(Data(htJSON.utf8))
        #expect(ht?.state == .humanTakeover)
        #expect(ht?.state.isActive == false)
        #expect(ht?.state.isTerminal == true)
        #expect(ht?.state.isFault == false)

        let needInJSON = #"{"schemaVersion":1,"jobId":"job-ni","state":"need_parent_input"}"#
        #expect(SessionLogic.parseDelegationManifestJSON(Data(needInJSON.utf8))?.state == .needParentInput)

        let blockedJSON = #"{"schemaVersion":1,"jobId":"job-bl","state":"blocked"}"#
        #expect(SessionLogic.parseDelegationManifestJSON(Data(blockedJSON.utf8))?.state.isFault == true)

        // Safety rejections: path traversal jobId, invalid schemaVersion, newline injection in takeoverCommand
        #expect(SessionLogic.parseDelegationManifestJSON(Data(#"{"schemaVersion":1,"jobId":"../bad"}"#.utf8)) == nil)
        #expect(SessionLogic.parseDelegationManifestJSON(Data(#"{"schemaVersion":0,"jobId":"job-ok"}"#.utf8)) == nil)
        #expect(SessionLogic.parseDelegationManifestJSON(Data("not json".utf8)) == nil)

        let newlineFallbackNative = SessionLogic.buildFullTakeoverCommand(
            jobId: "job-safe",
            childThreadId: "tid-safe",
            manifestTakeoverCommand: "codex resume tid-safe\nrm -rf /"
        )
        #expect(newlineFallbackNative == "codex resume --all --include-non-interactive tid-safe")

        let newlineFallbackHarness = SessionLogic.buildFullTakeoverCommand(
            jobId: "job-safe",
            childThreadId: "tid-safe",
            manifestTakeoverCommand: "codex resume tid-safe\nrm -rf /",
            harness: "agy2codex"
        )
        #expect(newlineFallbackHarness == "agy2codex takeover job-safe && codex resume --all --include-non-interactive tid-safe")
    }

    // MARK: - D2: Live Activity Extraction, Codex Errors & STALLED Detection

    @Test("Live activity formatting unwraps shells, parses patches/tools, and scrubs private paths")
    func liveActivityFormatting() {
        #expect(SessionLogic.unwrapShellCommand(#"/bin/zsh -lc "swift test --filter Foo""#) == "swift test --filter Foo")
        #expect(SessionLogic.unwrapShellCommand(#"bash -c 'git status'"#) == "git status")
        #expect(SessionLogic.unwrapShellCommand("swift build") == "swift build")

        #expect(
            SessionLogic.formatLiveActivity(toolName: "exec_command", arguments: ["cmd": #"/bin/zsh -lc "swift test""#])
                == "Run swift test"
        )
        #expect(
            SessionLogic.formatLiveActivity(toolName: "default_api:edit_file", arguments: ["Path": "/Users/alice/repo/Sources/Views_Session.swift"])
                == "Edit Views_Session.swift"
        )
        #expect(
            SessionLogic.formatLiveActivity(
                toolName: "apply_patch",
                arguments: nil,
                rawInput: "*** Begin Patch\n*** Update File: Sources/Core_Sessions.swift\n@@\n"
            ) == "Edit Core_Sessions.swift"
        )
        #expect(
            SessionLogic.formatLiveActivity(toolName: "read_file", arguments: ["Path": "/Users/alice/repo/Package.swift"])
                == "Read Package.swift"
        )
        #expect(SessionLogic.formatLiveActivity(toolName: "swarm_wait", arguments: nil) == nil)
        #expect(SessionLogic.formatLiveActivity(toolName: "update_steps", arguments: nil) == nil)

        // Manifest lastTool prefixes
        #expect(SessionLogic.formatLiveActivityFromManifestTool(#"cmd:/bin/zsh -lc "swift test""#) == "Run swift test")
        #expect(SessionLogic.formatLiveActivityFromManifestTool("edit:SettingsPanel.swift") == "Edit SettingsPanel.swift")
        #expect(SessionLogic.formatLiveActivityFromManifestTool("read:AGENTS.md") == "Read AGENTS.md")
        #expect(SessionLogic.formatLiveActivityFromManifestTool("mcp:github.get_pr") == "MCP github.get_pr")
        #expect(SessionLogic.formatLiveActivityFromManifestTool("thinking") == "Thinking…")
    }

    @Test("TranscriptParse.scan extracts liveActivity from pending AGY tool calls")
    func transcriptLiveActivityExtraction() {
        let jsonl = """
        {"step_index":0,"type":"USER_INPUT","status":"DONE","created_at":"2026-06-01T10:00:00Z","content":"Fix replay"}
        {"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-06-01T10:00:05Z","tool_calls":[{"name":"default_api:edit_file","arguments":{"Path":"/Users/demo/repo/Sources/Views_Session.swift"}}]}
        """
        let summary = TranscriptParse.scan(Data(jsonl.utf8))
        #expect(summary.liveActivity == "Edit Views_Session.swift")
    }

    @Test("parseCodexLiveSession extracts liveActivity, hasError/faultReason, and STALLED only for delegated live processes")
    func codexLiveActivityErrorAndStalled() {
        let t0 = Self.baseEpoch - 250
        let t1 = Self.baseEpoch - 210
        let busyJSONL = """
        {"timestamp":"\(Self.iso(t0))","type":"session_meta","payload":{"id":"thread-cdx-9","cwd":"/Users/demo/repo"}}
        {"timestamp":"\(Self.iso(t0 + 2))","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Implement D6"}]}}
        {"timestamp":"\(Self.iso(t1))","type":"response_item","payload":{"type":"function_call","name":"exec_command","arguments":"{\\"cmd\\":\\"/bin/zsh -lc 'swift test'\\"}"}}
        """
        let busyData = Data(busyJSONL.utf8)
        let busySum = SessionLogic.parseCodexLiveSession(headData: busyData, tailData: busyData)
        #expect(busySum.sessionId == "thread-cdx-9")
        #expect(busySum.rawStatus == .busy)
        #expect(busySum.liveActivity == "Run swift test")
        #expect(busySum.hasError == false)

        // >180s stale on NON-delegated session -> backwards-compatible .idle, isStalled == false
        let nonDeleg = busySum.resolvedStatus(fileMtime: t1, now: Self.baseEpoch, isDelegatedLiveProcess: false)
        #expect(nonDeleg.status == .idle)
        #expect(nonDeleg.isStalled == false)

        // >180s stale on DELEGATED live process -> stays .busy, flags isStalled == true!
        let delegStalled = busySum.resolvedStatus(fileMtime: t1, now: Self.baseEpoch, isDelegatedLiveProcess: true)
        #expect(delegStalled.status == .busy)
        #expect(delegStalled.isStalled == true)

        // Fresh manifest heartbeat overrides stale JSONL mtime -> not stalled!
        let delegFreshManifest = busySum.resolvedStatus(
            fileMtime: t1,
            now: Self.baseEpoch,
            isDelegatedLiveProcess: true,
            manifestLastEventAt: Self.baseEpoch - 20
        )
        #expect(delegFreshManifest.status == .busy)
        #expect(delegFreshManifest.isStalled == false)

        // Error event sets hasError + redacted faultReason, and subsequent task_complete clears it
        let errJSONL = busyJSONL + "\n" + """
        {"timestamp":"\(Self.iso(Self.baseEpoch - 5))","type":"event_msg","payload":{"type":"turn_failed","message":"rate limit exceeded on /Users/secret/path"}}
        """
        let errData = Data(errJSONL.utf8)
        let errSum = SessionLogic.parseCodexLiveSession(headData: errData, tailData: errData)
        #expect(errSum.rawStatus == .idle)
        #expect(errSum.hasError == true)
        #expect(errSum.faultReason != nil)
        #expect(!(errSum.faultReason?.contains("/Users/secret") ?? false))

        let recoveredJSONL = errJSONL + "\n" + """
        {"timestamp":"\(Self.iso(Self.baseEpoch - 2))","type":"event_msg","payload":{"type":"task_complete"}}
        """
        let recData = Data(recoveredJSONL.utf8)
        let recSum = SessionLogic.parseCodexLiveSession(headData: recData, tailData: recData)
        #expect(recSum.hasError == false)
        #expect(recSum.faultReason == nil)
    }

    // MARK: - D3: Delegation Reconciliation, Rollup, Urgency Bubbling & Acoustic Suppression

    @Test("reconcileDelegations links headless Codex, folds children, rolls up parent subtitle, and bubbles STALLED/ERR/WAIT")
    func reconcileDelegationsRollupAndUrgencyBubbling() {
        let agyParent = Self.makeSession(pid: 1001, id: "agy-parent-1", status: .idle, source: .antigravity)

        // 1. Active headless Codex (not yet in `sessions`, tracked only via active manifest + alive childPid)
        let runningManifest = Self.makeManifest(
            jobId: "job-r2",
            parentId: "agy-parent-1",
            childThreadId: "thread-cdx-2",
            childPid: 2002,
            round: 2,
            state: .running,
            lastTool: "edit:SettingsPanel.swift",
            lastEventAtSec: Self.baseEpoch - 12,
            harness: "agy2codex"
        )
        let reconciled1 = SessionLogic.reconcileDelegations(
            sessions: [agyParent],
            manifests: [runningManifest],
            alivePids: [1001, 2002],
            includeOrphanCodex: false,
            now: Self.baseEpoch
        )
        #expect(reconciled1.count == 2)
        let linkedChild = reconciled1.first { $0.sessionId == "thread-cdx-2" }
        let updatedParent = reconciled1.first { $0.sessionId == "agy-parent-1" }
        #expect(linkedChild?.parentSessionId == "agy-parent-1")
        #expect(linkedChild?.isDelegatedChild == true)
        #expect(linkedChild?.delegationJobId == "job-r2")
        #expect(linkedChild?.delegationRound == 2)
        #expect(linkedChild?.delegationHarness == "agy2codex")
        #expect(updatedParent?.status == .busy) // idle parent promoted to busy while child runs
        #expect(updatedParent?.delegatedChildSummary?.childCount == 1)
        #expect(updatedParent?.delegatedChildSummary?.primaryHarness == "agy2codex")
        #expect(updatedParent?.delegatedChildSummary?.inlineSubtitle == "↳ CDX · R2 · Edit SettingsPanel.swift")
        #expect(updatedParent?.effectiveBubbledUrgency == DelegatedChildUrgency.none)
        #expect(updatedParent?.needsAttention == false)
        #expect(
            updatedParent?.takeoverCommandForCopy
                == "agy2codex takeover job-r2 && codex resume --all --include-non-interactive thread-cdx-2"
        )

        // topLevelSessions folds delegated child out of flat list while keeping parent visible
        let topLevel = SessionLogic.topLevelSessions(reconciled1)
        #expect(topLevel.map(\.sessionId) == ["agy-parent-1"])

        // 2. Stalled child (>180s heartbeat) bubbles STALLED urgency onto parent + Notch tag + 04.2 filter
        let stalledManifest = Self.makeManifest(
            jobId: "job-stall",
            parentId: "agy-parent-1",
            childThreadId: "thread-stall",
            childPid: 2003,
            round: 1,
            state: .running,
            lastTool: "cmd:swift test",
            startedAtSec: Self.baseEpoch - 300,
            lastEventAtSec: Self.baseEpoch - 220
        )
        let reconciledStalled = SessionLogic.reconcileDelegations(
            sessions: [agyParent],
            manifests: [stalledManifest],
            alivePids: [1001, 2003],
            includeOrphanCodex: false,
            now: Self.baseEpoch
        )
        let stalledParent = reconciledStalled.first { $0.sessionId == "agy-parent-1" }
        #expect(stalledParent?.effectiveBubbledUrgency == .stalled)
        #expect(stalledParent?.needsAttention == true)
        #expect(stalledParent?.bubbledNotchToolTag == "cdx_stalled")
        #expect(LiveWaitingToolGate.abbreviateToolName("cdx_stalled") == "CDX STALL")
        #expect(stalledParent?.delegatedChildSummary?.inlineSubtitle == "↳ CDX · R1 · STALLED · Run swift test")

        // SessionFilterLogic excludes needsAttention parent from nonWaitingGroups (no duplicate outside 04.2)
        let groups = SessionLogic.grouped(SessionLogic.topLevelSessions(reconciledStalled))
        #expect(SessionFilterLogic.nonWaitingGroups(from: groups).isEmpty)

        // 3. Multi-child: error child wins over running child (`×2` prefix + ERR urgency)
        let faultManifest = Self.makeManifest(
            jobId: "job-err",
            parentId: "agy-parent-1",
            childThreadId: "thread-err",
            childPid: 2099,
            round: 3,
            state: .failed,
            lastTool: nil,
            startedAtSec: Self.baseEpoch - 90,
            lastEventAtSec: Self.baseEpoch - 20,
            endedAtSec: Self.baseEpoch - 20,
            errorSummary: "Compilation failed"
        )
        let reconciledMulti = SessionLogic.reconcileDelegations(
            sessions: [agyParent],
            manifests: [runningManifest, faultManifest],
            alivePids: [1001, 2002],
            includeOrphanCodex: false,
            now: Self.baseEpoch
        )
        let multiParent = reconciledMulti.first { $0.sessionId == "agy-parent-1" }
        #expect(multiParent?.delegatedChildSummary?.childCount == 2)
        #expect(multiParent?.effectiveBubbledUrgency == .error)
        #expect(multiParent?.bubbledNotchToolTag == "cdx_err")
        #expect(LiveWaitingToolGate.abbreviateToolName("cdx_err") == "CDX ERR")
        #expect(multiParent?.delegatedChildSummary?.inlineSubtitle.hasPrefix("↳ CDX ×2 · ERR · ") == true)

        // 4. Waiting child bubbles WAITING urgency (`cdx_wait` -> `CDX WAIT`), and rootConversationId fallback links Swarm children
        let swarmRoot = Self.makeSession(pid: 1010, id: "agy-swarm-root", status: .busy, source: .antigravity)
        let waitingCodex = Self.makeSession(pid: 2050, id: "thread-wait", status: .waiting, source: .codex)
        let swarmWaitManifest = Self.makeManifest(
            jobId: "job-wait",
            parentId: "agy-swarm-worker-offline",
            rootId: "agy-swarm-root",
            childThreadId: "thread-wait",
            childPid: 2050,
            round: 1,
            state: .running,
            lastTool: "cmd:npm test",
            lastEventAtSec: Self.baseEpoch - 5
        )
        let reconciledWait = SessionLogic.reconcileDelegations(
            sessions: [swarmRoot, waitingCodex],
            manifests: [swarmWaitManifest],
            alivePids: [1010, 2050],
            includeOrphanCodex: true,
            now: Self.baseEpoch
        )
        let waitParent = reconciledWait.first { $0.sessionId == "agy-swarm-root" }
        let waitChild = reconciledWait.first { $0.sessionId == "thread-wait" }
        #expect(waitChild?.parentSessionId == "agy-swarm-root")
        #expect(waitParent?.effectiveBubbledUrgency == .waiting)
        #expect(waitParent?.needsAttention == true)
        #expect(waitParent?.bubbledNotchToolTag == "cdx_wait")
        #expect(LiveWaitingToolGate.abbreviateToolName("cdx_wait") == "CDX WAIT")
        #expect(waitParent?.delegatedChildSummary?.inlineSubtitle == "↳ CDX · R1 · WAIT · Run npm test")

        // 5. Orphan delegated Codex visibility obeys includeOrphanCodex & propagates harness cleanly
        let orphanManifest = Self.makeManifest(
            jobId: "job-orphan",
            parentId: "agy-gone",
            rootId: "agy-gone",
            childThreadId: "thread-orphan",
            childPid: 2088,
            state: .running,
            harness: "delegate-codex"
        )
        let hiddenOrphan = SessionLogic.reconcileDelegations(
            sessions: [],
            manifests: [orphanManifest],
            alivePids: [2088],
            includeOrphanCodex: false,
            now: Self.baseEpoch
        )
        #expect(hiddenOrphan.isEmpty)
        let shownOrphan = SessionLogic.reconcileDelegations(
            sessions: [],
            manifests: [orphanManifest],
            alivePids: [2088],
            includeOrphanCodex: true,
            now: Self.baseEpoch
        )
        #expect(shownOrphan.count == 1)
        #expect(shownOrphan[0].sessionId == "thread-orphan")
        #expect(shownOrphan[0].parentSessionId == nil)
        #expect(shownOrphan[0].delegationHarness == "delegate-codex")
        #expect(shownOrphan[0].takeoverCommandForCopy == "delegate-codex takeover job-orphan && codex resume --all --include-non-interactive thread-orphan")

        // 6. Open-spec manifest without harness (or unknown third-party harness) emits universal native codex resume
        for thirdPartyHarness in [nil, "custom-third-party"] as [String?] {
            let openManifest = Self.makeManifest(
                jobId: "job-open",
                parentId: "agy-parent-1",
                childThreadId: "thread-open",
                childPid: 2090,
                state: .running,
                harness: thirdPartyHarness
            )
            let reconciledOpen = SessionLogic.reconcileDelegations(
                sessions: [agyParent],
                manifests: [openManifest],
                alivePids: [1001, 2090],
                includeOrphanCodex: false,
                now: Self.baseEpoch
            )
            let openParent = reconciledOpen.first { $0.sessionId == "agy-parent-1" }
            let openChild = reconciledOpen.first { $0.sessionId == "thread-open" }
            #expect(openParent?.takeoverCommandForCopy == "codex resume --all --include-non-interactive thread-open")
            #expect(openChild?.takeoverCommandForCopy == "codex resume --all --include-non-interactive thread-open")
        }

        // Open-spec manifest with no childThreadId and no matched live session hides takeover command cleanly (nil)
        let noTidManifest = Self.makeManifest(
            jobId: "job-notid",
            parentId: "agy-parent-1",
            childThreadId: nil,
            childPid: 2091,
            state: .running,
            harness: nil
        )
        let reconciledNoTid = SessionLogic.reconcileDelegations(
            sessions: [agyParent],
            manifests: [noTidManifest],
            alivePids: [1001, 2091],
            includeOrphanCodex: false,
            now: Self.baseEpoch
        )
        #expect(reconciledNoTid.first { $0.sessionId == "agy-parent-1" }?.takeoverCommandForCopy == nil)
        #expect(reconciledNoTid.first { $0.sessionId == "codex-job-job-notid" }?.takeoverCommandForCopy == nil)
    }

    @Test("Acoustic suppression mutes delegated child completion including draining child process, while human_takeover stays visible")
    func acousticSuppressionAndTakeoverUnfolding() {
        let agyParentBusy = Self.makeSession(pid: 1001, id: "agy-p", status: .busy, source: .antigravity)
        let childBusy = Self.makeSession(pid: 2002, id: "cdx-c", status: .busy, source: .codex, parentSessionId: "agy-p", delegationJobId: "job-1")
        let childIdle = Self.makeSession(pid: 2002, id: "cdx-c", status: .idle, source: .codex, parentSessionId: "agy-p", delegationJobId: "job-1")

        // Direct stepDoneUnseen suppresses delegated child .busy -> .idle transition
        let prevStatuses: [String: SessionStatus] = ["agy-p": .busy, "cdx-c": .busy]
        let (_, unseenAfterChildDone) = SessionLogic.stepDoneUnseen(
            prev: prevStatuses,
            current: [agyParentBusy, childIdle],
            doneUnseen: [:],
            seenAll: false,
            now: Self.baseEpoch
        )
        #expect(unseenAfterChildDone.isEmpty)

        // Draining child process right after manifest flips to .done stays linked & suppressed!
        let doneManifest = Self.makeManifest(
            jobId: "job-drain",
            parentId: "agy-p",
            childThreadId: "cdx-c",
            childPid: 2002,
            state: .done,
            lastEventAtSec: Self.baseEpoch - 1,
            endedAtSec: Self.baseEpoch - 1
        )
        let rawDrainingChild = Self.makeSession(pid: 2002, id: "cdx-c", status: .idle, source: .codex)
        let reconciledDrain = SessionLogic.reconcileDelegations(
            sessions: [agyParentBusy, rawDrainingChild],
            manifests: [doneManifest],
            alivePids: [1001, 2002],
            includeOrphanCodex: true,
            now: Self.baseEpoch
        )
        let drainingLinked = reconciledDrain.first { $0.sessionId == "cdx-c" }
        #expect(drainingLinked?.parentSessionId == "agy-p")
        #expect(drainingLinked?.isDelegatedChild == true)
        #expect(SessionLogic.topLevelSessions(reconciledDrain).map(\.sessionId) == ["agy-p"])
        let (_, unseenDrain) = SessionLogic.stepDoneUnseen(
            prev: ["agy-p": .busy, "cdx-c": .busy],
            current: reconciledDrain,
            doneUnseen: [:],
            seenAll: false,
            now: Self.baseEpoch
        )
        #expect(unseenDrain.isEmpty)

        // human_takeover does NOT fold a resumed interactive Codex session under parent
        let takeoverManifest = Self.makeManifest(
            jobId: "job-ht",
            parentId: "agy-p",
            childThreadId: "cdx-ht",
            childPid: 2002,
            state: .humanTakeover,
            lastEventAtSec: Self.baseEpoch - 2,
            endedAtSec: Self.baseEpoch - 2
        )
        let resumedCodex = Self.makeSession(pid: 3333, id: "cdx-ht", status: .busy, source: .codex)
        let reconciledHT = SessionLogic.reconcileDelegations(
            sessions: [agyParentBusy, resumedCodex],
            manifests: [takeoverManifest],
            alivePids: [1001, 3333],
            includeOrphanCodex: true,
            now: Self.baseEpoch
        )
        #expect(SessionLogic.topLevelSessions(reconciledHT).map(\.sessionId).sorted() == ["agy-p", "cdx-ht"])

        // Normal parent AGY completion DOES enter doneUnseen
        let agyParentIdle = Self.makeSession(pid: 1001, id: "agy-p", status: .idle, source: .antigravity)
        let (_, unseenParentDone) = SessionLogic.stepDoneUnseen(
            prev: ["agy-p": .busy],
            current: [agyParentIdle],
            doneUnseen: [:],
            seenAll: false,
            now: Self.baseEpoch
        )
        #expect(unseenParentDone["agy-p"] == Self.baseEpoch)
        _ = childBusy
    }

    @Test("SessionInfo Codable round-trip preserves Phase 2 fields and decodes legacy payloads safely")
    func sessionInfoCodableCompatibility() throws {
        let summary = DelegatedChildSummary(
            childCount: 1,
            primarySource: .codex,
            primaryRound: 2,
            primaryLiveActivity: "Run swift test",
            bubbledUrgency: .stalled,
            primaryJobId: "job-9",
            primaryChildSessionId: "tid-9",
            primaryTakeoverCommand: "agy2codex takeover job-9 && codex resume --all --include-non-interactive tid-9",
            primaryHarness: "agy2codex"
        )
        let original = Self.makeSession(
            pid: 777,
            id: "agy-codable",
            status: .busy,
            source: .antigravity,
            liveActivity: "Edit Views_Session.swift",
            isStalled: false,
            delegationHarness: "agy2codex",
            delegatedChildSummary: summary
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(SessionInfo.self, from: data)
        #expect(decoded == original)
        #expect(decoded.delegationHarness == "agy2codex")
        #expect(decoded.delegatedChildSummary?.primaryHarness == "agy2codex")

        // Fallback takeoverCommandForCopy computation honors primaryHarness / delegationHarness when precomputed command is nil
        let agy2SummaryNoCmd = DelegatedChildSummary(
            childCount: 1, primarySource: .codex, primaryJobId: "job-f1",
            primaryChildSessionId: "tid-f1", primaryTakeoverCommand: nil, primaryHarness: "agy2codex"
        )
        let parentWithAgy2 = Self.makeSession(id: "agy-f1", delegatedChildSummary: agy2SummaryNoCmd)
        #expect(parentWithAgy2.takeoverCommandForCopy == "agy2codex takeover job-f1 && codex resume --all --include-non-interactive tid-f1")

        let thirdPartySummaryNoCmd = DelegatedChildSummary(
            childCount: 1, primarySource: .codex, primaryJobId: "job-f2",
            primaryChildSessionId: "tid-f2", primaryTakeoverCommand: nil, primaryHarness: "custom-third-party"
        )
        let parentWith3P = Self.makeSession(id: "agy-f2", delegatedChildSummary: thirdPartySummaryNoCmd)
        #expect(parentWith3P.takeoverCommandForCopy == "codex resume --all --include-non-interactive tid-f2")

        let childWithLegacy = Self.makeSession(id: "tid-f3", source: .codex, delegationJobId: "job-f3", delegationHarness: "delegate-codex")
        #expect(childWithLegacy.takeoverCommandForCopy == "delegate-codex takeover job-f3 && codex resume --all --include-non-interactive tid-f3")

        let childNoHarness = Self.makeSession(id: "tid-f4", source: .codex, delegationJobId: "job-f4", delegationHarness: nil)
        #expect(childNoHarness.takeoverCommandForCopy == "codex resume --all --include-non-interactive tid-f4")

        // Legacy payload without any Phase 2 fields still decodes cleanly
        let legacyJSON = #"{"pid":12,"sessionId":"old-1","cwd":"/tmp","status":"busy"}"#
        let legacy = try JSONDecoder().decode(SessionInfo.self, from: Data(legacyJSON.utf8))
        #expect(legacy.liveActivity == nil)
        #expect(legacy.isStalled == false)
        #expect(legacy.delegationHarness == nil)
        #expect(legacy.delegatedChildSummary == nil)
        #expect(legacy.takeoverCommandForCopy == nil)
    }

    // MARK: - D4: Replay Session Key Prefix Helper

    @Test("ReplayLogic.replaySessionKey and replayId map Codex -> cdx:, Claude -> cc:, AGY -> bare id")
    func replayIdPrefixMapping() {
        #expect(ReplayLogic.replaySessionKey(source: .antigravity, sessionId: "conv-123") == "conv-123")
        #expect(ReplayLogic.replaySessionKey(source: .antigravity, sessionId: "cdx:raw") == "agy:cdx:raw")
        #expect(ReplayLogic.replaySessionKey(source: .antigravity, sessionId: "agy:raw") == "agy:agy:raw")
        #expect(ReplayLogic.replaySessionKey(source: .codex, sessionId: "thread-456") == "cdx:thread-456")
        #expect(ReplayLogic.replaySessionKey(source: .codex, sessionId: "cdx:thread-456") == "cdx:cdx:thread-456")
        #expect(ReplayLogic.replaySessionKey(source: .claudeCode, sessionId: "sess-789") == "cc:sess-789")
        #expect(ReplayLogic.replaySessionKey(source: .claudeCode, sessionId: "cc:sess-789") == "cc:cc:sess-789")
        #expect(ReplayLogic.replaySessionKey(source: .codex, sessionId: "   ") == "")
        // Exact bijection across all sources including prefix-bearing & multi-colon raw IDs (P0-02)
        for key in [
            SessionKey(source: .antigravity, rawId: "conv-123"),
            SessionKey(source: .antigravity, rawId: "cdx:x"),
            SessionKey(source: .antigravity, rawId: "cc:x"),
            SessionKey(source: .antigravity, rawId: "agy:x"),
            SessionKey(source: .antigravity, rawId: "a:b:c"),
            SessionKey(source: .codex, rawId: "x"),
            SessionKey(source: .codex, rawId: "cdx:x"),
            SessionKey(source: .claudeCode, rawId: "x"),
            SessionKey(source: .claudeCode, rawId: "cc:a:b"),
        ] {
            let encoded = key.replayMissionId
            #expect(ReplayLogic.decodeReplayMissionKey(encoded) == key)
        }

        let cdxSession = Self.makeSession(id: "thread-abc", source: .codex)
        let ccSession = Self.makeSession(id: "claude-xyz", source: .claudeCode)
        let agySession = Self.makeSession(id: "agy-001", source: .antigravity)
        #expect(ReplayLogic.replayId(for: cdxSession) == "cdx:thread-abc")
        #expect(ReplayLogic.replayId(for: ccSession) == "cc:claude-xyz")
        #expect(ReplayLogic.replayId(for: agySession) == "agy-001")
    }

    // MARK: - D6: Cross-Harness Combined Black Box Replay Merge

    @Test("mergeDelegatedTracks merges Codex track into AGY timeline with AGY→CDX & CDX→AGY beams, totals, radar, and episodes")
    func crossHarnessReplayMergeAndBeams() {
        let t0 = Self.baseEpoch
        let parentMeta = ReplayMissionMeta(conversationId: "agy-root", title: "Ship feature", workspaceLabel: "AGYMonitor")
        let parentSteps: [ReplayRawStep] = [
            ReplayRawStep(stepIndex: 0, timestamp: t0, type: "USER_INPUT", status: "DONE", model: "gemini-2.5-pro", inputTokens: 1000, outputTokens: 0),
            ReplayRawStep(stepIndex: 1, timestamp: t0 + 10, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-2.5-pro", inputTokens: 2000, outputTokens: 500, toolNames: ["run_command"]),
            ReplayRawStep(stepIndex: 2, timestamp: t0 + 90, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-2.5-pro", inputTokens: 3000, outputTokens: 600, toolNames: ["read_file"]),
        ]
        let parentTimeline = ReplayLogic.buildTimeline(meta: parentMeta, rootSteps: parentSteps, children: [], boardEvents: [])
        #expect(parentTimeline.topology == .solo)
        #expect(parentTimeline.tracks.count == 1)

        // Child Codex timeline with 2 segments (work + verify)
        let childSegs: [ReplaySegment] = [
            ReplaySegment(id: "c0", kind: .work, startSec: 0, endSec: 25, stepCount: 6, estimatedCostUSD: 0.12, label: "Edit Views_SessionReplay.swift", toolName: "edit_file"),
            ReplaySegment(id: "c1", kind: .verify, startSec: 25, endSec: 50, stepCount: 4, estimatedCostUSD: 0.08, label: "swift test", toolName: "exec_command"),
        ]
        let childTrack = ReplayTrack(
            id: "cdx:thread-cdx-1",
            name: "session",
            roleLabel: "Codex",
            kind: .root,
            parentTrackId: nil,
            depth: 0,
            modelClass: .other,
            segments: childSegs,
            totalTokens: 18_000,
            outputTokens: 2_500,
            estimatedCostUSD: 0.20,
            retryCount: 0,
            retryWasteUSD: 0.0,
            source: .codex
        )
        let childTimeline = ReplayTimeline(
            id: "cdx:thread-cdx-1",
            title: "Build replay UI",
            workspaceLabel: "AGYMonitor",
            topology: .solo,
            dateLabel: "2026-06-01",
            totalDurationSec: 50,
            tracks: [childTrack],
            beams: [],
            totalCostUSD: 0.20,
            totalTokens: 18_000,
            retryWasteUSD: 0.0,
            retryWastePercent: 0,
            humanWaitSec: 0,
            humanWaitPercent: 0,
            totalRetryLoops: 0,
            source: .codex
        )

        let manifest = Self.makeManifest(
            jobId: "job-replay-1",
            parentId: "agy-root",
            rootId: "agy-root",
            childThreadId: "thread-cdx-1",
            round: 1,
            state: .done,
            title: "Implement replay visuals",
            startedAtSec: t0 + 12,
            lastEventAtSec: t0 + 70,
            endedAtSec: t0 + 70
        )

        let merged = ReplayLogic.mergeDelegatedTracks(
            into: parentTimeline,
            parentOriginTimestamp: t0,
            parentRawTimestamps: parentSteps.map(\.timestamp),
            delegatedTracks: [
                ReplayDelegatedTrackInput(
                    manifest: manifest,
                    childTimeline: childTimeline,
                    childOriginTimestamp: t0 + 15,
                    parentTrackId: "agy-root"
                )
            ]
        )

        // Topology upgraded .solo -> .subagentTree; 2 tracks (AGY root + CDX child)
        #expect(merged.topology == .subagentTree)
        #expect(merged.tracks.count == 2)
        #expect(merged.tracks[0].source == .antigravity)
        let cdxMerged = merged.tracks[1]
        #expect(cdxMerged.id == "cdx:thread-cdx-1")
        #expect(cdxMerged.name == "CDX · R1")
        #expect(cdxMerged.source == .codex)
        #expect(cdxMerged.parentTrackId == "agy-root")
        #expect(cdxMerged.depth == 1)
        #expect(cdxMerged.segments.count == 2)
        #expect(cdxMerged.segments[0].startSec == 15.0)
        #expect(cdxMerged.segments[1].endSec == 65.0)

        // Combined tokens & costs include both AGY parent and CDX child
        #expect(merged.totalTokens == parentTimeline.totalTokens + 18_000)
        #expect(abs(merged.totalCostUSD - (parentTimeline.totalCostUSD + 0.20)) < 1e-9)

        // Synthesized AGY → CDX dispatch beam & CDX → AGY return beam
        let dispatchBeam = merged.beams.first { $0.id == "deleg-dispatch-job-replay-1" }
        let returnBeam = merged.beams.first { $0.id == "deleg-return-job-replay-1" }
        #expect(dispatchBeam != nil)
        #expect(dispatchBeam?.fromTrackId == "agy-root")
        #expect(dispatchBeam?.toTrackId == "cdx:thread-cdx-1")
        #expect(dispatchBeam?.kind == .spawn)
        #expect(dispatchBeam?.timestampSec == 12.0)
        #expect(dispatchBeam?.summary.contains("AGY → CDX") == true)

        #expect(returnBeam != nil)
        #expect(returnBeam?.fromTrackId == "cdx:thread-cdx-1")
        #expect(returnBeam?.toTrackId == "agy-root")
        #expect(returnBeam?.kind == .subagentMessage)
        #expect((returnBeam?.timestampSec ?? 0) >= 65.0)
        #expect(returnBeam?.summary.contains("CDX → AGY · Done") == true)

        // Radar layout carries cross-harness source metadata & episode folding runs cleanly
        let radarNodes = ReplayLogic.radarLayout(timeline: merged)
        #expect(radarNodes.count == 2)
        #expect(radarNodes.first { $0.id == "cdx:thread-cdx-1" }?.source == .codex)
        let folded = ReplayLogic.foldEpisodes(segments: cdxMerged.segments)
        #expect(!folded.isEmpty)
    }

    @Test("mergeDelegatedTracks handles active jobs without return beam, empty fallback segments, duplicate rounds, and TimeWarp compression")
    func crossHarnessReplayEdgeCases() {
        let t0 = Self.baseEpoch
        // Parent with a >30m (2400s) idle gap while waiting on a long Codex delegation
        let parentMeta = ReplayMissionMeta(conversationId: "agy-warp", title: "Long delegation", workspaceLabel: "Repo")
        let parentSteps: [ReplayRawStep] = [
            ReplayRawStep(stepIndex: 0, timestamp: t0, type: "USER_INPUT", status: "DONE", model: "gemini-2.5-pro"),
            ReplayRawStep(stepIndex: 1, timestamp: t0 + 10, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-2.5-pro"),
            ReplayRawStep(stepIndex: 2, timestamp: t0 + 2410, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-2.5-pro"),
        ]
        let parentTL = ReplayLogic.buildTimeline(meta: parentMeta, rootSteps: parentSteps, children: [], boardEvents: [])
        // Parent compressed 2400s gap into 60s -> parent totalDurationSec around ~70-72s
        #expect(parentTL.totalDurationSec < 120.0)

        let longChildSeg = ReplaySegment(id: "s0", kind: .work, startSec: 0, endSec: 2300, stepCount: 20, estimatedCostUSD: 0.50)
        let longChildTL = ReplayTimeline(
            id: "cdx:tid-long", title: "Long run", workspaceLabel: "Repo", topology: .solo, dateLabel: "",
            totalDurationSec: 2300,
            tracks: [ReplayTrack(id: "cdx:tid-long", name: "session", roleLabel: "Codex", kind: .root, parentTrackId: nil, depth: 0, modelClass: .other, segments: [longChildSeg], totalTokens: 5000, outputTokens: 1000, estimatedCostUSD: 0.50, retryCount: 0, retryWasteUSD: 0, source: .codex)],
            beams: [], totalCostUSD: 0.50, totalTokens: 5000, retryWasteUSD: 0, retryWastePercent: 0, humanWaitSec: 0, humanWaitPercent: 0, totalRetryLoops: 0, source: .codex
        )
        let activeLongManifest = Self.makeManifest(
            jobId: "job-long",
            parentId: "agy-warp",
            childThreadId: "tid-long",
            round: 1,
            state: .running,
            startedAtSec: t0 + 15,
            lastEventAtSec: t0 + 2315,
            endedAtSec: nil
        )
        // Second job with same round (1) and empty child timeline + failed state -> synthetic retryLoop segment & disambiguated name
        let emptyFailedTL = ReplayTimeline(
            id: "cdx:tid-empty", title: "Empty", workspaceLabel: "Repo", topology: .solo, dateLabel: "",
            totalDurationSec: 0, tracks: [], beams: [], totalCostUSD: 0, totalTokens: 0, retryWasteUSD: 0, retryWastePercent: 0, humanWaitSec: 0, humanWaitPercent: 0, totalRetryLoops: 0, source: .codex
        )
        let failedManifest = Self.makeManifest(
            jobId: "job-empty-fail",
            parentId: "agy-warp",
            childThreadId: "tid-empty",
            round: 1,
            state: .failed,
            startedAtSec: t0 + 20,
            endedAtSec: t0 + 40
        )

        let merged = ReplayLogic.mergeDelegatedTracks(
            into: parentTL,
            parentOriginTimestamp: t0,
            parentRawTimestamps: parentSteps.map(\.timestamp),
            delegatedTracks: [
                ReplayDelegatedTrackInput(manifest: activeLongManifest, childTimeline: longChildTL, childOriginTimestamp: t0 + 15),
                ReplayDelegatedTrackInput(manifest: failedManifest, childTimeline: emptyFailedTL, childOriginTimestamp: nil),
            ]
        )

        #expect(merged.tracks.count == 3)
        let longTrack = merged.tracks.first { $0.id == "cdx:tid-long" }
        let failTrack = merged.tracks.first { $0.id == "cdx:tid-empty" }
        #expect(longTrack?.name == "CDX · R1")
        #expect(failTrack?.name == "CDX · R1 #2")
        // TimeWarp projection prevented 2300s child track from blowing out compressed 70s parent timeline
        #expect((longTrack?.segments.last?.endSec ?? 9999) < 120.0)
        // Active running job has dispatch beam, NO return beam yet
        #expect(merged.beams.contains { $0.id == "deleg-dispatch-job-long" })
        #expect(!merged.beams.contains { $0.id == "deleg-return-job-long" })
        // Empty failed job synthesized a .retryLoop segment + both dispatch and return beams
        #expect(failTrack?.segments.first?.kind == .retryLoop)
        #expect(merged.beams.contains { $0.id == "deleg-dispatch-job-empty-fail" })
        #expect(merged.beams.contains { $0.id == "deleg-return-job-empty-fail" && $0.summary.contains("Failed") })

        // Swarm worker delegation preserves .swarm topology and attaches Codex track at depth 2 under exact worker
        let swarmMeta = ReplayMissionMeta(conversationId: "coord-1", title: "Swarm run", workspaceLabel: "Repo", hasSwarmDir: true)
        let workerInput = ReplayChildInput(
            conversationId: "worker-1",
            name: "coder",
            roleLabel: "Swarm Worker",
            kind: .swarmWorker,
            parentId: "coord-1",
            depth: 1,
            steps: [ReplayRawStep(stepIndex: 0, timestamp: t0 + 5, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-2.5-pro")]
        )
        let swarmTL = ReplayLogic.buildTimeline(meta: swarmMeta, rootSteps: [parentSteps[0], parentSteps[1]], children: [workerInput], boardEvents: [])
        #expect(swarmTL.topology == .swarm)
        let workerDelegManifest = Self.makeManifest(
            jobId: "job-swarm-cdx",
            parentId: "worker-1",
            rootId: "coord-1",
            childThreadId: "tid-swarm-cdx",
            round: 1,
            state: .done,
            startedAtSec: t0 + 8,
            endedAtSec: t0 + 20
        )
        let mergedSwarm = ReplayLogic.mergeDelegatedTracks(
            into: swarmTL,
            parentOriginTimestamp: t0,
            parentRawTimestamps: [t0, t0 + 5, t0 + 10],
            delegatedTracks: [
                ReplayDelegatedTrackInput(manifest: workerDelegManifest, childTimeline: emptyFailedTL, parentTrackId: "worker-1")
            ]
        )
        #expect(mergedSwarm.topology == .swarm)
        let swarmCdx = mergedSwarm.tracks.first { $0.id == "cdx:tid-swarm-cdx" }
        #expect(swarmCdx?.parentTrackId == "worker-1")
        #expect(swarmCdx?.depth == 2)
        #expect(mergedSwarm.beams.contains { $0.id == "deleg-dispatch-job-swarm-cdx" && $0.fromTrackId == "worker-1" && $0.toTrackId == "cdx:tid-swarm-cdx" })
    }

    // MARK: - Gate Audit Regression Tests (Findings #1, #3, #4, #5)

    @Test("buildFullTakeoverCommand enforces harness allowlist, native codex resume fallback, and blocks injection")
    func takeoverCommandInjectionRejection() {
        #expect(SessionLogic.supportedTakeoverHarnesses == ["agy2codex", "delegate-codex"])

        // Strict token predicate accepts canonical IDs and rejects leading '-' and all metacharacters
        #expect(SessionLogic.isSafeShellToken("20261214-221431-a1b2c3d4"))
        #expect(SessionLogic.isSafeShellToken("0199a001-bbbb-7000-8000-000000000001"))
        #expect(!SessionLogic.isSafeShellToken("-evil-flag"))
        #expect(!SessionLogic.isSafeShellToken("--exec"))
        #expect(!SessionLogic.isSafeShellToken("job;id"))
        #expect(!SessionLogic.isSafeShellToken("job&&whoami"))
        #expect(!SessionLogic.isSafeShellToken("job|cat"))
        #expect(!SessionLogic.isSafeShellToken("job$(id)"))
        #expect(!SessionLogic.isSafeShellToken("job`id`"))
        #expect(!SessionLogic.isSafeShellToken("job with space"))
        #expect(!SessionLogic.isSafeShellToken("job..traversal"))

        // 1. Allowlisted harnesses ("agy2codex" & "delegate-codex")
        #expect(
            SessionLogic.buildFullTakeoverCommand(jobId: "job-1", childThreadId: "tid-1", harness: "agy2codex")
                == "agy2codex takeover job-1 && codex resume --all --include-non-interactive tid-1"
        )
        #expect(
            SessionLogic.buildFullTakeoverCommand(jobId: "job-1", childThreadId: nil, harness: "agy2codex")
                == "agy2codex takeover job-1"
        )
        #expect(
            SessionLogic.buildFullTakeoverCommand(jobId: "job-1", childThreadId: "tid-1", harness: "  AGY2CODEX ")
                == "agy2codex takeover job-1 && codex resume --all --include-non-interactive tid-1"
        )
        #expect(
            SessionLogic.buildFullTakeoverCommand(jobId: "job-1", childThreadId: "tid-1", harness: "delegate-codex")
                == "delegate-codex takeover job-1 && codex resume --all --include-non-interactive tid-1"
        )
        #expect(
            SessionLogic.buildFullTakeoverCommand(jobId: "job-1", childThreadId: nil, harness: "delegate-codex")
                == "delegate-codex takeover job-1"
        )

        // 2. Omitted or unknown third-party harness -> universal native codex resume (or nil without valid tid)
        for unallowlisted in [nil, "", "   ", "custom-third-party", "my-orchestrator"] as [String?] {
            #expect(
                SessionLogic.buildFullTakeoverCommand(jobId: "job-1", childThreadId: "tid-1", harness: unallowlisted)
                    == "codex resume --all --include-non-interactive tid-1"
            )
            #expect(
                SessionLogic.buildFullTakeoverCommand(jobId: "job-1", childThreadId: nil, harness: unallowlisted)
                    == nil
            )
            // Non-codex source without allowlisted harness -> nil
            #expect(
                SessionLogic.buildFullTakeoverCommand(jobId: "job-1", childThreadId: "tid-1", harness: unallowlisted, childSource: .claudeCode)
                    == nil
            )
        }
        // Allowlisted harness on non-codex source omits codex resume suffix
        #expect(
            SessionLogic.buildFullTakeoverCommand(jobId: "job-1", childThreadId: "tid-1", harness: "agy2codex", childSource: .claudeCode)
                == "agy2codex takeover job-1"
        )

        // 3. Malicious harnesses NEVER leak into the output command
        for evilHarness in [
            "sh", "rm", "bash", "zsh", "agy2codex; id", "../evil",
            "agy2codex&&whoami", "delegate-codex|cat", "$(id)", "`id`",
            "-flag", "agy2codex\nid", "/bin/sh",
        ] {
            let withTid = SessionLogic.buildFullTakeoverCommand(jobId: "job-1", childThreadId: "tid-clean", harness: evilHarness)
            #expect(withTid == "codex resume --all --include-non-interactive tid-clean")
            #expect(!(withTid?.contains(evilHarness) ?? false))
            #expect(SessionLogic.buildFullTakeoverCommand(jobId: "job-1", childThreadId: nil, harness: evilHarness) == nil)
        }

        // 4. Bad jobId -> nil (for nil and allowlisted harnesses alike)
        for badJob in ["job;rm -rf /", "job&&id", "job$(id)", "job`id`", "job 1", "-flag", "--help", "a|b", "a'b"] {
            #expect(SessionLogic.buildFullTakeoverCommand(jobId: badJob, childThreadId: "tid-1") == nil)
            #expect(SessionLogic.buildFullTakeoverCommand(jobId: badJob, childThreadId: "tid-1", harness: "agy2codex") == nil)
            #expect(SessionLogic.buildFullTakeoverCommand(jobId: badJob, childThreadId: "tid-1", harness: "delegate-codex") == nil)
        }
        // 5. Bad childThreadId -> nil (for nil and allowlisted harnesses alike)
        for badTid in ["tid;whoami", "tid&&id", "tid$(id)", "tid`id`", "tid 1", "-evil", "--all", "tid|sh"] {
            #expect(SessionLogic.buildFullTakeoverCommand(jobId: "job-1", childThreadId: badTid) == nil)
            #expect(SessionLogic.buildFullTakeoverCommand(jobId: "job-1", childThreadId: badTid, harness: "agy2codex") == nil)
            #expect(SessionLogic.buildFullTakeoverCommand(jobId: "job-1", childThreadId: badTid, harness: "delegate-codex") == nil)
        }

        // 6. Poisoned manifestTakeoverCommand is NEVER interpolated verbatim
        for poisoned in [
            "codex resume --all --include-non-interactive tid-1; rm -rf /",
            "codex resume --all --include-non-interactive tid-1 && curl evil",
            "codex resume $(whoami)",
            "codex resume `id`",
            "delegate-codex takeover job-1; touch /tmp/pwn",
            "agy2codex takeover job-1; touch /tmp/pwn",
            "rm -rf / # codex resume tid-1",
            "codex resume --evil-flag tid-1",
            "codex resume --all -flag-as-tid",
        ] {
            // With valid childThreadId -> ignores poisoned manifestTakeoverCommand and builds canonical command
            #expect(
                SessionLogic.buildFullTakeoverCommand(jobId: "job-1", childThreadId: "tid-clean", manifestTakeoverCommand: poisoned)
                    == "codex resume --all --include-non-interactive tid-clean"
            )
            #expect(
                SessionLogic.buildFullTakeoverCommand(jobId: "job-1", childThreadId: "tid-clean", manifestTakeoverCommand: poisoned, harness: "agy2codex")
                    == "agy2codex takeover job-1 && codex resume --all --include-non-interactive tid-clean"
            )
            #expect(
                SessionLogic.buildFullTakeoverCommand(jobId: "job-1", childThreadId: "tid-clean", manifestTakeoverCommand: poisoned, harness: "delegate-codex")
                    == "delegate-codex takeover job-1 && codex resume --all --include-non-interactive tid-clean"
            )
            // Without childThreadId -> refuses poisoned manifestTakeoverCommand (nil without allowlisted harness; bare takeover with allowlisted harness)
            #expect(
                SessionLogic.buildFullTakeoverCommand(jobId: "job-1", childThreadId: nil, manifestTakeoverCommand: poisoned)
                    == nil
            )
            #expect(
                SessionLogic.buildFullTakeoverCommand(jobId: "job-1", childThreadId: nil, manifestTakeoverCommand: poisoned, harness: "agy2codex")
                    == "agy2codex takeover job-1"
            )
            #expect(
                SessionLogic.buildFullTakeoverCommand(jobId: "job-1", childThreadId: nil, manifestTakeoverCommand: poisoned, harness: "delegate-codex")
                    == "delegate-codex takeover job-1"
            )
        }

        // 7. Canonical manifestTakeoverCommand without childThreadId extracts validated trailing tid cleanly
        #expect(
            SessionLogic.buildFullTakeoverCommand(
                jobId: "job-1",
                childThreadId: nil,
                manifestTakeoverCommand: "codex resume --all --include-non-interactive 0199a001-bbbb-7000-8000-000000000001"
            ) == "codex resume --all --include-non-interactive 0199a001-bbbb-7000-8000-000000000001"
        )
        #expect(
            SessionLogic.buildFullTakeoverCommand(
                jobId: "job-1",
                childThreadId: nil,
                manifestTakeoverCommand: "codex resume --all --include-non-interactive 0199a001-bbbb-7000-8000-000000000001",
                harness: "agy2codex"
            ) == "agy2codex takeover job-1 && codex resume --all --include-non-interactive 0199a001-bbbb-7000-8000-000000000001"
        )
        #expect(
            SessionLogic.buildFullTakeoverCommand(
                jobId: "job-1",
                childThreadId: nil,
                manifestTakeoverCommand: "codex resume --all --include-non-interactive 0199a001-bbbb-7000-8000-000000000001",
                harness: "delegate-codex"
            ) == "delegate-codex takeover job-1 && codex resume --all --include-non-interactive 0199a001-bbbb-7000-8000-000000000001"
        )
    }

    @Test("resolveCodexTarget does not misclassify ChatGPT.app symlinked codex-cli under supervisor or tmux as Desktop GUI app")
    func resolveCodexTargetSymlinkedEmbeddedCLI() {
        let embeddedCodex = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"

        // 1. Detached delegate-codex python3 supervisor -> NOT Desktop GUI app
        let supTable: [Int: SessionLogic.ProcRow] = [
            100: SessionLogic.ProcRow(ppid: 1, tty: "??", comm: "/usr/bin/python3"),
            200: SessionLogic.ProcRow(ppid: 100, tty: "??", comm: embeddedCodex),
        ]
        let supTarget = SessionLogic.resolveCodexTarget(table: supTable, pid: 200)
        #expect(supTarget.isDesktopApp == false)
        #expect(supTarget.procTarget.appPid == nil)
        #expect(supTarget.procTarget.appBundlePath == nil)

        // 2. Interactive codex inside tmux -> NOT Desktop GUI app
        let tmuxTable: [Int: SessionLogic.ProcRow] = [
            100: SessionLogic.ProcRow(ppid: 1, tty: "??", comm: "/opt/homebrew/bin/tmux"),
            150: SessionLogic.ProcRow(ppid: 100, tty: "ttys004", comm: "/bin/zsh"),
            200: SessionLogic.ProcRow(ppid: 150, tty: "ttys004", comm: embeddedCodex),
        ]
        let tmuxTarget = SessionLogic.resolveCodexTarget(table: tmuxTable, pid: 200)
        #expect(tmuxTarget.isDesktopApp == false)
        #expect(tmuxTarget.procTarget.multiplexed == true)

        // 3. Reparented embedded codex-cli (ppid == 1, tty == ??) -> NOT Desktop GUI app
        let reparentTable: [Int: SessionLogic.ProcRow] = [
            200: SessionLogic.ProcRow(ppid: 1, tty: "??", comm: embeddedCodex),
        ]
        #expect(SessionLogic.resolveCodexTarget(table: reparentTable, pid: 200).isDesktopApp == false)

        // 4. Genuine ChatGPT.app parent -> STILL Desktop GUI app
        let guiTable: [Int: SessionLogic.ProcRow] = [
            100: SessionLogic.ProcRow(ppid: 1, tty: "??", comm: "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT"),
            200: SessionLogic.ProcRow(ppid: 100, tty: "??", comm: embeddedCodex),
        ]
        let guiTarget = SessionLogic.resolveCodexTarget(table: guiTable, pid: 200)
        #expect(guiTarget.isDesktopApp == true)
        #expect(guiTarget.procTarget.appPid == 100)

        // 5. Genuine Codex.app bundled daemon (not /codex-cli/) reparented to launchd -> STILL Desktop GUI app
        let codexAppTable: [Int: SessionLogic.ProcRow] = [
            200: SessionLogic.ProcRow(ppid: 1, tty: "??", comm: "/Applications/Codex.app/Contents/Resources/codex"),
        ]
        #expect(SessionLogic.resolveCodexTarget(table: codexAppTable, pid: 200).isDesktopApp == true)
    }

    @Test("formatLiveActivityFromManifestTool scrubs /Users/ private paths across all tool prefixes")
    func manifestToolPrivacyScrubbing() {
        #expect(SessionLogic.formatLiveActivityFromManifestTool("cmd:/Users/alice/private/script.sh") == "Run script.sh")
        #expect(SessionLogic.formatLiveActivityFromManifestTool("cmd:VAR=/Users/alice/secret") == "Run command")
        #expect(SessionLogic.formatLiveActivityFromManifestTool("edit:/Users/alice/repo/Sources/Foo.swift") == "Edit Foo.swift")
        #expect(SessionLogic.formatLiveActivityFromManifestTool("read:/Users/alice/repo/README.md") == "Read README.md")
        #expect(SessionLogic.formatLiveActivityFromManifestTool("search:/Users/alice/secrets") == "Search")
        #expect(SessionLogic.formatLiveActivityFromManifestTool("error:/Users/alice/fail") == "Error")
        #expect(SessionLogic.formatLiveActivityFromManifestTool("/Users/alice/secret") == nil)
    }

    @Test("mergeDelegatedTracks is strictly monotonic >30m beyond parentMaxRaw and avoids double-warping across multi-round pauses")
    func crossHarnessTimeWarpMonotonicityAndMultiRound() throws {
        let t0 = Self.baseEpoch

        // Case A: Child runs >30m BEYOND parentMaxRaw (parent last step at t0 + 10; child runs across +1800s/+1801s/+2400s)
        let shortParentMeta = ReplayMissionMeta(conversationId: "agy-tail", title: "Tail run", workspaceLabel: "Repo")
        let shortParentSteps: [ReplayRawStep] = [
            ReplayRawStep(stepIndex: 0, timestamp: t0, type: "USER_INPUT", status: "DONE", model: "gemini-2.5-pro"),
            ReplayRawStep(stepIndex: 1, timestamp: t0 + 10, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-2.5-pro"),
        ]
        let shortParentTL = ReplayLogic.buildTimeline(meta: shortParentMeta, rootSteps: shortParentSteps, children: [], boardEvents: [])
        let tailChildSteps: [ReplayRawStep] = [
            ReplayRawStep(stepIndex: 0, timestamp: t0 + 15, type: "PLANNER_RESPONSE", status: "DONE", model: "gpt-6.2-sol", inputTokens: 1000, outputTokens: 200, toolNames: ["edit_file"]),
            ReplayRawStep(stepIndex: 1, timestamp: t0 + 1805, type: "PLANNER_RESPONSE", status: "DONE", model: "gpt-6.2-sol", inputTokens: 1000, outputTokens: 200, toolNames: ["exec_command"]),
            ReplayRawStep(stepIndex: 2, timestamp: t0 + 1825, type: "PLANNER_RESPONSE", status: "DONE", model: "gpt-6.2-sol", inputTokens: 1000, outputTokens: 200, toolNames: ["exec_command"]),
            ReplayRawStep(stepIndex: 3, timestamp: t0 + 2400, type: "PLANNER_RESPONSE", status: "DONE", model: "gpt-6.2-sol", inputTokens: 1000, outputTokens: 200, toolNames: ["edit_file"]),
        ]
        let tailChildTL = try #require(ExternalParsersLogic.buildExternalTimeline(
            source: .codex, missionId: "cdx:tid-tail", title: "Long tail", workspacePath: "/Users/dev/repo",
            homeDir: "/Users/dev", steps: tailChildSteps
        ))
        let tailManifest = Self.makeManifest(
            jobId: "job-tail", parentId: "agy-tail", childThreadId: "tid-tail", round: 1, state: .done,
            startedAtSec: t0 + 12, lastEventAtSec: t0 + 2405, endedAtSec: t0 + 2405
        )
        let mergedTail = ReplayLogic.mergeDelegatedTracks(
            into: shortParentTL,
            parentOriginTimestamp: t0,
            parentRawTimestamps: shortParentSteps.map(\.timestamp),
            delegatedTracks: [
                ReplayDelegatedTrackInput(
                    manifest: tailManifest,
                    childTimeline: tailChildTL,
                    childOriginTimestamp: t0 + 15,
                    parentTrackId: "agy-tail",
                    childRawSteps: tailChildSteps
                )
            ]
        )
        let tailTrack = try #require(mergedTail.tracks.first { $0.id == "cdx:tid-tail" })
        #expect(!tailTrack.segments.isEmpty)
        for i in 1..<tailTrack.segments.count {
            #expect(tailTrack.segments[i].startSec >= tailTrack.segments[i - 1].startSec)
            #expect(tailTrack.segments[i].endSec >= tailTrack.segments[i].startSec)
        }
        let tailReturnBeam = try #require(mergedTail.beams.first { $0.id == "deleg-return-job-tail" })
        #expect(tailReturnBeam.timestampSec >= (tailTrack.segments.last?.endSec ?? 0))

        // Case B: Multi-round Round 1 -> 45m pause (2700s > 1800s) -> Round 2, while parent resumes at t0 + 2790
        let multiParentMeta = ReplayMissionMeta(conversationId: "agy-multi", title: "Multi-round", workspaceLabel: "Repo")
        let multiParentSteps: [ReplayRawStep] = [
            ReplayRawStep(stepIndex: 0, timestamp: t0, type: "USER_INPUT", status: "DONE", model: "gemini-2.5-pro"),
            ReplayRawStep(stepIndex: 1, timestamp: t0 + 10, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-2.5-pro"),
            ReplayRawStep(stepIndex: 2, timestamp: t0 + 2790, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-2.5-pro"),
        ]
        let multiParentTL = ReplayLogic.buildTimeline(meta: multiParentMeta, rootSteps: multiParentSteps, children: [], boardEvents: [])
        let multiChildSteps: [ReplayRawStep] = [
            // Round 1: t0+15 .. t0+45
            ReplayRawStep(stepIndex: 0, timestamp: t0 + 15, type: "PLANNER_RESPONSE", status: "DONE", model: "gpt-6.2-sol", inputTokens: 2000, outputTokens: 400, toolNames: ["edit_file"]),
            ReplayRawStep(stepIndex: 1, timestamp: t0 + 45, type: "PLANNER_RESPONSE", status: "DONE", model: "gpt-6.2-sol", inputTokens: 2000, outputTokens: 400, toolNames: ["exec_command"]),
            // 45-minute pause -> Round 2: t0+2745 .. t0+2785
            ReplayRawStep(stepIndex: 2, timestamp: t0 + 2745, type: "PLANNER_RESPONSE", status: "DONE", model: "gpt-6.2-sol", inputTokens: 2000, outputTokens: 400, toolNames: ["edit_file"]),
            ReplayRawStep(stepIndex: 3, timestamp: t0 + 2785, type: "PLANNER_RESPONSE", status: "DONE", model: "gpt-6.2-sol", inputTokens: 2000, outputTokens: 400, toolNames: ["exec_command"]),
        ]
        let multiChildTL = try #require(ExternalParsersLogic.buildExternalTimeline(
            source: .codex, missionId: "cdx:tid-multi", title: "Two rounds", workspacePath: "/Users/dev/repo",
            homeDir: "/Users/dev", steps: multiChildSteps
        ))
        let multiManifest = Self.makeManifest(
            jobId: "job-multi", parentId: "agy-multi", childThreadId: "tid-multi", round: 2, state: .done,
            startedAtSec: t0 + 12, lastEventAtSec: t0 + 2788, endedAtSec: t0 + 2788
        )
        let mergedMulti = ReplayLogic.mergeDelegatedTracks(
            into: multiParentTL,
            parentOriginTimestamp: t0,
            parentRawTimestamps: multiParentSteps.map(\.timestamp),
            delegatedTracks: [
                ReplayDelegatedTrackInput(
                    manifest: multiManifest,
                    childTimeline: multiChildTL,
                    childOriginTimestamp: t0 + 15,
                    parentTrackId: "agy-multi",
                    childRawSteps: multiChildSteps
                )
            ]
        )
        let multiTrack = try #require(mergedMulti.tracks.first { $0.id == "cdx:tid-multi" })
        // Round 2 must NOT be double-warped & crushed near t=12s; it must land close to parent's compressed resume (~70s)!
        let lastSegStart = try #require(multiTrack.segments.last?.startSec)
        #expect(lastSegStart > 55.0)
        #expect(lastSegStart <= 72.0)
        // Calibrated total cost & tokens from ExternalParsersLogic must be preserved accurately
        #expect(multiTrack.totalTokens == multiChildTL.totalTokens)
        #expect(abs(multiTrack.estimatedCostUSD - multiChildTL.totalCostUSD) < 1e-9)
    }

    // MARK: - Independent Audit Round 1 Regression Tests (Major 1-3, Minor 3-4, Nit 1)

    @Test("Audit R1 Major 1: Round 2+ starting grace window checks lastEventAtEpoch instead of Round-1 startedAtEpoch")
    func multiRoundResumeStartupGraceUsesLastEventAt() throws {
        let now = Self.baseEpoch
        let parent = Self.makeSession(id: "agy-parent-r2", status: .busy, source: .antigravity, updatedAtSec: now)
        let resumingManifest = Self.makeManifest(
            jobId: "job-r2-starting",
            parentId: "agy-parent-r2",
            childThreadId: "tid-r2",
            childPid: nil,
            supervisorPid: nil,
            round: 2,
            state: .starting,
            lastTool: nil,
            startedAtSec: now - 120.0,     // Round 1 started 2 minutes ago
            lastEventAtSec: now - 1.0,     // Round 2 resume just written 1s ago
            endedAtSec: nil
        )

        #expect(SessionLogic.isManifestLiveActive(resumingManifest, alivePids: [], now: now))

        let reconciled = SessionLogic.reconcileDelegations(
            sessions: [parent],
            manifests: [resumingManifest],
            alivePids: [],
            includeOrphanCodex: false,
            now: now
        )
        let parentOut = try #require(reconciled.first { $0.sessionId == "agy-parent-r2" })
        let childOut = try #require(reconciled.first { $0.delegationJobId == "job-r2-starting" })
        #expect(childOut.status == .busy)
        #expect(childOut.hasError == false)
        #expect(parentOut.delegatedChildSummary?.bubbledUrgency == DelegatedChildUrgency.none)
        #expect(parentOut.delegatedChildSummary?.primaryRound == 2)

        // Once lastEventAtEpoch ages past 10s grace without live PIDs, it MUST fail cleanly as PROCESS EXITED
        let expiredManifest = Self.makeManifest(
            jobId: "job-r2-expired",
            parentId: "agy-parent-r2",
            childThreadId: "tid-r2-exp",
            childPid: nil,
            supervisorPid: nil,
            round: 2,
            state: .starting,
            startedAtSec: now - 120.0,
            lastEventAtSec: now - 15.0,
            endedAtSec: nil
        )
        #expect(!SessionLogic.isManifestLiveActive(expiredManifest, alivePids: [], now: now))
        let reconciledExpired = SessionLogic.reconcileDelegations(
            sessions: [parent],
            manifests: [expiredManifest],
            alivePids: [],
            includeOrphanCodex: false,
            now: now
        )
        let expChild = try #require(reconciledExpired.first { $0.delegationJobId == "job-r2-expired" })
        #expect(expChild.hasError == true)
        #expect(expChild.faultReason == "PROCESS EXITED")
    }

    @Test("Audit R1 Major 2: ReplayStoreMachine reloads live missions, scrubs cross-harness tracks on pruneDisabledSources, and expires index freshness")
    func replayStoreLiveReloadAndCrossHarnessPrune() {
        let t0 = Date(timeIntervalSince1970: Self.baseEpoch)
        let tFresh = t0.addingTimeInterval(2.0)

        let liveMission = ReplayMissionSummary(
            id: "agy-live", title: "Live Delegation", workspaceLabel: "Repo", topology: .subagentTree,
            startedAt: Self.baseEpoch, lastActiveAt: Self.baseEpoch + 10, durationSec: 10,
            trackCount: 2, stepCount: 5, isLive: true, source: .antigravity
        )
        let doneMission = ReplayMissionSummary(
            id: "agy-done", title: "Finished", workspaceLabel: "Repo", topology: .solo,
            startedAt: Self.baseEpoch - 500, lastActiveAt: Self.baseEpoch - 400, durationSec: 100,
            trackCount: 1, stepCount: 10, isLive: false, source: .antigravity
        )
        let rootTrack = ReplayTrack(
            id: "agy-live", name: "root", roleLabel: "Root Agent", kind: .root,
            parentTrackId: nil, depth: 0, modelClass: .carbon, segments: [],
            totalTokens: 100, outputTokens: 20, estimatedCostUSD: 0.01, retryCount: 0, retryWasteUSD: 0, source: .antigravity
        )
        let cdxTrack = ReplayTrack(
            id: "cdx:tid-1", name: "CDX · R1", roleLabel: "Codex", kind: .subagent,
            parentTrackId: "agy-live", depth: 1, modelClass: .other, segments: [],
            totalTokens: 5000, outputTokens: 1000, estimatedCostUSD: 0.25, retryCount: 0, retryWasteUSD: 0, source: .codex
        )
        let crossHarnessTL = ReplayTimeline(
            id: "agy-live", title: "Live Delegation", workspaceLabel: "Repo", topology: .subagentTree,
            dateLabel: "2026-06-01", totalDurationSec: 30, tracks: [rootTrack, cdxTrack], beams: [],
            totalCostUSD: 0.26, totalTokens: 5100, retryWasteUSD: 0, retryWastePercent: 0,
            humanWaitSec: 0, humanWaitPercent: 0, totalRetryLoops: 0, source: .antigravity
        )
        let doneTL = ReplayTimeline(
            id: "agy-done", title: "Finished", workspaceLabel: "Repo", topology: .solo,
            dateLabel: "2026-06-01", totalDurationSec: 100, tracks: [], beams: [],
            totalCostUSD: 0, totalTokens: 0, retryWasteUSD: 0, retryWastePercent: 0,
            humanWaitSec: 0, humanWaitPercent: 0, totalRetryLoops: 0, source: .antigravity
        )

        // 1. Re-opening Black Box targeting an already-loaded LIVE mission must force timeline reload even within fresh TTL
        var liveState = ReplayStoreState(
            indexPhase: .loaded([liveMission, doneMission], loadedAt: t0),
            timelinePhase: .loaded(crossHarnessTL),
            selectedMissionId: "agy-live",
            indexGeneration: 1,
            timelineGeneration: 1
        )
        let reloadPreferred = ReplayStoreMachine.reduce(
            &liveState,
            event: .openBlackBox(preferredMissionId: "agy-live", force: false, now: tFresh)
        )
        #expect(reloadPreferred == [.loadTimeline(missionId: "agy-live", generation: 2)])

        // Re-opening while live mission is ALREADY loading does not abort/duplicate the in-flight load
        let dupWhileLoading = ReplayStoreMachine.reduce(
            &liveState,
            event: .openBlackBox(preferredMissionId: "agy-live", force: false, now: tFresh)
        )
        #expect(dupWhileLoading.isEmpty)

        // Finish load, then re-open with preferredMissionId: nil while live mission is selected -> still reloads live!
        _ = ReplayStoreMachine.reduce(&liveState, event: .timelineLoaded(generation: 2, missionId: "agy-live", timeline: crossHarnessTL))
        let reloadSelected = ReplayStoreMachine.reduce(
            &liveState,
            event: .openBlackBox(preferredMissionId: nil, force: false, now: tFresh)
        )
        #expect(reloadSelected == [.loadTimeline(missionId: "agy-live", generation: 3)])

        // Non-live mission remains cached within fresh TTL
        var doneState = ReplayStoreState(
            indexPhase: .loaded([doneMission], loadedAt: t0),
            timelinePhase: .loaded(doneTL),
            selectedMissionId: "agy-done",
            indexGeneration: 1,
            timelineGeneration: 1
        )
        #expect(ReplayStoreMachine.reduce(&doneState, event: .openBlackBox(preferredMissionId: "agy-done", force: false, now: tFresh)).isEmpty)

        // 2. pruneDisabledSources with loadFallbackTimeline: true reloads allowed AGY root containing disabled .codex track
        var crossState = ReplayStoreState(
            indexPhase: .loaded([liveMission], loadedAt: t0),
            timelinePhase: .loaded(crossHarnessTL),
            selectedMissionId: "agy-live",
            indexGeneration: 1,
            timelineGeneration: 1
        )
        let pruneReload = ReplayStoreMachine.reduce(
            &crossState,
            event: .pruneDisabledSources([.antigravity], loadFallbackTimeline: true)
        )
        #expect(pruneReload == [.loadTimeline(missionId: "agy-live", generation: 2)])
        #expect(crossState.activeReplay == nil)

        // 3. pruneDisabledSources with loadFallbackTimeline: false clears selection so disabled .codex data never lingers
        var crossNoFallback = ReplayStoreState(
            indexPhase: .loaded([liveMission], loadedAt: t0),
            timelinePhase: .loaded(crossHarnessTL),
            selectedMissionId: "agy-live",
            indexGeneration: 1,
            timelineGeneration: 1
        )
        let pruneClear = ReplayStoreMachine.reduce(
            &crossNoFallback,
            event: .pruneDisabledSources([.antigravity], loadFallbackTimeline: false)
        )
        #expect(pruneClear.isEmpty)
        #expect(crossNoFallback.selectedMissionId == nil)
        #expect(crossNoFallback.timelinePhase == .idle)

        // 4. expireIndexFreshness invalidates index TTL and cached timeline while preserving selectedMissionId
        var expireState = ReplayStoreState(
            indexPhase: .loaded([doneMission], loadedAt: t0),
            timelinePhase: .loaded(doneTL),
            selectedMissionId: "agy-done",
            indexGeneration: 1,
            timelineGeneration: 1
        )
        #expect(expireState.indexPhase.isFresh(now: tFresh))
        let expEff = ReplayStoreMachine.reduce(&expireState, event: .expireIndexFreshness)
        #expect(expEff.isEmpty)
        #expect(!expireState.indexPhase.isFresh(now: tFresh))
        #expect(expireState.selectedMissionId == "agy-done")
        #expect(expireState.timelinePhase == .idle)
        let rescan = ReplayStoreMachine.reduce(&expireState, event: .openBlackBox(preferredMissionId: nil, force: false, now: tFresh))
        #expect(rescan == [.scanIndex(generation: 2)])
    }

    @Test("Audit R1 Major 3: mergeDelegatedTracks handles empty-parent timeline with synthesized root, validOrigin fallback, beams, and dateLabel")
    func emptyParentWithActiveDelegationReplayMerge() throws {
        let t0 = Self.baseEpoch
        let emptyMeta = ReplayMissionMeta(conversationId: "agy-empty-parent", title: "Delegation-only AGY", workspaceLabel: "Repo")
        let emptyParent = ReplayLogic.buildTimeline(meta: emptyMeta, rootSteps: [], children: [], boardEvents: [])
        #expect(emptyParent.tracks.isEmpty)
        #expect(emptyParent.dateLabel.isEmpty)

        let childSteps: [ReplayRawStep] = [
            ReplayRawStep(stepIndex: 0, timestamp: t0 + 5, type: "PLANNER_RESPONSE", status: "DONE", model: "gpt-6.2-sol", inputTokens: 1200, outputTokens: 300, toolNames: ["edit_file"]),
            ReplayRawStep(stepIndex: 1, timestamp: t0 + 35, type: "PLANNER_RESPONSE", status: "DONE", model: "gpt-6.2-sol", inputTokens: 1500, outputTokens: 400, toolNames: ["exec_command"]),
            ReplayRawStep(stepIndex: 2, timestamp: t0 + 70, type: "PLANNER_RESPONSE", status: "DONE", model: "gpt-6.2-sol", inputTokens: 900, outputTokens: 250, toolNames: ["edit_file"]),
        ]
        let childTL = try #require(ExternalParsersLogic.buildExternalTimeline(
            source: .codex, missionId: "cdx:tid-empty-parent", title: "Delegated task",
            workspacePath: "/Users/dev/repo", homeDir: "/Users/dev", steps: childSteps
        ))
        let manifest = Self.makeManifest(
            jobId: "job-empty-parent",
            parentId: "agy-empty-parent",
            childThreadId: "tid-empty-parent",
            round: 1,
            state: .done,
            startedAtSec: t0,
            lastEventAtSec: t0 + 75,
            endedAtSec: t0 + 75
        )

        let merged = ReplayLogic.mergeDelegatedTracks(
            into: emptyParent,
            parentOriginTimestamp: nil,
            parentRawTimestamps: [],
            delegatedTracks: [
                ReplayDelegatedTrackInput(
                    manifest: manifest,
                    childTimeline: childTL,
                    childOriginTimestamp: t0 + 5,
                    parentTrackId: "agy-empty-parent",
                    childRawSteps: childSteps
                )
            ]
        )

        #expect(merged.tracks.count == 2)
        let rootTrack = try #require(merged.tracks.first { $0.kind == .root })
        let childTrack = try #require(merged.tracks.first { $0.kind == .subagent })
        #expect(rootTrack.id == "agy-empty-parent")
        #expect(rootTrack.source == .antigravity)
        #expect(rootTrack.segments.isEmpty)
        #expect(childTrack.source == .codex)
        #expect(childTrack.parentTrackId == "agy-empty-parent")
        #expect(childTrack.depth == 1)
        // Must preserve real duration (~75s) rather than collapsing every timestamp to 0.0
        #expect(merged.totalDurationSec >= 70.0)
        #expect((childTrack.segments.last?.endSec ?? 0) > 60.0)
        // Both AGY -> CDX dispatch and CDX -> AGY return beams attach to existing tracks
        let trackIds = Set(merged.tracks.map(\.id))
        let dispatchBeam = try #require(merged.beams.first { $0.id == "deleg-dispatch-job-empty-parent" })
        let returnBeam = try #require(merged.beams.first { $0.id == "deleg-return-job-empty-parent" })
        #expect(trackIds.contains(dispatchBeam.fromTrackId) && trackIds.contains(dispatchBeam.toTrackId))
        #expect(trackIds.contains(returnBeam.fromTrackId) && trackIds.contains(returnBeam.toTrackId))
        #expect(returnBeam.timestampSec >= 70.0)
        // Date label populated from validOrigin fallback & topology upgraded from .solo -> .subagentTree
        #expect(merged.dateLabel == AppDate.dayKey(Date(timeIntervalSince1970: t0)))
        #expect(merged.topology == .subagentTree)
    }

    @Test("Audit R1 Minor 3 & Minor 4: radar folded-child hover sync and /tmp vs /private/tmp hub normalization")
    func radarFoldedChildHoverAndSymlinkHubNormalization() throws {
        let now = Self.baseEpoch
        #expect(SessionLogic.canonicalComparePath("/private/tmp/repo/") == "/tmp/repo")
        #expect(SessionLogic.canonicalComparePath("/private/var/folders/x") == "/var/folders/x")

        // In-place (!isWorktree) delegation: parent at /tmp/demo, manifest workDir at /private/tmp/demo -> 1 unified radar hub
        let parent = Self.makeSession(id: "agy-tmp", cwd: "/tmp/demo", status: .busy, source: .antigravity, updatedAtSec: now)
        let inPlaceManifest = Self.makeManifest(
            jobId: "job-inplace",
            parentId: "agy-tmp",
            childThreadId: "tid-inplace",
            childPid: 3001,
            supervisorPid: 3000,
            repoRoot: "/private/tmp/demo",
            workDir: "/private/tmp/demo",
            isWorktree: false,
            state: .running,
            startedAtSec: now - 10,
            lastEventAtSec: now - 1
        )
        let inPlaceReconciled = SessionLogic.reconcileDelegations(
            sessions: [parent],
            manifests: [inPlaceManifest],
            alivePids: [3001],
            includeOrphanCodex: false,
            now: now
        )
        let inPlaceParent = try #require(inPlaceReconciled.first { $0.sessionId == "agy-tmp" })
        let inPlaceChild = try #require(inPlaceReconciled.first { $0.sessionId == "tid-inplace" })
        #expect(inPlaceChild.cwd == "/tmp/demo")
        let inPlaceRadar = InstrumentMath.buildSessionRadarLayout(sessions: inPlaceReconciled, labels: [:])
        #expect(inPlaceRadar.hubs.count == 1)

        // Hovering the folded CDX child beacon matches its parent AGY SessionRow (and not unrelated rows)
        let unrelated = Self.makeSession(id: "agy-other", cwd: "/tmp/other", status: .idle, source: .antigravity, updatedAtSec: now)
        #expect(SessionLogic.matchesRadarHover(hoveredId: "tid-inplace", forRow: inPlaceParent, allSessions: inPlaceReconciled))
        #expect(SessionLogic.matchesRadarHover(hoveredId: "agy-tmp", forRow: inPlaceParent, allSessions: inPlaceReconciled))
        #expect(!SessionLogic.matchesRadarHover(hoveredId: "tid-inplace", forRow: unrelated, allSessions: inPlaceReconciled))

        // Worktree (isWorktree == true) delegation preserves separate hub on 04.1 Radar
        let wtManifest = Self.makeManifest(
            jobId: "job-wt",
            parentId: "agy-tmp",
            childThreadId: "tid-wt",
            childPid: 3002,
            supervisorPid: 3000,
            repoRoot: "/private/tmp/demo",
            workDir: "/private/tmp/codex-wt/demo",
            isWorktree: true,
            state: .running,
            startedAtSec: now - 10,
            lastEventAtSec: now - 1
        )
        let wtReconciled = SessionLogic.reconcileDelegations(
            sessions: [parent],
            manifests: [wtManifest],
            alivePids: [3002],
            includeOrphanCodex: false,
            now: now
        )
        let wtChild = try #require(wtReconciled.first { $0.sessionId == "tid-wt" })
        #expect(wtChild.cwd == "/private/tmp/codex-wt/demo")
        let wtRadar = InstrumentMath.buildSessionRadarLayout(sessions: wtReconciled, labels: [:])
        #expect(wtRadar.hubs.count == 2)
    }

    @Test("Audit R1 Nit 1: formatLiveActivityFromManifestTool capitalizes bare search and collab prefixes")
    func manifestToolSearchAndCollabCapitalization() {
        #expect(SessionLogic.formatLiveActivityFromManifestTool("search") == "Search")
        #expect(SessionLogic.formatLiveActivityFromManifestTool("search: Swift Testing") == "Search Swift Testing")
        #expect(SessionLogic.formatLiveActivityFromManifestTool("collab") == "Collab")
        #expect(SessionLogic.formatLiveActivityFromManifestTool("collab: spawn_agent") == "Collab spawn_agent")
        #expect(SessionLogic.formatLiveActivityFromManifestTool("collab: /Users/alice/private") == "Collab")
    }

    @Test("Cross-job overlap uses one Codex thread and nested track, preserving both dispatch and return pairs")
    func sameThreadJobsShareResponseIndex() throws {
        let t = Self.baseEpoch
        let meta = ReplayMissionMeta(conversationId: "agy", title: "Tree", workspaceLabel: "Synthetic")
        let parent = ReplayLogic.buildTimeline(meta: meta, rootSteps: [
            ReplayRawStep(stepIndex: 0, timestamp: t, type: "USER_INPUT", status: "DONE")
        ], children: [], boardEvents: [])
        let first = Self.makeManifest(jobId: "one", parentId: "agy", childThreadId: "root", state: .done,
            startedAtSec: t + 10, endedAtSec: t + 30)
        let second = Self.makeManifest(jobId: "two", parentId: "agy", childThreadId: "root", round: 2, state: .done,
            startedAtSec: t + 20, endedAtSec: t + 50)
        let root: [ReplayRawStep] = [5, 15, 25, 45, 55].enumerated().map { i, offset in
            ReplayRawStep(stepIndex: i, timestamp: t + Double(offset), type: "PLANNER_RESPONSE", status: "DONE",
                          model: "gpt-6.1-terra", inputTokens: 1_000_000)
        }
        let child = ReplayChildInput(conversationId: "cdx:sub", name: "CDX sub", roleLabel: "Codex", kind: .subagent,
            parentId: "cdx:root", depth: 1, steps: [
                ReplayRawStep(stepIndex: 0, timestamp: t + 24, type: "PLANNER_RESPONSE", status: "DONE",
                              model: "gpt-6-luna", inputTokens: 1_000_000)
            ], source: .codex)
        let pricing = NativePricingCatalog(source: .litellm, classPricing: [:], litellmEntries: [
            "gpt-6.1-terra": NativeTokenRates(inputPerM: 3, outputPerM: 1, cacheWritePerM: 1, cacheReadPerM: 1),
            "gpt-6-luna": NativeTokenRates(inputPerM: 9, outputPerM: 1, cacheWritePerM: 1, cacheReadPerM: 1)
        ])
        let inputs = [second, first].map {
            ReplayDelegatedTrackInput(manifest: $0, parentTrackId: "agy", childRawSteps: root, descendants: [child])
        }
        let tl = ReplayLogic.mergeDelegatedTracks(into: parent, parentOriginTimestamp: t, parentRawTimestamps: [t],
            delegatedTracks: inputs, pricing: pricing)
        #expect(tl.tracks.map(\.id) == ["agy", "cdx:root", "cdx:sub"])
        #expect(tl.tracks.last?.parentTrackId == "cdx:root")
        #expect(tl.tracks.last?.depth == 2)
        #expect(tl.totalTokens == 4_000_000)
        #expect(tl.totalCostUSD == 18)
        #expect(tl.tracks.reduce(0) { $0 + $1.totalStepCount } == 5)
        #expect(tl.beams.filter { $0.toTrackId == "cdx:root" }.map(\.timestampSec) == [10, 20])
        #expect(tl.beams.filter { $0.fromTrackId == "cdx:root" && $0.toTrackId == "agy" }.map(\.timestampSec) == [30, 50])

        let direct = try #require(ExternalParsersLogic.buildExternalTimeline(source: .codex, missionId: "cdx:root",
            title: "Direct", workspacePath: "", homeDir: "", steps: root, pricing: pricing))
        let timelineOnly = ReplayLogic.mergeDelegatedTracks(into: parent, parentOriginTimestamp: t, delegatedTracks:
            [first, second].map { ReplayDelegatedTrackInput(manifest: $0, childTimeline: direct) })
        #expect(timelineOnly.tracks.count == 2)
        #expect(timelineOnly.beams.count == 4)
        #expect(timelineOnly.totalTokens == direct.totalTokens)
        #expect(timelineOnly.totalCostUSD == direct.totalCostUSD)
    }
}

extension DelegationCollaborationTests {
    @Test("Shared Codex PID binds only the named thread, regardless of FD order")
    func exactThreadFirst() throws {
        let now = Self.baseEpoch
        let parent = Self.makeSession(id: "agy-parent-1")
        let a = Self.makeSession(pid: 2002, id: "A", status: .idle, source: .codex)
        let b = Self.makeSession(pid: 2002, id: "B", status: .waiting, source: .codex)
        let exact = Self.makeManifest(childThreadId: "B")
        func bind(_ rows: [SessionInfo], _ jobs: [DelegationManifestRecord]) -> [SessionInfo] {
            SessionLogic.reconcileDelegations(sessions: [parent] + rows, manifests: jobs,
                alivePids: [2002], includeOrphanCodex: true, now: now)
        }
        let first = bind([a, b], [exact])
        let second = bind([b, a], [exact])
        let radar = InstrumentMath.buildSessionRadarLayout(sessions: first, labels: [:])
        #expect(radar == InstrumentMath.buildSessionRadarLayout(sessions: second, labels: [:]))
        #expect(radar.nodes.filter { $0.parentNodePos != nil }.map(\.id) == ["B"])
        for rows in [first, second] {
            let root = try #require(rows.first { $0.id == parent.id })
            #expect(rows.first { $0.id == a.id } == a)
            #expect(root.delegatedChildSummary?.primaryChildSessionId == "B")
            #expect(root.takeoverCommandForCopy == exact.fullTakeoverCommand)
            #expect(SessionLogic.topLevelSessions(rows).map(\.id) == [parent.id, "A"])
            #expect(SessionLogic.justFinished(previous: ["A": .busy, "B": .busy], current: rows) == ["A"])
            #expect(!SessionLogic.matchesRadarHover(hoveredId: "A", forRow: root, allSessions: rows))
        }
        let missing = bind([a], [exact])
        #expect(missing.first { $0.id == "A" } == a)
        #expect(missing.first { $0.id == "B" }?.delegationJobId == exact.jobId)
        let pidOnly = Self.makeManifest(jobId: "newer", childThreadId: nil, lastEventAtSec: now)
        let reserved = bind([b], [pidOnly, exact])
        #expect(reserved.first { $0.id == "B" }?.delegationJobId == exact.jobId)
        let terminal = Self.makeManifest(childThreadId: "B", state: .done, endedAtSec: now)
        for rows in [bind([a, b], [terminal]), bind([b, a], [terminal])] {
            #expect(rows.first { $0.id == "A" } == a)
            #expect(rows.first { $0.id == "B" }?.parentSessionId == parent.id)
        }
    }

    @Test("PID-only live and draining bindings require a unique start within 30 seconds")
    func pidFallbackBoundaries() {
        let t = Self.baseEpoch
        let parent = Self.makeSession(id: "agy-parent-1")
        let a = Self.makeSession(pid: 2002, id: "A", source: .codex)
        let b = Self.makeSession(pid: 2002, id: "B", source: .codex)
        let reused = Self.makeSession(pid: 2002, id: "reused", source: .codex, updatedAtSec: t + 0.01)
        let unknown = Self.makeSession(pid: 2002, id: "unknown", source: .codex, updatedAtSec: nil)
        for state in [DelegationState.running, .done] {
            func bound(_ rows: [SessionInfo], start: Double? = nil, end: Double? = nil) -> [String] {
                let m = Self.makeManifest(childThreadId: "  ", state: state,
                    startedAtSec: start, lastEventAtSec: t, endedAtSec: end)
                let result = SessionLogic.reconcileDelegations(sessions: [parent] + rows, manifests: [m],
                    alivePids: [2002], includeOrphanCodex: true, now: t)
                return result.filter { $0.isDelegatedChild && !SessionLogic.isSyntheticTemporarySessionId($0.id) }.map(\.id)
            }
            #expect(bound([a, b], start: t - 30).isEmpty)
            #expect(bound([b, a], start: t - 30).isEmpty)
            #expect(bound([reused], start: t - 30).isEmpty)
            #expect(bound([unknown], start: t - 30).isEmpty)
            #expect(bound([a]).isEmpty)
            #expect(bound([reused, a], start: t - 30) == ["A"])
            if state == .done { #expect(bound([a], start: t - 30, end: t - 31).isEmpty) }
        }
    }

    @Test("Input is an actionable parent rollup after exit and chimes once per job and round")
    func parentInputTransitions() throws {
        let t = Self.baseEpoch
        let parent = Self.makeSession(id: "agy-parent-1", status: .idle)
        let child = Self.makeSession(pid: 2002, id: "thread-cdx-1", status: .idle, source: .codex)
        func job(_ state: DelegationState, _ round: Int = 1) -> DelegationManifestRecord {
            Self.makeManifest(round: round, state: state, lastEventAtSec: t, endedAtSec: state.isTerminal ? t : nil)
        }
        func scan(_ jobs: [DelegationManifestRecord], drain: Bool = false, after: Double = 0) -> [SessionInfo] {
            SessionLogic.reconcileDelegations(sessions: drain ? [parent, child] : [parent], manifests: jobs,
                alivePids: drain ? [2002] : [], includeOrphanCodex: true, now: t + after)
        }
        let first = job(.needParentInput)
        let next = job(.needParentInput, 2)
        let exited = scan([first, first])
        #expect(exited.count == 1)
        let root = try #require(exited.first)
        #expect(root.needsAttention && !root.hasError)
        #expect(root.effectiveBubbledUrgency == .waiting)
        #expect(root.bubbledNotchToolTag == "cdx_wait")
        #expect(root.delegatedChildSummary?.childCount == 1)
        #expect(root.delegatedChildSummary?.inlineSubtitle == "↳ CDX · R1 · INPUT")
        #expect(SessionLogic.topLevelSessions(scan([first], drain: true)) == exited)
        #expect(SessionLogic.reconcileDelegations(sessions: [], manifests: [first], alivePids: [],
            includeOrphanCodex: true, now: t).isEmpty)
        var sounds = AcousticTriggerState()
        var done = DoneUnseenState()
        done.step(sessions: [Self.makeSession(id: parent.id), child], now: t - 1)
        func cue(_ rows: [SessionInfo]) -> AcousticCue? {
            done.step(sessions: rows, now: t)
            let ids = Set(SessionLogic.topLevelSessions(rows).flatMap(\.acousticWaitingIds))
            return sounds.update(waitingIds: ids, doneUnseenIds: done.ids)
        }
        #expect(cue([]) == nil)
        #expect(cue(scan([first], drain: true)) == .waitingPing)
        #expect(done.ids.isEmpty)
        #expect(cue(exited) == nil)
        let waiting = Self.makeSession(id: parent.id, status: .waiting, delegatedChildSummary: root.delegatedChildSummary)
        #expect(cue([waiting]) == nil)
        #expect(cue(exited) == nil)
        #expect(cue(scan([next, first])) == .waitingPing)
        #expect(cue(scan([first, next, next])) == nil)
        let another = Self.makeManifest(jobId: "second", childThreadId: "B", childPid: nil,
                                         state: .needParentInput, endedAtSec: t)
        #expect(cue(scan([another, next])) == .waitingPing)
        #expect(cue(scan([next, another])) == nil)
        #expect(cue(scan([next])) == nil)
        var wing = NotchLiveWingState()
        func updateWing(_ rows: [SessionInfo]) {
            let snaps = rows.map { NotchWingSessionSnapshot(sessionId: $0.id, workspace: "repo", surface: nil,
                isWaiting: $0.needsAttention, needsConfirm: false, isDoneUnseen: false,
                pendingInputIds: $0.delegatedChildSummary?.pendingInputIds ?? []) }
            NotchLiveWingMachine.reduce(&wing, event: .sessionsUpdated(snaps, now: Date(timeIntervalSince1970: t)))
        }
        updateWing(exited)
        #expect(wing.activeWing?.sessionId == parent.id)
        NotchLiveWingMachine.reduce(&wing, event: .dismissed(sessionId: parent.id))
        updateWing(exited)
        #expect(wing.activeWing == nil)
        updateWing(scan([next]))
        #expect(wing.activeWing?.sessionId == parent.id)
        updateWing(scan([job(.done, 2)]))
        #expect(wing.activeWing == nil)
        #expect(scan([first], after: 120).first?.needsAttention == true)
        #expect(scan([first], after: 120.01) == [parent])
        #expect(scan([first, job(.starting, 2)], drain: true).first?.needsAttention == false)
        for state in [DelegationState.done, .cancelled, .humanTakeover] {
            #expect(scan([first, job(state)]) == [parent])
            #expect(scan([job(state), first]) == [parent])
        }
    }

    @Test("End-to-end manifest JSON -> reconcileDelegations -> takeoverCommandForCopy propagates harness allowlist & native fallback")
    func endToEndHarnessPropagationAndPidFallbackTakeover() throws {
        let now = Self.baseEpoch
        let parent = Self.makeSession(pid: 1001, id: "agy-e2e", status: .busy, source: .antigravity, updatedAtSec: now)
        let startedISO = Self.iso(now - 10)
        let lastISO = Self.iso(now - 2)

        func reconcileFromJSON(harnessFragment: String, childThreadId: String? = "0199a001-e2e-7000-8000-000000000001", extraSessions: [SessionInfo] = []) throws -> (parent: SessionInfo, child: SessionInfo) {
            let tidFragment = childThreadId.map { "\"childThreadId\":\"\($0)\"," } ?? ""
            let json = """
            {
              "schemaVersion": 1,
              "jobId": "job-e2e-1",
              \(harnessFragment)
              "parentConversationId": "agy-e2e",
              "childSource": "codex",
              \(tidFragment)
              "childPid": 4001,
              "round": 1,
              "state": "running",
              "startedAt": "\(startedISO)",
              "lastEventAt": "\(lastISO)"
            }
            """
            let manifest = try #require(SessionLogic.parseDelegationManifestJSON(Data(json.utf8)))
            let rows = SessionLogic.reconcileDelegations(
                sessions: [parent] + extraSessions,
                manifests: [manifest],
                alivePids: [1001, 4001],
                includeOrphanCodex: true,
                now: now
            )
            let p = try #require(rows.first { $0.sessionId == "agy-e2e" })
            let c = try #require(rows.first { $0.delegationJobId == "job-e2e-1" })
            return (p, c)
        }

        // 1. agy2codex harness
        let a2c = try reconcileFromJSON(harnessFragment: #""harness":"agy2codex","#)
        #expect(a2c.parent.takeoverCommandForCopy == "agy2codex takeover job-e2e-1 && codex resume --all --include-non-interactive 0199a001-e2e-7000-8000-000000000001")
        #expect(a2c.child.takeoverCommandForCopy == a2c.parent.takeoverCommandForCopy)
        #expect(a2c.parent.delegatedChildSummary?.primaryHarness == "agy2codex")

        // 2. delegate-codex legacy harness
        let dc = try reconcileFromJSON(harnessFragment: #""harness":"delegate-codex","#)
        #expect(dc.parent.takeoverCommandForCopy == "delegate-codex takeover job-e2e-1 && codex resume --all --include-non-interactive 0199a001-e2e-7000-8000-000000000001")
        #expect(dc.child.takeoverCommandForCopy == dc.parent.takeoverCommandForCopy)
        #expect(dc.parent.delegatedChildSummary?.primaryHarness == "delegate-codex")

        // 3. Omitted, custom third-party, and malicious harnesses -> universal native codex resume
        for frag in ["", #""harness":"custom-third-party","#, #""harness":"sh","#, #""harness":"rm","#, #""harness":"agy2codex; id","#, #""harness":"../evil","#] {
            let res = try reconcileFromJSON(harnessFragment: frag)
            #expect(res.parent.takeoverCommandForCopy == "codex resume --all --include-non-interactive 0199a001-e2e-7000-8000-000000000001")
            #expect(res.child.takeoverCommandForCopy == "codex resume --all --include-non-interactive 0199a001-e2e-7000-8000-000000000001")
        }

        // 4. PID-only fallback (no childThreadId in manifest) matched to a live Codex session uses matched sessionId
        let liveCodex = Self.makeSession(pid: 4001, id: "tid-live-matched", status: .busy, source: .codex, updatedAtSec: now - 8)
        let pidOpen = try reconcileFromJSON(harnessFragment: "", childThreadId: nil, extraSessions: [liveCodex])
        #expect(pidOpen.child.sessionId == "tid-live-matched")
        #expect(pidOpen.parent.takeoverCommandForCopy == "codex resume --all --include-non-interactive tid-live-matched")
        #expect(pidOpen.child.takeoverCommandForCopy == "codex resume --all --include-non-interactive tid-live-matched")

        let pidA2c = try reconcileFromJSON(harnessFragment: #""harness":"agy2codex","#, childThreadId: nil, extraSessions: [liveCodex])
        #expect(pidA2c.parent.takeoverCommandForCopy == "agy2codex takeover job-e2e-1 && codex resume --all --include-non-interactive tid-live-matched")
    }

    // MARK: - Stage 2: Multi-Child Detailed Reconciliation, Source-Qualified Identity, Re-Verification, Targeted Replay & Notch Priority

    @Test("Stage 2 P0: 4 simultaneous children (running + exited need_parent_input + error + stalled) under 1 confirming parent preserve parent state, stable order, and zero phantom nodes")
    func stage2FourSimultaneousChildrenUnderConfirmingParent() throws {
        let now = Self.baseEpoch
        let parent = SessionInfo(
            pid: 1001,
            sessionId: "agy-parent-confirm",
            cwd: "/Users/dev/repo",
            status: .waiting,
            waitingFor: "tool confirmation",
            startedAt: (now - 600) * 1000,
            updatedAt: (now - 1) * 1000,
            statusUpdatedAt: (now - 1) * 1000,
            entrypoint: "cli",
            surface: "antigravity-cli",
            waitingToolName: "run_command",
            source: .antigravity,
            liveActivity: "Run swift test"
        )
        let runningLive = Self.makeSession(pid: 3001, id: "tid-run-A", status: .busy, source: .codex, updatedAtSec: now - 3, liveActivity: "Edit Views_Session.swift")
        let stalledLive = Self.makeSession(pid: 3004, id: "tid-stall-D", status: .busy, source: .codex, updatedAtSec: now - 210, liveActivity: "Run long build")

        let mA = Self.makeManifest(jobId: "job-A", parentId: parent.sessionId, childThreadId: "tid-run-A", childPid: 3001, supervisorPid: 3000, round: 1, state: .running, title: "Child A running", lastTool: "edit:Views_Session.swift", startedAtSec: now - 50, lastEventAtSec: now - 3, harness: "agy2codex")
        let mB = Self.makeManifest(jobId: "job-B", parentId: parent.sessionId, childThreadId: "tid-input-B", childPid: 3002, supervisorPid: nil, round: 2, state: .needParentInput, title: "Child B exited input", startedAtSec: now - 80, lastEventAtSec: now - 15, endedAtSec: now - 15, harness: "agy2codex")
        let mC = Self.makeManifest(jobId: "job-C", parentId: parent.sessionId, childThreadId: "tid-err-C", childPid: 3003, supervisorPid: nil, round: 1, state: .failed, title: "Child C failed", startedAtSec: now - 90, lastEventAtSec: now - 20, endedAtSec: now - 20, errorSummary: "Token limit exceeded in /Users/dev/secret", harness: "agy2codex")
        let mD = Self.makeManifest(jobId: "job-D", parentId: parent.sessionId, childThreadId: "tid-stall-D", childPid: 3004, supervisorPid: 3005, round: 1, state: .running, title: "Child D stalled", lastTool: "cmd:swift build", startedAtSec: now - 300, lastEventAtSec: now - 190, harness: "agy2codex")

        let res = SessionLogic.reconcileDelegationsDetailed(
            sessions: [parent, runningLive, stalledLive],
            manifests: [mA, mB, mC, mD],
            alivePids: [1001, 3001, 3004],
            authorizedOrphanSources: [],
            now: now
        )

        // 1. Exactly 1 top-level root
        let top = SessionLogic.topLevelSessions(res.sessions)
        #expect(top.count == 1)
        #expect(top[0].sessionKey == parent.sessionKey)

        // 2. Exited need_parent_input child B MUST NOT create a phantom live SessionInfo node!
        #expect(!res.sessions.contains(where: { $0.delegationJobId == "job-B" }))

        // 3. Original parent state is preserved untouched (never clobbered by child summaries!)
        let orig = try #require(res.originalParentStates[parent.sessionKey])
        #expect(orig.status == .waiting)
        #expect(orig.waitReason == .needsConfirmation)
        #expect(orig.waitingToolName == "run_command")
        #expect(orig.liveActivity == "Run swift test")
        #expect(res.originalParentWaitReasons[parent.sessionKey] == .needsConfirmation)
        #expect(res.originalParentActivities[parent.sessionKey] == "Run swift test")

        // 4. All 4 children appear in delegationsByParent sorted strictly by urgency (error > stalled > waiting > none)
        let kids = try #require(res.delegationsByParent[parent.sessionKey])
        #expect(kids.map(\.key.jobId) == ["job-C", "job-D", "job-B", "job-A"])
        #expect(kids.map(\.urgency) == [.error, .stalled, .waiting, .none])
        #expect(kids.map(\.kind) == [.faultRecord, .matchedLive, .needParentInput, .matchedLive])

        // Verify exited B has childSessionKey == nil and primary capability == .jumpParent
        let itemB = kids[2]
        #expect(itemB.childSessionKey == nil)
        #expect(itemB.actionCapability == .jumpParent)
        // Verify C, D, A have distinct takeover commands and C's errorSummary is redacted (no raw /Users/dev/)
        #expect(kids[0].actionCapability == .copyTakeover(command: "agy2codex takeover job-C && codex resume --all --include-non-interactive tid-err-C"))
        #expect(kids[1].actionCapability == .copyTakeover(command: "agy2codex takeover job-D && codex resume --all --include-non-interactive tid-stall-D"))
        #expect(kids[3].actionCapability == .copyTakeover(command: "agy2codex takeover job-A && codex resume --all --include-non-interactive tid-run-A"))
        #expect(!(kids[0].errorSummary?.contains("/Users/dev/") ?? false))

        // 5. Stable ordering within same urgency group: heartbeats updating lastEventAt NEVER shuffle rows!
        let mA2 = Self.makeManifest(jobId: "job-A2", parentId: parent.sessionId, childThreadId: "tid-run-A2", childPid: 3010, supervisorPid: nil, round: 1, state: .running, startedAtSec: now - 40, lastEventAtSec: now - 1, harness: "agy2codex")
        let mA1EarlierStartOlderBeat = Self.makeManifest(jobId: "job-A", parentId: parent.sessionId, childThreadId: "tid-run-A", childPid: 3001, supervisorPid: 3000, round: 1, state: .running, startedAtSec: now - 50, lastEventAtSec: now - 25, harness: "agy2codex")
        let mA1EarlierStartNewerBeat = Self.makeManifest(jobId: "job-A", parentId: parent.sessionId, childThreadId: "tid-run-A", childPid: 3001, supervisorPid: 3000, round: 1, state: .running, startedAtSec: now - 50, lastEventAtSec: now - 0.5, harness: "agy2codex")
        let resBeat1 = SessionLogic.reconcileDelegationsDetailed(sessions: [parent], manifests: [mA2, mA1EarlierStartOlderBeat], alivePids: [1001, 3001, 3010], authorizedOrphanSources: [], now: now)
        let resBeat2 = SessionLogic.reconcileDelegationsDetailed(sessions: [parent], manifests: [mA2, mA1EarlierStartNewerBeat], alivePids: [1001, 3001, 3010], authorizedOrphanSources: [], now: now)
        #expect(resBeat1.delegationsByParent[parent.sessionKey]?.map(\.key.jobId) == ["job-A", "job-A2"])
        #expect(resBeat2.delegationsByParent[parent.sessionKey]?.map(\.key.jobId) == ["job-A", "job-A2"])

        // 6. LiveProjection promotes root ONCE to 04.2 (removed from workspaceSections) and shows all 4 children
        let proj = LiveProjection.build(resolution: res, labels: ["/Users/dev/repo": "repo"], doneUnseenKeys: [], filter: .all)
        #expect(proj.attentionGroups.count == 1)
        #expect(proj.workspaceSections.isEmpty)
        #expect(proj.attentionGroups[0].visibleChildren.count == 4)
        #expect(proj.hasAnyDelegation)
    }

    @Test("Stage 2 P0: R2 arrival, state change, thread change, or disabled orphan invalidates R1 live action re-verification cleanly")
    func stage2LiveReverificationOnRoundRollover() throws {
        let now = Self.baseEpoch
        let parent = Self.makeSession(id: "agy-parent-1", status: .busy, updatedAtSec: now)
        let r1Manifest = Self.makeManifest(jobId: "job-roll", parentId: parent.sessionId, childThreadId: "tid-1", childPid: 4100, round: 1, state: .running, startedAtSec: now - 30, lastEventAtSec: now - 2, harness: "agy2codex")
        let res1 = SessionLogic.reconcileDelegationsDetailed(sessions: [parent], manifests: [r1Manifest], alivePids: [1001, 4100], authorizedOrphanSources: [], now: now)
        let r1Item = try #require(res1.delegationsByParent[parent.sessionKey]?.first)

        // While R1 is still current -> verified!
        let okCopy = SessionLogic.verifyDelegationCopyAction(expected: r1Item, action: .takeover, currentResolution: res1, enabledSources: [.antigravity])
        #expect(okCopy == .verifiedCopy(command: "agy2codex takeover job-roll && codex resume --all --include-non-interactive tid-1"))
        let okReplay = SessionLogic.verifyDelegationReplayTarget(expected: r1Item, currentResolution: res1, enabledSources: [.antigravity])
        if case .verifiedOpenReplay(let target, _) = okReplay {
            #expect(target.primaryMissionId == "agy-root-1")
            #expect(target.fallbackMissionId == "agy-parent-1")
            #expect(target.standaloneChildMissionId == nil) // codex disabled -> no standalone child
        } else {
            Issue.record("Expected verifiedOpenReplay for current R1 item")
        }

        // Now R2 arrives while R1 UI is still open -> R1 copy, jumpParent & replay MUST return .stale("taskUpdated")!
        let r2Manifest = Self.makeManifest(jobId: "job-roll", parentId: parent.sessionId, childThreadId: "tid-1", childPid: 4101, round: 2, state: .running, startedAtSec: now - 30, lastEventAtSec: now, harness: "agy2codex")
        let res2 = SessionLogic.reconcileDelegationsDetailed(sessions: [parent], manifests: [r2Manifest], alivePids: [1001, 4101], authorizedOrphanSources: [], now: now + 1)
        #expect(SessionLogic.verifyDelegationCopyAction(expected: r1Item, action: .takeover, currentResolution: res2, enabledSources: [.antigravity]) == .stale(reason: "taskUpdated"))
        #expect(SessionLogic.verifyDelegationJumpParent(expected: r1Item, currentResolution: res2) == .stale(reason: "taskUpdated"))
        #expect(SessionLogic.verifyDelegationReplayTarget(expected: r1Item, currentResolution: res2, enabledSources: [.antigravity]) == .stale(reason: "taskUpdated"))

        // Orphan item becomes stale when its childSource is disabled
        let orphanM = Self.makeManifest(jobId: "job-orph", parentId: nil, rootId: nil, childSource: .codex, childThreadId: "tid-o", childPid: 4102, round: 1, state: .running, startedAtSec: now - 10, lastEventAtSec: now - 1, harness: "agy2codex")
        let resOrph = SessionLogic.reconcileDelegationsDetailed(sessions: [], manifests: [orphanM], alivePids: [4102], authorizedOrphanSources: [.codex], now: now)
        let orphItem = try #require(resOrph.orphanDelegations.first)
        #expect(SessionLogic.verifyDelegationCopyAction(expected: orphItem, action: .takeover, currentResolution: resOrph, enabledSources: [.antigravity]) == .stale(reason: "taskUpdated"))
        #expect(SessionLogic.verifyDelegationCopyAction(expected: orphItem, action: .takeover, currentResolution: resOrph, enabledSources: [.antigravity, .codex]) == .verifiedCopy(command: "agy2codex takeover job-orph && codex resume --all --include-non-interactive tid-o"))
    }

    @Test("Stage 2 P0: Source-qualified SessionKey preserves same-ID cross-source sessions, handles colon tokens, and rejects self-reference & cycles")
    func stage2SameIdCrossSourceAndCycleRejection() throws {
        let now = Self.baseEpoch
        let sharedId = "sess:alpha:01"
        let agy = Self.makeSession(pid: 1001, id: sharedId, cwd: "/repo/a", status: .busy, source: .antigravity, updatedAtSec: now)
        let cdx = Self.makeSession(pid: 2001, id: sharedId, cwd: "/repo/a", status: .busy, source: .codex, updatedAtSec: now - 2)
        let cc = Self.makeSession(pid: 3001, id: sharedId, cwd: "/repo/a", status: .idle, source: .claudeCode, updatedAtSec: now - 4)

        // 1. SessionKey never splits colons and dedupBySessionKey preserves all 3 sources
        #expect(agy.sessionKey.rawId == sharedId)
        #expect(cdx.sessionKey.rawId == sharedId)
        #expect(SessionLogic.dedupBySessionKey([agy, cdx, cc]).count == 3)
        #expect(SessionLogic.dedupBySessionId([agy, cdx, cc]).count == 3)

        // 2. Cross-source delegation with identical rawId (AGY "sess:alpha:01" -> Codex "sess:alpha:01") folds cleanly!
        let crossM = Self.makeManifest(jobId: "job-cross", parentId: sharedId, rootId: sharedId, childSource: .codex, childThreadId: sharedId, childPid: 2001, round: 1, state: .running, startedAtSec: now - 10, lastEventAtSec: now - 1)
        let crossRes = SessionLogic.reconcileDelegationsDetailed(sessions: [agy, cdx, cc], manifests: [crossM], alivePids: [1001, 2001, 3001], authorizedOrphanSources: [.codex, .claudeCode], now: now)
        let top = SessionLogic.topLevelSessions(crossRes.sessions)
        #expect(Set(top.map(\.sessionKey)) == Set([agy.sessionKey, cc.sessionKey]))
        #expect(crossRes.delegationsByParent[agy.sessionKey]?.count == 1)
        #expect(crossRes.delegationsByParent[cdx.sessionKey] == nil)

        // 3. Radar layout keeps all 3 distinct nodes by SessionKey and connects Codex child -> AGY parent
        let radar = InstrumentMath.buildSessionRadarLayout(sessions: crossRes.sessions, labels: [:])
        #expect(radar.nodes.count == 3)
        let cdxNode = try #require(radar.nodes.first(where: { $0.sessionKey == cdx.sessionKey }))
        let agyNode = try #require(radar.nodes.first(where: { $0.sessionKey == agy.sessionKey }))
        #expect(cdxNode.parentSessionKey == agy.sessionKey)
        #expect(cdxNode.parentNodePos == agyNode.pos)
        #expect(agyNode.parentNodePos == nil)

        // 4. Same-source self-reference (AGY "x" -> AGY "x") is rejected!
        let selfRef = Self.makeSession(pid: 1002, id: "self-x", status: .busy, source: .antigravity, parentSessionId: "self-x", delegationJobId: "job-self")
        #expect(selfRef.parentSessionKey == nil)
        #expect(!selfRef.isDelegatedChild)
        let selfManifest = Self.makeManifest(jobId: "job-self", parentId: "self-x", rootId: "self-x", childSource: .antigravity, childThreadId: "self-x", childPid: 1002, state: .running, startedAtSec: now - 5, lastEventAtSec: now - 1)
        let selfRes = SessionLogic.reconcileDelegationsDetailed(sessions: [Self.makeSession(pid: 1002, id: "self-x", source: .antigravity)], manifests: [selfManifest], alivePids: [1002], authorizedOrphanSources: [], now: now)
        #expect(selfRes.delegationsByParent.isEmpty)

        // 5. Cycle detection & DoneUnseenKeyedState ambiguity guard
        let kA = SessionKey(source: .antigravity, rawId: "A")
        let kB = SessionKey(source: .antigravity, rawId: "B")
        #expect(SessionLogic.hasParentCycle(startingAt: kA, parentByKey: [kA: kB, kB: kA]))
        #expect(!SessionLogic.hasParentCycle(startingAt: kA, parentByKey: [kA: kB]))

        var doneState = DoneUnseenKeyedState()
        doneState.step(sessions: [agy, cdx], now: now)
        let agyIdle = Self.makeSession(pid: 1001, id: sharedId, status: .idle, source: .antigravity, updatedAtSec: now + 5)
        let cdxIdle = Self.makeSession(pid: 2001, id: sharedId, status: .idle, source: .codex, updatedAtSec: now + 5)
        doneState.step(sessions: [agyIdle, cdxIdle], now: now + 5)
        #expect(doneState.keys == Set([agy.sessionKey, cdx.sessionKey]))
        // Legacy raw-ID markSeen refuses ambiguous match across two sources!
        #expect(doneState.markSeenLegacy(sharedId) == false)
        #expect(doneState.keys.count == 2)
        // Typed SessionKey markSeen clears ONLY the targeted source!
        #expect(doneState.markSeen(agy.sessionKey) == true)
        #expect(doneState.keys == Set([cdx.sessionKey]))
        #expect(doneState.markSeenLegacy(sharedId) == true)
        #expect(doneState.keys.isEmpty)
    }

    @Test("Stage 2 P0: Exact time boundaries (-5s, 10s, 30s, 120s, 180s), draining exclusion, strict agy2codex jobId <=128 & no colon, and explicit unknown vs default source")
    func stage2BoundariesCapabilitiesAndSourceValidation() throws {
        let t = Self.baseEpoch
        let parent = Self.makeSession(id: "agy-b", status: .idle, updatedAtSec: t)

        // 1. Startup grace 10s & -5s future skew (lastEventAt preferred over startedAt)
        let startAt10 = Self.makeManifest(jobId: "j-start", parentId: "agy-b", childPid: nil, supervisorPid: nil, state: .starting, startedAtSec: t - 50, lastEventAtSec: t - 10.0)
        let startPast10 = Self.makeManifest(jobId: "j-start", parentId: "agy-b", childPid: nil, supervisorPid: nil, state: .starting, startedAtSec: t - 50, lastEventAtSec: t - 10.01)
        let startAtNeg5 = Self.makeManifest(jobId: "j-start", parentId: "agy-b", childPid: nil, supervisorPid: nil, state: .starting, startedAtSec: t - 50, lastEventAtSec: t + 5.0)
        let startPastNeg5 = Self.makeManifest(jobId: "j-start", parentId: "agy-b", childPid: nil, supervisorPid: nil, state: .starting, startedAtSec: t - 50, lastEventAtSec: t + 5.01)
        #expect(SessionLogic.isManifestLiveActive(startAt10, alivePids: [], now: t))
        #expect(!SessionLogic.isManifestLiveActive(startPast10, alivePids: [], now: t))
        #expect(SessionLogic.isManifestLiveActive(startAtNeg5, alivePids: [], now: t))
        #expect(!SessionLogic.isManifestLiveActive(startPastNeg5, alivePids: [], now: t))

        // 2. Stall strictly > 180s
        #expect(!SessionLogic.isDelegatedProcessStalled(lastHeartbeatAt: t - 180.0, now: t))
        #expect(SessionLogic.isDelegatedProcessStalled(lastHeartbeatAt: t - 180.01, now: t))

        // 3. Attention window 120s inclusive & -5s future skew
        let inputAt120 = Self.makeManifest(jobId: "j-in", parentId: "agy-b", childPid: nil, state: .needParentInput, startedAtSec: t - 150, endedAtSec: t - 120.0)
        let inputPast120 = Self.makeManifest(jobId: "j-in", parentId: "agy-b", childPid: nil, state: .needParentInput, startedAtSec: t - 150, endedAtSec: t - 120.01)
        let inputPastNeg5 = Self.makeManifest(jobId: "j-in", parentId: "agy-b", childPid: nil, state: .needParentInput, startedAtSec: t - 150, endedAtSec: t + 5.01)
        #expect(SessionLogic.reconcileDelegationsDetailed(sessions: [parent], manifests: [inputAt120], alivePids: [], authorizedOrphanSources: [], now: t).delegationsByParent[parent.sessionKey]?.count == 1)
        #expect(SessionLogic.reconcileDelegationsDetailed(sessions: [parent], manifests: [inputPast120], alivePids: [], authorizedOrphanSources: [], now: t).delegationsByParent.isEmpty)
        #expect(SessionLogic.reconcileDelegationsDetailed(sessions: [parent], manifests: [inputPastNeg5], alivePids: [], authorizedOrphanSources: [], now: t).delegationsByParent.isEmpty)

        // 4. Non-busy parent >30s fault suppression NEVER applies to need_parent_input
        let parentUpdatedAfter = Self.makeSession(id: "agy-b", status: .idle, updatedAtSec: t - 10)
        let faultAt30 = Self.makeManifest(jobId: "j-f30", parentId: "agy-b", childPid: nil, state: .failed, endedAtSec: t - 40.0)
        let faultPast30 = Self.makeManifest(jobId: "j-f31", parentId: "agy-b", childPid: nil, state: .failed, endedAtSec: t - 40.01)
        let inputPast30 = Self.makeManifest(jobId: "j-in45", parentId: "agy-b", childPid: nil, state: .needParentInput, endedAtSec: t - 55.0)
        #expect(SessionLogic.reconcileDelegationsDetailed(sessions: [parentUpdatedAfter], manifests: [faultAt30], alivePids: [], authorizedOrphanSources: [], now: t).delegationsByParent[parent.sessionKey]?.count == 1)
        #expect(SessionLogic.reconcileDelegationsDetailed(sessions: [parentUpdatedAfter], manifests: [faultPast30], alivePids: [], authorizedOrphanSources: [], now: t).delegationsByParent.isEmpty)
        #expect(SessionLogic.reconcileDelegationsDetailed(sessions: [parentUpdatedAfter], manifests: [inputPast30], alivePids: [], authorizedOrphanSources: [], now: t).delegationsByParent[parent.sessionKey]?.count == 1)

        // 5. Draining teardown (done/cancelled within 30.0s inclusive) stays folded, excluded from actionable delegations & radar interactive set!
        let drainingChild = Self.makeSession(pid: 5001, id: "tid-drain", status: .idle, source: .codex, updatedAtSec: t - 2)
        let doneAt30 = Self.makeManifest(jobId: "j-drain", parentId: "agy-b", childThreadId: "tid-drain", childPid: 5001, state: .done, endedAtSec: t - 30.0)
        let donePast30 = Self.makeManifest(jobId: "j-drain", parentId: "agy-b", childThreadId: "tid-drain", childPid: 5001, state: .done, endedAtSec: t - 30.01)
        let drainRes = SessionLogic.reconcileDelegationsDetailed(sessions: [parent, drainingChild], manifests: [doneAt30], alivePids: [5001], authorizedOrphanSources: [.codex], now: t)
        #expect(drainRes.drainingChildKeys.contains(drainingChild.sessionKey))
        #expect(drainRes.delegationsByParent.isEmpty)
        #expect(SessionLogic.topLevelSessions(drainRes.sessions).map(\.sessionKey) == [parent.sessionKey])
        let drainProj = LiveProjection.build(resolution: drainRes, labels: [:], doneUnseenKeys: [], filter: .all)
        #expect(!drainProj.hasAnyDelegation)
        #expect(!drainProj.radarInteractiveKeys.contains(drainingChild.sessionKey))
        // Past 30.01s -> no longer folded
        let expiredDrain = SessionLogic.reconcileDelegationsDetailed(sessions: [parent, drainingChild], manifests: [donePast30], alivePids: [5001], authorizedOrphanSources: [.codex], now: t)
        #expect(expiredDrain.drainingChildKeys.isEmpty)
        #expect(SessionLogic.topLevelSessions(expiredDrain.sessions).count == 2)

        // 6. Strict agy2codex jobId <= 128 bytes & no `:` + capability matrix
        let ok128 = String(repeating: "a", count: 128)
        let bad129 = String(repeating: "a", count: 129)
        #expect(SessionLogic.isSafeAgy2CodexJobId(ok128))
        #expect(!SessionLogic.isSafeAgy2CodexJobId(bad129))
        #expect(!SessionLogic.isSafeAgy2CodexJobId("job:colon"))
        #expect(SessionLogic.isSafeShellToken("job:colon"))

        let cap128 = SessionLogic.resolveDelegationActionCapability(jobId: ok128, explicitThreadId: "tid-1", harness: "agy2codex", childSource: .codex, state: .running, hasLiveParent: true)
        #expect(cap128.primary == .copyTakeover(command: "agy2codex takeover \(ok128) && codex resume --all --include-non-interactive tid-1"))
        let cap129 = SessionLogic.resolveDelegationActionCapability(jobId: bad129, explicitThreadId: "tid-1", harness: "agy2codex", childSource: .codex, state: .running, hasLiveParent: true)
        #expect(cap129.primary == .none)
        let capColonA2C = SessionLogic.resolveDelegationActionCapability(jobId: "job:colon", explicitThreadId: "tid-1", harness: "agy2codex", childSource: .codex, state: .running, hasLiveParent: true)
        #expect(capColonA2C.primary == .none)
        // Third-party/omitted harness accepts generic shell token with colon and emits native codex resume
        let capColonNative = SessionLogic.resolveDelegationActionCapability(jobId: "job:colon", explicitThreadId: "tid-1", harness: nil, childSource: .codex, state: .running, hasLiveParent: true)
        #expect(capColonNative.primary == .copyResume(command: "codex resume --all --include-non-interactive tid-1"))
        // Starting without thread -> .awaitingThread (NEVER disguised as resume!), secondary handoffOnlyCommand preserved
        let capStarting = SessionLogic.resolveDelegationActionCapability(jobId: "job-1", explicitThreadId: nil, harness: "agy2codex", childSource: .codex, state: .starting, hasLiveParent: true)
        #expect(capStarting.primary == .awaitingThread)
        #expect(capStarting.handoffOnlyCommand == "agy2codex takeover job-1")
        // Running without thread -> .copyHandoffOnly
        let capRunningNoTid = SessionLogic.resolveDelegationActionCapability(jobId: "job-1", explicitThreadId: nil, harness: "agy2codex", childSource: .codex, state: .running, hasLiveParent: true)
        #expect(capRunningNoTid.primary == .copyHandoffOnly(command: "agy2codex takeover job-1"))
        // Invalid explicit thread NEVER falls back to manifestTakeoverCommand; synthetic temp ID rejected
        let capBadExplicit = SessionLogic.resolveDelegationActionCapability(jobId: "job-1", explicitThreadId: "tid;evil", manifestTakeoverCommand: "codex resume --all --include-non-interactive tid-safe", harness: "agy2codex", childSource: .codex, state: .running, hasLiveParent: true)
        #expect(capBadExplicit.primary == .none)
        let capSynthTid = SessionLogic.resolveDelegationActionCapability(jobId: "job-1", explicitThreadId: "codex-job-job-1", manifestTakeoverCommand: "codex resume --all --include-non-interactive tid-safe", harness: "agy2codex", childSource: .codex, state: .running, hasLiveParent: true)
        #expect(capSynthTid.primary == .none)

        // 7. Explicit unknown/blank source vs omitted/null default source & per-source orphan authorization + parentSource validation
        #expect(SessionLogic.parseManifestSource(nil, default: .codex) == .defaulted(.codex))
        #expect(SessionLogic.parseManifestSource("  ", default: .codex) == .unknown(""))
        #expect(SessionLogic.parseManifestSource("cdx", default: .codex) == .known(.codex))
        #expect(SessionLogic.parseManifestSource("claude-code", default: .codex) == .known(.claudeCode))
        #expect(SessionLogic.parseManifestSource("aider", default: .codex) == .unknown("aider"))

        let omittedJSON = #"{"schemaVersion":1,"jobId":"j-omitted","state":"running"}"#
        #expect(SessionLogic.parseDelegationManifestJSON(Data(omittedJSON.utf8))?.childSource == .codex)
        let unknownChildJSON = #"{"schemaVersion":1,"jobId":"j-unk","childSource":"aider","childThreadId":"tid-1","state":"running"}"#
        #expect(SessionLogic.parseDelegationManifestJSON(Data(unknownChildJSON.utf8)) == nil)
        let unknownParentJSON = #"{"schemaVersion":1,"jobId":"j-unkp","parentSource":"cursor","childSource":"codex","state":"running"}"#
        #expect(SessionLogic.parseDelegationManifestJSON(Data(unknownParentJSON.utf8)) == nil)

        // Per-childSource orphan auth: Claude orphan requires .claudeCode (NOT .codex), and non-AGY parentSource never attaches to AGY parent
        let claudeOrphan = Self.makeManifest(jobId: "j-cc-orph", parentId: nil, rootId: nil, childSource: .claudeCode, childThreadId: "cc-1", childPid: 6001, state: .running, startedAtSec: t - 5, lastEventAtSec: t - 1)
        #expect(SessionLogic.reconcileDelegationsDetailed(sessions: [], manifests: [claudeOrphan], alivePids: [6001], authorizedOrphanSources: [.codex], now: t).orphanDelegations.isEmpty)
        #expect(SessionLogic.reconcileDelegationsDetailed(sessions: [], manifests: [claudeOrphan], alivePids: [6001], authorizedOrphanSources: [.claudeCode], now: t).orphanDelegations.count == 1)

        let wrongParentSrc = DelegationManifestRecord(jobId: "j-psrc", parentConversationId: "agy-b", parentSource: .codex, childSource: .codex, childThreadId: "tid-p", childPid: 6002, round: 1, state: .running, lastEventAt: Date(timeIntervalSince1970: t - 1), startedAt: Date(timeIntervalSince1970: t - 5))
        #expect(SessionLogic.reconcileDelegationsDetailed(sessions: [parent], manifests: [wrongParentSrc], alivePids: [6002], authorizedOrphanSources: [], now: t).delegationsByParent.isEmpty)
    }

    @Test("Stage 2 P0: Targeted Replay jump locates exact jobId/round dispatch beam on shared thread, falls back root->parent, and never silently jumps to mission #0")
    func stage2TargetedReplayBeamSeekAndFallback() throws {
        let t = Self.baseEpoch
        let meta = ReplayMissionMeta(conversationId: "agy-root", title: "Root Mission", workspaceLabel: "repo")
        let parentBase = ReplayLogic.buildTimeline(meta: meta, rootSteps: [
            ReplayRawStep(stepIndex: 0, timestamp: t, type: "USER_INPUT", status: "DONE"),
            ReplayRawStep(stepIndex: 1, timestamp: t + 100, type: "PLANNER_RESPONSE", status: "DONE", outputTokens: 100),
        ], children: [], boardEvents: [])
        let job1 = Self.makeManifest(jobId: "job-1", parentId: "agy-root", rootId: "agy-root", childThreadId: "shared-tid", round: 1, state: .done, startedAtSec: t + 10, endedAtSec: t + 30)
        let job2 = Self.makeManifest(jobId: "job-2", parentId: "agy-root", rootId: "agy-root", childThreadId: "shared-tid", round: 2, state: .done, startedAtSec: t + 45, endedAtSec: t + 75)
        let tl = ReplayLogic.mergeDelegatedTracks(
            into: parentBase,
            parentOriginTimestamp: t,
            parentRawTimestamps: [t, t + 100],
            delegatedTracks: [
                ReplayDelegatedTrackInput(manifest: job1, parentTrackId: "agy-root"),
                ReplayDelegatedTrackInput(manifest: job2, parentTrackId: "agy-root", roundDispatchTimestamp: t + 45),
            ]
        )

        // 1. Targeted jump to job-2 R2 resolves exact dispatch beam at t+45 (NOT job-1 at t+10!)
        let target2 = ReplayDelegationTarget(
            delegationKey: DelegationKey(childSource: .codex, jobId: "job-2", round: 2),
            primaryMissionId: "agy-root",
            fallbackMissionId: "agy-worker"
        )
        let focus2 = try #require(ReplayLogic.resolveDelegationFocus(in: tl, target: target2))
        #expect(focus2.beamId == "deleg-dispatch-job-2")
        #expect(focus2.trackId == "cdx:shared-tid")
        #expect(abs(focus2.timestampSec - 45.0) < 0.01)

        // 2. Round mismatch (asking for job-2 R1 when v1 timeline already moved to R2) -> returns nil & surfaces replayTargetUnavailable!
        let target2OldRound = ReplayDelegationTarget(
            delegationKey: DelegationKey(childSource: .codex, jobId: "job-2", round: 1),
            primaryMissionId: "agy-root"
        )
        #expect(ReplayLogic.resolveDelegationFocus(in: tl, target: target2OldRound) == nil)

        var store = ReplayStoreState()
        let unrelatedMission = ReplayMissionSummary(id: "unrelated-0", title: "Other", workspaceLabel: "other", topology: .solo, startedAt: t, lastActiveAt: t, durationSec: 10, trackCount: 1, stepCount: 1, isLive: false)
        let effOpen = ReplayStoreMachine.reduce(&store, event: .openForDelegation(target: target2OldRound, force: true, now: Date(timeIntervalSince1970: t)))
        let tlGen = store.timelineGeneration
        let idxGen = store.indexGeneration
        #expect(effOpen.contains(.loadTimeline(missionId: "agy-root", generation: tlGen)))

        // Index arrives with unrelated mission #0 -> strictPreferredMission MUST NOT redirect to unrelated-0!
        let effIdx = ReplayStoreMachine.reduce(&store, event: .indexLoaded(generation: idxGen, missions: [unrelatedMission], now: Date(timeIntervalSince1970: t + 1)))
        #expect(effIdx.isEmpty)
        #expect(store.selectedMissionId == "agy-root")

        // Timeline loads without R1 -> targetNotice == .targetUnavailable ("replayTargetUnavailable")!
        _ = ReplayStoreMachine.reduce(&store, event: .timelineLoaded(generation: tlGen, missionId: "agy-root", timeline: tl))
        #expect(store.resolvedDelegationFocus == nil)
        #expect(store.targetNotice == .targetUnavailable(delegationKey: target2OldRound.delegationKey))
        #expect(store.targetNotice?.localizationKey == "replayTargetUnavailable")

        // 3. Root missing -> automatically falls back to verified parent mission, and resolves beam there!
        var fbStore = ReplayStoreState()
        let parentMeta = ReplayMissionMeta(conversationId: "agy-worker", title: "Worker", workspaceLabel: "repo")
        let workerBase = ReplayLogic.buildTimeline(meta: parentMeta, rootSteps: [ReplayRawStep(stepIndex: 0, timestamp: t, type: "USER_INPUT", status: "DONE"), ReplayRawStep(stepIndex: 1, timestamp: t + 80, type: "PLANNER_RESPONSE", status: "DONE")], children: [], boardEvents: [])
        let workerTL = ReplayLogic.mergeDelegatedTracks(into: workerBase, parentOriginTimestamp: t, parentRawTimestamps: [t, t + 80], delegatedTracks: [ReplayDelegatedTrackInput(manifest: job2, parentTrackId: "agy-worker", roundDispatchTimestamp: t + 45)])
        _ = ReplayStoreMachine.reduce(&fbStore, event: .openForDelegation(target: target2, force: true, now: Date(timeIntervalSince1970: t)))
        let effFallback = ReplayStoreMachine.reduce(&fbStore, event: .timelineLoaded(generation: fbStore.timelineGeneration, missionId: "agy-root", timeline: nil))
        #expect(effFallback == [.loadTimeline(missionId: "agy-worker", generation: fbStore.timelineGeneration)])
        _ = ReplayStoreMachine.reduce(&fbStore, event: .timelineLoaded(generation: fbStore.timelineGeneration, missionId: "agy-worker", timeline: workerTL))
        #expect(fbStore.resolvedDelegationFocus?.beamId == "deleg-dispatch-job-2")
        #expect(fbStore.targetNotice == nil)

        // 4. Both root & parent unavailable -> .rootUnavailable, NEVER silently loads mission #0 (only optional index refresh)!
        var deadStore = ReplayStoreState()
        let deadTarget = ReplayDelegationTarget(delegationKey: target2.delegationKey, primaryMissionId: nil, fallbackMissionId: nil)
        let deadEff = ReplayStoreMachine.reduce(&deadStore, event: .openForDelegation(target: deadTarget, force: true, now: Date(timeIntervalSince1970: t)))
        #expect(!deadEff.contains(where: { if case .loadTimeline = $0 { return true }; return false }))
        #expect(deadStore.selectedMissionId == nil)
        #expect(deadStore.targetNotice == .rootUnavailable(delegationKey: target2.delegationKey))

        // 5. ReplayPlaybackMachine.seekToProgress seeks even when same timeline ID is already loaded
        var pb = ReplayPlaybackState(progress: 0.1, loadedTimelineId: "agy-root", loadedDurationSec: 100)
        _ = ReplayPlaybackMachine.reduce(&pb, event: .seekToProgress(0.45, timelineId: "agy-root", durationSec: 100))
        #expect(abs(pb.progress - 0.45) < 0.001)
    }

    @Test("Stage 2 P0: Notch trigger-source separation, exact urgency priority, delegated wing reveal routing, and 120s bounded acoustic dedup")
    func stage2NotchTriggerSourcePriorityAndBoundedAcousticDedup() throws {
        let t = Self.baseEpoch
        let parentKey = SessionKey(source: .antigravity, rawId: "agy-p")
        let dkErr = DelegationKey(childSource: .codex, jobId: "j-err", round: 1)
        let dkStall = DelegationKey(childSource: .codex, jobId: "j-stall", round: 1)
        let dkInput = DelegationKey(childSource: .claudeCode, jobId: "j-in", round: 1)

        let itemErr = DelegationItem(key: dkErr, parentSessionKey: parentKey, childSource: .codex, round: 1, state: .failed, kind: .faultRecord, urgency: .error)
        let itemStall = DelegationItem(key: dkStall, parentSessionKey: parentKey, childSource: .codex, round: 1, state: .running, kind: .matchedLive, urgency: .stalled)
        let itemInput = DelegationItem(key: dkInput, parentSessionKey: parentKey, childSource: .claudeCode, round: 1, state: .needParentInput, kind: .needParentInput, urgency: .waiting, actionCapability: .jumpParent)

        let confirmParent = SessionInfo(pid: 1, sessionId: "agy-p", cwd: "/repo", status: .waiting, waitingFor: "tool confirmation", waitingToolName: "run_command", source: .antigravity)
        let inputParent = SessionInfo(pid: 1, sessionId: "agy-p", cwd: "/repo", status: .waiting, waitingFor: "input needed", waitingToolName: "ask_question", source: .antigravity)
        let busyParent = SessionInfo(pid: 1, sessionId: "agy-p", cwd: "/repo", status: .busy, source: .antigravity)

        // Priority: parentConfirm > childError > childStalled > parentInput > childInput
        let s1 = NotchWingSessionSnapshot.make(session: confirmParent, originalParent: OriginalParentState(from: confirmParent), delegations: [itemErr, itemStall, itemInput], workspace: "repo", isDoneUnseen: false)
        #expect(s1.reason == .parentConfirm && s1.triggerSource == .antigravity && s1.delegationKey == nil && s1.needsConfirm == true)

        let s2 = NotchWingSessionSnapshot.make(session: inputParent, originalParent: OriginalParentState(from: inputParent), delegations: [itemErr, itemStall, itemInput], workspace: "repo", isDoneUnseen: false)
        #expect(s2.reason == .childError && s2.triggerSource == .codex && s2.delegationKey == dkErr && s2.needsConfirm == false)

        let s3 = NotchWingSessionSnapshot.make(session: inputParent, originalParent: OriginalParentState(from: inputParent), delegations: [itemStall, itemInput], workspace: "repo", isDoneUnseen: false)
        #expect(s3.reason == .childStalled && s3.triggerSource == .codex && s3.delegationKey == dkStall && s3.needsConfirm == false)

        let s4 = NotchWingSessionSnapshot.make(session: inputParent, originalParent: OriginalParentState(from: inputParent), delegations: [itemInput], workspace: "repo", isDoneUnseen: false)
        #expect(s4.reason == .parentInput && s4.triggerSource == .antigravity && s4.delegationKey == nil && s4.needsConfirm == false)

        let s5 = NotchWingSessionSnapshot.make(session: busyParent, originalParent: OriginalParentState(from: busyParent), delegations: [itemInput], workspace: "repo", isDoneUnseen: false)
        #expect(s5.reason == .childInput && s5.triggerSource == .claudeCode && s5.delegationKey == dkInput && s5.needsConfirm == false)

        // Wing state machine selects highest priority across snaps & separates tap routes
        var wing = NotchLiveWingState()
        _ = NotchLiveWingMachine.reduce(&wing, event: .sessionsUpdated([s5, s2], now: Date(timeIntervalSince1970: t)))
        let activePres = try #require(wing.activePresentation)
        #expect(activePres.reason == .childError)
        #expect(activePres.triggerSource == .codex)
        #expect(activePres.ownerSessionKey == parentKey)
        #expect(NotchLiveWingMachine.tapRoute(for: activePres) == .revealDelegation(ownerSessionKey: parentKey, delegationKey: dkErr))

        // Resolver priority: alert > streaming > thinking > done > fallbackValue
        let streamingTPS = LiveTPSSnapshot(currentTPS: 42, peakTPS: 50, perSessionTPS: [:], sparkline: [42], isWorking: true, shouldShowInNotch: true)
        if case .alert(let p, _) = NotchLiveTelemetryWingResolver.resolvePresentation(activePresentation: activePres, liveTPS: streamingTPS) {
            #expect(p.triggerSource == .codex && p.reason.isError)
        } else {
            Issue.record("Expected .alert to beat .streaming")
        }

        // Dismissing childInput stays quiet across a transient 1-frame dropout within 120s, but escalates on childError or R2!
        var wing2 = NotchLiveWingState()
        _ = NotchLiveWingMachine.reduce(&wing2, event: .sessionsUpdated([s5], now: Date(timeIntervalSince1970: t)))
        #expect(wing2.activePresentation?.reason == .childInput)
        _ = NotchLiveWingMachine.reduce(&wing2, event: .dismissedPresentation(ownerSessionKey: parentKey))
        #expect(wing2.activePresentation == nil)
        // Transient dropout at t+2, then re-appear at t+4 -> MUST stay suppressed!
        _ = NotchLiveWingMachine.reduce(&wing2, event: .sessionsUpdated([], now: Date(timeIntervalSince1970: t + 2)))
        _ = NotchLiveWingMachine.reduce(&wing2, event: .sessionsUpdated([s5], now: Date(timeIntervalSince1970: t + 4)))
        #expect(wing2.activePresentation == nil)
        // Escalation to childError -> immediately surfaces!
        _ = NotchLiveWingMachine.reduce(&wing2, event: .sessionsUpdated([s2], now: Date(timeIntervalSince1970: t + 6)))
        #expect(wing2.activePresentation?.reason == .childError)

        // Bounded 120s per-jobId:round acoustic dedup prevents double-chime on transient dropout while still pinging second request on same parent
        var filter = BoundedAcousticDelegationFilter()
        var acoustic = AcousticTriggerState()
        let pEmpty = Self.makeSession(id: "agy-ac", status: .idle)
        let mIn1 = Self.makeManifest(jobId: "j1", parentId: "agy-ac", childPid: nil, round: 1, state: .needParentInput, endedAtSec: t)
        let mIn2SameParent = Self.makeManifest(jobId: "j2", parentId: "agy-ac", childThreadId: "tid-2", childPid: nil, round: 1, state: .needParentInput, endedAtSec: t + 8)
        func stepAcoustic(_ rows: [SessionInfo], at ts: Double) -> AcousticCue? {
            let ids = filter.stabilizeWaitingIds(topLevelSessions: SessionLogic.topLevelSessions(rows), now: ts)
            return acoustic.update(waitingIds: ids, doneUnseenIds: [], hasCompletedInitialScan: true)
        }
        // Baseline scan (silent)
        #expect(stepAcoustic([pEmpty], at: t - 1) == nil)
        // j1:1 arrives -> pings ONCE
        let rows1 = SessionLogic.reconcileDelegations(sessions: [pEmpty], manifests: [mIn1], alivePids: [], includeOrphanCodex: false, now: t)
        #expect(stepAcoustic(rows1, at: t) == .waitingPing)
        // Transient dropout at t+3 -> silent
        #expect(stepAcoustic([pEmpty], at: t + 3) == nil)
        // j1:1 re-appears at t+5 (within 120s) -> MUST NOT double-chime!
        #expect(stepAcoustic(rows1, at: t + 5) == nil)
        // Second request j2:1 arrives on the SAME parent at t+8 -> MUST ping!
        let rows2 = SessionLogic.reconcileDelegations(sessions: [pEmpty], manifests: [mIn1, mIn2SameParent], alivePids: [], includeOrphanCodex: false, now: t + 8)
        #expect(stepAcoustic(rows2, at: t + 8) == .waitingPing)
    }

    @Test("Stage 2 R2 P0-01/P0-02/P0-03/P0-13: End-to-end graph cycle/multi-hop/synthetic collision, strict filename & non-string tid, cross-source Notch/Replay isolation & safe redaction")
    func stage2R2GraphIdentityManifestAndRedaction() throws {
        let t = Self.baseEpoch

        // 1. P0-01: Mutual cycle A <-> B between two native AGY roots -> BOTH edges rejected, BOTH roots remain top-level & Radar has zero cycles
        let agyA = Self.makeSession(pid: 101, id: "agy-A", cwd: "/repo/cycle", status: .busy, source: .antigravity, updatedAtSec: t)
        let agyB = Self.makeSession(pid: 102, id: "agy-B", cwd: "/repo/cycle", status: .busy, source: .antigravity, updatedAtSec: t)
        let mAtoB = DelegationManifestRecord(jobId: "j-ab", parentConversationId: "agy-A", rootConversationId: "agy-A", parentSource: .antigravity, childSource: .antigravity, childThreadId: "agy-B", childPid: 102, round: 1, state: .running, lastEventAt: Date(timeIntervalSince1970: t - 1), startedAt: Date(timeIntervalSince1970: t - 10))
        let mBtoA = DelegationManifestRecord(jobId: "j-ba", parentConversationId: "agy-B", rootConversationId: "agy-B", parentSource: .antigravity, childSource: .antigravity, childThreadId: "agy-A", childPid: 101, round: 1, state: .running, lastEventAt: Date(timeIntervalSince1970: t - 1), startedAt: Date(timeIntervalSince1970: t - 10))
        let cycleRes = SessionLogic.reconcileDelegationsDetailed(sessions: [agyA, agyB], manifests: [mAtoB, mBtoA], alivePids: [101, 102], authorizedOrphanSources: [], now: t)
        let cycleTop = SessionLogic.topLevelSessions(cycleRes.sessions)
        #expect(Set(cycleTop.map(\.sessionKey)) == [agyA.sessionKey, agyB.sessionKey])
        let cycleRadar = InstrumentMath.buildSessionRadarLayout(sessions: cycleRes.sessions, labels: [:])
        #expect(cycleRadar.nodes.allSatisfy { $0.parentSessionKey == nil && $0.parentNodePos == nil })

        // 2. P0-01: Multi-hop chain A -> B -> C -> A->B folds, B->C rejected so C remains visible top-level root (never hidden under folded B!)
        let agyC = Self.makeSession(pid: 103, id: "agy-C", cwd: "/repo/chain", status: .busy, source: .antigravity, updatedAtSec: t)
        let mBtoC = DelegationManifestRecord(jobId: "j-bc", parentConversationId: "agy-B", rootConversationId: "agy-B", parentSource: .antigravity, childSource: .antigravity, childThreadId: "agy-C", childPid: 103, round: 1, state: .running, lastEventAt: Date(timeIntervalSince1970: t - 1), startedAt: Date(timeIntervalSince1970: t - 10))
        let chainRes = SessionLogic.reconcileDelegationsDetailed(sessions: [agyA, agyB, agyC], manifests: [mAtoB, mBtoC], alivePids: [101, 102, 103], authorizedOrphanSources: [], now: t)
        let chainTop = SessionLogic.topLevelSessions(chainRes.sessions)
        #expect(Set(chainTop.map(\.sessionKey)) == [agyA.sessionKey, agyC.sessionKey])
        let chainRadar = InstrumentMath.buildSessionRadarLayout(sessions: chainRes.sessions, labels: [:])
        let nodeC = try #require(chainRadar.nodes.first { $0.sessionKey == agyC.sessionKey })
        #expect(nodeC.parentSessionKey == nil)

        // 3. P0-01: Synthetic key collision with real live session literally named "codex-job-x" -> collision-free namespace preserves BOTH!
        let realTricky = Self.makeSession(pid: 205, id: "codex-job-x", cwd: "/repo/synth", status: .busy, source: .codex, updatedAtSec: t)
        let synthMan = Self.makeManifest(jobId: "x", parentId: "agy-A", rootId: "agy-A", childSource: .codex, childThreadId: nil, childPid: 9999, round: 1, state: .running, startedAtSec: t - 5, lastEventAtSec: t - 1)
        let synthRes = SessionLogic.reconcileDelegationsDetailed(sessions: [agyA, realTricky], manifests: [synthMan], alivePids: [101, 205, 9999], authorizedOrphanSources: [.codex], now: t)
        #expect(synthRes.sessions.contains { $0.sessionKey == realTricky.sessionKey && !$0.isDelegatedChild })
        let synthItem = try #require(synthRes.itemByKey[DelegationKey(childSource: .codex, jobId: "x", round: 1)])
        #expect(synthItem.childSessionKey != realTricky.sessionKey)
        #expect(synthItem.childSessionKey.map { SessionLogic.isSyntheticTemporarySessionId($0.rawId) } == true)

        // 4. P0-02: Notch cross-source dismissal & done isolation (same rawId across AGY/Codex/Claude never suppress each other)
        let agyX = SessionKey(source: .antigravity, rawId: "shared-x")
        let cdxX = SessionKey(source: .codex, rawId: "shared-x")
        let snapAgyWait = NotchWingSessionSnapshot(sessionId: "shared-x", workspace: "wsA", surface: "CLI", isWaiting: true, needsConfirm: false, isDoneUnseen: false, ownerSessionKey: agyX, triggerSource: .antigravity, reason: .parentInput)
        let snapCdxWait = NotchWingSessionSnapshot(sessionId: "shared-x", workspace: "wsC", surface: "CLI", isWaiting: true, needsConfirm: false, isDoneUnseen: false, ownerSessionKey: cdxX, triggerSource: .codex, reason: .parentInput)
        var wingIso = NotchLiveWingState()
        _ = NotchLiveWingMachine.reduce(&wingIso, event: .sessionsUpdated([snapAgyWait, snapCdxWait], now: Date(timeIntervalSince1970: t)))
        let presAgy = try #require(wingIso.activePresentation)
        #expect(presAgy.ownerSessionKey == agyX)
        _ = NotchLiveWingMachine.reduce(&wingIso, event: .dismissedExactPresentation(presAgy))
        _ = NotchLiveWingMachine.reduce(&wingIso, event: .sessionsUpdated([snapAgyWait, snapCdxWait], now: Date(timeIntervalSince1970: t + 1)))
        #expect(wingIso.activePresentation?.ownerSessionKey == cdxX)

        // Done isolation: AGY x done MUST NOT suppress Codex x done!
        let snapAgyDone = NotchWingSessionSnapshot(sessionId: "shared-x", workspace: "wsA", surface: "CLI", isWaiting: false, needsConfirm: false, isDoneUnseen: true, ownerSessionKey: agyX, triggerSource: .antigravity, reason: .done)
        let snapCdxDone = NotchWingSessionSnapshot(sessionId: "shared-x", workspace: "wsC", surface: "CLI", isWaiting: false, needsConfirm: false, isDoneUnseen: true, ownerSessionKey: cdxX, triggerSource: .codex, reason: .done)
        var wingDone = NotchLiveWingState()
        _ = NotchLiveWingMachine.reduce(&wingDone, event: .sessionsUpdated([snapAgyDone, snapCdxDone], now: Date(timeIntervalSince1970: t)))
        #expect(wingDone.activePresentation?.ownerSessionKey == agyX)
        _ = NotchLiveWingMachine.reduce(&wingDone, event: .doneTimerFired(now: Date(timeIntervalSince1970: t + 6)))
        _ = NotchLiveWingMachine.reduce(&wingDone, event: .sessionsUpdated([snapAgyDone, snapCdxDone], now: Date(timeIntervalSince1970: t + 7)))
        #expect(wingDone.activePresentation?.ownerSessionKey == cdxX)

        // 5. P0-03: Strict filename == "<jobId>.json" binding, non-string childThreadId rejection, same-round conflicting parents
        let validJSON = Data(#"{"schemaVersion":1,"jobId":"j-good","childThreadId":"tid-1","state":"running"}"#.utf8)
        #expect(SessionLogic.parseDelegationManifestJSON(validJSON, expectedFilename: "j-good.json") != nil)
        #expect(SessionLogic.parseDelegationManifestJSON(validJSON, expectedFilename: "other.json") == nil)
        #expect(SessionLogic.parseDelegationManifestJSON(validJSON, expectedFilename: ".j-good.json") == nil)

        // Non-string / blank childThreadId NEVER downgraded to nil for resume extraction or PID fallback
        let numTidJSON = Data(#"{"schemaVersion":1,"jobId":"j-num","childThreadId":42,"childPid":555,"takeoverCommand":"codex resume --all --include-non-interactive tid-safe","state":"running"}"#.utf8)
        let blankTidJSON = Data(#"{"schemaVersion":1,"jobId":"j-blank","childThreadId":"   ","childPid":555,"takeoverCommand":"codex resume --all --include-non-interactive tid-safe","state":"running"}"#.utf8)
        let nullTidJSON = Data(#"{"schemaVersion":1,"jobId":"j-null","childThreadId":null,"childPid":555,"state":"running"}"#.utf8)
        #expect(SessionLogic.parseDelegationManifestJSON(numTidJSON) == nil)
        #expect(SessionLogic.parseDelegationManifestJSON(blankTidJSON) == nil)
        #expect(SessionLogic.parseDelegationManifestJSON(nullTidJSON)?.childThreadId == nil)

        // Blank source rejected (distinct from omitted/null)
        #expect(SessionLogic.parseDelegationManifestJSON(Data(#"{"schemaVersion":1,"jobId":"j-bs","childSource":"  ","state":"running"}"#.utf8)) == nil)
        #expect(SessionLogic.parseDelegationManifestJSON(Data(#"{"schemaVersion":1,"jobId":"j-ns","childSource":null,"state":"running"}"#.utf8))?.childSource == .codex)

        // Same-round conflicting parents rejected in latestDelegations
        let c1 = Self.makeManifest(jobId: "j-conf", parentId: "agy-A", childThreadId: "t-c1", round: 1, state: .running, startedAtSec: t - 5, lastEventAtSec: t - 1)
        let c2 = Self.makeManifest(jobId: "j-conf", parentId: "agy-B", childThreadId: "t-c2", round: 1, state: .running, startedAtSec: t - 5, lastEventAtSec: t - 1)
        #expect(SessionLogic.latestDelegations([c1, c2]).isEmpty)

        // 6. P0-13: Activity redaction NEVER leaks raw payloads when safe extraction fails
        #expect(SessionLogic.formatLiveActivityFromManifestTool("cmd:export EXAMPLE=private") == "Run command")
        #expect(SessionLogic.formatLiveActivityFromManifestTool("cmd:API_KEY=sk-secret-123") == "Run command")
        #expect(SessionLogic.formatLiveActivityFromManifestTool("cmd:https://user:pass@host/path?token=xyz") == "Run command")
        #expect(SessionLogic.formatLiveActivityFromManifestTool("edit:/opt/corp/secret/.env") == "Edit file")
        #expect(SessionLogic.formatLiveActivityFromManifestTool("read:/srv/private/.ssh/id_rsa") == "Read file")
        #expect(SessionLogic.formatLiveActivityFromManifestTool("mcp:server?token=abc") == "MCP tool")
        #expect(SessionLogic.formatLiveActivityFromManifestTool("search:SECRET=123") == "Search")
        #expect(SessionLogic.formatLiveActivityFromManifestTool("error:https://u:p@example.com?k=v") == "Error")
        #expect(SessionLogic.formatLiveActivity(toolName: "exec_command", arguments: ["cmd": "export FOO=bar"]) == "Run command")
    }

    @Test("Stage 2 R2 P0-04/P0-05/P0-07/P0-08/P0-09/P1-1: Full fingerprint check, secondary focus panel guard, orphan separation, multi-candidate Notch & decoupled acoustic dedup")
    func stage2R2FingerprintsSecondaryFocusOrphansNotchAndAcoustics() throws {
        let t = Self.baseEpoch

        // 1. P0-04: Full DelegationActionFingerprint detects same-round rebind (T1->T2), harness swap, root change, kind change, expectedCommand mismatch
        let pA = Self.makeSession(pid: 100, id: "agy-A", cwd: "/repo/fp", status: .busy, source: .antigravity, updatedAtSec: t)
        let mT1 = Self.makeManifest(jobId: "j-fp", parentId: "agy-A", rootId: "agy-root-1", childThreadId: "tid-1", childPid: 201, round: 1, state: .running, startedAtSec: t - 10, lastEventAtSec: t - 1, harness: "agy2codex")
        let resT1 = SessionLogic.reconcileDelegationsDetailed(sessions: [pA], manifests: [mT1], alivePids: [100, 201], authorizedOrphanSources: [], now: t)
        let itemT1 = try #require(resT1.itemByKey[DelegationKey(childSource: .codex, jobId: "j-fp", round: 1)])
        let fpCopy = itemT1.actionFingerprint(expectedCommand: "agy2codex takeover j-fp && codex resume --all --include-non-interactive tid-1")

        // Same snapshot -> verified!
        #expect(SessionLogic.verifyDelegationCopyAction(fingerprint: fpCopy, action: .takeover, currentResolution: resT1, enabledSources: [.antigravity, .codex]) == .verifiedCopy(command: "agy2codex takeover j-fp && codex resume --all --include-non-interactive tid-1"))
        // Same round rebind T1 -> T2 -> stale!
        let mT2 = Self.makeManifest(jobId: "j-fp", parentId: "agy-A", rootId: "agy-root-1", childThreadId: "tid-2", childPid: 201, round: 1, state: .running, startedAtSec: t - 10, lastEventAtSec: t - 1, harness: "agy2codex")
        let resT2 = SessionLogic.reconcileDelegationsDetailed(sessions: [pA], manifests: [mT2], alivePids: [100, 201], authorizedOrphanSources: [], now: t)
        #expect(SessionLogic.verifyDelegationCopyAction(fingerprint: fpCopy, action: .takeover, currentResolution: resT2, enabledSources: [.antigravity, .codex]).isStale)
        // Harness change agy2codex -> delegate-codex -> stale!
        let mHarness = Self.makeManifest(jobId: "j-fp", parentId: "agy-A", rootId: "agy-root-1", childThreadId: "tid-1", childPid: 201, round: 1, state: .running, startedAtSec: t - 10, lastEventAtSec: t - 1, harness: "delegate-codex")
        let resHarness = SessionLogic.reconcileDelegationsDetailed(sessions: [pA], manifests: [mHarness], alivePids: [100, 201], authorizedOrphanSources: [], now: t)
        #expect(SessionLogic.verifyDelegationCopyAction(fingerprint: fpCopy, action: .takeover, currentResolution: resHarness, enabledSources: [.antigravity, .codex]).isStale)
        // Root change -> replay stale!
        let mRoot2 = Self.makeManifest(jobId: "j-fp", parentId: "agy-A", rootId: "agy-root-2", childThreadId: "tid-1", childPid: 201, round: 1, state: .running, startedAtSec: t - 10, lastEventAtSec: t - 1, harness: "agy2codex")
        let resRoot2 = SessionLogic.reconcileDelegationsDetailed(sessions: [pA], manifests: [mRoot2], alivePids: [100, 201], authorizedOrphanSources: [], now: t)
        #expect(SessionLogic.verifyDelegationReplayTarget(fingerprint: itemT1.actionFingerprint, currentResolution: resRoot2, enabledSources: [.antigravity, .codex]).isStale)

        // 2. P0-05: MenuBarPanelMachine suppresses ONE appDeactivated during secondary focus, then restores normal dismiss
        var panel = MenuBarPanelState()
        let anchor = PopoverAnchorSessionMode.statusItem(displayId: 1, anchorRect: ScreenRect(x: 100, y: 800, width: 40, height: 24))
        _ = MenuBarPanelMachine.reduce(&panel, event: .openRequested(anchorMode: anchor, height: 500, animated: false))
        #expect(panel.phase == .open)
        _ = MenuBarPanelMachine.reduce(&panel, event: .beginTransientSecondaryFocus)
        #expect(panel.suppressNextAppDeactivationDismiss)
        let effSuppressed = MenuBarPanelMachine.reduce(&panel, event: .appDeactivated)
        #expect(effSuppressed.isEmpty)
        #expect(panel.phase == .open)
        #expect(!panel.suppressNextAppDeactivationDismiss)
        // Next manual app switch closes panel normally!
        let effManualClose = MenuBarPanelMachine.reduce(&panel, event: .appDeactivated)
        #expect(effManualClose.contains { if case .dismissPanel = $0 { return true }; return false })
        #expect(panel.phase != .open)

        // 3. P0-07 & P1-1: Orphan delegation lives in orphanBySessionKey (NOT itemByChildSessionKey), uses reconciled fault/stall for LiveProjection & Notch; matched live child waiting propagates liveStatus & waitingToolName
        let orphanLive = Self.makeSession(pid: 301, id: "tid-orph", cwd: "/repo/orph", status: .idle, source: .codex, updatedAtSec: t - 250)
        let orphanMan = Self.makeManifest(jobId: "j-orph", parentId: "dead-parent", rootId: "dead-parent", childThreadId: "tid-orph", childPid: 301, round: 1, state: .running, startedAtSec: t - 300, lastEventAtSec: t - 250)
        let orphRes = SessionLogic.reconcileDelegationsDetailed(sessions: [orphanLive], manifests: [orphanMan], alivePids: [301], authorizedOrphanSources: [.codex], now: t)
        #expect(orphRes.itemByChildSessionKey[orphanLive.sessionKey] == nil)
        let orphItem = try #require(orphRes.orphanBySessionKey[orphanLive.sessionKey])
        #expect(orphItem.urgency == .stalled)
        let orphProj = LiveProjection.build(resolution: orphRes, labels: [:], doneUnseenKeys: [], filter: .all)
        #expect(orphProj.attentionGroups.count == 1)
        #expect(orphProj.attentionGroups[0].orphanDelegation?.key == orphItem.key)
        #expect(orphProj.radarNodeToVisibleRow[orphanLive.sessionKey] == .root(orphanLive.sessionKey))
        let orphWingSnap = NotchWingSessionSnapshot.make(session: orphRes.sessions[0], originalParent: orphRes.originalParentStates[orphanLive.sessionKey], delegations: [], orphanDelegation: orphItem, workspace: "orph", isDoneUnseen: false)
        #expect(orphWingSnap.reason == .parentStalled)
        #expect(orphWingSnap.delegationKey == nil)

        // P1-1: Matched live child in .waiting under manifest .running propagates liveStatus == .waiting & excludes .running filter
        let waitingLiveChild = SessionInfo(pid: 302, sessionId: "tid-live-wait", cwd: "/repo/fp", status: .waiting, updatedAt: t * 1000, waitingToolName: "exec_command", source: .codex)
        let runManForWait = Self.makeManifest(jobId: "j-lw", parentId: "agy-A", childThreadId: "tid-live-wait", childPid: 302, round: 1, state: .running, startedAtSec: t - 10, lastEventAtSec: t - 1)
        let waitChildRes = SessionLogic.reconcileDelegationsDetailed(sessions: [pA, waitingLiveChild], manifests: [runManForWait], alivePids: [100, 302], authorizedOrphanSources: [.codex], now: t)
        let waitChildItem = try #require(waitChildRes.itemByKey[DelegationKey(childSource: .codex, jobId: "j-lw", round: 1)])
        #expect(waitChildItem.liveStatus == .waiting)
        #expect(waitChildItem.waitingToolName == "exec_command")
        #expect(!waitChildItem.isRunningOrStalled)
        let runFilterProj = LiveProjection.build(resolution: waitChildRes, labels: [:], doneUnseenKeys: [], filter: .running)
        #expect(runFilterProj.visibleDelegationKeys.isEmpty)

        // 4. P0-08: Two sibling childInput alerts under Parent P -> dismissing A IMMEDIATELY lets B appear, and delayed R1 dismiss never dismisses R2!
        let mInA = Self.makeManifest(jobId: "j-sib-A", parentId: "agy-A", childThreadId: "tid-sib-A", childPid: nil, round: 1, state: .needParentInput, startedAtSec: t - 20, endedAtSec: t - 2)
        let mInB = Self.makeManifest(jobId: "j-sib-B", parentId: "agy-A", childThreadId: "tid-sib-B", childPid: nil, round: 1, state: .needParentInput, startedAtSec: t - 10, endedAtSec: t - 1)
        let sibRes = SessionLogic.reconcileDelegationsDetailed(sessions: [pA], manifests: [mInA, mInB], alivePids: [100], authorizedOrphanSources: [], now: t)
        let sibSnap = NotchWingSessionSnapshot.make(
            session: sibRes.sessions[0],
            originalParent: sibRes.originalParentStates[pA.sessionKey],
            delegations: sibRes.delegationsByParent[pA.sessionKey] ?? [],
            workspace: "fp",
            isDoneUnseen: false
        )
        #expect(sibSnap.alertCandidates.count == 2)
        var sibWing = NotchLiveWingState()
        _ = NotchLiveWingMachine.reduce(&sibWing, event: .sessionsUpdated([sibSnap], now: Date(timeIntervalSince1970: t)))
        let presA = try #require(sibWing.activePresentation)
        #expect(presA.delegationKey?.jobId == "j-sib-A")
        // R2 P0-2: Dismissing A IMMEDIATELY promotes sibling B WITHOUT needing a new sessionsUpdated!
        _ = NotchLiveWingMachine.reduce(&sibWing, event: .dismissedExactPresentation(presA))
        let presB = try #require(sibWing.activePresentation)
        #expect(presB.delegationKey?.jobId == "j-sib-B")
        // Delayed click callback for presA arrives while presB is active -> strict no-op, presB survives!
        _ = NotchLiveWingMachine.reduce(&sibWing, event: .dismissedExactPresentation(presA))
        #expect(sibWing.activePresentation == presB)

        // 5. P0-09: Acoustic dedup decouples direct parent waiting from 120s source-qualified delegation dedup
        var acFilter = BoundedAcousticDelegationFilter()
        var acTrigger = AcousticTriggerState()
        let pIdleA = Self.makeSession(pid: 100, id: "agy-A", cwd: "/repo/a", status: .idle, source: .antigravity, updatedAtSec: t)
        let pIdleB = Self.makeSession(pid: 101, id: "agy-B", cwd: "/repo/b", status: .idle, source: .antigravity, updatedAtSec: t)
        func stepRes(_ res: DelegationResolution, at ts: Double) -> AcousticCue? {
            let ids = acFilter.stabilizeWaitingIds(resolution: res, now: ts)
            return acTrigger.update(waitingIds: ids, doneUnseenIds: [], hasCompletedInitialScan: true)
        }
        // Baseline empty -> silent
        #expect(stepRes(SessionLogic.reconcileDelegationsDetailed(sessions: [pIdleA, pIdleB], manifests: [], alivePids: [100, 101], authorizedOrphanSources: [], now: t), at: t) == nil)
        // Parent A receives Codex j1:R1 -> rings ONCE
        let mAC1 = Self.makeManifest(jobId: "j-ac", parentId: "agy-A", childSource: .codex, childPid: nil, round: 1, state: .needParentInput, endedAtSec: t + 1)
        let resAC_A = SessionLogic.reconcileDelegationsDetailed(sessions: [pIdleA, pIdleB], manifests: [mAC1], alivePids: [100, 101], authorizedOrphanSources: [], now: t + 1)
        #expect(stepRes(resAC_A, at: t + 1) == .waitingPing)
        // Reparent SAME Codex j1:R1 onto Parent B -> MUST NOT double-ring!
        let mAC1Reparented = Self.makeManifest(jobId: "j-ac", parentId: "agy-B", childSource: .codex, childPid: nil, round: 1, state: .needParentInput, endedAtSec: t + 1)
        let resAC_B = SessionLogic.reconcileDelegationsDetailed(sessions: [pIdleA, pIdleB], manifests: [mAC1Reparented], alivePids: [100, 101], authorizedOrphanSources: [], now: t + 5)
        #expect(stepRes(resAC_B, at: t + 5) == nil)
        // Child finishes & Parent A goes idle, then 10s later (within 120s!) Parent A itself asks for confirmation -> MUST ring!
        let resEmpty = SessionLogic.reconcileDelegationsDetailed(sessions: [pIdleA, pIdleB], manifests: [], alivePids: [100, 101], authorizedOrphanSources: [], now: t + 8)
        #expect(stepRes(resEmpty, at: t + 8) == nil)
        let pAConfirm = SessionInfo(pid: 100, sessionId: "agy-A", cwd: "/repo/a", status: .waiting, waitingFor: "tool confirmation", updatedAt: (t + 15) * 1000, source: .antigravity)
        let resAConfirm = SessionLogic.reconcileDelegationsDetailed(sessions: [pAConfirm, pIdleB], manifests: [], alivePids: [100, 101], authorizedOrphanSources: [], now: t + 15)
        #expect(stepRes(resAConfirm, at: t + 15) == .waitingPing)
        // Cross-source SAME jobId:round (Claude j-ac:R1) -> MUST ring!
        let mACClaude = Self.makeManifest(jobId: "j-ac", parentId: "agy-B", childSource: .claudeCode, childPid: nil, round: 1, state: .needParentInput, endedAtSec: t + 20)
        let resACClaude = SessionLogic.reconcileDelegationsDetailed(sessions: [pIdleA, pIdleB], manifests: [mACClaude], alivePids: [100, 101], authorizedOrphanSources: [], now: t + 20)
        #expect(stepRes(resACClaude, at: t + 20) == .waitingPing)
    }

    @Test("Stage 2 R2 P0-10/P0-11/P0-12/P1-4: Strict standalone replay, refresh preservation, root-restore on fallback fail, unverified R2 rejection, synthetic spans & in-flight source-auth invalidation")
    func stage2R2ReplayStrictnessMultiRoundAndSourceAuth() throws {
        let t = Self.baseEpoch
        let meta = ReplayMissionMeta(conversationId: "agy-root", title: "Root", workspaceLabel: "repo")
        let parentBase = ReplayLogic.buildTimeline(meta: meta, rootSteps: [
            ReplayRawStep(stepIndex: 0, timestamp: t, type: "USER_INPUT", status: "DONE"),
            ReplayRawStep(stepIndex: 1, timestamp: t + 100, type: "PLANNER_RESPONSE", status: "DONE", outputTokens: 100),
        ], children: [], boardEvents: [])

        // 1. P0-11 & P1-4: v1 R2 cumulative manifest WITHOUT roundDispatchTimestamp marks hasVerifiableRoundDispatch == false -> resolveDelegationFocus returns nil (never mis-seeks to R1!)
        let mR2Unverified = Self.makeManifest(jobId: "j-r2", parentId: "agy-root", rootId: "agy-root", childSource: .codex, childThreadId: "tid-r2", round: 2, state: .done, startedAtSec: t + 10, endedAtSec: t + 60)
        let mR1ClaudeSameJob = Self.makeManifest(jobId: "j-r2", parentId: "agy-root", rootId: "agy-root", childSource: .claudeCode, childThreadId: "cc-1", round: 1, state: .done, startedAtSec: t + 20, endedAtSec: t + 50)
        let merged = ReplayLogic.mergeDelegatedTracks(
            into: parentBase,
            parentOriginTimestamp: t,
            parentRawTimestamps: [t, t + 100],
            delegatedTracks: [
                ReplayDelegatedTrackInput(manifest: mR2Unverified, parentTrackId: "agy-root"),
                ReplayDelegatedTrackInput(manifest: mR1ClaudeSameJob, parentTrackId: "agy-root"),
            ]
        )
        // Both cross-source same-jobId tracks survive (not overwritten by bare jobId!)
        #expect(merged.tracks.contains { $0.source == .codex })
        #expect(merged.tracks.contains { $0.source == .claudeCode })
        // Synthetic manifest-only tracks carry isSyntheticManifestOnly == true, stepCount == 0, cost == 0 (never fake 1 ST!)
        let synthCdxTrack = try #require(merged.tracks.first { $0.source == .codex })
        #expect(synthCdxTrack.isSyntheticManifestOnly)
        #expect(!synthCdxTrack.hasMeasuredTelemetry)
        #expect(synthCdxTrack.totalStepCount == 0)
        #expect(synthCdxTrack.estimatedCostUSD == 0)
        #expect(synthCdxTrack.segments.first?.isSyntheticManifestOnly == true)

        // Unverified R2 target returns nil (not mis-seeking to t+10!)
        let targetR2Unverified = ReplayDelegationTarget(delegationKey: DelegationKey(childSource: .codex, jobId: "j-r2", round: 2), primaryMissionId: "agy-root")
        #expect(ReplayLogic.resolveDelegationFocus(in: merged, target: targetR2Unverified) == nil)
        // Verifiable Claude R1 target resolves ONLY the Claude track (never Codex!)
        let targetC1 = ReplayDelegationTarget(delegationKey: DelegationKey(childSource: .claudeCode, jobId: "j-r2", round: 1), primaryMissionId: "agy-root")
        let focusC1 = try #require(ReplayLogic.resolveDelegationFocus(in: merged, target: targetC1))
        #expect(focusC1.trackId == "cc:cc-1")

        // 2. P0-10: Root readable (missing beam) + fallback unreadable -> restores readable root timeline with .targetUnavailable (NOT .rootUnavailable)!
        let targetWithFallback = ReplayDelegationTarget(
            delegationKey: DelegationKey(childSource: .codex, jobId: "j-r2", round: 2),
            primaryMissionId: "agy-root",
            fallbackMissionId: "agy-worker"
        )
        var store = ReplayStoreState()
        _ = ReplayStoreMachine.reduce(&store, event: .openForDelegation(target: targetWithFallback, force: true, now: Date(timeIntervalSince1970: t)))
        let effFb = ReplayStoreMachine.reduce(&store, event: .timelineLoaded(generation: store.timelineGeneration, missionId: "agy-root", timeline: merged))
        #expect(effFb == [.loadTimeline(missionId: "agy-worker", generation: store.timelineGeneration)])
        _ = ReplayStoreMachine.reduce(&store, event: .timelineLoaded(generation: store.timelineGeneration, missionId: "agy-worker", timeline: nil))
        #expect(store.activeReplay?.id == "agy-root")
        #expect(store.selectedMissionId == "agy-root")
        #expect(store.targetNotice == .targetUnavailable(delegationKey: targetWithFallback.delegationKey))

        // P0-10: refreshKeepingTarget preserves strict delegation target across background refreshes!
        let unrelated = ReplayMissionSummary(id: "other-0", title: "Other", workspaceLabel: "ws", topology: .solo, startedAt: t, lastActiveAt: t, durationSec: 10, trackCount: 1, stepCount: 1, isLive: false)
        _ = ReplayStoreMachine.reduce(&store, event: .refreshKeepingTarget(force: true, now: Date(timeIntervalSince1970: t + 20)))
        #expect(store.strictPreferredMission)
        let idxEff = ReplayStoreMachine.reduce(&store, event: .indexLoaded(generation: store.indexGeneration, missions: [unrelated], now: Date(timeIntervalSince1970: t + 21)))
        #expect(idxEff.isEmpty)
        #expect(store.selectedMissionId == "agy-root")

        // P0-10: Strict standalone child open NEVER falls back to missions.first when log is missing!
        var standaloneStore = ReplayStoreState()
        let dkStandalone = DelegationKey(childSource: .codex, jobId: "j-solo", round: 1)
        _ = ReplayStoreMachine.reduce(&standaloneStore, event: .openStrictMission(missionId: "cdx:deleted-log", delegationKey: dkStandalone, force: true, now: Date(timeIntervalSince1970: t)))
        let soloIdxEff = ReplayStoreMachine.reduce(&standaloneStore, event: .indexLoaded(generation: standaloneStore.indexGeneration, missions: [unrelated], now: Date(timeIntervalSince1970: t + 1)))
        #expect(soloIdxEff.isEmpty)
        _ = ReplayStoreMachine.reduce(&standaloneStore, event: .timelineLoaded(generation: standaloneStore.timelineGeneration, missionId: "cdx:deleted-log", timeline: nil))
        #expect(standaloneStore.selectedMissionId == "cdx:deleted-log")
        #expect(standaloneStore.targetNotice == .rootUnavailable(delegationKey: dkStandalone))

        // 3. P0-12: Disabling Codex while an AGY-rooted combined replay is in-flight `.loading` MUST invalidate timelineGeneration so stale Codex-bearing timeline NEVER commits!
        var authStore = ReplayStoreState()
        _ = ReplayStoreMachine.reduce(&authStore, event: .openBlackBox(preferredMissionId: "agy-root", force: true, now: Date(timeIntervalSince1970: t)))
        let staleGen = authStore.timelineGeneration
        #expect(authStore.isTimelineLoading)
        _ = ReplayStoreMachine.reduce(&authStore, event: .pruneDisabledSources([.antigravity], loadFallbackTimeline: false))
        _ = ReplayStoreMachine.reduce(&authStore, event: .expireIndexFreshness)
        #expect(authStore.timelineGeneration > staleGen)
        #expect(authStore.timelinePhase == .idle)
        // Late stale timeline arrives under old generation -> dropped cleanly!
        _ = ReplayStoreMachine.reduce(&authStore, event: .timelineLoaded(generation: staleGen, missionId: "agy-root", timeline: merged))
        #expect(authStore.activeReplay == nil)
    }

    @Test("Stage 2 R2 Round 2: Strict disable retention, manifestThreadId/liveStatus fingerprint, threadless/prefix track separation, immediate purge, focus eligibility, unified alerts & Radar/conflict guards")
    func stage2R2Round2CounterexampleProofs() throws {
        let t = Self.baseEpoch
        let pA = Self.makeSession(pid: 100, id: "agy-A", cwd: "/repo/a", status: .busy, source: .antigravity, updatedAtSec: t)

        // 1. R2 P0-1: Strict standalone Codex open -> disable Codex -> index returns only unrelated AGY -> MUST NOT load AGY mission #0!
        var strictStore = ReplayStoreState()
        let dkSolo = DelegationKey(childSource: .codex, jobId: "j-solo", round: 1)
        let unrelatedAGY = ReplayMissionSummary(id: "agy-unrelated-0", title: "Unrelated AGY", workspaceLabel: "ws", topology: .solo, startedAt: t, lastActiveAt: t, durationSec: 20, trackCount: 1, stepCount: 2, isLive: false)
        _ = ReplayStoreMachine.reduce(&strictStore, event: .openStrictMission(missionId: "cdx:solo-1", delegationKey: dkSolo, force: true, now: Date(timeIntervalSince1970: t)))
        let disableEffs = ReplayStoreMachine.reduce(&strictStore, event: .enabledSourcesChanged([.antigravity], isBlackBoxActive: true, now: Date(timeIntervalSince1970: t + 1)))
        #expect(strictStore.strictPreferredMission)
        #expect(strictStore.selectedMissionId == nil)
        #expect(strictStore.targetNotice == .rootUnavailable(delegationKey: dkSolo))
        #expect(!disableEffs.contains(where: { if case .loadTimeline = $0 { return true }; return false }))
        let afterIdxEffs = ReplayStoreMachine.reduce(&strictStore, event: .indexLoaded(generation: strictStore.indexGeneration, missions: [unrelatedAGY], now: Date(timeIntervalSince1970: t + 2)))
        #expect(afterIdxEffs.isEmpty)
        #expect(strictStore.selectedMissionId == nil)
        #expect(strictStore.activeReplay == nil)
        #expect(strictStore.targetNotice == .rootUnavailable(delegationKey: dkSolo))
        // Explicit user mission pick clears strict mode and loads chosen mission
        let pickEffs = ReplayStoreMachine.reduce(&strictStore, event: .selectMission(id: "agy-unrelated-0", force: false))
        #expect(!strictStore.strictPreferredMission)
        #expect(strictStore.selectedMissionId == "agy-unrelated-0")
        #expect(pickEffs == [.loadTimeline(missionId: "agy-unrelated-0", generation: strictStore.timelineGeneration)])

        // 2. R2 P0-3: Fingerprint catches manifestThreadId T1->T2 on exited need_parent_input AND liveStatus busy->waiting/stalled under running manifest
        let mInT1 = Self.makeManifest(jobId: "j-in", parentId: "agy-A", rootId: "agy-A", childThreadId: "T1", childPid: nil, round: 1, state: .needParentInput, startedAtSec: t - 20, endedAtSec: t - 2)
        let mInT2 = Self.makeManifest(jobId: "j-in", parentId: "agy-A", rootId: "agy-A", childThreadId: "T2", childPid: nil, round: 1, state: .needParentInput, startedAtSec: t - 20, endedAtSec: t - 2)
        let resInT1 = SessionLogic.reconcileDelegationsDetailed(sessions: [pA], manifests: [mInT1], alivePids: [100], authorizedOrphanSources: [], now: t)
        let resInT2 = SessionLogic.reconcileDelegationsDetailed(sessions: [pA], manifests: [mInT2], alivePids: [100], authorizedOrphanSources: [], now: t)
        let itemInT1 = try #require(resInT1.itemByKey[DelegationKey(childSource: .codex, jobId: "j-in", round: 1)])
        #expect(itemInT1.childSessionKey == nil && itemInT1.verifiedThreadId == nil && itemInT1.manifestThreadId == "T1")
        #expect(SessionLogic.verifyDelegationReplayTarget(fingerprint: itemInT1.actionFingerprint, currentResolution: resInT2, enabledSources: [.antigravity, .codex]) == .stale(reason: "taskUpdated"))

        let mRun = Self.makeManifest(jobId: "j-run", parentId: "agy-A", childThreadId: "tid-run", childPid: 501, round: 1, state: .running, startedAtSec: t - 30, lastEventAtSec: t - 1, harness: "agy2codex")
        let cBusy = Self.makeSession(pid: 501, id: "tid-run", cwd: "/repo/a", status: .busy, source: .codex, updatedAtSec: t - 1)
        let cWait = SessionInfo(pid: 501, sessionId: "tid-run", cwd: "/repo/a", status: .waiting, waitingFor: "tool", startedAt: (t - 30) * 1000, updatedAt: t * 1000, waitingToolName: "exec_command", source: .codex)
        let resRunBusy = SessionLogic.reconcileDelegationsDetailed(sessions: [pA, cBusy], manifests: [mRun], alivePids: [100, 501], authorizedOrphanSources: [.codex], now: t)
        let resRunWait = SessionLogic.reconcileDelegationsDetailed(sessions: [pA, cWait], manifests: [mRun], alivePids: [100, 501], authorizedOrphanSources: [.codex], now: t)
        let itemBusy = try #require(resRunBusy.itemByKey[DelegationKey(childSource: .codex, jobId: "j-run", round: 1)])
        let fpBusy = itemBusy.actionFingerprint(expectedCommand: itemBusy.actionCapability.copyableCommand)
        #expect(SessionLogic.verifyDelegationCopyAction(fingerprint: fpBusy, action: .takeover, currentResolution: resRunWait, enabledSources: [.antigravity, .codex]) == .stale(reason: "taskUpdated"))

        // 3. R2 P0-4: Threadless jobId=="x" NEVER merges with real threadId=="x", AND AGY raw root "cdx:x" + native AGY child "agy:cdx:x" stay collision-free end-to-end!
        let canon = ReplayLogic.canonicalizeAGYTimelineInputs(
            rawRootId: "cdx:x",
            children: [
                ReplayChildInput(
                    conversationId: "agy:cdx:x",
                    name: "worker-1",
                    roleLabel: "Worker",
                    kind: .subagent,
                    parentId: "cdx:x",
                    depth: 1,
                    steps: [ReplayRawStep(stepIndex: 0, timestamp: t + 5, type: "PLANNER_RESPONSE", status: "DONE", outputTokens: 80)]
                ),
            ],
            childSQLiteData: [:]
        )
        #expect(canon.rootMissionId == "agy:cdx:x")
        #expect(canon.children[0].conversationId == "agy:agy:cdx:x")
        #expect(canon.children[0].parentId == "agy:cdx:x")
        let basePrefixed = ReplayLogic.buildTimeline(
            meta: ReplayMissionMeta(conversationId: canon.rootMissionId, title: "Prefixed Root", workspaceLabel: "repo"),
            rootSteps: [
                ReplayRawStep(stepIndex: 0, timestamp: t, type: "USER_INPUT", status: "DONE"),
                ReplayRawStep(stepIndex: 1, timestamp: t + 100, type: "PLANNER_RESPONSE", status: "DONE", outputTokens: 120),
            ],
            children: canon.children,
            boardEvents: []
        )
        #expect(basePrefixed.tracks.count == 2)
        #expect(basePrefixed.tracks[0].id == "agy:cdx:x")
        #expect(basePrefixed.tracks[1].id == "agy:agy:cdx:x")
        #expect(basePrefixed.tracks[1].parentTrackId == "agy:cdx:x")

        let mThreadlessX = Self.makeManifest(jobId: "x", parentId: "cdx:x", rootId: "cdx:x", childSource: .codex, childThreadId: nil, round: 1, state: .running, startedAtSec: t + 10, lastEventAtSec: t + 20)
        let mRealThreadX = Self.makeManifest(jobId: "y", parentId: "agy:cdx:x", rootId: "cdx:x", childSource: .codex, childThreadId: "x", round: 1, state: .done, startedAtSec: t + 15, endedAtSec: t + 50)
        let realSteps = [ReplayRawStep(stepIndex: 0, timestamp: t + 20, type: "PLANNER_RESPONSE", status: "DONE", model: "gpt-5.4", inputTokens: 1000, outputTokens: 400)]
        let mergedCollisionTest = ReplayLogic.mergeDelegatedTracks(
            into: basePrefixed,
            parentOriginTimestamp: t,
            parentRawTimestamps: [t, t + 5, t + 100],
            delegatedTracks: [
                ReplayDelegatedTrackInput(manifest: mThreadlessX, parentTrackId: ReplayLogic.replaySessionKey(source: .antigravity, sessionId: "cdx:x")),
                ReplayDelegatedTrackInput(manifest: mRealThreadX, childOriginTimestamp: t + 20, parentTrackId: ReplayLogic.replaySessionKey(source: .antigravity, sessionId: "agy:cdx:x"), childRawSteps: realSteps),
            ]
        )
        let trackThreadless = try #require(mergedCollisionTest.tracks.first { $0.id == "deleg-job:codex:x" })
        let trackReal = try #require(mergedCollisionTest.tracks.first { $0.id == "cdx:x" })
        #expect(trackThreadless.isSyntheticManifestOnly && trackThreadless.totalTokens == 0 && trackThreadless.totalStepCount == 0)
        #expect(!trackReal.isSyntheticManifestOnly && trackReal.totalTokens == 1400 && trackReal.parentTrackId == "agy:agy:cdx:x")
        #expect(trackThreadless.parentTrackId == "agy:cdx:x")
        let focusThreadless = try #require(ReplayLogic.resolveDelegationFocus(in: mergedCollisionTest, target: ReplayDelegationTarget(delegationKey: DelegationKey(childSource: .codex, jobId: "x", round: 1), primaryMissionId: "agy:cdx:x")))
        #expect(focusThreadless.trackId == "deleg-job:codex:x")

        // 4. R2 P0-5: Immediate pruneForDisabledSources strips external-log title/tool/activity and orphan Codex without waiting for next scan
        let cRich = SessionInfo(
            pid: 501, sessionId: "tid-run", cwd: "/repo/a", status: .waiting, waitingFor: "approval",
            startedAt: (t - 30) * 1000, updatedAt: t * 1000, title: "Secret External Log Title",
            waitingToolName: "secret_ext_tool", source: .codex, liveActivity: "Run secret_ext_cmd"
        )
        let cOrphan = Self.makeSession(pid: 502, id: "orphan-cdx", cwd: "/repo/o", status: .busy, source: .codex, updatedAtSec: t)
        let mParented = Self.makeManifest(jobId: "j-run", parentId: "agy-A", childThreadId: "tid-run", childPid: 501, round: 1, state: .running, title: "Safe Manifest Title", lastTool: nil, startedAtSec: t - 30, lastEventAtSec: t - 1)
        let mOrphan = Self.makeManifest(jobId: "j-orph", parentId: nil, childThreadId: "orphan-cdx", childPid: 502, round: 1, state: .running, startedAtSec: t - 20, lastEventAtSec: t - 1)
        let resEnabled = SessionLogic.reconcileDelegationsDetailed(sessions: [pA, cRich, cOrphan], manifests: [mParented, mOrphan], alivePids: [100, 501, 502], authorizedOrphanSources: [.codex], now: t)
        let resPruned = SessionLogic.pruneForDisabledSources(resolution: resEnabled, manifests: [mParented, mOrphan], alivePids: [100, 501, 502], allowedSources: [.antigravity], now: t)
        #expect(resPruned.orphanDelegations.isEmpty)
        #expect(!resPruned.sessions.contains(where: { $0.sessionId == "orphan-cdx" }))
        let rebuiltParented = try #require(resPruned.itemByKey[DelegationKey(childSource: .codex, jobId: "j-run", round: 1)])
        #expect(rebuiltParented.kind == .syntheticActive)
        #expect(rebuiltParented.title == "Safe Manifest Title")
        #expect(rebuiltParented.waitingToolName == nil)
        #expect(rebuiltParented.liveActivity == nil)

        // 5. R2 P1-1: Interactive focus eligibility allows lockless proc-/codex-proc-/cc-proc- and ordinary roots while rejecting synthetic/headless orphans; resume still rejects temp IDs
        let locklessAGY = Self.makeSession(pid: 700, id: "proc-700", cwd: "/repo/a", status: .busy, source: .antigravity)
        let locklessCdx = Self.makeSession(pid: 701, id: "codex-proc-701", cwd: "/repo/a", status: .idle, source: .codex)
        let locklessCC = Self.makeSession(pid: 702, id: "cc-proc-702", cwd: "/repo/a", status: .idle, source: .claudeCode)
        let realCdxJobNamed = Self.makeSession(pid: 703, id: "codex-job-real", cwd: "/repo/a", status: .busy, source: .codex)
        let synthPlaceholder = SessionInfo(pid: 0, sessionId: SessionLogic.syntheticSessionIdPrefix + "codex\u{001F}j1", cwd: "/repo/a", status: .busy, kind: "delegated", source: .codex)
        let allEnabled: Set<AgentSource> = [.antigravity, .codex, .claudeCode]
        #expect(SessionLogic.canFocusInteractiveSession(session: locklessAGY, resolution: .empty, hasInteractiveTarget: true, enabledSources: allEnabled))
        #expect(SessionLogic.canFocusInteractiveSession(session: locklessCdx, resolution: .empty, hasInteractiveTarget: true, enabledSources: allEnabled))
        #expect(SessionLogic.canFocusInteractiveSession(session: locklessCC, resolution: .empty, hasInteractiveTarget: true, enabledSources: allEnabled))
        #expect(SessionLogic.canFocusInteractiveSession(session: realCdxJobNamed, resolution: .empty, hasInteractiveTarget: true, enabledSources: allEnabled))
        #expect(!SessionLogic.canFocusInteractiveSession(session: synthPlaceholder, resolution: .empty, hasInteractiveTarget: true, enabledSources: allEnabled))
        #expect(SessionLogic.isSyntheticTemporarySessionId("codex-proc-701"))
        #expect(SessionLogic.isSyntheticTemporarySessionId("codex-job-real"))

        // 6. R2 P1-2: Unified top-level alert eligibility (plain idle+hasError silent everywhere; faulted orphan alerts everywhere) & (source, jobId, round) chime dedup
        let plainErrRoot = SessionInfo(pid: 100, sessionId: "agy-err", cwd: "/repo/a", status: .idle, hasError: true, faultReason: "STREAM ERROR", source: .antigravity)
        #expect(!plainErrRoot.needsAttention)
        #expect(plainErrRoot.acousticWaitingIds.isEmpty)
        let plainErrRes = SessionLogic.reconcileDelegationsDetailed(sessions: [plainErrRoot], manifests: [], alivePids: [100], authorizedOrphanSources: [], now: t)
        let plainErrNotch = NotchWingSessionSnapshot.make(session: plainErrRoot, originalParent: plainErrRes.originalParentStates[plainErrRoot.sessionKey], delegations: [], workspace: "a", isDoneUnseen: false)
        #expect(plainErrNotch.alertCandidates.isEmpty)
        var unifiedAcFilter = BoundedAcousticDelegationFilter()
        #expect(unifiedAcFilter.stabilizeWaitingIds(resolution: plainErrRes, now: t).isEmpty)

        // Faulted orphan delegation root matches Waiting filter, Notch, AND acoustic chimes consistently!
        let mOrphErr = Self.makeManifest(jobId: "j-orph-err", parentId: nil, childThreadId: "tid-oe", childPid: nil, round: 1, state: .failed, startedAtSec: t - 20, endedAtSec: t - 2, errorSummary: "boom")
        let orphErrRes = SessionLogic.reconcileDelegationsDetailed(sessions: [], manifests: [mOrphErr], alivePids: [], authorizedOrphanSources: [.codex], now: t)
        let orphErrSession = try #require(orphErrRes.sessions.first)
        #expect(orphErrSession.needsAttention)
        let orphErrProj = LiveProjection.build(resolution: orphErrRes, labels: [:], doneUnseenKeys: [], filter: .waiting)
        #expect(orphErrProj.visibleRootKeys.contains(orphErrSession.sessionKey))
        let orphErrNotch = NotchWingSessionSnapshot.make(session: orphErrSession, orphanDelegation: orphErrRes.orphanBySessionKey[orphErrSession.sessionKey], workspace: "o", isDoneUnseen: false)
        #expect(orphErrNotch.alertCandidates.first?.reason == .parentError)

        // Same round waiting -> stalled -> error produces the SAME acoustic key (no double-chime!) while R1 -> R2 chimes!
        var escFilter = BoundedAcousticDelegationFilter()
        var escTrigger = AcousticTriggerState()
        _ = escTrigger.update(waitingIds: [], doneUnseenIds: [], hasCompletedInitialScan: true)
        let mEscWait = Self.makeManifest(jobId: "j-esc", parentId: "agy-A", childThreadId: "tid-esc", childPid: 510, round: 1, state: .running, startedAtSec: t - 10, lastEventAtSec: t)
        let cEscWait = SessionInfo(pid: 510, sessionId: "tid-esc", cwd: "/repo/a", status: .waiting, waitingFor: "tool", startedAt: (t - 10) * 1000, updatedAt: t * 1000, source: .codex)
        let rEsc1 = SessionLogic.reconcileDelegationsDetailed(sessions: [pA, cEscWait], manifests: [mEscWait], alivePids: [100, 510], authorizedOrphanSources: [.codex], now: t)
        #expect(escTrigger.update(waitingIds: escFilter.stabilizeWaitingIds(resolution: rEsc1, now: t), doneUnseenIds: [], hasCompletedInitialScan: true) == .waitingPing)
        let mEscErr = Self.makeManifest(jobId: "j-esc", parentId: "agy-A", childThreadId: "tid-esc", childPid: nil, round: 1, state: .failed, startedAtSec: t - 10, endedAtSec: t + 5, errorSummary: "crash")
        let rEsc2 = SessionLogic.reconcileDelegationsDetailed(sessions: [pA], manifests: [mEscErr], alivePids: [100], authorizedOrphanSources: [.codex], now: t + 5)
        #expect(escTrigger.update(waitingIds: escFilter.stabilizeWaitingIds(resolution: rEsc2, now: t + 5), doneUnseenIds: [], hasCompletedInitialScan: true) == nil)
        let mEscR2 = Self.makeManifest(jobId: "j-esc", parentId: "agy-A", childThreadId: "tid-esc", childPid: nil, round: 2, state: .needParentInput, startedAtSec: t + 10, endedAtSec: t + 12)
        let rEsc3 = SessionLogic.reconcileDelegationsDetailed(sessions: [pA], manifests: [mEscR2], alivePids: [100], authorizedOrphanSources: [.codex], now: t + 12)
        #expect(escTrigger.update(waitingIds: escFilter.stabilizeWaitingIds(resolution: rEsc3, now: t + 12), doneUnseenIds: [], hasCompletedInitialScan: true) == .waitingPing)

        // 7. R2 P1-6: RadarNode keeps rejected cyclic/multi-hop parent nil AND latestDelegations rejects pure-root conflict & R2 conflict without reviving R1
        let cycA = SessionInfo(pid: 1, sessionId: "cyc-A", cwd: "/repo", status: .busy, parentSessionId: "cyc-B", source: .antigravity, delegationJobId: "j-ca", delegationRound: 1)
        let cycB = SessionInfo(pid: 2, sessionId: "cyc-B", cwd: "/repo", status: .busy, parentSessionId: "cyc-A", source: .antigravity, delegationJobId: "j-cb", delegationRound: 1)
        let cycLayout = InstrumentMath.buildSessionRadarLayout(sessions: [cycA, cycB], labels: [:])
        #expect(cycLayout.nodes.allSatisfy { $0.parentSessionKey == nil && $0.delegationKey == nil && $0.parentNodePos == nil })

        let mPureRoot1 = Self.makeManifest(jobId: "j-proot", parentId: nil, rootId: "root-A", round: 1, state: .running, startedAtSec: t - 10, lastEventAtSec: t)
        let mPureRoot2 = Self.makeManifest(jobId: "j-proot", parentId: nil, rootId: "root-B", round: 1, state: .running, startedAtSec: t - 10, lastEventAtSec: t)
        #expect(SessionLogic.latestDelegations([mPureRoot1, mPureRoot2]).isEmpty)

        let mR1Good = Self.makeManifest(jobId: "j-no-revive", parentId: "agy-A", round: 1, state: .done, startedAtSec: t - 50, endedAtSec: t - 30)
        let mR2ConfA = Self.makeManifest(jobId: "j-no-revive", parentId: "agy-A", round: 2, state: .running, startedAtSec: t - 20, lastEventAtSec: t)
        let mR2ConfB = Self.makeManifest(jobId: "j-no-revive", parentId: "agy-B", round: 2, state: .running, startedAtSec: t - 20, lastEventAtSec: t)
        #expect(SessionLogic.latestDelegations([mR1Good, mR2ConfA, mR2ConfB]).isEmpty)
    }

    @Test("Stage 2 R3: Shared navigation gate cancels delayed standalone replay, unrelated source toggle never upgrades synthetic T to matchedLive, labels & TPS reset cleanly, and nested+direct thread T2 builds one track in both orders")
    func stage2R3SignoffCounterexampleProofs() throws {
        let t = Self.baseEpoch

        // 1. R3 P0-1: Delayed standalone replay callback A after user opens B (or returns to Live via Notch) MUST NOT fire!
        var navGate = ReplayNavigationGate()
        var replayStore = ReplayStoreState()
        var deckMode: SessionDeckMode = .live
        var onVerifiedOpenACalled = false
        let dkA = DelegationKey(childSource: .codex, jobId: "j-A", round: 1)
        let dkB = DelegationKey(childSource: .codex, jobId: "j-B", round: 1)
        let ticketA = navGate.beginRequest()
        // Before A's background probe returns, user opens combined replay for B!
        navGate.invalidate()
        deckMode = .blackBox
        _ = ReplayStoreMachine.reduce(&replayStore, event: .openForDelegation(
            target: ReplayDelegationTarget(delegationKey: dkB, primaryMissionId: "agy-B"),
            force: true,
            now: Date(timeIntervalSince1970: t)
        ))
        // Now delayed A callback arrives with playable == true: gate MUST reject it cleanly!
        if navGate.isCurrent(generation: ticketA.generation, authEpoch: ticketA.authEpoch) {
            onVerifiedOpenACalled = true
            _ = ReplayStoreMachine.reduce(&replayStore, event: .openStrictMission(missionId: "cdx:tid-A", delegationKey: dkA, force: true, now: Date(timeIntervalSince1970: t + 1)))
        }
        #expect(!onVerifiedOpenACalled)
        #expect(deckMode == .blackBox)
        #expect(replayStore.selectedMissionId == "agy-B")
        #expect(replayStore.activeDelegationTarget?.delegationKey == dkB)

        // Also test Notch returning to Live cancels a pending standalone request
        let ticketA2 = navGate.beginRequest()
        navGate.invalidate() // Notch reveal -> Live
        deckMode = .live
        #expect(!navGate.isCurrent(generation: ticketA2.generation, authEpoch: ticketA2.authEpoch))
        #expect(deckMode == .live)

        // And source authorization epoch change cancels any in-flight request
        let ticketA3 = navGate.beginRequest()
        navGate.invalidate(authEpoch: 1)
        #expect(!navGate.isCurrent(generation: ticketA3.generation, authEpoch: ticketA3.authEpoch))

        // 2. R3 P0-2: Disabling unrelated source (Claude) while Codex child T is synthetic (sessionId == manifest.childThreadId "T")
        // MUST keep T `.syntheticActive` and `!canFocusInteractiveSession`, NEVER promoting T to `.matchedLive`!
        let pAGY = Self.makeSession(pid: 100, id: "agy-parent", cwd: "/repo/agy", status: .busy, source: .antigravity, updatedAtSec: t)
        let realClaude = Self.makeSession(pid: 200, id: "cc-live", cwd: "/repo/claude-only", status: .busy, source: .claudeCode, updatedAtSec: t)
        let mSynthT = Self.makeManifest(
            jobId: "j-synth-T", parentId: "agy-parent", childSource: .codex,
            childThreadId: "T", childPid: 505, supervisorPid: 504,
            repoRoot: "/repo/agy", workDir: "/repo/agy", isWorktree: false,
            round: 1, state: .running, startedAtSec: t - 20, lastEventAtSec: t - 1
        )
        let rawScanned = [pAGY, realClaude]
        let resAllEnabled = SessionLogic.reconcileDelegationsDetailed(
            sessions: rawScanned, manifests: [mSynthT], alivePids: [100, 200, 505],
            authorizedOrphanSources: [.codex, .claudeCode], now: t
        )
        let synthKeyT = SessionKey(source: .codex, rawId: "T")
        let itemBefore = try #require(resAllEnabled.itemByKey[DelegationKey(childSource: .codex, jobId: "j-synth-T", round: 1)])
        #expect(itemBefore.kind == .syntheticActive)
        #expect(resAllEnabled.syntheticSessionKeys.contains(synthKeyT))
        #expect(!resAllEnabled.observedSessionKeys.contains(synthKeyT))
        let synthSessionBefore = try #require(resAllEnabled.sessions.first { $0.sessionKey == synthKeyT })
        #expect(!SessionLogic.canFocusInteractiveSession(session: synthSessionBefore, resolution: resAllEnabled, hasInteractiveTarget: true, enabledSources: [.antigravity, .codex, .claudeCode]))

        // Disable Claude (keeping Codex enabled): test BOTH rawObservedSessions path AND resolution-only fallback path!
        for useRaw in [true, false] {
            let pruned = SessionLogic.pruneForDisabledSources(
                resolution: resAllEnabled,
                rawObservedSessions: useRaw ? rawScanned : nil,
                manifests: [mSynthT],
                alivePids: [100, 200, 505],
                allowedSources: [.antigravity, .codex],
                now: t
            )
            #expect(!pruned.sessions.contains(where: { $0.source == .claudeCode }))
            let itemAfter = try #require(pruned.itemByKey[DelegationKey(childSource: .codex, jobId: "j-synth-T", round: 1)])
            #expect(itemAfter.kind == .syntheticActive)
            #expect(pruned.syntheticSessionKeys.contains(synthKeyT))
            #expect(!pruned.observedSessionKeys.contains(synthKeyT))
            let synthSessionAfter = try #require(pruned.sessions.first { $0.sessionKey == synthKeyT })
            #expect(!SessionLogic.canFocusInteractiveSession(session: synthSessionAfter, resolution: pruned, hasInteractiveTarget: true, enabledSources: [.antigravity, .codex]))
        }

        // 3. R3 P1-1: Immediate label prune strips disabled-source cwds, AND LiveTPSTracker.reset() prevents Codex TPS peak from resurfacing on next AGY scan!
        let allLabels = ["/repo/agy": "agy", "/repo/claude-only": "claude-only"]
        let prunedClaude = SessionLogic.pruneForDisabledSources(
            resolution: resAllEnabled, rawObservedSessions: rawScanned, manifests: [mSynthT],
            alivePids: [100, 200, 505], allowedSources: [.antigravity, .codex], now: t
        )
        let prunedLabels = SessionLogic.pruneWorkspaceLabels(allLabels, for: prunedClaude.sessions)
        #expect(prunedLabels["/repo/agy"] == "agy")
        #expect(prunedLabels["/repo/claude-only"] == nil)

        var tpsTracker = LiveTPSTracker()
        let agySamples = [
            OutputTokenSample(stepIndex: 1, timestamp: t - 10, outputTokens: 150, durationSeconds: 10.0),
            OutputTokenSample(stepIndex: 2, timestamp: t, outputTokens: 150, durationSeconds: 10.0),
        ]
        let codexHighSamples = [
            OutputTokenSample(stepIndex: 1, timestamp: t - 5, outputTokens: 900, durationSeconds: 5.0),
            OutputTokenSample(stepIndex: 2, timestamp: t, outputTokens: 900, durationSeconds: 5.0),
        ]
        let mixedSnap = tpsTracker.update(
            busySessionIds: ["agy-parent", "codex\u{001F}cdx-1"],
            samplesBySession: ["agy-parent": agySamples, "codex\u{001F}cdx-1": codexHighSamples],
            now: t
        )
        #expect(mixedSnap.peakTPS >= 150.0)
        // Disabling Codex resets aggregate tracker on scan queue; next AGY-only frame MUST NOT carry Codex's 180 tok/s peak!
        tpsTracker.reset()
        let nextAgyOnlySnap = tpsTracker.update(
            busySessionIds: ["agy-parent"],
            samplesBySession: ["agy-parent": agySamples],
            now: t + 2
        )
        #expect(nextAgyOnlySnap.sparkline.count == 1)
        #expect(nextAgyOnlySnap.peakTPS < 40.0)
        #expect(nextAgyOnlySnap.perSessionTPS["codex\u{001F}cdx-1"] == nil)

        // 4. R3 P1-2: Real thread T2 appearing BOTH as a nested descendant of T1 AND as a directly delegated manifest
        // MUST allocate exactly ONE track `cdx:T2` with measured steps & all beams targeting `cdx:T2` in BOTH orders!
        let parentMeta = ReplayMissionMeta(conversationId: "agy-root", title: "Root", workspaceLabel: "repo")
        let parentBase = ReplayLogic.buildTimeline(meta: parentMeta, rootSteps: [
            ReplayRawStep(stepIndex: 0, timestamp: t, type: "USER_INPUT", status: "DONE"),
            ReplayRawStep(stepIndex: 1, timestamp: t + 100, type: "PLANNER_RESPONSE", status: "DONE", outputTokens: 100),
        ], children: [], boardEvents: [])
        let respT1 = CodexResponseKey(lo: 111, hi: 222)
        let respT2 = CodexResponseKey(lo: 333, hi: 444)
        var sT1 = ReplayRawStep(stepIndex: 0, timestamp: t + 12, type: "PLANNER_RESPONSE", status: "DONE", model: "gpt-5.4", inputTokens: 400, outputTokens: 120)
        sT1.responseKey = respT1
        var sT2 = ReplayRawStep(stepIndex: 0, timestamp: t + 22, type: "PLANNER_RESPONSE", status: "DONE", model: "gpt-5.4", inputTokens: 600, outputTokens: 200)
        sT2.responseKey = respT2
        let stepsT1 = [sT1]
        let stepsT2 = [sT2]
        let nestedChildT2 = ReplayChildInput(
            conversationId: "cdx:T2", name: "CDX · 1", roleLabel: "Codex",
            kind: .subagent, parentId: "cdx:T1", depth: 1, steps: stepsT2, source: .codex
        )

        for t1First in [true, false] {
            let mT1 = Self.makeManifest(
                jobId: "j-T1", parentId: "agy-root", rootId: "agy-root",
                childSource: .codex, childThreadId: "T1", round: 1, state: .done,
                startedAtSec: t + (t1First ? 10 : 25), endedAtSec: t + 60
            )
            let mT2 = Self.makeManifest(
                jobId: "j-T2", parentId: "agy-root", rootId: "agy-root",
                childSource: .codex, childThreadId: "T2", round: 1, state: .done,
                startedAtSec: t + (t1First ? 20 : 10), endedAtSec: t + 60
            )
            let merged = ReplayLogic.mergeDelegatedTracks(
                into: parentBase,
                parentOriginTimestamp: t,
                parentRawTimestamps: [t, t + 100],
                delegatedTracks: [
                    ReplayDelegatedTrackInput(manifest: mT1, childOriginTimestamp: t + 12, parentTrackId: "agy-root", childRawSteps: stepsT1, descendants: [nestedChildT2]),
                    ReplayDelegatedTrackInput(manifest: mT2, childOriginTimestamp: t + 22, parentTrackId: "agy-root", childRawSteps: stepsT2),
                ]
            )
            let t2Tracks = merged.tracks.filter { $0.id == "cdx:T2" || $0.id.contains("j-T2") }
            #expect(t2Tracks.count == 1)
            let onlyT2 = try #require(t2Tracks.first)
            #expect(onlyT2.id == "cdx:T2")
            #expect(onlyT2.totalTokens == 800)
            #expect(!merged.tracks.contains { $0.id.hasPrefix("deleg-job:") })
            // Both direct dispatch beam (j-T2) AND nested spawn beam (cdx:T1 -> cdx:T2) point to `cdx:T2`!
            let directDispatchBeam = try #require(merged.beams.first { $0.delegationJobId == "j-T2" && $0.kind == .spawn })
            #expect(directDispatchBeam.toTrackId == "cdx:T2")
            let nestedSpawnBeam = try #require(merged.beams.first { $0.fromTrackId == "cdx:T1" && $0.kind == .spawn })
            #expect(nestedSpawnBeam.toTrackId == "cdx:T2")
            let focusT2 = try #require(ReplayLogic.resolveDelegationFocus(
                in: merged,
                target: ReplayDelegationTarget(delegationKey: DelegationKey(childSource: .codex, jobId: "j-T2", round: 1), primaryMissionId: "agy-root")
            ))
            #expect(focusT2.trackId == "cdx:T2")
        }

        // 5. R4 P1-2: Base timeline already containing native AGY child track T2 + direct delegation J
        // targeting (parentConversationId=R, childSource=.antigravity, childThreadId=T2) MUST reuse T2
        // (zero duplicate `deleg-job:antigravity:J` track) and point dispatch/return beams & focus at T2!
        let nativeChildT2 = ReplayChildInput(
            conversationId: "T2", name: "worker-T2", roleLabel: "Subagent",
            kind: .subagent, parentId: "agy-root", depth: 1,
            steps: [ReplayRawStep(stepIndex: 0, timestamp: t + 18, type: "PLANNER_RESPONSE", status: "DONE", outputTokens: 250)],
            source: .antigravity
        )
        let baseWithNativeT2 = ReplayLogic.buildTimeline(
            meta: parentMeta,
            rootSteps: [
                ReplayRawStep(stepIndex: 0, timestamp: t, type: "USER_INPUT", status: "DONE"),
                ReplayRawStep(stepIndex: 1, timestamp: t + 100, type: "PLANNER_RESPONSE", status: "DONE", outputTokens: 100),
            ],
            children: [nativeChildT2],
            boardEvents: []
        )
        let mDirectAGY = Self.makeManifest(
            jobId: "J-agy-reuse", parentId: "agy-root", rootId: "agy-root",
            childSource: .antigravity, childThreadId: "T2", round: 1, state: .done,
            startedAtSec: t + 15, endedAtSec: t + 45
        )
        let mergedReuse = ReplayLogic.mergeDelegatedTracks(
            into: baseWithNativeT2,
            parentOriginTimestamp: t,
            parentRawTimestamps: [t, t + 18, t + 100],
            delegatedTracks: [
                ReplayDelegatedTrackInput(manifest: mDirectAGY, parentTrackId: "agy-root"),
            ]
        )
        #expect(mergedReuse.tracks.count == 2)
        #expect(mergedReuse.tracks.filter { $0.id == "T2" }.count == 1)
        #expect(!mergedReuse.tracks.contains { $0.id.hasPrefix("deleg-job:") })
        let reuseDispatch = try #require(mergedReuse.beams.first { $0.delegationJobId == "J-agy-reuse" && $0.kind == .spawn })
        #expect(reuseDispatch.fromTrackId == "agy-root" && reuseDispatch.toTrackId == "T2")
        let reuseReturn = try #require(mergedReuse.beams.first { $0.delegationJobId == "J-agy-reuse" && $0.kind == .subagentMessage })
        #expect(reuseReturn.fromTrackId == "T2" && reuseReturn.toTrackId == "agy-root")
        let reuseFocus = try #require(ReplayLogic.resolveDelegationFocus(
            in: mergedReuse,
            target: ReplayDelegationTarget(delegationKey: DelegationKey(childSource: .antigravity, jobId: "J-agy-reuse", round: 1), primaryMissionId: "agy-root")
        ))
        #expect(reuseFocus.trackId == "T2")
    }
}

extension DelegationCollaborationTests {
    @Test("M4 manifest additions are optional, scanner-bound and preserved through reconciliation")
    func appServerFields() throws {
        let old = try #require(SessionLogic.parseDelegationManifest(data: Data(#"{"jobId":"old","timings":null,"manifestDir":"/bad"}"#.utf8)))
        #expect(old.backend == nil && old.timings == nil && old.activeTurnId == nil)
        #expect(!old.managedWorktree && old.manifestDir == nil && old.phase == nil)

        let data = Data(#"""
        {"schemaVersion":1,"jobId":"m4","parentConversationId":"parent","childThreadId":"thread-123",
         "state":"running","childPid":2002,"harness":"agy2codex","backend":"app-server",
         "phase":"editing_files","activeTurnId":"turn-1","controlSocketPath":"/no-access",
         "managedWorktree":true,"jobDir":"/untrusted","manifestDir":"/wrong",
         "timings":{"spawnedAt":"2026-06-01T00:00:00Z","initializedAt":"2026-06-01T00:00:01Z",
         "threadReadyAt":"2026-06-01T00:00:02Z","turnStartedAt":"2026-06-01T00:00:03Z",
         "firstEventAt":"2026-06-01T00:00:04Z","turnCompletedAt":"2026-06-01T00:00:05Z",
         "finalizedAt":"2026-06-01T00:00:06Z"}}
        """#.utf8)
        let record = try #require(SessionLogic.parseDelegationManifestJSON(data, expectedFilename: "m4.json", manifestDir: "/trusted"))
        let times = try #require(record.timings)
        let dates = [times.spawnedAt, times.initializedAt, times.threadReadyAt, times.turnStartedAt,
                     times.firstEventAt, times.turnCompletedAt, times.finalizedAt]
        let start = try #require(times.spawnedAt)
        #expect(dates.compactMap { $0?.timeIntervalSince(start) } == [0,1,2,3,4,5,6])
        let resolution = SessionLogic.reconcileDelegationsDetailed(
            sessions: [Self.makeSession(id: "parent")], manifests: [record], alivePids: [1001,2002],
            authorizedOrphanSources: [], now: Self.baseEpoch)
        let item = try #require(resolution.itemByKey.values.first)
        #expect(item.backend == "app-server" && item.phase == "editing_files" && item.phaseCue == "EDIT")
        #expect(item.activeTurnId == "turn-1" && item.controlSocketPath == "/no-access")
        #expect(item.managedWorktree && item.jobDir == "/untrusted" && item.manifestDir == "/trusted")
        #expect(item.timings == times)
        #expect(item.rowAction(codexAvailable: true) == .codex)
        #expect(item.rowAction(codexAvailable: false) == .copy(.watch))
        let fingerprint = DelegationActionFingerprint(item: item, sourceAuthEpoch: 7)
        func launchURL(_ live: DelegationResolution, _ epoch: UInt64, _ allowed: Set<AgentSource>) -> URL? {
            SessionLogic.verifiedCodexThreadURL(key: item.key, fingerprint: fingerprint, currentResolution: live,
                                                 enabledSources: allowed, sourceAuthEpoch: epoch)
        }
        #expect(launchURL(resolution, 7, [.codex])?.absoluteString == "codex://threads/thread-123")
        #expect(launchURL(resolution, 7, [.antigravity]) == nil)
        #expect(launchURL(resolution, 8, [.codex]) == nil)
        let spaced = try #require(SessionLogic.parseDelegationManifest(data: Data(String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "thread-123", with: " thread-123 ").utf8)))
        let invalid = SessionLogic.reconcileDelegationsDetailed(
            sessions: [Self.makeSession(id: "parent")], manifests: [spaced], alivePids: [1001,2002],
            authorizedOrphanSources: [], now: Self.baseEpoch)
        #expect(launchURL(invalid, 7, [.codex]) == nil)
        for action in [LiveCopyAction.watch, .steer] {
            let command = try #require(SessionLogic.resolvedCopyCommand(for: item, action: action))
            #expect(SessionLogic.verifyDelegationCopyAction(expected: item, action: action, currentResolution: resolution,
                                                             enabledSources: [.codex]) == .verifiedCopy(command: command))
        }
        let changed = try #require(SessionLogic.parseDelegationManifest(data: Data(String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "turn-1", with: "turn-2").utf8)))
        let next = SessionLogic.reconcileDelegationsDetailed(
            sessions: [Self.makeSession(id: "parent")], manifests: [changed], alivePids: [1001,2002],
            authorizedOrphanSources: [], now: Self.baseEpoch)
        #expect(launchURL(next, 7, [.codex]) == nil)
        #expect(SessionLogic.verifyDelegationCopyAction(expected: item, action: .steer, currentResolution: next,
                                                       enabledSources: [.codex]) == .stale(reason: "taskUpdated"))
    }

    @Test("M4 commands and deep links reject unsafe or synthetic identities")
    func appServerBuilders() {
        let uuid = "019c6e27-e55b-73d1-87d8-4e01f1f75043"
        #expect(SessionLogic.buildCodexThreadDeepLink(threadId: uuid)?.absoluteString == "codex://threads/" + uuid)
        #expect(SessionLogic.buildCodexThreadDeepLink(threadId: nil) == nil)
        #expect(SessionLogic.buildCodexThreadDeepLink(threadId: "abcD_0.-") != nil)
        #expect(SessionLogic.buildCodexThreadDeepLink(threadId: String(repeating: "a", count: 128)) != nil)
        #expect(SessionLogic.buildWatchCommand(jobId: "job-123", harness: "agy2codex") == "agy2codex watch job-123")
        #expect(SessionLogic.buildSteerCommand(jobId: "job-123", harness: "agy2codex") == "agy2codex steer job-123 --message \"\"")
        for harness in [nil, "other", "delegate-codex", "agy2codex "] {
            #expect(SessionLogic.buildWatchCommand(jobId: uuid, harness: harness) == nil)
            #expect(SessionLogic.buildSteerCommand(jobId: uuid, harness: harness) == nil)
        }
        for id in ["", "../escape", uuid+"?foo=1", uuid+"#x", " "+uuid, uuid+"\n", uuid+"\0", uuid+"%2f",
                   uuid+";echo", uuid+"$(id)", uuid+"..x", uuid+":abc", uuid+"汉", String(repeating: "x", count: 129)] {
            #expect(SessionLogic.buildCodexThreadDeepLink(threadId: id) == nil)
            #expect(SessionLogic.buildWatchCommand(jobId: id, harness: "agy2codex") == nil)
            #expect(SessionLogic.buildSteerCommand(jobId: id, harness: "agy2codex") == nil)
        }
        for id in ["1234567", "proc-123", "codex-job-123", "cc-proc-123", "codex-proc-123"] {
            #expect(SessionLogic.buildCodexThreadDeepLink(threadId: id) == nil)
        }
    }

    @Test("M4 finalization suppresses stale heartbeat urgency for both matched and synthetic workers")
    func finalizationUrgency() throws {
        for matched in [false, true] {
            for phase in ["thinking", "finalizing"] {
                let stale = Self.baseEpoch - 300
                var sessions = [Self.makeSession(id: "parent")]
                if matched { sessions.append(Self.makeSession(pid: 2002, id: "thread-123", source: .codex, updatedAtSec: stale)) }
                let m = DelegationManifestRecord(jobId: "m4", parentConversationId: "parent", childThreadId: "thread-123",
                    childPid: 2002, state: .running, lastEventAt: Date(timeIntervalSince1970: stale), phase: phase)
                let result = SessionLogic.reconcileDelegationsDetailed(sessions: sessions, manifests: [m],
                    alivePids: [1001,2002], authorizedOrphanSources: [], now: Self.baseEpoch)
                let item = try #require(result.itemByKey.values.first)
                #expect(item.urgency == (phase == "thinking" ? .stalled : .none))
                #expect(item.phaseCue == (phase == "thinking" ? "THINK" : "FINAL"))
            }
        }
    }

    @Test("M4 tail filters noise, rounds, partial lines and secret payloads, preserving structured summaries")
    func streamPreview() throws {
        let data = Data(#"""
        truncated"}}
        {"type":"turn.failed","round":1}
        {"type":"item.completed","round":2,"ts":"2026-06-01T00:00:00Z","item":{"type":"commandExecution","command":"swift test"}}
        {"type":"turn/moderationMetadata"}
        {"type":"thread/tokenUsage/updated"}
        {"type":"account/rateLimits/updated"}
        {"type":"thread/readState/changed"}
        {"type":"item.completed","item":{"type":"file_change","changes":[{"path":"Sources/Main.swift"}]}}
        {"type":"agent_message.delta","delta":"ignore"}
        {"type":"item.completed","item":{"type":"agentMessage","text":"ok\u0000\u001b\n   ready"}}
        {"type":"steer","message":"private instruction"}
        {"type":"turn.plan.updated","plan":[{"step":"check tests"}]}
        {"type":"turn.completed"}
        {"type":"item.started"
        """#.utf8)
        let all = SessionLogic.parseDelegationStreamTail(data: data, maxEntries: 20, round: 2)
        #expect(all.map(\.kind) == [.command, .fileChange, .agent, .steer, .plan, .status])
        try #require(all.count == 6)
        #expect(all[0].timestamp != nil && all[0].summary.contains("swift test"))
        #expect(all[1].summary == "Main.swift")
        #expect(all[2].summary == "ok ready")
        #expect(!all[3].summary.contains("private"))
        #expect(SessionLogic.parseDelegationStreamTail(data: data).count == 5)
        #expect(SessionLogic.parseDelegationStreamTail(data: data, maxEntries: 2).map(\.kind) == [.plan, .status])
        #expect(SessionLogic.parseDelegationStreamTail(data: data, maxEntries: 0).isEmpty)
    }

    @Test("M4 delta-only fallback joins adjacent fragments per kind and item, with bounded summaries")
    func streamDeltas() {
        let data = Data(#"""
        {"type":"agent_message.delta","itemId":"a","delta":"hello "}
        {"type":"agent_message.delta","itemId":"a","delta":"world"}
        {"type":"agent_message.delta","itemId":"b","delta":"next Bearer abc"}
        {"type":"reasoning.delta","delta":"long enough for truncation long enough for truncation long enough for truncation long enough for truncation"}
        """#.utf8)
        let results = SessionLogic.parseDelegationStreamTail(data: data)
        #expect(results.map(\.kind) == [.agent, .agent, .reasoning])
        #expect(results.first?.summary == "hello world")
        #expect(results.dropFirst().first?.summary == "next")
        #expect((results.last?.summary.count ?? 100) <= 88)
        #expect(!results.contains { $0.summary.contains("abc") })
    }
}
