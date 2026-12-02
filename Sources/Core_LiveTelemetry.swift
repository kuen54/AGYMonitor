import Foundation

// MARK: - Live Session Telemetry (Context Window & Output TPS) — pure core

public enum ContextPressureLevel: String, Codable, Equatable, Sendable { case nominal, warning, critical }

public enum ContextWindowCatalog {
    public static func windowTokens(for rawModel: String) -> Int {
        guard !rawModel.isEmpty else { return 128_000 }
        let l = rawModel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if l.isEmpty { return 128_000 }
        if l.contains("claude") || l.contains("opus") || l.contains("sonnet") || l.contains("haiku") {
            return l.contains("1m") ? 1_000_000 : 200_000
        }
        if l.contains("carbon") || l.contains("argon") || l.contains("neon") || l.contains("hydrogen")
            || l.contains("flash") || l.contains("gemini") || l.contains("orchestrator") { return 1_000_000 }
        return 128_000
    }
}

public struct SessionContextSnapshot: Equatable, Sendable {
    public let modelId: String, modelClass: ModelClass, usedTokens: Int, windowTokens: Int, cacheHitRatio: Double?
    public var remainingTokens: Int { max(0, windowTokens - usedTokens) }
    public var remainingRatio: Double { min(1.0, max(0.0, Double(remainingTokens) / Double(max(1, windowTokens)))) }
    public var remainingPercent: Int { min(100, max(0, Int((remainingRatio * 100.0).rounded()))) }
    public var pressureLevel: ContextPressureLevel { let r = remainingRatio; return r < 0.10 ? .critical : (r < 0.25 ? .warning : .nominal) }
    public var needsCompactHint: Bool { pressureLevel == .critical }
    public init(modelId: String, modelClass: ModelClass, usedTokens: Int, windowTokens: Int, cacheHitRatio: Double? = nil) {
        self.modelId = modelId; self.modelClass = modelClass; self.usedTokens = max(0, usedTokens); self.windowTokens = max(1, windowTokens)
        self.cacheHitRatio = (cacheHitRatio?.isFinite == true) ? min(1.0, max(0.0, cacheHitRatio!)) : nil
    }
    public static func make(model: String, usedTokens: Int, cacheHitRatio: Double? = nil) -> SessionContextSnapshot {
        let t = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return SessionContextSnapshot(modelId: t, modelClass: ModelClass.classify(t), usedTokens: usedTokens,
                                      windowTokens: ContextWindowCatalog.windowTokens(for: t), cacheHitRatio: cacheHitRatio)
    }
}

public struct OutputTokenSample: Equatable, Sendable {
    public let stepIndex: Int, timestamp: Double, outputTokens: Int, durationSeconds: Double?
    public init(stepIndex: Int, timestamp: Double, outputTokens: Int, durationSeconds: Double? = nil) {
        self.stepIndex = stepIndex; self.timestamp = timestamp; self.outputTokens = max(0, outputTokens)
        self.durationSeconds = (durationSeconds?.isFinite == true && durationSeconds! > 0) ? durationSeconds : nil
    }
}

public struct LiveGeneratingStep: Equatable, Sendable {
    public let stepIndex: Int, startedAt: Double, streamStartedAt: Double?, streamedBytes: Int, modelHint: String?, lastObservedActivityAt: Double?
    public init(stepIndex: Int, startedAt: Double, streamStartedAt: Double? = nil, streamedBytes: Int = 0, modelHint: String? = nil, lastObservedActivityAt: Double? = nil) {
        self.stepIndex = stepIndex; self.startedAt = startedAt; self.streamStartedAt = streamStartedAt; self.streamedBytes = max(0, streamedBytes)
        let t = modelHint?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.modelHint = (t?.isEmpty == true) ? nil : t; self.lastObservedActivityAt = lastObservedActivityAt
    }
}

public struct ConversationDBStepRow: Equatable, Sendable {
    public let stepIndex: Int, status: Int, metadata: Data, stepPayload: Data?
    public init(stepIndex: Int, status: Int, metadata: Data, stepPayload: Data? = nil) {
        self.stepIndex = stepIndex; self.status = status; self.metadata = metadata; self.stepPayload = stepPayload
    }
}

public struct ConversationDBTelemetry: Equatable, Sendable {
    public let completedSamples: [OutputTokenSample], activeGeneratingStep: LiveGeneratingStep?, lastObservedActivityAt: Double?
    public static let empty = ConversationDBTelemetry(completedSamples: [])
    public init(completedSamples: [OutputTokenSample], activeGeneratingStep: LiveGeneratingStep? = nil, lastObservedActivityAt: Double? = nil) {
        self.completedSamples = completedSamples; self.activeGeneratingStep = activeGeneratingStep; self.lastObservedActivityAt = lastObservedActivityAt
    }
}

public enum ConversationDBStepDecoder {
    public static let generatingStatusCode = 8, maxPlausibleStreamTPS = 450.0, maxValidStepDurationSeconds = 3600.0
    private static let maxValidEpochSeconds: Int64 = 4_102_444_800

    private struct ParsedMetadata {
        var createdAt: Double? = nil, streamStartedAt: Double? = nil, transitionGeneratingAt: Double? = nil
        var completedAt: Double? = nil, completedAtFallback: Double? = nil
        var inputTokens = 0, outputTokens = 0, cacheReadTokens = 0, thinkingTokens = 0, responseTokens = 0
        var effectiveStreamStartedAt: Double? { streamStartedAt ?? transitionGeneratingAt }
        var effectiveCompletedAt: Double? { completedAt ?? completedAtFallback }
        var effectiveOutputTokens: Int { outputTokens > 0 ? outputTokens : ConversationDBStepDecoder.satAdd(thinkingTokens, responseTokens) }
    }

    public static func decode(rows: [ConversationDBStepRow], modelHint: String? = nil, lastObservedActivityAt: Double? = nil) -> ConversationDBTelemetry {
        guard !rows.isEmpty else { return ConversationDBTelemetry(completedSamples: [], activeGeneratingStep: nil, lastObservedActivityAt: lastObservedActivityAt) }
        var samples: [OutputTokenSample] = []; samples.reserveCapacity(min(rows.count, 16))
        var activeGen: LiveGeneratingStep? = nil, isSorted = true

        for row in rows {
            let meta = parseMetadata(row.metadata)
            if row.status == Self.generatingStatusCode {
                if let startAt = meta.createdAt ?? meta.effectiveStreamStartedAt ?? lastObservedActivityAt, startAt.isFinite, startAt > 0 {
                    let cand = LiveGeneratingStep(stepIndex: row.stepIndex, startedAt: startAt, streamStartedAt: meta.effectiveStreamStartedAt,
                                                  streamedBytes: row.stepPayload.map(parseStreamedBytes) ?? 0,
                                                  modelHint: modelHint, lastObservedActivityAt: lastObservedActivityAt)
                    if activeGen == nil || cand.stepIndex >= activeGen!.stepIndex { activeGen = cand }
                }
                continue
            }
            let outTok = meta.effectiveOutputTokens; guard outTok > 0 else { continue }
            let sample: OutputTokenSample
            if let compAt = meta.effectiveCompletedAt, compAt.isFinite, compAt > 0 {
                let dTot: Double? = meta.createdAt.flatMap { let d = compAt - $0; return (d.isFinite && d > 0 && d <= Self.maxValidStepDurationSeconds) ? d : nil }
                let dStr: Double? = meta.effectiveStreamStartedAt.flatMap { s in
                    if let c = meta.createdAt, s < c { return nil }
                    let d = compAt - s; return (d.isFinite && d > 0 && d <= Self.maxValidStepDurationSeconds) ? d : nil
                }
                let dur: Double
                if let ds = dStr, ds >= 1.0, (Double(outTok) / ds) <= Self.maxPlausibleStreamTPS { dur = ds }
                else if let dt = dTot, dt >= 1.0 { dur = dt }
                else { dur = max(1.0, dTot ?? dStr ?? 1.0) }
                sample = OutputTokenSample(stepIndex: row.stepIndex, timestamp: compAt, outputTokens: outTok, durationSeconds: dur)
            } else if let createdAt = meta.createdAt, createdAt.isFinite, createdAt > 0 {
                sample = OutputTokenSample(stepIndex: row.stepIndex, timestamp: createdAt, outputTokens: outTok, durationSeconds: nil)
            } else { continue }

            if let last = samples.last, row.stepIndex > last.stepIndex { samples.append(sample) }
            else if let idx = samples.firstIndex(where: { $0.stepIndex == row.stepIndex }) { samples[idx] = sample }
            else { if !samples.isEmpty { isSorted = false }; samples.append(sample) }
        }
        if !isSorted && samples.count > 1 { samples.sort { $0.stepIndex != $1.stepIndex ? $0.stepIndex < $1.stepIndex : $0.timestamp < $1.timestamp } }
        if samples.count > 12 { samples.removeFirst(samples.count - 12) }
        return ConversationDBTelemetry(completedSamples: samples, activeGeneratingStep: activeGen, lastObservedActivityAt: lastObservedActivityAt)
    }

    // MARK: - Bounds-Checked Pure Protobuf Wire Helpers

    @inline(__always)
    private static func readTag(_ buf: UnsafeRawBufferPointer, _ c: inout Int, _ end: Int) -> (f: UInt64, w: UInt64)? {
        guard let tag = readVarint(buf, cursor: &c, end: end) else { return nil }
        let f = tag >> 3; return f > 0 ? (f, tag & 0x07) : nil
    }

    private static func parseMetadata(_ data: Data) -> ParsedMetadata {
        var out = ParsedMetadata(); guard !data.isEmpty else { return out }
        data.withUnsafeBytes { buf in
            var c = 0, end = buf.count
            while c < end {
                guard let (f, w) = readTag(buf, &c, end) else { break }
                if w == 2 {
                    switch f {
                    case 1, 6, 7, 8:
                        guard let (s, e) = readLen(buf, &c, end) else { return }
                        if let ts = parseTimestamp(buf, s, e) {
                            if f == 1 { out.createdAt = ts } else if f == 6 { out.streamStartedAt = ts }
                            else if f == 7 { out.completedAt = ts } else { out.completedAtFallback = ts }
                        }
                    case 9:
                        guard let (s, e) = readLen(buf, &c, end) else { return }
                        var u = s
                        while u < e {
                            guard let (uf, uw) = readTag(buf, &u, e) else { break }
                            if uw == 0 {
                                guard let v = readVarint(buf, cursor: &u, end: e) else { break }
                                let cl = clampNonNeg(v)
                                switch uf { case 2: out.inputTokens = cl; case 3: out.outputTokens = cl; case 5: out.cacheReadTokens = cl; case 9: out.thinkingTokens = cl; case 10: out.responseTokens = cl; default: break }
                            } else if !skipField(uw, buf, &u, e) { break }
                        }
                    case 26:
                        guard let (s, e) = readLen(buf, &c, end) else { return }
                        var t = s
                        while t < e {
                            guard let (tf, tw) = readTag(buf, &t, e) else { break }
                            if tf == 1 && tw == 2 {
                                guard let (is_, ie) = readLen(buf, &t, e) else { break }
                                var sub = is_, code: Int? = nil, ts: Double? = nil
                                while sub < ie {
                                    guard let (sf, sw) = readTag(buf, &sub, ie) else { code = nil; break }
                                    if sf == 1 && sw == 0 { guard let v = readVarint(buf, cursor: &sub, end: ie) else { code = nil; break }; code = clampNonNeg(v) }
                                    else if sf == 2 && sw == 2 { guard let (tsS, tsE) = readLen(buf, &sub, ie) else { code = nil; break }; ts = parseTimestamp(buf, tsS, tsE) }
                                    else if !skipField(sw, buf, &sub, ie) { code = nil; break }
                                }
                                if code == Self.generatingStatusCode, let tv = ts { out.transitionGeneratingAt = tv }
                            } else if !skipField(tw, buf, &t, e) { break }
                        }
                    default: if !skipField(2, buf, &c, end) { return }
                    }
                } else if !skipField(w, buf, &c, end) { return }
            }
        }
        return out
    }

    private static func parseTimestamp(_ buf: UnsafeRawBufferPointer, _ start: Int, _ end: Int) -> Double? {
        var c = start, seconds: Int64 = 0, nanos: Int64 = 0, sawSec = false
        while c < end {
            guard let (f, w) = readTag(buf, &c, end) else { return nil }
            if f == 1 && w == 0 { guard let v = readVarint(buf, cursor: &c, end: end) else { return nil }; seconds = Int64(bitPattern: v); sawSec = true }
            else if f == 2 && w == 0 { guard let v = readVarint(buf, cursor: &c, end: end) else { return nil }; nanos = Int64(bitPattern: v) }
            else if !skipField(w, buf, &c, end) { return nil }
        }
        guard sawSec, seconds > 0, seconds < Self.maxValidEpochSeconds, nanos >= 0, nanos < 1_000_000_000 else { return nil }
        let ts = Double(seconds) + Double(nanos) * 1e-9
        return ts.isFinite ? ts : nil
    }

    private static func parseStreamedBytes(_ data: Data) -> Int {
        guard !data.isEmpty else { return 0 }
        var total = 0
        data.withUnsafeBytes { buf in
            var c = 0, end = buf.count
            while c < end {
                guard let (f, w) = readTag(buf, &c, end) else { break }
                if f == 20 && w == 2 {
                    guard let (s, e) = readLen(buf, &c, end) else { break }
                    var sub = s
                    while sub < e {
                        guard let (sf, sw) = readTag(buf, &sub, e) else { break }
                        if (sf == 3 || sf == 7) && sw == 2 { guard let (bs, be) = readLen(buf, &sub, e) else { break }; total = satAdd(total, be &- bs) }
                        else if !skipField(sw, buf, &sub, e) { break }
                    }
                } else if !skipField(w, buf, &c, end) { break }
            }
        }
        return total
    }

    @inline(__always)
    private static func readVarint(_ buf: UnsafeRawBufferPointer, cursor: inout Int, end: Int) -> UInt64? {
        guard cursor < end else { return nil }
        let b0 = buf[cursor]; if b0 < 0x80 { cursor &+= 1; return UInt64(b0) }
        var res = UInt64(b0 & 0x7F), shift: UInt64 = 7; cursor &+= 1
        while cursor < end {
            let b = buf[cursor]; cursor &+= 1
            if shift == 63 && b > 1 { return nil }
            res |= UInt64(b & 0x7F) << shift
            if (b & 0x80) == 0 { return res }
            shift &+= 7; if shift >= 64 { return nil }
        }
        return nil
    }

    @inline(__always) private static func readLen(_ buf: UnsafeRawBufferPointer, _ c: inout Int, _ end: Int) -> (Int, Int)? {
        guard let len = readVarint(buf, cursor: &c, end: end), len <= UInt64(end &- c) else { return nil }
        let s = c; c &+= Int(len); return (s, c)
    }

    @inline(__always) private static func skipField(_ w: UInt64, _ buf: UnsafeRawBufferPointer, _ c: inout Int, _ end: Int) -> Bool {
        switch w {
        case 0: return readVarint(buf, cursor: &c, end: end) != nil
        case 1: guard end &- c >= 8 else { return false }; c &+= 8; return true
        case 2: return readLen(buf, &c, end) != nil
        case 5: guard end &- c >= 4 else { return false }; c &+= 4; return true
        default: return false
        }
    }

    @inline(__always) private static func clampNonNeg(_ raw: UInt64) -> Int {
        let s = Int64(bitPattern: raw); return s <= 0 ? 0 : (s >= Int64(Int.max) ? Int.max : Int(s))
    }
    @inline(__always) private static func satAdd(_ a: Int, _ b: Int) -> Int {
        let (s, ov) = a.addingReportingOverflow(b); return ov ? Int.max : s
    }
}

public struct LiveTPSSnapshot: Equatable, Sendable {
    public let currentTPS: Double, peakTPS: Double, perSessionTPS: [String: Double], sparkline: [Double]
    public let isWorking: Bool, shouldShowInNotch: Bool, shouldShowInMenuBar: Bool, activeSubagentCount: Int
    public static let idle = LiveTPSSnapshot(currentTPS: 0, peakTPS: 0, perSessionTPS: [:], sparkline: [],
                                             isWorking: false, shouldShowInNotch: false, shouldShowInMenuBar: false, activeSubagentCount: 0)
    public init(currentTPS: Double, peakTPS: Double, perSessionTPS: [String: Double], sparkline: [Double],
                isWorking: Bool, shouldShowInNotch: Bool? = nil, shouldShowInMenuBar: Bool? = nil, activeSubagentCount: Int = 0) {
        self.currentTPS = currentTPS; self.peakTPS = peakTPS; self.perSessionTPS = perSessionTPS; self.sparkline = sparkline; self.isWorking = isWorking
        self.shouldShowInNotch = shouldShowInNotch ?? (isWorking && currentTPS >= LiveTPSTracker.notchShowThreshold)
        self.shouldShowInMenuBar = shouldShowInMenuBar ?? (isWorking && currentTPS >= LiveTPSTracker.menuBarShowThreshold)
        self.activeSubagentCount = max(0, activeSubagentCount)
    }
}

public struct LiveTPSTracker: Equatable, Sendable {
    private struct SeenStepSignature: Equatable, Sendable { let stepIndex: Int, outputTokens: Int }
    private struct GeneratingObservation: Equatable, Sendable { let stepIndex: Int, streamedBytes: Int, observedAt: Double, lastLiveByteRate: Double? }
    private struct SessionState: Equatable, Sendable {
        var lastTPS: Double? = nil, lastSeenStep: SeenStepSignature? = nil, lastUpdateAt: Double? = nil, generatingObs: GeneratingObservation? = nil
    }

    public let sparklineCapacity: Int, windowSeconds: Double
    public static let decayPerSecond: Double = pow(0.88, 0.5), sparklineMinAppendInterval = 1.5
    public static let notchShowThreshold = 0.8, notchHideThreshold = 0.35, menuBarShowThreshold = 1.0, menuBarHideThreshold = 0.5

    private var sparkline: [Double] = [], lastSparklineAppendAt: Double? = nil, sessionStates: [String: SessionState] = [:]
    private var isShowingInNotch = false, isShowingInMenuBar = false

    private static let maxSaneSessionTPS = 1200.0, minLiveByteTPS = 10.0, bytesPerTokenEstimate = 3.6
    private static let minByteDeltaForRate = 120, minDtForByteRate = 0.5, bytePlateauGraceSeconds = 6.0
    private static let liveByteBlendWeight = 0.65, firstTurnCumulativeMaxElapsed = 45.0
    private static let hungStreamHardLimitSeconds = 1800.0, hungStreamSoftLimitSeconds = 600.0, hungStreamStaleActivitySeconds = 300.0
    private static let futureSkewAllowance = 5.0, consecutiveFallbackMaxAge = 90.0, consecutiveFallbackMaxPairSpan = 180.0
    private static let singleSampleMaxAge = 35.0, singleSampleDecayThreshold = 12.0, decayFloor = 0.25

    public init(sparklineCapacity: Int = 20, windowSeconds: Double = 30.0) {
        self.sparklineCapacity = max(1, sparklineCapacity); self.windowSeconds = max(1.0, windowSeconds)
    }

    public static func mergeSamples(transcript: [OutputTokenSample], db: [OutputTokenSample]) -> [OutputTokenSample] {
        var byStep: [Int: OutputTokenSample] = [:]; byStep.reserveCapacity(transcript.count + db.count)
        for s in transcript where s.outputTokens > 0 && s.timestamp.isFinite { byStep[s.stepIndex] = s }
        for s in db where s.outputTokens > 0 && s.timestamp.isFinite { byStep[s.stepIndex] = s }
        var sorted = Array(byStep.values)
        sorted.sort { $0.stepIndex != $1.stepIndex ? $0.stepIndex < $1.stepIndex : $0.timestamp < $1.timestamp }
        return sorted.count > 12 ? Array(sorted.suffix(12)) : sorted
    }

    public static func decodePriorTPS(for modelHint: String?) -> Double {
        switch ModelClass.classify(modelHint ?? "") {
        case .neon: return 95.0; case .hydrogen, .flash: return 90.0; case .carbon, .argon, .claude: return 65.0; case .other: return 55.0
        }
    }

    @inline(__always)
    private static func isSortedAndValid(_ samples: [OutputTokenSample]) -> Bool {
        for i in 0..<samples.count {
            let s = samples[i]; if s.outputTokens <= 0 || !s.timestamp.isFinite { return false }
            if i > 0 { let p = samples[i &- 1]; if p.stepIndex > s.stepIndex || (p.stepIndex == s.stepIndex && p.timestamp > s.timestamp) { return false } }
        }
        return true
    }

    public mutating func update(
        busySessionIds: Set<String>, subagentIds: Set<String> = [], samplesBySession: [String: [OutputTokenSample]],
        generatingBySession: [String: LiveGeneratingStep] = [:], modelHintBySession: [String: String] = [:], now: Double
    ) -> LiveTPSSnapshot {
        guard !busySessionIds.isEmpty else {
            sparkline.removeAll(keepingCapacity: false); lastSparklineAppendAt = nil; sessionStates.removeAll(keepingCapacity: false)
            isShowingInNotch = false; isShowingInMenuBar = false; return .idle
        }
        let hasGen = !generatingBySession.isEmpty, hasHint = !modelHintBySession.isEmpty, finiteNow = now.isFinite, winSec = windowSeconds
        var perSession: [String: Double] = [:]; perSession.reserveCapacity(busySessionIds.count)
        var currentTPS = 0.0

        for sid in busySessionIds {
            let raw = samplesBySession[sid] ?? []
            let valid = Self.isSortedAndValid(raw) ? raw : raw.filter { $0.outputTokens > 0 && $0.timestamp.isFinite }
                .sorted { $0.stepIndex != $1.stepIndex ? $0.stepIndex < $1.stepIndex : $0.timestamp < $1.timestamp }
            let tps = Self.updateSessionEntry(
                state: &sessionStates[sid, default: SessionState()], sortedSamples: valid,
                generatingStep: hasGen ? generatingBySession[sid] : nil, modelHint: hasHint ? modelHintBySession[sid] : nil,
                now: now, finiteNow: finiteNow, windowSeconds: winSec
            )
            perSession[sid] = tps; currentTPS += tps
        }
        if sessionStates.count > busySessionIds.count {
            for k in Array(sessionStates.keys) where !busySessionIds.contains(k) { sessionStates.removeValue(forKey: k) }
        }
        if sparkline.isEmpty { sparkline.append(currentTPS); lastSparklineAppendAt = finiteNow ? now : nil }
        else if finiteNow, let la = lastSparklineAppendAt, (now - la) < Self.sparklineMinAppendInterval { sparkline[sparkline.count &- 1] = currentTPS }
        else {
            sparkline.append(currentTPS); if finiteNow { lastSparklineAppendAt = now }
            if sparkline.count > sparklineCapacity { sparkline.removeFirst(sparkline.count - sparklineCapacity) }
        }
        var peakTPS = currentTPS; for v in sparkline where v > peakTPS { peakTPS = v }
        isShowingInNotch = currentTPS >= (isShowingInNotch ? Self.notchHideThreshold : Self.notchShowThreshold)
        isShowingInMenuBar = currentTPS >= (isShowingInMenuBar ? Self.menuBarHideThreshold : Self.menuBarShowThreshold)
        var activeSubs = 0
        if !subagentIds.isEmpty {
            if busySessionIds.count <= subagentIds.count { for sid in busySessionIds where subagentIds.contains(sid) { activeSubs &+= 1 } }
            else { for sid in subagentIds where busySessionIds.contains(sid) { activeSubs &+= 1 } }
        }
        return LiveTPSSnapshot(currentTPS: currentTPS, peakTPS: peakTPS, perSessionTPS: perSession, sparkline: sparkline,
                               isWorking: true, shouldShowInNotch: isShowingInNotch, shouldShowInMenuBar: isShowingInMenuBar, activeSubagentCount: activeSubs)
    }

    private static func updateSessionEntry(
        state: inout SessionState, sortedSamples: [OutputTokenSample], generatingStep: LiveGeneratingStep?,
        modelHint: String?, now: Double, finiteNow: Bool, windowSeconds: Double
    ) -> Double {
        let dt = (finiteNow && state.lastUpdateAt != nil) ? max(0.0, now - state.lastUpdateAt!) : 0.0
        let tps = computeSessionTPS(state: &state, sortedSamples: sortedSamples, generatingStep: generatingStep,
                                    modelHint: modelHint, now: now, dtSinceLastUpdate: dt, windowSeconds: windowSeconds)
        state.lastTPS = tps; if finiteNow { state.lastUpdateAt = now }; return tps
    }

    private static func computeSessionTPS(
        state: inout SessionState, sortedSamples: [OutputTokenSample], generatingStep: LiveGeneratingStep?,
        modelHint: String?, now: Double, dtSinceLastUpdate: Double, windowSeconds: Double
    ) -> Double {
        let prevTPS = state.lastTPS, prevStep = state.lastSeenStep, windowStart = now - windowSeconds, windowEnd = now + Self.futureSkewAllowance

        if let gen = generatingStep {
            let origin = gen.streamStartedAt ?? gen.startedAt
            let elapsed = (now.isFinite && origin.isFinite) ? max(0.0, now - origin) : 0.0
            let actAge: Double? = (now.isFinite && gen.lastObservedActivityAt?.isFinite == true) ? max(0.0, now - gen.lastObservedActivityAt!) : nil
            if elapsed > Self.hungStreamHardLimitSeconds || (elapsed > Self.hungStreamSoftLimitSeconds && (actAge ?? elapsed) > Self.hungStreamStaleActivitySeconds) {
                state.generatingObs = nil; return (prevTPS != nil && prevTPS! > 0) ? decayed(prevTPS!, dt: dtSinceLastUpdate) : 0.0
            }
            if gen.streamStartedAt != nil || gen.streamedBytes > 0 {
                var bTok = 0.0, bDur = 0.0, bCnt = 0
                for s in sortedSamples.reversed() where s.durationSeconds != nil && s.timestamp <= windowEnd {
                    bTok += Double(s.outputTokens); bDur += s.durationSeconds!; bCnt &+= 1; if bCnt == 3 { break }
                }
                let baseline: Double? = (bTok > 0 && bDur > 0) ? clampTPS(bTok / max(1.0, bDur)) : nil
                var liveByteRate: Double? = nil
                if now.isFinite {
                    if let po = state.generatingObs, po.stepIndex == gen.stepIndex {
                        let dB = gen.streamedBytes - po.streamedBytes, dt = now - po.observedAt
                        if dB >= Self.minByteDeltaForRate && dt >= Self.minDtForByteRate {
                            let cl = min(Self.maxSaneSessionTPS, max(Self.minLiveByteTPS, (Double(dB) / Self.bytesPerTokenEstimate) / dt))
                            liveByteRate = cl; state.generatingObs = GeneratingObservation(stepIndex: gen.stepIndex, streamedBytes: gen.streamedBytes, observedAt: now, lastLiveByteRate: cl)
                        } else if dB > 0 || (dB == 0 && dt <= Self.bytePlateauGraceSeconds) { liveByteRate = po.lastLiveByteRate }
                        else { state.generatingObs = GeneratingObservation(stepIndex: gen.stepIndex, streamedBytes: gen.streamedBytes, observedAt: now, lastLiveByteRate: nil) }
                    } else { state.generatingObs = GeneratingObservation(stepIndex: gen.stepIndex, streamedBytes: gen.streamedBytes, observedAt: now, lastLiveByteRate: nil) }
                }
                let resolved: Double
                if let br = liveByteRate { resolved = baseline != nil ? clampTPS(Self.liveByteBlendWeight * br + (1.0 - Self.liveByteBlendWeight) * baseline!) : clampTPS(br) }
                else if let bl = baseline { resolved = bl }
                else if gen.streamedBytes >= Self.minByteDeltaForRate && elapsed <= Self.firstTurnCumulativeMaxElapsed {
                    resolved = clampTPS((Double(gen.streamedBytes) / Self.bytesPerTokenEstimate) / max(1.0, elapsed))
                } else { resolved = clampTPS(Self.decodePriorTPS(for: gen.modelHint ?? modelHint)) }
                return resolved < Self.decayFloor ? 0.0 : resolved
            }
        } else { state.generatingObs = nil }

        var inWinCnt = 0, inWinFirst = -1, inWinLast = -1, inWinAllDur = true, inWinTok = 0.0, inWinDur = 0.0
        var recCnt = 0, recLast = -1, recPrev = -1
        for idx in 0..<sortedSamples.count {
            let s = sortedSamples[idx]
            if s.timestamp <= windowEnd {
                recPrev = recLast; recLast = idx; recCnt &+= 1
                if s.timestamp >= windowStart {
                    if inWinFirst < 0 { inWinFirst = idx }
                    inWinLast = idx; inWinCnt &+= 1; inWinTok += Double(s.outputTokens)
                    if let d = s.durationSeconds { inWinDur += d } else { inWinAllDur = false }
                }
            }
        }
        let hasFresh: Bool = recLast >= 0 && {
            let l = sortedSamples[recLast]
            return prevStep.map { l.stepIndex > $0.stepIndex || (l.stepIndex == $0.stepIndex && l.outputTokens > $0.outputTokens) } ?? true
        }()

        if inWinCnt >= 2 {
            let earliest = sortedSamples[inWinFirst], latest = sortedSamples[inWinLast], age = max(0.0, now - latest.timestamp)
            if !hasFresh, let prev = prevTPS, age > Self.singleSampleDecayThreshold { return decayed(prev, dt: dtSinceLastUpdate) }
            let rawRate: Double
            if inWinAllDur { rawRate = inWinTok / max(1.0, inWinDur) }
            else {
                let span = latest.timestamp - earliest.timestamp
                rawRate = (inWinTok - Double(earliest.outputTokens)) / max(1.0, (inWinCnt == 2 && latest.durationSeconds != nil) ? max(span, latest.durationSeconds!) : span)
            }
            var rate = clampTPS(rawRate)
            if prevTPS == nil && age > Self.singleSampleDecayThreshold { rate *= pow(Self.decayPerSecond, age - Self.singleSampleDecayThreshold) }
            state.lastSeenStep = SeenStepSignature(stepIndex: latest.stepIndex, outputTokens: latest.outputTokens)
            return rate < Self.decayFloor ? 0.0 : rate
        }

        if recLast >= 0 {
            let last = sortedSamples[recLast], lastAge = max(0.0, now - last.timestamp)
            let isStreaming = prevStep.map { last.stepIndex == $0.stepIndex && last.outputTokens > $0.outputTokens } ?? false
            let fbDur: Double? = lastAge <= Self.consecutiveFallbackMaxAge ? (last.durationSeconds ?? {
                guard recCnt >= 2 else { return nil }
                let span = last.timestamp - sortedSamples[recPrev].timestamp
                return (span >= 0 && span <= Self.consecutiveFallbackMaxPairSpan) ? span : nil
            }()) : nil
            if let dur = fbDur {
                if !hasFresh, let prev = prevTPS, inWinCnt == 0 || lastAge > Self.singleSampleDecayThreshold { return decayed(prev, dt: dtSinceLastUpdate) }
                var rate = clampTPS(Double(last.outputTokens) / max(1.0, dur))
                if (prevTPS == nil || !isStreaming) && lastAge > Self.singleSampleDecayThreshold { rate *= pow(Self.decayPerSecond, lastAge - Self.singleSampleDecayThreshold) }
                state.lastSeenStep = SeenStepSignature(stepIndex: last.stepIndex, outputTokens: last.outputTokens)
                return rate < Self.decayFloor ? 0.0 : rate
            }
            let sample = sortedSamples[inWinLast >= 0 ? inWinLast : recLast], age = max(0.0, now - sample.timestamp)
            if age <= max(windowSeconds, Self.singleSampleMaxAge) {
                var rate = Double(sample.outputTokens) / max(2.0, min(15.0, age + 2.0))
                if age > Self.singleSampleDecayThreshold { rate *= pow(Self.decayPerSecond, (age - Self.singleSampleDecayThreshold) * 0.5) }
                state.lastSeenStep = SeenStepSignature(stepIndex: sample.stepIndex, outputTokens: sample.outputTokens)
                let cl = clampTPS(rate); return cl < Self.decayFloor ? 0.0 : cl
            }
        }
        return (prevTPS != nil && prevTPS! > 0) ? decayed(prevTPS!, dt: dtSinceLastUpdate) : 0.0
    }

    @inline(__always) private static func clampTPS(_ v: Double) -> Double { v.isFinite ? min(Self.maxSaneSessionTPS, max(0.0, v)) : 0.0 }
    @inline(__always) private static func decayed(_ prev: Double, dt: Double) -> Double {
        guard prev.isFinite, prev > 0 else { return 0.0 }
        let next = prev * pow(Self.decayPerSecond, max(0.0, dt.isFinite ? dt : 0.0))
        return next < Self.decayFloor ? 0.0 : next
    }

    public static func formatCompactTPS(_ tps: Double) -> String {
        guard tps.isFinite, tps >= 0.5 else { return "--" }
        if tps < 999.5 { return "\(Int(tps.rounded())) t/s" }
        if tps < 1_000_000_000.0 {
            let tenths = Int(((tps / 1000.0) * 10.0).rounded(.toNearestOrEven))
            return "\(tenths / 10).\(tenths % 10)k/s"
        }
        return String(format: "%.1fk/s", locale: Locale(identifier: "en_US_POSIX"), tps / 1000.0)
    }
}
