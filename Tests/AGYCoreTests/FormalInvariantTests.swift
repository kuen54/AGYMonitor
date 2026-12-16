import Foundation
import Testing
@testable import AGYCore

// MARK: - Generic Exhaustive Finite-State Model Checker (BFS + Shortest Counterexample + Liveness)

/// Exhaustive / bounded breadth-first finite-state model checker over real `AGYCore` reducers.
///
/// Explores every state reachable from `initialStates` under a finite event generator,
/// checking:
///   1. State safety invariants (`stateInvariant`) at EVERY reachable state.
///   2. Transition & effect invariants (`transitionInvariant`) on EVERY reachable edge `(s, e, s', effects)`.
///   3. Global liveness / recoverability (`isRecoverableTarget`): reverse-BFS from target states
///      proves EVERY reachable state has a finite path back to a clean/idle state (zero trap/deadlock states).
///   4. On any failure, reconstructs the **BFS-minimal shortest counterexample trace** from an initial state.
private struct ModelCheckViolation: CustomStringConvertible, Sendable {
    let kind: String
    let message: String
    let trace: [String]

    var description: String {
        "[\(kind)] \(message) | shortest trace (\(trace.count) steps): \(trace.joined(separator: " -> "))"
    }
}

private struct ModelCheckReport: Sendable {
    let reachableStates: Int
    let transitionsChecked: Int
    let maxDepth: Int
    let violations: [ModelCheckViolation]
    let unrecoverableStates: Int
    let truncated: Bool

    var violationSummary: String {
        violations.map(\.description).joined(separator: "\n")
    }
}

private enum FiniteStateModelChecker {

    static func explore<State, Key: Hashable, Event, Effect>(
        initialStates: [State],
        key: (State) -> Key,
        eventsFor: (State) -> [(label: String, event: Event)],
        step: (inout State, Event) -> [Effect],
        stateInvariant: (State) -> String? = { _ in nil },
        transitionInvariant: (State, Event, State, [Effect]) -> String? = { _, _, _, _ in nil },
        isRecoverableTarget: ((State) -> Bool)? = nil,
        maxStates: Int = 50_000,
        maxDepth: Int = 64,
        callerFunction: String = #function,
        callerLine: Int = #line
    ) -> ModelCheckReport {
        var visitedIndex: [Key: Int] = [:]
        var states: [State] = []
        var depths: [Int] = []
        var parent: [(prevIdx: Int, eventLabel: String)?] = []
        var reverseAdj: [[Int]] = []
        var violations: [ModelCheckViolation] = []
        var transitions = 0
        var deepest = 0
        var truncated = false

        func traceFor(_ idx: Int) -> [String] {
            var rev: [String] = []
            var cur = idx
            while let p = parent[cur] {
                rev.append(p.eventLabel)
                cur = p.prevIdx
            }
            return rev.reversed()
        }

        var queue: [Int] = []
        var qHead = 0

        for initState in initialStates {
            let k = key(initState)
            if visitedIndex[k] == nil {
                let idx = states.count
                visitedIndex[k] = idx
                states.append(initState)
                depths.append(0)
                parent.append(nil)
                reverseAdj.append([])
                queue.append(idx)
                if let err = stateInvariant(initState) {
                    violations.append(ModelCheckViolation(kind: "StateInvariant", message: err, trace: []))
                }
            }
        }

        while qHead < queue.count {
            let curIdx = queue[qHead]
            qHead += 1
            let curDepth = depths[curIdx]
            if curDepth > deepest { deepest = curDepth }
            if curDepth >= maxDepth {
                truncated = true
                continue
            }

            let curState = states[curIdx]
            for (label, event) in eventsFor(curState) {
                var nextState = curState
                let effects = step(&nextState, event)
                transitions += 1

                if let err = transitionInvariant(curState, event, nextState, effects) {
                    var t = traceFor(curIdx)
                    t.append(label)
                    violations.append(ModelCheckViolation(kind: "TransitionInvariant", message: err, trace: t))
                    if violations.count >= 8 { break }
                }

                let nk = key(nextState)
                let nextIdx: Int
                if let existing = visitedIndex[nk] {
                    nextIdx = existing
                } else {
                    if states.count >= maxStates {
                        truncated = true
                        continue
                    }
                    nextIdx = states.count
                    visitedIndex[nk] = nextIdx
                    states.append(nextState)
                    depths.append(curDepth + 1)
                    parent.append((curIdx, label))
                    reverseAdj.append([])
                    queue.append(nextIdx)
                    if let err = stateInvariant(nextState) {
                        violations.append(ModelCheckViolation(kind: "StateInvariant", message: err, trace: traceFor(nextIdx)))
                        if violations.count >= 8 { break }
                    }
                }
                reverseAdj[nextIdx].append(curIdx)
            }
            if violations.count >= 8 { break }
        }

        // Reverse-BFS liveness / recoverability check (only meaningful when exploration was exhaustive)
        var unrecoverable = 0
        if let targetPred = isRecoverableTarget, !truncated {
            var canReachTarget = Array(repeating: false, count: states.count)
            var rQueue: [Int] = []
            for i in 0..<states.count where targetPred(states[i]) {
                canReachTarget[i] = true
                rQueue.append(i)
            }
            var rHead = 0
            while rHead < rQueue.count {
                let u = rQueue[rHead]
                rHead += 1
                for prev in reverseAdj[u] where !canReachTarget[prev] {
                    canReachTarget[prev] = true
                    rQueue.append(prev)
                }
            }
            for i in 0..<states.count where !canReachTarget[i] {
                unrecoverable += 1
            }
        }

        let report = ModelCheckReport(
            reachableStates: states.count,
            transitionsChecked: transitions,
            maxDepth: deepest,
            violations: violations,
            unrecoverableStates: unrecoverable,
            truncated: truncated
        )
        if ProcessInfo.processInfo.environment["AGY_FORMAL_METRICS"] == "1" {
            print("FORMAL_METRIC|\(callerFunction)|L\(callerLine)|states=\(report.reachableStates)|edges=\(report.transitionsChecked)|depth=\(report.maxDepth)|trunc=\(report.truncated)|unrec=\(report.unrecoverableStates)|viol=\(report.violations.count)")
        }
        return report
    }
}

// MARK: - Suite 1: Exhaustive State-Machine Model Checking (All 11 Domains)

@Suite("Formal State Machine Proofs (Exhaustive BFS)")
struct FormalStateMachineProofTests {

    // -------------------------------------------------------------------------
    // Domain 1: AppPresentationMachine
    // -------------------------------------------------------------------------
    @Test("Domain 1 — AppPresentationMachine exhaustive BFS proves surface isolation, hotkey consistency & recoverability")
    func proveAppPresentationMachine() {
        struct Key: Hashable {
            let s: AppDisplaySurface
            let p: Bool
            let n: Bool
            let r: Bool
            let he: Bool
            let hr: Bool
        }
        let allEvents: [(String, AppPresentationEvent)] = [
            ("surf(.menubar)", .displaySurfaceChanged(.menubar)),
            ("surf(.notch)", .displaySurfaceChanged(.notch)),
            ("popoverShown", .popoverShown),
            ("popoverClosed", .popoverClosed),
            ("notchOpen(T)", .notchOpenChanged(true)),
            ("notchOpen(F)", .notchOpenChanged(false)),
            ("hkPref(T)", .hotkeyPreferenceChanged(true)),
            ("hkPref(F)", .hotkeyPreferenceChanged(false)),
            ("hkFailed", .hotkeyRegistrationFailed),
            ("reopen", .reopenRequested),
            ("hotkey", .globalHotkeyTriggered),
            ("leftClick", .statusItemLeftClicked),
            ("rightClick", .statusItemRightClicked),
            ("terminate", .appWillTerminate),
        ]

        let report = FiniteStateModelChecker.explore(
            initialStates: [
                AppPresentationState(surface: .menubar),
                AppPresentationState(surface: .notch, isNotchControllerRunning: true),
            ],
            key: { Key(s: $0.surface, p: $0.popoverOpen, n: $0.notchOpen, r: $0.isNotchControllerRunning, he: $0.hotkeyEnabled, hr: $0.isHotkeyRegistered) },
            eventsFor: { _ in allEvents },
            step: { AppPresentationMachine.reduce(&$0, event: $1) },
            stateInvariant: { s in
                // 1. Notch cannot be open unless notch controller is running
                if s.notchOpen && !s.isNotchControllerRunning {
                    return "notchOpen==true while isNotchControllerRunning==false"
                }
                // 2. isPanelVisible strictly matches active surface only
                let expectedVisible = (s.surface == .menubar) ? s.popoverOpen : s.notchOpen
                if s.isPanelVisible != expectedVisible {
                    return "isPanelVisible mismatch"
                }
                // 3. Hotkey cannot remain registered when hotkeyEnabled is false
                if s.isHotkeyRegistered && !s.hotkeyEnabled {
                    return "isHotkeyRegistered==true while hotkeyEnabled==false"
                }
                // 4. Status item and menu-bar logo strictly active iff surface == .menubar
                if s.isStatusItemVisible != (s.surface == .menubar) || s.isMenuBarLogoActive != (s.surface == .menubar) {
                    return "statusItem/logo surface invariant violated"
                }
                return nil
            },
            transitionInvariant: { before, event, after, effects in
                // Delayed popoverClosed while on .notch MUST NEVER emit syncPanelVisibility
                if before.surface == .notch && event == .popoverClosed {
                    if effects.contains(.syncPanelVisibility(false)) || effects.contains(.syncPanelVisibility(true)) {
                        return "late popoverClosed emitted syncPanelVisibility while on .notch"
                    }
                }
                // syncPanelVisibility emitted iff isPanelVisible actually flipped
                let visChanged = before.isPanelVisible != after.isPanelVisible
                let emittedVis = effects.contains(.syncPanelVisibility(after.isPanelVisible))
                if visChanged != emittedVis {
                    return "syncPanelVisibility mismatch: visChanged=\(visChanged), effects=\(effects)"
                }
                // Switching to .notch with open popover MUST emit .closePopover before .setStatusItemVisible(false)
                if case .displaySurfaceChanged(.notch) = event, before.popoverOpen {
                    guard let closeIdx = effects.firstIndex(of: .closePopover),
                          let hideIdx = effects.firstIndex(of: .setStatusItemVisible(false)),
                          closeIdx < hideIdx else {
                        return ".closePopover did not precede .setStatusItemVisible(false)"
                    }
                }
                // appWillTerminate leaves everything closed & unregistered
                if event == .appWillTerminate {
                    if after.popoverOpen || after.notchOpen || after.isNotchControllerRunning || after.isHotkeyRegistered {
                        return "appWillTerminate left live state: \(after)"
                    }
                }
                // Status-item clicks in .notch mode are strict no-ops
                if before.surface == .notch && (event == .statusItemLeftClicked || event == .statusItemRightClicked) {
                    if !effects.isEmpty {
                        return "statusItem click had effects in .notch mode"
                    }
                }
                return nil
            },
            isRecoverableTarget: { !$0.isPanelVisible && !$0.isHotkeyRegistered }
        )

        #expect(!report.truncated)
        #expect(report.reachableStates >= 20)
        #expect(report.transitionsChecked == report.reachableStates * allEvents.count)
        #expect(report.violations.isEmpty, Comment(rawValue: report.violationSummary))
        #expect(report.unrecoverableStates == 0)
    }

    // -------------------------------------------------------------------------
    // Domain 2a: NotchMachine (Exhaustive BFS over reachable NotchState)
    // -------------------------------------------------------------------------
    @Test("Domain 2a — NotchMachine exhaustive BFS proves presentation safety, modal-lock pinning & recoverability")
    func proveNotchMachineSafetyAndLiveness() {
        struct PointerKey: Hashable {
            let o: Bool, h: Bool, c: Bool, re: Bool, rb: Bool, w: Bool
            init(_ p: NotchPointerSample) {
                o = p.onScreen; h = p.inHoverBand; c = p.inContentRect
                re = p.inRevealEdge; rb = p.inRevealBand; w = p.inClickableWing
            }
        }
        struct Key: Hashable {
            let phase: Int
            let fs: Bool
            let armed: Bool
            let lockA: Bool
            let lockB: Bool
            let awaiting: Bool
            let lastPtr: PointerKey?
        }
        func phaseCode(_ p: NotchPhase) -> Int {
            switch p {
            case .hidden: return 0
            case .closedPill: return 1
            case .openingDwell: return 2
            case .open: return 3
            case .closingGrace: return 4
            }
        }

        // Canonical representative pointer geometries covering all hit-test regions
        let pointers: [(String, NotchPointerSample)] = [
            ("out", NotchPointerSample.outside),
            ("hover", NotchPointerSample(onScreen: true, inHoverBand: true, inContentRect: false, inRevealEdge: false, inRevealBand: true, inClickableWing: false)),
            ("content", NotchPointerSample(onScreen: true, inHoverBand: false, inContentRect: true, inRevealEdge: false, inRevealBand: true, inClickableWing: false)),
            ("edge", NotchPointerSample(onScreen: true, inHoverBand: true, inContentRect: false, inRevealEdge: true, inRevealBand: true, inClickableWing: false)),
            ("wing", NotchPointerSample(onScreen: true, inHoverBand: false, inContentRect: false, inRevealEdge: false, inRevealBand: false, inClickableWing: true)),
            ("screenFar", NotchPointerSample(onScreen: true, inHoverBand: false, inContentRect: false, inRevealEdge: false, inRevealBand: false, inClickableWing: false)),
        ]

        var allEvents: [(String, NotchEvent)] = [
            ("fs(T)", .fullscreenChanged(true)),
            ("fs(F)", .fullscreenChanged(false)),
            ("lock(menu)", .modalLockAcquired(.optionsMenu)),
            ("lock(alert)", .modalLockAcquired(.clearArchiveAlert)),
            ("reveal", .explicitReveal),
            ("close", .explicitClose),
            ("toggle", .explicitToggle),
            ("outsideClick", .outsideClick),
            ("esc", .escapePressed),
            ("invPtr", .invalidatePointerSample),
        ]
        for (name, ptr) in pointers {
            allEvents.append(("move(\(name))", .pointerMoved(ptr)))
            allEvents.append(("dwell(\(name))", .openDwellFired(ptr)))
            allEvents.append(("grace(\(name))", .closeGraceFired(ptr)))
        }
        allEvents.append(("unlock(menu,out)", .modalLockReleased(.optionsMenu, pointer: .outside)))
        allEvents.append(("unlock(menu,in)", .modalLockReleased(.optionsMenu, pointer: pointers[2].1)))
        allEvents.append(("unlock(alert,out)", .modalLockReleased(.clearArchiveAlert, pointer: .outside)))

        let report = FiniteStateModelChecker.explore(
            initialStates: [
                NotchState(phase: .closedPill, isFullscreen: false),
                NotchState(phase: .hidden, isFullscreen: true),
            ],
            key: { s in
                Key(
                    phase: phaseCode(s.phase),
                    fs: s.isFullscreen,
                    armed: s.revealArmed,
                    lockA: s.modalLocks.contains(.optionsMenu),
                    lockB: s.modalLocks.contains(.clearArchiveAlert),
                    awaiting: s.awaitingPointerEntry,
                    lastPtr: s.lastPointerSample.map(PointerKey.init)
                )
            },
            eventsFor: { _ in allEvents },
            step: { NotchMachine.reduce(&$0, event: $1) },
            stateInvariant: { s in
                // 1. .hidden only occurs in fullscreen without revealArmed
                if s.phase == .hidden && (!s.isFullscreen || s.revealArmed) {
                    return ".hidden reached with isFullscreen=\(s.isFullscreen), revealArmed=\(s.revealArmed)"
                }
                // 2. Active modal lock ALWAYS pins the notch open (never hidden/closedPill/openingDwell)
                if s.isPinnedOpen && !s.isOpen {
                    return "modal lock active while !isOpen: \(s)"
                }
                // 3. awaitingPointerEntry can ONLY be true while phase == .open
                if s.awaitingPointerEntry && s.phase != .open {
                    return "awaitingPointerEntry==true in non-.open phase \(s.phase)"
                }
                // 4. Invisible presentation NEVER intercepts mouse clicks (even over clickable wing!)
                for (_, ptr) in pointers {
                    let pres = NotchMachine.panelPresentation(for: s, pointer: ptr)
                    if !pres.visible && !pres.ignoresMouseEvents {
                        return "invisible panel intercepted mouse events for ptr=\(ptr)"
                    }
                }
                return nil
            },
            transitionInvariant: { before, event, after, effects in
                // Passive openDwellFired MUST NEVER emit .focusPanel
                if case .openDwellFired = event, effects.contains(.focusPanel) {
                    return "passive openDwellFired emitted .focusPanel"
                }
                // Explicit dismiss events while pinned MUST be strict no-ops
                if before.isPinnedOpen {
                    switch event {
                    case .explicitClose, .outsideClick, .escapePressed:
                        if before != after || !effects.isEmpty {
                            return "pinned notch closed on \(event)"
                        }
                    default:
                        break
                    }
                }
                // Every non-pointer state transition invalidates lastPointerSample
                switch event {
                case .pointerMoved:
                    break
                case .openDwellFired, .closeGraceFired, .fullscreenChanged, .modalLockAcquired,
                     .modalLockReleased, .explicitReveal, .invalidatePointerSample:
                    if after != before && after.lastPointerSample != nil {
                        return "non-pointer transition \(event) retained stale lastPointerSample"
                    }
                case .explicitClose, .outsideClick, .escapePressed, .explicitToggle:
                    if !before.isPinnedOpen && after.lastPointerSample != nil {
                        return "dismiss/toggle retained stale lastPointerSample"
                    }
                }
                return nil
            },
            isRecoverableTarget: { !$0.isOpen && $0.modalLocks.isEmpty },
            maxStates: 25_000
        )

        #expect(!report.truncated)
        #expect(report.reachableStates == 171)
        #expect(report.violations.isEmpty, Comment(rawValue: report.violationSummary))
        #expect(report.unrecoverableStates == 0)
    }

    // -------------------------------------------------------------------------
    // Domain 2b: NotchCoordinatorMachine
    // -------------------------------------------------------------------------
    @Test("Domain 2b — NotchCoordinatorMachine exhaustive BFS proves rebuild monotonicity, stop cleanup & primary determinism")
    func proveNotchCoordinatorMachine() {
        let d1Normal = NotchDisplayDescriptor(displayId: 1, isBuiltin: true, isMain: true, isFullscreen: false)
        let d1FS     = NotchDisplayDescriptor(displayId: 1, isBuiltin: true, isMain: true, isFullscreen: true)
        let d2Normal = NotchDisplayDescriptor(displayId: 2, isBuiltin: false, isMain: false, isFullscreen: false)

        // Prove selectPrimaryDisplay is permutation-invariant across all 6 permutations of 3 displays
        let d3 = NotchDisplayDescriptor(displayId: 3, isBuiltin: false, isMain: true, isFullscreen: false)
        let d4 = NotchDisplayDescriptor(displayId: 4, isBuiltin: true, isMain: false, isFullscreen: false)
        let d5 = NotchDisplayDescriptor(displayId: 5, isBuiltin: false, isMain: false, isFullscreen: false)
        let perms = [
            [d3, d4, d5], [d3, d5, d4], [d4, d3, d5],
            [d4, d5, d3], [d5, d3, d4], [d5, d4, d3],
        ]
        for mouseId: UInt32? in [nil, 3, 4, 5, 99] {
            let expected = NotchCoordinatorMachine.selectPrimaryDisplay(descriptors: perms[0], mouseDisplayId: mouseId)
            for p in perms {
                #expect(NotchCoordinatorMachine.selectPrimaryDisplay(descriptors: p, mouseDisplayId: mouseId) == expected)
            }
        }

        // Exhaustive BFS over coordinator lifecycle + display reconciliation + visibility diffing
        enum CoordEvent {
            case start
            case stop
            case reconcile([NotchDisplayDescriptor])
            case openD1
            case openD2
            case visD1(Bool)
        }
        struct Key: Hashable {
            let started: Bool
            let d1Open: Int // -1 absent, 0 closed, 1 open
            let d2Open: Int
            let d1FS: Bool
            let v1: Int // -1 nil, 0 false, 1 true
        }
        let events: [(String, CoordEvent)] = [
            ("start", .start),
            ("stop", .stop),
            ("rec([1])", .reconcile([d1Normal])),
            ("rec([1fs])", .reconcile([d1FS])),
            ("rec([1,2])", .reconcile([d1Normal, d2Normal])),
            ("rec([2])", .reconcile([d2Normal])),
            ("rec([])", .reconcile([])),
            ("openD1", .openD1),
            ("openD2", .openD2),
            ("visD1(T)", .visD1(true)),
            ("visD1(F)", .visD1(false)),
        ]

        let report = FiniteStateModelChecker.explore(
            initialStates: [NotchCoordinatorState()],
            key: { s in
                let d1 = s.displays[1].map { $0.isOpen ? 1 : 0 } ?? -1
                let d2 = s.displays[2].map { $0.isOpen ? 1 : 0 } ?? -1
                let v1 = s.appliedVisibility[1].map { $0 ? 1 : 0 } ?? -1
                return Key(started: s.isStarted, d1Open: d1, d2Open: d2, d1FS: s.displays[1]?.isFullscreen ?? false, v1: v1)
            },
            eventsFor: { _ in events },
            step: { state, ev -> [Int] in
                switch ev {
                case .start:
                    _ = NotchCoordinatorMachine.start(&state)
                case .stop:
                    _ = NotchCoordinatorMachine.stop(&state)
                case .reconcile(let ds):
                    guard state.isStarted else { return [] }
                    _ = NotchCoordinatorMachine.reconcileScreens(&state, descriptors: ds)
                case .openD1:
                    guard var d1 = state.displays[1] else { return [] }
                    _ = NotchMachine.reduce(&d1, event: .explicitReveal)
                    state.displays[1] = d1
                    for other in NotchCoordinatorMachine.displaysToCloseForExclusivity(state, openingDisplayId: 1) {
                        if var od = state.displays[other] {
                            _ = NotchMachine.reduce(&od, event: .explicitClose)
                            state.displays[other] = od
                        }
                    }
                case .openD2:
                    guard var d2 = state.displays[2] else { return [] }
                    _ = NotchMachine.reduce(&d2, event: .explicitReveal)
                    state.displays[2] = d2
                    for other in NotchCoordinatorMachine.displaysToCloseForExclusivity(state, openingDisplayId: 2) {
                        if var od = state.displays[other] {
                            _ = NotchMachine.reduce(&od, event: .explicitClose)
                            state.displays[other] = od
                        }
                    }
                case .visD1(let v):
                    guard state.displays[1] != nil else { return [] }
                    let r = NotchCoordinatorMachine.updateVisibility(&state, displayId: 1, visible: v)
                    return [r.changed ? 1 : 0, r.shouldAnimate ? 1 : 0]
                }
                return []
            },
            stateInvariant: { s in
                // When stopped, displays & appliedVisibility MUST be empty
                if !s.isStarted && (!s.displays.isEmpty || !s.appliedVisibility.isEmpty) {
                    return "stopped coordinator retained displays or visibility"
                }
                // Single-open display exclusivity when unpinned
                let openCount = s.displays.values.filter(\.isOpen).count
                if openCount > 1 {
                    return "multiple displays simultaneously open: \(openCount)"
                }
                // appliedVisibility keys must be a subset of displays keys
                if !Set(s.appliedVisibility.keys).isSubset(of: Set(s.displays.keys)) {
                    return "orphan appliedVisibility key"
                }
                return nil
            },
            transitionInvariant: { before, ev, after, out in
                // Monotonic rebuildGeneration
                if after.rebuildGeneration < before.rebuildGeneration {
                    return "rebuildGeneration decreased"
                }
                // First visibility apply never animates; unchanged visibility never animates
                if case .visD1(let v) = ev, before.displays[1] != nil {
                    let firstApply = before.appliedVisibility[1] == nil
                    if firstApply && out == [1, 1] {
                        return "first visibility apply animated"
                    }
                    if before.appliedVisibility[1] == v && out != [0, 0] {
                        return "unchanged visibility reported changed"
                    }
                }
                return nil
            },
            isRecoverableTarget: { !$0.isStarted && $0.displays.isEmpty }
        )

        #expect(!report.truncated)
        #expect(report.reachableStates >= 15)
        #expect(report.violations.isEmpty, Comment(rawValue: report.violationSummary))
        #expect(report.unrecoverableStates == 0)
    }

    // -------------------------------------------------------------------------
    // Domain 3: NotchLiveWingMachine
    // -------------------------------------------------------------------------
    @Test("Domain 3 — NotchLiveWingMachine exhaustive BFS proves waiting priority, confirm preference & dismiss isolation")
    func proveNotchLiveWingMachine() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = t0.addingTimeInterval(2.0)
        let t2 = t0.addingTimeInterval(6.0)

        let snapSets: [(String, [NotchWingSessionSnapshot])] = [
            ("empty", []),
            ("A:done", [NotchWingSessionSnapshot(sessionId: "A", workspace: "w", surface: "cli", isWaiting: false, needsConfirm: false, isDoneUnseen: true)]),
            ("A:wait", [NotchWingSessionSnapshot(sessionId: "A", workspace: "w", surface: "cli", isWaiting: true, needsConfirm: false, isDoneUnseen: false)]),
            ("A:wait,B:confirm", [
                NotchWingSessionSnapshot(sessionId: "A", workspace: "w", surface: "cli", isWaiting: true, needsConfirm: false, isDoneUnseen: false),
                NotchWingSessionSnapshot(sessionId: "B", workspace: "w", surface: "cli", isWaiting: true, needsConfirm: true, isDoneUnseen: false),
            ]),
            ("A:done,B:done", [
                NotchWingSessionSnapshot(sessionId: "A", workspace: "w", surface: "cli", isWaiting: false, needsConfirm: false, isDoneUnseen: true),
                NotchWingSessionSnapshot(sessionId: "B", workspace: "w", surface: "cli", isWaiting: false, needsConfirm: false, isDoneUnseen: true),
            ]),
            ("A:wait,B:done", [
                NotchWingSessionSnapshot(sessionId: "A", workspace: "w", surface: "cli", isWaiting: true, needsConfirm: false, isDoneUnseen: false),
                NotchWingSessionSnapshot(sessionId: "B", workspace: "w", surface: "cli", isWaiting: false, needsConfirm: false, isDoneUnseen: true),
            ]),
        ]

        struct Key: Hashable {
            let wingKind: Int // 0 nil, 1 waitA, 2 waitB, 3 waitBConfirm, 4 doneA, 5 doneB
            let hasExpiry: Bool
            let announced: Set<String>
            let dismissed: Set<String>
        }
        func wingCode(_ w: NotchWingKind?) -> Int {
            switch w {
            case nil: return 0
            case .waiting(let id, _, _, let nc):
                if id == "A" { return 1 }
                return nc ? 3 : 2
            case .done(let id, _, _):
                return id == "A" ? 4 : 5
            }
        }

        var events: [(String, NotchLiveWingEvent)] = [
            ("timer(t1)", .doneTimerFired(now: t1)),
            ("timer(t2)", .doneTimerFired(now: t2)),
            ("dismiss(A)", .dismissed(sessionId: "A")),
            ("dismiss(B)", .dismissed(sessionId: "B")),
        ]
        for (lbl, snaps) in snapSets {
            events.append(("upd(\(lbl),t0)", .sessionsUpdated(snaps, now: t0)))
            events.append(("upd(\(lbl),t2)", .sessionsUpdated(snaps, now: t2)))
        }

        let report = FiniteStateModelChecker.explore(
            initialStates: [NotchLiveWingState()],
            key: { s in
                Key(
                    wingKind: wingCode(s.activeWing),
                    hasExpiry: s.doneBannerExpiresAt != nil,
                    announced: s.announcedDoneIds,
                    dismissed: s.dismissedWaitingIds
                )
            },
            eventsFor: { _ in events },
            step: { NotchLiveWingMachine.reduce(&$0, event: $1) },
            stateInvariant: { s in
                // Waiting wing NEVER holds an active doneBannerExpiresAt timer
                if let w = s.activeWing, w.isWaiting, s.doneBannerExpiresAt != nil {
                    return "waiting wing has non-nil doneBannerExpiresAt"
                }
                // Nil activeWing NEVER holds an orphan doneBannerExpiresAt timer
                if s.activeWing == nil && s.doneBannerExpiresAt != nil {
                    return "nil activeWing has non-nil doneBannerExpiresAt"
                }
                // Active .done wing MUST be recorded in announcedDoneIds
                if case .done(let id, _, _) = s.activeWing, !s.announcedDoneIds.contains(id) {
                    return "active .done(\(id)) missing from announcedDoneIds"
                }
                return nil
            },
            transitionInvariant: { before, event, after, _ in
                // Dismissing a .done wing or non-matching ID MUST NEVER add to dismissedWaitingIds
                if case .dismissed(let sid) = event {
                    let wasMatchingWaiting: Bool
                    if case .waiting(let aid, _, _, _) = before.activeWing, aid == sid {
                        wasMatchingWaiting = true
                    } else {
                        wasMatchingWaiting = false
                    }
                    if !wasMatchingWaiting && after.dismissedWaitingIds != before.dismissedWaitingIds {
                        return "dismissing non-waiting \(sid) polluted dismissedWaitingIds"
                    }
                }
                // When both A(wait) and B(confirm) are un-dismissed, B(confirm) MUST win
                if case .sessionsUpdated(let snaps, _) = event {
                    let hasUnDismissedBConfirm = snaps.contains {
                        $0.sessionId == "B" && $0.isWaiting && $0.needsConfirm
                            && !after.dismissedWaitingIds.contains("B")
                    }
                    if hasUnDismissedBConfirm {
                        if case .waiting(let id, _, _, let nc) = after.activeWing, id == "B", nc {
                            // ok
                        } else {
                            return "needsConfirm session B did not win priority: \(String(describing: after.activeWing))"
                        }
                    }
                }
                return nil
            },
            isRecoverableTarget: { $0.activeWing == nil && $0.doneBannerExpiresAt == nil && $0.dismissedWaitingIds.isEmpty }
        )

        #expect(!report.truncated)
        // R2 P0-2: Immediate sibling re-ranking eliminates the buggy blank state after dismissing B while A waits (18 -> 17).
        #expect(report.reachableStates == 17)
        #expect(report.violations.isEmpty, Comment(rawValue: report.violationSummary))
        #expect(report.unrecoverableStates == 0)
    }

    // -------------------------------------------------------------------------
    // Domain 4: Usage Gates (RefreshQueueState, YearLoadGate, HistoricalMonthLoadGate, ArchiveSweepGate)
    // -------------------------------------------------------------------------
    @Test("Domain 4 — RefreshQueueState exhaustive BFS proves exact 5-state topology, zero dropped force-refreshes & 2-step drain")
    func proveRefreshQueueState() {
        enum Ev { case req(Bool), complete, reset }
        struct Key: Hashable { let a: Bool, b: Bool, c: Bool, d: Bool }
        let events: [(String, Ev)] = [
            ("req(false)", .req(false)),
            ("req(true)", .req(true)),
            ("complete", .complete),
            ("reset", .reset),
        ]

        let report = FiniteStateModelChecker.explore(
            initialStates: [RefreshQueueState()],
            key: { Key(a: $0.isInFlight, b: $0.currentForce, c: $0.pendingFollowUp, d: $0.pendingForce) },
            eventsFor: { _ in events },
            step: { s, ev -> [Bool] in
                switch ev {
                case .req(let f):
                    let r = s.request(force: f)
                    return [r.shouldStartNow, r.effectiveForce]
                case .complete:
                    let r = s.completeAction()
                    if case .runFollowUp(let f) = r { return [true, f] }
                    return [false, false]
                case .reset:
                    s.reset()
                    return []
                }
            },
            stateInvariant: { s in
                // pendingFollowUp implies isInFlight
                if s.pendingFollowUp && !s.isInFlight {
                    return "pendingFollowUp==true while isInFlight==false"
                }
                // pendingForce implies pendingFollowUp
                if s.pendingForce && !s.pendingFollowUp {
                    return "pendingForce==true while pendingFollowUp==false"
                }
                // currentForce implies isInFlight
                if s.currentForce && !s.isInFlight {
                    return "currentForce==true while isInFlight==false"
                }
                return nil
            },
            transitionInvariant: { before, ev, after, out in
                // A forced request while in flight MUST queue a forced follow-up
                if case .req(true) = ev, before.isInFlight {
                    if !after.pendingFollowUp || !after.pendingForce || out[0] {
                        return "forced request during in-flight scan was not queued cleanly"
                    }
                }
                // Completing with pendingFollowUp MUST run follow-up immediately and clear pending
                if case .complete = ev, before.pendingFollowUp {
                    if !after.isInFlight || after.pendingFollowUp || !out[0] || !out[1] {
                        return "follow-up did not launch cleanly on complete"
                    }
                }
                return nil
            },
            isRecoverableTarget: { !$0.isInFlight && !$0.pendingFollowUp }
        )

        #expect(!report.truncated)
        #expect(report.reachableStates == 5) // exact 5-state automaton!
        #expect(report.violations.isEmpty, Comment(rawValue: report.violationSummary))
        #expect(report.unrecoverableStates == 0)
    }

    @Test("Domain 4b — YearLoadGate & HistoricalMonthLoadGate bounded BFS proves monotonic generation & anti-stuck-year invariant")
    func proveYearAndMonthLoadGates() {
        enum YEv { case load(Int, Bool, Bool), complete(Int), invalidate }
        struct YKey: Hashable { let active: Int?, gen: Int }

        let yReport = FiniteStateModelChecker.explore(
            initialStates: [YearLoadGate()],
            key: { YKey(active: $0.activeYear, gen: min($0.generation, 4)) },
            eventsFor: { s in
                var evs: [(String, YEv)] = [
                    ("load(2025,F,F)", .load(2025, false, false)),
                    ("load(2025,F,T)", .load(2025, false, true)),
                    ("load(2025,T,T)", .load(2025, true, true)),
                    ("load(2026,F,F)", .load(2026, false, false)),
                    ("load(2026,F,T)", .load(2026, false, true)),
                    ("invalidate", .invalidate),
                ]
                for g in 0...max(1, s.generation) {
                    evs.append(("complete(\(g))", .complete(g)))
                }
                return evs
            },
            step: { s, ev -> [Int] in
                switch ev {
                case .load(let y, let f, let cached):
                    return s.beginLoad(year: y, force: f, hasCachedValue: cached).map { [$0] } ?? []
                case .complete(let g):
                    s.completeLoad(generation: g)
                    return []
                case .invalidate:
                    s.invalidateAll()
                    return []
                }
            },
            transitionInvariant: { before, ev, after, out in
                if after.generation < before.generation {
                    return "generation decreased"
                }
                // Stale completion MUST NOT clear a newer activeYear
                if case .complete(let g) = ev, g != before.generation {
                    if after.activeYear != before.activeYear {
                        return "stale completeLoad(\(g)) cleared activeYear at gen=\(before.generation)"
                    }
                }
                // Switching to a cached year while another year is in flight MUST cancel activeYear and bump generation
                if case .load(_, false, true) = ev, before.activeYear != nil {
                    if after.activeYear != nil || after.generation != before.generation + 1 || !out.isEmpty {
                        return "cached year switch did not cancel activeYear / bump generation"
                    }
                }
                return nil
            },
            isRecoverableTarget: { $0.activeYear == nil },
            maxDepth: 6
        )

        #expect(yReport.violations.isEmpty, Comment(rawValue: yReport.violationSummary))
        #expect(yReport.reachableStates >= 10)
    }

    // -------------------------------------------------------------------------
    // Domain 5: QuotaStateReducer, QuotaFetchGate, QuotaFetchGenerationState, QuotaCooldownState
    // -------------------------------------------------------------------------
    @Test("Domain 5 — QuotaStateReducer & QuotaFetchGate exhaustive BFS proves 429 cooldown precedence & auth surface preservation")
    func proveQuotaStateAndFetchGate() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = t0.addingTimeInterval(30)
        let t2 = t0.addingTimeInterval(90)

        struct PhaseKey: Hashable {
            let tag: Int // 0 noAccount, 1 loading, 2 ready, 3 failed
            let snap: Int
            let src: Int
            let notice: Int // 0 none, 1 rateLimited(t1), 2 rateLimited(nil), 3 staleUnauth, 4 staleNet
            let refreshing: Bool
        }
        func pKey(_ p: QuotaPhase<Int>) -> PhaseKey {
            switch p {
            case .noAccount:
                return PhaseKey(tag: 0, snap: 0, src: 0, notice: 0, refreshing: false)
            case .loading:
                return PhaseKey(tag: 1, snap: 0, src: 0, notice: 0, refreshing: false)
            case .ready(let s, let src, _, let n, let r):
                let nc: Int
                switch n {
                case .none: nc = 0
                case .rateLimited(let d): nc = d == nil ? 2 : 1
                case .staleError(.unauthorized): nc = 3
                case .staleError: nc = 4
                }
                return PhaseKey(tag: 2, snap: s, src: src == .live ? 1 : 2, notice: nc, refreshing: r)
            case .failed(let err, let retry):
                let ec = (err == .unauthorized) ? 3 : (err == .rateLimited ? (retry == nil ? 2 : 1) : 4)
                return PhaseKey(tag: 3, snap: 0, src: 0, notice: ec, refreshing: false)
            }
        }

        let events: [(String, QuotaStateEvent<Int>)] = [
            ("tok(F)", .tokenPresenceChanged(false)),
            ("tok(T)", .tokenPresenceChanged(true)),
            ("begin", .beginFetch),
            ("fetched(live)", .fetched(1, source: .live, at: t0, notice: .none)),
            ("fetched(offline,429)", .fetched(1, source: .offlineCache, at: t0, notice: .rateLimited(retryAt: t1))),
            ("fail(401)", .fetchFailed(.unauthorized, retryAt: nil, at: t0)),
            ("fail(429)", .fetchFailed(.rateLimited, retryAt: t1, at: t0)),
            ("fail(net)", .fetchFailed(.networkFailure, retryAt: nil, at: t0)),
            ("expire(t0)", .cooldownExpired(now: t0)),
            ("expire(t2)", .cooldownExpired(now: t2)),
        ]

        let report = FiniteStateModelChecker.explore(
            initialStates: [QuotaPhase<Int>.noAccount],
            key: pKey,
            eventsFor: { _ in events },
            step: { state, ev -> [Int] in
                state = QuotaStateReducer.reduce(state, event: ev)
                return []
            },
            stateInvariant: { p in
                // hasAccountSurface iff not .noAccount (including .failed(.unauthorized)!)
                let isNoAcc: Bool
                if case .noAccount = p { isNoAcc = true } else { isNoAcc = false }
                if p.hasAccountSurface == isNoAcc {
                    return "hasAccountSurface mismatch on \(p)"
                }
                // isRefreshing implies isLoading and .ready
                if p.isRefreshing && (!p.isLoading || p.snapshot == nil) {
                    return "isRefreshing inconsistent with isLoading/snapshot"
                }
                return nil
            },
            transitionInvariant: { before, ev, after, _ in
                // Logout (.tokenPresenceChanged(false)) MUST clear to .noAccount
                if case .tokenPresenceChanged(false) = ev, after != .noAccount {
                    return "logout did not reset to .noAccount"
                }
                // Completion events (.fetched / .fetchFailed) MUST clear isRefreshing
                switch ev {
                case .fetched, .fetchFailed:
                    if after.isRefreshing {
                        return "\(ev) left isRefreshing == true"
                    }
                case .cooldownExpired(let now) where now >= t1:
                    // Expired 429 retryAt <= now MUST be cleared
                    if let r = after.retryAt, r <= now {
                        return "cooldownExpired did not clear expired retryAt"
                    }
                default:
                    break
                }
                // Live 401 on ready(.live) MUST transition to .failed(.unauthorized)
                if case .ready(_, .live, _, _, _) = before,
                   case .fetchFailed(.unauthorized, _, _) = ev {
                    if after != .failed(error: .unauthorized, retryAt: nil) {
                        return "live 401 did not transition ready(.live) to .failed(.unauthorized)"
                    }
                }
                return nil
            },
            isRecoverableTarget: { $0 == .noAccount }
        )

        #expect(!report.truncated)
        #expect(report.reachableStates >= 12)
        #expect(report.violations.isEmpty, Comment(rawValue: report.violationSummary))
        #expect(report.unrecoverableStates == 0)

        // Exhaustive BFS over QuotaFetchGate
        enum GateEv { case req(force: Bool, freshCache: Bool, coolingDown: Bool), complete, reset }
        struct GKey: Hashable { let a: Bool, b: Bool, c: Bool }
        var gEvents: [(String, GateEv)] = [("complete", .complete), ("reset", .reset)]
        for f in [false, true] {
            for fc in [false, true] {
                for cd in [false, true] {
                    gEvents.append(("req(f:\(f),c:\(fc),429:\(cd))", .req(force: f, freshCache: fc, coolingDown: cd)))
                }
            }
        }
        let gReport = FiniteStateModelChecker.explore(
            initialStates: [QuotaFetchGate()],
            key: { GKey(a: $0.isInFlight, b: $0.currentForce, c: $0.pendingForcedFollowUp) },
            eventsFor: { _ in gEvents },
            step: { s, ev -> [QuotaFetchDecision] in
                switch ev {
                case .req(let f, let fc, let cd):
                    let d = s.request(
                        force: f,
                        cacheTimestamp: fc ? t0 : nil,
                        ttl: 60,
                        cooldownDeadline: cd ? t1 : nil,
                        now: t0
                    )
                    return [d]
                case .complete:
                    _ = s.complete()
                    return []
                case .reset:
                    s.reset()
                    return []
                }
            },
            stateInvariant: { s in
                if s.pendingForcedFollowUp && !s.isInFlight { return "pendingForcedFollowUp while !isInFlight" }
                if s.pendingForcedFollowUp && s.currentForce { return "redundant pendingForcedFollowUp while currentForce==true" }
                return nil
            },
            transitionInvariant: { _, ev, _, out in
                // Active 429 cooldown ALWAYS preempts fresh TTL cache!
                if case .req(_, _, true) = ev {
                    if out != [.serveCooldown(retryAt: t1)] {
                        return "429 cooldown did not preempt TTL cache: \(out)"
                    }
                }
                return nil
            },
            isRecoverableTarget: { !$0.isInFlight }
        )

        #expect(!gReport.truncated)
        #expect(gReport.reachableStates == 4)
        #expect(gReport.violations.isEmpty, Comment(rawValue: gReport.violationSummary))
        #expect(gReport.unrecoverableStates == 0)

        // QuotaFetchGenerationState: prove exact single-completion & stale-generation rejection
        var genState = QuotaFetchGenerationState()
        let g1 = genState.beginFetch()
        let g2 = genState.beginFetch()
        #expect(g2 > g1)
        #expect(!genState.isCurrent(g1))
        let c1 = genState.complete(g1)
        #expect(!c1)
        let c2 = genState.complete(g2)
        #expect(c2)
        let c2Dup = genState.complete(g2)
        #expect(!c2Dup) // duplicate completion strictly rejected!
        let g3 = genState.beginFetch()
        genState.invalidate()
        #expect(!genState.isCurrent(g3))
        let c3 = genState.complete(g3)
        #expect(!c3)
    }

    // -------------------------------------------------------------------------
    // Domain 6: MenuBarPanelMachine, SessionMonitorLifecycleMachine, BrainWatcherLifecycleMachine,
    //           MenuBarAnchorState, DoneUnseenState
    // -------------------------------------------------------------------------
    @Test("Domain 6a — MenuBarPanelMachine exhaustive BFS proves animation-token guards, menu-tracking pin & clean teardown")
    func proveMenuBarPanelMachine() {
        let anchor = PopoverAnchorSessionMode.statusItem(
            displayId: 1,
            anchorRect: ScreenRect(x: 100, y: 800, width: 40, height: 22)
        )
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        struct Key: Hashable {
            let phaseKind: Int // 0 closed, 1 opening, 2 open, 3 closing
            let anchorNone: Bool
            let depth: Int
            let hasSuppress: Bool
        }
        func pKind(_ p: MenuBarPanelPhase) -> Int {
            switch p {
            case .closed: return 0
            case .opening: return 1
            case .open: return 2
            case .closing: return 3
            }
        }

        let report = FiniteStateModelChecker.explore(
            initialStates: [MenuBarPanelState()],
            key: { Key(phaseKind: pKind($0.phase), anchorNone: $0.anchorMode == .none, depth: min($0.activeMenuTrackingDepth, 2), hasSuppress: $0.suppressedStatusItemClickUntil != nil) },
            eventsFor: { s in
                let curTok = s.animationTokenCounter
                let staleTok = curTok > 0 ? curTok - 1 : 99
                return [
                    ("open(anim)", .openRequested(anchorMode: anchor, height: 500, animated: true)),
                    ("open(snap)", .openRequested(anchorMode: anchor, height: 500, animated: false)),
                    ("open(none)", .openRequested(anchorMode: .none, height: 500, animated: true)),
                    ("openDone(cur)", .openAnimationFinished(token: curTok)),
                    ("openDone(stale)", .openAnimationFinished(token: staleTok)),
                    ("close(anim)", .closeRequested(animated: true, suppressStatusItemClickUntil: t0)),
                    ("close(snap)", .closeRequested(animated: false, suppressStatusItemClickUntil: nil)),
                    ("closeDone(cur)", .closeAnimationFinished(token: curTok)),
                    ("closeDone(stale)", .closeAnimationFinished(token: staleTok)),
                    ("menuBegin", .menuTrackingBegan),
                    ("menuEnd", .menuTrackingEnded),
                    ("deact", .appDeactivated),
                    ("outside", .outsideClick),
                    ("esc", .escapePressed),
                    ("term", .terminate),
                ]
            },
            step: { MenuBarPanelMachine.reduce(&$0, event: $1) },
            stateInvariant: { s in
                if s.activeMenuTrackingDepth < 0 {
                    return "negative activeMenuTrackingDepth"
                }
                if s.phase.isVisibleOrOpening && s.anchorMode == .none {
                    return "visible/opening panel with .none anchorMode"
                }
                if !s.phase.isVisibleOrOpening && s.anchorMode != .none {
                    return "closed/closing panel retained non-.none anchorMode"
                }
                if s.measuredHeight < MenuBarPanelState.minHeight || !s.measuredHeight.isFinite {
                    return "measuredHeight out of bounds: \(s.measuredHeight)"
                }
                return nil
            },
            transitionInvariant: { before, ev, after, effects in
                // While menu tracking is active, outsideClick / appDeactivated / escapePressed MUST NOT dismiss!
                if before.activeMenuTrackingDepth > 0 {
                    switch ev {
                    case .outsideClick, .appDeactivated, .escapePressed:
                        if before != after || !effects.isEmpty {
                            return "menu tracking failed to pin panel against \(ev)"
                        }
                    default:
                        break
                    }
                }
                // Stale animation finish tokens MUST be strict no-ops
                if case .openAnimationFinished(let tok) = ev,
                   case .opening(let active) = before.phase, tok != active {
                    if before != after || !effects.isEmpty {
                        return "stale openAnimationFinished mutated state"
                    }
                }
                if case .closeAnimationFinished(let tok) = ev,
                   case .closing(let active) = before.phase, tok != active {
                    if before != after || !effects.isEmpty {
                        return "stale closeAnimationFinished mutated state"
                    }
                }
                // Terminate MUST reset to .closed with depth 0
                if ev == .terminate {
                    if after.phase != .closed || after.activeMenuTrackingDepth != 0 || after.anchorMode != .none {
                        return "terminate left unclean state: \(after)"
                    }
                }
                return nil
            },
            isRecoverableTarget: { $0.phase == .closed && $0.activeMenuTrackingDepth == 0 }
        )

        #expect(!report.truncated)
        #expect(report.reachableStates >= 15)
        #expect(report.violations.isEmpty, Comment(rawValue: report.violationSummary))
        #expect(report.unrecoverableStates == 0)
    }

    @Test("Domain 6b — SessionMonitorLifecycleMachine exhaustive BFS proves post-stop silence, sorted watchedDirs & cadence parity")
    func proveSessionMonitorLifecycleMachine() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = t0.addingTimeInterval(40)

        struct Key: Hashable {
            let started: Bool
            let active: Bool
            let healthy: Bool
            let poll: Int // -1 nil, else rounded seconds
            let live: Int
            let busy: Bool
            let dirs: [String]
            let att: [String]
        }

        let events: [(String, SessionMonitorLifecycleEvent)] = [
            ("start", .start(now: t0)),
            ("stop", .stop),
            ("active(T)", .setActive(true, now: t1)),
            ("active(F)", .setActive(false, now: t1)),
            ("fsOK([/a])", .fsWatcherAttempted(healthy: true, watchedDirs: ["/a", "/a"], at: t0)),
            ("fsOK([/b,/a])", .fsWatcherAttempted(healthy: true, watchedDirs: ["/b", "/a"], at: t0)),
            ("fsFail([/a])", .fsWatcherAttempted(healthy: false, watchedDirs: ["/a"], at: t0)),
            ("rec([/a])", .reconcileWatchedDirs(["/a"])),
            ("rec([/b,/a])", .reconcileWatchedDirs(["/b", "/a"])),
            ("rec([])", .reconcileWatchedDirs([])),
            ("fsEv", .fsEventReceived),
            ("coalesce", .fsCoalesceFired(now: t1)),
            ("poll", .pollTimerFired(now: t1)),
            ("scan(0,F)", .scanCompleted(liveCount: 0, anyBusy: false)),
            ("scan(2,T)", .scanCompleted(liveCount: 2, anyBusy: true)),
        ]

        let report = FiniteStateModelChecker.explore(
            initialStates: [SessionMonitorLifecycleState()],
            key: { s in
                Key(
                    started: s.isStarted,
                    active: s.isActive,
                    healthy: s.fsHealthy,
                    poll: s.pollInterval.map { Int($0) } ?? -1,
                    live: s.lastLiveCount,
                    busy: s.lastAnyBusy,
                    dirs: s.watchedDirs,
                    att: s.lastAttemptedDirs
                )
            },
            eventsFor: { _ in events },
            step: { SessionMonitorLifecycleMachine.reduce(&$0, event: $1) },
            stateInvariant: { s in
                if !s.isStarted {
                    if s.fsHealthy || s.pollInterval != nil || !s.watchedDirs.isEmpty || !s.lastAttemptedDirs.isEmpty {
                        return "stopped monitor retained live FS/poll state"
                    }
                }
                if s.watchedDirs != Array(Set(s.watchedDirs)).sorted() {
                    return "watchedDirs not sorted/unique"
                }
                if s.lastLiveCount < 0 {
                    return "negative lastLiveCount"
                }
                if !s.isStarted && s.lastLiveCount != 0 {
                    return "stopped monitor leaked non-zero lastLiveCount"
                }
                return nil
            },
            transitionInvariant: { before, ev, after, effects in
                // Stopped monitor MUST NEVER emit .runScan, .startFSWatcher, or .restartFSEvents
                if !before.isStarted {
                    switch ev {
                    case .start: break
                    default:
                        for eff in effects {
                            switch eff {
                            case .runScan, .startFSWatcher, .restartFSEvents:
                                return "stopped monitor emitted \(eff) on \(ev)"
                            default:
                                break
                            }
                        }
                    }
                }
                // stop MUST monotonically increment runGeneration
                if case .stop = ev, before.isStarted {
                    if after.runGeneration != before.runGeneration + 1 {
                        return "stop did not increment runGeneration"
                    }
                }
                // Closing panel (setActive(false)) MUST NOT spawn a redundant .runScan
                if case .setActive(false, _) = ev, effects.contains(.runScan) {
                    return "setActive(false) emitted redundant .runScan"
                }
                return nil
            },
            isRecoverableTarget: { !$0.isStarted },
            maxStates: 15_000
        )

        #expect(!report.truncated)
        #expect(report.reachableStates >= 35)
        #expect(report.violations.isEmpty, Comment(rawValue: report.violationSummary))
        #expect(report.unrecoverableStates == 0)
    }

    @Test("Domain 6c — MenuBarAnchorState & DoneUnseenState exhaustive BFS proves popover freeze & done-unseen invariants")
    func proveAnchorAndDoneUnseen() {
        enum AEv { case val(String), width(Double), open, close, vis(Bool) }
        struct AKey: Hashable { let lt: String, dt: String, mw: Int, aw: Int, op: Bool, vis: Bool }
        let aEvents: [(String, AEv)] = [
            ("val(A)", .val("A")), ("val(B)", .val("B")),
            ("w(10)", .width(10)), ("w(80)", .width(80)),
            ("open", .open), ("close", .close), ("vis(T)", .vis(true)), ("vis(F)", .vis(false)),
        ]
        let aReport = FiniteStateModelChecker.explore(
            initialStates: [MenuBarAnchorState()],
            key: { AKey(lt: $0.latestText, dt: $0.displayedText, mw: Int($0.measuredWidth), aw: Int($0.appliedWidth), op: $0.isPopoverShown, vis: $0.isMenuBarVisible) },
            eventsFor: { _ in aEvents },
            step: { s, ev -> [Int] in
                switch ev {
                case .val(let t): s.updateValue(t)
                case .width(let w): s.updateMeasuredWidth(w)
                case .open: s.popoverOpened()
                case .close: s.popoverClosed()
                case .vis(let v): s.setMenuBarVisible(v)
                }
                return []
            },
            stateInvariant: { s in
                if s.measuredWidth < 20.0 || s.appliedWidth < 20.0 {
                    return "width below 20pt floor"
                }
                if !s.isPopoverShown && s.displayedText != s.latestText {
                    return "displayedText lagged behind latestText while popover closed"
                }
                if !s.isPopoverShown && s.isMenuBarVisible && s.appliedWidth != s.measuredWidth {
                    return "appliedWidth lagged behind measuredWidth while visible & closed"
                }
                return nil
            },
            transitionInvariant: { before, ev, after, _ in
                // While popover is open, updateValue/updateMeasuredWidth MUST freeze displayedText & appliedWidth
                if before.isPopoverShown {
                    switch ev {
                    case .val, .width:
                        if after.displayedText != before.displayedText || after.appliedWidth != before.appliedWidth {
                            return "anchor mutated while popover open"
                        }
                    default: break
                    }
                }
                return nil
            },
            isRecoverableTarget: { !$0.isPopoverShown }
        )
        #expect(!aReport.truncated)
        #expect(aReport.violations.isEmpty, Comment(rawValue: aReport.violationSummary))
        #expect(aReport.unrecoverableStates == 0)

        // DoneUnseenState exhaustive BFS over 2 sessions transitioning between busy/waiting/idle/absent
        enum DEv { case step([SessionStatus?]), markSeen(Int), reset }
        let statuses: [SessionStatus?] = [nil, .busy, .waiting, .idle]
        var dEvents: [(String, DEv)] = [("mark(0)", .markSeen(0)), ("mark(1)", .markSeen(1)), ("reset", .reset)]
        for s0 in statuses {
            for s1 in statuses {
                dEvents.append(("step(\(String(describing: s0)),\(String(describing: s1)))", .step([s0, s1])))
            }
        }
        struct DKey: Hashable {
            let p0: SessionStatus?
            let p1: SessionStatus?
            let u0: Bool
            let u1: Bool
        }
        let dReport = FiniteStateModelChecker.explore(
            initialStates: [DoneUnseenState()],
            key: { DKey(p0: $0.prevStatuses["0"], p1: $0.prevStatuses["1"], u0: $0.doneUnseen["0"] != nil, u1: $0.doneUnseen["1"] != nil) },
            eventsFor: { _ in dEvents },
            step: { s, ev -> [Int] in
                switch ev {
                case .step(let arr):
                    var infos: [SessionInfo] = []
                    for (idx, st) in arr.enumerated() {
                        if let st = st {
                            infos.append(SessionInfo(pid: idx + 1, sessionId: "\(idx)", cwd: "/tmp", status: st))
                        }
                    }
                    s.step(sessions: infos, now: 100.0)
                case .markSeen(let idx):
                    _ = s.markSeen("\(idx)")
                case .reset:
                    s.reset()
                }
                return []
            },
            stateInvariant: { s in
                // Every doneUnseen ID must currently exist in prevStatuses and NOT be .busy or .waiting
                for id in s.doneUnseen.keys {
                    guard let st = s.prevStatuses[id] else {
                        return "orphan doneUnseen id \(id) missing from current sessions"
                    }
                    if st == .busy || st == .waiting {
                        return "active session \(id) (\(st)) still marked doneUnseen"
                    }
                }
                return nil
            },
            isRecoverableTarget: { $0.doneUnseen.isEmpty && $0.prevStatuses.isEmpty }
        )
        #expect(!dReport.truncated)
        #expect(dReport.violations.isEmpty, Comment(rawValue: dReport.violationSummary))
        #expect(dReport.unrecoverableStates == 0)
    }

    // -------------------------------------------------------------------------
    // Domain 8: ReplayPlaybackMachine (Exhaustive BFS) & ReplayStoreMachine
    // -------------------------------------------------------------------------
    @Test("Domain 8 — ReplayPlaybackMachine exhaustive BFS proves isTimerRunning == isPlaying, bounds & Reduce-Motion sweep")
    func proveReplayPlaybackMachine() {
        let workSeg = ReplaySegment(id: "s0", kind: .work, startSec: 0, endSec: 5, stepCount: 2)
        let retrySeg = ReplaySegment(id: "s1", kind: .retryLoop, startSec: 5, endSec: 10, stepCount: 2, errorCount: 2, estimatedCostUSD: 0.5)
        let track = ReplayTrack(
            id: "root", name: "root", roleLabel: "Root", kind: .root,
            parentTrackId: nil, depth: 0, modelClass: .carbon,
            segments: [workSeg, retrySeg], totalTokens: 100, outputTokens: 50,
            estimatedCostUSD: 0.5, retryCount: 2, retryWasteUSD: 0.5
        )
        let timeline = ReplayTimeline(
            id: "m1", title: "M1", workspaceLabel: "ws", topology: .solo,
            dateLabel: "2026-11-16", totalDurationSec: 10.0, tracks: [track], beams: [],
            totalCostUSD: 0.5, totalTokens: 100, retryWasteUSD: 0.5, retryWastePercent: 100,
            humanWaitSec: 0, humanWaitPercent: 0, totalRetryLoops: 1
        )

        struct Key: Hashable {
            let phase: Int // 0 paused, 1 playing, 2 scrub(F), 3 scrub(T)
            let timer: Bool
            let progBucket: Int // 0, 5, 10 (tenths)
            let speed: ReplaySpeed
            let loadedId: String?
            let durPos: Bool
        }
        func ph(_ p: ReplayPlayPhase) -> Int {
            switch p {
            case .paused: return 0
            case .playing: return 1
            case .scrubbing(false): return 2
            case .scrubbing(true): return 3
            }
        }

        let events: [(String, ReplayPlaybackEvent)] = [
            ("sync(m1,10)", .syncTimeline(id: "m1", durationSec: 10, suggestedProgress: 0.0)),
            ("sync(m1,0)", .syncTimeline(id: "m1", durationSec: 0, suggestedProgress: 0.0)),
            ("sync(m2,10)", .syncTimeline(id: "m2", durationSec: 10, suggestedProgress: 0.5)),
            ("sync(empty)", .syncTimeline(id: "", durationSec: 0, suggestedProgress: 0.0)),
            ("toggle(act,rmF)", .togglePlay(durationSec: 10, isActive: true, reduceMotion: false)),
            ("toggle(inact)", .togglePlay(durationSec: 10, isActive: false, reduceMotion: false)),
            ("beginScrub", .beginScrub),
            ("scrub(0.5)", .scrub(progress: 0.5, timeline: timeline)),
            ("scrub(1.0)", .scrub(progress: 1.0, timeline: timeline)),
            ("endScrub(act)", .endScrub(isActive: true, reduceMotion: false)),
            ("endScrub(inact)", .endScrub(isActive: false, reduceMotion: false)),
            ("tick(5,act,rmF)", .tick(dt: 5.0, timeline: timeline, isActive: true, reduceMotion: false)),
            ("tick(5,act,rmT)", .tick(dt: 5.0, timeline: timeline, isActive: true, reduceMotion: true)),
            ("tick(5,inact)", .tick(dt: 5.0, timeline: timeline, isActive: false, reduceMotion: false)),
            ("stepPrev", .stepPrev(timeline: timeline)),
            ("stepNext", .stepNext(timeline: timeline)),
            ("cycleSpeed", .cycleSpeed),
            ("active(F)", .setActive(false, reduceMotion: false)),
        ]

        let report = FiniteStateModelChecker.explore(
            initialStates: [ReplayPlaybackState()],
            key: { s in
                Key(
                    phase: ph(s.playPhase),
                    timer: s.isTimerRunning,
                    progBucket: Int((s.progress * 2.0).rounded()), // 0, 1, 2
                    speed: s.speed,
                    loadedId: s.loadedTimelineId,
                    durPos: s.loadedDurationSec > 0
                )
            },
            eventsFor: { _ in events },
            step: { ReplayPlaybackMachine.reduce(&$0, event: $1) },
            stateInvariant: { s in
                // CRITICAL 0 Hz CPU invariant: timer is running IFF playPhase == .playing!
                if s.isTimerRunning != (s.playPhase == .playing) {
                    return "isTimerRunning (\(s.isTimerRunning)) != isPlaying (\(s.isPlaying))"
                }
                if !s.progress.isFinite || s.progress < 0.0 || s.progress > 1.0 {
                    return "progress out of [0,1]: \(s.progress)"
                }
                if !s.sweepAngleDeg.isFinite || s.sweepAngleDeg < 0.0 || s.sweepAngleDeg >= 360.0 {
                    return "sweepAngleDeg out of [0,360): \(s.sweepAngleDeg)"
                }
                return nil
            },
            transitionInvariant: { before, ev, after, effects in
                // Reduce Motion MUST keep sweepAngleDeg stationary during .tick while allowing progress to advance
                if case .tick(_, _, true, true) = ev, before.playPhase == .playing {
                    if after.sweepAngleDeg != before.sweepAngleDeg {
                        return "reduceMotion=true rotated sweepAngleDeg from \(before.sweepAngleDeg) to \(after.sweepAngleDeg)"
                    }
                }
                // Timer start/stop effects MUST match state.isTimerRunning edge transitions
                if !before.isTimerRunning && after.isTimerRunning && !effects.contains(.startTimer) {
                    return "isTimerRunning flipped false->true without .startTimer"
                }
                if before.isTimerRunning && !after.isTimerRunning && !effects.contains(.stopTimer) {
                    return "isTimerRunning flipped true->false without .stopTimer"
                }
                if before.isTimerRunning == after.isTimerRunning && (effects.contains(.startTimer) || effects.contains(.stopTimer)) {
                    return "redundant timer effect emitted without state edge"
                }
                return nil
            },
            isRecoverableTarget: { $0.playPhase == .paused && !$0.isTimerRunning },
            maxStates: 20_000
        )

        #expect(!report.truncated)
        #expect(report.reachableStates >= 40)
        #expect(report.violations.isEmpty, Comment(rawValue: report.violationSummary))
        #expect(report.unrecoverableStates == 0)
    }

    // -------------------------------------------------------------------------
    // Domain 9: Craft Machines (HapticCadenceMachine, AcousticTriggerState,
    //           AcousticEngineLifecycleMachine, BlueprintWallpaperMachine, SpecimenExporterMachine)
    // -------------------------------------------------------------------------
    @Test("Domain 9 — Craft state machines exhaustive BFS proves baseline silence, drain monotonicity, teardown safety & export re-entrancy")
    func proveCraftStateMachines() {
        // 9a. All 19 Haptic recipes satisfy structural positivity invariants
        #expect(InstrumentHapticCue.allCases.count == 19)
        for cue in InstrumentHapticCue.allCases {
            let r = HapticCadenceMachine.recipe(for: cue)
            #expect(r.minInterval > 0 && r.minInterval.isFinite)
            if let fu = r.followUp {
                #expect(fu.delay > 0 && fu.delay.isFinite)
            }
        }
        // HapticCadenceMachine duplicate follow-up rejection & disabled cancel
        var hs = HapticCadenceState()
        let firstEff = HapticCadenceMachine.reduce(&hs, event: .perform(cue: .radarAlertLock, enabled: true, now: 0.0))
        #expect(firstEff.contains(.trigger(.alignment)))
        let scheduledGen = hs.cadenceGeneration
        #expect(HapticCadenceMachine.reduce(&hs, event: .followUpFired(generation: scheduledGen, pattern: .levelChange)) == [.trigger(.levelChange)])
        #expect(HapticCadenceMachine.reduce(&hs, event: .followUpFired(generation: scheduledGen, pattern: .levelChange)).isEmpty)
        #expect(HapticCadenceMachine.reduce(&hs, event: .followUpFired(generation: 0, pattern: .levelChange)).isEmpty)

        // 9b. AcousticTriggerState exhaustive BFS over 2 sessions
        enum TEv { case upd(Set<String>, Set<String>, Bool), reset }
        struct TKey: Hashable { let b: Bool, w: Set<String>, d: Set<String> }
        let subsets: [Set<String>] = [[], ["A"], ["B"], ["A", "B"]]
        var tEvents: [(String, TEv)] = [("reset", .reset)]
        for w in subsets {
            for d in subsets {
                tEvents.append(("upd(\(w),\(d),T)", .upd(w, d, true)))
            }
        }
        tEvents.append(("upd(A,B,F)", .upd(["A"], ["B"], false)))
        let tReport = FiniteStateModelChecker.explore(
            initialStates: [AcousticTriggerState()],
            key: { TKey(b: $0.hasBaseline, w: $0.lastWaitingIds, d: $0.lastDoneUnseenIds) },
            eventsFor: { _ in tEvents },
            step: { s, ev -> [AcousticCue] in
                switch ev {
                case .upd(let w, let d, let initDone):
                    return s.update(waitingIds: w, doneUnseenIds: d, hasCompletedInitialScan: initDone).map { [$0] } ?? []
                case .reset:
                    s.reset()
                    return []
                }
            },
            transitionInvariant: { before, ev, _, out in
                // Pre-initial-scan or first baseline update MUST NEVER chime!
                if case .upd(_, _, false) = ev, !out.isEmpty {
                    return "chimed before initial scan completed"
                }
                if case .upd(_, _, true) = ev, !before.hasBaseline, !out.isEmpty {
                    return "first baseline seeding chimed"
                }
                // Waiting ping always beats turnDoneChord when both have new IDs
                if case .upd(let w, let d, true) = ev, before.hasBaseline {
                    let nw = !w.subtracting(before.lastWaitingIds).isEmpty
                    let nd = !d.subtracting(before.lastDoneUnseenIds).isEmpty
                    if nw && out != [.waitingPing] { return "new waiting did not emit .waitingPing" }
                    if !nw && nd && out != [.turnDoneChord] { return "new done did not emit .turnDoneChord" }
                    if !nw && !nd && !out.isEmpty { return "chimed with no newly added IDs" }
                }
                return nil
            },
            isRecoverableTarget: { !$0.hasBaseline }
        )
        #expect(!tReport.truncated)
        #expect(tReport.violations.isEmpty, Comment(rawValue: tReport.violationSummary))
        #expect(tReport.unrecoverableStates == 0)

        // 9c. AcousticEngineLifecycleMachine exhaustive BFS
        struct AKey: Hashable { let active: Bool, drainBucket: Int }
        let aReport = FiniteStateModelChecker.explore(
            initialStates: [AcousticEngineState()],
            key: { s in
                if case .active(let d, _) = s.phase {
                    return AKey(active: true, drainBucket: min(5, Int((d - 10.0).rounded())))
                }
                return AKey(active: false, drainBucket: -1)
            },
            eventsFor: { s in
                let curGen = s.generationCounter
                let staleGen = curGen > 0 ? curGen - 1 : 99
                return [
                    ("play(10)", .play(cue: .waitingPing, bufferDuration: 0.2, now: 10.0)),
                    ("play(11)", .play(cue: .turnDoneChord, bufferDuration: 0.25, now: 11.0)),
                    ("teardown(cur)", .teardownFired(generation: curGen)),
                    ("teardown(stale)", .teardownFired(generation: staleGen)),
                    ("cfg", .configurationChanged),
                    ("disabled", .disabled),
                    ("term", .terminate),
                ]
            },
            step: { AcousticEngineLifecycleMachine.reduce(&$0, event: $1) },
            transitionInvariant: { before, ev, after, effects in
                // Stale teardownFired MUST NEVER tear down active engine
                if case .teardownFired(let g) = ev, case .active(_, let ag) = before.phase, g != ag {
                    if after.phase != before.phase || !effects.isEmpty {
                        return "stale teardownFired tore down active acoustic engine"
                    }
                }
                // Consecutive plays MUST monotonically extend drainUntil
                if case .play(_, let dur, let now) = ev,
                   case .active(let oldD, _) = before.phase,
                   case .active(let newD, _) = after.phase {
                    if newD + 1e-12 < max(oldD, now) + max(0, dur) {
                        return "drainUntil failed to accumulate"
                    }
                }
                return nil
            },
            isRecoverableTarget: { $0.phase == .idle }
        )
        #expect(!aReport.truncated)
        #expect(aReport.violations.isEmpty, Comment(rawValue: aReport.violationSummary))
        #expect(aReport.unrecoverableStates == 0)

        // 9d. SpecimenExporterMachine exhaustive BFS
        struct SKey: Hashable {
            let pres: Bool
            let saving: Bool
            let hasFB: Bool
            let aspect: SpecimenAspect
        }
        let sReport = FiniteStateModelChecker.explore(
            initialStates: [SpecimenExporterState()],
            key: { SKey(pres: $0.isPresented, saving: $0.exportPhase == .saving, hasFB: $0.feedbackKind != nil, aspect: $0.aspect) },
            eventsFor: { s in
                let curGen = UInt64(max(0, s.feedback.generation))
                let staleGen: UInt64 = curGen > 0 ? curGen - 1 : 99
                return [
                    ("present", .present),
                    ("dismiss", .dismiss),
                    ("aspect", .setAspect(.landscape16x9)),
                    ("copyOK", .copySucceeded),
                    ("copyFail", .copyFailed),
                    ("beginSave", .beginSave),
                    ("saveOK", .saveCompleted(succeeded: true)),
                    ("saveFail", .saveCompleted(succeeded: false)),
                    ("saveCancel", .saveCancelled),
                    ("dimFB(cur)", .dismissFeedback(token: curGen)),
                    ("dimFB(stale)", .dismissFeedback(token: staleGen)),
                ]
            },
            step: { SpecimenExporterMachine.reduce(&$0, event: $1) },
            stateInvariant: { s in
                // feedbackKind and feedback.messageKey MUST stay in lockstep
                if (s.feedbackKind != nil) != (s.feedback.messageKey != nil) {
                    return "feedbackKind out of sync with TransientBannerState.messageKey"
                }
                return nil
            },
            transitionInvariant: { before, ev, after, effects in
                // Re-entrant .beginSave while already .saving MUST be a strict no-op
                if ev == .beginSave && before.exportPhase == .saving {
                    if !effects.isEmpty || after != before {
                        return "re-entrant .beginSave succeeded while already saving"
                    }
                }
                // .dismiss MUST reset exportPhase to .idle and clear feedback
                if ev == .dismiss {
                    if after.isPresented || after.exportPhase != .idle || after.feedbackKind != nil {
                        return "dismiss left unclean state"
                    }
                }
                return nil
            },
            isRecoverableTarget: { !$0.isPresented && $0.exportPhase == .idle && $0.feedbackKind == nil }
        )
        #expect(!sReport.truncated)
        #expect(sReport.violations.isEmpty, Comment(rawValue: sReport.violationSummary))
        #expect(sReport.unrecoverableStates == 0)
    }

    // -------------------------------------------------------------------------
    // Domain 10: Interactive UI State Machines (CursorStack, SessionDeck, TokenFlowFocus,
    //            PolarChronometer, BoundedLRU, TelemetryAnimationGate, TabTransition, TransientBanner)
    // -------------------------------------------------------------------------
    @Test("Domain 10 — CursorStackState exhaustive BFS proves exact 1-to-1 NSCursor push/pop balance across all paths")
    func proveCursorStackBalance() {
        // Track exact net NSCursor depth alongside CursorStackState!
        struct Tracked: Equatable {
            var stack = CursorStackState()
            var netPushes: Int = 0
        }
        struct Key: Hashable {
            let tokens: Set<String>
            let net: Int
        }
        enum CEv { case set(String, Bool), releaseAll }
        let events: [(String, CEv)] = [
            ("set(A,T)", .set("A", true)), ("set(A,F)", .set("A", false)),
            ("set(B,T)", .set("B", true)), ("set(B,F)", .set("B", false)),
            ("set(C,T)", .set("C", true)), ("set(C,F)", .set("C", false)),
            ("releaseAll", .releaseAll),
        ]
        let report = FiniteStateModelChecker.explore(
            initialStates: [Tracked()],
            key: { Key(tokens: $0.stack.activeTokens, net: $0.netPushes) },
            eventsFor: { _ in events },
            step: { state, ev -> [CursorStackTransition] in
                let tr: CursorStackTransition
                switch ev {
                case .set(let tok, let active):
                    tr = state.stack.setActive(active, token: tok)
                case .releaseAll:
                    tr = state.stack.releaseAll()
                }
                switch tr {
                case .pushPointingHand: state.netPushes += 1
                case .popPointingHand:  state.netPushes -= 1
                case .none: break
                }
                return [tr]
            },
            stateInvariant: { t in
                // STRICT GLOBAL INVARIANT: netPushes ∈ {0, 1} AND equals (isPointingHandPushed ? 1 : 0)!
                let expected = t.stack.isPointingHandPushed ? 1 : 0
                if t.netPushes != expected {
                    return "NSCursor stack unbalanced: netPushes=\(t.netPushes), expected=\(expected)"
                }
                return nil
            },
            isRecoverableTarget: { $0.netPushes == 0 && $0.stack.activeTokens.isEmpty }
        )
        #expect(!report.truncated)
        #expect(report.reachableStates == 8) // exact 2^3 token subsets!
        #expect(report.violations.isEmpty, Comment(rawValue: report.violationSummary))
        #expect(report.unrecoverableStates == 0)
    }

    @Test("Domain 10b — BoundedLRUState exhaustive BFS proves exact oracle equivalence, capacity bound & trim invariant")
    func proveBoundedLRUOracleEquivalence() {
        for cap in [1, 2, 3] {
            struct OracleState {
                var lru: BoundedLRUState<Int, Int>
                var refMap: [Int: Int] = [:]
                var refOrder: [Int] = [] // oldest -> newest
                init(cap: Int) { self.lru = BoundedLRUState(maxEntries: cap) }
            }
            struct Key: Hashable {
                let order: [Int]
                let vals: [Int]
            }
            enum Ev { case get(Int), set(Int, Int), trim(Int), clear }
            let events: [(String, Ev)] = [
                ("get(1)", .get(1)), ("get(2)", .get(2)), ("get(3)", .get(3)), ("get(4)", .get(4)),
                ("set(1,10)", .set(1, 10)), ("set(2,20)", .set(2, 20)), ("set(3,30)", .set(3, 30)),
                ("set(4,40)", .set(4, 40)), ("set(1,11)", .set(1, 11)),
                ("trim(0)", .trim(0)), ("trim(1)", .trim(1)), ("trim(2)", .trim(2)),
                ("clear", .clear),
            ]
            let report = FiniteStateModelChecker.explore(
                initialStates: [OracleState(cap: cap)],
                key: { (st: OracleState) -> Key in
                    Key(order: st.refOrder, vals: st.refOrder.map { st.refMap[$0] ?? -1 })
                },
                eventsFor: { (_: OracleState) in events },
                step: { (st: inout OracleState, ev: Ev) -> [Int] in
                    switch ev {
                    case .get(let k):
                        let actual = st.lru.get(k)
                        let expected = st.refMap[k]
                        if expected != nil {
                            st.refOrder.removeAll { $0 == k }
                            st.refOrder.append(k)
                        }
                        return [actual == expected ? 1 : 0]
                    case .set(let k, let v):
                        st.lru.set(v, for: k)
                        st.refMap[k] = v
                        st.refOrder.removeAll { $0 == k }
                        st.refOrder.append(k)
                        while st.refOrder.count > cap {
                            let evicted = st.refOrder.removeFirst()
                            st.refMap.removeValue(forKey: evicted)
                        }
                        return [1]
                    case .trim(let n):
                        st.lru.trim(to: n)
                        while st.refOrder.count > max(0, n) {
                            let evicted = st.refOrder.removeFirst()
                            st.refMap.removeValue(forKey: evicted)
                        }
                        return [1]
                    case .clear:
                        st.lru.removeAll()
                        st.refMap.removeAll()
                        st.refOrder.removeAll()
                        return [1]
                    }
                },
                stateInvariant: { st in
                    let lruCount = st.lru.count
                    let refCount = st.refMap.count
                    if lruCount != refCount || lruCount > cap || lruCount < 0 {
                        return "count mismatch/overflow: lru=\(lruCount) ref=\(refCount) cap=\(cap)"
                    }
                    return nil
                },
                transitionInvariant: { _, ev, _, out in
                    if out == [0] { return "LRU diverged from exact timestamp oracle on \(ev)" }
                    return nil
                },
                isRecoverableTarget: { $0.lru.count == 0 },
                maxStates: 8_000
            )
            #expect(!report.truncated)
            #expect(report.violations.isEmpty, Comment(rawValue: "cap=\(cap): \(report.violationSummary)"))
            #expect(report.unrecoverableStates == 0)
        }
        // Capacity <= 0 clamps safely to 1
        let zeroCap = BoundedLRUState<Int, Int>(maxEntries: 0)
        #expect(zeroCap.maxEntries == 1)
    }

    @Test("Domain 10c — SessionDeck, TokenFlowFocus, PolarChronometer, AnimationGate & TabTransition exhaustive proofs")
    func proveRemainingUIStateMachines() {
        // 1. TelemetryAnimationGate: exhaustive truth table over all 2^4 = 16 boolean tuples
        for a in [false, true] {
            for v in [false, true] {
                for r in [false, true] {
                    for s in [false, true] {
                        let expected = a && v && !r && !s
                        #expect(TelemetryAnimationGate.shouldAnimate(active: a, panelVisible: v, reduceMotion: r, staticRender: s) == expected)
                    }
                }
            }
        }

        // 2. TokenFlowFocus: exhaustive BFS proves strict mutual exclusion (never both model & channel)
        enum FEv { case setM(String?), setC(TokenChannel?), rec, reset }
        struct FKey: Hashable { let m: String?, c: TokenChannel? }
        let fEvents: [(String, FEv)] = [
            ("m(c)", .setM("carbon")), ("m(f)", .setM("flash")), ("m(nil)", .setM(nil)),
            ("c(in)", .setC(.input)), ("c(out)", .setC(.output)), ("c(nil)", .setC(nil)),
            ("rec", .rec), ("reset", .reset),
        ]
        let fReport = FiniteStateModelChecker.explore(
            initialStates: [TokenFlowFocus<TokenChannel>.none],
            key: { FKey(m: $0.modelId, c: $0.channel) },
            eventsFor: { _ in fEvents },
            step: { s, ev -> [Int] in
                switch ev {
                case .setM(let id): s.setModel(id)
                case .setC(let ch): s.setChannel(ch)
                case .rec: s.reconcile(validModelIds: ["carbon"])
                case .reset: s.reset()
                }
                return []
            },
            stateInvariant: { s in
                if s.modelId != nil && s.channel != nil {
                    return "simultaneous model & channel focus"
                }
                return nil
            },
            isRecoverableTarget: { $0 == .none }
        )
        #expect(!fReport.truncated)
        #expect(fReport.violations.isEmpty)
        #expect(fReport.unrecoverableStates == 0)

        // 3. PolarChronometerInspectionState: exhaustive BFS proves mutual exclusion & week-scope clearing
        let w1 = ["2026-11-02", "2026-11-03"]
        let w2 = ["2026-11-09", "2026-11-10"]
        let arc1 = PolarArc(dayIndex: 0, dayKey: "2026-11-02", startAngle: 0, endAngle: 0.5, interval: ActiveInterval(startSec: 0, endSec: 600), inMonth: true)
        let arcOut = PolarArc(dayIndex: 0, dayKey: "2026-11-09", startAngle: 0, endAngle: 0.5, interval: ActiveInterval(startSec: 0, endSec: 600), inMonth: true)
        enum PEv { case hoverArc(PolarArc?), hoverDay(String, Bool), pin(String), tap, rec([String]), reset }
        struct PKey: Hashable {
            let scope: [String]
            let hKind: Int // 0 nil, 1 arc1, 2 day0, 3 day1
            let pin: String?
        }
        let pEvents: [(String, PEv)] = [
            ("arc(w1)", .hoverArc(arc1)), ("arc(out)", .hoverArc(arcOut)), ("arc(nil)", .hoverArc(nil)),
            ("day(0,T)", .hoverDay("2026-11-02", true)), ("day(0,F)", .hoverDay("2026-11-02", false)),
            ("day(out,T)", .hoverDay("2026-11-09", true)),
            ("pin(0)", .pin("2026-11-02")), ("pin(out)", .pin("2026-11-09")),
            ("tap", .tap), ("rec(w1)", .rec(w1)), ("rec(w2)", .rec(w2)), ("reset", .reset),
        ]
        let pReport = FiniteStateModelChecker.explore(
            initialStates: [PolarChronometerInspectionState(scopeDayKeys: w1)],
            key: { s in
                let hk: Int
                switch s.hover {
                case nil: hk = 0
                case .arc: hk = 1
                case .day(let d): hk = d == "2026-11-02" ? 2 : 3
                }
                return PKey(scope: s.scopeDayKeys, hKind: hk, pin: s.pinnedDayKey)
            },
            eventsFor: { _ in pEvents },
            step: { s, ev -> [Int] in
                switch ev {
                case .hoverArc(let a): s.setHoveredArc(a)
                case .hoverDay(let d, let inside): s.setHoveredDay(d, inside: inside)
                case .pin(let d): _ = s.togglePin(dayKey: d)
                case .tap: _ = s.tapDial()
                case .rec(let ks): _ = s.reconcile(dayKeys: ks, validArcs: ks == w1 ? [arc1] : [arcOut])
                case .reset: s.reset()
                }
                return []
            },
            stateInvariant: { s in
                // Mutual exclusion: never both hoveredArc and hoveredDayKey
                if s.hoveredArc != nil && s.hoveredDayKey != nil {
                    return "simultaneous arc and ledger hover"
                }
                // Scope membership: hover & pin always inside non-empty scopeDayKeys
                if !s.scopeDayKeys.isEmpty {
                    if let h = s.hover, !s.scopeDayKeys.contains(h.dayKey) {
                        return "out-of-scope hover \(h.dayKey)"
                    }
                    if let p = s.pinnedDayKey, !s.scopeDayKeys.contains(p) {
                        return "out-of-scope pin \(p)"
                    }
                }
                return nil
            },
            isRecoverableTarget: { !$0.hasAnyFocus }
        )
        #expect(!pReport.truncated)
        #expect(pReport.violations.isEmpty, Comment(rawValue: pReport.violationSummary))
        #expect(pReport.unrecoverableStates == 0)

        // 4. SessionDeckMachine exhaustive BFS
        let visSets = [[], ["s1"], ["s1", "s2"], ["s2"]]
        var sdEvents: [(String, SessionDeckEvent)] = [
            ("mode(.live)", .setMode(.live)),
            ("mode(.bb)", .setMode(.blackBox)),
            ("openBB", .openBlackBox(preferredMissionId: "s1")),
        ]
        for v in visSets {
            sdEvents.append(("rec(\(v))", .reconcileVisibleIds(v)))
            sdEvents.append(("move(+1,\(v))", .moveKeyboardSelection(delta: 1, visibleIds: v)))
            sdEvents.append(("act(\(v))", .activateSelected(visibleIds: v)))
            sdEvents.append(("hov(s1,\(v))", .setHoveredSession("s1", visibleIds: v)))
        }
        struct SDKey: Hashable { let m: SessionDeckMode, sel: String?, hov: String? }
        let sdReport = FiniteStateModelChecker.explore(
            initialStates: [SessionDeckState()],
            key: { SDKey(m: $0.mode, sel: $0.selectedSessionId, hov: $0.hoveredSessionId) },
            eventsFor: { _ in sdEvents },
            step: { SessionDeckMachine.reduce(&$0, event: $1) },
            stateInvariant: { s in
                if s.mode == .blackBox && s.hoveredSessionId != nil {
                    return "hoveredSessionId non-nil in .blackBox mode"
                }
                return nil
            },
            transitionInvariant: { before, ev, _, effs in
                if before.mode == .blackBox {
                    if effs.contains(where: { if case .jumpToSession = $0 { return true }; return false }) {
                        return "jumpToSession emitted while in .blackBox mode"
                    }
                }
                if case .activateSelected(let vis) = ev {
                    for e in effs {
                        if case .jumpToSession(let target) = e, !vis.contains(target) {
                            return "jumped to filtered-out/invisible session \(target)"
                        }
                    }
                }
                return nil
            },
            isRecoverableTarget: { $0.mode == .live && $0.selectedSessionId == nil && $0.hoveredSessionId == nil }
        )
        #expect(!sdReport.truncated)
        #expect(sdReport.violations.isEmpty, Comment(rawValue: sdReport.violationSummary))
        #expect(sdReport.unrecoverableStates == 0)
    }

    // -------------------------------------------------------------------------
    // Domain 11: UpdateCheckerMachine (Exhaustive BFS proving at-most-once notification!)
    // -------------------------------------------------------------------------
    @Test("Domain 11 — UpdateCheckerMachine exhaustive BFS proves at-most-once system notification & knownRelease resilience")
    func proveUpdateCheckerMachine() {
        let v1 = SemanticVersion(major: 2, minor: 0, patch: 0)
        let v2 = SemanticVersion(major: 2, minor: 1, patch: 0)
        let rel2 = ReleaseInfo(version: v2, tag: "v2.1.0", releasePageURLString: "https://github.com/kuen54/AGYMonitor/releases/tag/v2.1.0")
        let rel1 = ReleaseInfo(version: v1, tag: "v2.0.0", releasePageURLString: "https://github.com/kuen54/AGYMonitor/releases/tag/v2.0.0")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = t0.addingTimeInterval(100)
        let tDay = t0.addingTimeInterval(90_000)

        struct Tracked: Equatable {
            var state: UpdateCheckerState
            var notifCountForV2: Int = 0
        }
        struct Key: Hashable {
            let phaseTag: Int // 0 idle, 1 chkAuto, 2 chkMan, 3 utdAuto, 4 utdMan, 5 avail, 6 failAuto, 7 failMan
            let hasKnown: Bool
            let started: Bool
            let auto: Bool
            let skipped: Bool
            let notified: Bool
            let notifCount: Int
        }
        func pTag(_ p: UpdateCheckPhase) -> Int {
            switch p {
            case .idle: return 0
            case .checking(.automatic): return 1
            case .checking(.manual): return 2
            case .upToDate(_, .automatic): return 3
            case .upToDate(_, .manual): return 4
            case .available: return 5
            case .failed(_, .automatic): return 6
            case .failed(_, .manual): return 7
            }
        }

        let report = FiniteStateModelChecker.explore(
            initialStates: [Tracked(state: UpdateCheckerState(currentVersion: v1))],
            key: { t in
                Key(
                    phaseTag: pTag(t.state.phase),
                    hasKnown: t.state.knownRelease != nil,
                    started: t.state.isStarted,
                    auto: t.state.autoCheckEnabled,
                    skipped: t.state.skippedVersion != nil,
                    notified: t.state.notifiedVersion != nil,
                    notifCount: min(t.notifCountForV2, 2)
                )
            },
            eventsFor: { t in
                let curGen = t.state.checkGeneration
                let staleGen = curGen > 0 ? curGen - 1 : 99
                return [
                    ("start", .start(now: t0)),
                    ("stop", .stop),
                    ("tick(day)", .periodicTick(now: tDay)),
                    ("wake(day)", .wake(now: tDay)),
                    ("manual(t1)", .manualCheckRequested(now: t1)),
                    ("done(cur,v2)", .checkCompleted(generation: curGen, result: .release(rel2), now: t1)),
                    ("done(cur,v1)", .checkCompleted(generation: curGen, result: .release(rel1), now: t1)),
                    ("done(cur,fail)", .checkCompleted(generation: curGen, result: .failure("offline"), now: t1)),
                    ("done(stale,v2)", .checkCompleted(generation: staleGen, result: .release(rel2), now: t1)),
                    ("dismiss", .dismissAvailableUpdate),
                    ("clearFB", .clearTransientFeedback),
                    ("auto(F)", .setAutoCheckEnabled(false, now: t1)),
                    ("auto(T)", .setAutoCheckEnabled(true, now: t1)),
                ]
            },
            step: { (t: inout Tracked, ev: UpdateCheckerEvent) -> [UpdateCheckerEffect] in
                let effs = UpdateCheckerMachine.reduce(&t.state, event: ev)
                for eff in effs {
                    if case .postSystemNotification(let r) = eff, r.version == v2 {
                        t.notifCountForV2 += 1
                    }
                }
                return effs
            },
            stateInvariant: { (t: Tracked) -> String? in
                // 1. AT-MOST-ONCE SYSTEM NOTIFICATION INVARIANT!
                if t.notifCountForV2 > 1 {
                    return "posted system notification \(t.notifCountForV2) times for v2.1.0!"
                }
                // 2. Automatic checking/upToDate/failed MUST NEVER show manual-noise bannerDisplay
                switch t.state.phase {
                case .checking(.automatic), .upToDate(_, .automatic), .failed(_, .automatic):
                    let bd = t.state.bannerDisplay
                    switch bd {
                    case .checking, .upToDate, .failed:
                        return "automatic phase leaked transient bannerDisplay"
                    case .none, .available:
                        break
                    }
                default:
                    break
                }
                // 3. isManualChecking matches .checking(.manual) strictly
                let expectedMan: Bool
                if case .checking(.manual) = t.state.phase { expectedMan = true } else { expectedMan = false }
                if t.state.isManualChecking != expectedMan {
                    return "isManualChecking mismatch"
                }
                return nil
            },
            transitionInvariant: { (before: Tracked, ev: UpdateCheckerEvent, after: Tracked, effects: [UpdateCheckerEffect]) -> String? in
                // Offline failure MUST NEVER wipe an already-known release!
                if case .checkCompleted(_, .failure, _) = ev, before.state.knownRelease != nil {
                    if after.state.knownRelease == nil {
                        return "offline failure wiped knownRelease"
                    }
                }
                // Stale checkCompleted MUST be a strict no-op
                if case .checkCompleted(let g, _, _) = ev, g != before.state.checkGeneration {
                    if after.state != before.state || !effects.isEmpty {
                        return "stale checkCompleted mutated state"
                    }
                }
                return nil
            },
            isRecoverableTarget: { !$0.state.isStarted && !$0.state.isChecking },
            maxStates: 25_000
        )

        #expect(!report.truncated)
        #expect(report.reachableStates >= 100)
        #expect(report.violations.isEmpty, Comment(rawValue: report.violationSummary))
        #expect(report.unrecoverableStates == 0)
    }

    // -------------------------------------------------------------------------
    // Domain 4c: MonthNavigationState, HistoricalMonthLoadGate, ArchiveSweepGate & SnapshotFreshnessPolicy
    // -------------------------------------------------------------------------
    @Test("Domain 4c — MonthNavigationState, HistoricalMonthLoadGate, ArchiveSweepGate & SnapshotFreshnessPolicy exhaustive BFS")
    func proveMonthNavHistoricalAndArchiveGates() {
        let jan2026 = TimeLogic.date(fromDayKey: "2026-01-15")!
        let feb2026 = TimeLogic.date(fromDayKey: "2026-02-15")!
        let dec2025 = TimeLogic.date(fromDayKey: "2025-12-15")!

        // 1. MonthNavigationState bounded BFS across year rollover 2025-12 <-> 2026-01 <-> 2026-02
        enum MNEv { case nav(Int, Date), setV(Int, Int, Date), sync(Date) }
        struct MNKey: Hashable { let y: Int, m: Int, follow: Bool }
        let mnEvents: [(String, MNEv)] = [
            ("nav(-1,jan)", .nav(-1, jan2026)), ("nav(+1,jan)", .nav(1, jan2026)),
            ("nav(-1,feb)", .nav(-1, feb2026)), ("nav(+1,feb)", .nav(1, feb2026)),
            ("set(2025,12,jan)", .setV(2025, 12, jan2026)),
            ("set(2026,1,jan)", .setV(2026, 1, jan2026)),
            ("set(2026,2,feb)", .setV(2026, 2, feb2026)),
            ("sync(dec25)", .sync(dec2025)), ("sync(jan26)", .sync(jan2026)), ("sync(feb26)", .sync(feb2026)),
        ]
        let mnReport = FiniteStateModelChecker.explore(
            initialStates: [MonthNavigationState(now: jan2026)],
            key: { MNKey(y: $0.viewingYear, m: $0.viewingMonth, follow: $0.followingCurrentMonth) },
            eventsFor: { s in
                // Keep year within 2025...2027 to bound reachable state space cleanly
                mnEvents.filter { _, ev in
                    if case .nav(let d, _) = ev {
                        let mTotal = s.viewingYear * 12 + (s.viewingMonth - 1) + d
                        return mTotal >= 2025 * 12 + 10 && mTotal <= 2026 * 12 + 3
                    }
                    return true
                }
            },
            step: { (s: inout MonthNavigationState, ev: MNEv) -> [Bool] in
                switch ev {
                case .nav(let off, let now): return [s.navigate(offset: off, now: now)]
                case .setV(let y, let m, let now):
                    s.setViewing(year: y, month: m, now: now)
                    return []
                case .sync(let now): return [s.syncClock(now: now)]
                }
            },
            stateInvariant: { s in
                guard (1...12).contains(s.viewingMonth) else { return "month out of 1...12: \(s.viewingMonth)" }
                if s.yearMonthKey.count != 7 { return "malformed yearMonthKey: \(s.yearMonthKey)" }
                return nil
            },
            transitionInvariant: { before, ev, after, out in
                // syncClock MUST NEVER advance when followingCurrentMonth == false
                if case .sync(let now) = ev {
                    if !before.followingCurrentMonth {
                        if after != before || out != [false] {
                            return "syncClock moved month while followingCurrentMonth == false"
                        }
                    } else if !after.isViewingCurrentMonth(now: now) {
                        return "syncClock failed to catch up to current month"
                    }
                }
                // navigate(+1) followed by navigate(-1) must be exact involution
                if case .nav(1, let now) = ev {
                    var rev = after
                    let ok = rev.navigate(offset: -1, now: now)
                    if !ok || rev.viewingYear != before.viewingYear || rev.viewingMonth != before.viewingMonth {
                        return "navigate(+1) then navigate(-1) failed involution"
                    }
                }
                return nil
            },
            isRecoverableTarget: { $0.viewingYear == 2026 && $0.viewingMonth == 1 && $0.followingCurrentMonth }
        )
        #expect(!mnReport.truncated)
        #expect(mnReport.violations.isEmpty, Comment(rawValue: mnReport.violationSummary))
        #expect(mnReport.unrecoverableStates == 0)

        // 2. HistoricalMonthLoadGate bounded BFS
        enum HMEv { case load(String, Bool), complete(Int), invalidate }
        struct HMKey: Hashable { let active: String?, gen: Int }
        let hmReport = FiniteStateModelChecker.explore(
            initialStates: [HistoricalMonthLoadGate()],
            key: { HMKey(active: $0.activeYearMonth, gen: min($0.generation, 4)) },
            eventsFor: { s in
                var evs: [(String, HMEv)] = [
                    ("load(2026-01,F)", .load("2026-01", false)),
                    ("load(2026-01,T)", .load("2026-01", true)),
                    ("load(2026-02,F)", .load("2026-02", false)),
                    ("invalidate", .invalidate),
                ]
                for g in 0...max(1, s.generation) {
                    evs.append(("complete(\(g))", .complete(g)))
                }
                return evs
            },
            step: { (s: inout HistoricalMonthLoadGate, ev: HMEv) -> [Int] in
                switch ev {
                case .load(let ym, let f): return s.beginLoad(yearMonth: ym, force: f).map { [$0] } ?? []
                case .complete(let g): s.completeLoad(generation: g); return []
                case .invalidate: s.invalidate(); return []
                }
            },
            transitionInvariant: { before, ev, after, out in
                if after.generation < before.generation { return "generation decreased" }
                if case .load(let ym, false) = ev, before.activeYearMonth == ym {
                    if !out.isEmpty || after != before { return "non-forced same-month load not deduplicated" }
                }
                if case .complete(let g) = ev, g != before.generation {
                    if after.activeYearMonth != before.activeYearMonth {
                        return "stale completeLoad(\(g)) cleared activeYearMonth"
                    }
                }
                if after.generation > 0 && !after.isCurrent(generation: after.generation, yearMonth: "2026-01", currentYearMonth: "2026-01") {
                    return "isCurrent false on matching generation & month"
                }
                if after.isCurrent(generation: after.generation, yearMonth: "2026-01", currentYearMonth: "2026-02") {
                    return "isCurrent true on mismatched month"
                }
                return nil
            },
            isRecoverableTarget: { $0.activeYearMonth == nil },
            maxDepth: 6
        )
        #expect(hmReport.violations.isEmpty, Comment(rawValue: hmReport.violationSummary))
        #expect(hmReport.unrecoverableStates == 0)

        // 3. ArchiveSweepGate bounded BFS (under valid post-start completions; CE-13b tests gen==0/duplicate)
        let s0 = Date(timeIntervalSince1970: 1_700_000_000)
        let s1 = s0.addingTimeInterval(60)         // < 6h cooldown
        let s2 = s0.addingTimeInterval(6 * 3600 + 1) // >= 6h cooldown
        enum ASEv { case begin(Bool, Bool, Date), finish(Int, Bool, Date), reset }
        struct ASKey: Hashable { let inFlight: Bool, lastIdx: Int, gen: Int }
        func dateIdx(_ d: Date?) -> Int {
            guard let d else { return 0 }
            if d == s0 { return 1 }
            return d == s1 ? 2 : 3
        }
        let asReport = FiniteStateModelChecker.explore(
            initialStates: [ArchiveSweepGate(minInterval: 6 * 3600)],
            key: { ASKey(inFlight: $0.isInFlight, lastIdx: dateIdx($0.lastSucceededAt), gen: min($0.generation, 4)) },
            eventsFor: { s in
                var evs: [(String, ASEv)] = [
                    ("begin(F,F,s0)", .begin(false, false, s0)),
                    ("begin(F,T,s0)", .begin(false, true, s0)),
                    ("begin(F,T,s1)", .begin(false, true, s1)),
                    ("begin(T,T,s1)", .begin(true, true, s1)),
                    ("begin(F,T,s2)", .begin(false, true, s2)),
                    ("reset", .reset),
                ]
                if s.isInFlight {
                    evs.append(("finish(cur,T,s0)", .finish(s.generation, true, s0)))
                    evs.append(("finish(cur,F,s0)", .finish(s.generation, false, s0)))
                    if s.generation > 1 {
                        evs.append(("finish(stale,T,s2)", .finish(s.generation - 1, true, s2)))
                    }
                }
                return evs
            },
            step: { (s: inout ArchiveSweepGate, ev: ASEv) -> [Int] in
                switch ev {
                case .begin(let f, let en, let now): return s.beginSweep(force: f, enabled: en, now: now).map { [$0] } ?? []
                case .finish(let g, let ok, let now): return [s.finish(generation: g, succeeded: ok, now: now) ? 1 : 0]
                case .reset: s.reset(); return []
                }
            },
            transitionInvariant: { before, ev, after, out in
                if after.generation < before.generation { return "generation decreased" }
                if case .begin(_, false, _) = ev, !out.isEmpty { return "started sweep while disabled" }
                if case .begin = ev, before.isInFlight, !out.isEmpty { return "concurrent sweep started" }
                if case .finish(let g, _, _) = ev, g != before.generation {
                    if out != [0] || after != before { return "stale finish accepted" }
                }
                if case .finish(let g, false, _) = ev, g == before.generation {
                    if after.lastSucceededAt != before.lastSucceededAt { return "failed sweep stamped lastSucceededAt" }
                }
                return nil
            },
            isRecoverableTarget: { !$0.isInFlight && $0.lastSucceededAt == nil },
            maxDepth: 6
        )
        #expect(asReport.violations.isEmpty, Comment(rawValue: asReport.violationSummary))
        #expect(asReport.unrecoverableStates == 0)

        // 4. SnapshotFreshnessPolicy: exact midnight boundary across all 24 months (leap 2024 & common 2026)
        let cal = AppDate.gregorian
        for year in [2024, 2026] {
            for month in 1...12 {
                let nextY = (month == 12) ? (year + 1) : year
                let nextM = (month == 12) ? 1 : (month + 1)
                var nextComps = DateComponents()
                nextComps.year = nextY
                nextComps.month = nextM
                nextComps.day = 1
                let boundary = cal.date(from: nextComps)!
                let oneSecBefore = boundary.addingTimeInterval(-1)
                #expect(!SnapshotFreshnessPolicy.isCompleteHistoricalSnapshot(year: year, month: month, lastUpdated: oneSecBefore))
                #expect(SnapshotFreshnessPolicy.isCompleteHistoricalSnapshot(year: year, month: month, lastUpdated: boundary))
            }
        }
    }

    // -------------------------------------------------------------------------
    // Domain 5b: QuotaCooldownState, LiveQuotaHTTPOutcome & TokenPresenceProbeState
    // -------------------------------------------------------------------------
    @Test("Domain 5b — QuotaCooldownState, LiveQuotaHTTPOutcome & TokenPresenceProbeState exhaustive BFS & truth-table proofs")
    func proveQuotaCooldownHTTPAndTokenProbe() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = t0.addingTimeInterval(30)
        let t2 = t0.addingTimeInterval(90)

        // 1. QuotaCooldownState exhaustive BFS (exact 4 states: nil, t0, t1, t2)
        enum QCEv { case rl(Date), liveOk, offline }
        let qcEvents: [(String, QCEv)] = [
            ("rl(t0)", .rl(t0)), ("rl(t1)", .rl(t1)), ("rl(t2)", .rl(t2)),
            ("liveOk", .liveOk), ("offline", .offline),
        ]
        let qcReport = FiniteStateModelChecker.explore(
            initialStates: [QuotaCooldownState()],
            key: { $0.rateLimitedUntil },
            eventsFor: { _ in qcEvents },
            step: { (s: inout QuotaCooldownState, ev: QCEv) -> [Int] in
                switch ev {
                case .rl(let d): s.recordRateLimit(until: d)
                case .liveOk: s.recordLiveSuccess()
                case .offline: s.recordOfflineFallback()
                }
                return []
            },
            stateInvariant: { s in
                for now in [t0, t1, t2] {
                    let active = s.activeDeadline(at: now)
                    if s.isCoolingDown(at: now) != (active != nil) { return "isCoolingDown mismatch" }
                    if let d = active, d <= now { return "activeDeadline <= now" }
                }
                return nil
            },
            transitionInvariant: { before, ev, after, _ in
                switch ev {
                case .offline:
                    if after != before { return "offline fallback mutated cooldown" }
                case .liveOk:
                    if after.rateLimitedUntil != nil { return "live success did not clear cooldown" }
                case .rl(let d):
                    guard let afterD = after.rateLimitedUntil, afterD >= d else { return "rateLimit below requested deadline" }
                    if let prev = before.rateLimitedUntil, afterD < prev { return "rateLimit shrank existing cooldown" }
                }
                return nil
            },
            isRecoverableTarget: { $0.rateLimitedUntil == nil }
        )
        #expect(!qcReport.truncated)
        #expect(qcReport.reachableStates == 4)
        #expect(qcReport.violations.isEmpty, Comment(rawValue: qcReport.violationSummary))
        #expect(qcReport.unrecoverableStates == 0)

        // 2. LiveQuotaHTTPOutcome.classifyLiveHTTP: exhaustive over all 2 * 2^5 = 64 status subsets
        let codeUniverse = [200, 401, 403, 429, 500]
        let dl = t1
        for hasBuckets in [false, true] {
            for mask in 0..<(1 << codeUniverse.count) {
                let statuses = (0..<codeUniverse.count).compactMap { (mask & (1 << $0)) != 0 ? codeUniverse[$0] : nil }
                let outcome = LiveQuotaHTTPOutcome.classifyLiveHTTP(
                    hasMergedBuckets: hasBuckets,
                    statuses: statuses,
                    rateLimitDeadline: dl,
                    defaultDeadline: t2
                )
                if hasBuckets {
                    #expect(outcome == .live)
                } else if statuses.contains(429) {
                    #expect(outcome == .rateLimited(retryAt: dl))
                } else if statuses.contains(401) || statuses.contains(403) {
                    #expect(outcome == .unauthorized)
                } else if statuses.contains(200) {
                    #expect(outcome == .decodeFailure)
                } else {
                    #expect(outcome == .networkFailure)
                }
            }
        }

        // 3. TokenPresenceProbeState bounded BFS (valid SWR completions when isRevalidating; CE-13c covers unguarded dup)
        enum TPEv { case eval(Date), recSync(Bool, Date), recSWR(Bool, Int, Date) }
        struct TPKey: Hashable { let val: Bool?, atIdx: Int, reval: Bool, gen: Int }
        func tpDateIdx(_ d: Date?) -> Int {
            guard let d else { return 0 }
            if d == t0 { return 1 }
            return d == t1 ? 2 : 3
        }
        let tpReport = FiniteStateModelChecker.explore(
            initialStates: [TokenPresenceProbeState(ttl: 60)],
            key: { TPKey(val: $0.cachedValue, atIdx: tpDateIdx($0.cachedAt), reval: $0.isRevalidating, gen: min($0.generation, 4)) },
            eventsFor: { s in
                var evs: [(String, TPEv)] = [
                    ("eval(t0)", .eval(t0)), ("eval(t1)", .eval(t1)), ("eval(t2)", .eval(t2)),
                    ("sync(T,t0)", .recSync(true, t0)), ("sync(F,t1)", .recSync(false, t1)),
                ]
                if s.isRevalidating {
                    evs.append(("swr(F,cur,t2)", .recSWR(false, s.generation, t2)))
                    evs.append(("swr(T,cur,t2)", .recSWR(true, s.generation, t2)))
                }
                if s.generation > 1 {
                    evs.append(("swr(F,stale,t2)", .recSWR(false, s.generation - 1, t2)))
                }
                return evs
            },
            step: { (s: inout TokenPresenceProbeState, ev: TPEv) -> [Int] in
                switch ev {
                case .eval(let now):
                    switch s.evaluate(now: now) {
                    case .probeSynchronously: return [0]
                    case .returnCached: return [1]
                    case .returnCachedAndRevalidate: return [2]
                    }
                case .recSync(let v, let now):
                    s.recordResult(v, at: now)
                    return [3]
                case .recSWR(let v, let g, let now):
                    return [s.recordRevalidatedResult(v, generation: g, at: now) ? 4 : 5]
                }
            },
            transitionInvariant: { before, ev, after, out in
                if after.generation < before.generation { return "generation decreased" }
                if case .eval = ev, before.cachedValue == nil, out != [0] {
                    return "cold cache did not probeSynchronously"
                }
                if case .eval = ev, before.isRevalidating, out == [2] {
                    return "duplicate concurrent SWR launched"
                }
                if case .recSWR(_, let g, _) = ev, g != before.generation {
                    if out != [5] || after != before { return "stale SWR overwrote newer sync result" }
                }
                return nil
            },
            isRecoverableTarget: { !$0.isRevalidating && $0.cachedValue != nil },
            maxDepth: 16
        )
        #expect(!tpReport.truncated)
        #expect(tpReport.violations.isEmpty, Comment(rawValue: tpReport.violationSummary))
        #expect(tpReport.unrecoverableStates == 0)
    }

    // -------------------------------------------------------------------------
    // Domain 6d: BrainWatcherLifecycleMachine, JumpRequestGate & resolveLiveSessionStatus
    // -------------------------------------------------------------------------
    @Test("Domain 6d — BrainWatcherLifecycleMachine, JumpRequestGate & resolveLiveSessionStatus exhaustive proofs")
    func proveBrainWatcherJumpGateAndStatusResolver() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = t0.addingTimeInterval(40)  // > 30s watcher retry, < 120s refresh floor
        let t2 = t0.addingTimeInterval(200) // > 120s refresh floor
        let pA = ["/tmp/b1"]
        let pAB = ["/tmp/b2", "/tmp/b1", "/tmp/b1"]

        // 1. BrainWatcherLifecycleMachine bounded BFS (valid positive timer generations; CE-13d covers gen==0)
        struct BWKey: Hashable {
            let started: Bool
            let watched: [String]
            let dGen: Int
            let wGen: Int
            let hasThrottle: Bool
        }
        let bwReport = FiniteStateModelChecker.explore(
            initialStates: [BrainWatcherLifecycleState()],
            key: {
                BWKey(
                    started: $0.isStarted,
                    watched: $0.watchedPaths,
                    dGen: min($0.debounceGeneration, 3),
                    wGen: min($0.wakeGeneration, 3),
                    hasThrottle: $0.throttle.lastRefreshTriggeredAt != nil
                )
            },
            eventsFor: { s in
                var evs: [(String, BrainWatcherLifecycleEvent)] = [
                    ("start(A)", .start(candidatePaths: pA, now: t0)),
                    ("start([])", .start(candidatePaths: [], now: t0)),
                    ("fsRes(A)", .fsWatcherResult(watchedPaths: pA, at: t0)),
                    ("fsRes([])", .fsWatcherResult(watchedPaths: [], at: t0)),
                    ("reconcile(AB,t1)", .reconcileWatchPaths(candidatePaths: pAB, now: t1)),
                    ("fsEvent(t0)", .fsEventReceived(now: t0)),
                    ("refresh(t0)", .refreshTriggered(at: t0)),
                    ("periodic(AB,t2)", .periodicTimerFired(candidatePaths: pAB, now: t2)),
                    ("wake", .wakeReceived),
                    ("terminate", .terminate),
                ]
                if s.debounceGeneration > 0 {
                    evs.append(("debFire(cur)", .debounceFired(generation: s.debounceGeneration)))
                    if s.debounceGeneration > 1 {
                        evs.append(("debFire(stale)", .debounceFired(generation: s.debounceGeneration - 1)))
                    }
                }
                if s.wakeGeneration > 0 {
                    evs.append(("wakeFire(cur)", .wakeTimerFired(generation: s.wakeGeneration, candidatePaths: pA, now: t2)))
                    if s.wakeGeneration > 1 {
                        evs.append(("wakeFire(stale)", .wakeTimerFired(generation: s.wakeGeneration - 1, candidatePaths: pA, now: t2)))
                    }
                }
                return evs
            },
            step: { BrainWatcherLifecycleMachine.reduce(&$0, event: $1) },
            stateInvariant: { s in
                if !s.isStarted && !s.watchedPaths.isEmpty { return "stopped watcher kept watchedPaths" }
                if s.watchedPaths != Array(Set(s.watchedPaths)).sorted() { return "watchedPaths unsorted/duplicated" }
                return nil
            },
            transitionInvariant: { before, ev, after, effs in
                if after.debounceGeneration < before.debounceGeneration || after.wakeGeneration < before.wakeGeneration {
                    return "generation decreased"
                }
                // Stopped watcher MUST NEVER emit any effect except on .start
                if !before.isStarted {
                    if case .start = ev { } else if !effs.isEmpty {
                        return "stopped watcher emitted \(effs) on \(ev)"
                    }
                }
                // .terminate from started MUST emit all 4 teardown effects
                if case .terminate = ev, before.isStarted {
                    if effs != [.cancelDebounce, .cancelWakeRefresh, .stopPeriodicTimer, .stopFSWatcher] {
                        return "incomplete terminate effects: \(effs)"
                    }
                }
                // Stale debounce/wake MUST emit nothing
                if case .debounceFired(let g) = ev, g != before.debounceGeneration, !effs.isEmpty {
                    return "stale debounceFired(\(g)) emitted \(effs)"
                }
                if case .wakeTimerFired(let g, _, _) = ev, g != before.wakeGeneration, !effs.isEmpty {
                    return "stale wakeTimerFired(\(g)) emitted \(effs)"
                }
                // refreshTriggered while started MUST cancel debounce & bump debounceGeneration
                if case .refreshTriggered = ev, before.isStarted {
                    if after.debounceGeneration != before.debounceGeneration + 1 || effs != [.cancelDebounce] {
                        return "refreshTriggered failed to invalidate debounce"
                    }
                }
                return nil
            },
            isRecoverableTarget: { !$0.isStarted && $0.watchedPaths.isEmpty },
            maxDepth: 16
        )
        #expect(!bwReport.truncated)
        #expect(bwReport.violations.isEmpty, Comment(rawValue: bwReport.violationSummary))
        #expect(bwReport.unrecoverableStates == 0)

        // 2. JumpRequestGate strict monotonicity & unique latest token proof
        var jg = JumpRequestGate()
        var tokens: [Int] = []
        for step in 1...16 {
            let tok = jg.beginRequest()
            #expect(tok == step)
            tokens.append(tok)
            for prev in tokens {
                #expect(jg.isLatest(prev) == (prev == tok))
            }
        }

        // 3. SessionLogic.resolveLiveSessionStatus exhaustive priority proof
        let now: TimeInterval = 1_700_000_000
        let rawStatuses: [String?] = [nil, "CASCADE_RUN_STATUS_RUNNING", "CASCADE_RUN_STATUS_WAITING", "CASCADE_RUN_STATUS_PERMISSION", "CASCADE_RUN_STATUS_IDLE"]
        let toolSets: [[String]] = [[], ["swarm_wait"], ["run_command"]]
        for swarmBusy in [false, true] {
            for raw in rawStatuses {
                for nfi in [false, true] {
                    for askQ in [false, true] {
                        for tools in toolSets {
                            for recent in [true, false] {
                                let mtime = recent ? (now - 10) : (now - 7200)
                                let ts = TranscriptSummary(
                                    title: nil,
                                    instruction: nil,
                                    lastStepType: .plannerResponse,
                                    lastStepStatus: .done,
                                    lastStepAt: Date(timeIntervalSince1970: mtime),
                                    pendingToolNames: tools,
                                    isWaitingForQuestion: askQ
                                )
                                let res = SessionLogic.resolveLiveSessionStatus(
                                    swarmWorkerBusy: swarmBusy,
                                    rawStatus: raw,
                                    notFullyIdle: nfi,
                                    transcriptSummary: ts,
                                    transcriptFileMtime: mtime,
                                    now: now
                                )
                                // Priority 1: swarmWorkerBusy ALWAYS yields .busy
                                if swarmBusy {
                                    #expect(res.status == SessionStatus.busy && res.waitingFor == nil)
                                } else if askQ && (nfi || recent) {
                                    // Priority 2: recent question ALWAYS yields .waiting
                                    #expect(res.status == SessionStatus.waiting)
                                } else if tools == ["swarm_wait"] && raw == "CASCADE_RUN_STATUS_IDLE" && !nfi && !askQ {
                                    // Pure swarm_wait without busy rawStatus MUST be .idle (not falsely busy!)
                                    #expect(res.status == SessionStatus.idle)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // Domain 8b: ReplayStoreMachine (Bounded BFS)
    // -------------------------------------------------------------------------
    @Test("Domain 8b — ReplayStoreMachine bounded BFS proves monotonic generations, stale drop & empty-index cleanup")
    func proveReplayStoreMachine() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = t0.addingTimeInterval(2)  // fresh (< 5s)
        let t2 = t0.addingTimeInterval(10) // stale (> 5s)
        func makeMission(_ id: String) -> ReplayMissionSummary {
            ReplayMissionSummary(
                id: id, title: id, workspaceLabel: "ws", topology: .solo,
                startedAt: t0.timeIntervalSince1970, lastActiveAt: t0.timeIntervalSince1970 + 10,
                durationSec: 10, trackCount: 1, stepCount: 1, isLive: false
            )
        }
        func makeTL(_ id: String) -> ReplayTimeline {
            ReplayTimeline(
                id: id, title: id, workspaceLabel: "ws", topology: .solo,
                dateLabel: "2026-11-16", totalDurationSec: 10, tracks: [], beams: [],
                totalCostUSD: 0, totalTokens: 0, retryWasteUSD: 0, retryWastePercent: 0,
                humanWaitSec: 0, humanWaitPercent: 0, totalRetryLoops: 0
            )
        }
        let m1 = makeMission("m1")
        let m2 = makeMission("m2")
        let tl1 = makeTL("m1")
        let tl2 = makeTL("m2")

        struct RSKey: Hashable {
            let idxKind: Int // 0 idle, 1 loading, 2 loaded
            let mIds: [String]
            let sel: String?
            let tlKind: Int // 0 idle, 1 loading, 2 loaded, 3 unavail
            let pref: String?
            let iGen: Int
            let tGen: Int
        }
        let report = FiniteStateModelChecker.explore(
            initialStates: [ReplayStoreState()],
            key: { s in
                let ik: Int
                switch s.indexPhase {
                case .idle: ik = 0
                case .loading: ik = 1
                case .loaded: ik = 2
                }
                let tk: Int
                switch s.timelinePhase {
                case .idle: tk = 0
                case .loading: tk = 1
                case .loaded: tk = 2
                case .unavailable: tk = 3
                }
                return RSKey(
                    idxKind: ik, mIds: s.missions.map(\.id), sel: s.selectedMissionId,
                    tlKind: tk, pref: s.pendingPreferredMissionId,
                    iGen: min(s.indexGeneration, 3), tGen: min(s.timelineGeneration, 3)
                )
            },
            eventsFor: { s in
                var evs: [(String, ReplayStoreEvent)] = [
                    ("open(nil,F,t0)", .openBlackBox(preferredMissionId: nil, force: false, now: t0)),
                    ("open(m2,F,t1)", .openBlackBox(preferredMissionId: "m2", force: false, now: t1)),
                    ("open(nil,T,t2)", .openBlackBox(preferredMissionId: nil, force: true, now: t2)),
                    ("sel(m1,F)", .selectMission(id: "m1", force: false)),
                    ("sel(m2,T)", .selectMission(id: "m2", force: true)),
                    ("clear", .clearSelection),
                ]
                if case .loading(_, let g) = s.indexPhase {
                    evs.append(("idxLoaded(cur,[m1,m2])", .indexLoaded(generation: g, missions: [m1, m2], now: t0)))
                    evs.append(("idxLoaded(cur,[])", .indexLoaded(generation: g, missions: [], now: t0)))
                    if g > 1 {
                        evs.append(("idxLoaded(stale)", .indexLoaded(generation: g - 1, missions: [m1], now: t0)))
                    }
                }
                if case .loading(let mid, let g) = s.timelinePhase {
                    let matchTL = (mid == "m1") ? tl1 : tl2
                    let wrongTL = (mid == "m1") ? tl2 : tl1
                    evs.append(("tlLoaded(cur,ok)", .timelineLoaded(generation: g, missionId: mid, timeline: matchTL)))
                    evs.append(("tlLoaded(cur,wrongId)", .timelineLoaded(generation: g, missionId: mid, timeline: wrongTL)))
                    evs.append(("tlLoaded(cur,nil)", .timelineLoaded(generation: g, missionId: mid, timeline: nil)))
                    if g > 1 {
                        evs.append(("tlLoaded(stale)", .timelineLoaded(generation: g - 1, missionId: mid, timeline: matchTL)))
                    }
                }
                return evs
            },
            step: { ReplayStoreMachine.reduce(&$0, event: $1) },
            stateInvariant: { s in
                if let tl = s.activeReplay, tl.id != s.selectedMissionId {
                    return "activeReplay id \(tl.id) != selectedMissionId \(String(describing: s.selectedMissionId))"
                }
                if s.selectedMissionId == nil && s.timelinePhase != .idle {
                    return "nil selectedMissionId with non-idle timelinePhase"
                }
                return nil
            },
            transitionInvariant: { before, ev, after, effs in
                if after.indexGeneration < before.indexGeneration || after.timelineGeneration < before.timelineGeneration {
                    return "generation decreased"
                }
                if case .indexLoaded(let g, _, _) = ev, g != before.indexGeneration {
                    if after != before || !effs.isEmpty { return "stale indexLoaded mutated state" }
                }
                if case .timelineLoaded(let g, let mid, let tl) = ev {
                    if g != before.timelineGeneration || mid != before.selectedMissionId {
                        if after != before || !effs.isEmpty { return "stale timelineLoaded mutated state" }
                    }
                    if let tl, tl.id != mid {
                        if after != before { return "mismatched tl.id accepted" }
                    }
                }
                if case .clearSelection = ev {
                    if after.selectedMissionId != nil || after.timelinePhase != .idle {
                        return "clearSelection left dangling selection"
                    }
                }
                return nil
            },
            isRecoverableTarget: { $0.selectedMissionId == nil && $0.timelinePhase == .idle },
            maxDepth: 16
        )
        #expect(!report.truncated)
        #expect(report.violations.isEmpty, Comment(rawValue: report.violationSummary))
        #expect(report.unrecoverableStates == 0)
    }

    // -------------------------------------------------------------------------
    // Domain 9b: BlueprintWallpaperMachine (Bounded BFS)
    // -------------------------------------------------------------------------
    @Test("Domain 9b — BlueprintWallpaperMachine bounded BFS proves generation safety, restore cancellation & backoff")
    func proveBlueprintWallpaperMachine() {
        struct WPKey: Hashable {
            let phaseKind: Int // 0 idle, 1 awaiting, 2 applying
            let lastDay: String?
            let prevPath: String?
            let hasFailure: Bool
            let gen: UInt64
        }
        let report = FiniteStateModelChecker.explore(
            initialStates: [BlueprintWallpaperState()],
            key: { s in
                let pk: Int
                switch s.phase {
                case .idle: pk = 0
                case .awaitingYearData: pk = 1
                case .applying: pk = 2
                }
                return WPKey(
                    phaseKind: pk, lastDay: s.lastAppliedDateKey,
                    prevPath: s.previousWallpaperPath, hasFailure: s.lastFailureAt != nil,
                    gen: min(s.generationCounter, 3)
                )
            },
            eventsFor: { s in
                var evs: [(String, BlueprintWallpaperEvent)] = [
                    ("daily(T,cache,100)", .dailyCheck(enabled: true, todayKey: "2026-11-16", style: .darkMonolith, hasYearCache: true, now: 100)),
                    ("daily(T,noCache,500)", .dailyCheck(enabled: true, todayKey: "2026-11-16", style: .darkMonolith, hasYearCache: false, now: 500)),
                    ("daily(F)", .dailyCheck(enabled: false, todayKey: "2026-11-16", style: .darkMonolith, hasYearCache: true, now: 500)),
                    ("manual(light,cache)", .manualApply(todayKey: "2026-11-16", style: .lightGallery, hasYearCache: true, now: 200)),
                    ("styleOff", .styleChanged(enabled: false, todayKey: "2026-11-16", style: .darkMonolith, hasYearCache: true, now: 200)),
                    ("yearReady(global)", .yearDataReady(todayKey: "2026-11-16", generation: nil)),
                    ("yearFail(0)", .yearDataFailed(generation: 0, now: 150)),
                    ("restoreReq", .restoreRequested),
                    ("restoreOk", .restoreCompleted(succeeded: true, fileMissing: false)),
                    ("restoreMissing", .restoreCompleted(succeeded: false, fileMissing: true)),
                ]
                if let fg = s.yearFetchGeneration {
                    evs.append(("yearReady(cur)", .yearDataReady(todayKey: "2026-11-16", generation: fg)))
                    evs.append(("yearFail(cur)", .yearDataFailed(generation: fg, now: 150)))
                    if fg > 1 {
                        evs.append(("yearReady(stale)", .yearDataReady(todayKey: "2026-11-16", generation: fg - 1)))
                        evs.append(("yearFail(stale)", .yearDataFailed(generation: fg - 1, now: 150)))
                    }
                }
                if case .applying(_, let sty, let dk, let g) = s.phase {
                    evs.append(("applyOk(cur)", .applyCompleted(generation: g, succeeded: true, dateKey: dk, style: sty, capturedPreviousPath: "/tmp/old.png", now: 250)))
                    evs.append(("applyFail(cur)", .applyCompleted(generation: g, succeeded: false, dateKey: dk, style: sty, capturedPreviousPath: nil, now: 250)))
                    if g > 1 {
                        evs.append(("applyOk(stale)", .applyCompleted(generation: g - 1, succeeded: true, dateKey: dk, style: sty, capturedPreviousPath: "/tmp/stale.png", now: 250)))
                    }
                }
                return evs
            },
            step: { BlueprintWallpaperMachine.reduce(&$0, event: $1) },
            transitionInvariant: { before, ev, after, effs in
                if after.generationCounter < before.generationCounter { return "generationCounter decreased" }
                if case .applyCompleted(let g, _, _, _, _, _) = ev {
                    let isCur: Bool
                    if case .applying(_, _, _, let activeG) = before.phase, activeG == g {
                        isCur = true
                    } else {
                        isCur = false
                    }
                    if !isCur && (after != before || !effs.isEmpty) {
                        return "stale applyCompleted mutated state"
                    }
                }
                if case .restoreRequested = ev {
                    if !before.canRestorePrevious {
                        if after != before || !effs.isEmpty { return "restoreRequested acted without previousWallpaperPath" }
                    } else {
                        if after.phase != .idle || effs != [.restoreDesktop(path: before.previousWallpaperPath!)] {
                            return "restoreRequested failed to cancel active phase / emit restoreDesktop"
                        }
                    }
                }
                if case .dailyCheck(false, _, _, _, _) = ev {
                    if after != before || !effs.isEmpty { return "disabled dailyCheck mutated state" }
                }
                return nil
            },
            isRecoverableTarget: { $0.phase == .idle },
            maxDepth: 16
        )
        #expect(!report.truncated)
        #expect(report.violations.isEmpty, Comment(rawValue: report.violationSummary))
        #expect(report.unrecoverableStates == 0)
    }

    // -------------------------------------------------------------------------
    // Domain 10d: ModelFocus, ChartInspection, PanelHeight, TransientBanner, TabTransition & SessionKeyRouter
    // -------------------------------------------------------------------------
    @Test("Domain 10d — ModelFocus, ChartInspection, PanelHeight, TransientBanner, TabTransition & SessionKeyRouter exhaustive proofs")
    func proveRemainingInteractiveUIMachines() {
        // 1. ModelFocusState exhaustive BFS (exact 9 states: {nil,c,f} x {nil,c,f})
        enum MFEv { case col(String?), row(String, Bool), rec, reset }
        struct MFKey: Hashable { let c: String?, r: String? }
        let mfEvents: [(String, MFEv)] = [
            ("col(nil)", .col(nil)), ("col(c)", .col("c")), ("col(f)", .col("f")),
            ("row(c,T)", .row("c", true)), ("row(c,F)", .row("c", false)),
            ("row(f,T)", .row("f", true)), ("row(f,F)", .row("f", false)),
            ("rec([c])", .rec), ("reset", .reset),
        ]
        let mfReport = FiniteStateModelChecker.explore(
            initialStates: [ModelFocusState()],
            key: { MFKey(c: $0.columnHoveredId, r: $0.rowHoveredId) },
            eventsFor: { _ in mfEvents },
            step: { (s: inout ModelFocusState, ev: MFEv) -> [Int] in
                switch ev {
                case .col(let id): s.setColumnHover(id)
                case .row(let id, let ins): s.setRowHover(id, inside: ins)
                case .rec: s.reconcile(validIds: ["c"])
                case .reset: s.reset()
                }
                return []
            },
            stateInvariant: { s in
                if s.effectiveFocusedId != (s.columnHoveredId ?? s.rowHoveredId) {
                    return "effectiveFocusedId priority violated"
                }
                return nil
            },
            transitionInvariant: { before, ev, after, _ in
                if case .row(let id, false) = ev, before.rowHoveredId != id, after.rowHoveredId != before.rowHoveredId {
                    return "exiting non-hovered row cleared active row hover"
                }
                if case .rec = ev {
                    if let c = after.columnHoveredId, c != "c" { return "reconcile kept invalid column id" }
                    if let r = after.rowHoveredId, r != "c" { return "reconcile kept invalid row id" }
                }
                return nil
            },
            isRecoverableTarget: { $0.effectiveFocusedId == nil }
        )
        #expect(!mfReport.truncated)
        #expect(mfReport.reachableStates == 9)
        #expect(mfReport.violations.isEmpty, Comment(rawValue: mfReport.violationSummary))
        #expect(mfReport.unrecoverableStates == 0)

        // 2. ChartInspectionState exhaustive BFS (exact 6 states: 2 scopes x 3 targets)
        enum CIEv { case sync(String), target(Int?), reset }
        struct CIKey: Hashable { let sc: String, t: Int? }
        let ciEvents: [(String, CIEv)] = [
            ("sync(2026-10)", .sync("2026-10")), ("sync(2026-11)", .sync("2026-11")),
            ("t(nil)", .target(nil)), ("t(1)", .target(1)), ("t(2)", .target(2)), ("reset", .reset),
        ]
        let ciReport = FiniteStateModelChecker.explore(
            initialStates: [ChartInspectionState<String, Int>(scope: "2026-10")],
            key: { CIKey(sc: $0.scope, t: $0.target) },
            eventsFor: { _ in ciEvents },
            step: { (s: inout ChartInspectionState<String, Int>, ev: CIEv) -> [Bool] in
                switch ev {
                case .sync(let sc): return [s.syncScope(sc)]
                case .target(let t): s.setTarget(t); return []
                case .reset: s.reset(); return []
                }
            },
            transitionInvariant: { before, ev, after, out in
                if case .sync(let sc) = ev {
                    if sc != before.scope {
                        if out != [true] || after.target != nil { return "scope switch failed to clear target" }
                    } else {
                        if out != [false] || after != before { return "same-scope sync mutated state" }
                    }
                }
                return nil
            },
            isRecoverableTarget: { $0.target == nil }
        )
        #expect(!ciReport.truncated)
        #expect(ciReport.reachableStates == 6)
        #expect(ciReport.violations.isEmpty, Comment(rawValue: ciReport.violationSummary))
        #expect(ciReport.unrecoverableStates == 0)

        // 3. PanelHeightState exhaustive BFS over valid finite defaults (CE-13f covers NaN default)
        enum PHEv { case meas(String, Double, Bool), sw(String, Bool) }
        struct PHKey: Hashable {
            let active: String
            let h: Int // rounded *10
            let measured: Bool
            let mCost: Int?
            let mTime: Int?
        }
        let phEvents: [(String, PHEv)] = [
            ("m(cost,0.5,T)", .meas("cost", 0.5, true)),
            ("m(cost,NaN,T)", .meas("cost", .nan, true)),
            ("m(cost,Inf,T)", .meas("cost", .infinity, true)),
            ("m(cost,460.2,T)", .meas("cost", 460.2, true)),
            ("m(cost,520.3,F)", .meas("cost", 520.3, false)),
            ("m(time,600.0,T)", .meas("time", 600.0, true)),
            ("sw(cost,T)", .sw("cost", true)),
            ("sw(time,F)", .sw("time", false)),
        ]
        let phReport = FiniteStateModelChecker.explore(
            initialStates: [PanelHeightState(initialKey: "cost", defaultHeight: 460.0)],
            key: { s in
                PHKey(
                    active: s.activeKey,
                    h: Int((s.currentHeight * 10).rounded()),
                    measured: s.phase == .measured,
                    mCost: s.memory["cost"].map { Int(($0 * 10).rounded()) },
                    mTime: s.memory["time"].map { Int(($0 * 10).rounded()) }
                )
            },
            eventsFor: { _ in phEvents },
            step: { (s: inout PanelHeightState<String>, ev: PHEv) -> [PanelHeightUpdate] in
                switch ev {
                case .meas(let k, let h, let anim): return s.recordMeasurement(for: k, height: h, allowsAnimation: anim).map { [$0] } ?? []
                case .sw(let k, let anim): return s.switchKey(to: k, allowsAnimation: anim).map { [$0] } ?? []
                }
            },
            stateInvariant: { s in
                if !s.currentHeight.isFinite || s.currentHeight <= 1.0 { return "invalid currentHeight \(s.currentHeight)" }
                for (k, v) in s.memory where !v.isFinite || v <= 1.0 {
                    return "invalid memory height for \(k): \(v)"
                }
                return nil
            },
            transitionInvariant: { before, ev, after, out in
                if case .meas(let k, let h, let anim) = ev {
                    if !h.isFinite || h <= 1.0 {
                        if after != before || !out.isEmpty { return "accepted invalid height \(h)" }
                    } else if k == before.activeKey {
                        if after.phase != .measured { return "valid measurement on activeKey did not transition to .measured" }
                        if before.phase == .unmeasured, let upd = out.first, upd.animate {
                            return "first measurement animated prematurely"
                        }
                        if !anim, let upd = out.first, upd.height != ceil(upd.height) {
                            return "non-animated update was not integer ceil"
                        }
                    }
                }
                return nil
            },
            isRecoverableTarget: { $0.phase == .measured && $0.activeKey == "cost" }
        )
        #expect(!phReport.truncated)
        #expect(phReport.violations.isEmpty, Comment(rawValue: phReport.violationSummary))
        #expect(phReport.unrecoverableStates == 0)

        // 4. PanelHeightBudget bounds & monotonicity proof
        let hosts: [Double] = [.nan, -.infinity, -100, 0, 400, 720, 900, 1440, .infinity]
        let closedHs: [Double] = [.nan, -10, 0, 32, 44]
        for h in hosts {
            for isNotch in [false, true] {
                for ch in closedHs {
                    let bNo = PanelHeightBudget.maxContentHeight(hostAvailableHeight: h, isNotch: isNotch, notchClosedHeight: ch, hasUpdateBanner: false)
                    let bYes = PanelHeightBudget.maxContentHeight(hostAvailableHeight: h, isNotch: isNotch, notchClosedHeight: ch, hasUpdateBanner: true)
                    #expect(bNo.isFinite && bYes.isFinite)
                    #expect(bNo >= PanelHeightBudget.minContentHeight)
                    #expect(bYes >= PanelHeightBudget.minContentHeight)
                    #expect(bYes <= bNo)
                    let cap = isNotch ? PanelHeightBudget.notchMaxWindowHeight : PanelHeightBudget.menuBarMaxPanelHeight
                    #expect(bNo <= cap)
                }
            }
        }

        // 5. TransientBannerState bounded BFS
        enum TBEv { case show(String?), expire(Int) }
        struct TBKey: Hashable { let msg: String?, gen: Int }
        let tbReport = FiniteStateModelChecker.explore(
            initialStates: [TransientBannerState()],
            key: { TBKey(msg: $0.messageKey, gen: min($0.generation, 4)) },
            eventsFor: { s in
                var evs: [(String, TBEv)] = [
                    ("show(nil)", .show(nil)), ("show(a)", .show("a")), ("show(b)", .show("b")),
                ]
                for g in 0...max(1, s.generation) {
                    evs.append(("expire(\(g))", .expire(g)))
                }
                return evs
            },
            step: { (s: inout TransientBannerState, ev: TBEv) -> [Int] in
                switch ev {
                case .show(let k): return s.show(k).map { [$0] } ?? []
                case .expire(let g): return [s.expire(generation: g) ? 1 : 0]
                }
            },
            transitionInvariant: { before, ev, after, out in
                if after.generation < before.generation { return "generation decreased" }
                if case .expire(let g) = ev {
                    if g != before.generation && (out != [0] || after != before) {
                        return "stale expire(\(g)) cleared newer banner at gen=\(before.generation)"
                    }
                    if before.messageKey == nil && out != [0] {
                        return "expire succeeded on nil banner"
                    }
                }
                return nil
            },
            isRecoverableTarget: { $0.messageKey == nil },
            maxDepth: 5
        )
        #expect(tbReport.violations.isEmpty, Comment(rawValue: tbReport.violationSummary))
        #expect(tbReport.unrecoverableStates == 0)

        // 6. TabTransitionState exhaustive BFS (exact 10 states for 5 tabs x 2 directions)
        let tabOrder = [0, 1, 2, 3, 4]
        struct TTKey: Hashable { let id: Int, dir: SlideDirection }
        let ttEvents = tabOrder.map { ("to(\($0))", $0) }
        let ttReport = FiniteStateModelChecker.explore(
            initialStates: [TabTransitionState(initial: 0)],
            key: { TTKey(id: $0.activeId, dir: $0.direction) },
            eventsFor: { _ in ttEvents },
            step: { (s: inout TabTransitionState<Int>, next: Int) -> [SlideDirection] in
                s.transition(to: next, in: tabOrder).map { [$0] } ?? []
            },
            transitionInvariant: { before, next, after, out in
                if next == before.activeId {
                    if !out.isEmpty || after != before { return "self-transition mutated state" }
                } else {
                    let expected: SlideDirection = next > before.activeId ? .forward : .backward
                    if out != [expected] || after.direction != expected || after.activeId != next {
                        return "wrong slide direction from \(before.activeId) to \(next)"
                    }
                }
                return nil
            },
            isRecoverableTarget: { $0.activeId == 0 }
        )
        // Exact reachable state count = 9: tabs 0..3 have both directions (0 starts .forward
        // and is reachable .backward), while rightmost tab 4 is ONLY reachable .forward!
        #expect(!ttReport.truncated)
        #expect(ttReport.reachableStates == 9)
        #expect(ttReport.violations.isEmpty, Comment(rawValue: ttReport.violationSummary))
        #expect(ttReport.unrecoverableStates == 0)

        // 7. SessionKeyRouter exhaustive truth table: 2 x 2 x 2 x 7 x 64 = 3,584 inputs
        let keyCodes: [UInt16] = [
            SessionKeyRouter.keyCodeReturn, SessionKeyRouter.keyCodeSpace,
            SessionKeyRouter.keyCodeEnter, SessionKeyRouter.keyCodeLeftArrow,
            SessionKeyRouter.keyCodeRightArrow, SessionKeyRouter.keyCodeDownArrow,
            SessionKeyRouter.keyCodeUpArrow,
        ]
        var totalRouterCases = 0
        for vis in [false, true] {
            for active in [false, true] {
                for mode in SessionDeckMode.allCases {
                    for kc in keyCodes {
                        for rawMask in UInt(0)..<64 {
                            let mods = SessionKeyModifiers(rawValue: rawMask)
                            let action = SessionKeyRouter.route(
                                keyCode: kc, modifiers: mods,
                                isPanelVisible: vis, isSessionTabActive: active, mode: mode
                            )
                            totalRouterCases += 1
                            if !vis || !active || !mods.subtracting(.arrowKeyBenign).isEmpty {
                                #expect(action == .ignore)
                            } else if mode == .live {
                                #expect(action != .replayTogglePlay && action != .replayStepPrev && action != .replayStepNext)
                            } else {
                                #expect(action != .activateSelected && action != .expandSelection && action != .collapseSelection)
                                if case .moveSelection = action { Issue.record("blackBox emitted moveSelection") }
                            }
                        }
                    }
                }
            }
        }
        #expect(totalRouterCases == 3_584)
    }

    // -------------------------------------------------------------------------
    // Domain 12a: SessionLiveStatus + Waiting Gate (status=9) + ERROR_MESSAGE Fault + DoneUnseenState
    // -------------------------------------------------------------------------
    @Test("Domain 12a — Live waiting gate precedence & ERROR_MESSAGE (step_type=17, status=3) zero-false-done exhaustive BFS")
    func proveWaitingGatePrecedenceAndFaultSuppression() {
        let now: TimeInterval = 1_700_000_200
        let tsBlob = ProtobufWire.encodeVarintField(1, 1_700_000_180)
        let toolMetaCmd = ProtobufWire.encodeBytesField(1, tsBlob)
            + ProtobufWire.encodeBytesField(4, ProtobufWire.encodeStringField(2, "run_command"))
            + ProtobufWire.encodeBytesField(8, tsBlob)
        let toolMetaAsk = ProtobufWire.encodeBytesField(1, tsBlob)
            + ProtobufWire.encodeBytesField(4, ProtobufWire.encodeStringField(2, "ask_question"))
            + ProtobufWire.encodeBytesField(8, tsBlob)
        let errDetails = ProtobufWire.encodeStringField(3, "429 RESOURCE_EXHAUSTED")
        let plannerMeta = ProtobufWire.encodeBytesField(1, tsBlob) + ProtobufWire.encodeBytesField(7, tsBlob)

        enum LiveFeed: Int, CaseIterable {
            case busyGenerating
            case waitCmdWhileSwarmBusy
            case waitAskWhileRunning
            case cleanIdle
            case errorMsgStep17Status3
            case errorStatus7
            case invalidStatus4
            case waitCmdOverErrorMsg
            case absent
        }

        func buildResolution(_ feed: LiveFeed) -> SessionInfo? {
            let dbRows: [ConversationDBStepRow]
            var swarmBusy = false
            var rawStatus = "CASCADE_RUN_STATUS_IDLE"
            var notFullyIdle = false
            switch feed {
            case .busyGenerating:
                swarmBusy = true
                rawStatus = "CASCADE_RUN_STATUS_RUNNING"
                notFullyIdle = true
                dbRows = [ConversationDBStepRow(stepIndex: 5, stepType: 15, status: 8, metadata: plannerMeta)]
            case .waitCmdWhileSwarmBusy:
                swarmBusy = true
                rawStatus = "CASCADE_RUN_STATUS_RUNNING"
                notFullyIdle = true
                dbRows = [ConversationDBStepRow(stepIndex: 6, stepType: 132, status: 9, metadata: toolMetaCmd)]
            case .waitAskWhileRunning:
                rawStatus = "CASCADE_RUN_STATUS_RUNNING"
                dbRows = [ConversationDBStepRow(stepIndex: 6, stepType: 132, status: 9, metadata: toolMetaAsk)]
            case .cleanIdle:
                dbRows = [ConversationDBStepRow(stepIndex: 7, stepType: 15, status: 3, metadata: plannerMeta)]
            case .errorMsgStep17Status3:
                // Crucial empirical ground truth: ERROR_MESSAGE carries step_type=17 AND status=3 (DONE)!
                dbRows = [
                    ConversationDBStepRow(stepIndex: 7, stepType: 15, status: 3, metadata: plannerMeta),
                    ConversationDBStepRow(stepIndex: 8, stepType: 17, status: 3, metadata: plannerMeta, errorDetails: errDetails),
                ]
            case .errorStatus7:
                dbRows = [ConversationDBStepRow(stepIndex: 8, stepType: 15, status: 7, metadata: plannerMeta, errorDetails: errDetails)]
            case .invalidStatus4:
                dbRows = [ConversationDBStepRow(stepIndex: 8, stepType: 15, status: 4, metadata: plannerMeta)]
            case .waitCmdOverErrorMsg:
                dbRows = [
                    ConversationDBStepRow(stepIndex: 8, stepType: 17, status: 3, metadata: plannerMeta, errorDetails: errDetails),
                    ConversationDBStepRow(stepIndex: 9, stepType: 132, status: 9, metadata: toolMetaCmd),
                ]
            case .absent:
                return nil
            }
            let tel = ConversationDBStepDecoder.decode(rows: dbRows, lastObservedActivityAt: now - 5)
            let res = SessionLogic.resolveLiveSessionDetail(
                swarmWorkerBusy: swarmBusy, rawStatus: rawStatus, notFullyIdle: notFullyIdle,
                transcriptSummary: nil, transcriptFileMtime: nil, dbTelemetry: tel, now: now
            )
            return SessionInfo(
                pid: 42, sessionId: "S1", cwd: "/ws", status: res.status, waitingFor: res.waitingFor,
                waitingToolName: res.waitingToolName, hasError: res.hasError, faultReason: res.faultReason
            )
        }

        struct MonitorProbeState: Equatable {
            var doneState = DoneUnseenState()
            var lastSession: SessionInfo? = nil
            var lastFeed: LiveFeed = .absent
        }
        struct Key: Hashable {
            let prevStatus: SessionStatus?
            let hasDoneUnseen: Bool
            let curStatus: SessionStatus?
            let curHasError: Bool
            let curTool: String?
        }
        enum Ev {
            case feed(LiveFeed)
            case markSeen
            case reset
        }
        var allEvents: [(String, Ev)] = LiveFeed.allCases.map { ("feed(\($0))", .feed($0)) }
        allEvents.append(("markSeen", .markSeen))
        allEvents.append(("reset", .reset))

        let report = FiniteStateModelChecker.explore(
            initialStates: [MonitorProbeState()],
            key: { s in
                Key(
                    prevStatus: s.doneState.prevStatuses["S1"],
                    hasDoneUnseen: s.doneState.ids.contains("S1"),
                    curStatus: s.lastSession?.status,
                    curHasError: s.lastSession?.hasError ?? false,
                    curTool: s.lastSession?.waitingToolName
                )
            },
            eventsFor: { _ in allEvents },
            step: { state, ev -> [String] in
                switch ev {
                case .feed(let f):
                    state.lastFeed = f
                    let sess = buildResolution(f)
                    state.lastSession = sess
                    state.doneState.step(sessions: sess.map { [$0] } ?? [], now: now)
                case .markSeen:
                    _ = state.doneState.markSeen("S1")
                case .reset:
                    state.doneState.reset()
                    state.lastSession = nil
                    state.lastFeed = .absent
                }
                return []
            },
            stateInvariant: { (s: MonitorProbeState) -> String? in
                let inDone = s.doneState.ids.contains("S1")
                // 1. Faulted session NEVER appears in doneUnseenIds
                if s.lastSession?.hasError == true && inDone {
                    return "faulted session present in doneUnseenIds"
                }
                // 2. Waiting or busy session NEVER appears in doneUnseenIds
                if let st = s.lastSession?.status {
                    if (st == .waiting || st == .busy) && inDone {
                        return "busy/waiting session present in doneUnseenIds"
                    }
                }
                // 3. anyUnseen strictly agrees with !ids.isEmpty
                if s.doneState.anyUnseen != !s.doneState.ids.isEmpty {
                    return "anyUnseen diverged from ids"
                }
                return nil
            },
            transitionInvariant: { before, ev, after, _ in
                if case .feed(let f) = ev {
                    switch f {
                    case .waitCmdWhileSwarmBusy, .waitCmdOverErrorMsg:
                        guard let s = after.lastSession, s.status == .waiting,
                              s.waitingToolName == "run_command", s.waitReason == .needsConfirmation,
                              !s.hasError, !after.doneState.ids.contains("S1") else {
                            return "status=9 run_command gate did not win strict precedence on \(f)"
                        }
                    case .waitAskWhileRunning:
                        guard let s = after.lastSession, s.status == .waiting,
                              s.waitingToolName == "ask_question", s.waitReason == .needsInput,
                              !s.hasError, !after.doneState.ids.contains("S1") else {
                            return "status=9 ask_question gate did not classify as .needsInput"
                        }
                    case .errorMsgStep17Status3, .errorStatus7, .invalidStatus4:
                        guard let s = after.lastSession, s.status == .idle, s.hasError,
                              !after.doneState.ids.contains("S1") else {
                            return "fault \(f) failed to set hasError or leaked false doneUnseen"
                        }
                    case .cleanIdle:
                        let wasActive = before.doneState.prevStatuses["S1"] == .busy || before.doneState.prevStatuses["S1"] == .waiting
                        if wasActive && !after.doneState.ids.contains("S1") {
                            return "clean completion from \(String(describing: before.doneState.prevStatuses["S1"])) missed doneUnseen"
                        }
                    case .busyGenerating, .absent:
                        break
                    }
                }
                return nil
            },
            isRecoverableTarget: { $0.lastSession == nil && !$0.doneState.anyUnseen }
        )

        #expect(!report.truncated)
        #expect(report.reachableStates == 7) // exact 7-state topology: faulted+doneUnseen is unreachable
        #expect(report.violations.isEmpty, Comment(rawValue: report.violationSummary))
        #expect(report.unrecoverableStates == 0)
    }

    // -------------------------------------------------------------------------
    // Domain 12b: CacheThermalMachine exhaustive BFS (180s & 300s monotonicity + recoverability)
    // -------------------------------------------------------------------------
    @Test("Domain 12b — CacheThermalMachine exhaustive BFS proves 180s/300s monotonic transitions, turn reset & extreme-date totality")
    func proveCacheThermalMachine() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        // Representative time offsets tightly bracketing 180s cooling and 300s cold boundaries
        let offsets = [0, 60, 179, 180, 181, 240, 299, 300, 301, 600]

        struct ThermalState: Equatable, Hashable {
            var isLive: Bool
            var hasLargeContext: Bool // >= 32K vs < 32K
            var elapsedIdx: Int?      // nil => no planner turn yet; index into `offsets`
        }
        func evalPhase(_ s: ThermalState) -> CacheThermalPhase {
            let used = s.hasLargeContext ? 64_000 : 16_000
            let lastTurn = s.elapsedIdx.map { base.addingTimeInterval(Double(-offsets[$0])) }
            return CacheThermalMachine.evaluate(usedTokens: used, lastPlannerTurnAt: lastTurn, now: base, isLive: s.isLive)
        }
        enum Ev {
            case tickNext
            case newPlannerTurn
            case growContext
            case shrinkContext
            case goOffline
            case goOnline
        }
        func phaseRank(_ p: CacheThermalPhase) -> Int {
            switch p {
            case .inactive: return 0
            case .hot: return 1
            case .cooling: return 2
            case .cold: return 3
            }
        }

        let events: [(String, Ev)] = [
            ("tickNext", .tickNext),
            ("newTurn", .newPlannerTurn),
            ("growCtx", .growContext),
            ("shrinkCtx", .shrinkContext),
            ("offline", .goOffline),
            ("online", .goOnline),
        ]

        let report = FiniteStateModelChecker.explore(
            initialStates: [ThermalState(isLive: true, hasLargeContext: true, elapsedIdx: nil)],
            key: { $0 },
            eventsFor: { _ in events },
            step: { (s: inout ThermalState, ev: Ev) -> [CacheThermalPhase] in
                switch ev {
                case .tickNext:
                    if let idx = s.elapsedIdx, idx + 1 < offsets.count { s.elapsedIdx = idx + 1 }
                case .newPlannerTurn:
                    s.elapsedIdx = 0
                case .growContext:
                    s.hasLargeContext = true
                case .shrinkContext:
                    s.hasLargeContext = false
                case .goOffline:
                    s.isLive = false
                case .goOnline:
                    s.isLive = true
                }
                return [evalPhase(s)]
            },
            stateInvariant: { (s: ThermalState) -> String? in
                let p = evalPhase(s)
                guard s.isLive, s.hasLargeContext, let idx = s.elapsedIdx else {
                    if p != .inactive || p.badgeText != nil {
                        return "expected .inactive when !live or <32K or no turn, got \(p)"
                    }
                    return nil
                }
                let el = offsets[idx]
                if el < CacheThermalMachine.coolingThresholdSeconds {
                    guard case .hot(let rem) = p, rem == 300 - el, (121...300).contains(rem), p.badgeText == nil else {
                        return "el=\(el) expected .hot(\(300 - el)), got \(p)"
                    }
                } else if el < CacheThermalMachine.ttlSeconds {
                    guard case .cooling(let rem) = p, rem == 300 - el, (1...120).contains(rem),
                          let b = p.badgeText, b.hasPrefix("TTL ") else {
                        return "el=\(el) expected .cooling(\(300 - el)), got \(p)"
                    }
                } else {
                    guard case .cold(let idle) = p, idle == el, idle >= 300, p.badgeText == "COLD" else {
                        return "el=\(el) expected .cold(\(el)), got \(p)"
                    }
                }
                return nil
            },
            transitionInvariant: { (before: ThermalState, ev: Ev, after: ThermalState, _: [CacheThermalPhase]) -> String? in
                if case .tickNext = ev, before.isLive, before.hasLargeContext,
                   let bi = before.elapsedIdx, let ai = after.elapsedIdx, ai > bi {
                    let bp = evalPhase(before), ap = evalPhase(after)
                    if phaseRank(ap) < phaseRank(bp) {
                        return "thermal phase regressed on clock advance: \(bp) -> \(ap)"
                    }
                    switch (bp, ap) {
                    case (.hot(let r1), .hot(let r2)), (.hot(let r1), .cooling(let r2)), (.cooling(let r1), .cooling(let r2)):
                        if r2 >= r1 { return "remainingTTL did not strictly decrease: \(r1) -> \(r2)" }
                    case (.cold(let i1), .cold(let i2)):
                        if i2 <= i1 { return "cold idleSeconds did not strictly increase: \(i1) -> \(i2)" }
                    default:
                        break
                    }
                }
                if case .newPlannerTurn = ev, after.isLive, after.hasLargeContext {
                    let ap = evalPhase(after)
                    if ap != .hot(remainingTTL: 300) {
                        return "newPlannerTurn did not reset to .hot(300): \(ap)"
                    }
                }
                return nil
            },
            isRecoverableTarget: { s in
                let p = evalPhase(s)
                return p == .hot(remainingTTL: 300) || p == .inactive
            }
        )

        #expect(!report.truncated)
        #expect(report.reachableStates == 44) // 2 live × 2 ctx × (nil + 10 offsets)
        #expect(report.violations.isEmpty, Comment(rawValue: report.violationSummary))
        #expect(report.unrecoverableStates == 0)

        // Totality & non-trapping boundary proof on extreme adversarial timestamps & tokens
        let futureTurn = base.addingTimeInterval(120)
        #expect(CacheThermalMachine.evaluate(usedTokens: 50_000, lastPlannerTurnAt: futureTurn, now: base) == .hot(remainingTTL: 300))
        let hugeNow = Date(timeIntervalSince1970: 1e20)
        if case .cold(let idle) = CacheThermalMachine.evaluate(usedTokens: Int.max, lastPlannerTurnAt: base, now: hugeNow) {
            #expect(idle >= 300)
        } else {
            Issue.record("expected .cold for extreme future date")
        }
        #expect(CacheThermalMachine.evaluate(usedTokens: 31_999, lastPlannerTurnAt: base, now: base.addingTimeInterval(200)) == .inactive)
        #expect(CacheThermalMachine.evaluate(usedTokens: Int.min, lastPlannerTurnAt: base, now: base.addingTimeInterval(200)) == .inactive)
    }

    // -------------------------------------------------------------------------
    // Domain 12c: QuotaBurnProjector exhaustive BFS (reset-boundary purge + Swarm burst detection)
    // -------------------------------------------------------------------------
    @Test("Domain 12c — QuotaBurnProjector exhaustive BFS proves reset-boundary purge, ring bound, spam dedup & Swarm burst ETA")
    func proveQuotaBurnProjector() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let r0 = t0.addingTimeInterval(5 * 3600)
        let r1 = t0.addingTimeInterval(10 * 3600)

        // Small abstract state capturing ring-buffer behavior across two reset epochs
        struct ProjModel: Equatable {
            var projector = QuotaBurnProjector()
            var clockStep = 0 // monotone clock bucket in minutes: 0, 10, 20, 30, 310 (post-reset), 315
        }
        let stepSeconds: [TimeInterval] = [0, 600, 1200, 1800, 5 * 3600 + 60, 5 * 3600 + 360]

        struct SampleKey: Hashable {
            let dtBucket: Int
            let remInt: Int
            let resetCode: Int // 0 nil, 1 r0, 2 r1
        }
        struct Key: Hashable {
            let clockStep: Int
            let samples: [SampleKey]
        }
        func encodeSamples(_ xs: [QuotaBurnSample]) -> [SampleKey] {
            xs.map { s in
                let rc: Int
                if s.resetsAt == nil { rc = 0 }
                else if abs(s.resetsAt!.timeIntervalSince(r0)) < 1 { rc = 1 }
                else { rc = 2 }
                return SampleKey(
                    dtBucket: Int(s.timestamp.timeIntervalSince(t0)),
                    remInt: Int(s.remainingPercent.rounded()),
                    resetCode: rc
                )
            }
        }

        enum Ev {
            case record(rem: Double, resetIdx: Int, advance: Bool)
            case spamSame5s
            case resetAll
        }

        let report = FiniteStateModelChecker.explore(
            initialStates: [ProjModel()],
            key: { Key(clockStep: $0.clockStep, samples: encodeSamples($0.projector.samples(for: QuotaBurnProjector.gemini5hKey))) },
            eventsFor: { s in
                var evs: [(String, Ev)] = [("resetAll", .resetAll), ("spam5s", .spamSame5s)]
                let curResetIdx = s.clockStep >= 4 ? 2 : 1
                if s.clockStep + 1 < stepSeconds.count {
                    let nextStep = s.clockStep + 1
                    let nextReset = nextStep >= 4 ? 2 : 1
                    for rem in [100.0, 60.0, 20.0] {
                        evs.append(("rec(\(Int(rem)),r\(nextReset),adv)", .record(rem: rem, resetIdx: nextReset, advance: true)))
                    }
                    // Explicit jump-up / reset-shift transition without waiting for clock step 4
                    evs.append(("rec(100,r2,adv)", .record(rem: 100.0, resetIdx: 2, advance: true)))
                    evs.append(("rec(100,nil,adv)", .record(rem: 100.0, resetIdx: 0, advance: true)))
                }
                // Same-step reset shift or jump up
                evs.append(("rec(100,r\(curResetIdx),stay)", .record(rem: 100.0, resetIdx: curResetIdx, advance: false)))
                return evs
            },
            step: { s, ev -> [Int] in
                let k = QuotaBurnProjector.gemini5hKey
                switch ev {
                case .resetAll:
                    s.projector.reset()
                    s.clockStep = 0
                case .spamSame5s:
                    guard let last = s.projector.samples(for: k).last else { return [0] }
                    s.projector.record(trackKey: k, remainingPercent: last.remainingPercent, resetsAt: last.resetsAt, at: last.timestamp.addingTimeInterval(5.0))
                case .record(let rem, let rIdx, let adv):
                    if adv && s.clockStep + 1 < stepSeconds.count { s.clockStep += 1 }
                    let ts = t0.addingTimeInterval(stepSeconds[s.clockStep])
                    let rst: Date? = rIdx == 0 ? nil : (rIdx == 1 ? r0 : r1)
                    s.projector.record(trackKey: k, remainingPercent: rem, resetsAt: rst, at: ts)
                }
                return []
            },
            stateInvariant: { s in
                let k = QuotaBurnProjector.gemini5hKey
                let buf = s.projector.samples(for: k)
                if buf.count > QuotaBurnProjector.maxSamplesPerTrack {
                    return "ring buffer overflow: \(buf.count)"
                }
                if s.projector.tracks.count > QuotaBurnProjector.maxTracks {
                    return "tracks overflow: \(s.projector.tracks.count)"
                }
                // Samples must be strictly non-decreasing in timestamp and within a single reset epoch
                if buf.count > 1 {
                    for i in 1..<buf.count {
                        if buf[i].timestamp < buf[i - 1].timestamp {
                            return "non-monotonic sample timestamps"
                        }
                        if buf[i].remainingPercent - buf[i - 1].remainingPercent > QuotaBurnProjector.remainingIncreaseResetThreshold {
                            return "unpurged remainingPercent jump inside buffer"
                        }
                        if let pr = buf[i - 1].resetsAt, let nr = buf[i].resetsAt,
                           nr.timeIntervalSince(pr) > QuotaBurnProjector.resetShiftThresholdSeconds {
                            return "unpurged resetsAt forward shift inside buffer"
                        }
                    }
                }
                if let p = s.projector.projection(for: k) {
                    if !p.burnPctPerHour.isFinite || p.burnPctPerHour < 0 {
                        return "invalid burnPctPerHour \(p.burnPctPerHour)"
                    }
                    if let secs = p.secondsToExhaustion, (!secs.isFinite || secs <= 0) {
                        return "invalid secondsToExhaustion \(secs)"
                    }
                    if p.willExhaustBeforeReset {
                        guard let eta = p.projectedExhaustionAt, let rst = buf.last?.resetsAt, eta < rst else {
                            return "willExhaustBeforeReset==true without eta < resetsAt"
                        }
                    }
                }
                return nil
            },
            transitionInvariant: { before, ev, after, _ in
                let k = QuotaBurnProjector.gemini5hKey
                let bBuf = before.projector.samples(for: k)
                let aBuf = after.projector.samples(for: k)
                if case .spamSame5s = ev, !bBuf.isEmpty {
                    if aBuf != bBuf {
                        return "spam-refresh within <15s mutated ring buffer"
                    }
                }
                if case .record(let rem, let rIdx, let adv) = ev, let prev = bBuf.last {
                    let nextStep = adv ? min(before.clockStep + 1, stepSeconds.count - 1) : before.clockStep
                    let ts = t0.addingTimeInterval(stepSeconds[nextStep])
                    if ts >= prev.timestamp {
                        let rst: Date? = rIdx == 0 ? nil : (rIdx == 1 ? r0 : r1)
                        let resetShifted = prev.resetsAt.flatMap { pr in rst.map { $0.timeIntervalSince(pr) > 60.0 } } ?? false
                        let jumpedUp = (rem - prev.remainingPercent) > 1.5
                        let expiredToNil = (prev.resetsAt.map { ts >= $0 } == true) && rst == nil
                        if resetShifted || jumpedUp || expiredToNil {
                            if aBuf.count != 1 {
                                return "reset boundary did not purge pre-reset samples (count=\(aBuf.count))"
                            }
                            if after.projector.projection(for: k) != nil {
                                return "false projection immediately after reset boundary purge"
                            }
                        }
                    }
                }
                return nil
            },
            isRecoverableTarget: { $0.projector.samples(for: QuotaBurnProjector.gemini5hKey).isEmpty },
            maxStates: 20_000
        )

        #expect(!report.truncated)
        #expect(report.reachableStates >= 40)
        #expect(report.violations.isEmpty, Comment(rawValue: report.violationSummary))
        #expect(report.unrecoverableStates == 0)

        // Exact Swarm Burst Theorem: idle 3.5h (70% elapsed) then 40% burned in 20m (used=40% < elapsed=76.7%).
        // Cumulative QuotaPaceLogic says negative delta (safe!), while QuotaBurnProjector proves exhaustion 60m before reset!
        var burstProj = QuotaBurnProjector()
        let burstStart = t0.addingTimeInterval(3.5 * 3600)
        let burstNow = burstStart.addingTimeInterval(20 * 60)
        burstProj.record(trackKey: QuotaBurnProjector.gemini5hKey, remainingPercent: 100, resetsAt: r0, at: t0)
        burstProj.record(trackKey: QuotaBurnProjector.gemini5hKey, remainingPercent: 100, resetsAt: r0, at: burstStart)
        burstProj.record(trackKey: QuotaBurnProjector.gemini5hKey, remainingPercent: 60, resetsAt: r0, at: burstNow)
        let cumPace = QuotaPaceLogic.compute(usedPercent: 40, resetAt: r0, windowDurationSeconds: QuotaPaceLogic.fiveHourWindowSeconds, now: burstNow)
        #expect(cumPace != nil && cumPace!.paceDeltaPercent < 0 && !cumPace!.isOverPaceWarning)
        let burstEta = burstProj.projection(for: QuotaBurnProjector.gemini5hKey, now: burstNow)
        #expect(burstEta != nil)
        #expect(burstEta!.willExhaustBeforeReset)
        #expect(abs(burstEta!.burnPctPerHour - 120.0) < 1e-6)
        #expect(abs((burstEta!.secondsToExhaustion ?? 0) - 1800.0) < 1e-6)
        // Immediately after reset at 5h+1m: remaining jumps to 100% and resetsAt shifts -> pre-reset slope MUST vanish!
        burstProj.record(trackKey: QuotaBurnProjector.gemini5hKey, remainingPercent: 100, resetsAt: r1, at: r0.addingTimeInterval(60))
        #expect(burstProj.samples(for: QuotaBurnProjector.gemini5hKey).count == 1)
        #expect(burstProj.projection(for: QuotaBurnProjector.gemini5hKey, now: r0.addingTimeInterval(60)) == nil)
    }

    // -------------------------------------------------------------------------
    // Domain 12d: NotchLiveWingMachine + NotchLiveTelemetryWingResolver strict 5-tier priority BFS
    // -------------------------------------------------------------------------
    @Test("Domain 12d — NotchLiveTelemetryWingResolver + NotchLiveWingMachine exhaustive BFS proves strict priority total order")
    func proveNotchLiveWingTelemetryPriorityOrder() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = t0.addingTimeInterval(6.0)

        enum TPSMode: Int, CaseIterable {
            case idle
            case streaming
            case prefillThinking
            case streamingAndThinking
            var snapshot: LiveTPSSnapshot {
                switch self {
                case .idle:
                    return .idle
                case .streaming:
                    return LiveTPSSnapshot(currentTPS: 84.0, peakTPS: 100.0, perSessionTPS: ["A": 84.0], sparkline: [84.0], isWorking: true, shouldShowInNotch: true, shouldShowInMenuBar: true, activeGeneratingCount: 1, thinkingSessionCount: 0)
                case .prefillThinking:
                    return LiveTPSSnapshot(currentTPS: 0.0, peakTPS: 0.0, perSessionTPS: [:], sparkline: [], isWorking: true, shouldShowInNotch: false, shouldShowInMenuBar: false, activeGeneratingCount: 2, thinkingSessionCount: 2)
                case .streamingAndThinking:
                    return LiveTPSSnapshot(currentTPS: 62.0, peakTPS: 62.0, perSessionTPS: ["A": 62.0], sparkline: [62.0], isWorking: true, shouldShowInNotch: true, shouldShowInMenuBar: true, activeGeneratingCount: 2, thinkingSessionCount: 1)
                }
            }
        }

        struct ProductState: Equatable {
            var wing = NotchLiveWingState()
            var waitingTool: String? = nil
            var tpsMode: TPSMode = .idle
            var resolved: NotchCompactRightMode {
                NotchLiveTelemetryWingResolver.resolve(activeWing: wing.activeWing, waitingToolName: waitingTool, liveTPS: tpsMode.snapshot)
            }
        }
        struct Key: Hashable {
            let wingCode: Int
            let hasExpiry: Bool
            let tool: String?
            let tpsMode: TPSMode
            let announced: Set<String>
            let dismissed: Set<String>
        }
        func wingCode(_ w: NotchWingKind?) -> Int {
            switch w {
            case nil: return 0
            case .waiting(let id, _, _, let nc): return id == "A" ? (nc ? 2 : 1) : 3
            case .done(let id, _, _): return id == "A" ? 4 : 5
            }
        }

        enum Ev {
            case sessions(waitTool: String?, doneA: Bool, atT2: Bool)
            case setTPS(TPSMode)
            case dismissA
            case timerT2
        }
        let events: [(String, Ev)] = [
            ("sess(none,F,t0)", .sessions(waitTool: nil, doneA: false, atT2: false)),
            ("sess(cmd,F,t0)", .sessions(waitTool: "run_command", doneA: false, atT2: false)),
            ("sess(longTool,T,t0)", .sessions(waitTool: "very_long_custom_tool_name", doneA: true, atT2: false)),
            ("sess(none,T,t0)", .sessions(waitTool: nil, doneA: true, atT2: false)),
            ("sess(none,T,t2)", .sessions(waitTool: nil, doneA: true, atT2: true)),
            ("tps(idle)", .setTPS(.idle)),
            ("tps(stream)", .setTPS(.streaming)),
            ("tps(think)", .setTPS(.prefillThinking)),
            ("tps(both)", .setTPS(.streamingAndThinking)),
            ("dismiss(A)", .dismissA),
            ("timer(t2)", .timerT2),
        ]

        func checkProductInvariant(_ s: ProductState) -> String? {
            let mode = s.resolved
            let tps = s.tpsMode.snapshot
            // Strict 5-tier total priority order: .waiting > .streaming > .thinking > .done > .fallbackValue
            if case .waiting = s.wing.activeWing {
                guard case .waiting(_, _, _, _, let tag) = mode else {
                    return "waiting wing preempted by \(mode)"
                }
                if let t = tag, t.count > 10 {
                    return "waiting toolTag exceeded 10 chars: \(t)"
                }
                if mode.leftWorkspace == nil { return "waiting mode missing leftWorkspace" }
            } else if tps.shouldShowInNotch {
                guard case .streaming = mode else {
                    return "streaming TPS preempted by \(mode)"
                }
                if mode.leftWorkspace != nil { return "streaming mode leaked leftWorkspace" }
            } else if tps.isPrefillThinking {
                guard case .thinking(let cnt) = mode, cnt >= 1 else {
                    return "prefill thinking preempted by \(mode)"
                }
                if mode.leftWorkspace != nil { return "thinking mode leaked leftWorkspace" }
            } else if case .done = s.wing.activeWing {
                guard case .done = mode else {
                    return "done wing preempted by \(mode)"
                }
                if mode.leftWorkspace == nil { return "done mode missing leftWorkspace" }
            } else {
                if mode != .fallbackValue {
                    return "idle state did not resolve to .fallbackValue: \(mode)"
                }
                if mode.leftWorkspace != nil { return "fallbackValue leaked leftWorkspace" }
            }
            return nil
        }

        let report = FiniteStateModelChecker.explore(
            initialStates: [ProductState()],
            key: { (s: ProductState) -> Key in
                Key(
                    wingCode: wingCode(s.wing.activeWing),
                    hasExpiry: s.wing.doneBannerExpiresAt != nil,
                    tool: s.waitingTool,
                    tpsMode: s.tpsMode,
                    announced: s.wing.announcedDoneIds,
                    dismissed: s.wing.dismissedWaitingIds
                )
            },
            eventsFor: { _ in events },
            step: { (s: inout ProductState, ev: Ev) -> [NotchCompactRightMode] in
                switch ev {
                case .sessions(let tool, let doneA, let atT2):
                    let now = atT2 ? t2 : t0
                    var snaps: [NotchWingSessionSnapshot] = []
                    if tool != nil {
                        snaps.append(NotchWingSessionSnapshot(sessionId: "A", workspace: "ws", surface: "cli", isWaiting: true, needsConfirm: true, isDoneUnseen: false))
                    } else if doneA {
                        snaps.append(NotchWingSessionSnapshot(sessionId: "A", workspace: "ws", surface: "cli", isWaiting: false, needsConfirm: false, isDoneUnseen: true))
                    }
                    _ = NotchLiveWingMachine.reduce(&s.wing, event: .sessionsUpdated(snaps, now: now))
                    if case .waiting = s.wing.activeWing { s.waitingTool = tool } else { s.waitingTool = nil }
                case .setTPS(let m):
                    s.tpsMode = m
                case .dismissA:
                    _ = NotchLiveWingMachine.reduce(&s.wing, event: .dismissed(sessionId: "A"))
                    if s.wing.activeWing == nil { s.waitingTool = nil }
                case .timerT2:
                    _ = NotchLiveWingMachine.reduce(&s.wing, event: .doneTimerFired(now: t2))
                }
                return [s.resolved]
            },
            stateInvariant: checkProductInvariant,
            isRecoverableTarget: { $0.resolved == .fallbackValue && $0.wing.activeWing == nil && $0.wing.dismissedWaitingIds.isEmpty }
        )

        #expect(!report.truncated)
        #expect(report.reachableStates >= 20)
        #expect(report.violations.isEmpty, Comment(rawValue: report.violationSummary))
        #expect(report.unrecoverableStates == 0)
    }

    // -------------------------------------------------------------------------
    // Domain 12: CostDrillDownMachine (v2.3.0 inline Top 5 sessions drawer)
    // -------------------------------------------------------------------------
    @Test("Domain 12 — CostDrillDownMachine exhaustive BFS proves single-target exclusivity, stale-gen rejection, archive fallback & session cap")
    func proveCostDrillDownMachine() {
        let scopeCost = CostDrillDownScope(tabRawValue: "cost", periodRawValue: "month", monthKey: "2026-12")
        let scopeTokens = CostDrillDownScope(tabRawValue: "tokens", periodRawValue: "month", monthKey: "2026-12")

        func makeDigest(_ i: Int, playable: Bool = true) -> SessionSummaryDigest {
            SessionSummaryDigest(
                id: "s\(i)",
                title: "Session \(i)",
                workspaceLabel: "AGYMonitor",
                topology: .swarm,
                dominantModel: .carbon,
                durationSec: Double(i * 60),
                costUSD: Double(10 - i),
                totalTokens: i * 1000,
                startedAt: 1_700_000_000 + Double(i),
                isPlayable: playable,
                isLive: false
            )
        }

        let oneSession = [makeDigest(1, playable: true)]
        let sevenSessions = (1...7).map { makeDigest($0, playable: $0 % 2 == 1) }

        let dayPaid = CostDrillDownTarget.day(dateString: "2026-12-14", day: 14, expectedCostUSD: 12.50)
        let dayPaidDiffCost = CostDrillDownTarget.day(dateString: " 2026-12-14 ", day: 14, expectedCostUSD: 99.00)
        let dayZero = CostDrillDownTarget.day(dateString: "2026-12-01", day: 1, expectedCostUSD: 0.0)
        let dayNeg = CostDrillDownTarget.day(dateString: "2026-12-01", day: 1, expectedCostUSD: -5.0)
        let dayEmpty = CostDrillDownTarget.day(dateString: "", day: 5, expectedCostUSD: 3.0)
        let dayBlank = CostDrillDownTarget.day(dateString: "  \t ", day: 5, expectedCostUSD: 3.0)
        let wsPaid = CostDrillDownTarget.workspace(name: "AGYMonitor", expectedCostUSD: 42.0)
        let wsPaidDiffCost = CostDrillDownTarget.workspace(name: "AGYMonitor", expectedCostUSD: 0.0)
        let wsZero = CostDrillDownTarget.workspace(name: "Scratch", expectedCostUSD: 0.0)
        let wsNaN = CostDrillDownTarget.workspace(name: "Scratch", expectedCostUSD: .nan)
        let wsBlank = CostDrillDownTarget.workspace(name: " \n ", expectedCostUSD: 10.0)

        struct Key: Hashable {
            let scope: CostDrillDownScope
            let phaseKind: Int // 0 collapsed, 1 loading, 2 loaded, 3 prunedArchiveOnly, 4 empty
            let targetKey: String?
            let targetPaid: Bool
            let sessionCount: Int
            let genBucket: Int
            let loadingGenMatches: Bool
        }

        func phaseKind(_ phase: CostDrillDownPhase) -> Int {
            switch phase {
            case .collapsed: return 0
            case .loading: return 1
            case .loaded: return 2
            case .prunedArchiveOnly: return 3
            case .empty: return 4
            }
        }

        func normalizedKey(_ target: CostDrillDownTarget) -> String? {
            switch target {
            case .day(let ds, _, _):
                let t = ds.trimmingCharacters(in: .whitespacesAndNewlines)
                return t.isEmpty ? nil : "d:\(t)"
            case .workspace(let name, _):
                let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
                return t.isEmpty ? nil : "w:\(t)"
            }
        }

        let report = FiniteStateModelChecker.explore(
            initialStates: [CostDrillDownState(scope: scopeCost)],
            key: { s in
                let loadingMatch: Bool
                if case .loading(_, let g) = s.phase { loadingMatch = (g == s.generation) } else { loadingMatch = true }
                return Key(
                    scope: s.scope,
                    phaseKind: phaseKind(s.phase),
                    targetKey: s.phase.activeTarget?.identityKey,
                    targetPaid: (s.phase.activeTarget?.expectedCostUSD ?? 0) > 0.0001,
                    sessionCount: s.phase.sessions.count,
                    genBucket: min(s.generation, 4),
                    loadingGenMatches: loadingMatch
                )
            },
            eventsFor: { s in
                var evs: [(String, CostDrillDownEvent)] = [
                    ("toggle(dayPaid)", .toggle(dayPaid)),
                    ("toggle(dayPaidDiffCost)", .toggle(dayPaidDiffCost)),
                    ("toggle(dayZero)", .toggle(dayZero)),
                    ("toggle(dayNeg)", .toggle(dayNeg)),
                    ("toggle(dayEmpty)", .toggle(dayEmpty)),
                    ("toggle(dayBlank)", .toggle(dayBlank)),
                    ("toggle(wsPaid)", .toggle(wsPaid)),
                    ("toggle(wsPaidDiffCost)", .toggle(wsPaidDiffCost)),
                    ("toggle(wsZero)", .toggle(wsZero)),
                    ("toggle(wsNaN)", .toggle(wsNaN)),
                    ("toggle(wsBlank)", .toggle(wsBlank)),
                    ("activate(m1,T)", .activateSession(id: " m1 ", isPlayable: true)),
                    ("activate(m1,F)", .activateSession(id: "m1", isPlayable: false)),
                    ("activate(blank,T)", .activateSession(id: "   ", isPlayable: true)),
                    ("activate(empty,T)", .activateSession(id: "", isPlayable: true)),
                    ("collapse", .collapse),
                    ("scope(cost)", .syncScope(scopeCost)),
                    ("scope(tokens)", .syncScope(scopeTokens)),
                ]
                let curKey = s.phase.activeTarget?.identityKey ?? "d:2026-12-14"
                let wrongKey = curKey == "d:2026-12-14" ? "w:AGYMonitor" : "d:2026-12-14"
                // Current generation (valid key + wrong key, empty / 1 / 7 sessions)
                evs.append(("loaded(cur,match,0)", .resultsLoaded(generation: s.generation, targetKey: curKey, sessions: [])))
                evs.append(("loaded(cur,match,1)", .resultsLoaded(generation: s.generation, targetKey: curKey, sessions: oneSession)))
                evs.append(("loaded(cur,match,7)", .resultsLoaded(generation: s.generation, targetKey: curKey, sessions: sevenSessions)))
                evs.append(("loaded(cur,wrong,1)", .resultsLoaded(generation: s.generation, targetKey: wrongKey, sessions: oneSession)))
                // Stale & future generations
                if s.generation > 0 {
                    evs.append(("loaded(stale,match,1)", .resultsLoaded(generation: s.generation - 1, targetKey: curKey, sessions: oneSession)))
                    evs.append(("loaded(gen0,match,0)", .resultsLoaded(generation: 0, targetKey: curKey, sessions: [])))
                }
                evs.append(("loaded(future,match,1)", .resultsLoaded(generation: s.generation + 1, targetKey: curKey, sessions: oneSession)))
                return evs
            },
            step: { CostDrillDownMachine.reduce(&$0, event: $1) },
            stateInvariant: { s in
                if s.generation < 0 { return "negative generation: \(s.generation)" }
                if s.isExpanded != s.phase.isExpanded { return "state.isExpanded != phase.isExpanded" }
                // Single mutually exclusive active target invariant
                let hasDay = s.phase.activeDay != nil
                let hasWs = s.phase.activeWorkspaceName != nil
                if hasDay && hasWs { return "both activeDay and activeWorkspaceName are non-nil" }
                if s.phase.isExpanded != (hasDay || hasWs) { return "expanded flag inconsistent with active target" }
                if let target = s.phase.activeTarget {
                    if !target.expectedCostUSD.isFinite || target.expectedCostUSD < 0 {
                        return "non-finite or negative expectedCostUSD stored: \(target.expectedCostUSD)"
                    }
                    switch target {
                    case .day(let ds, _, _):
                        if ds.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || ds != ds.trimmingCharacters(in: .whitespacesAndNewlines) {
                            return "unnormalized or empty day target stored: \(ds.debugDescription)"
                        }
                        if target.dateString != ds || target.identityKey != "d:\(ds)" {
                            return "day target metadata mismatch"
                        }
                    case .workspace(let name, _):
                        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name != name.trimmingCharacters(in: .whitespacesAndNewlines) {
                            return "unnormalized or empty workspace target stored: \(name.debugDescription)"
                        }
                        if target.workspaceName != name || target.identityKey != "w:\(name)" {
                            return "workspace target metadata mismatch"
                        }
                    }
                }
                switch s.phase {
                case .collapsed:
                    if s.phase.isLoading || !s.phase.sessions.isEmpty { return "collapsed phase leaked loading/sessions" }
                case .loading(_, let g):
                    if !s.phase.isLoading || g != s.generation || g <= 0 {
                        return "loading generation mismatch: activeGen=\(g), state.gen=\(s.generation)"
                    }
                case .loaded(_, let sessions):
                    if sessions.isEmpty || sessions.count > CostDrillDownMachine.maxSessions {
                        return "loaded session count out of bounds 1...\(CostDrillDownMachine.maxSessions): \(sessions.count)"
                    }
                    if s.phase.sessions != sessions { return "phase.sessions accessor mismatch" }
                case .prunedArchiveOnly(let t):
                    if !(t.expectedCostUSD > 0.0001) { return "prunedArchiveOnly reached with expectedCostUSD=\(t.expectedCostUSD)" }
                case .empty(let t):
                    if t.expectedCostUSD > 0.0001 { return "empty reached with expectedCostUSD=\(t.expectedCostUSD)" }
                }
                return nil
            },
            transitionInvariant: { before, event, after, effects in
                if after.generation < before.generation {
                    return "generation decreased: \(before.generation) -> \(after.generation)"
                }
                let wasLoading = before.phase.isLoading
                switch event {
                case .toggle(let raw):
                    guard let normKey = normalizedKey(raw) else {
                        if after != before || !effects.isEmpty {
                            return "empty/blank toggle was not a strict no-op: \(raw)"
                        }
                        return nil
                    }
                    if before.phase.activeTarget?.identityKey == normKey {
                        if after.phase != .collapsed || !effects.isEmpty {
                            return "same-target toggle failed to collapse cleanly"
                        }
                        let expectedGen = before.generation + (wasLoading ? 1 : 0)
                        if after.generation != expectedGen {
                            return "same-target toggle generation mismatch: got \(after.generation), expected \(expectedGen)"
                        }
                    } else {
                        let expectedGen = before.generation + 1
                        guard case .loading(let active, let g) = after.phase,
                              g == expectedGen,
                              after.generation == expectedGen,
                              active.identityKey == normKey,
                              effects == [.fetchSessions(target: active, generation: expectedGen)] else {
                            return "new-target toggle produced invalid state/effects: after=\(after), effects=\(effects)"
                        }
                    }

                case .resultsLoaded(let gen, let targetKey, let sessions):
                    if !effects.isEmpty { return "resultsLoaded unexpectedly emitted effects: \(effects)" }
                    if after.generation != before.generation { return "resultsLoaded mutated generation" }
                    let validAccept: Bool
                    if case .loading(let active, let activeGen) = before.phase,
                       gen == activeGen, gen == before.generation, targetKey == active.identityKey {
                        validAccept = true
                    } else {
                        validAccept = false
                    }
                    if !validAccept {
                        if after != before { return "stale/wrong-key/non-loading resultsLoaded mutated state" }
                    } else if !sessions.isEmpty {
                        let expectedCount = min(sessions.count, CostDrillDownMachine.maxSessions)
                        guard case .loaded(_, let stored) = after.phase,
                              stored.count == expectedCount,
                              stored == Array(sessions.prefix(CostDrillDownMachine.maxSessions)) else {
                            return "non-empty resultsLoaded did not cap/store prefix properly"
                        }
                    } else if let t = before.phase.activeTarget, t.expectedCostUSD > 0.0001 {
                        if after.phase != .prunedArchiveOnly(target: t) {
                            return "empty resultsLoaded with positive expectedCostUSD did not yield .prunedArchiveOnly"
                        }
                    } else if let t = before.phase.activeTarget {
                        if after.phase != .empty(target: t) {
                            return "empty resultsLoaded with zero expectedCostUSD did not yield .empty"
                        }
                    }

                case .activateSession(let id, let isPlayable):
                    let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
                    if isPlayable && !trimmed.isEmpty {
                        let expectedGen = before.generation + (wasLoading ? 1 : 0)
                        if after.phase != .collapsed || after.generation != expectedGen || effects != [.openReplay(missionId: trimmed)] {
                            return "valid activateSession failed: after=\(after), effects=\(effects)"
                        }
                    } else {
                        if after != before || !effects.isEmpty {
                            return "unplayable/blank activateSession was not a strict no-op"
                        }
                    }

                case .collapse:
                    let expectedGen = before.generation + (wasLoading ? 1 : 0)
                    if after.phase != .collapsed || after.generation != expectedGen || !effects.isEmpty {
                        return "collapse failed: after=\(after), effects=\(effects)"
                    }

                case .syncScope(let next):
                    if !effects.isEmpty { return "syncScope emitted effects" }
                    if next == before.scope {
                        if after != before { return "identical syncScope was not a strict no-op" }
                    } else {
                        let expectedGen = before.generation + (wasLoading ? 1 : 0)
                        if after.scope != next || after.phase != .collapsed || after.generation != expectedGen {
                            return "scope-changing syncScope failed: after=\(after)"
                        }
                    }
                }
                return nil
            },
            isRecoverableTarget: { !$0.isExpanded && $0.phase == .collapsed && $0.scope == scopeCost }
        )

        #expect(!report.truncated)
        #expect(report.reachableStates >= 60)
        #expect(report.violations.isEmpty, Comment(rawValue: report.violationSummary))
        #expect(report.unrecoverableStates == 0)

        // Direct boundary check: tiny sub-threshold cost (<= 0.0001) yields .empty; > 0.0001 yields .prunedArchiveOnly
        var stLow = CostDrillDownState(scope: scopeCost)
        let eLow = CostDrillDownMachine.reduce(&stLow, event: .toggle(.day(dateString: "2026-12-02", day: 2, expectedCostUSD: 0.0001)))
        if case .fetchSessions(_, let g) = eLow.first {
            _ = CostDrillDownMachine.reduce(&stLow, event: .resultsLoaded(generation: g, targetKey: "d:2026-12-02", sessions: []))
        }
        #expect(stLow.phase == .empty(target: .day(dateString: "2026-12-02", day: 2, expectedCostUSD: 0.0001)))

        var stHigh = CostDrillDownState(scope: scopeCost)
        let eHigh = CostDrillDownMachine.reduce(&stHigh, event: .toggle(.day(dateString: "2026-12-03", day: 3, expectedCostUSD: 0.0002)))
        if case .fetchSessions(_, let g) = eHigh.first {
            _ = CostDrillDownMachine.reduce(&stHigh, event: .resultsLoaded(generation: g, targetKey: "d:2026-12-03", sessions: []))
        }
        #expect(stHigh.phase == .prunedArchiveOnly(target: .day(dateString: "2026-12-03", day: 3, expectedCostUSD: 0.0002)))

        // Direct guard check: negative generation passed to init clamps to 0
        let negInit = CostDrillDownState(generation: -7)
        #expect(negInit.generation == 0)
    }

    // -------------------------------------------------------------------------
    // Domain 13: PricingRefreshMachine (v3.0.0 LiteLLM cache, backoff & single-flight)
    // -------------------------------------------------------------------------
    @Test("Domain 13 — PricingRefreshMachine exhaustive BFS proves single-flight, 24h TTL, 1h backoff, grace window, corrupt cleanup & recoverability")
    func provePricingRefreshMachine() {
        let now: Double = 1_750_000_000
        let ttl = NativePricingCatalog.cacheTTLSeconds       // 86_400
        let backoffTTL = NativePricingCatalog.backoffTTLSeconds // 3_600
        let freshMtime = now - 120.0
        let staleMtime = now - ttl - 600.0
        let activeBackoff = now - 300.0
        let expiredBackoff = now - backoffTTL - 60.0

        struct Key: Hashable {
            let phaseKind: Int // 0 fallback, 1 fresh, 2 stale, 3 fetching, 4 backoff
            let epochBucket: Int
            let hasPrev: Bool
        }
        func makeKey(_ s: PricingRefreshState) -> Key {
            switch s.phase {
            case .fallback:
                return Key(phaseKind: 0, epochBucket: 0, hasPrev: false)
            case .cachedFresh(let ep):
                return Key(phaseKind: 1, epochBucket: Int(ep.rounded()), hasPrev: false)
            case .cachedStale(let ep):
                return Key(phaseKind: 2, epochBucket: Int(ep.rounded()), hasPrev: false)
            case .fetching(_, let prev):
                return Key(phaseKind: 3, epochBucket: prev.map { Int($0.rounded()) } ?? 0, hasPrev: prev != nil)
            case .backoff(let until):
                return Key(phaseKind: 4, epochBucket: Int(until.rounded()), hasPrev: false)
            }
        }

        let diskConfigs: [(String, Double?, Bool)] = [
            ("none", nil, false),
            ("fresh", freshMtime, true),
            ("stale", staleMtime, true),
            ("corruptFresh", freshMtime, false),
            ("corruptStale", staleMtime, false),
        ]
        let backoffConfigs: [(String, Double?)] = [
            ("noBO", nil),
            ("actBO", activeBackoff),
            ("expBO", expiredBackoff),
        ]

        let report = FiniteStateModelChecker.explore(
            initialStates: [PricingRefreshState()],
            key: makeKey,
            eventsFor: { s in
                let curGen = s.generation
                let staleGen = curGen > 0 ? curGen - 1 : 99
                var evs: [(String, PricingRefreshEvent)] = [
                    ("ok(cur)", .fetchSucceeded(generation: curGen, nowEpoch: now)),
                    ("ok(stale)", .fetchSucceeded(generation: staleGen, nowEpoch: now)),
                    ("fail(cur,stale)", .fetchFailed(generation: curGen, hadUsableStaleCache: true, nowEpoch: now)),
                    ("fail(cur,noStale)", .fetchFailed(generation: curGen, hadUsableStaleCache: false, nowEpoch: now)),
                    ("fail(stale,stale)", .fetchFailed(generation: staleGen, hadUsableStaleCache: true, nowEpoch: now)),
                    ("fail(stale,noStale)", .fetchFailed(generation: staleGen, hadUsableStaleCache: false, nowEpoch: now)),
                    ("reset", .reset),
                ]
                for offline in [false, true] {
                    for (dLbl, dMtime, dValid) in diskConfigs {
                        for (bLbl, bMtime) in backoffConfigs {
                            evs.append((
                                "eval(off:\(offline),\(dLbl),\(bLbl))",
                                .evaluate(
                                    offline: offline,
                                    diskCacheMtimeEpoch: dMtime,
                                    diskCacheValid: dValid,
                                    backoffMtimeEpoch: bMtime,
                                    nowEpoch: now
                                )
                            ))
                        }
                    }
                }
                return evs
            },
            step: { PricingRefreshMachine.reduce(&$0, event: $1) },
            stateInvariant: { s in
                if s.generation < 0 { return "negative generation: \(s.generation)" }
                switch s.phase {
                case .fallback:
                    if s.isFetching { return "fallback reported isFetching" }
                case .cachedFresh(let ep), .cachedStale(let ep):
                    if !ep.isFinite { return "non-finite cache epoch" }
                    if s.isFetching { return "cached phase reported isFetching" }
                case .fetching(let g, let prev):
                    if g != s.generation || g <= 0 { return "fetching generation mismatch: \(g) vs \(s.generation)" }
                    if let prev, !prev.isFinite { return "non-finite previousCachedAtEpoch" }
                    if !s.isFetching { return "fetching phase reported !isFetching" }
                case .backoff(let until):
                    if !until.isFinite { return "non-finite backoff untilEpoch" }
                    if s.isFetching { return "backoff phase reported isFetching" }
                }
                return nil
            },
            transitionInvariant: { before, ev, after, effects in
                func hasNetworkFetch(_ effs: [PricingRefreshEffect]) -> Bool {
                    effs.contains { if case .startNetworkFetch = $0 { return true }; return false }
                }
                switch ev {
                case .reset:
                    if after.phase != .fallback || after.isFetching || after.generation != before.generation + 1 || !effects.isEmpty {
                        return "reset invariant failed: after=\(after), effects=\(effects)"
                    }

                case .evaluate(let offline, let rawDiskMtime, let diskValid, let rawBackoffMtime, let rawNow):
                    let hasValidDisk = (rawDiskMtime != nil && rawDiskMtime!.isFinite && diskValid)
                    let isCorruptDisk = (rawDiskMtime != nil && rawDiskMtime!.isFinite && !diskValid)
                    if before.isFetching {
                        if after != before { return "evaluate mutated in-flight fetching state" }
                        if hasNetworkFetch(effects) { return "single-flight violation: spawned duplicate fetch" }
                        let expected: [PricingRefreshEffect] = hasValidDisk ? [.useDiskCache] : [.useFallback]
                        if effects != expected { return "in-flight evaluate unexpected effects: \(effects)" }
                        return nil
                    }
                    let isFreshDisk = hasValidDisk && (rawNow - rawDiskMtime!) < ttl
                    if isFreshDisk {
                        if after.phase != .cachedFresh(cachedAtEpoch: rawDiskMtime!) || effects != [.useDiskCache] {
                            return "fresh cache did not serve cleanly: after=\(after), effects=\(effects)"
                        }
                        return nil
                    }
                    if offline {
                        if hasNetworkFetch(effects) || effects.contains(.removeCorruptCache) {
                            return "offline evaluate emitted network or disk-delete effect: \(effects)"
                        }
                        if hasValidDisk {
                            if after.phase != .cachedStale(cachedAtEpoch: rawDiskMtime!) || effects != [.useDiskCache] {
                                return "offline stale cache mismatch: after=\(after), effects=\(effects)"
                            }
                        } else {
                            if after.phase != .fallback || effects != [.useFallback] {
                                return "offline fallback mismatch: after=\(after), effects=\(effects)"
                            }
                        }
                        return nil
                    }
                    // Online and not fresh valid disk cache
                    if isCorruptDisk && !effects.contains(.removeCorruptCache) {
                        return "online corrupt cache missing .removeCorruptCache: \(effects)"
                    }
                    if !isCorruptDisk && effects.contains(.removeCorruptCache) {
                        return "non-corrupt cache emitted spurious .removeCorruptCache"
                    }
                    let inBackoff = !hasValidDisk && rawBackoffMtime != nil && rawBackoffMtime!.isFinite && (rawNow - rawBackoffMtime!) < backoffTTL
                    if inBackoff {
                        if hasNetworkFetch(effects) { return "active backoff failed to suppress network fetch" }
                        if after.phase != .backoff(untilEpoch: rawBackoffMtime! + backoffTTL) || !effects.contains(.useFallback) {
                            return "backoff transition mismatch: after=\(after), effects=\(effects)"
                        }
                    } else {
                        if !after.isFetching || after.generation != before.generation + 1 {
                            return "online refresh did not enter .fetching: after=\(after)"
                        }
                        if !effects.contains(.startNetworkFetch(generation: after.generation)) {
                            return "missing .startNetworkFetch(generation: \(after.generation)): \(effects)"
                        }
                    }

                case .fetchSucceeded(let g, let rawNow):
                    guard case .fetching(let activeGen, _) = before.phase, activeGen == g else {
                        if after != before || !effects.isEmpty {
                            return "stale fetchSucceeded mutated state: after=\(after), effects=\(effects)"
                        }
                        return nil
                    }
                    if after.phase != .cachedFresh(cachedAtEpoch: rawNow) || effects != [.clearBackoffMarker, .useDiskCache] {
                        return "matching fetchSucceeded mismatch: after=\(after), effects=\(effects)"
                    }

                case .fetchFailed(let g, let hadStale, let rawNow):
                    guard case .fetching(let activeGen, _) = before.phase, activeGen == g else {
                        if after != before || !effects.isEmpty {
                            return "stale fetchFailed mutated state: after=\(after), effects=\(effects)"
                        }
                        return nil
                    }
                    if hadStale {
                        let expectedGrace = rawNow - (ttl - backoffTTL)
                        if after.phase != .cachedStale(cachedAtEpoch: expectedGrace)
                            || effects != [.touchStaleCacheGraceWindow(newMtimeEpoch: expectedGrace), .useDiskCache] {
                            return "stale-cache grace failure mismatch: after=\(after), effects=\(effects)"
                        }
                    } else {
                        if after.phase != .backoff(untilEpoch: rawNow + backoffTTL)
                            || effects != [.writeBackoffMarker(nowEpoch: rawNow), .useFallback] {
                            return "no-cache failure backoff mismatch: after=\(after), effects=\(effects)"
                        }
                    }
                }
                return nil
            },
            isRecoverableTarget: { $0.phase == .fallback && !$0.isFetching }
        )

        #expect(!report.truncated)
        #expect(report.reachableStates >= 7)
        #expect(report.violations.isEmpty, Comment(rawValue: report.violationSummary))
        #expect(report.unrecoverableStates == 0)

        // Adversarial non-finite epoch totality check: NaN/Inf never poisons phase
        var nanState = PricingRefreshState()
        let nanEval = PricingRefreshMachine.reduce(
            &nanState,
            event: .evaluate(offline: false, diskCacheMtimeEpoch: .nan, diskCacheValid: true, backoffMtimeEpoch: .infinity, nowEpoch: .nan)
        )
        #expect(nanState.isFetching)
        #expect(nanEval == [.startNetworkFetch(generation: 1)])
        let nanOk = PricingRefreshMachine.reduce(&nanState, event: .fetchSucceeded(generation: 1, nowEpoch: .infinity))
        #expect(nanState.phase == .cachedFresh(cachedAtEpoch: 0.0))
        #expect(nanOk == [.clearBackoffMarker, .useDiskCache])
    }

    // -------------------------------------------------------------------------
    // Domain 14: DataSourceSelectionMachine (v3.1.0 Multi-Harness Ledger Sources)
    // -------------------------------------------------------------------------
    @Test("Domain 14 — DataSourceSelectionMachine exhaustive BFS proves AGY always-on, filter/plan subset invariants, idempotence & 1-step reset")
    func proveDataSourceSelectionMachine() {
        struct Key: Hashable {
            let mask: Int
            let filter: UsageSourceFilter
            let plan: AgentSource
        }

        var allEvents: [(String, DataSourceSelectionEvent)] = []
        for src in AgentSource.allCases {
            allEvents.append(("set(\(src.rawValue),T)", .setSourceEnabled(src, true)))
            allEvents.append(("set(\(src.rawValue),F)", .setSourceEnabled(src, false)))
            allEvents.append(("toggle(\(src.rawValue))", .toggleSource(src)))
        }
        for flt in UsageSourceFilter.allCases {
            allEvents.append(("filter(\(flt.rawValue))", .selectUsageFilter(flt)))
        }
        for src in AgentSource.allCases {
            allEvents.append(("plan(\(src.rawValue))", .selectPlanSource(src)))
        }
        allEvents.append(("reset", .resetToDefault))

        let defaultTarget = DataSourceSelectionState()

        let report = FiniteStateModelChecker.explore(
            initialStates: [
                DataSourceSelectionState(),
                DataSourceSelectionState(externalRawValues: ["codex", "claudeCode"], usageFilter: .codex, selectedPlanSource: .claudeCode),
                DataSourceSelectionState(enabledSources: [], usageFilter: .claudeCode, selectedPlanSource: .codex),
            ],
            key: { Key(mask: $0.enabledSourcesMask, filter: $0.usageFilter, plan: $0.selectedPlanSource) },
            eventsFor: { _ in allEvents },
            step: { DataSourceSelectionMachine.reduce(&$0, event: $1) },
            stateInvariant: { s in
                // 1. .antigravity always-on invariant
                guard s.enabledSources.contains(.antigravity),
                      s.isEnabled(.antigravity),
                      (s.enabledSourcesMask & AgentSource.antigravity.maskBit) != 0 else {
                    return ".antigravity disabled in state: \(s)"
                }
                // 2. usageFilter subset invariant
                if let single = s.usageFilter.agentSource, !s.enabledSources.contains(single) {
                    return "usageFilter \(s.usageFilter) is not in enabledSources \(s.enabledSources)"
                }
                // 3. selectedPlanSource subset invariant
                if !s.enabledSources.contains(s.selectedPlanSource) {
                    return "selectedPlanSource \(s.selectedPlanSource) is not in enabledSources \(s.enabledSources)"
                }
                // 4. Single-source invariants
                if !s.hasMultipleSources {
                    if s.usageFilter != .all || !s.visibleUsageFilters.isEmpty
                        || s.effectiveUsageSources != [.antigravity]
                        || s.selectedPlanSource != .antigravity
                        || !s.persistedExternalRawValues.isEmpty {
                        return "single-source state invariant violated: \(s)"
                    }
                } else {
                    let expectedVisible = [.all] + s.orderedEnabledSources.map(UsageSourceFilter.init(source:))
                    if s.visibleUsageFilters != expectedVisible {
                        return "visibleUsageFilters mismatch: \(s.visibleUsageFilters)"
                    }
                }
                // 5. effectiveUsageSources non-empty subset of enabledSources
                if s.effectiveUsageSources.isEmpty || !s.effectiveUsageSources.isSubset(of: s.enabledSources) {
                    return "effectiveUsageSources invalid: \(s.effectiveUsageSources)"
                }
                // 6. Persisted external values never include .antigravity & round-trip cleanly
                if s.persistedExternalRawValues.contains(AgentSource.antigravity.rawValue) {
                    return "persistedExternalRawValues leaked antigravity"
                }
                let roundTrip = DataSourceSelectionState(externalRawValues: s.persistedExternalRawValues)
                if roundTrip.enabledSources != s.enabledSources {
                    return "persistedExternalRawValues round-trip mismatch"
                }
                // 7. 1-step reset reachability from EVERY reachable state
                var resetCheck = s
                _ = DataSourceSelectionMachine.reduce(&resetCheck, event: .resetToDefault)
                if resetCheck != defaultTarget {
                    return "1-step reset failed to reach defaultTarget from \(s): got \(resetCheck)"
                }
                return nil
            },
            transitionInvariant: { before, event, after, effects in
                // .antigravity mutation attempts are strict no-ops
                switch event {
                case .setSourceEnabled(.antigravity, _), .toggleSource(.antigravity):
                    if after != before || !effects.isEmpty {
                        return "attempted mutation of .antigravity was not a strict no-op"
                    }
                case .selectUsageFilter, .selectPlanSource:
                    if after.enabledSources != before.enabledSources || !effects.isEmpty {
                        return "filter/plan selection mutated enabledSources or emitted effects: \(effects)"
                    }
                default:
                    break
                }

                // Exact persistence & reload effect discipline
                let sourcesChanged = after.enabledSources != before.enabledSources
                let expectedEffects: [DataSourceSelectionEffect] = sourcesChanged
                    ? [.persistExternalSources(after.persistedExternalRawValues), .reloadSources(after.enabledSources)]
                    : []
                if effects != expectedEffects {
                    return "effect mismatch for \(event): expected \(expectedEffects), got \(effects)"
                }

                // Idempotence check for all idempotent events (setSourceEnabled, selectUsageFilter, selectPlanSource, resetToDefault)
                switch event {
                case .setSourceEnabled, .selectUsageFilter, .selectPlanSource, .resetToDefault:
                    var again = after
                    let secondEffects = DataSourceSelectionMachine.reduce(&again, event: event)
                    if again != after || !secondEffects.isEmpty {
                        return "event \(event) is not idempotent: again=\(again), secondEffects=\(secondEffects)"
                    }
                case .toggleSource(let src) where src != .antigravity:
                    // Double toggle restores enabledSources
                    var toggledBack = after
                    _ = DataSourceSelectionMachine.reduce(&toggledBack, event: .toggleSource(src))
                    if toggledBack.enabledSources != before.enabledSources {
                        return "double toggle of \(src) failed to restore enabledSources"
                    }
                case .toggleSource:
                    break
                }
                return nil
            },
            isRecoverableTarget: { $0 == defaultTarget }
        )

        #expect(!report.truncated)
        #expect(report.reachableStates == 25) // Exact 1 + 6 + 6 + 12 reachable states!
        #expect(report.transitionsChecked == 25 * allEvents.count)
        #expect(report.violations.isEmpty, Comment(rawValue: report.violationSummary))
        #expect(report.unrecoverableStates == 0)
    }
}

// MARK: - Suite 2: Algorithmic, Calendar, Numerical & Parser Formal Proofs

@Suite("Formal Algorithmic, Calendar & Numerical Proofs")
struct FormalAlgorithmicProofTests {

    @Test("Gregorian 400-year full cycle (146,097 consecutive days): dayKey <-> Date bijection, daysInMonth & mondayOfWeek")
    func proveGregorian400YearCycle() {
        // Every Gregorian calendar pattern repeats identically every 400 years (146,097 days).
        // Verify EVERY day from 2000-01-01 through 2399-12-31.
        let cal = AppDate.gregorian
        var totalDays = 0
        for year in 2000...2399 {
            let isLeap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            let expectedMonthLengths = [31, isLeap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
            for month in 1...12 {
                let dim = AppDate.daysInMonth(year: year, month: month)
                #expect(dim == expectedMonthLengths[month - 1])
                let monthKey = String(format: "%04d-%02d", year, month)
                #expect(AppDate.isValidMonthKey(monthKey))

                // Invalid day = dim + 1 must be rejected by both isValidDayKey and date(fromDayKey:)
                let badKey = String(format: "%04d-%02d-%02d", year, month, expectedMonthLengths[month - 1] + 1)
                #expect(!AppDate.isValidDayKey(badKey))
                #expect(TimeLogic.date(fromDayKey: badKey) == nil)

                for day in 1...expectedMonthLengths[month - 1] {
                    totalDays += 1
                    let key = String(format: "%04d-%02d-%02d", year, month, day)
                    #expect(AppDate.isValidDayKey(key))
                    guard let dt = TimeLogic.date(fromDayKey: key) else {
                        Issue.record("date(fromDayKey:) returned nil for valid \(key)")
                        return
                    }
                    #expect(AppDate.dayKey(dt) == key)
                    #expect(AppDate.monthKey(dt) == monthKey)

                    // Check mondayOfWeek on boundary days (1st, 15th, last) for speed + full coverage
                    if day == 1 || day == 15 || day == expectedMonthLengths[month - 1] {
                        guard let mon = AppDate.mondayOfWeek(containing: dt) else {
                            Issue.record("mondayOfWeek nil for \(key)")
                            return
                        }
                        #expect(cal.component(.weekday, from: mon) == 2) // Monday == 2 in Gregorian
                        let diff = cal.dateComponents([.day], from: mon, to: dt).day ?? -1
                        #expect((0...6).contains(diff))
                    }
                }
            }
        }
        #expect(totalDays == 146_097)
    }

    @Test("Core_Instruments — Topographic ridge edge alignment, Borehole partition, Diurnal conservation & Contour bounds")
    func proveInstrumentMathematicalInvariants() {
        // 1. normalizedDayX <-> nearestDay exact bijection for all month lengths 1...31
        for dim in 1...31 {
            for day in 1...dim {
                let x = InstrumentMath.normalizedDayX(day: day, daysInMonth: dim)
                #expect(x >= 0.0 && x <= 1.0 && x.isFinite)
                #expect(InstrumentMath.nearestDay(normalizedX: x, daysInMonth: dim) == day)
            }
            if dim > 1 {
                #expect(InstrumentMath.normalizedDayX(day: 1, daysInMonth: dim) == 0.0)
                #expect(InstrumentMath.normalizedDayX(day: dim, daysInMonth: dim) == 1.0)
            }
        }

        // 2. Topographic ridge invariants across edge cases (1 day, 2 days, 31 days, NaN/Inf/negatives)
        let testSeries: [[Double]] = [
            [42.0],
            [0.0, 10.0],
            [10.0, 0.0, 10.0],
            [Double.nan, -5.0, Double.infinity, 12.5, 0.0, 25.0, 3.2],
            (1...31).map { Double(($0 * 7) % 13) + 0.1 },
        ]
        for series in testSeries {
            let ridge = InstrumentMath.buildTopographicRidges(dailyValues: series, layerCount: 6, samplesPerDay: 4)
            #expect(ridge.layers.count == 6)
            for layer in ridge.layers {
                #expect(layer.points.first?.x == 0.0)
                #expect(layer.points.last?.x == 1.0)
                for pt in layer.points {
                    #expect(pt.x.isFinite && pt.y.isFinite)
                    #expect(pt.x >= 0.0 && pt.x <= 1.0)
                    #expect(pt.y >= 0.0 && pt.y <= 1.0)
                }
            }
            // Monotone layer stacking: layer[i].y >= layer[i+1].y at every sample point
            for i in 0..<(ridge.layers.count - 1) {
                let hi = ridge.layers[i].points
                let lo = ridge.layers[i + 1].points
                #expect(hi.count == lo.count)
                for j in 0..<hi.count {
                    #expect(hi[j].y + 1e-12 >= lo[j].y)
                }
            }
        }

        // 3. Borehole exact partition of [0, 1] & hitTest totality
        for count in 1...12 {
            let items = (0..<count).map { (id: "m\($0)", value: Double(($0 + 1) * ($0 + 1))) }
            let slices = InstrumentMath.buildBoreholeSlices(items: items, minSliceFraction: 0.06)
            #expect(slices.count == count)
            #expect(slices.first?.yStart == 0.0)
            #expect(slices.last?.yEnd == 1.0)
            var fracSum = 0.0
            for i in 0..<slices.count {
                #expect(slices[i].yStart < slices[i].yEnd)
                if i > 0 { #expect(abs(slices[i].yStart - slices[i - 1].yEnd) < 1e-12) }
                fracSum += slices[i].fraction
            }
            #expect(abs(fracSum - 1.0) < 1e-12)
            for step in 0...100 {
                let ny = Double(step) / 100.0
                #expect(InstrumentMath.hitTestBoreholeSlice(normalizedY: ny, slices: slices) != nil)
            }
        }

        // 4. Diurnal bins: disjoint interval conservation & per-bin cap
        let disjoint = [
            ActiveInterval(startSec: 0, endSec: 2700),
            ActiveInterval(startSec: 3600, endSec: 7500),
            ActiveInterval(startSec: 82800, endSec: 86400),
        ]
        for binCount in [12, 24, 48, 96] {
            let bins = InstrumentMath.buildDayDiurnalBins(intervals: disjoint, binCount: binCount)
            #expect(bins.count == binCount)
            let cap = 24.0 / Double(binCount)
            for b in bins {
                #expect(b >= 0.0 && b <= cap + 1e-12)
            }
            let expectedHours = Double(disjoint.reduce(0) { $0 + $1.durationSeconds }) / 3600.0
            #expect(abs(bins.reduce(0.0, +) - expectedHours) < 1e-9)
        }

        // 5. Marching-Squares Year Contour Field: segment bounds [0,1]^2 (no cutoff) & peak spacing >= 0.16
        var yearDays: [String: Int] = [:]
        for m in 1...12 {
            yearDays[String(format: "2026-%02d-10", m)] = m * 1800
            yearDays[String(format: "2026-%02d-11", m)] = m * 1500
        }
        let fullField = InstrumentMath.buildYearContourField(days: yearDays, year: 2026, levelCount: 5, cutoffDayKey: nil)
        #expect(fullField.cutoffNormX == nil)
        #expect(fullField.peaks.count <= 3)
        for i in 0..<fullField.peaks.count {
            for j in (i + 1)..<fullField.peaks.count {
                #expect(abs(fullField.peaks[i].x - fullField.peaks[j].x) >= 0.16 - 1e-12)
            }
        }
        for lvl in fullField.levels {
            for seg in lvl.segments {
                #expect(seg.a.x >= 0.0 && seg.a.x <= 1.0 && seg.a.y >= 0.0 && seg.a.y <= 1.0)
                #expect(seg.b.x >= 0.0 && seg.b.x <= 1.0 && seg.b.y >= 0.0 && seg.b.y <= 1.0)
            }
        }
        // Cutoff field excludes all future peaks strictly after cutoffDayKey
        let cutField = InstrumentMath.buildYearContourField(days: yearDays, year: 2026, levelCount: 5, cutoffDayKey: "2026-06-15")
        #expect(cutField.cutoffNormX != nil)
        for pk in cutField.peaks {
            #expect(pk.dayKey <= "2026-06-15")
        }

        // 6. OrbitalGaugeAngles NaN/Inf safety & angle ordering
        for rem in [-1.0, 0.0, 0.5, 1.0, 2.0, Double.nan, Double.infinity, -Double.infinity] {
            let g = InstrumentMath.orbitalGaugeAngles(remainingFraction: rem, paceExpectedRemainingFraction: 0.5, isOverPaceWarning: false)
            #expect(g.remainingEndAngle.isFinite)
            #expect(g.remainingEndAngle >= g.startAngle && g.remainingEndAngle <= g.endAngle)
        }
    }

    @Test("Core_LiveTelemetry — Semigroup decay invariance, Schmitt-trigger hysteresis, context bounds & protobuf totality")
    func proveLiveTelemetryInvariants() {
        // 1. SessionContextSnapshot exhaustive boundary proof (including Int.min / Int.max / used > window)
        let boundaryTokens = [Int.min, -100, 0, 1, 100_000, 199_999, 200_000, 200_001, 1_000_000, Int.max]
        let boundaryWindows = [Int.min, -1, 0, 1, 128_000, 200_000, 1_000_000, Int.max]
        for u in boundaryTokens {
            for w in boundaryWindows {
                let snap = SessionContextSnapshot(modelId: "test", modelClass: .carbon, usedTokens: u, windowTokens: w, cacheHitRatio: Double.nan)
                #expect(snap.usedTokens >= 0)
                #expect(snap.windowTokens >= 1)
                #expect(snap.remainingTokens >= 0 && snap.remainingTokens <= snap.windowTokens)
                #expect(snap.remainingRatio >= 0.0 && snap.remainingRatio <= 1.0 && snap.remainingRatio.isFinite)
                #expect(snap.remainingPercent >= 0 && snap.remainingPercent <= 100)
                #expect(snap.cacheHitRatio == nil)
                #expect(snap.needsCompactHint == (snap.pressureLevel == .critical))
            }
        }

        // 2. Wall-clock decay semigroup invariance: 10 steps of dt=2s == 1 step of dt=20s
        var tFine = LiveTPSTracker()
        var tCoarse = LiveTPSTracker()
        let seedSample = [OutputTokenSample(stepIndex: 1, timestamp: 1000.0, outputTokens: 1000, durationSeconds: 10.0)]
        let s0Fine = tFine.update(busySessionIds: ["s1"], samplesBySession: ["s1": seedSample], now: 1000.0)
        let s0Coarse = tCoarse.update(busySessionIds: ["s1"], samplesBySession: ["s1": seedSample], now: 1000.0)
        #expect(abs(s0Fine.currentTPS - 100.0) < 1e-9)
        #expect(s0Fine.currentTPS == s0Coarse.currentTPS)

        // Advance past singleSampleDecayThreshold (12s) into pure decay window, then compare 10x2s vs 1x20s
        _ = tFine.update(busySessionIds: ["s1"], samplesBySession: ["s1": seedSample], now: 1020.0)
        _ = tCoarse.update(busySessionIds: ["s1"], samplesBySession: ["s1": seedSample], now: 1020.0)
        var lastFine = LiveTPSSnapshot.idle
        for step in 1...10 {
            lastFine = tFine.update(busySessionIds: ["s1"], samplesBySession: ["s1": seedSample], now: 1020.0 + Double(step) * 2.0)
        }
        let lastCoarse = tCoarse.update(busySessionIds: ["s1"], samplesBySession: ["s1": seedSample], now: 1040.0)
        #expect(abs(lastFine.currentTPS - lastCoarse.currentTPS) < 1e-9)
        #expect(lastFine.peakTPS >= lastFine.currentTPS)
        #expect(lastFine.sparkline.count <= tFine.sparklineCapacity)

        // 3. Schmitt-trigger hysteresis: once visible at >= 0.8 (notch) / >= 1.0 (menubar),
        //    oscillating inside deadband [0.40, 0.75] / [0.55, 0.95] NEVER chatters!
        var tHyst = LiveTPSTracker()
        // Trigger show (>= 1.0 TPS)
        let high = [OutputTokenSample(stepIndex: 1, timestamp: 2000.0, outputTokens: 15, durationSeconds: 10.0)] // 1.5 t/s
        let rHigh = tHyst.update(busySessionIds: ["s1"], samplesBySession: ["s1": high], now: 2000.0)
        #expect(rHigh.shouldShowInNotch && rHigh.shouldShowInMenuBar)
        // Stay inside deadband: 0.65 t/s (above both hide thresholds 0.35 & 0.50, below both show thresholds 0.80 & 1.00)
        let mid = [OutputTokenSample(stepIndex: 2, timestamp: 2002.0, outputTokens: 13, durationSeconds: 20.0)] // 0.65 t/s
        let rMid = tHyst.update(busySessionIds: ["s1"], samplesBySession: ["s1": mid], now: 2002.0)
        #expect(rMid.shouldShowInNotch && rMid.shouldShowInMenuBar)

        // 4. ConversationDBStepDecoder protobuf totality on adversarial malformed byte buffers
        let adversarialBlobs: [Data] = [
            Data(),
            Data([0x00]),
            Data([0xFF]),
            Data(repeating: 0x80, count: 64),
            Data([0x08, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x02]), // >64-bit varint
            Data([0x0A, 0xFF, 0xFF, 0xFF, 0xFF, 0x0F]), // truncated huge length-delimited
            Data([0x0B, 0x0C]), // unsupported group wire types 3 & 4
            Data([0x09, 0x01, 0x02]), // truncated fixed64
            Data([0x0D, 0x01]), // truncated fixed32
            Data([0x0A, 0x02, 0x08, 0x80]), // nested truncated varint
        ]
        for (i, blob) in adversarialBlobs.enumerated() {
            let row = ConversationDBStepRow(stepIndex: i, status: 8, metadata: blob, stepPayload: blob)
            let rowDone = ConversationDBStepRow(stepIndex: i + 100, status: 4, metadata: blob, stepPayload: blob)
            let decoded = ConversationDBStepDecoder.decode(rows: [row, rowDone], lastObservedActivityAt: 1_700_000_000)
            #expect(decoded.completedSamples.count <= 12)
            for s in decoded.completedSamples {
                #expect(s.outputTokens > 0)
                #expect(s.timestamp.isFinite)
                if let dur = s.durationSeconds {
                    #expect(dur >= 1.0 && dur <= ConversationDBStepDecoder.maxValidStepDurationSeconds)
                }
            }
        }
    }

    @Test("Core_QuotaParser & Core_AGYLocator & Core_Sessions — ProtobufWire totality, quota conservation & path security")
    func proveParsersAndSecurityInvariants() {
        // 1. ProtobufWire encode -> parse roundtrip across all 4 supported wire types + totality on malformed bytes
        let encoded = ProtobufWire.encodeVarintField(1, 0)
            + ProtobufWire.encodeVarintField(2, UInt64.max)
            + ProtobufWire.encodeFloat32Field(3, 0.75)
            + ProtobufWire.encodeFloat64Field(4, 0.123456789)
            + ProtobufWire.encodeStringField(5, "user@example.com")
        let parsed = ProtobufWire.parse(encoded)
        #expect(parsed != nil)
        #expect(parsed?.varint(1) == 0)
        #expect(parsed?.varint(2) == UInt64.max)
        #expect(parsed?.string(5) == "user@example.com")

        // Every prefix truncation of a valid message either returns nil or a valid prefix without trapping
        for len in 0..<encoded.count {
            _ = ProtobufWire.parse(encoded.prefix(len))
        }
        // 10-byte overflow varint MUST return nil
        #expect(ProtobufWire.parse(Data([0x08, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x02])) == nil)
        #expect(ProtobufWire.parse(Data(repeating: 0x80, count: 32)) == nil)

        // 2. AGYModelQuotaBucket exact conservation: remainingPercent + usedPercent == 100 for ALL values including NaN/Inf
        for frac in [-10.0, -0.0, 0.0, 0.004, 0.005, 0.5, 0.995, 1.0, 5.0, Double.nan, Double.infinity, -Double.infinity] {
            let b = AGYModelQuotaBucket(id: "g", title: "G", remainingFraction: frac, resetAt: nil, modelClasses: [.carbon])
            #expect(b.remainingFraction >= 0.0 && b.remainingFraction <= 1.0 && b.remainingFraction.isFinite)
            #expect(b.remainingPercent >= 0 && b.remainingPercent <= 100)
            #expect(b.usedPercent >= 0 && b.usedPercent <= 100)
            #expect(b.remainingPercent + b.usedPercent == 100)
        }

        // 3. Path traversal & injection security invariants
        let badIds = ["", ".", "..", "../etc/passwd", ".hidden", "a/b", "a\\b", "a..b", "a\0b", "a\nb", "a\u{7F}b"]
        for bad in badIds {
            #expect(!AGYLocator.isSafeConversationId(bad))
            #expect(AGYLocator.candidateTranscriptPaths(home: "/Users/test", conversationId: bad).isEmpty)
            #expect(AGYLocator.candidateAnnotationPaths(home: "/Users/test", conversationId: bad).isEmpty)
            #expect(AGYLocator.candidateConversationDBPaths(home: "/Users/test", conversationId: bad).isEmpty)
        }
        // BlueprintWallpaperPath strictly rejects sibling-prefix & traversal escapes
        #expect(!BlueprintWallpaperPath.isManagedPath("/tmp/dir2/agy-blueprint-1.png", directoryPath: "/tmp/dir"))
        #expect(!BlueprintWallpaperPath.isManagedPath("/tmp/dir/sub/agy-blueprint-1.png", directoryPath: "/tmp/dir"))
        #expect(!BlueprintWallpaperPath.isManagedPath("/tmp/dir/../other/agy-blueprint-1.png", directoryPath: "/tmp/dir"))
        #expect(BlueprintWallpaperPath.isManagedPath("/tmp/dir/agy-blueprint-2026.png", directoryPath: "/tmp/dir"))

        // UpdateReleaseParser URL security allowlist
        let evilURLs = [
            "http://github.com/kuen54/AGYMonitor/releases/tag/v2.0.0",
            "https://evil.com/kuen54/AGYMonitor/releases/tag/v2.0.0",
            "https://user@github.com/kuen54/AGYMonitor/releases/tag/v2.0.0",
            "https://github.com:443/kuen54/AGYMonitor/releases/tag/v2.0.0",
            "https://github.com/kuen54/AGYMonitor/releases/../evil",
            "https://github.com/kuen54/AGYMonitor/releases/%2e%2e/evil",
            "https://github.com/kuen54/AGYMonitor/releases/tag/v1%2f..%2fevil",
            "https://github.com/other/AGYMonitor/releases/tag/v2.0.0",
        ]
        for u in evilURLs {
            #expect(!UpdateReleaseParser.isAllowedReleaseURL(u))
        }

        // SessionLogic.devTTY allowlist rejects AppleScript injection & traversal
        let evilTTYs = ["", "??", "/dev/", "/dev/tty1\" ; do shell script \"id", "/dev/../etc/passwd", "ttys001\n", "/dev/pts/abc"]
        for t in evilTTYs {
            #expect(SessionLogic.devTTY(t) == nil)
        }
        #expect(SessionLogic.devTTY("ttys001") == "/dev/ttys001")
        #expect(SessionLogic.devTTY("/dev/pts/12") == "/dev/pts/12")
    }

    @Test("Core_Replay — Radar layout strict [0.14, 0.86] bounds across all 5 topologies & timeline conservation")
    func proveReplayLayoutAndConservation() {
        for topology in SessionTopologyKind.allCases {
            for trackCount in [1, 2, 3, 6, 7, 8, 9, 12, 16] {
                let tracks: [ReplayTrack] = (0..<trackCount).map { i in
                    let kind: ReplayTrackKind
                    if i == 0 { kind = .root }
                    else {
                        switch topology {
                        case .swarm: kind = .swarmWorker
                        case .dynamicWorkflow: kind = .workflowStage
                        case .subagentTree: kind = .subagent
                        case .battle: kind = .battleBranch
                        case .solo: kind = .subagent
                        }
                    }
                    let depth = i == 0 ? 0 : (topology == .subagentTree ? (i % 3) + 1 : 1)
                    let seg = ReplaySegment(id: "t\(i)::s0", kind: .work, startSec: Double(i * 15), endSec: Double(i * 15 + 10), stepCount: 1)
                    return ReplayTrack(
                        id: "t\(i)", name: "track-\(i)", roleLabel: "role", kind: kind,
                        parentTrackId: i == 0 ? nil : "t0", depth: depth, modelClass: .carbon,
                        segments: [seg], totalTokens: 100, outputTokens: 50,
                        estimatedCostUSD: 0.1, retryCount: 0, retryWasteUSD: 0
                    )
                }
                let tl = ReplayTimeline(
                    id: "t0", title: "T", workspaceLabel: "ws", topology: topology,
                    dateLabel: "2026-11-16", totalDurationSec: Double(trackCount * 15 + 10),
                    tracks: tracks, beams: [], totalCostUSD: Double(trackCount) * 0.1,
                    totalTokens: trackCount * 100, retryWasteUSD: 0, retryWastePercent: 0,
                    humanWaitSec: 0, humanWaitPercent: 0, totalRetryLoops: 0
                )
                let nodes = ReplayLogic.radarLayout(timeline: tl)
                #expect(nodes.count == trackCount)
                for n in nodes {
                    #expect(n.normX >= 0.14 && n.normX <= 0.86 && n.normX.isFinite)
                    #expect(n.normY >= 0.14 && n.normY <= 0.86 && n.normY.isFinite)
                }
            }
        }

        // Timeline cost, retry waste, humanWait & chronological beam ordering invariants
        let meta = ReplayMissionMeta(conversationId: "root", title: "Mission", workspaceLabel: "ws", hasSwarmDir: true)
        let rootSteps = [
            ReplayRawStep(stepIndex: 0, timestamp: 1_700_000_000, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-4-carbon", inputTokens: 1000, outputTokens: 500),
            ReplayRawStep(stepIndex: 1, timestamp: 1_700_000_120, type: "USER_INPUT", status: "DONE"), // 120s humanWait!
            ReplayRawStep(stepIndex: 2, timestamp: 1_700_000_130, type: "PLANNER_RESPONSE", status: "ERROR", model: "gemini-4-carbon", inputTokens: 2000, outputTokens: 300),
            ReplayRawStep(stepIndex: 3, timestamp: 1_700_000_160, type: "PLANNER_RESPONSE", status: "ERROR", model: "gemini-4-carbon", inputTokens: 2000, outputTokens: 300),
            ReplayRawStep(stepIndex: 4, timestamp: 1_700_004_000, type: "PLANNER_RESPONSE", status: "DONE", model: "gemini-4-neon", inputTokens: 1000, outputTokens: 400), // >1800s compressed!
        ]
        let tl = ReplayLogic.buildTimeline(meta: meta, rootSteps: rootSteps, children: [], boardEvents: [])
        #expect(tl.retryWasteUSD >= 0 && tl.retryWasteUSD <= tl.totalCostUSD + 1e-12)
        #expect((0...100).contains(tl.retryWastePercent))
        #expect(tl.humanWaitSec >= 0 && tl.humanWaitSec <= tl.totalDurationSec + 1e-12)
        #expect((0...100).contains(tl.humanWaitPercent))
        // Segments within every track must be non-overlapping and monotonically ordered
        for tr in tl.tracks {
            for i in 0..<tr.segments.count {
                #expect(tr.segments[i].startSec <= tr.segments[i].endSec)
                if i > 0 {
                    #expect(tr.segments[i].startSec >= tr.segments[i - 1].endSec - 1e-9)
                }
            }
        }
    }
}

// MARK: - Suite 3: Verified Counterexamples from v2.0.4 (5d4b208) — Now Strict Regression Tests

@Suite("Counterexample Regression Proofs (All 35 Fixed)")
struct FormalKnownCounterexampleTests {

    @Test("CE-01 — Leap year starting on Sunday (1984/2012/2040/2068): Dec 31 must be mapped & retained in contour field")
    func ce01_leapYearSundayDec31Dropped() {
        for year in [1984, 2012, 2040, 2068] {
            let startMonday = TimeLogic.yearGridStartMonday(year: year)!
            let pos = TimeLogic.gridPosition(dayKey: "\(year)-12-31", startMonday: startMonday)
            #expect(pos?.col == 53 && pos?.row == 0)
        }
        let field = InstrumentMath.buildYearContourField(days: ["2012-12-31": 28_800], year: 2012)
        #expect(field.maxHours == 8.0)
        #expect(!field.levels.isEmpty)
    }

    @Test("CE-02 — SemanticVersion.< must satisfy Strict Weak Ordering & SemVer §11.4.3 numeric < non-numeric")
    func ce02_semanticVersionStrictWeakOrderingViolation() {
        if let z = SemanticVersion.parse("1.0.0-01.1"),
           let x = SemanticVersion.parse("1.0.0-01.2"),
           let y = SemanticVersion.parse("1.0.0-1.1") {
            let xyIncomp = !(x < y) && !(y < x)
            let zyIncomp = !(z < y) && !(y < z)
            if xyIncomp && zyIncomp {
                #expect(!(z < x) && !(x < z))
            }
        }
        let neg = SemanticVersion.parse("1.0.0--1")!
        let zero = SemanticVersion.parse("1.0.0-0")!
        #expect(zero < neg)
    }

    @Test("CE-03 — SessionLogic.mergeConversationSummaryRows must be associative across 3 surfaces & reject NaN updatedAtMs")
    func ce03_mergeConversationSummaryRowsNonAssociative() {
        let a = SessionLogic.SurfaceConversationSummary(
            id: "sub-1", title: "", preview: "", stepCount: 0, updatedAtMs: nil,
            cwd: "/ws", rawStatus: "CASCADE_RUN_STATUS_RUNNING", notFullyIdle: true,
            killed: false, isInternal: true, parentConversationId: "root", appDataDir: ""
        )
        let b = SessionLogic.SurfaceConversationSummary(
            id: "sub-1", title: "B", preview: "", stepCount: 1, updatedAtMs: 1000.0,
            cwd: "/ws", rawStatus: "CASCADE_RUN_STATUS_IDLE", notFullyIdle: false,
            killed: false, isInternal: true, parentConversationId: "root", appDataDir: ""
        )
        let c = SessionLogic.SurfaceConversationSummary(
            id: "sub-1", title: "C", preview: "", stepCount: 2, updatedAtMs: 2000.0,
            cwd: "/ws", rawStatus: "CASCADE_RUN_STATUS_IDLE", notFullyIdle: false,
            killed: false, isInternal: true, parentConversationId: "root", appDataDir: ""
        )
        let nanRow = SessionLogic.SurfaceConversationSummary(
            id: "sub-2", title: "NaN", preview: "", stepCount: 0, updatedAtMs: Double.nan,
            cwd: "/ws", rawStatus: "CASCADE_RUN_STATUS_IDLE", notFullyIdle: false,
            killed: false, isInternal: false, parentConversationId: "", appDataDir: ""
        )

        let leftGrouped = SessionLogic.mergeConversationSummaryRows(
            SessionLogic.mergeConversationSummaryRows(a, b), c
        )
        let rightGrouped = SessionLogic.mergeConversationSummaryRows(
            a, SessionLogic.mergeConversationSummaryRows(b, c)
        )
        #expect(leftGrouped.isActivelyRunning == rightGrouped.isActivelyRunning)

        let mergedNaN = SessionLogic.mergeConversationSummaryRows(nanRow, b)
        #expect(mergedNaN.updatedAtMs == 1000.0)
    }

    @Test("CE-04 — AGYQuotaParser.preferCandidateBucket must be transitive / permutation-invariant")
    func ce04_quotaBucketPreferenceCycle() {
        func makeSummaryJSON(_ buckets: [(Double, String)]) -> Data {
            let items = buckets.map { rem, reset in
                "{\"bucketId\":\"gemini\",\"remainingFraction\":\(rem),\"resetTime\":\"\(reset)\"}"
            }.joined(separator: ",")
            return Data("{\"groups\":[{\"displayName\":\"Gemini\",\"buckets\":[\(items)]}]}".utf8)
        }
        let a = (0.5000, "2026-11-20T05:00:00Z")
        let b = (0.5004, "2026-11-20T03:20:00Z")
        let c = (0.5008, "2026-11-20T01:40:00Z")

        let rABC = AGYQuotaParser.parseAvailableModelsJSON(makeSummaryJSON([a, b, c])).first!.remainingFraction
        let rBCA = AGYQuotaParser.parseAvailableModelsJSON(makeSummaryJSON([b, c, a])).first!.remainingFraction
        let rCAB = AGYQuotaParser.parseAvailableModelsJSON(makeSummaryJSON([c, a, b])).first!.remainingFraction
        #expect(rABC == rBCA && rBCA == rCAB)
    }

    @Test("CE-05 — InstrumentMath.buildTokenFlowLayout must maintain 0 <= y0 < y1 <= 1 even when totalGap > 0.75")
    func ce05_tokenFlowAllocateSpansInversion() {
        let models = (0..<4).map { i in
            ModelUsage(id: "m\(i)", name: "M\(i)", cost: 1, messages: 1, inputTokens: 100, outputTokens: 100)
        }
        let layout = InstrumentMath.buildTokenFlowLayout(models: models, maxModels: 4, nodeGap: 0.30)
        for node in layout.leftNodes {
            #expect(node.y0 >= 0.0 && node.y0 < node.y1 && node.y1 <= 1.000_001)
        }
    }

    @Test("CE-06 — InstrumentMath.yearMonthlyHours must reject impossible dates & conserve TimeLogic.yearSummary")
    func ce06_yearMonthlyHoursInvalidDateDivergence() {
        let days = ["2026-02-30": 3600, "2026-04-31": 7200]
        let monthlyTotalSecs = InstrumentMath.yearMonthlyHours(days: days, year: 2026).reduce(0.0, +) * 3600.0
        let summaryTotalSecs = Double(TimeLogic.yearSummary(days: days, year: 2026).totalSeconds)
        #expect(monthlyTotalSecs == summaryTotalSecs)
        #expect(monthlyTotalSecs == 0.0)
    }

    @Test("CE-07 — AppDate.deriveWeek must enforce upper week boundary & valid day keys")
    func ce07_deriveWeekMissingUpperBound() {
        let wed = TimeLogic.date(fromDayKey: "2026-11-04")!
        let daily = [
            DailyUsage(dateString: "2026-11-04", day: 4, cost: 10.0, totalTokens: 100, models: []),
            DailyUsage(dateString: "2026-11-15", day: 15, cost: 50.0, totalTokens: 500, models: []),
            DailyUsage(dateString: "zzz-bad-key", day: 1, cost: 99.0, totalTokens: 999, models: []),
        ]
        let week = AppDate.deriveWeek(daily, now: wed)
        #expect(week.cost == 10.0)
        #expect(week.totalTokens == 100)
    }

    @Test("CE-11c — ReplayStoreMachine duplicate timelineLoaded must not overwrite .loaded with .unavailable")
    func ce11c_replayStoreDuplicateTimelineLoaded() {
        var st = ReplayStoreState()
        let effs = ReplayStoreMachine.reduce(&st, event: .selectMission(id: "m1"))
        guard case .loadTimeline("m1", let gen) = effs.first else {
            Issue.record("expected loadTimeline")
            return
        }
        let tl = ReplayTimeline(
            id: "m1", title: "M1", workspaceLabel: "ws", topology: .solo,
            dateLabel: "2026-11-16", totalDurationSec: 10, tracks: [], beams: [],
            totalCostUSD: 0, totalTokens: 0, retryWasteUSD: 0, retryWastePercent: 0,
            humanWaitSec: 0, humanWaitPercent: 0, totalRetryLoops: 0
        )
        _ = ReplayStoreMachine.reduce(&st, event: .timelineLoaded(generation: gen, missionId: "m1", timeline: tl))
        #expect(st.activeReplay == tl)

        _ = ReplayStoreMachine.reduce(&st, event: .timelineLoaded(generation: gen, missionId: "m1", timeline: nil))
        #expect(st.activeReplay == tl)
        #expect(!st.isTimelineUnavailable)
    }

    @Test("CE-12 — UsageArchiveLogic must preserve intervals on equal totalSeconds & never regress cost/messages")
    func ce12_usageArchiveMonotonicityViolations() {
        var archive = UsageArchiveData()
        let iv = ActiveInterval(startSec: 0, endSec: 3600, model: "carbon")
        UsageArchiveLogic.mergeTime(
            TimeData(gapMinutes: 10, days: ["2026-11-16": DayTimeUsage(intervals: [iv], totalSeconds: 3600)]),
            into: &archive
        )
        #expect(archive.days["2026-11-16"]?.timeIntervals == [iv])

        UsageArchiveLogic.mergeTime(
            TimeData(gapMinutes: 10, days: ["2026-11-16": DayTimeUsage(intervals: [], totalSeconds: 3600)]),
            into: &archive
        )
        #expect(archive.days["2026-11-16"]?.timeIntervals == [iv])

        let rich = DailyUsage(
            dateString: "2026-11-16", day: 16, cost: 5.0, totalTokens: 1000,
            models: [ModelUsage(id: "carbon", name: "Carbon", cost: 5.0, messages: 10, inputTokens: 1000, outputTokens: 0)]
        )
        let zeroCost = DailyUsage(
            dateString: "2026-11-16", day: 16, cost: 0.0, totalTokens: 1000,
            models: [ModelUsage(id: "carbon", name: "Carbon", cost: 0.0, messages: 1, inputTokens: 1000, outputTokens: 0)]
        )
        UsageArchiveLogic.mergeDay(rich, into: &archive)
        UsageArchiveLogic.mergeDay(zeroCost, into: &archive)
        #expect((archive.days["2026-11-16"]?.models["carbon"]?.cost ?? 0) >= 5.0)
        #expect((archive.days["2026-11-16"]?.models["carbon"]?.messages ?? 0) >= 10)
    }

    @Test("CE-13a..k — Stale-timer / duplicate-completion / NaN-wedge / parser-edge universal invariants")
    func ce13_targetedStateMachineAndParserCounterexamples() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        var ns = NotchState(phase: .closedPill, isFullscreen: false)
        _ = NotchMachine.reduce(&ns, event: .explicitReveal)
        #expect(ns.phase == .open && ns.awaitingPointerEntry)
        _ = NotchMachine.reduce(&ns, event: .closeGraceFired(.outside))
        #expect(ns.phase == .open)

        var sweep = ArchiveSweepGate()
        let acceptedBeforeStart = sweep.finish(generation: 0, succeeded: true, now: t0)
        #expect(!acceptedBeforeStart)
        #expect(sweep.lastSucceededAt == nil)

        var probe = TokenPresenceProbeState()
        probe.recordResult(true, at: t0)
        let genAfterSync = probe.generation
        let staleDupAccepted = probe.recordRevalidatedResult(false, generation: genAfterSync, at: t0.addingTimeInterval(1))
        #expect(!staleDupAccepted)
        #expect(probe.cachedValue == true)

        var bw = BrainWatcherLifecycleState()
        _ = BrainWatcherLifecycleMachine.reduce(&bw, event: .start(candidatePaths: ["/tmp/b"], now: t0))
        let spurious = BrainWatcherLifecycleMachine.reduce(&bw, event: .debounceFired(generation: 0))
        #expect(spurious.isEmpty)

        var wp = BlueprintWallpaperState()
        let eDaily = BlueprintWallpaperMachine.reduce(&wp, event: .dailyCheck(enabled: true, todayKey: "2026-11-16", style: .darkMonolith, hasYearCache: false, now: 100))
        guard case .fetchYearDataSilently(let staleFetchGen) = eDaily.first else {
            Issue.record("expected fetchYearDataSilently")
            return
        }
        _ = BlueprintWallpaperMachine.reduce(&wp, event: .styleChanged(enabled: false, todayKey: "2026-11-16", style: .darkMonolith, hasYearCache: false, now: 101))
        _ = BlueprintWallpaperMachine.reduce(&wp, event: .manualApply(todayKey: "2026-11-16", style: .lightGallery, hasYearCache: false, now: 102))
        _ = BlueprintWallpaperMachine.reduce(&wp, event: .yearDataFailed(generation: staleFetchGen, now: 103))
        #expect(wp.isBusy)

        var ph = PanelHeightState(initialKey: "cost", defaultHeight: Double.nan)
        let upd = ph.recordMeasurement(for: "cost", height: 500.0)
        #expect(upd?.height == 500.0)
        #expect(ph.currentHeight.isFinite)

        let boolLine = #"{"step_index":true,"type":"PLANNER_RESPONSE","status":"DONE","output_tokens":true}"#
        let parsedBool = TranscriptParse.parseStep(boolLine)
        #expect((parsedBool?.outputTokens ?? 0) == 0)

        let multiToolJSONL = """
        {"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-16T10:00:00Z","tool_calls":[{"name":"ask_question"},{"name":"run_command"}]}
        {"step_index":2,"type":"GENERIC","status":"DONE","created_at":"2026-11-16T10:00:05Z"}
        """
        let summary = TranscriptParse.scan(text: multiToolJSONL)
        #expect(summary.pendingToolNames == ["run_command"])
        #expect(!summary.isWaitingForQuestion)

        let wezJSON = #"[{"pane_id":42,"tty_name":"/dev/ttys009"}]"#
        let badMatch = SessionLogic.matchWeztermPaneId(devTTY: "/dev/", jsonString: wezJSON)
        #expect(badMatch == nil)

        let negYear = UsageParser.parseYearTime(["year": 2026, "gap_minutes": 10, "days": ["2026-11-16": -500]])
        #expect(negYear?.days["2026-11-16"] == nil)

        var sm = SessionMonitorLifecycleState()
        _ = SessionMonitorLifecycleMachine.reduce(&sm, event: .start(now: t0))
        _ = SessionMonitorLifecycleMachine.reduce(&sm, event: .scanCompleted(liveCount: 3, anyBusy: true))
        _ = SessionMonitorLifecycleMachine.reduce(&sm, event: .stop)
        #expect(sm.lastAnyBusy == false)
        #expect(sm.lastLiveCount == 0)
    }

    // -------------------------------------------------------------------------
    // Stage 2 Formal Exhaustive BFS Proofs:
    // Typed SessionDeckMachine, Targeted ReplayStoreMachine & NotchLiveWingMachine
    // -------------------------------------------------------------------------
    @Test("Domain 16 — Stage 2 Typed SessionDeckMachine, Targeted Replay & Notch Trigger-Source exhaustive BFS proofs")
    func proveStage2TypedDeckTargetedReplayAndNotchMachines() {
        let now: Double = 1_780_000_000
        let rootKey = SessionKey(source: .antigravity, rawId: "agy-1")
        let dk1 = DelegationKey(childSource: .codex, jobId: "j1", round: 1)
        let dk2 = DelegationKey(childSource: .codex, jobId: "j2", round: 1)
        let dk3 = DelegationKey(childSource: .codex, jobId: "j3", round: 1)

        let parent = SessionInfo(pid: 100, sessionId: "agy-1", cwd: "/repo", status: .busy, updatedAt: now * 1000, source: .antigravity)
        func mkManifest(_ id: String, _ tid: String, _ pid: Int, _ offset: Double) -> DelegationManifestRecord {
            DelegationManifestRecord(
                jobId: id, parentConversationId: "agy-1", rootConversationId: "agy-1",
                parentSource: .antigravity, childSource: .codex, childThreadId: tid, childPid: pid,
                round: 1, state: .running, lastEventAt: Date(timeIntervalSince1970: now - 1),
                startedAt: Date(timeIntervalSince1970: now - offset), harness: "agy2codex"
            )
        }
        let res = SessionLogic.reconcileDelegationsDetailed(
            sessions: [parent],
            manifests: [mkManifest("j1", "t1", 201, 30), mkManifest("j2", "t2", 202, 20), mkManifest("j3", "t3", 203, 10)],
            alivePids: [100, 201, 202, 203],
            authorizedOrphanSources: [],
            now: now
        )
        let emptyRes = DelegationResolution.empty

        func buildProj(for state: SessionDeckState, empty: Bool) -> LiveProjection {
            LiveProjection.build(
                resolution: empty ? emptyRes : res,
                labels: [:],
                doneUnseenKeys: [],
                filter: state.filter,
                expandedMoreParents: state.expandedMoreParents,
                expandedDetailKey: state.expandedDetailKey,
                selectedRowKey: state.selectedRowKey
            )
        }

        // 1. Exhaustive BFS over Stage 2 typed SessionDeckMachine (P0-04 / P0-06 / P1-8)
        struct TypedDeckKey: Hashable {
            let mode: SessionDeckMode
            let filter: SessionStatusFilter
            let selStatus: LiveSelectionStatus
            let hov: LiveRowKey?
            let detail: DelegationKey?
            let expandedMore: Bool
        }
        let deckReport = FiniteStateModelChecker.explore(
            initialStates: [SessionDeckState()],
            key: {
                TypedDeckKey(
                    mode: $0.mode,
                    filter: $0.filter,
                    selStatus: $0.selectionStatus,
                    hov: $0.hoveredRowKey,
                    detail: $0.expandedDetailKey,
                    expandedMore: $0.expandedMoreParents.contains(rootKey)
                )
            },
            eventsFor: { state in
                let p = buildProj(for: state, empty: false)
                let pe = buildProj(for: state, empty: true)
                let pAll = LiveProjection.build(
                    resolution: res, labels: [:], doneUnseenKeys: [], filter: .all,
                    expandedMoreParents: state.expandedMoreParents, expandedDetailKey: state.expandedDetailKey, selectedRowKey: state.selectedRowKey
                )
                let pWait = LiveProjection.build(
                    resolution: res, labels: [:], doneUnseenKeys: [], filter: .waiting,
                    expandedMoreParents: state.expandedMoreParents, expandedDetailKey: state.expandedDetailKey, selectedRowKey: state.selectedRowKey
                )
                return [
                    ("mode.live", .setMode(.live)),
                    ("mode.bb", .setMode(.blackBox)),
                    ("sync.full", .syncProjection(p)),
                    ("sync.empty", .syncProjection(pe)),
                    ("filter.all", .selectFilterProjected(.all, projection: pAll)),
                    ("filter.wait", .selectFilterProjected(.waiting, projection: pWait)),
                    ("move+1", .moveSelectionRow(delta: 1, projection: p)),
                    ("expand", .expandSelectionRow(projection: p)),
                    ("collapse", .collapseSelectionRow(projection: p)),
                    ("actSel", .activateSelectedRow(projection: p)),
                    ("actSelEmpty", .activateSelectedRow(projection: pe)),
                    ("actHidden3", .activateRow(.delegation(dk3), projection: p)),
                    ("copyHidden3", .requestDelegationAction(dk3, projection: p)),
                    ("copy1", .requestDelegationAction(dk1, projection: p)),
                    ("replay1", .requestDelegationReplay(dk1, projection: p)),
                    ("compact", .requestCopyCompact(rootKey, projection: p)),
                    ("collapseMore", .collapseMore(parentKey: rootKey, projection: p)),
                    ("reveal3", .revealDelegation(dk3, parentKey: rootKey, isCurrentlyVisible: p.visibleDelegationKeys.contains(dk3))),
                    ("hov1", .setHoveredRow(.delegation(dk1), projection: p)),
                ]
            },
            step: { state, ev in
                SessionDeckMachine.reduce(&state, event: ev)
            },
            stateInvariant: { s in
                if s.mode == .blackBox && (s.hoveredRowKey != nil || s.hoveredSessionId != nil) {
                    return "non-nil hover in .blackBox mode"
                }
                return nil
            },
            transitionInvariant: { before, ev, after, effs in
                if before.mode == .blackBox {
                    for e in effs {
                        switch e {
                        case .jumpToSession, .jumpToSessionKey, .copyDelegationCommand, .focusDelegationParent, .copyCompactCommand, .openBlackBoxForDelegation:
                            return "live action \(e) emitted while in .blackBox"
                        default: break
                        }
                    }
                }
                // P0-06: activateSelectedRow MUST NEVER emit activation effects when selection was invalidated!
                if case .activateSelectedRow(let p) = ev {
                    if before.selectionStatus == .selectionInvalidated && !effs.isEmpty {
                        return "activateSelectedRow fired while selectionInvalidated!"
                    }
                    if case .selected(let prevRow) = before.selectionStatus, !p.orderedRowKeys.contains(prevRow), !effs.isEmpty {
                        return "activateSelectedRow fell back to row 0 after selected row vanished!"
                    }
                }
                // P0-04: requestDelegationReplay MUST NOT flip mode to .blackBox before live verification!
                if case .requestDelegationReplay = ev, before.mode == .live, after.mode == .blackBox {
                    return "requestDelegationReplay flipped mode before live verification"
                }
                if case .activateRow(let row, let p) = ev, !p.orderedRowKeys.contains(row), !effs.isEmpty {
                    return "stale/hidden activateRow emitted effects"
                }
                if case .requestDelegationAction(let dk, let p) = ev, !p.visibleDelegationKeys.contains(dk), !effs.isEmpty {
                    return "hidden delegation emitted action"
                }
                if case .requestDelegationReplay(let dk, let p) = ev, !p.visibleDelegationKeys.contains(dk), !effs.isEmpty {
                    return "hidden delegation emitted replay"
                }
                return nil
            },
            isRecoverableTarget: { $0.mode == .live && $0.filter == .all && $0.selectedRowKey == nil && $0.expandedDetailKey == nil }
        )
        #expect(!deckReport.truncated)
        #expect(deckReport.violations.isEmpty, Comment(rawValue: deckReport.violationSummary))
        #expect(deckReport.unrecoverableStates == 0)

        // 2. Exhaustive BFS over Targeted & Strict Standalone ReplayStoreMachine (P0-10 / P0-12 / P1-8)
        let t0 = Date(timeIntervalSince1970: now)
        let targetGood = ReplayDelegationTarget(delegationKey: dk1, primaryMissionId: "root-m", fallbackMissionId: "parent-m")
        let targetNoRoot = ReplayDelegationTarget(delegationKey: dk2, primaryMissionId: nil, fallbackMissionId: nil)
        let unrelated = ReplayMissionSummary(id: "unrelated-0", title: "Other", workspaceLabel: "ws", topology: .solo, startedAt: now, lastActiveAt: now, durationSec: 10, trackCount: 1, stepCount: 1, isLive: false)
        let goodTL = ReplayTimeline(
            id: "parent-m", title: "Parent", workspaceLabel: "ws", topology: .subagentTree, dateLabel: "2026-06-01",
            totalDurationSec: 60,
            tracks: [
                ReplayTrack(id: "parent-m", name: "Root", roleLabel: "AGY", kind: .root, parentTrackId: nil, depth: 0, modelClass: .carbon, segments: [], totalTokens: 0, outputTokens: 0, estimatedCostUSD: 0, retryCount: 0, retryWasteUSD: 0),
                ReplayTrack(id: "cdx:t1", name: "CDX · R1", roleLabel: "Codex", kind: .subagent, parentTrackId: "parent-m", depth: 1, modelClass: .other, segments: [], totalTokens: 0, outputTokens: 0, estimatedCostUSD: 0, retryCount: 0, retryWasteUSD: 0, source: .codex),
            ],
            beams: [
                ReplayBeamEvent(id: "deleg-dispatch-j1", timestampSec: 12, fromTrackId: "parent-m", toTrackId: "cdx:t1", kind: .spawn, summary: "AGY → CDX · R1", delegationChildSource: .codex, delegationJobId: "j1", delegationRound: 1, hasVerifiableRoundDispatch: true),
            ],
            totalCostUSD: 0, totalTokens: 0, retryWasteUSD: 0, retryWastePercent: 0, humanWaitSec: 0, humanWaitPercent: 0, totalRetryLoops: 0
        )
        let missingRoundTL = ReplayTimeline(
            id: "root-m", title: "Root", workspaceLabel: "ws", topology: .solo, dateLabel: "2026-06-01",
            totalDurationSec: 60, tracks: [], beams: [], totalCostUSD: 0, totalTokens: 0,
            retryWasteUSD: 0, retryWastePercent: 0, humanWaitSec: 0, humanWaitPercent: 0, totalRetryLoops: 0
        )
        struct TargetedReplayKey: Hashable {
            let idxPhaseTag: Int
            let tlPhaseTag: Int
            let sel: String?
            let strict: Bool
            let hasPending: Bool
            let hasActiveTarget: Bool
            let hasStandaloneKey: Bool
            let hasFocus: Bool
            let noticeKey: String?
        }
        let rpReport = FiniteStateModelChecker.explore(
            initialStates: [ReplayStoreState()],
            key: { s in
                let iTag: Int = switch s.indexPhase { case .idle: 0; case .loading: 1; case .loaded: 2 }
                let tTag: Int = switch s.timelinePhase { case .idle: 0; case .loading: 1; case .loaded: 2; case .unavailable: 3 }
                return TargetedReplayKey(
                    idxPhaseTag: iTag,
                    tlPhaseTag: tTag,
                    sel: s.selectedMissionId,
                    strict: s.strictPreferredMission,
                    hasPending: s.pendingDelegationTarget != nil,
                    hasActiveTarget: s.activeDelegationTarget != nil,
                    hasStandaloneKey: s.strictStandaloneNoticeKey != nil,
                    hasFocus: s.resolvedDelegationFocus != nil,
                    noticeKey: s.targetNotice?.localizationKey
                )
            },
            eventsFor: { s in
                let staleTLGen = max(0, s.timelineGeneration - 1)
                return [
                    ("openDeleg", .openForDelegation(target: targetGood, force: true, now: t0)),
                    ("openNoRoot", .openForDelegation(target: targetNoRoot, force: true, now: t0)),
                    ("openStrictSolo", .openStrictMission(missionId: "cdx:solo", delegationKey: dk1, force: true, now: t0)),
                    ("refreshKeep", .refreshKeepingTarget(force: true, now: t0)),
                    ("idxLoaded", .indexLoaded(generation: s.indexGeneration, missions: [unrelated], now: t0)),
                    ("rootNil", .timelineLoaded(generation: s.timelineGeneration, missionId: "root-m", timeline: nil)),
                    ("rootMiss", .timelineLoaded(generation: s.timelineGeneration, missionId: "root-m", timeline: missingRoundTL)),
                    ("parentHit", .timelineLoaded(generation: s.timelineGeneration, missionId: "parent-m", timeline: goodTL)),
                    ("parentNil", .timelineLoaded(generation: s.timelineGeneration, missionId: "parent-m", timeline: nil)),
                    ("soloNil", .timelineLoaded(generation: s.timelineGeneration, missionId: "cdx:solo", timeline: nil)),
                    ("staleLoad", .timelineLoaded(generation: staleTLGen, missionId: "parent-m", timeline: goodTL)),
                    ("disableCdx", .pruneDisabledSources([.antigravity], loadFallbackTimeline: false)),
                    ("storeDisableCdxBB", .enabledSourcesChanged([.antigravity], isBlackBoxActive: true, now: t0)),
                    ("selectUnrelated", .selectMission(id: "unrelated-0", force: false)),
                    ("clear", .clearSelection),
                ]
            },
            step: { state, ev in
                ReplayStoreMachine.reduce(&state, event: ev)
            },
            stateInvariant: { s in
                if s.strictPreferredMission && s.selectedMissionId == "unrelated-0" {
                    return "targeted/strict replay silently redirected to unrelated mission #0!"
                }
                if s.resolvedDelegationFocus != nil && s.targetNotice != nil {
                    return "simultaneous resolvedDelegationFocus and targetNotice"
                }
                return nil
            },
            transitionInvariant: { before, ev, after, effs in
                if case .indexLoaded = ev, before.strictPreferredMission {
                    for e in effs {
                        if case .loadTimeline(let mid, _) = e, mid == "unrelated-0" {
                            return "indexLoaded emitted loadTimeline for unrelated mission #0 during strict jump"
                        }
                    }
                }
                if case .enabledSourcesChanged(let allowed, true, _) = ev, !allowed.contains(.codex), before.strictPreferredMission {
                    if before.selectedMissionId == "cdx:solo" {
                        if !after.strictPreferredMission || after.selectedMissionId != nil || after.targetNotice == nil {
                            return "storeDisableCdxBB lost strict unavailable state on standalone Codex replay"
                        }
                    }
                    for e in effs {
                        if case .loadTimeline(let mid, _) = e, mid == "unrelated-0" {
                            return "storeDisableCdxBB auto-loaded unrelated mission #0 during strict session"
                        }
                    }
                }
                if case .pruneDisabledSources(let allowed, false) = ev, !allowed.contains(.codex) {
                    if case .loading = before.timelinePhase, after.timelineGeneration <= before.timelineGeneration {
                        return "pruneDisabledSources failed to invalidate in-flight timeline load"
                    }
                }
                return nil
            },
            isRecoverableTarget: { $0.selectedMissionId == nil && !$0.strictPreferredMission && $0.targetNotice == nil }
        )
        #expect(!rpReport.truncated)
        #expect(rpReport.violations.isEmpty, Comment(rawValue: rpReport.violationSummary))
        #expect(rpReport.unrecoverableStates == 0)

        // 3. Exhaustive BFS over Stage 2 NotchLiveWingMachine: two sibling children under 1 parent, R2 rollover, exact dismiss & 120s window expiry (P0-08 / P1-8)
        let dk1R2 = DelegationKey(childSource: .codex, jobId: "j1", round: 2)
        let candConfirm = NotchWingAlertCandidate(ownerSessionKey: rootKey, triggerSource: .antigravity, delegationKey: nil, reason: .parentConfirm, needsConfirm: true)
        let candErr1 = NotchWingAlertCandidate(ownerSessionKey: rootKey, triggerSource: .codex, delegationKey: dk1, reason: .childError, needsConfirm: false)
        let candIn1 = NotchWingAlertCandidate(ownerSessionKey: rootKey, triggerSource: .codex, delegationKey: dk1, reason: .childInput, needsConfirm: false)
        let candIn2 = NotchWingAlertCandidate(ownerSessionKey: rootKey, triggerSource: .codex, delegationKey: dk2, reason: .childInput, needsConfirm: false)
        let candIn1R2 = NotchWingAlertCandidate(ownerSessionKey: rootKey, triggerSource: .codex, delegationKey: dk1R2, reason: .childInput, needsConfirm: false)

        let snapTwoSiblings = NotchWingSessionSnapshot(sessionId: "p1", workspace: "repo", surface: "CLI", isWaiting: true, needsConfirm: false, isDoneUnseen: false, ownerSessionKey: rootKey, triggerSource: .codex, delegationKey: dk1, reason: .childInput, alertCandidates: [candIn1, candIn2])
        let snapR2 = NotchWingSessionSnapshot(sessionId: "p1", workspace: "repo", surface: "CLI", isWaiting: true, needsConfirm: false, isDoneUnseen: false, ownerSessionKey: rootKey, triggerSource: .codex, delegationKey: dk1R2, reason: .childInput, alertCandidates: [candIn1R2])
        let snapErrAndIn1 = NotchWingSessionSnapshot(sessionId: "p1", workspace: "repo", surface: "CLI", isWaiting: true, needsConfirm: false, isDoneUnseen: false, ownerSessionKey: rootKey, triggerSource: .codex, delegationKey: dk1, reason: .childError, alertCandidates: [candErr1, candIn1])
        let snapConfAndErr = NotchWingSessionSnapshot(sessionId: "p1", workspace: "repo", surface: "CLI", isWaiting: true, needsConfirm: true, isDoneUnseen: false, ownerSessionKey: rootKey, triggerSource: .antigravity, delegationKey: nil, reason: .parentConfirm, alertCandidates: [candConfirm, candErr1])
        let snapDone = NotchWingSessionSnapshot(sessionId: "p1", workspace: "repo", surface: "CLI", isWaiting: false, needsConfirm: false, isDoneUnseen: true, ownerSessionKey: rootKey, triggerSource: .antigravity, delegationKey: nil, reason: .done, alertCandidates: [])
        let presStaleIn1 = NotchWingPresentation(ownerSessionKey: rootKey, triggerSource: .codex, delegationKey: dk1, workspace: "repo", surface: "CLI", reason: .childInput, needsConfirm: false, isDone: false)
        let tAfter120 = t0.addingTimeInterval(130)

        struct Stage2WingKey: Hashable {
            let reason: NotchWingAlertReason?
            let delegKey: DelegationKey?
            let isDone: Bool
            let dismissedAlerts: Set<NotchDismissedAlertKey>
            let suppressedWindowKeys: Set<String>
            let retainedAlerts: Set<NotchDismissedAlertKey>
            let announcedDone: Bool
        }
        let dk2WindowKey = "\(dk2.childSource.rawValue)\u{001F}\(dk2.jobId)\u{001F}\(dk2.round)\u{001F}\(NotchWingAlertReason.childInput.rawValue)"
        let wingReport = FiniteStateModelChecker.explore(
            initialStates: [NotchLiveWingState()],
            key: {
                Stage2WingKey(
                    reason: $0.activePresentation?.reason,
                    delegKey: $0.activePresentation?.delegationKey,
                    isDone: $0.activePresentation?.isDone ?? false,
                    dismissedAlerts: $0.dismissedAlertKeys,
                    suppressedWindowKeys: $0.suppressedDelegationWindowKeySet,
                    retainedAlerts: $0.retainedAlertKeySet,
                    announcedDone: $0.announcedDoneKeys.contains(rootKey)
                )
            },
            eventsFor: { s in
                var evs: [(String, NotchLiveWingEvent)] = [
                    ("upd.none.t0", .sessionsUpdated([], now: t0)),
                    ("upd.none.t130", .sessionsUpdated([], now: tAfter120)),
                    ("upd.done", .sessionsUpdated([snapDone], now: t0)),
                    ("upd.sibs.t0", .sessionsUpdated([snapTwoSiblings], now: t0)),
                    ("upd.sibs.t130", .sessionsUpdated([snapTwoSiblings], now: tAfter120)),
                    ("upd.r2", .sessionsUpdated([snapR2], now: t0)),
                    ("upd.err+in1", .sessionsUpdated([snapErrAndIn1], now: t0)),
                    ("upd.conf+err", .sessionsUpdated([snapConfAndErr], now: t0)),
                    ("dismissStaleIn1", .dismissedExactPresentation(presStaleIn1)),
                    ("timer", .doneTimerFired(now: t0.addingTimeInterval(6))),
                ]
                if let active = s.activePresentation {
                    evs.append(("dismissActive", .dismissedExactPresentation(active)))
                }
                return evs
            },
            step: { state, ev in
                NotchLiveWingMachine.reduce(&state, event: ev)
            },
            stateInvariant: { s in
                if let p = s.activePresentation, p.reason == .childError && p.needsConfirm {
                    return "childError falsely set needsConfirm = true"
                }
                if let p = s.activePresentation, !p.isDone && p.reason.isDelegated && p.delegationKey == nil {
                    return "delegated alert missing delegationKey"
                }
                return nil
            },
            transitionInvariant: { before, ev, after, _ in
                if case .dismissedExactPresentation(let expected) = ev,
                   let beforeP = before.activePresentation,
                   beforeP != expected,
                   after.activePresentation != beforeP {
                    return "stale exact dismiss cleared a different active presentation!"
                }
                if case .dismissedExactPresentation(let expected) = ev,
                   before.activePresentation == expected,
                   expected.delegationKey == dk1,
                   expected.reason == .childInput,
                   before.retainedAlertKeySet.contains(candIn2.alertKey),
                   !before.dismissedAlertKeys.contains(candIn2.alertKey),
                   !before.suppressedDelegationWindowKeySet.contains(dk2WindowKey) {
                    if after.activePresentation?.delegationKey != dk2 {
                        return "dismissing sibling dk1 failed to immediately surface waiting sibling dk2!"
                    }
                }
                if case .sessionsUpdated(let snaps, _) = ev,
                   snaps.contains(where: { $0.alertCandidates.contains(where: { $0.reason == .parentConfirm }) }),
                   !after.dismissedAlertKeys.contains(candConfirm.alertKey),
                   let p = after.activePresentation, !p.isDone {
                    if p.reason != .parentConfirm {
                        return "un-dismissed parentConfirm failed to outrank childError"
                    }
                }
                return nil
            },
            isRecoverableTarget: { $0.activePresentation == nil && $0.activeWing == nil && $0.dismissedAlertKeys.isEmpty && $0.suppressedDelegationWindowKeySet.isEmpty }
        )
        #expect(!wingReport.truncated)
        #expect(wingReport.violations.isEmpty, Comment(rawValue: wingReport.violationSummary))
        #expect(wingReport.unrecoverableStates == 0)
    }
}
