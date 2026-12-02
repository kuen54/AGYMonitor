import Combine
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
    func markSeen(_ sessionId: String) { monitor.markSeen(sessionId: sessionId) }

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

    private func dispatchReplay(_ event: ReplayStoreEvent) {
        let effects = ReplayStoreMachine.reduce(&replayState, event: event)
        replayGenBox.set(replayState.timelineGeneration)
        for effect in effects {
            switch effect {
            case .scanIndex(let gen):
                replayService.listRecentMissionsAsync(liveSessionIds: Set(sessions.map(\.sessionId))) { [weak self] m in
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
            appPid: nil, multiplexed: false, cwd: session.cwd, surface: session.entrypoint
        )
        jumper.jump(session: session, target: target, knownTitle: titles[session.sessionId]) { [weak self] outcome in
            switch outcome {
            case .focusedPane:    self?.setJumpHint(nil)
            case .appOnly(let r): self?.setJumpHint(r == .permissionDenied ? "sessionJumpNeedsPermission" : "sessionJumpAppOnly")
            case .failed:         self?.setJumpHint("sessionJumpFailed")
            }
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
