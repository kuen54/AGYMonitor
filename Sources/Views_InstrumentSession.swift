import SwiftUI
import AppKit

// Live Sessions Instrument Visualization: 04.1 Agent Telemetry Radar.
// Stage 2: Source-qualified SessionKey identity, O(1) radarNodeToVisibleRow hover isolation,
// delegation beacon click-to-reveal, monochrome AgentSourceIcon header, and ImageRenderer safety.

/// Per-row targeted hover publisher so switching radar hover notifies ONLY the previous and next row (O(1)).
@MainActor
final class LiveRowHoverState: ObservableObject {
    @Published private(set) var isRadarHovered: Bool

    init(isRadarHovered: Bool = false) {
        self.isRadarHovered = isRadarHovered
    }

    func setHovered(_ next: Bool) {
        guard isRadarHovered != next else { return }
        isRadarHovered = next
    }
}

@MainActor
final class SessionHoverObservable: ObservableObject {
    static let radarCursorToken = "session-radar"

    @Published private(set) var hoveredSessionKey: SessionKey? = nil
    private(set) var hoveredRowKey: LiveRowKey? = nil
    private var rowStates: [LiveRowKey: LiveRowHoverState] = [:]
    private var activeCursorToken: String? = nil

    var hoveredSessionId: String? { hoveredSessionKey?.rawId }

    func rowState(for key: LiveRowKey) -> LiveRowHoverState {
        if let existing = rowStates[key] { return existing }
        let created = LiveRowHoverState(isRadarHovered: hoveredRowKey == key)
        rowStates[key] = created
        return created
    }

    func pruneRowStates(keeping validRows: Set<LiveRowKey>) {
        guard rowStates.count > validRows.count else { return }
        rowStates = rowStates.filter { validRows.contains($0.key) || $0.key == hoveredRowKey }
    }

    private func updateHoveredRow(_ nextRow: LiveRowKey?) {
        guard hoveredRowKey != nextRow else { return }
        let oldRow = hoveredRowKey
        hoveredRowKey = nextRow
        if let oldRow { rowStates[oldRow]?.setHovered(false) }
        if let nextRow { rowStates[nextRow]?.setHovered(true) }
    }

    private func setRadarCursor(_ active: Bool) {
        if active {
            guard activeCursorToken != Self.radarCursorToken else { return }
            activeCursorToken = Self.radarCursorToken
            PointingCursorCoordinator.shared.setPointing(true, token: Self.radarCursorToken)
        } else if let tok = activeCursorToken {
            activeCursorToken = nil
            PointingCursorCoordinator.shared.setPointing(false, token: tok)
        }
    }

    /// Updates radar hover target using O(1) `nodeToVisibleRow` lookup and notifies ONLY old/new row states.
    /// Returns true iff the effective hovered `SessionKey` actually changed.
    @discardableResult
    func setRadarHover(
        _ hitKey: SessionKey?,
        interactiveKeys: Set<SessionKey>?,
        nodeToVisibleRow: [SessionKey: LiveRowKey],
        isLiveMode: Bool = true
    ) -> Bool {
        let resolvedKey: SessionKey? = {
            guard isLiveMode, let hitKey else { return nil }
            if let interactiveKeys, !interactiveKeys.contains(hitKey) { return nil }
            return hitKey
        }()
        let resolvedRow = resolvedKey.flatMap { nodeToVisibleRow[$0] }
        let wantsCursor = (resolvedKey != nil)
        if hoveredSessionKey == resolvedKey
            && hoveredRowKey == resolvedRow
            && (activeCursorToken != nil) == wantsCursor {
            return false
        }
        let keyChanged = (hoveredSessionKey != resolvedKey)
        if keyChanged { hoveredSessionKey = resolvedKey }
        updateHoveredRow(resolvedRow)
        setRadarCursor(wantsCursor)
        return keyChanged
    }

    func reconcile(interactiveKeys: Set<SessionKey>, nodeToVisibleRow: [SessionKey: LiveRowKey]) {
        guard let cur = hoveredSessionKey else {
            updateHoveredRow(nil)
            setRadarCursor(false)
            return
        }
        if !interactiveKeys.contains(cur) {
            hoveredSessionKey = nil
            updateHoveredRow(nil)
            setRadarCursor(false)
        } else {
            updateHoveredRow(nodeToVisibleRow[cur])
        }
    }

    func endHover() {
        setRadarCursor(false)
        if hoveredSessionKey != nil { hoveredSessionKey = nil }
        updateHoveredRow(nil)
    }
}

private struct RadarDerivedCacheKey: Hashable {
    let storeId: ObjectIdentifier
    let snapshotRevision: UInt64
    let interactiveKeys: Set<SessionKey>
    let doneUnseenKeys: Set<SessionKey>
    let parentsWithExitedNeedInput: Set<SessionKey>
}

private struct RadarDerivedData {
    let layout: SessionRadarLayout
    let nodesByKey: [SessionKey: RadarNode]
    let interactiveNodes: [RadarNode]
    let busyTargetsBase: [(pos: Point2D, dimmed: Bool)]
    let anyBusy: Bool
    let artHash: Int
}

@MainActor
private enum SessionRadarDerivedCache {
    private static var cache: [RadarDerivedCacheKey: RadarDerivedData] = [:]
    private static var order: [RadarDerivedCacheKey] = []
    private static let maxEntries = 16

    static func resolve(
        snapshot: LiveSessionSnapshot,
        sessionStore: SessionStore,
        interactiveKeys: Set<SessionKey>,
        parentsWithExitedNeedInput: Set<SessionKey>
    ) -> RadarDerivedData {
        if snapshot.revision > 0 {
            let key = RadarDerivedCacheKey(
                storeId: ObjectIdentifier(sessionStore),
                snapshotRevision: snapshot.revision,
                interactiveKeys: interactiveKeys,
                doneUnseenKeys: snapshot.doneUnseenKeys,
                parentsWithExitedNeedInput: parentsWithExitedNeedInput
            )
            if let hit = cache[key] { return hit }
            let computed = compute(
                snapshot: snapshot,
                interactiveKeys: interactiveKeys,
                parentsWithExitedNeedInput: parentsWithExitedNeedInput
            )
            if cache.count >= maxEntries, let oldest = order.first {
                order.removeFirst()
                cache.removeValue(forKey: oldest)
            }
            cache[key] = computed
            order.append(key)
            return computed
        }
        return compute(
            snapshot: snapshot,
            interactiveKeys: interactiveKeys,
            parentsWithExitedNeedInput: parentsWithExitedNeedInput
        )
    }

    private static func compute(
        snapshot: LiveSessionSnapshot,
        interactiveKeys: Set<SessionKey>,
        parentsWithExitedNeedInput: Set<SessionKey>
    ) -> RadarDerivedData {
        let computedLayout = InstrumentMath.buildSessionRadarLayout(sessions: snapshot.sessions, labels: snapshot.labels)
        let nodesByKey = Dictionary(computedLayout.nodes.map { ($0.sessionKey, $0) }, uniquingKeysWith: { _, l in l })
        let interactiveNodes = computedLayout.nodes.filter { interactiveKeys.contains($0.sessionKey) }
        let anyBusy = snapshot.sessions.contains { $0.status == .busy }
        let busyTargetsBase: [(pos: Point2D, dimmed: Bool)] = computedLayout.nodes.compactMap { n in
            n.session.status == .busy ? (n.pos, !interactiveKeys.contains(n.sessionKey)) : nil
        }

        var acc: UInt64 = 14695981039346656037
        for n in computedLayout.nodes {
            fnvMix(&acc, n.sessionKey.source.rawValue)
            fnvMix(&acc, n.sessionKey.rawId)
            fnvMix(&acc, n.session.pid)
            fnvMix(&acc, n.session.status.rawValue)
            fnvMix(&acc, n.session.waitReason == .needsConfirmation ? 1 : 0)
            fnvMix(&acc, n.session.waitingToolName ?? "")
            fnvMix(&acc, n.session.hasError ? 1 : 0)
            fnvMix(&acc, n.session.isStalled ? 1 : 0)
            fnvMix(&acc, n.session.effectiveBubbledUrgency.rawValue)
            fnvMix(&acc, n.parentSessionKey?.source.rawValue ?? "")
            fnvMix(&acc, n.parentSessionKey?.rawId ?? "")
            fnvMix(&acc, n.session.delegationJobId ?? "")
            fnvMix(&acc, n.session.delegationRound ?? 0)
            fnvMix(&acc, n.workspaceLabel)
            fnvMix(&acc, n.surfaceCode ?? "")
            fnvMix(&acc, Int((n.pos.x * 1000).rounded()))
            fnvMix(&acc, Int((n.pos.y * 1000).rounded()))
        }
        let sortKeys: (SessionKey, SessionKey) -> Bool = {
            $0.source.rawValue != $1.source.rawValue ? $0.source.rawValue < $1.source.rawValue : $0.rawId < $1.rawId
        }
        for k in interactiveKeys.sorted(by: sortKeys) {
            fnvMix(&acc, k.source.rawValue)
            fnvMix(&acc, k.rawId)
        }
        for k in snapshot.doneUnseenKeys.sorted(by: sortKeys) {
            fnvMix(&acc, k.source.rawValue)
            fnvMix(&acc, k.rawId)
        }
        for k in parentsWithExitedNeedInput.sorted(by: sortKeys) {
            fnvMix(&acc, "exited-input")
            fnvMix(&acc, k.source.rawValue)
            fnvMix(&acc, k.rawId)
        }
        return RadarDerivedData(
            layout: computedLayout,
            nodesByKey: nodesByKey,
            interactiveNodes: interactiveNodes,
            busyTargetsBase: busyTargetsBase,
            anyBusy: anyBusy,
            artHash: Int(truncatingIfNeeded: acc)
        )
    }
}

/// Inert lifetime box owned via `@StateObject` on `SessionTabView` (or standalone `AgentTelemetryRadarView`).
/// Never publishes on itself so outer `SessionTabView.body` and `AgentTelemetryRadarView.body`
/// (along with layout computation, FNV-1a key hashing, and static radar artwork) are never re-evaluated on hover.
@MainActor
final class SessionHoverBox: ObservableObject {
    let observable = SessionHoverObservable()
}

struct AgentTelemetryRadarView: View, Equatable {
    let sessions: [SessionInfo]
    let sessionStore: SessionStore
    let labels: [String: String]
    let doneUnseenKeys: Set<SessionKey>
    let interactiveKeys: Set<SessionKey>
    let radarNodeToVisibleRow: [SessionKey: LiveRowKey]
    let delegationByChildKey: [SessionKey: DelegationItem]
    let orphanByKey: [SessionKey: DelegationItem]
    let parentsWithExitedNeedInput: Set<SessionKey>
    let selectedSessionKey: SessionKey?
    let showSourceIcons: Bool
    let hoverObservable: SessionHoverObservable
    let onSelectRoot: (SessionInfo) -> Void
    let onSelectDelegation: (DelegationKey, SessionKey?) -> Void

    private let layout: SessionRadarLayout
    private let nodesByKey: [SessionKey: RadarNode]
    private let interactiveNodes: [RadarNode]
    private let busyTargetsBase: [(pos: Point2D, dimmed: Bool)]
    private let anyBusy: Bool
    private let artHash: Int

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @Environment(\.telemetryReduceMotion) private var reduceMotion
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled

    @MainActor
    init(
        snapshot: LiveSessionSnapshot,
        projection: LiveProjection,
        sessionStore: SessionStore,
        selectedRowKey: LiveRowKey? = nil,
        showSourceIcons: Bool = false,
        hoverObservable: SessionHoverObservable,
        onSelectRoot: @escaping (SessionInfo) -> Void,
        onSelectDelegation: @escaping (DelegationKey, SessionKey?) -> Void
    ) {
        self.sessions = snapshot.sessions
        self.sessionStore = sessionStore
        self.labels = snapshot.labels
        self.doneUnseenKeys = snapshot.doneUnseenKeys
        self.interactiveKeys = projection.radarInteractiveKeys
        self.radarNodeToVisibleRow = projection.radarNodeToVisibleRow
        self.delegationByChildKey = snapshot.resolution.itemByChildSessionKey
        self.orphanByKey = snapshot.resolution.orphanBySessionKey
        let exitedNeedInputParents = Set(
            projection.rootGroupByKey.compactMap { key, group in
                group.hasExitedNeedParentInputChild ? key : nil
            }
        )
        self.parentsWithExitedNeedInput = exitedNeedInputParents
        self.showSourceIcons = showSourceIcons
        self.hoverObservable = hoverObservable
        self.onSelectRoot = onSelectRoot
        self.onSelectDelegation = onSelectDelegation

        self.selectedSessionKey = {
            guard let row = selectedRowKey else { return nil }
            switch row {
            case .root(let sk):
                return sk
            case .delegation(let dk):
                return projection.delegationByKey[dk]?.childSessionKey ?? projection.parentKeyByRowKey[row]
            case .more(let pk):
                return pk
            }
        }()

        let derived = SessionRadarDerivedCache.resolve(
            snapshot: snapshot,
            sessionStore: sessionStore,
            interactiveKeys: projection.radarInteractiveKeys,
            parentsWithExitedNeedInput: exitedNeedInputParents
        )
        self.layout = derived.layout
        self.nodesByKey = derived.nodesByKey
        self.interactiveNodes = derived.interactiveNodes
        self.anyBusy = derived.anyBusy
        self.busyTargetsBase = derived.busyTargetsBase
        self.artHash = derived.artHash
    }

    static func == (lhs: AgentTelemetryRadarView, rhs: AgentTelemetryRadarView) -> Bool {
        lhs.sessions == rhs.sessions
            && lhs.sessionStore === rhs.sessionStore
            && lhs.labels == rhs.labels
            && lhs.doneUnseenKeys == rhs.doneUnseenKeys
            && lhs.interactiveKeys == rhs.interactiveKeys
            && lhs.radarNodeToVisibleRow == rhs.radarNodeToVisibleRow
            && lhs.delegationByChildKey == rhs.delegationByChildKey
            && lhs.orphanByKey == rhs.orphanByKey
            && lhs.parentsWithExitedNeedInput == rhs.parentsWithExitedNeedInput
            && lhs.selectedSessionKey == rhs.selectedSessionKey
            && lhs.showSourceIcons == rhs.showSourceIcons
            && lhs.hoverObservable === rhs.hoverObservable
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PlateHeaderRow(index: "04.1", title: loc("agentRadarTitle")) {
                AgentRadarTPSBadge(sessionStore: sessionStore)
                AgentRadarHeaderTrailing(
                    nodesByKey: nodesByKey,
                    delegationByChildKey: delegationByChildKey,
                    orphanByKey: orphanByKey,
                    parentsWithExitedNeedInput: parentsWithExitedNeedInput,
                    hubCount: layout.hubs.count,
                    nodeCount: layout.nodes.count,
                    showSourceIcons: showSourceIcons,
                    hoverObservable: hoverObservable
                )
            }
            .frame(height: 12)
            radarStage
                .frame(height: 152)
                .background(theme.surface.opacity(theme.isDark ? 0.88 : 0.65))
                .overlay(Rectangle().stroke(theme.hairline, lineWidth: 0.85).allowsHitTesting(false))
                .overlay(CornerReticleOverlay(color: theme.reticle.opacity(0.65), length: 6, lineWidth: 0.85))
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .onChange(of: selectedSessionKey) { nextKey in
            guard !isStaticRender, let key = nextKey, hoverObservable.hoveredSessionKey != key,
                  let m = nodesByKey[key]?.session else { return }
            CraftEngine.shared.perform(m.status == .waiting ? .radarAlertLock : .radarBeaconLock, enabled: hapticsEnabled)
        }
    }

    private var radarStage: some View {
        let animateBusy = TelemetryAnimationGate.shouldAnimate(active: anyBusy, panelVisible: isPanelVisible, reduceMotion: reduceMotion, staticRender: isStaticRender)
        let busyTargets = animateBusy ? busyTargetsBase : []
        let confirmTag = loc("badgeConfirm"), inputTag = loc("badgeInput"), doneTag = loc("badgeDone")
        let showStaticBusy = anyBusy && !animateBusy
        let artKey = TelemetryArtKey(
            "liveRadar",
            ints: [layout.nodes.count, showStaticBusy ? 1 : 0, showSourceIcons ? 1 : 0, artHash],
            strings: [confirmTag, inputTag, doneTag],
            theme: theme.cacheKey
        )
        let doneSnapshot = doneUnseenKeys

        return GeometryReader { geo in
            let (w, h) = (geo.size.width, geo.size.height)
            ZStack(alignment: .topLeading) {
                CachedTelemetryArtwork(key: artKey, width: w, height: h) {
                    radarStaticCanvas(layout: layout, confirmTag: confirmTag, inputTag: inputTag, doneTag: doneTag, showStaticBusyRing: showStaticBusy, doneUnseenKeys: doneSnapshot)
                }
                .allowsHitTesting(false)

                if !busyTargets.isEmpty {
                    TimelineView(.animation(minimumInterval: 1.0 / 12.0)) { ctx in
                        let raw = (ctx.date.timeIntervalSinceReferenceDate / 2.0).truncatingRemainder(dividingBy: 1.0)
                        let p1 = raw < 0 ? raw + 1.0 : raw, p2 = (p1 + 0.5).truncatingRemainder(dividingBy: 1.0)
                        Canvas { context, size in
                            let r1 = 5.5 + CGFloat(p1) * 9.5, r2 = 5.5 + CGFloat(p2) * 9.5
                            var prim = Path(), sec = Path(), dim = Path()
                            for t in busyTargets {
                                let c = CGPoint(x: CGFloat(t.pos.x) * size.width, y: CGFloat(t.pos.y) * size.height)
                                if t.dimmed { dim.addEllipse(in: .centered(at: c, radius: r1)) }
                                else {
                                    prim.addEllipse(in: .centered(at: c, radius: r1))
                                    sec.addEllipse(in: .centered(at: c, radius: r2))
                                }
                            }
                            context.strokeIfNonEmpty(sec, color: theme.accent.opacity((1 - p2) * 0.28), lineWidth: 0.75)
                            context.strokeIfNonEmpty(prim, color: theme.accent.opacity((1 - p1) * 0.60), lineWidth: 0.95)
                            context.strokeIfNonEmpty(dim, color: theme.accent.opacity((1 - p1) * 0.60 * 0.26), lineWidth: 0.8)
                        }
                    }
                    .allowsHitTesting(false)
                }

                AgentRadarActiveOverlay(
                    nodesByKey: nodesByKey,
                    selectedSessionKey: selectedSessionKey,
                    hoverObservable: hoverObservable
                )
                .allowsHitTesting(false)

                if !isStaticRender {
                    AgentRadarHitLayer(
                        width: w,
                        height: h,
                        interactiveNodes: interactiveNodes,
                        interactiveKeys: interactiveKeys,
                        radarNodeToVisibleRow: radarNodeToVisibleRow,
                        delegationByChildKey: delegationByChildKey,
                        hoverObservable: hoverObservable,
                        onSelectRoot: onSelectRoot,
                        onSelectDelegation: onSelectDelegation
                    )
                }
            }
        }
    }

    private func radarStaticCanvas(
        layout: SessionRadarLayout, confirmTag: String, inputTag: String, doneTag: String,
        showStaticBusyRing: Bool, doneUnseenKeys: Set<SessionKey>
    ) -> some View {
        Canvas { context, size in
            var ctx = context
            drawRadarStatic(in: &ctx, size: size, layout: layout, confirmTag: confirmTag, inputTag: inputTag, doneTag: doneTag, showStaticBusyRing: showStaticBusyRing, doneUnseenKeys: doneUnseenKeys)
        }
    }

    private func drawRadarStatic(
        in ctx: inout GraphicsContext, size: CGSize, layout: SessionRadarLayout,
        confirmTag: String, inputTag: String, doneTag: String,
        showStaticBusyRing: Bool, doneUnseenKeys: Set<SessionKey>
    ) {
        guard size.width > 20, size.height > 20 else { return }
        let (cw, ch) = (size.width, size.height), center = CGPoint(x: cw * 0.5, y: ch * 0.5)
        let bounds = CGRect(x: 2, y: 2, width: cw - 4, height: ch - 4)
        func pt(_ p: Point2D) -> CGPoint { CGPoint(x: CGFloat(p.x) * cw, y: CGFloat(p.y) * ch) }

        var occupied = drawRadarBackdrop(in: &ctx, size: size, ringRadii: [26, 52, 78], theme: theme, includeMistAndShimmer: true, compassFourColor: true)

        if layout.hubs.count >= 2 {
            var mesh = Path()
            let pts = layout.hubs.map { pt($0.pos) }
            if pts.count <= 4 {
                for i in 0..<pts.count { for j in (i + 1)..<pts.count { mesh.addSegment(pts[i], pts[j]) } }
            } else {
                var seen = Set<Int>()
                for i in 0..<pts.count {
                    let next = (i + 1) % pts.count
                    if seen.insert(min(i, next) * 64 + max(i, next)).inserted { mesh.addSegment(pts[i], pts[next]) }
                    if let bestJ = (0..<pts.count).filter({ $0 != i && $0 != next })
                        .min(by: { hypot(pts[i].x - pts[$0].x, pts[i].y - pts[$0].y) < hypot(pts[i].x - pts[$1].x, pts[i].y - pts[$1].y) }),
                       seen.insert(min(i, bestJ) * 64 + max(i, bestJ)).inserted {
                        mesh.addSegment(pts[i], pts[bestJ])
                    }
                }
            }
            ctx.strokeIfNonEmpty(mesh, color: theme.hairlineStrong.opacity(theme.isDark ? 0.34 : 0.25), lineWidth: 0.5, dash: [2, 3.5])
        }

        var normV = Path(), dimV = Path(), waitV = Path(), waitDimV = Path(), swarm = Path(), swarmDim = Path()
        for node in layout.nodes {
            let np = pt(node.pos), hp = pt(node.hubPos), dim = !interactiveKeys.contains(node.sessionKey)
            if node.session.status == .waiting { if dim { waitDimV.addSegment(hp, np) } else { waitV.addSegment(hp, np) } }
            else { if dim { dimV.addSegment(hp, np) } else { normV.addSegment(hp, np) } }
            if let parent = node.parentNodePos { if dim { swarmDim.addSegment(pt(parent), np) } else { swarm.addSegment(pt(parent), np) } }
            occupied.append(.centered(at: np, radius: node.session.status == .waiting ? 12.5 : 8.5))
        }
        ctx.strokeIfNonEmpty(dimV, color: theme.hairlineStrong.opacity(0.22), lineWidth: 0.7)
        ctx.strokeIfNonEmpty(normV, color: theme.hairlineStrong.opacity(0.76), lineWidth: 0.75)
        ctx.strokeIfNonEmpty(waitDimV, color: theme.signalAmber.opacity(0.20), lineWidth: 0.7)
        ctx.strokeIfNonEmpty(waitV, color: theme.signalAmber.opacity(0.58), lineWidth: 0.8)
        ctx.strokeIfNonEmpty(swarmDim, color: theme.accent.opacity(0.20), lineWidth: 0.85, dash: [3, 2])
        ctx.strokeIfNonEmpty(swarm, color: theme.accent.opacity(0.75), lineWidth: 0.95, dash: [3, 2])

        var hubDiamonds = Path()
        for hub in layout.hubs {
            let hp = pt(hub.pos)
            hubDiamonds.addDiamond(at: hp, radius: 3.8)
            occupied.append(.centered(at: hp, radius: 6))
        }
        if !hubDiamonds.isEmpty {
            ctx.fill(hubDiamonds, with: .color(theme.canvas))
            ctx.stroke(hubDiamonds, with: .color(theme.inkSecondary), lineWidth: 0.95)
        }
        for hub in layout.hubs {
            let hp = pt(hub.pos), lbl = hub.label.uppercased(), hw = min(cw * 0.38, CGFloat(lbl.count) * 5.5 + 8)
            let lx = min(max(hp.x, 8 + hw * 0.5), cw - 8 - hw * 0.5), nearM = abs(lx - center.x) < (hw * 0.5 + 16)
            let ly = hp.y > ch * 0.54 ? min(nearM ? ch - 18 : ch - 9, hp.y + 11.5) : max(nearM ? 18 : 9, hp.y - 11.5)
            let hr = CGRect(x: lx - hw * 0.5, y: ly - 5.5, width: hw, height: 11)
            ctx.fillRect(hr, color: theme.surface.opacity(0.86))
            ctx.drawMono(lbl, size: 7.5, weight: .medium, color: theme.inkSecondary, at: CGPoint(x: lx, y: ly), tracking: 0.8)
            occupied.append(hr.insetBy(dx: -2, dy: -1.5))
        }

        func prio(_ n: RadarNode) -> Int {
            n.session.status == .waiting ? 0 : (n.session.status == .busy ? 1 : (doneUnseenKeys.contains(n.sessionKey) ? 2 : 3))
        }
        for node in layout.nodes.sorted(by: { prio($0) < prio($1) }) {
            let np = pt(node.pos), hp = pt(node.hubPos), isDone = doneUnseenKeys.contains(node.sessionKey)
            let isDim = !interactiveKeys.contains(node.sessionKey), alpha: Double = isDim ? 0.26 : 1.0
            let coordStr = String(format: "X%.2f Y%.2f", node.pos.x, node.pos.y)
            let roundTag: String? = {
                if let item = delegationByChildKey[node.sessionKey] { return "R\(item.round)" }
                if let r = node.session.delegationRound { return "R\(r)" }
                return nil
            }()

            switch node.session.status {
            case .waiting:
                let amb = theme.signalAmber.opacity(alpha)
                drawOpticalBeaconHalo(in: &ctx, at: np, color: theme.signalAmber, alpha: alpha, isDim: isDim, shimmerSpan: 24, crossAlpha: 0.42, bounds: bounds)
                ctx.strokeReticle(at: np, radius: 11.5, arm: 3.8, color: amb.opacity(0.32), lineWidth: 0.75)
                ctx.strokeReticle(at: np, radius: 7.0, arm: 3.0, color: amb, lineWidth: 0.9)
                ctx.fillDiamond(at: np, radius: 3.2, color: amb)
                if theme.isDark && !isDim { ctx.fillCircle(at: np, radius: 1, color: theme.inkPrimary.opacity(0.88)) }
                if !isDim {
                    let baseTag = node.session.waitingToolName.map { "WAIT · \(LiveWaitingToolGate.abbreviateToolName($0))" }
                        ?? (node.session.waitReason == .needsConfirmation ? confirmTag : inputTag)
                    let tag = roundTag.map { "\($0) · \(baseTag)" } ?? baseTag
                    let pillW = max(36, CGFloat(tag.count) * 4.8 + 10)
                    let pl = placeRadarLabelBox(near: np, awayFrom: hp, boxSize: CGSize(width: max(pillW, 48), height: 21), reticleGap: 14, bounds: size, occupied: occupied)
                    occupied.append(pl.rect.insetBy(dx: -2, dy: -1.5))
                    drawRadarLeaderLine(in: &ctx, from: np, to: pl.rect, reticleRadius: 11.5, color: amb.opacity(0.72), lineWidth: 0.75, allowVerticalAnchor: false)
                    ctx.fillRect(pl.rect.insetBy(dx: -1.5, dy: -1), color: theme.surface.opacity(0.84))
                    let pillR = CGRect(x: pl.alignRight ? pl.rect.maxX - pillW : pl.rect.minX, y: pl.rect.minY, width: pillW, height: 11)
                    ctx.fillRect(pillR, color: theme.signalAmber.opacity(theme.isDark ? 0.12 : 0.10))
                    ctx.strokeRect(pillR, color: theme.signalAmber.opacity(0.65), lineWidth: 0.75)
                    ctx.drawMono(tag, size: 6.5, weight: .semibold, color: theme.signalAmber, at: CGPoint(x: pillR.midX, y: pillR.midY), tracking: 0.4)
                    ctx.drawMono(coordStr, size: 6.5, color: theme.inkMuted, at: CGPoint(x: pl.alignRight ? pl.rect.maxX : pl.rect.minX, y: pl.rect.minY + 16.5),
                                 anchor: pl.alignRight ? .trailing : .leading)
                }
            case .busy:
                let hasExitedNeedInput = parentsWithExitedNeedInput.contains(node.sessionKey)
                let stalled = node.session.isStalled || node.session.effectiveBubbledUrgency == .stalled
                let errBubbled = node.session.hasError || node.session.effectiveBubbledUrgency == .error
                let baseCol = errBubbled ? theme.signalRed : (stalled ? theme.signalAmber : theme.accent)
                let c = baseCol.opacity(alpha)
                drawOpticalBeaconHalo(in: &ctx, at: np, color: baseCol, alpha: alpha, isDim: isDim, shimmerSpan: 22, crossAlpha: 0.36, bounds: bounds)
                ctx.strokeCircle(at: np, radius: 5.4, color: c.opacity(0.50), lineWidth: 0.6)
                ctx.fillCircle(at: np, radius: 2.7, color: c)
                if theme.isDark && !isDim { ctx.fillCircle(at: np, radius: 1, color: theme.inkPrimary.opacity(0.92)) }
                if showStaticBusyRing { ctx.strokeCircle(at: np, radius: 8.2, color: baseCol.opacity(0.38 * alpha), lineWidth: 0.85) }
                if hasExitedNeedInput {
                    drawParentExitedNeedInputCue(in: &ctx, at: np, alpha: alpha)
                }
                if !isDim {
                    let statusTag: String = {
                        if errBubbled { return roundTag.map { "\($0) · ERR" } ?? "ERR" }
                        if stalled { return roundTag.map { "\($0) · STALLED" } ?? "STALLED" }
                        if hasExitedNeedInput {
                            let base = node.session.pid > 0 ? "PID·\(node.session.pid)" : "RUN"
                            return "\(base) · \(inputTag)"
                        }
                        if let r = roundTag { return "\(r) · RUN" }
                        return node.session.pid > 0 ? "PID·\(node.session.pid)" : "RUN"
                    }()
                    let pl = placeRadarLabelBox(near: np, awayFrom: hp, boxSize: CGSize(width: max(48, CGFloat(statusTag.count) * 4.4 + 4), height: 17.5),
                                                reticleGap: hasExitedNeedInput ? 13.5 : 11.5, bounds: size, occupied: occupied)
                    occupied.append(pl.rect.insetBy(dx: -2, dy: -1.5))
                    drawRadarLeaderLine(in: &ctx, from: np, to: pl.rect, reticleRadius: hasExitedNeedInput ? 10.5 : 6.5, color: (hasExitedNeedInput && !errBubbled ? theme.signalAmber : baseCol).opacity(0.55), lineWidth: 0.65, allowVerticalAnchor: false)
                    let labelColor = errBubbled ? theme.signalRed : ((stalled || hasExitedNeedInput) ? theme.signalAmber : theme.inkPrimary.opacity(0.92))
                    drawTextLabel(in: &ctx, pl: pl, top: (statusTag, 6.8, labelColor), bottom: (coordStr, 6.5, theme.inkMuted, 13))
                }
            case .idle, .shell, .unknown:
                let hasExitedNeedInput = parentsWithExitedNeedInput.contains(node.sessionKey)
                let isErr = node.session.hasError || node.session.effectiveBubbledUrgency == .error
                if isErr {
                    let r = theme.signalRed.opacity(alpha)
                    ctx.strokeCircle(at: np, radius: 4.8, color: r.opacity(0.68), lineWidth: 0.85)
                    ctx.fillCircle(at: np, radius: 2.2, color: r)
                } else if isDone {
                    let g = theme.signalGreen.opacity(alpha)
                    ctx.strokeCircle(at: np, radius: 4.8, color: g.opacity(0.68), lineWidth: 0.85)
                    ctx.fillCircle(at: np, radius: 2.2, color: g)
                } else {
                    let sb = (theme.isMultiColorSpectrum ? theme.inkSecondary : theme.accentSecondary).opacity((theme.isDark ? 0.78 : 0.72) * alpha)
                    var cr = Path()
                    cr.addCross(at: np, arm: 3.2)
                    ctx.stroke(cr, with: .color(sb), lineWidth: 0.95)
                    ctx.strokeCircle(at: np, radius: 2.1, color: sb.opacity(0.75), lineWidth: 0.7)
                }
                if hasExitedNeedInput {
                    drawParentExitedNeedInputCue(in: &ctx, at: np, alpha: alpha)
                }
                if !isDim {
                    let tagStr: String = {
                        if isErr { return roundTag.map { "\($0)·ERR" } ?? (node.surfaceCode.map { "\($0)·ERR" } ?? "ERR") }
                        if hasExitedNeedInput { return node.surfaceCode.map { "\($0)·\(inputTag)" } ?? inputTag }
                        if isDone { return node.surfaceCode.map { "\($0)·\(doneTag)" } ?? doneTag }
                        if let r = roundTag { return r }
                        return node.surfaceCode ?? "IDLE"
                    }()
                    let compW = max(24, CGFloat(tagStr.count) * 4.5 + 4)
                    let two = placeRadarLabelBox(near: np, awayFrom: hp, boxSize: CGSize(width: max(compW, 46), height: 16.5), reticleGap: hasExitedNeedInput ? 12.0 : 9.5, bounds: size, occupied: occupied)
                    let useTwo = two.overlapArea < 18
                    let pl = useTwo ? two : placeRadarLabelBox(near: np, awayFrom: hp, boxSize: CGSize(width: compW, height: 9.5), reticleGap: hasExitedNeedInput ? 11.0 : 8.5, bounds: size, occupied: occupied)
                    occupied.append(pl.rect.insetBy(dx: -1.5, dy: -1))
                    drawTextLabel(in: &ctx, pl: pl, top: (tagStr, 6.5, isErr ? theme.signalRed : (hasExitedNeedInput ? theme.signalAmber : (isDone ? theme.signalGreen : theme.inkSecondary))),
                                  bottom: useTwo ? (coordStr, 6.2, theme.inkMuted.opacity(0.85), 12.2) : nil)
                }
            }
        }
    }

    private func drawTextLabel(
        in ctx: inout GraphicsContext, pl: RadarLabelPlacement,
        top: (String, CGFloat, Color), bottom: (String, CGFloat, Color, CGFloat)?
    ) {
        ctx.fillRect(pl.rect.insetBy(dx: -1.5, dy: -0.9), color: theme.surface.opacity(0.84))
        let tx = pl.alignRight ? pl.rect.maxX : pl.rect.minX, anc: UnitPoint = pl.alignRight ? .trailing : .leading
        ctx.drawMono(top.0, size: top.1, weight: .medium, color: top.2, at: CGPoint(x: tx, y: pl.rect.minY + 4.5), anchor: anc)
        if let b = bottom { ctx.drawMono(b.0, size: b.1, color: b.2, at: CGPoint(x: tx, y: pl.rect.minY + b.3), anchor: anc) }
    }

    private func drawParentExitedNeedInputCue(in ctx: inout GraphicsContext, at np: CGPoint, alpha: Double) {
        let amb = theme.signalAmber.opacity(alpha)
        var ring = Path()
        ring.addEllipse(in: .centered(at: np, radius: 9.8))
        ctx.strokeIfNonEmpty(ring, color: amb.opacity(0.82), lineWidth: 0.95, dash: [3, 2])
        let badgeCenter = CGPoint(x: np.x + 7.2, y: np.y - 7.2)
        ctx.fillDiamond(at: badgeCenter, radius: 2.6, color: amb)
        if theme.isDark {
            ctx.fillCircle(at: badgeCenter, radius: 0.85, color: theme.canvas.opacity(alpha))
        }
    }

    private func drawOpticalBeaconHalo(
        in ctx: inout GraphicsContext, at np: CGPoint, color: Color, alpha: Double,
        isDim: Bool, shimmerSpan: CGFloat, crossAlpha: Double, bounds: CGRect
    ) {
        for (r, a) in [(CGFloat(15.0), (theme.isDark ? 0.115 : 0.055) * alpha), (9.5, (theme.isDark ? 0.21 : 0.10) * alpha), (5.3, (theme.isDark ? 0.32 : 0.20) * alpha)] {
            ctx.fillCircle(at: np, radius: r, color: color.opacity(a))
        }
        if theme.isDark && !isDim {
            ctx.strokeLine(CGPoint(x: max(4, np.x - shimmerSpan), y: np.y), CGPoint(x: min(bounds.maxX - 2, np.x + shimmerSpan), y: np.y), color: color.opacity(0.21), lineWidth: 0.5)
        }
        var ch = Path()
        ch.addCrosshair(at: np, inner: 5.0, outer: 14.0, in: bounds)
        ctx.stroke(ch, with: .color(color.opacity(crossAlpha * alpha)), lineWidth: 0.6)
    }
}

// MARK: - Isolated Narrow Radar Subviews (Zero Outer-Body Hover Invalidation)

private struct AgentRadarTPSBadge: View {
    @ObservedObject var sessionStore: SessionStore
    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender

    var body: some View {
        let tps = sessionStore.liveTPS
        if tps.isWorking {
            let content = HStack(spacing: 4) {
                TPSSparklineCanvas(
                    samples: tps.sparkline,
                    accent: theme.accent,
                    baselineColor: theme.hairline.opacity(theme.isDark ? 0.72 : 0.60),
                    isDark: theme.isDark
                )
                .equatable().frame(width: 36, height: 12)
                monoText(
                    tps.isPrefillThinking ? "THINK" : LiveTPSTracker.formatCompactTPS(tps.currentTPS),
                    8, weight: .semibold, color: theme.accent, tabular: true
                )
            }
            .fixedSize()
            if isStaticRender { content } else { content.help(liveTPSTooltip(tps)) }
            Rectangle().fill(theme.hairlineStrong.opacity(0.75)).frame(width: 0.75, height: 8)
        }
    }

    private func liveTPSTooltip(_ s: LiveTPSSnapshot) -> String {
        let cur = s.isPrefillThinking ? "THINK" : LiveTPSTracker.formatCompactTPS(s.currentTPS)
        let peak = LiveTPSTracker.formatCompactTPS(s.peakTPS)
        var parts = [loc("liveTpsHelp"), s.peakTPS >= 0.5 ? "\(cur) (\(loc("peakTag")) \(peak))" : cur]
        if s.thinkingSessionCount > 0 {
            parts.append(s.thinkingSessionCount == 1 ? "THINK" : "THINK ×\(s.thinkingSessionCount)")
        }
        if s.activeSubagentCount > 0 {
            parts.append(s.activeSubagentCount == 1 ? loc("liveTpsSubagentSuffixOne") : String(format: loc("liveTpsSubagentSuffixFmt"), s.activeSubagentCount))
        }
        return parts.joined(separator: " · ")
    }
}

private func radarNodeAccentColor(for session: SessionInfo, theme: AGYTheme) -> Color {
    if session.hasError || session.effectiveBubbledUrgency == .error {
        return theme.signalRed
    }
    if session.status == .waiting || session.isStalled
        || session.effectiveBubbledUrgency == .stalled
        || session.effectiveBubbledUrgency == .waiting {
        return theme.signalAmber
    }
    return theme.accent
}

private struct AgentRadarHeaderTrailing: View {
    let nodesByKey: [SessionKey: RadarNode]
    let delegationByChildKey: [SessionKey: DelegationItem]
    let orphanByKey: [SessionKey: DelegationItem]
    let parentsWithExitedNeedInput: Set<SessionKey>
    let hubCount: Int
    let nodeCount: Int
    let showSourceIcons: Bool
    @ObservedObject var hoverObservable: SessionHoverObservable

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender

    var body: some View {
        let hKey: SessionKey? = isStaticRender ? nil : hoverObservable.hoveredSessionKey
        Group {
            if let hKey, let node = nodesByKey[hKey] {
                let hasExitedNeedInput = parentsWithExitedNeedInput.contains(hKey)
                let baseTint = radarNodeAccentColor(for: node.session, theme: theme)
                let tint = (hasExitedNeedInput && !node.session.hasError && node.session.effectiveBubbledUrgency != .error) ? theme.signalAmber : baseTint
                let delItem = delegationByChildKey[hKey] ?? orphanByKey[hKey]
                let showIcon = showSourceIcons || node.session.source != .antigravity || delItem != nil
                let label: String = {
                    if let delItem {
                        let task = delItem.title ?? delItem.liveActivity ?? node.workspaceLabel
                        return "R\(delItem.round) · \(task)"
                    }
                    let pidPrefix = node.session.pid > 0 ? "PID \(node.session.pid) · " : ""
                    let inputSuffix = hasExitedNeedInput ? " · \(loc("badgeInput"))" : ""
                    return "\(pidPrefix)\(node.workspaceLabel.uppercased())\(node.surfaceCode.map { " · \($0)" } ?? "")\(inputSuffix) ↗"
                }()
                HStack(spacing: 4) {
                    if showIcon {
                        AgentSourceIcon(source: node.session.source, size: 11, color: theme.inkPrimary)
                            .equatable()
                    }
                    monoText(label, 8, weight: .semibold, color: tint, tabular: true)
                        .lineLimit(1).truncationMode(.tail)
                }
            } else {
                monoText(
                    String(format: "%02d HUBS · %02d NODES", hubCount, nodeCount),
                    8, color: theme.inkMuted, tabular: true
                )
                .fixedSize()
            }
        }
        .frame(height: 12)
    }
}

private struct AgentRadarActiveOverlay: View {
    let nodesByKey: [SessionKey: RadarNode]
    let selectedSessionKey: SessionKey?
    @ObservedObject var hoverObservable: SessionHoverObservable

    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender

    var body: some View {
        let hoveredKey: SessionKey? = isStaticRender ? nil : hoverObservable.hoveredSessionKey
        if let activeKey = hoveredKey ?? selectedSessionKey, let node = nodesByKey[activeKey] {
            Canvas { ctx, size in
                let np = CGPoint(x: CGFloat(node.pos.x) * size.width, y: CGFloat(node.pos.y) * size.height)
                let hp = CGPoint(x: CGFloat(node.hubPos.x) * size.width, y: CGFloat(node.hubPos.y) * size.height)
                let isUrgent = node.session.status == .waiting || node.session.hasError || node.session.isStalled || node.session.effectiveBubbledUrgency != .none
                let col = radarNodeAccentColor(for: node.session, theme: theme)
                let lockR: CGFloat = isUrgent ? 13.5 : 10.5
                if theme.isDark { ctx.strokeLine(CGPoint(x: 4, y: np.y), CGPoint(x: size.width - 4, y: np.y), color: col.opacity(0.18), lineWidth: 0.5) }
                ctx.fillCircle(at: np, radius: lockR + 5.0, color: col.opacity(theme.isDark ? 0.11 : 0.055))
                ctx.fillCircle(at: np, radius: lockR + 1.5, color: col.opacity(theme.isDark ? 0.16 : 0.08))
                ctx.strokeLine(hp, np, color: col.opacity(0.88), lineWidth: 1.1)
                var hairs = Path()
                hairs.addCrosshair(at: np, inner: lockR + 1.5, outer: lockR + 14.0, in: CGRect(x: 2, y: 2, width: size.width - 4, height: size.height - 4))
                ctx.stroke(hairs, with: .color(col.opacity(0.60)), lineWidth: 0.65)
                ctx.strokeReticle(at: np, radius: lockR, arm: 3.8, color: col, lineWidth: 0.95)
            }
        }
    }
}

private struct AgentRadarHitLayer: View {
    let width: CGFloat
    let height: CGFloat
    let interactiveNodes: [RadarNode]
    let interactiveKeys: Set<SessionKey>
    let radarNodeToVisibleRow: [SessionKey: LiveRowKey]
    let delegationByChildKey: [SessionKey: DelegationItem]
    let hoverObservable: SessionHoverObservable
    let onSelectRoot: (SessionInfo) -> Void
    let onSelectDelegation: (DelegationKey, SessionKey?) -> Void

    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled

    var body: some View {
        Color.clear.frame(width: width, height: height).contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .local) { phase in
                if case .active(let pt) = phase {
                    let hit = InstrumentMath.hitTestRadarNode(
                        x: Double(pt.x), y: Double(pt.y),
                        width: Double(width), height: Double(height),
                        nodes: interactiveNodes, maxRadius: 20
                    )
                    let changed = hoverObservable.setRadarHover(
                        hit?.sessionKey,
                        interactiveKeys: interactiveKeys,
                        nodeToVisibleRow: radarNodeToVisibleRow
                    )
                    if changed, let hit {
                        CraftEngine.shared.perform(hit.session.status == .waiting ? .radarAlertLock : .radarBeaconLock, enabled: hapticsEnabled && !isStaticRender)
                    }
                } else {
                    hoverObservable.endHover()
                }
            }
            .onTapGesture(coordinateSpace: .local) { pt in
                guard let hit = InstrumentMath.hitTestRadarNode(
                    x: Double(pt.x), y: Double(pt.y),
                    width: Double(width), height: Double(height),
                    nodes: interactiveNodes, maxRadius: 20
                ) else { return }
                CraftEngine.shared.perform(.radarJumpEngage, enabled: hapticsEnabled && !isStaticRender)
                // P0-07: Only parented children live in `delegationByChildKey`; authorized orphans route strictly to root!
                if let delItem = delegationByChildKey[hit.sessionKey], delItem.parentSessionKey != nil {
                    onSelectDelegation(delItem.key, delItem.parentSessionKey)
                } else {
                    onSelectRoot(hit.session)
                }
            }
            .onChange(of: interactiveKeys) { nextKeys in
                hoverObservable.reconcile(interactiveKeys: nextKeys, nodeToVisibleRow: radarNodeToVisibleRow)
            }
            .onChange(of: radarNodeToVisibleRow) { nextMap in
                hoverObservable.reconcile(interactiveKeys: interactiveKeys, nodeToVisibleRow: nextMap)
            }
            .onChange(of: isPanelVisible) { visible in
                if !visible { hoverObservable.endHover() }
            }
            .onDisappear {
                hoverObservable.endHover()
            }
    }
}
