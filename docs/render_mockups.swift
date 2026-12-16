// Render real SwiftUI views to PNGs with synthetic data via ImageRenderer —
// pixel-faithful to the live AGY // TELEMETRY V2 UI. Mock data only.
import SwiftUI
import AppKit

// ── Antigravity logo wrapper using AGYLogo's optically-centered rect path ──
private struct DemoAGYLogoShape: Shape {
    func path(in rect: CGRect) -> SwiftUI.Path {
        AGYLogo.swiftUIPath(in: rect)
    }
}

// ── synthetic data builders ──
func m(_ id: String, _ name: String, _ cost: Double, _ msgs: Int,
       _ i: Int, _ o: Int, _ cr: Int, _ cw: Int = 0) -> ModelUsage {
    ModelUsage(id: id, name: name, cost: cost, messages: msgs,
               inputTokens: i, outputTokens: o, cacheRead: cr, cacheWrite: cw)
}

func period(_ scale: Double) -> PeriodUsage {
    let models = [
        m("carbon",   "Carbon",   108.6 * scale, max(1, Int(390 * scale)), Int(9_200_000 * scale), Int(510_000 * scale), Int(64_200_000 * scale)),
        m("argon",    "Argon",     24.2 * scale, max(1, Int(112 * scale)), Int(2_250_000 * scale), Int(145_000 * scale), Int(12_800_000 * scale)),
        m("neon",     "Neon",      31.4 * scale, max(1, Int(148 * scale)), Int(2_850_000 * scale), Int(210_000 * scale), Int(16_400_000 * scale)),
        m("hydrogen", "Hydrogen",  56.8 * scale, max(1, Int(135 * scale)), Int(3_200_000 * scale), Int(310_000 * scale), Int(24_600_000 * scale)),
        m("flash",    "Flash",      4.2 * scale, max(1, Int(164 * scale)), Int(2_400_000 * scale), Int(140_000 * scale), Int(9_800_000 * scale)),
        m("claude",   "Claude",    34.8 * scale, max(1, Int(118 * scale)), Int(2_100_000 * scale), Int(190_000 * scale), Int(18_500_000 * scale)),
    ]
    let cost = models.reduce(0) { $0 + $1.cost }
    let msgs = models.reduce(0) { $0 + $1.messages }
    let tk = models.reduce(0) { $0 + $1.totalTokens }
    let workspaces = [
        WorkspaceUsage(name: "AGYMonitor", cost: cost * 0.62, tokens: Int(Double(tk) * 0.60), sessions: max(1, Int(14 * scale))),
        WorkspaceUsage(name: "hyperframes", cost: cost * 0.25, tokens: Int(Double(tk) * 0.26), sessions: max(1, Int(8 * scale))),
        WorkspaceUsage(name: "mia", cost: cost * 0.13, tokens: Int(Double(tk) * 0.14), sessions: max(1, Int(5 * scale))),
    ]
    return PeriodUsage(
        cost: cost, models: models, totalMessages: msgs, totalTokens: tk,
        cacheCliffs: max(1, Int(14 * scale)), cacheCliffCost: 11.42 * scale, workspaces: workspaces
    )
}

func dailyMock(year: Int, month: Int) -> [DailyUsage] {
    let vals: [Double] = [4, 7, 15, 42, 19, 11, 28, 165, 138, 192, 98, 84, 224, 248, 210, 56, 132, 74,
                          96, 52, 34, 41, 29, 48, 24, 33, 118, 176, 129, 38, 154]
    let cal = Calendar(identifier: .gregorian)
    let comps = DateComponents(year: year, month: month, day: 1)
    let daysInMonth = cal.date(from: comps).flatMap { cal.range(of: .day, in: .month, for: $0)?.count } ?? 30
    return (0..<min(vals.count, daysInMonth)).map { i in
        let v = vals[i]
        func tk(_ s: Double) -> (Int, Int, Int) {
            (Int(v * s * 6_500), Int(v * s * 1_200), Int(v * s * 520_000))
        }
        let c = tk(0.42), a = tk(0.09), n = tk(0.13), h = tk(0.21), fl = tk(0.03), cl = tk(0.12)
        let mm = [
            m("carbon",   "Carbon",   v * 0.42, 0, c.0,  c.1,  c.2),
            m("argon",    "Argon",    v * 0.09, 0, a.0,  a.1,  a.2),
            m("neon",     "Neon",     v * 0.13, 0, n.0,  n.1,  n.2),
            m("hydrogen", "Hydrogen", v * 0.21, 0, h.0,  h.1,  h.2),
            m("flash",    "Flash",    v * 0.03, 0, fl.0, fl.1, fl.2),
            m("claude",   "Claude",   v * 0.12, 0, cl.0, cl.1, cl.2),
        ]
        let tot = mm.reduce(0) { $0 + $1.totalTokens }
        let cliffs = (i % 4 == 0) ? 2 : (i % 3 == 0 ? 1 : 0)
        return DailyUsage(dateString: String(format: "%04d-%02d-%02d", year, month, i + 1),
                          day: i + 1, cost: v, totalTokens: tot, models: mm,
                          cacheCliffs: cliffs, cacheCliffCost: Double(cliffs) * 0.85)
    }
}

func iv(_ sh: Double, _ eh: Double, _ model: String?) -> ActiveInterval {
    ActiveInterval(startSec: Int(sh * 3600), endSec: Int(eh * 3600), model: model)
}
func day(_ ivs: [ActiveInterval]) -> DayTimeUsage {
    DayTimeUsage(intervals: ivs, totalSeconds: ivs.reduce(0) { $0 + $1.durationSeconds })
}

func dayKey(_ d: Date) -> String {
    let c = Calendar(identifier: .gregorian)
    let p = c.dateComponents([.year, .month, .day], from: d)
    return String(format: "%04d-%02d-%02d", p.year!, p.month!, p.day!)
}

func timeMock() -> (TimeData, [String: Int]) {
    let cal = Calendar(identifier: .gregorian)
    let today = Date()
    let wd = cal.component(.weekday, from: today)
    let backToMon = (wd + 5) % 7
    let monday = cal.date(byAdding: .day, value: -backToMon, to: today)!
    let C = "carbon", A = "argon", N = "neon", H = "hydrogen", F = "flash", CL = "claude"
    let patterns: [[ActiveInterval]] = [
        [iv(9.2, 10.4, C), iv(10.8, 12.2, N), iv(14.1, 16.4, C), iv(21.0, 22.3, CL)],
        [iv(8.9, 9.4, F), iv(9.7, 12.5, C), iv(13.6, 14.3, A), iv(15.0, 18.0, H), iv(20.4, 21.2, N)],
        [iv(10.0, 10.6, A), iv(11.1, 13.0, C), iv(14.2, 17.6, H), iv(21.8, 23.0, CL)],
        [iv(9.1, 9.5, F), iv(9.8, 12.1, C), iv(13.1, 13.7, N), iv(14.3, 18.8, C)],
        [iv(8.6, 9.2, CL), iv(9.5, 11.7, H), iv(13.2, 16.9, C), iv(17.3, 17.9, F), iv(21.4, 23.2, N)],
        [iv(10.8, 12.4, C), iv(15.2, 16.3, H)],
        [iv(19.8, 20.5, A), iv(21.0, 22.7, C)],
    ]
    var days: [String: DayTimeUsage] = [:]
    for i in 0..<7 {
        let d = cal.date(byAdding: .day, value: i, to: monday)!
        days[dayKey(d)] = day(patterns[i])
    }
    let comps = cal.dateComponents([.year, .month], from: today)
    let monthStart = cal.date(from: comps)!
    let range = cal.range(of: .day, in: .month, for: today)!
    for dnum in range {
        let d = cal.date(byAdding: .day, value: dnum - 1, to: monthStart)!
        let k = dayKey(d)
        if days[k] == nil {
            let r = Double((dnum * 37) % 11) / 11.0
            if r > 0.3 {
                days[k] = day([iv(9 + r * 2, 11 + r * 4, C), iv(15 + r, 16 + r * 2, r > 0.65 ? H : CL)])
            }
        }
    }
    var year: [String: Int] = [:]
    let y = comps.year!
    for mo in 1...12 {
        let mc = DateComponents(year: y, month: mo)
        let md = cal.date(from: mc)!
        let mr = cal.range(of: .day, in: .month, for: md)!
        for dnum in mr {
            let d = cal.date(from: DateComponents(year: y, month: mo, day: dnum))!
            if d > today { continue }
            let weekday = cal.component(.weekday, from: d)
            let weekend = (weekday == 1 || weekday == 7)
            let base = 0.22 + 0.68 * (Double(mo) / 12.0)
            let noise = Double((dnum * 53 + mo * 17) % 100) / 100.0
            var hrs = base * noise * (weekend ? 0.4 : 1.0) * 8
            if mo < 4 { hrs *= 0.35 }
            year[dayKey(d)] = Int(hrs * 3600)
        }
    }
    return (TimeData(gapMinutes: 10, days: days), year)
}

func sess(_ pid: Int, _ id: String, _ cwd: String, _ status: SessionStatus,
          waitingFor: String? = nil, waitingToolName: String? = nil,
          hasError: Bool = false, faultReason: String? = nil, swarmWorkerCount: Int = 0,
          agoSec: Double, entrypoint: String = "cli",
          parentSessionId: String? = nil) -> SessionInfo {
    let now = Date().timeIntervalSince1970 * 1000
    return SessionInfo(pid: pid, sessionId: id, cwd: cwd, status: status,
                       waitingFor: waitingFor, startedAt: now - agoSec * 1000 - 7_200_000,
                       updatedAt: now - agoSec * 1000, statusUpdatedAt: now - agoSec * 1000,
                       version: "1.5.9", kind: nil, entrypoint: entrypoint,
                       isInternal: parentSessionId != nil, parentSessionId: parentSessionId,
                       waitingToolName: waitingToolName, hasError: hasError,
                       faultReason: faultReason, swarmWorkerCount: swarmWorkerCount)
}

@MainActor
func makeDemoLiveSnapshot() -> LiveSessionSnapshot {
    let nowDate = Date()
    let nowMs = nowDate.timeIntervalSince1970 * 1000
    let agym = "/Users/lijiakun/Developer/AGYMonitor"
    let mia  = "/Users/lijiakun/Developer/mia"
    let hf   = "/Users/lijiakun/Developer/hyperframes"

    let parentKey = SessionKey(source: .antigravity, rawId: "a1aa0001-0000-0000-0000-000000000001")
    let childKey = SessionKey(source: .codex, rawId: "019cf5a1-cdx-run-0001")
    let drainingKey = SessionKey(source: .codex, rawId: "019cf5a1-cdx-drain-0002")
    let hfWaitKey = SessionKey(source: .antigravity, rawId: "b2bb0001-0000-0000-0000-000000000001")
    let hfErrKey = SessionKey(source: .antigravity, rawId: "b2bb0002-0000-0000-0000-000000000002")
    let miaClaudeKey = SessionKey(source: .claudeCode, rawId: "c3cc0001-0000-0000-0000-000000000001")

    let rawSessions: [SessionInfo] = [
        SessionInfo(
            pid: 6101, sessionId: parentKey.rawId, cwd: agym, status: .busy,
            waitingFor: nil, startedAt: nowMs - 7_200_000, updatedAt: nowMs - 12_000, statusUpdatedAt: nowMs - 12_000,
            version: "1.6.0", kind: "cli", entrypoint: "cli", isInternal: false, parentSessionId: nil,
            swarmWorkerCount: 2, source: .antigravity,
            liveActivity: "Orchestrating Stage 2 Live & Replay verification"
        ),
        SessionInfo(
            pid: 6108, sessionId: childKey.rawId, cwd: agym, status: .busy,
            waitingFor: nil, startedAt: nowMs - 240_000, updatedAt: nowMs - 4_000, statusUpdatedAt: nowMs - 4_000,
            version: "0.42.0", kind: "codex-exec", entrypoint: "codex", isInternal: false, parentSessionId: nil,
            source: .codex, liveActivity: "Edit Views_InstrumentSession.swift"
        ),
        SessionInfo(
            pid: 6109, sessionId: drainingKey.rawId, cwd: agym, status: .idle,
            waitingFor: nil, startedAt: nowMs - 300_000, updatedAt: nowMs - 8_000, statusUpdatedAt: nowMs - 8_000,
            version: "0.42.0", kind: "codex-exec", entrypoint: "codex", isInternal: false, parentSessionId: nil,
            source: .codex, liveActivity: "Completed lint check"
        ),
        SessionInfo(
            pid: 6201, sessionId: hfWaitKey.rawId, cwd: hf, status: .waiting,
            waitingFor: "tool confirmation", startedAt: nowMs - 3_600_000, updatedAt: nowMs - 90_000, statusUpdatedAt: nowMs - 90_000,
            version: "1.6.0", kind: "cli", entrypoint: "cli", isInternal: false, parentSessionId: nil,
            waitingToolName: "run_command", source: .antigravity
        ),
        SessionInfo(
            pid: 6202, sessionId: hfErrKey.rawId, cwd: hf, status: .idle,
            waitingFor: nil, startedAt: nowMs - 4_200_000, updatedAt: nowMs - 600_000, statusUpdatedAt: nowMs - 600_000,
            version: "1.6.0", kind: "desktop", entrypoint: "antigravity", isInternal: false, parentSessionId: nil,
            hasError: true, faultReason: "429 RATE LIMIT", source: .antigravity
        ),
        SessionInfo(
            pid: 6301, sessionId: miaClaudeKey.rawId, cwd: mia, status: .idle,
            waitingFor: nil, startedAt: nowMs - 1_800_000, updatedAt: nowMs - 300_000, statusUpdatedAt: nowMs - 300_000,
            version: "1.0.24", kind: "cli", entrypoint: "claude", isInternal: false, parentSessionId: nil,
            source: .claudeCode
        ),
    ]

    let manifests: [DelegationManifestRecord] = [
        DelegationManifestRecord(
            jobId: "ui-radar-fix",
            parentConversationId: parentKey.rawId,
            rootConversationId: parentKey.rawId,
            parentSource: .antigravity,
            childSource: .codex,
            childThreadId: childKey.rawId,
            childPid: 6108,
            workDir: agym,
            isWorktree: false,
            title: "Radar beacon hover isolation",
            model: "gpt-5.4",
            effort: "high",
            round: 1,
            state: .running,
            lastEventAt: nowDate.addingTimeInterval(-4),
            startedAt: nowDate.addingTimeInterval(-240),
            takeoverCommand: "agy2codex takeover ui-radar-fix",
            harness: "agy2codex"
        ),
        DelegationManifestRecord(
            jobId: "replay-verify",
            parentConversationId: parentKey.rawId,
            rootConversationId: parentKey.rawId,
            parentSource: .antigravity,
            childSource: .codex,
            childThreadId: "019cf5a1-cdx-wait-0003",
            workDir: agym,
            isWorktree: true,
            title: "Confirm synthetic replay badge wording",
            model: "gpt-5.4",
            effort: "medium",
            round: 2,
            state: .needParentInput,
            lastEventAt: nowDate.addingTimeInterval(-18),
            startedAt: nowDate.addingTimeInterval(-180),
            harness: "agy2codex"
        ),
        // Draining completed record within 30s teardown window (folded & quiet by contract)
        DelegationManifestRecord(
            jobId: "lint-pass",
            parentConversationId: parentKey.rawId,
            rootConversationId: parentKey.rawId,
            parentSource: .antigravity,
            childSource: .codex,
            childThreadId: drainingKey.rawId,
            childPid: 6109,
            workDir: agym,
            title: "Run Swift parity checks",
            round: 1,
            state: .done,
            lastEventAt: nowDate.addingTimeInterval(-8),
            startedAt: nowDate.addingTimeInterval(-300),
            endedAt: nowDate.addingTimeInterval(-8),
            harness: "agy2codex"
        ),
    ]

    let enabled: Set<AgentSource> = [.antigravity, .codex, .claudeCode]
    let resolution = SessionLogic.reconcileDelegationsDetailed(
        sessions: rawSessions,
        manifests: manifests,
        alivePids: [6101, 6108, 6109, 6201, 6202, 6301],
        authorizedOrphanSources: [.codex, .claudeCode],
        now: nowDate.timeIntervalSince1970
    )
    let ctxByKey: [SessionKey: SessionContextSnapshot] = [
        parentKey: SessionContextSnapshot.make(
            model: "gemini-4-carbon", usedTokens: 455_000, cacheHitRatio: 0.84,
            runtimeContextLimit: 512_000, lastPlannerTurnAt: nowDate.addingTimeInterval(-55), now: nowDate, compactionCount: 1),
        hfWaitKey: SessionContextSnapshot.make(
            model: "claude-opus-5-5-high", usedTokens: 690_000, cacheHitRatio: 0.72,
            runtimeContextLimit: 840_000, lastPlannerTurnAt: nowDate.addingTimeInterval(-225), now: nowDate),
        hfErrKey: SessionContextSnapshot.make(
            model: "gemini-4-hydrogen", usedTokens: 472_000, cacheHitRatio: 0.81,
            runtimeContextLimit: 512_000, lastPlannerTurnAt: nowDate.addingTimeInterval(-420), now: nowDate),
        miaClaudeKey: SessionContextSnapshot.make(
            model: "claude-sonnet-4-6", usedTokens: 165_000, cacheHitRatio: 0.88,
            runtimeContextLimit: 200_000, lastPlannerTurnAt: nowDate.addingTimeInterval(-40), now: nowDate),
    ]
    return LiveSessionSnapshot(
        revision: 1,
        scannedAt: nowDate.timeIntervalSince1970,
        resolution: resolution,
        labels: [agym: "AGYMonitor", mia: "mia", hf: "hyperframes"],
        targetsByKey: [:],
        titlesByKey: [
            parentKey: "Swarm coordinator: Multi-Harness Stage 2",
            hfWaitKey: "Launch film keyframe choreography",
            hfErrKey: "Deterministic GSAP seek adapter",
            miaClaudeKey: "Gemini 4 Carbon nutrition pipeline",
        ],
        instructionsByKey: [
            parentKey: "Orchestrating Stage 2 Live & Replay verification",
            hfWaitKey: "Confirm target aspect ratio and 60fps render preset before exporting",
            hfErrKey: "Audit frame-0 initial transforms across sub-compositions",
            miaClaudeKey: "Benchmark structured output latency across Carbon vs Flash",
        ],
        contextSnapshotsByKey: ctxByKey,
        doneUnseenKeys: [miaClaudeKey],
        enabledSources: enabled
    )
}

@MainActor
func populateSessions(_ s: UsageStore) {
    let agym = "/Users/lijiakun/Developer/AGYMonitor"
    let mia  = "/Users/lijiakun/Developer/mia"
    let hf   = "/Users/lijiakun/Developer/hyperframes"
    s.sessionStore.sessions = [
        sess(6101, "a1aa0001-0000-0000-0000-000000000001", agym, .busy, swarmWorkerCount: 5, agoSec: 38, entrypoint: "cli"),
        sess(6102, "a1aa0002-0000-0000-0000-000000000002", agym, .idle, agoSec: 5 * 60, entrypoint: "antigravity-ide",
             parentSessionId: "a1aa0001-0000-0000-0000-000000000001"),
        sess(6201, "b2bb0001-0000-0000-0000-000000000001", hf,   .waiting,
             waitingFor: "tool confirmation", waitingToolName: "run_command", agoSec: 2 * 60, entrypoint: "cli"),
        sess(6202, "b2bb0002-0000-0000-0000-000000000002", hf,   .idle,
             hasError: true, faultReason: "429 RATE LIMIT", agoSec: 44 * 60, entrypoint: "antigravity"),
        sess(6301, "c3cc0001-0000-0000-0000-000000000001", mia,  .idle, agoSec: 9 * 60, entrypoint: "cli"),
        sess(6302, "c3cc0002-0000-0000-0000-000000000002", mia,  .idle, agoSec: 2 * 3600, entrypoint: "antigravity-ide"),
    ]
    s.sessionStore.labels = [agym: "AGYMonitor", mia: "mia", hf: "hyperframes"]
    s.sessionStore.titles = [
        "a1aa0001-0000-0000-0000-000000000001": "Swarm coordinator: Deep Telemetry v2.2",
        "a1aa0002-0000-0000-0000-000000000002": "SQLite WAL immutable fallback",
        "b2bb0001-0000-0000-0000-000000000001": "Launch film keyframe choreography",
        "b2bb0002-0000-0000-0000-000000000002": "Deterministic GSAP seek adapter",
        "c3cc0001-0000-0000-0000-000000000001": "Gemini 4 Carbon nutrition pipeline",
        "c3cc0002-0000-0000-0000-000000000002": "Multi-agent verification workflow",
    ]
    s.sessionStore.instructions = [
        "a1aa0001-0000-0000-0000-000000000001": "Sync live waiting gates, cache cliffs, burn ETA, and SQLite replay anatomy",
        "a1aa0002-0000-0000-0000-000000000002": "Add unit tests for conversation_summaries.db read-only fallback",
        "b2bb0001-0000-0000-0000-000000000001": "Confirm target aspect ratio and 60fps render preset before exporting",
        "b2bb0002-0000-0000-0000-000000000002": "Audit frame-0 initial transforms across sub-compositions",
        "c3cc0001-0000-0000-0000-000000000001": "Benchmark structured output latency across Carbon vs Flash",
        "c3cc0002-0000-0000-0000-000000000002": "Run parallel review workflow on PR #42",
    ]
    s.sessionStore.doneUnseen = [
        "a1aa0002-0000-0000-0000-000000000002",
        "c3cc0001-0000-0000-0000-000000000001",
    ]
    s.sessionStore.anyDoneUnseen = true
    let now = Date()
    s.sessionStore.contextSnapshots = [
        "a1aa0001-0000-0000-0000-000000000001": SessionContextSnapshot.make(
            model: "gemini-4-carbon", usedTokens: 340_000, cacheHitRatio: 0.84,
            runtimeContextLimit: 512_000, lastPlannerTurnAt: now.addingTimeInterval(-55), now: now, compactionCount: 1),
        "a1aa0002-0000-0000-0000-000000000002": SessionContextSnapshot.make(
            model: "gemini-4-neon", usedTokens: 185_000, cacheHitRatio: 0.78,
            runtimeContextLimit: 512_000, lastPlannerTurnAt: now.addingTimeInterval(-90), now: now),
        "b2bb0001-0000-0000-0000-000000000001": SessionContextSnapshot.make(
            model: "claude-opus-5-5-high", usedTokens: 690_000, cacheHitRatio: 0.72,
            runtimeContextLimit: 840_000, lastPlannerTurnAt: now.addingTimeInterval(-225), now: now),
        "b2bb0002-0000-0000-0000-000000000002": SessionContextSnapshot.make(
            model: "gemini-4-hydrogen", usedTokens: 472_000, cacheHitRatio: 0.81,
            runtimeContextLimit: 512_000, lastPlannerTurnAt: now.addingTimeInterval(-420), now: now),
        "c3cc0001-0000-0000-0000-000000000001": SessionContextSnapshot.make(
            model: "gemini-4-carbon", usedTokens: 410_000, cacheHitRatio: 0.88,
            runtimeContextLimit: 512_000, lastPlannerTurnAt: now.addingTimeInterval(-40), now: now),
        "c3cc0002-0000-0000-0000-000000000002": SessionContextSnapshot.make(
            model: "gemini-3.8-flash", usedTokens: 120_000, cacheHitRatio: 0.75,
            runtimeContextLimit: 256_000, lastPlannerTurnAt: now.addingTimeInterval(-120), now: now),
    ]
    s.sessionStore.liveTPS = LiveTPSSnapshot(
        currentTPS: 142.6,
        peakTPS: 168.4,
        perSessionTPS: [
            "a1aa0001-0000-0000-0000-000000000001": 94.2,
            "a1aa0002-0000-0000-0000-000000000002": 48.4,
        ],
        sparkline: [52, 68, 84, 79, 96, 118, 134, 152, 168.4, 156, 138, 146, 142.6],
        isWorking: true,
        shouldShowInNotch: true,
        shouldShowInMenuBar: true,
        activeSubagentCount: 5,
        activeGeneratingCount: 2,
        thinkingSessionCount: 0
    )

    // Populate Black Box Replay mission with SQLite Phase Anatomy (THINK 36%, TTFT/DEC/TOOL, ERR span)
    let coordAnatomy = ReplayPhaseAnatomy(
        ttftSec: 64, decodeSec: 112, toolSec: 42, gateWaitSec: 7.3,
        thinkingTokens: 18_400, responseTokens: 32_600, dominantToolName: "run_command", errorStepCount: 0, checkpointCount: 1
    )
    let workerAnatomy = ReplayPhaseAnatomy(
        ttftSec: 98, decodeSec: 158, toolSec: 96, gateWaitSec: 0,
        thinkingTokens: 21_200, responseTokens: 37_800, dominantToolName: "edit_file", errorStepCount: 2, checkpointCount: 0
    )
    let verifyAnatomy = ReplayPhaseAnatomy(
        ttftSec: 52, decodeSec: 72, toolSec: 47, gateWaitSec: 0,
        thinkingTokens: 8_600, responseTokens: 16_400, dominantToolName: "run_command", errorStepCount: 0, checkpointCount: 0
    )
    let missionAnatomy = ReplayPhaseAnatomy(
        ttftSec: 214, decodeSec: 342, toolSec: 185, gateWaitSec: 7.3,
        thinkingTokens: 48_200, responseTokens: 86_800, dominantToolName: "run_command", errorStepCount: 2, checkpointCount: 1
    )
    let tracks: [ReplayTrack] = [
        ReplayTrack(
            id: "a1aa0001-0000-0000-0000-000000000001", name: "coordinator", roleLabel: "COORD", kind: .root,
            parentTrackId: nil, depth: 0, modelClass: .carbon,
            segments: [
                ReplaySegment(id: "c::0", kind: .work, startSec: 0, endSec: 95, stepCount: 12, estimatedCostUSD: 3.20, thinkingTokens: 9_200, ttftSec: 32, decodeSec: 54, toolName: "swarm"),
                ReplaySegment(id: "c::1", kind: .work, startSec: 190, endSec: 310, stepCount: 14, estimatedCostUSD: 4.10, thinkingTokens: 9_200, ttftSec: 32, decodeSec: 58, toolName: "run_command"),
            ],
            totalTokens: 1_850_000, outputTokens: 51_000, estimatedCostUSD: 7.30, retryCount: 0, retryWasteUSD: 0, anatomy: coordAnatomy
        ),
        ReplayTrack(
            id: "w-live-sensor", name: "live-sensor", roleLabel: "WORKER", kind: .swarmWorker,
            parentTrackId: "a1aa0001-0000-0000-0000-000000000001", depth: 1, modelClass: .neon,
            segments: [
                ReplaySegment(
                    id: "w1::0", kind: .work, startSec: 20, endSec: 145, stepCount: 18, estimatedCostUSD: 5.40,
                    thinkingTokens: 14_000, ttftSec: 60, decodeSec: 95, toolName: "edit_file",
                    digest: ReplayStepDigest(
                        editedFiles: ["Sources/SessionMonitor.swift", "Sources/Core_LiveTelemetry.swift", "Sources/NotchView.swift"],
                        readFiles: ["Sources/Core_Replay.swift"],
                        commands: ["swift test"],
                        toolCounts: [ReplayToolCallCount(name: "edit_file", count: 6), ReplayToolCallCount(name: "read_file", count: 4)]
                    )
                ),
                ReplaySegment(
                    id: "w1::1", kind: .retryLoop, startSec: 148, endSec: 195, stepCount: 3, errorCount: 2, estimatedCostUSD: 1.15,
                    thinkingTokens: 2_800, ttftSec: 18, decodeSec: 22, toolName: "run_command", isError: true,
                    digest: ReplayStepDigest(
                        editedFiles: ["Sources/QuotaService.swift", "Sources/Core_UIState.swift"],
                        commands: ["bash scripts/check.sh"],
                        toolCounts: [ReplayToolCallCount(name: "run_command", count: 3), ReplayToolCallCount(name: "edit_file", count: 2)],
                        errorCategory: "EXIT_ERROR"
                    )
                ),
                ReplaySegment(
                    id: "w1::2", kind: .work, startSec: 198, endSec: 280, stepCount: 11, estimatedCostUSD: 3.15,
                    thinkingTokens: 4_400, ttftSec: 20, decodeSec: 41, toolName: "edit_file",
                    digest: ReplayStepDigest(
                        editedFiles: ["Sources/SessionMonitor.swift"],
                        toolCounts: [ReplayToolCallCount(name: "edit_file", count: 3)]
                    )
                ),
            ],
            totalTokens: 2_420_000, outputTokens: 59_000, estimatedCostUSD: 9.70, retryCount: 2, retryWasteUSD: 1.15, anatomy: workerAnatomy
        ),
        ReplayTrack(
            id: "w-verifier", name: "e2e-verifier", roleLabel: "VERIFY", kind: .swarmWorker,
            parentTrackId: "a1aa0001-0000-0000-0000-000000000001", depth: 1, modelClass: .claude,
            segments: [
                ReplaySegment(id: "w2::0", kind: .verify, startSec: 165, endSec: 325, stepCount: 15, estimatedCostUSD: 4.80, thinkingTokens: 8_600, ttftSec: 52, decodeSec: 72, toolName: "run_command"),
            ],
            totalTokens: 1_120_000, outputTokens: 25_000, estimatedCostUSD: 4.80, retryCount: 0, retryWasteUSD: 0, anatomy: verifyAnatomy
        ),
    ]
    let beams: [ReplayBeamEvent] = [
        ReplayBeamEvent(id: "b1", timestampSec: 18, fromTrackId: "a1aa0001-0000-0000-0000-000000000001", toTrackId: "w-live-sensor", kind: .spawn, summary: "spawn live-sensor"),
        ReplayBeamEvent(id: "b2", timestampSec: 162, fromTrackId: "a1aa0001-0000-0000-0000-000000000001", toTrackId: "w-verifier", kind: .spawn, summary: "spawn e2e-verifier"),
        ReplayBeamEvent(id: "b3", timestampSec: 282, fromTrackId: "w-live-sensor", toTrackId: "a1aa0001-0000-0000-0000-000000000001", kind: .boardPost, summary: "done"),
    ]
    let replayTL = ReplayTimeline(
        id: "a1aa0001-0000-0000-0000-000000000001",
        title: "Swarm coordinator: Deep Telemetry v2.2",
        workspaceLabel: "AGYMonitor",
        topology: .swarm,
        dateLabel: "2026-12-02",
        totalDurationSec: 330,
        tracks: tracks,
        beams: beams,
        totalCostUSD: 21.80,
        totalTokens: 5_390_000,
        retryWasteUSD: 1.15,
        retryWastePercent: 5,
        humanWaitSec: 0,
        humanWaitPercent: 0,
        totalRetryLoops: 1,
        anatomy: missionAnatomy
    )
    let missionSum = ReplayMissionSummary(
        id: replayTL.id, title: replayTL.title, workspaceLabel: replayTL.workspaceLabel,
        topology: .swarm, startedAt: now.timeIntervalSince1970 - 330, lastActiveAt: now.timeIntervalSince1970,
        durationSec: 330, trackCount: tracks.count, stepCount: 73, isLive: true
    )
    s.sessionStore.replayState = ReplayStoreState(
        indexPhase: .loaded([missionSum], loadedAt: now),
        timelinePhase: .loaded(replayTL),
        selectedMissionId: replayTL.id
    )
}

func resetIn(_ hours: Double) -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f.string(from: Date().addingTimeInterval(hours * 3600))
}

func scopedCap(_ id: String?, _ model: String, used: Double, resetHours: Double) -> OAuthUsageLimit {
    OAuthUsageLimit(kind: "weekly_scoped", group: "weekly", percent: used,
                    resets_at: resetIn(resetHours),
                    scope: OAuthLimitScope(model: OAuthLimitModel(id: id, display_name: model)),
                    is_active: true)
}

@MainActor
func makeStore(
    tab: DisplayTab,
    range: TimeRange = .week,
    notch: Bool = false,
    preset: TelemetryThemePreset = .monolith,
    visualMode: TelemetryVisualMode = .instrument,
    geminiUsed: Double = 22,
    claudeUsed: Double = 64
) -> UsageStore {
    let s = UsageStore()
    let cal = Calendar(identifier: .gregorian)
    let now = cal.dateComponents([.year, .month], from: Date())
    s.language = .en
    s.themePreset = preset
    s.visualMode = visualMode
    s.displayMode = notch ? .notch : .menubar
    s.hasOAuthToken = true
    s.selectedTab = tab
    s.viewingYear = now.year!
    s.viewingMonth = now.month!
    s.viewingTimeYear = now.year!
    s.isLoading = false
    let tPeriod = period(0.14)
    let wPeriod = period(0.68)
    let mPeriod = period(1.0)
    let daily = dailyMock(year: now.year!, month: now.month!)
    let (td, year) = timeMock()
    s.today = tPeriod
    s.week = wPeriod
    s.month = mPeriod
    s.currentMonthData = mPeriod
    s.dailyBreakdown = daily
    s.lastUpdate = Date()
    s.currentTimeData = td
    s.viewingTimeData = td
    s.yearTimeDays = year
    s.timeRange = range
    s.currentMonthLoadPhase = .loaded(CurrentMonthBundle(
        today: tPeriod,
        week: wPeriod,
        month: mPeriod,
        dailyBreakdown: daily,
        time: td
    ))
    s.yearLoadPhase = .loaded(year)
    func agyAttr(_ p: PeriodUsage) -> UsageSourceBreakdown {
        UsageSourceBreakdown(
            requestedSources: [.antigravity],
            entries: [SourceUsageShare(source: .antigravity, costUSD: p.cost, totalTokens: p.totalTokens, isAvailable: true, isPartial: false)],
            totalCostUSD: p.cost,
            totalTokens: p.totalTokens,
            workspaceKnownSourcesByName: Dictionary(uniqueKeysWithValues: p.workspaces.map { ($0.name, Set([AgentSource.antigravity])) }),
            workspaceSharesAreApproximate: false,
            localWorkspaceCostByName: Dictionary(uniqueKeysWithValues: p.workspaces.map { ($0.name, $0.cost) })
        )
    }
    s.setPreviewMultiSource(
        state: DataSourceSelectionState(enabledSources: [.antigravity], usageFilter: .all, selectedPlanSource: .antigravity),
        currentAttributions: [.today: agyAttr(tPeriod), .week: agyAttr(wPeriod), .month: agyAttr(mPeriod)]
    )
    s.workspaceGitOutcomes = [
        "AGYMonitor": WorkspaceGitOutcome(workspaceName: "AGYMonitor", status: .gitRepo, commitCount: 18, insertions: 2420, deletions: 680),
        "hyperframes": WorkspaceGitOutcome(workspaceName: "hyperframes", status: .gitRepo, commitCount: 0, insertions: 0, deletions: 0, hasUncommittedChanges: true),
        "mia": WorkspaceGitOutcome(workspaceName: "mia", status: .nonGitDirectory),
    ]
    let quotaPrev = OAuthUsage(
        five_hour: OAuthUsageWindow(utilization: max(0, geminiUsed - 18), resets_at: resetIn(2.4), label: "Gemini Models"),
        seven_day: OAuthUsageWindow(utilization: max(0, claudeUsed - 4), resets_at: resetIn(3.8), label: "Claude & GPT · 5h"),
        extra_usage: nil,
        seven_day_sonnet: nil,
        limits: OAuthLimitList(items: [
            scopedCap("gemini_weekly", "Gemini · Weekly", used: 38, resetHours: 120),
            scopedCap("claude_partner_weekly", "Claude & GPT · Weekly", used: 11, resetHours: 144),
        ]),
        accountEmail: "jiakun@google-one.demo",
        planTier: "Google AI Ultra",
        promptCredits: 1850,
        flowCredits: 4200,
        flexCredits: 950
    )
    let quota = OAuthUsage(
        five_hour: OAuthUsageWindow(utilization: geminiUsed, resets_at: resetIn(2.4), label: "Gemini Models"),
        seven_day: OAuthUsageWindow(utilization: claudeUsed, resets_at: resetIn(3.8), label: "Claude & GPT · 5h"),
        extra_usage: nil,
        seven_day_sonnet: nil,
        limits: OAuthLimitList(items: [
            scopedCap("gemini_weekly", "Gemini · Weekly", used: 41, resetHours: 120),
            scopedCap("claude_partner_weekly", "Claude & GPT · Weekly", used: 12, resetHours: 144),
        ]),
        accountEmail: "jiakun@google-one.demo",
        planTier: "Google AI Ultra",
        promptCredits: 1850,
        flowCredits: 4200,
        flexCredits: 950
    )
    let nowTs = Date()
    s.subscriptionQuota = quota
    s.quotaState = .ready(snapshot: quota, source: .live, updatedAt: nowTs, notice: .none)
    s.recordLiveQuotaBurnSamples(quotaPrev, at: nowTs.addingTimeInterval(-15 * 60))
    s.recordLiveQuotaBurnSamples(quota, at: nowTs)
    populateSessions(s)
    return s
}

// MARK: - Pixel-faithful SwiftUI Popover Chrome (for ImageRenderer)

struct DemoPopover: View {
    @ObservedObject var store: UsageStore
    let loc: Localizer
    var dark: Bool = false
    var notch: Bool = false

    private var theme: AGYTheme {
        AGYTheme(preset: store.themePreset, colorScheme: dark || notch ? .dark : .light, isNotch: notch)
    }
    private var visibleTabs: [DisplayTab] { [.cost, .tokens, .time, .session, .subscription] }

    var body: some View {
        VStack(spacing: 0) {
            // Bare Header (pixel-identical to PopoverView)
            HStack(alignment: .center, spacing: 8) {
                HStack(alignment: .center, spacing: 6) {
                    DemoAGYLogoShape()
                        .fill(theme.accent)
                        .frame(width: 13, height: 13)
                    Text(loc("title").uppercased())
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .tracking(1.6)
                        .foregroundColor(theme.inkPrimary)
                        .lineLimit(1)

                    HStack(spacing: 4) {
                        Rectangle()
                            .fill(theme.signalAmber)
                            .frame(width: 4.5, height: 4.5)
                            .rotationEffect(.degrees(45))
                        Text(String(format: loc("waitTagFmt"), 1))
                            .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                            .tracking(0.4)
                            .foregroundColor(theme.signalAmber)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 2)
                    .background(theme.signalAmber.opacity(theme.isDark ? 0.12 : 0.08))
                    .overlay(Rectangle().strokeBorder(theme.signalAmber.opacity(0.48), lineWidth: 0.75))
                }
                .frame(height: 20, alignment: .leading)

                Spacer(minLength: 4)

                headerAccessory
                    .frame(height: 20, alignment: .trailing)
            }
            .frame(height: 20)
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 8)

            // Full-bleed Grid Tab Bar
            TelemetryTabBar(
                items: visibleTabs,
                selection: $store.selectedTab,
                sessionStore: store.sessionStore,
                loc: loc
            )

            // Live production SwiftUI content
            Group {
                switch store.selectedTab {
                case .cost, .tokens:
                    UsageOverviewSection(
                        store: store,
                        gitOutcomes: store.workspaceGitOutcomes,
                        drillDownPhase: store.costDrillDown.phase,
                        onToggleDay: { _, _ in },
                        onToggleWorkspace: { _ in },
                        onCollapseDrillDown: {},
                        onOpenReplay: { _ in }
                    )
                case .time:
                    TimeTabView(store: store)
                case .session:
                    SessionTabView(
                        sessionStore: store.sessionStore,
                        visualMode: store.visualMode,
                        showSourceBadges: true,
                        previewSnapshot: makeDemoLiveSnapshot()
                    )
                case .subscription:
                    SubscriptionView(store: store)
                }
            }

            UpdateBannerStrip(updateService: store.updateService)

            HairlineRule(showCrosshairs: true)

            // Bare Statusline Footer
            HStack(spacing: 6) {
                let statusLabel: String? = {
                    if store.selectedTab == .subscription {
                        return store.activePlanUpdatedAt.map { String(format: loc("updated"), timeAgo($0, loc)).uppercased() }
                    }
                    return String(format: loc("updated"), loc("justNow")).uppercased()
                }()
                HStack(spacing: 6) {
                    if let statusLabel {
                        Text(statusLabel)
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundColor(theme.inkSecondary)
                    }
                    Text(statusLabel != nil ? "· ⌘R · ⌘T · ⌘I · ⌘E" : "⌘R · ⌘T · ⌘I · ⌘E")
                        .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                        .foregroundColor(theme.inkMuted)
                }
                Spacer()
                HStack(spacing: 4) {
                    Text(loc.language.displayName)
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(theme.inkSecondary)
                        .frame(width: 26, height: 22)
                    Rectangle().fill(theme.hairline).frame(width: 1, height: 11)
                    demoBareIcon("ellipsis")
                    Rectangle().fill(theme.hairline).frame(width: 1, height: 11)
                    demoBareIcon("arrow.clockwise")
                    Rectangle().fill(theme.hairline).frame(width: 1, height: 11)
                    demoBareIcon("power")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
        }
        .frame(width: AGYTheme.panelWidth)
        .background(
            ZStack {
                notch ? Color.clear : theme.canvas
                ArchivalGrainOverlay()
            }
        )
        .environment(\.localizer, loc)
        .environment(\.agyTheme, theme)
        .environment(\.telemetryStaticRender, true)
        .environment(\.colorScheme, (dark || notch) ? .dark : .light)
    }

    @ViewBuilder
    private var headerAccessory: some View {
        switch store.selectedTab {
        case .cost, .tokens:
            TelemetryStepper(
                label: store.viewingMonthCompactLabel,
                canDecrement: true,
                canIncrement: false,
                onDecrement: {},
                onIncrement: {}
            )
        case .time:
            TelemetryStepper(
                label: store.timeRange == .year ? String(store.viewingTimeYear) : store.viewingMonthCompactLabel,
                canDecrement: true,
                canIncrement: false,
                onDecrement: {},
                onIncrement: {}
            )
        case .session:
            Text(String(format: loc("liveTagFmt"), store.sessionStore.liveCount))
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundColor(theme.inkSecondary)
        case .subscription:
            if !store.dataSources.hasMultipleSources {
                let tier = store.effectiveQuotaPhase(for: .antigravity).snapshot?.planTier ?? store.subscriptionQuota?.planTier ?? "GOOGLE AI ULTRA"
                if let badge = formatPlanTierBadge(tier) {
                    let badgeColor = theme.isMultiColorSpectrum ? theme.accent : theme.accentSecondary
                    HStack(spacing: 4) {
                        DemoAGYLogoShape().fill(badgeColor).frame(width: 8, height: 8)
                        Text(badge)
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundColor(badgeColor)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    private func demoBareIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundColor(theme.inkSecondary)
            .frame(width: 24, height: 22)
    }
}

struct DemoNotch: View {
    @ObservedObject var store: UsageStore
    let loc: Localizer

    private let menuBarHeight: CGFloat = 28

    private var wallpaper: some View {
        LinearGradient(
            colors: [
                Color(red: 0.02, green: 0.04, blue: 0.12),
                Color(red: 0.08, green: 0.14, blue: 0.36),
                Color(red: 0.19, green: 0.34, blue: 0.78),
            ],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private var menuBar: some View {
        HStack(spacing: 16) {
            Image(systemName: "apple.logo")
            Text("Antigravity").fontWeight(.semibold)
            Spacer()
            Image(systemName: "battery.100")
            Image(systemName: "wifi")
            Text("Mon 16:30")
        }
        .font(.system(size: 12))
        .foregroundColor(.white.opacity(0.9))
        .padding(.horizontal, 16)
        .frame(height: menuBarHeight)
        .background(Color.black.opacity(0.28))
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var liveWingPreview: some View {
        let vm = NotchViewModel()
        vm.closedNotchSize = CGSize(width: 185, height: 28)
        vm.activeWing = .waiting(
            sessionId: "b2bb0001-0000-0000-0000-000000000001",
            workspace: "hyperframes",
            surface: "CLI",
            needsConfirm: true
        )
        vm.activePresentation = NotchWingPresentation(
            ownerSessionKey: SessionKey(source: .antigravity, rawId: "b2bb0001-0000-0000-0000-000000000001"),
            triggerSource: .antigravity,
            delegationKey: nil,
            workspace: "hyperframes",
            surface: "CLI",
            reason: .parentConfirm,
            needsConfirm: true,
            toolTag: "run_command",
            isDone: false
        )
        vm.waitingToolName = "run_command"

        let thinkStore = makeStore(tab: .session, notch: true)
        thinkStore.sessionStore.liveTPS = LiveTPSSnapshot(
            currentTPS: 0, peakTPS: 0, perSessionTPS: [:], sparkline: [],
            isWorking: true, shouldShowInNotch: false, shouldShowInMenuBar: false,
            activeSubagentCount: 2, activeGeneratingCount: 2, thinkingSessionCount: 2
        )
        let thinkVM = NotchViewModel()
        thinkVM.closedNotchSize = CGSize(width: 185, height: 28)
        thinkVM.activeWing = nil

        return HStack(spacing: 16) {
            VStack(spacing: 5) {
                Text("LIVE WING // WAITING TOOL GATE")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundColor(.white.opacity(0.75))
                CompactNotchView(
                    store: store,
                    sessionStore: store.sessionStore,
                    vm: vm,
                    notchWidth: 185,
                    notchHeight: 28
                )
                .environment(\.telemetryStaticRender, true)
                .background(Color.black)
                .overlay(
                    NotchShape(topCornerRadius: 6, bottomCornerRadius: 11)
                        .stroke(Color.white.opacity(0.18), lineWidth: 1)
                )
                .clipShape(NotchShape(topCornerRadius: 6, bottomCornerRadius: 11))
            }

            VStack(spacing: 5) {
                Text("LIVE WING // PREFILL THINKING")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundColor(.white.opacity(0.75))
                CompactNotchView(
                    store: thinkStore,
                    sessionStore: thinkStore.sessionStore,
                    vm: thinkVM,
                    notchWidth: 185,
                    notchHeight: 28
                )
                .environment(\.telemetryStaticRender, true)
                .background(Color.black)
                .overlay(
                    NotchShape(topCornerRadius: 6, bottomCornerRadius: 11)
                        .stroke(Color.white.opacity(0.18), lineWidth: 1)
                )
                .clipShape(NotchShape(topCornerRadius: 6, bottomCornerRadius: 11))
            }
        }
    }

    var body: some View {
        let shape = NotchShape(topCornerRadius: 11, bottomCornerRadius: 20)
        ZStack(alignment: .top) {
            wallpaper
            menuBar
            VStack(spacing: 10) {
                DemoPopover(store: store, loc: loc, dark: true, notch: true)
                    .padding(.horizontal, 18)
                    .padding(.top, menuBarHeight + 4)
                    .padding(.bottom, 12)
                    .background(Color.black)
                    .overlay(shape.stroke(Color.white.opacity(0.14), lineWidth: 1))
                    .clipShape(shape)
                    .environment(\.colorScheme, .dark)

                liveWingPreview
                    .environment(\.colorScheme, .dark)
            }
        }
        .frame(width: 720, height: 848, alignment: .top)
    }
}

@MainActor
@discardableResult
func render(_ name: String, _ view: some View, to dir: String, scale: CGFloat = 2, maxHeightBudget: Double? = nil) -> CGSize {
    let r = ImageRenderer(content: view)
    r.scale = scale
    guard let img = r.nsImage,
          let tiff = img.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else {
        print("FAILED \(name)"); return .zero
    }
    let out = URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")
    try? png.write(to: out)
    let budgetNote: String
    if let budget = maxHeightBudget {
        let ok = Double(img.size.height) <= budget
        budgetNote = ok ? " [OK <= \(Int(budget))pt]" : " [OVERFLOW > \(Int(budget))pt]"
    } else {
        budgetNote = ""
    }
    print("wrote \(name).png \(Int(img.size.width))x\(Int(img.size.height))pt\(budgetNote)")
    return img.size
}

@main
struct RenderApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let loc = Localizer(language: .en)
        let args = Array(CommandLine.arguments.dropFirst())

        if let updIdx = args.firstIndex(of: "--update-banner"), updIdx + 1 < args.count {
            let dir = args[updIdx + 1]
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let previewState = UpdateCheckerState(
                currentVersion: SemanticVersion(major: 1, minor: 5, patch: 2),
                cachedLatestTag: "v1.6.0"
            )
            let enStore = makeStore(tab: .cost)
            enStore.updateService.setPreviewState(previewState)
            render("update-banner-light-en", DemoPopover(store: enStore, loc: Localizer(language: .en), dark: false), to: dir)

            let zhStore = makeStore(tab: .cost)
            zhStore.language = .zhHans
            zhStore.updateService.setPreviewState(previewState)
            render("update-banner-dark-zh", DemoPopover(store: zhStore, loc: Localizer(language: .zhHans), dark: true), to: dir)

            let notchStore = makeStore(tab: .cost, notch: true)
            notchStore.language = .zhHans
            notchStore.updateService.setPreviewState(previewState)
            render("update-banner-notch", DemoNotch(store: notchStore, loc: Localizer(language: .zhHans)), to: dir)
            return
        }

        if let themeIdx = args.firstIndex(of: "--themes"), themeIdx + 1 < args.count {
            let dir = args[themeIdx + 1]
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            for preset in TelemetryThemePreset.allCases {
                render("theme-\(preset.rawValue)-light",
                       DemoPopover(store: makeStore(tab: .cost, preset: preset), loc: loc, dark: false),
                       to: dir)
                render("theme-\(preset.rawValue)-dark",
                       DemoPopover(store: makeStore(tab: .cost, preset: preset), loc: loc, dark: true),
                       to: dir)
            }
            return
        }

        if let classicIdx = args.firstIndex(of: "--classic"), classicIdx + 1 < args.count {
            let dir = args[classicIdx + 1]
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            render("classic-cost", DemoPopover(store: makeStore(tab: .cost, visualMode: .classic), loc: loc), to: dir)
            render("classic-tokens", DemoPopover(store: makeStore(tab: .tokens, visualMode: .classic), loc: loc), to: dir)
            render("classic-plan", DemoPopover(store: makeStore(tab: .subscription, visualMode: .classic), loc: loc), to: dir)
            render("classic-time-week", DemoPopover(store: makeStore(tab: .time, range: .week, visualMode: .classic), loc: loc), to: dir)
            render("classic-time-year", DemoPopover(store: makeStore(tab: .time, range: .year, visualMode: .classic), loc: loc), to: dir)
            render("classic-session", DemoPopover(store: makeStore(tab: .session, visualMode: .classic), loc: loc), to: dir)
            return
        }

        if let darkIdx = args.firstIndex(of: "--dark-instruments"), darkIdx + 1 < args.count {
            let dir = args[darkIdx + 1]
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            render("dark-cost-blueprint", DemoPopover(store: makeStore(tab: .cost, preset: .blueprint), loc: loc, dark: true), to: dir)
            render("dark-tokens-risograph", DemoPopover(store: makeStore(tab: .tokens, preset: .risograph), loc: loc, dark: true), to: dir)
            render("dark-plan-amber", DemoPopover(store: makeStore(tab: .subscription, preset: .amber), loc: loc, dark: true), to: dir)
            render("dark-time-week-racing", DemoPopover(store: makeStore(tab: .time, range: .week, preset: .racing), loc: loc, dark: true), to: dir)
            render("dark-time-year-volt", DemoPopover(store: makeStore(tab: .time, range: .year, preset: .volt), loc: loc, dark: true), to: dir)
            render("dark-session-monolith", DemoPopover(store: makeStore(tab: .session, preset: .monolith), loc: loc, dark: true), to: dir)
            return
        }

        if let googleIdx = args.firstIndex(of: "--google-audit"), googleIdx + 1 < args.count {
            let dir = args[googleIdx + 1]
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            for dark in [false, true] {
                let tag = dark ? "dark" : "light"
                render("google-\(tag)-time-week", DemoPopover(store: makeStore(tab: .time, range: .week, preset: .google), loc: loc, dark: dark), to: dir)
                render("google-\(tag)-time-month", DemoPopover(store: makeStore(tab: .time, range: .month, preset: .google), loc: loc, dark: dark), to: dir)
                render("google-\(tag)-time-year", DemoPopover(store: makeStore(tab: .time, range: .year, preset: .google), loc: loc, dark: dark), to: dir)
                render("google-\(tag)-session", DemoPopover(store: makeStore(tab: .session, preset: .google), loc: loc, dark: dark), to: dir)
                render("google-\(tag)-plan", DemoPopover(store: makeStore(tab: .subscription, preset: .google, geminiUsed: 11, claudeUsed: 0), loc: loc, dark: dark), to: dir)
            }
            return
        }

        if let verifyIdx = args.firstIndex(of: "--duotone-verify"), verifyIdx + 1 < args.count {
            let dir = args[verifyIdx + 1]
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            for preset in TelemetryThemePreset.allCases {
                let p = preset.rawValue
                // Dark mode for ALL 7 presets across Cost, Tokens, Plan (89% / 100%), and Time Year
                render("\(p)-dark-cost", DemoPopover(store: makeStore(tab: .cost, preset: preset), loc: loc, dark: true), to: dir)
                render("\(p)-dark-tokens", DemoPopover(store: makeStore(tab: .tokens, preset: preset), loc: loc, dark: true), to: dir)
                render("\(p)-dark-plan", DemoPopover(store: makeStore(tab: .subscription, preset: preset, geminiUsed: 11, claudeUsed: 0), loc: loc, dark: true), to: dir)
                render("\(p)-dark-time-year", DemoPopover(store: makeStore(tab: .time, range: .year, preset: preset), loc: loc, dark: true), to: dir)
            }
            // Light mode for google, blueprint, risograph, racing, amber, volt across Cost, Tokens, Plan (89% / 100%), and Time Year
            let lightPresets: [TelemetryThemePreset] = [.google, .blueprint, .risograph, .amber, .racing, .volt]
            for preset in lightPresets {
                let p = preset.rawValue
                render("\(p)-light-cost", DemoPopover(store: makeStore(tab: .cost, preset: preset), loc: loc, dark: false), to: dir)
                render("\(p)-light-tokens", DemoPopover(store: makeStore(tab: .tokens, preset: preset), loc: loc, dark: false), to: dir)
                render("\(p)-light-plan", DemoPopover(store: makeStore(tab: .subscription, preset: preset, geminiUsed: 11, claudeUsed: 0), loc: loc, dark: false), to: dir)
                render("\(p)-light-time-year", DemoPopover(store: makeStore(tab: .time, range: .year, preset: preset), loc: loc, dark: false), to: dir)
            }
            return
        }

        if let v22Idx = args.firstIndex(of: "--v22-verify"), v22Idx + 1 < args.count {
            let dir = args[v22Idx + 1]
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let mbMax = PanelHeightBudget.menuBarMaxPanelHeight
            let notchMax = PanelHeightBudget.notchMaxWindowHeight
            var overflow = false
            func check(_ name: String, _ view: some View, budget: Double) {
                let sz = render(name, view, to: dir, maxHeightBudget: budget)
                if Double(sz.height) > budget || sz.height <= 0 { overflow = true }
            }
            check("v22-cost", DemoPopover(store: makeStore(tab: .cost), loc: loc), budget: mbMax)
            check("v22-tokens", DemoPopover(store: makeStore(tab: .tokens), loc: loc), budget: mbMax)
            check("v22-plan", DemoPopover(store: makeStore(tab: .subscription, geminiUsed: 42, claudeUsed: 64), loc: loc), budget: mbMax)
            check("v22-session", DemoPopover(store: makeStore(tab: .session), loc: loc), budget: mbMax)
            let replayStore = makeStore(tab: .session)
            replayStore.sessionStore.deckMode = .blackBox
            check("v22-session-replay", DemoPopover(store: replayStore, loc: loc), budget: mbMax)
            check("v22-notch", DemoNotch(store: makeStore(tab: .subscription, notch: true, geminiUsed: 42, claudeUsed: 64), loc: loc), budget: notchMax)
            if overflow { exit(2) }
            return
        }

        if let v23Idx = args.firstIndex(of: "--v23-verify"), v23Idx + 1 < args.count {
            let dir = args[v23Idx + 1]
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let mbMax = PanelHeightBudget.menuBarMaxPanelHeight
            let notchMax = PanelHeightBudget.notchMaxWindowHeight
            var overflow = false
            func check(_ name: String, _ view: some View, budget: Double) {
                let sz = render(name, view, to: dir, maxHeightBudget: budget)
                if Double(sz.height) > budget || sz.height <= 0 { overflow = true }
            }
            let sampleSessions: [SessionSummaryDigest] = [
                SessionSummaryDigest(id: "s1", title: "Phase 1 v2.3.0 Cost Audit Loop", workspaceLabel: "AGYMonitor", topology: .swarm, dominantModel: .neon, durationSec: 940, costUSD: 64.20, totalTokens: 4_200_000, isPlayable: true),
                SessionSummaryDigest(id: "s2", title: "Refactor SQLite step decoder & tests", workspaceLabel: "AGYMonitor", topology: .subagentTree, dominantModel: .carbon, durationSec: 510, costUSD: 38.45, totalTokens: 2_850_000, isPlayable: true),
                SessionSummaryDigest(id: "s3", title: "Fix Topographic ridge edge alignment", workspaceLabel: "hyperframes", topology: .solo, dominantModel: .claude, durationSec: 265, costUSD: 14.80, totalTokens: 1_120_000, isPlayable: true),
            ]
            // 1. Collapsed Cost with 5 workspaces (stress worst-case height <= 820pt)
            let fiveWsStore = makeStore(tab: .cost)
            fiveWsStore.selectedPeriodScope = .month
            if let base = fiveWsStore.month {
                let fiveWs = [
                    WorkspaceUsage(name: "AGYMonitor", cost: 142.80, tokens: 82_000_000, sessions: 14),
                    WorkspaceUsage(name: "hyperframes", cost: 48.20, tokens: 26_000_000, sessions: 8),
                    WorkspaceUsage(name: "CCCostMonitor", cost: 32.10, tokens: 18_000_000, sessions: 5),
                    WorkspaceUsage(name: "~", cost: 19.50, tokens: 11_000_000, sessions: 4),
                    WorkspaceUsage(name: "archived-repo", cost: 17.40, tokens: 9_000_000, sessions: 2),
                ]
                let updatedMonth = PeriodUsage(cost: base.cost, models: base.models, totalMessages: base.totalMessages, totalTokens: base.totalTokens, cacheCliffs: base.cacheCliffs, cacheCliffCost: base.cacheCliffCost, workspaces: fiveWs)
                fiveWsStore.month = updatedMonth
                fiveWsStore.currentMonthData = updatedMonth
                fiveWsStore.currentMonthLoadPhase = .loaded(CurrentMonthBundle(today: fiveWsStore.today!, week: fiveWsStore.week!, month: updatedMonth, dailyBreakdown: fiveWsStore.dailyBreakdown, time: fiveWsStore.currentTimeData))
                fiveWsStore.workspaceGitOutcomes = [
                    "AGYMonitor": WorkspaceGitOutcome(workspaceName: "AGYMonitor", status: .gitRepo, commitCount: 18, insertions: 2420, deletions: 680),
                    "hyperframes": WorkspaceGitOutcome(workspaceName: "hyperframes", status: .gitRepo, commitCount: 0, insertions: 0, deletions: 0, hasUncommittedChanges: true),
                    "CCCostMonitor": WorkspaceGitOutcome(workspaceName: "CCCostMonitor", status: .gitRepo, commitCount: 5, insertions: 310, deletions: 94),
                    "~": WorkspaceGitOutcome(workspaceName: "~", status: .nonGitDirectory),
                    "archived-repo": WorkspaceGitOutcome(workspaceName: "archived-repo", status: .missingDirectory),
                ]
            }
            check("v23-cost-5ws-dark", DemoPopover(store: fiveWsStore, loc: loc, dark: true), budget: mbMax)
            check("v23-cost-5ws-light", DemoPopover(store: fiveWsStore, loc: loc, dark: false), budget: mbMax)

            // 2. Expanded Day Drill-Down (zh-Hans + en) — note live PopoverView wraps in ScrollView capped to maxContentHeight (<= 820pt)
            let dayStore = makeStore(tab: .cost)
            dayStore.selectedPeriodScope = .month
            let dayTarget = CostDrillDownTarget.day(dateString: String(format: "%04d-%02d-14", dayStore.viewingYear, dayStore.viewingMonth), day: 14, expectedCostUSD: 248.0)
            dayStore.costDrillDown = CostDrillDownState(phase: .loaded(target: dayTarget, sessions: sampleSessions), generation: 1)
            check("v23-cost-day-drawer-en", DemoPopover(store: dayStore, loc: loc, dark: true), budget: mbMax)
            dayStore.language = .zhHans
            check("v23-cost-day-drawer-zh", DemoPopover(store: dayStore, loc: Localizer(language: .zhHans), dark: false), budget: mbMax)

            // 3. Expanded Workspace Drill-Down + Pruned Archive Notice
            let wsStore = makeStore(tab: .cost)
            wsStore.selectedPeriodScope = .month
            let wsTarget = CostDrillDownTarget.workspace(name: "AGYMonitor", expectedCostUSD: 142.80)
            wsStore.costDrillDown = CostDrillDownState(phase: .loaded(target: wsTarget, sessions: sampleSessions), generation: 1)
            check("v23-cost-ws-drawer", DemoPopover(store: wsStore, loc: loc, dark: true), budget: mbMax)

            let prunedStore = makeStore(tab: .cost)
            prunedStore.selectedPeriodScope = .month
            let prunedTarget = CostDrillDownTarget.day(dateString: "2026-08-12", day: 12, expectedCostUSD: 84.50)
            prunedStore.costDrillDown = CostDrillDownState(phase: .prunedArchiveOnly(target: prunedTarget), generation: 1)
            check("v23-cost-pruned-drawer", DemoPopover(store: prunedStore, loc: Localizer(language: .zhHans), dark: true), budget: mbMax)

            // 4. Tokens tab with Day Drill-Down
            let tokStore = makeStore(tab: .tokens)
            tokStore.selectedPeriodScope = .month
            tokStore.costDrillDown = CostDrillDownState(phase: .loaded(target: dayTarget, sessions: sampleSessions), generation: 1)
            check("v23-tokens-day-drawer", DemoPopover(store: tokStore, loc: loc, dark: true), budget: mbMax)

            // 5. Black Box Replay with 2-line Step Digest slot (lands on retryLoop segment via suggestedInitialProgress)
            let replayStore = makeStore(tab: .session)
            replayStore.sessionStore.deckMode = .blackBox
            check("v23-replay-digest-en", DemoPopover(store: replayStore, loc: loc, dark: true), budget: mbMax)
            replayStore.language = .zhHans
            check("v23-replay-digest-zh", DemoPopover(store: replayStore, loc: Localizer(language: .zhHans), dark: false), budget: mbMax)

            // 6. Notch dark Cost + 3 workspaces w/ Git outcomes
            let notchStore = makeStore(tab: .cost, notch: true)
            check("v23-notch-cost", DemoNotch(store: notchStore, loc: loc), budget: notchMax)
            if overflow { exit(2) }
            return
        }

        if let v31Idx = args.firstIndex(of: "--v31-verify"), v31Idx + 1 < args.count {
            let dir = args[v31Idx + 1]
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let mbMax = PanelHeightBudget.menuBarMaxPanelHeight
            let notchMax = PanelHeightBudget.notchMaxWindowHeight
            var overflow = false
            func check(_ name: String, _ view: some View, budget: Double) {
                let sz = render(name, view, to: dir, maxHeightBudget: budget)
                if Double(sz.height) > budget || sz.height <= 0 { overflow = true }
            }

            let allThree: Set<AgentSource> = [.antigravity, .codex, .claudeCode]
            let nowTs = Date()
            let codexObservedUsage = CodexQuotaParser.buildCodexQuotaUsage(
                rateLimits: [
                    "codex": CodexRateLimitEntry(
                        limitId: "codex", planType: "plus",
                        primary: .init(usedPercent: 34, windowMinutes: 300, resetsAtEpoch: nowTs.timeIntervalSince1970 + 3.1 * 3600),
                        secondary: .init(usedPercent: 19, windowMinutes: 10080, resetsAtEpoch: nowTs.timeIntervalSince1970 + 112 * 3600),
                        eventTimestamp: nowTs.timeIntervalSince1970 - 120
                    ),
                    "codex_premium": CodexRateLimitEntry(
                        limitId: "codex_premium", limitName: "Premium", planType: "plus",
                        primary: .init(usedPercent: 22, windowMinutes: 10080, resetsAtEpoch: nowTs.timeIntervalSince1970 + 96 * 3600),
                        eventTimestamp: nowTs.timeIntervalSince1970 - 120
                    ),
                ],
                authPlanTier: "ChatGPT Plus",
                authEmail: "jiakun@openai.demo",
                hasAuth: true,
                now: nowTs
            )!
            let codexQuota = OAuthUsage(
                codex: codexObservedUsage,
                five_hour: OAuthUsageWindow(utilization: 0),
                planTier: codexObservedUsage.planTier,
                planSnapshot: PlanQuotaSnapshot(codex: codexObservedUsage, planTier: codexObservedUsage.planTier)
            )
            let codexScopedOnlyUsage = CodexQuotaParser.buildCodexQuotaUsage(
                rateLimits: [
                    "codex_premium": CodexRateLimitEntry(
                        limitId: "codex_premium", limitName: "Premium", planType: "plus",
                        primary: .init(usedPercent: 28, windowMinutes: 300, resetsAtEpoch: nowTs.timeIntervalSince1970 + 2.5 * 3600),
                        eventTimestamp: nowTs.timeIntervalSince1970 - 180
                    ),
                ],
                authPlanTier: "ChatGPT Plus",
                authEmail: "jiakun@openai.demo",
                hasAuth: true,
                now: nowTs
            )!
            let codexScopedQuota = OAuthUsage(
                codex: codexScopedOnlyUsage,
                five_hour: OAuthUsageWindow(utilization: 0),
                planTier: codexScopedOnlyUsage.planTier,
                planSnapshot: PlanQuotaSnapshot(codex: codexScopedOnlyUsage, planTier: codexScopedOnlyUsage.planTier)
            )
            let codexExpiredUsage = CodexQuotaParser.buildCodexQuotaUsage(
                rateLimits: [
                    "codex": CodexRateLimitEntry(
                        limitId: "codex", planType: "plus",
                        primary: .init(usedPercent: 84, windowMinutes: 300, resetsAtEpoch: nowTs.timeIntervalSince1970 - 600),
                        eventTimestamp: nowTs.timeIntervalSince1970 - 1800
                    ),
                ],
                authPlanTier: "ChatGPT Plus",
                authEmail: "jiakun@openai.demo",
                hasAuth: true,
                now: nowTs
            )!
            let codexExpiredQuota = OAuthUsage(
                codex: codexExpiredUsage,
                five_hour: OAuthUsageWindow(utilization: 0),
                planTier: codexExpiredUsage.planTier,
                planSnapshot: PlanQuotaSnapshot(codex: codexExpiredUsage, planTier: codexExpiredUsage.planTier)
            )
            let codexAuthOnlyUsage = CodexQuotaParser.buildCodexQuotaUsage(
                rateLimits: [:],
                authPlanTier: "ChatGPT Pro",
                authEmail: "jiakun@openai.demo",
                hasAuth: true,
                now: nowTs
            )!
            let codexAuthOnlyQuota = OAuthUsage(
                codex: codexAuthOnlyUsage,
                five_hour: OAuthUsageWindow(utilization: 0),
                planTier: codexAuthOnlyUsage.planTier,
                planSnapshot: PlanQuotaSnapshot(codex: codexAuthOnlyUsage, planTier: codexAuthOnlyUsage.planTier)
            )
            let claudePlanSnap = PlanQuotaSnapshot(
                fiveHour: PlanQuotaWindowInput(label: "Claude · 5h", utilization: 58, resetsAt: nowTs.addingTimeInterval(1.7 * 3600), durationSeconds: QuotaPaceLogic.fiveHourWindowSeconds, durationTag: "5H"),
                sevenDay: PlanQuotaWindowInput(label: "Claude · 7d", utilization: 41, resetsAt: nowTs.addingTimeInterval(96 * 3600), durationSeconds: QuotaPaceLogic.sevenDayWindowSeconds, durationTag: "7D"),
                sevenDaySonnet: PlanQuotaWindowInput(label: "Sonnet · 7d", utilization: 29, resetsAt: nowTs.addingTimeInterval(96 * 3600), durationSeconds: QuotaPaceLogic.sevenDayWindowSeconds, durationTag: "7D"),
                planTier: "Claude Max",
                accountEmail: "jiakun@anthropic.demo",
                hasExtraUsageEnabled: true
            )
            let claudeQuota = OAuthUsage(
                five_hour: OAuthUsageWindow(utilization: 58, resets_at: resetIn(1.7), label: "Claude · 5h"),
                seven_day: OAuthUsageWindow(utilization: 41, resets_at: resetIn(96), label: "Claude · Weekly"),
                extra_usage: OAuthExtraUsage(is_enabled: true, used_credits: 4850, monthly_limit: 20000),
                seven_day_sonnet: OAuthUsageWindow(utilization: 29, resets_at: resetIn(96), label: "Sonnet · Weekly"),
                limits: nil,
                accountEmail: "jiakun@anthropic.demo",
                planTier: "Claude Max",
                planSnapshot: claudePlanSnap
            )
            let multiQuotas: [AgentSource: QuotaPhase<OAuthUsage>] = [
                .codex: .ready(snapshot: codexQuota, source: .live, updatedAt: nowTs, notice: .none),
                .claudeCode: .ready(snapshot: claudeQuota, source: .live, updatedAt: nowTs, notice: .none),
            ]
            let localMap: [AgentSource: Bool] = [.antigravity: true, .codex: true, .claudeCode: false]

            // 1. Multi-source Cost (ALL filter + external strata GPT Sol/Astra/Opus + 5 workspaces + filter strip)
            let multiCost = makeStore(tab: .cost)
            multiCost.selectedPeriodScope = .month
            if let base = multiCost.month {
                let multiModels = base.models + [
                    m("gpt_sol", "GPT Sol", 68.4, 186, 204_061, 44_513, 22_542_848),
                    m("gpt_astra", "GPT Astra", 24.2, 31, 63_834, 5_342, 1_531_264),
                    m("claude_opus", "Claude Opus", 41.6, 54, 410_000, 38_000, 6_200_000, 120_000),
                ]
                let fiveWs = [
                    WorkspaceUsage(name: "AGYMonitor", cost: 182.80, tokens: 94_000_000, sessions: 19),
                    WorkspaceUsage(name: "mia", cost: 64.20, tokens: 38_000_000, sessions: 9),
                    WorkspaceUsage(name: "hyperframes", cost: 48.20, tokens: 26_000_000, sessions: 8),
                    WorkspaceUsage(name: "Yab", cost: 28.40, tokens: 15_000_000, sessions: 4),
                    WorkspaceUsage(name: "CCCostMonitor", cost: 19.50, tokens: 11_000_000, sessions: 3),
                ]
                let updated = PeriodUsage(
                    cost: multiModels.reduce(0) { $0 + $1.cost },
                    models: multiModels,
                    totalMessages: multiModels.reduce(0) { $0 + $1.messages },
                    totalTokens: multiModels.reduce(0) { $0 + $1.totalTokens },
                    cacheCliffs: 18,
                    cacheCliffCost: 14.80,
                    workspaces: fiveWs
                )
                multiCost.month = updated
                multiCost.currentMonthData = updated
                multiCost.currentMonthLoadPhase = .loaded(CurrentMonthBundle(today: multiCost.today!, week: multiCost.week!, month: updated, dailyBreakdown: multiCost.dailyBreakdown, time: multiCost.currentTimeData))
            }
            multiCost.setPreviewMultiSource(
                state: DataSourceSelectionState(enabledSources: allThree, usageFilter: .all, selectedPlanSource: .antigravity),
                hasLocalData: localMap,
                quotas: multiQuotas
            )
            check("v31-multi-cost-all-dark", DemoPopover(store: multiCost, loc: loc, dark: true), budget: mbMax)
            check("v31-multi-cost-all-light-zh", DemoPopover(store: multiCost, loc: Localizer(language: .zhHans), dark: false), budget: mbMax)

            // 2. Multi-source Cost Drill-Down with mixed [AGY]/[CDX]/[CC] session badges
            let multiDrill = makeStore(tab: .cost)
            multiDrill.selectedPeriodScope = .month
            multiDrill.setPreviewMultiSource(
                state: DataSourceSelectionState(enabledSources: allThree, usageFilter: .all, selectedPlanSource: .antigravity),
                hasLocalData: localMap,
                quotas: multiQuotas
            )
            let mixedSessions: [SessionSummaryDigest] = [
                SessionSummaryDigest(id: "s1", title: "Phase 3 Multi-Harness Ledger", workspaceLabel: "AGYMonitor", topology: .swarm, dominantModel: .neon, durationSec: 940, costUSD: 64.20, totalTokens: 4_200_000, isPlayable: true, source: .antigravity),
                SessionSummaryDigest(id: "cdx:01a23bb8", title: "Optimize rollout parser & rate_limits", workspaceLabel: "mia", topology: .solo, dominantModel: .other, durationSec: 610, costUSD: 18.40, totalTokens: 22_791_422, isPlayable: true, source: .codex),
                SessionSummaryDigest(id: "cc:sess-09", title: "Fix Keychain mdat read-only probe", workspaceLabel: "CCCostMonitor", topology: .subagentTree, dominantModel: .claude, durationSec: 320, costUSD: 9.85, totalTokens: 1_450_000, isPlayable: true, source: .claudeCode),
            ]
            let target = CostDrillDownTarget.workspace(name: "AGYMonitor", expectedCostUSD: 142.80)
            multiDrill.costDrillDown = CostDrillDownState(phase: .loaded(target: target, sessions: mixedSessions), generation: 1)
            check("v31-multi-cost-drilldown", DemoPopover(store: multiDrill, loc: loc, dark: true), budget: mbMax)

            // 3. Multi-source Empty External Source state (Claude Code enabled with 0 local transcripts)
            let emptyExt = makeStore(tab: .cost)
            let zero = PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0)
            emptyExt.today = zero
            emptyExt.week = zero
            emptyExt.month = zero
            emptyExt.dailyBreakdown = []
            emptyExt.currentMonthLoadPhase = .loaded(CurrentMonthBundle(today: zero, week: zero, month: zero, dailyBreakdown: [], time: nil))
            emptyExt.setPreviewMultiSource(
                state: DataSourceSelectionState(enabledSources: allThree, usageFilter: .claudeCode, selectedPlanSource: .claudeCode),
                hasLocalData: localMap,
                quotas: multiQuotas
            )
            check("v31-multi-cost-empty-claude", DemoPopover(store: emptyExt, loc: Localizer(language: .zhHans), dark: true), budget: mbMax)

            // 4. Multi-source Tokens tab
            let multiTokens = makeStore(tab: .tokens)
            multiTokens.setPreviewMultiSource(
                state: DataSourceSelectionState(enabledSources: allThree, usageFilter: .all, selectedPlanSource: .antigravity),
                hasLocalData: localMap,
                quotas: multiQuotas
            )
            check("v31-multi-tokens", DemoPopover(store: multiTokens, loc: loc, dark: true), budget: mbMax)

            // 5. Multi-source Plan tab: 5H overview strip + AGY / Codex / Claude / NoToken decks (Instrument + Classic)
            for planSrc in [AgentSource.antigravity, .codex, .claudeCode] {
                let ps = makeStore(tab: .subscription, geminiUsed: 42, claudeUsed: 64)
                ps.setPreviewMultiSource(
                    state: DataSourceSelectionState(enabledSources: allThree, usageFilter: .all, selectedPlanSource: planSrc),
                    hasLocalData: localMap,
                    quotas: multiQuotas
                )
                check("v31-multi-plan-\(planSrc.rawValue)", DemoPopover(store: ps, loc: loc, dark: true), budget: mbMax)
            }
            let planNoTok = makeStore(tab: .subscription)
            planNoTok.setPreviewMultiSource(
                state: DataSourceSelectionState(enabledSources: allThree, usageFilter: .all, selectedPlanSource: .claudeCode),
                hasLocalData: localMap,
                quotas: [.codex: .ready(snapshot: codexQuota, source: .live, updatedAt: nowTs, notice: .none), .claudeCode: .noAccount]
            )
            check("v31-multi-plan-claude-notoken", DemoPopover(store: planNoTok, loc: Localizer(language: .zhHans), dark: true), budget: mbMax)

            // 5b. Typed Codex state matrix: scoped-only, stale/expired, and OAuth-only unobserved
            for (tag, snap) in [("scoped", codexScopedQuota), ("expired", codexExpiredQuota), ("auth-only", codexAuthOnlyQuota)] {
                let cs = makeStore(tab: .subscription, geminiUsed: 42, claudeUsed: 64)
                cs.setPreviewMultiSource(
                    state: DataSourceSelectionState(enabledSources: allThree, usageFilter: .all, selectedPlanSource: .codex),
                    hasLocalData: localMap,
                    quotas: [
                        .codex: .ready(snapshot: snap, source: .live, updatedAt: nowTs, notice: .none),
                        .claudeCode: .ready(snapshot: claudeQuota, source: .live, updatedAt: nowTs, notice: .none),
                    ]
                )
                check("v31-multi-plan-codex-\(tag)", DemoPopover(store: cs, loc: loc, dark: true), budget: mbMax)
            }

            // 6. Multi-source Notch (Plan + Cost)
            let notchMultiPlan = makeStore(tab: .subscription, notch: true, geminiUsed: 42, claudeUsed: 64)
            notchMultiPlan.setPreviewMultiSource(
                state: DataSourceSelectionState(enabledSources: allThree, usageFilter: .all, selectedPlanSource: .codex),
                hasLocalData: localMap,
                quotas: multiQuotas
            )
            check("v31-notch-multi-plan", DemoNotch(store: notchMultiPlan, loc: loc), budget: notchMax)

            let notchMultiCost = makeStore(tab: .cost, notch: true)
            notchMultiCost.setPreviewMultiSource(
                state: DataSourceSelectionState(enabledSources: allThree, usageFilter: .all, selectedPlanSource: .antigravity),
                hasLocalData: localMap,
                quotas: multiQuotas
            )
            check("v31-notch-multi-cost", DemoNotch(store: notchMultiCost, loc: loc), budget: notchMax)

            if overflow { exit(2) }
            return
        }

        let dir = args.first ?? "."
        render("cost", DemoPopover(store: makeStore(tab: .cost), loc: loc), to: dir)
        render("tokens", DemoPopover(store: makeStore(tab: .tokens), loc: loc), to: dir)
        render("plan", DemoPopover(store: makeStore(tab: .subscription), loc: loc), to: dir)
        render("time-week", DemoPopover(store: makeStore(tab: .time, range: .week), loc: loc), to: dir)
        render("time-month", DemoPopover(store: makeStore(tab: .time, range: .month), loc: loc), to: dir)
        render("time-year", DemoPopover(store: makeStore(tab: .time, range: .year), loc: loc), to: dir)
        render("session", DemoPopover(store: makeStore(tab: .session), loc: loc), to: dir)
        render("notch", DemoNotch(store: makeStore(tab: .cost, notch: true), loc: loc), to: dir)
    }
}
