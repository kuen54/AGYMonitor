import Combine
import Darwin
import Foundation

struct AcousticSessionSnapshot: Equatable, Sendable {
    let waitingIds, doneUnseenIds: Set<String>
}

/// Live Antigravity session & Black Box replay store.
final class SessionStore: ObservableObject {
    @Published var sessions: [SessionInfo] = []
    @Published var labels: [String: String] = [:]
    @Published var targets: [String: SessionTarget] = [:]
    @Published var titles: [String: String] = [:]
    @Published var instructions: [String: String] = [:]
    @Published var jumpHint: String?
    @Published var anyDoneUnseen = false
    @Published var doneUnseen: Set<String> = []
    @Published var contextSnapshots: [String: SessionContextSnapshot] = [:]
    @Published var liveTPS: LiveTPSSnapshot = .idle
    @Published var hasCompletedInitialScan = false
    @Published var acousticSnapshot: AcousticSessionSnapshot?
    @Published var deckMode: SessionDeckMode = .live
    @Published var replayState = ReplayStoreState()

    var replayMissions: [ReplayMissionSummary] { replayState.missions }
    var selectedReplayMissionId: String? { replayState.selectedMissionId }
    var activeReplay: ReplayTimeline? { replayState.activeReplay }
    var isReplayIndexLoading: Bool { replayState.isIndexLoading }

    var liveCount: Int { sessions.count }
    var anyBusy: Bool { sessions.contains { $0.status == .busy } }
    var anyWaiting: Bool { sessions.contains { $0.status == .waiting } }

    var groups: [SessionGroup] {
        SessionLogic.grouped(sessions).map { g in
            guard let refined = labels[g.cwd], refined != g.label else { return g }
            return SessionGroup(cwd: g.cwd, label: refined, sessions: g.sessions)
        }
    }

    private lazy var monitor = SessionMonitor { [weak self] in self?.applyScan($0) }
    private let jumper = SessionJumper()
    private var jumpHintBanner = TransientBannerState()
    private var jumpHintClear: DispatchWorkItem?
    private lazy var replayService = SessionReplayService()
    private let replayGenBox = AtomicGenerationBox()

    private final class AtomicGenerationBox: @unchecked Sendable {
        private let lock = NSLock()
        private var current = 0
        func set(_ gen: Int) { lock.withLock { current = gen } }
        func matches(_ expected: Int) -> Bool { lock.withLock { current == expected } }
    }

    private func assign<T: Equatable>(_ kp: ReferenceWritableKeyPath<SessionStore, T>, _ value: T) {
        if self[keyPath: kp] != value { self[keyPath: kp] = value }
    }

    private func applyScan(_ scan: SessionScan) {
        assign(\.sessions, scan.sessions)
        assign(\.labels, scan.labels)
        assign(\.targets, scan.targets)
        assign(\.titles, scan.titles)
        assign(\.instructions, scan.instructions)
        assign(\.anyDoneUnseen, scan.anyDoneUnseen)
        assign(\.doneUnseen, scan.doneUnseenIds)
        assign(\.contextSnapshots, scan.contextSnapshots)
        assign(\.liveTPS, scan.liveTPS)
        assign(\.hasCompletedInitialScan, true)
        let waiting = Set(scan.sessions.lazy.filter { $0.status == .waiting }.map(\.sessionId))
        assign(\.acousticSnapshot, AcousticSessionSnapshot(waitingIds: waiting, doneUnseenIds: scan.doneUnseenIds))
    }

    func startMonitoring() { monitor.start() }
    func setEnabledSources(_ sources: Set<AgentSource>) {
        var normalized = sources
        normalized.insert(.antigravity)
        monitor.setEnabledSources(normalized)
        replayService.setEnabledSources(normalized)
        dispatchReplay(.pruneDisabledSources(normalized, loadFallbackTimeline: deckMode == .blackBox))
        if deckMode == .blackBox && replayState.indexPhase == .idle {
            openBlackBox(force: true)
        }
    }
    func markSeen(_ sessionId: String) { monitor.markSeen(sessionId: sessionId) }
    func trimIdleMemory() { monitor.trimIdleCaches() }

    func setActive(_ active: Bool) {
        if !active { setJumpHint(nil) }
        monitor.setActive(active)
    }

    func stopMonitoring() {
        monitor.stop()
        assign(\.hasCompletedInitialScan, false)
        assign(\.acousticSnapshot, nil)
    }

    func openBlackBox(preferredMissionId: String? = nil, force: Bool = false) {
        dispatchReplay(.openBlackBox(preferredMissionId: preferredMissionId, force: force, now: Date()))
    }

    func selectReplayMission(_ id: String, force: Bool = false) {
        if !id.isEmpty { dispatchReplay(.selectMission(id: id, force: force)) }
    }

    private func expandedLiveSessionIds() -> Set<String> {
        var ids = Set<String>()
        ids.reserveCapacity(sessions.count * 2)
        for s in sessions {
            ids.insert(s.sessionId)
            switch s.source {
            case .codex:       ids.insert("cdx:\(s.sessionId)")
            case .claudeCode:  ids.insert("cc:\(s.sessionId)")
            case .antigravity: break
            }
        }
        return ids
    }

    func queryTopSessions(
        filter: SessionDrillDownFilter,
        sources: Set<AgentSource> = [.antigravity],
        limit: Int = CostDrillDownMachine.maxSessions,
        isCurrent: (@Sendable () -> Bool)? = nil,
        completion: @escaping ([SessionSummaryDigest]) -> Void
    ) {
        replayService.queryTopSessionsAsync(
            filter: filter,
            sources: sources,
            liveSessionIds: expandedLiveSessionIds(),
            limit: limit,
            isCurrent: isCurrent,
            completion: completion
        )
    }

    private func dispatchReplay(_ event: ReplayStoreEvent) {
        let effects = ReplayStoreMachine.reduce(&replayState, event: event)
        replayGenBox.set(replayState.timelineGeneration)
        for effect in effects {
            switch effect {
            case .scanIndex(let gen):
                let ensuredId = replayState.pendingPreferredMissionId ?? replayState.selectedMissionId
                replayService.listRecentMissionsAsync(
                    liveSessionIds: expandedLiveSessionIds(),
                    ensuringMissionId: ensuredId
                ) { [weak self] m in
                    self?.dispatchReplay(.indexLoaded(generation: gen, missions: m, now: Date()))
                }
            case .loadTimeline(let id, let gen):
                let box = replayGenBox
                replayService.loadTimelineAsync(missionId: id, isCurrent: { box.matches(gen) }) { [weak self] tl in
                    self?.dispatchReplay(.timelineLoaded(generation: gen, missionId: id, timeline: tl))
                }
            }
        }
    }

    func jump(_ session: SessionInfo) {
        markSeen(session.sessionId)
        let target = targets[session.sessionId] ?? SessionTarget(
            tty: nil, terminal: .unknown, appName: nil, bundleId: nil,
            appPid: nil, multiplexed: false, cwd: session.cwd, surface: session.surface ?? session.entrypoint
        )
        jumper.jump(session: session, target: target, knownTitle: titles[session.sessionId]) { [weak self] outcome in
            switch outcome {
            case .focusedPane:    self?.setJumpHint(nil)
            case .appOnly(let r): self?.setJumpHint(r == .permissionDenied ? "sessionJumpNeedsPermission" : "sessionJumpAppOnly")
            case .failed:         self?.setJumpHint("sessionJumpFailed")
            }
        }
    }

    /// Discovers a live Antigravity Desktop daemon (`hub_*.json` with live PID) and sends a loopback POST to create a new Desktop session.
    func createNewDesktopSession() {
        let home = NSHomeDirectory()
        DispatchQueue.global(qos: .userInitiated).async {
            let daemonDir = (AGYLocator.surfaceRoot(home: home, surface: .desktop) as NSString).appendingPathComponent("daemon")
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: daemonDir) else { return }
            let hubFiles = entries.filter { $0.hasPrefix("hub_") && $0.hasSuffix(".json") }
                .compactMap { name -> (path: String, mtime: Double)? in
                    let fp = (daemonDir as NSString).appendingPathComponent(name)
                    guard let st = AppFS.stat(fp), !st.isDir else { return nil }
                    return (fp, st.mtime)
                }
                .sorted { $0.mtime > $1.mtime }

            var liveHub: AGYDaemonHubInfo?
            for item in hubFiles {
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: item.path)),
                      let hub = SessionLogic.parseDaemonHubJSON(data) else { continue }
                let rc = kill(pid_t(hub.pid), 0)
                if rc == 0 || (rc == -1 && errno == EPERM) {
                    liveHub = hub
                    break
                }
            }
            guard let hub = liveHub,
                  let url = URL(string: "http://127.0.0.1:\(hub.httpPort)/product.v1.ConversationService/CreateConversation") else { return }

            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 1.5
            cfg.timeoutIntervalForResource = 1.5
            let session = URLSession(configuration: cfg)
            var req = URLRequest(url: url, timeoutInterval: 1.5)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
            req.setValue(hub.csrfToken, forHTTPHeaderField: "x-codeium-csrf-token")
            req.httpBody = Data("{}".utf8)

            let task = session.dataTask(with: req) { _, _, _ in
                session.finishTasksAndInvalidate()
            }
            task.resume()
        }
    }

    private func setJumpHint(_ key: String?) {
        jumpHintClear.cancelAndClear()
        let token = jumpHintBanner.show(key)
        assign(\.jumpHint, jumpHintBanner.messageKey)
        guard let token = token else { return }
        jumpHintClear.schedule(after: 4.5) { [weak self] in
            if let self = self, self.jumpHintBanner.expire(generation: token) { self.jumpHint = self.jumpHintBanner.messageKey }
        }
    }
}
