import Foundation

// Interactive UI state machines: Sessions deck/keys, cursor stack, focus arbiters,
// chart inspection, panel height, bounded LRU, animation gate & tab transitions.
public enum SessionDeckMode: String, CaseIterable, Equatable, Sendable { case live, blackBox }

public struct SessionDeckState: Equatable, Sendable {
    public var mode: SessionDeckMode
    public var filter: SessionStatusFilter
    public var selectedSessionId, hoveredSessionId: String?
    public init(mode: SessionDeckMode = .live, filter: SessionStatusFilter = .all, selectedSessionId: String? = nil, hoveredSessionId: String? = nil) {
        (self.mode, self.filter, self.selectedSessionId, self.hoveredSessionId) = (mode, filter, selectedSessionId, hoveredSessionId)
    }
}

public enum SessionDeckEvent: Equatable, Sendable {
    case setMode(SessionDeckMode), openBlackBox(preferredMissionId: String? = nil)
    case selectFilter(SessionStatusFilter, visibleIds: [String]), reconcileVisibleIds([String])
    case moveKeyboardSelection(delta: Int, visibleIds: [String]), activateSelected(visibleIds: [String])
    case setHoveredSession(String?, visibleIds: [String])
}
public enum SessionDeckEffect: Equatable, Sendable { case jumpToSession(String), openBlackBox(preferredMissionId: String?) }

public enum SessionDeckMachine {
    @discardableResult
    public static func reduce(_ state: inout SessionDeckState, event: SessionDeckEvent) -> [SessionDeckEffect] {
        switch event {
        case .setMode(let target):
            guard state.mode != target else { return [] }
            state.mode = target
            guard target == .blackBox else { return [] }
            state.hoveredSessionId = nil
            return [.openBlackBox(preferredMissionId: nil)]
        case .openBlackBox(let pref):
            (state.mode, state.hoveredSessionId) = (.blackBox, nil)
            return [.openBlackBox(preferredMissionId: (pref?.isEmpty == false) ? pref : nil)]
        case .selectFilter(let f, let ids):
            state.filter = f
            reconcile(&state, visibleIds: ids)
            return []
        case .reconcileVisibleIds(let ids):
            reconcile(&state, visibleIds: ids)
            return []
        case .moveKeyboardSelection(let delta, let ids):
            guard state.mode == .live else { return [] }
            state.selectedSessionId = SessionNavLogic.moveSelection(currentId: state.selectedSessionId, orderedIds: ids, delta: delta)
            return []
        case .activateSelected(let ids):
            guard state.mode == .live else { return [] }
            reconcile(&state, visibleIds: ids)
            return (state.selectedSessionId ?? ids.first).map { [.jumpToSession($0)] } ?? []
        case .setHoveredSession(let sid, let ids):
            state.hoveredSessionId = (state.mode == .live && sid.map(ids.contains) == true) ? sid : nil
            return []
        }
    }
    private static func reconcile(_ state: inout SessionDeckState, visibleIds: [String]) {
        if let sel = state.selectedSessionId, !visibleIds.contains(sel) { state.selectedSessionId = nil }
        if let hov = state.hoveredSessionId, !visibleIds.contains(hov) { state.hoveredSessionId = nil }
    }
}

public enum CursorStackTransition: Equatable, Sendable { case none, pushPointingHand, popPointingHand }

public struct CursorStackState: Equatable, Sendable {
    public private(set) var activeTokens: Set<String> = []
    public init() {}
    public var isPointingHandPushed: Bool { !activeTokens.isEmpty }
    public mutating func setActive(_ active: Bool, token: String) -> CursorStackTransition {
        let wasEmpty = activeTokens.isEmpty
        if active {
            activeTokens.insert(token)
            return wasEmpty ? .pushPointingHand : .none
        }
        activeTokens.remove(token)
        return (!wasEmpty && activeTokens.isEmpty) ? .popPointingHand : .none
    }
    public mutating func releaseAll() -> CursorStackTransition {
        guard !activeTokens.isEmpty else { return .none }
        activeTokens.removeAll()
        return .popPointingHand
    }
}

public struct ModelFocusState: Equatable, Sendable {
    public var columnHoveredId, rowHoveredId: String?
    public var effectiveFocusedId: String? { columnHoveredId ?? rowHoveredId }
    public init(columnHoveredId: String? = nil, rowHoveredId: String? = nil) { (self.columnHoveredId, self.rowHoveredId) = (columnHoveredId, rowHoveredId) }
    public mutating func setColumnHover(_ id: String?) { columnHoveredId = id }
    public mutating func setRowHover(_ id: String?, inside: Bool) {
        if inside { rowHoveredId = id } else if rowHoveredId == id { rowHoveredId = nil }
    }
    public mutating func reconcile(validIds: Set<String>) {
        if let c = columnHoveredId, !validIds.contains(c) { columnHoveredId = nil }
        if let r = rowHoveredId, !validIds.contains(r) { rowHoveredId = nil }
    }
    public mutating func reset() { (columnHoveredId, rowHoveredId) = (nil, nil) }
}

public struct TransientBannerState: Equatable, Sendable {
    public private(set) var messageKey: String? = nil
    public private(set) var generation = 0
    public init() {}
    public mutating func show(_ key: String?) -> Int? {
        generation += 1
        messageKey = key
        return key != nil ? generation : nil
    }
    @discardableResult
    public mutating func expire(generation token: Int) -> Bool {
        guard token == generation, messageKey != nil else { return false }
        messageKey = nil
        return true
    }
}

public enum SlideDirection: Int, Equatable, Sendable { case forward = 1, backward = -1 }

public struct TabTransitionState<ID: Hashable & Sendable>: Equatable, Sendable {
    public private(set) var activeId: ID
    public private(set) var direction: SlideDirection
    public init(initial: ID, direction: SlideDirection = .forward) { (self.activeId, self.direction) = (initial, direction) }

    @discardableResult
    public mutating func transition(to next: ID, in orderedIds: [ID]) -> SlideDirection? {
        guard next != activeId else { return nil }
        if let oldIdx = orderedIds.firstIndex(of: activeId), let newIdx = orderedIds.firstIndex(of: next) {
            direction = newIdx >= oldIdx ? .forward : .backward
        } else {
            direction = .forward
        }
        activeId = next
        return direction
    }
}

public struct SessionKeyModifiers: OptionSet, Equatable, Sendable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }
    public static let command = SessionKeyModifiers(rawValue: 1 << 0)
    public static let option = SessionKeyModifiers(rawValue: 1 << 1)
    public static let control = SessionKeyModifiers(rawValue: 1 << 2)
    public static let shift = SessionKeyModifiers(rawValue: 1 << 3)
    public static let numericPad = SessionKeyModifiers(rawValue: 1 << 4)
    public static let function = SessionKeyModifiers(rawValue: 1 << 5)
    public static let arrowKeyBenign: SessionKeyModifiers = [.numericPad, .function]
}

public enum SessionKeyAction: Equatable, Sendable {
    case moveSelection(delta: Int), activateSelected, replayTogglePlay, replayStepPrev, replayStepNext, ignore
}

public enum SessionKeyRouter {
    public static let keyCodeReturn: UInt16 = 36
    public static let keyCodeSpace: UInt16 = 49
    public static let keyCodeEnter: UInt16 = 76
    public static let keyCodeLeftArrow: UInt16 = 123
    public static let keyCodeRightArrow: UInt16 = 124
    public static let keyCodeDownArrow: UInt16 = 125
    public static let keyCodeUpArrow: UInt16 = 126

    public static func route(keyCode: UInt16, modifiers: SessionKeyModifiers, isPanelVisible: Bool, isSessionTabActive: Bool, mode: SessionDeckMode = .live) -> SessionKeyAction {
        guard isPanelVisible, isSessionTabActive, modifiers.subtracting(.arrowKeyBenign).isEmpty else { return .ignore }
        switch (mode, keyCode) {
        case (.live, keyCodeDownArrow): return .moveSelection(delta: 1)
        case (.live, keyCodeUpArrow): return .moveSelection(delta: -1)
        case (.live, keyCodeReturn), (.live, keyCodeEnter): return .activateSelected
        case (.blackBox, keyCodeSpace): return modifiers.isEmpty ? .replayTogglePlay : .ignore
        case (.blackBox, keyCodeLeftArrow): return .replayStepPrev
        case (.blackBox, keyCodeRightArrow): return .replayStepNext
        default: return .ignore
        }
    }
}

public enum TokenFlowFocus<Channel: Hashable & Sendable>: Equatable, Sendable {
    case none, model(String), channel(Channel)
    public var modelId: String? {
        if case .model(let id) = self { return id }
        return nil
    }
    public var channel: Channel? {
        if case .channel(let ch) = self { return ch }
        return nil
    }
    public mutating func setModel(_ id: String?) {
        if let id { self = .model(id) } else if case .model = self { self = .none }
    }
    public mutating func setChannel(_ ch: Channel?) {
        if let ch { self = .channel(ch) } else if case .channel = self { self = .none }
    }
    public mutating func reconcile(validModelIds: Set<String>) {
        if case .model(let id) = self, !validModelIds.contains(id) { self = .none }
    }
    public mutating func reset() { self = .none }
}

public struct ChartInspectionState<Scope: Equatable & Sendable, Target: Equatable & Sendable>: Equatable, Sendable {
    public private(set) var scope: Scope
    public private(set) var target: Target?
    public init(scope: Scope, target: Target? = nil) { (self.scope, self.target) = (scope, target) }
    @discardableResult
    public mutating func syncScope(_ nextScope: Scope) -> Bool {
        guard nextScope != scope else { return false }
        (scope, target) = (nextScope, nil)
        return true
    }
    public mutating func setTarget(_ next: Target?) { target = next }
    public mutating func reset() { target = nil }
}

public enum PanelHeightPhase: Equatable, Sendable { case unmeasured, measured }

public struct PanelHeightUpdate: Equatable, Sendable {
    public let height: Double
    public let animate: Bool
    public init(height: Double, animate: Bool) { (self.height, self.animate) = (height, animate) }
}

public struct PanelHeightState<Key: Hashable & Sendable>: Equatable, Sendable {
    public private(set) var activeKey: Key
    public private(set) var currentHeight: Double
    public private(set) var phase: PanelHeightPhase = .unmeasured
    public private(set) var memory: [Key: Double]

    public init(initialKey: Key, defaultHeight: Double = 460.0, memory: [Key: Double] = [:]) {
        let safeDefault = (defaultHeight.isFinite && defaultHeight > 1.0) ? defaultHeight : 460.0
        let cleanMem = memory.filter { $0.value.isFinite && $0.value > 1.0 }
        (self.activeKey, self.memory, self.currentHeight) = (initialKey, cleanMem, cleanMem[initialKey] ?? safeDefault)
    }
    public mutating func recordMeasurement(for key: Key, height: Double, allowsAnimation: Bool = true) -> PanelHeightUpdate? {
        guard height.isFinite, height > 1.0 else { return nil }
        let norm = allowsAnimation ? height : ceil(height)
        memory[key] = norm
        guard key == activeKey else { return nil }
        let wasMeasured = phase == .measured
        phase = .measured
        guard abs(norm - currentHeight) > 0.5 else { return nil }
        currentHeight = norm
        return PanelHeightUpdate(height: norm, animate: allowsAnimation && wasMeasured)
    }
    public mutating func switchKey(to nextKey: Key, allowsAnimation: Bool = true) -> PanelHeightUpdate? {
        activeKey = nextKey
        guard let remembered = memory[nextKey], remembered.isFinite, remembered > 1.0 else { return nil }
        let target = allowsAnimation ? remembered : ceil(remembered)
        guard abs(target - currentHeight) > 0.5 else { return nil }
        currentHeight = target
        return PanelHeightUpdate(height: target, animate: allowsAnimation && phase == .measured)
    }
}

public enum PanelHeightBudget {
    public static let notchMaxWindowHeight = 860.0
    public static let menuBarMaxPanelHeight = 820.0
    public static let minContentHeight = 220.0

    public static func maxContentHeight(hostAvailableHeight: Double, isNotch: Bool, notchClosedHeight: Double = 0, hasUpdateBanner: Bool = false) -> Double {
        let safeHost = (hostAvailableHeight.isFinite && hostAvailableHeight > 0) ? hostAvailableHeight : 900.0
        let chrome = 132.0 + (hasUpdateBanner ? 36.0 : 0.0)
        if isNotch {
            let notchTop = max(8.0, ((notchClosedHeight.isFinite && notchClosedHeight > 0) ? notchClosedHeight : 0) - 5.0)
            return max(minContentHeight, floor(min(safeHost, notchMaxWindowHeight) - (notchTop + 14.0 + chrome)))
        }
        return max(minContentHeight, floor(min(safeHost - 24.0, menuBarMaxPanelHeight) - chrome))
    }
}

public struct BoundedLRUState<Key: Hashable, Value> {
    public let maxEntries: Int
    private var entries: [Key: Value] = [:]
    private var order: [Key] = []
    public init(maxEntries: Int) { self.maxEntries = max(1, maxEntries) }
    public var count: Int { entries.count }
    public var keysInLRUOrder: [Key] { order }

    public mutating func get(_ key: Key) -> Value? {
        guard let hit = entries[key] else { return nil }
        if let idx = order.firstIndex(of: key), idx != order.count - 1 {
            order.remove(at: idx)
            order.append(key)
        }
        return hit
    }
    public mutating func set(_ value: Value, for key: Key) {
        entries[key] = value
        if let idx = order.firstIndex(of: key) { order.remove(at: idx) }
        order.append(key)
        while order.count > maxEntries { entries.removeValue(forKey: order.removeFirst()) }
    }
    public mutating func trim(to maxCount: Int) {
        trim(to: maxCount, keeping: [])
    }
    public mutating func trim(to maxCount: Int, keeping protectedKeys: Set<Key>) {
        let target = max(0, maxCount)
        if protectedKeys.isEmpty {
            guard target > 0 else {
                removeAll()
                return
            }
            guard order.count > target else { return }
            let n = order.count - target
            for key in order.prefix(n) { entries.removeValue(forKey: key) }
            order.removeFirst(n)
            return
        }
        guard order.count > target else { return }
        var remaining = order.count
        var kept: [Key] = []
        kept.reserveCapacity(max(target, min(order.count, protectedKeys.count)))
        for key in order {
            if remaining > target && !protectedKeys.contains(key) {
                entries.removeValue(forKey: key)
                remaining -= 1
            } else {
                kept.append(key)
            }
        }
        order = kept
    }
    public mutating func removeAll() {
        entries.removeAll()
        order.removeAll()
    }
}

extension BoundedLRUState: Equatable where Value: Equatable {}
extension BoundedLRUState: Sendable where Key: Sendable, Value: Sendable {}

public enum TelemetryAnimationGate {
    public static func shouldAnimate(active: Bool = true, panelVisible: Bool, reduceMotion: Bool, staticRender: Bool) -> Bool {
        active && panelVisible && !reduceMotion && !staticRender
    }
}

public enum PolarHoverTarget: Equatable, Sendable {
    case arc(PolarArc), day(String)
    public var dayKey: String {
        switch self {
        case .arc(let a): a.dayKey
        case .day(let k): k
        }
    }
    public var arc: PolarArc? {
        if case .arc(let a) = self { return a }
        return nil
    }
    public var ledgerDayKey: String? {
        if case .day(let k) = self { return k }
        return nil
    }
}

public struct PolarChronometerInspectionState: Equatable, Sendable {
    public private(set) var scopeDayKeys: [String]
    public private(set) var hover: PolarHoverTarget?
    public private(set) var pinnedDayKey: String?
    public var hoveredArc: PolarArc? { hover?.arc }
    public var hoveredDayKey: String? { hover?.ledgerDayKey }
    public var effectiveDayKey: String? { hover?.dayKey ?? pinnedDayKey }
    public var isPinnedOnly: Bool { hover == nil && pinnedDayKey != nil }
    public var hasAnyFocus: Bool { hover != nil || pinnedDayKey != nil }

    public init(scopeDayKeys: [String] = [], hover: PolarHoverTarget? = nil, pinnedDayKey: String? = nil) {
        (self.scopeDayKeys, self.hover, self.pinnedDayKey) = (scopeDayKeys, hover, pinnedDayKey)
    }
    private func inScope(_ dayKey: String) -> Bool { scopeDayKeys.isEmpty || scopeDayKeys.contains(dayKey) }
    public mutating func setHoveredArc(_ arc: PolarArc?) {
        if let arc {
            if inScope(arc.dayKey) { hover = .arc(arc) } else if case .arc = hover { hover = nil }
        } else if case .arc = hover { hover = nil }
    }
    public mutating func setHoveredDay(_ dayKey: String, inside: Bool) {
        if inside { if inScope(dayKey) { hover = .day(dayKey) } } else if hover == .day(dayKey) { hover = nil }
    }
    @discardableResult
    public mutating func togglePin(dayKey: String) -> Bool {
        if pinnedDayKey == dayKey {
            pinnedDayKey = nil
            return false
        }
        guard inScope(dayKey) else { return false }
        pinnedDayKey = dayKey
        return true
    }
    @discardableResult
    public mutating func clearPin() -> Bool {
        guard pinnedDayKey != nil else { return false }
        pinnedDayKey = nil
        return true
    }
    @discardableResult
    public mutating func tapDial() -> Bool? {
        if let arc = hoveredArc { return togglePin(dayKey: arc.dayKey) }
        return clearPin() ? false : nil
    }
    @discardableResult
    public mutating func reconcile(dayKeys: [String], validArcs: [PolarArc]? = nil) -> Bool {
        if dayKeys != scopeDayKeys {
            (scopeDayKeys, hover, pinnedDayKey) = (dayKeys, nil, nil)
            return true
        }
        if let pin = pinnedDayKey, !dayKeys.contains(pin) { pinnedDayKey = nil }
        switch hover {
        case .arc(let a) where !dayKeys.contains(a.dayKey) || validArcs.map({ !$0.contains(a) }) == true: hover = nil
        case .day(let k) where !dayKeys.contains(k): hover = nil
        default: break
        }
        return false
    }
    public mutating func reset() { (hover, pinnedDayKey) = (nil, nil) }
}

public enum MonthElevationFocus: Equatable, Sendable {
    case day(Int), diurnalBin(Int)
    public var dayIndex: Int? {
        if case .day(let i) = self { return i }
        return nil
    }
    public var diurnalBinIndex: Int? {
        if case .diurnalBin(let i) = self { return i }
        return nil
    }
}

public struct YearContourHoverTarget: Equatable, Sendable {
    public let dayKey: String
    public let normX, normY: Double
    public var normPos: Point2D { Point2D(x: normX, y: normY) }
    public init(dayKey: String, normX: Double, normY: Double) { (self.dayKey, self.normX, self.normY) = (dayKey, normX, normY) }
}

// MARK: - v2.3.0 Cost / Tokens Inline Drill-Down State Machine

public struct CostDrillDownScope: Equatable, Hashable, Sendable {
    public let tabRawValue, periodRawValue, monthKey: String
    public init(tabRawValue: String = "", periodRawValue: String = "", monthKey: String = "") {
        (self.tabRawValue, self.periodRawValue, self.monthKey) = (tabRawValue, periodRawValue, monthKey)
    }
}

public enum CostDrillDownTarget: Equatable, Hashable, Sendable {
    case day(dateString: String, day: Int, expectedCostUSD: Double)
    case workspace(name: String, expectedCostUSD: Double)

    public var identityKey: String {
        switch self {
        case .day(let dateString, _, _): return "d:\(dateString)"
        case .workspace(let name, _): return "w:\(name)"
        }
    }

    public var expectedCostUSD: Double {
        switch self {
        case .day(_, _, let cost), .workspace(_, let cost):
            return CoreKit.nonNeg(cost)
        }
    }

    public var dayNumber: Int? {
        if case .day(_, let day, _) = self { return day }
        return nil
    }

    public var dateString: String? {
        if case .day(let dateString, _, _) = self { return dateString }
        return nil
    }

    public var workspaceName: String? {
        if case .workspace(let name, _) = self { return name }
        return nil
    }

    fileprivate var normalized: CostDrillDownTarget? {
        switch self {
        case .day(let dateString, let day, let cost):
            guard let clean = CoreKit.nonEmpty(dateString) else { return nil }
            return .day(dateString: clean, day: day, expectedCostUSD: CoreKit.nonNeg(cost))
        case .workspace(let name, let cost):
            guard let clean = CoreKit.nonEmpty(name) else { return nil }
            return .workspace(name: clean, expectedCostUSD: CoreKit.nonNeg(cost))
        }
    }
}

public enum CostDrillDownPhase: Equatable, Sendable {
    case collapsed
    case loading(target: CostDrillDownTarget, generation: Int)
    case loaded(target: CostDrillDownTarget, sessions: [SessionSummaryDigest])
    case prunedArchiveOnly(target: CostDrillDownTarget)
    case empty(target: CostDrillDownTarget)

    public var activeTarget: CostDrillDownTarget? {
        switch self {
        case .collapsed: return nil
        case .loading(let target, _),
             .loaded(let target, _),
             .prunedArchiveOnly(let target),
             .empty(let target):
            return target
        }
    }

    public var isExpanded: Bool {
        if case .collapsed = self { return false }
        return true
    }

    public var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }

    public var sessions: [SessionSummaryDigest] {
        if case .loaded(_, let sessions) = self { return sessions }
        return []
    }

    public var activeDay: Int? { activeTarget?.dayNumber }
    public var activeWorkspaceName: String? { activeTarget?.workspaceName }
}

public struct CostDrillDownState: Equatable, Sendable {
    public private(set) var scope: CostDrillDownScope
    public private(set) var phase: CostDrillDownPhase
    public private(set) var generation: Int

    public init(scope: CostDrillDownScope = CostDrillDownScope(), phase: CostDrillDownPhase = .collapsed, generation: Int = 0) {
        self.scope = scope
        self.phase = phase
        self.generation = max(0, generation)
    }

    public var isExpanded: Bool { phase.isExpanded }

    fileprivate mutating func beginLoading(_ target: CostDrillDownTarget) -> Int {
        generation += 1
        phase = .loading(target: target, generation: generation)
        return generation
    }

    fileprivate mutating func setResolvedPhase(_ nextPhase: CostDrillDownPhase) {
        phase = nextPhase
    }

    fileprivate mutating func collapseAndCancelIfLoading() {
        if case .loading = phase { generation += 1 }
        phase = .collapsed
    }

    fileprivate mutating func updateScopeAndCollapse(_ nextScope: CostDrillDownScope) {
        scope = nextScope
        collapseAndCancelIfLoading()
    }
}

public enum CostDrillDownEvent: Equatable, Sendable {
    case toggle(CostDrillDownTarget)
    case resultsLoaded(generation: Int, targetKey: String, sessions: [SessionSummaryDigest])
    case activateSession(id: String, isPlayable: Bool)
    case collapse
    case syncScope(CostDrillDownScope)
}

public enum CostDrillDownEffect: Equatable, Sendable {
    case fetchSessions(target: CostDrillDownTarget, generation: Int)
    case openReplay(missionId: String)
}

public enum CostDrillDownMachine {
    public static let maxSessions = 5

    @discardableResult
    public static func reduce(_ state: inout CostDrillDownState, event: CostDrillDownEvent) -> [CostDrillDownEffect] {
        switch event {
        case .toggle(let rawTarget):
            guard let normalized = rawTarget.normalized else { return [] }
            if state.phase.activeTarget?.identityKey == normalized.identityKey {
                state.collapseAndCancelIfLoading()
                return []
            }
            let gen = state.beginLoading(normalized)
            return [.fetchSessions(target: normalized, generation: gen)]

        case .resultsLoaded(let gen, let targetKey, let sessions):
            guard case .loading(let activeTarget, let activeGen) = state.phase,
                  gen == activeGen,
                  gen == state.generation,
                  targetKey == activeTarget.identityKey else {
                return []
            }
            if !sessions.isEmpty {
                state.setResolvedPhase(.loaded(target: activeTarget, sessions: Array(sessions.prefix(maxSessions))))
            } else if activeTarget.expectedCostUSD > 0.0001 {
                state.setResolvedPhase(.prunedArchiveOnly(target: activeTarget))
            } else {
                state.setResolvedPhase(.empty(target: activeTarget))
            }
            return []

        case .activateSession(let id, let isPlayable):
            guard isPlayable, let trimmed = CoreKit.nonEmpty(id) else { return [] }
            state.collapseAndCancelIfLoading()
            return [.openReplay(missionId: trimmed)]

        case .collapse:
            guard state.isExpanded else { return [] }
            state.collapseAndCancelIfLoading()
            return []

        case .syncScope(let nextScope):
            guard nextScope != state.scope else { return [] }
            state.updateScopeAndCollapse(nextScope)
            return []
        }
    }
}
