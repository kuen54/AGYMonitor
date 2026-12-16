import Foundation

// MARK: - Live Session Telemetry (Context Window, Cache Thermal, DB Wire Decoders & Output TPS) — pure core

public enum ContextPressureLevel: String, Codable, Equatable, Sendable { case nominal, warning, critical }

public enum ContextWindowCatalog {
    public static func windowTokens(for rawModel: String, runtimeContextLimit: Int? = nil) -> Int {
        if let rt = runtimeContextLimit, rt > 0 { return rt }
        guard !rawModel.isEmpty else { return 128_000 }
        let l = rawModel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if l.isEmpty { return 128_000 }
        if l.contains("claude") || l.contains("opus") || l.contains("sonnet") || l.contains("haiku") {
            if l.contains("1m") { return 1_000_000 }
            if l.contains("5-5") || l.contains("5.5") { return 840_000 }
            return 200_000
        }
        // Codex effective default windows (95% of 500k / 272k). Event limits win.
        switch ExternalModelBucket.classify(l, source: .codex) {
        case .gptSol, .gptTerra: return 475_000
        case .gptAstra, .gptLuna: return 258_400
        default: break
        }
        if l.contains("flash-worker-agy") { return 512_000 }
        if l.contains("carbon") || l.contains("argon") || l.contains("neon") || l.contains("hydrogen")
            || l.contains("orchestrator") || l.contains("gemini-4") { return 512_000 }
        if l.contains("gemini-2.5") || l.contains("gemini-2.0") || l.contains("gemini-3.0") || l.contains("gemini-3-") {
            return 1_000_000
        }
        if l.contains("3.8-flash") || l.contains("flash") { return 256_000 }
        if l.contains("gemini") { return 512_000 }
        return 128_000
    }
}

public enum CacheThermalPhase: Equatable, Sendable {
    case hot(remainingTTL: Int)
    case cooling(remainingTTL: Int)
    case cold(idleSeconds: Int)
    case inactive

    public var badgeText: String? {
        switch self {
        case .cooling(let rem):
            let clamped = max(0, rem)
            let m = clamped / 60, s = clamped % 60
            return m > 0 ? String(format: "TTL %dm%02ds", m, s) : "TTL \(s)s"
        case .cold:
            return "COLD"
        case .hot, .inactive:
            return nil
        }
    }
}

public enum CacheThermalMachine {
    public static let ttlSeconds: Int = 300
    public static let coolingThresholdSeconds: Int = 180
    public static let minTrackedContextTokens: Int = 32_000

    public static func evaluate(
        usedTokens: Int, lastPlannerTurnAt: Date?, now: Date, isLive: Bool = true
    ) -> CacheThermalPhase {
        guard isLive, usedTokens >= minTrackedContextTokens, let lastAt = lastPlannerTurnAt else { return .inactive }
        let rawElapsed = now.timeIntervalSince(lastAt)
        guard rawElapsed.isFinite else { return .inactive }
        let elapsed = Int(min(max(0.0, floor(rawElapsed)), Double(Int.max / 2)))
        if elapsed < coolingThresholdSeconds { return .hot(remainingTTL: ttlSeconds - elapsed) }
        if elapsed < ttlSeconds { return .cooling(remainingTTL: ttlSeconds - elapsed) }
        return .cold(idleSeconds: elapsed)
    }
}

public struct SessionContextSnapshot: Equatable, Sendable {
    public let modelId: String, modelClass: ModelClass, usedTokens: Int, windowTokens: Int, cacheHitRatio: Double?
    public let runtimeContextLimit: Int?, cacheThermal: CacheThermalPhase, compactionCount: Int
    public var remainingTokens: Int { max(0, windowTokens - usedTokens) }
    public var remainingRatio: Double { min(1.0, max(0.0, Double(remainingTokens) / Double(max(1, windowTokens)))) }
    public var remainingPercent: Int { min(100, max(0, Int((remainingRatio * 100.0).rounded()))) }
    public var pressureLevel: ContextPressureLevel { let r = remainingRatio; return r < 0.10 ? .critical : (r < 0.25 ? .warning : .nominal) }
    public var needsCompactHint: Bool { pressureLevel == .critical }
    public init(
        modelId: String, modelClass: ModelClass, usedTokens: Int, windowTokens: Int, cacheHitRatio: Double? = nil,
        runtimeContextLimit: Int? = nil, cacheThermal: CacheThermalPhase = .inactive, compactionCount: Int = 0
    ) {
        self.modelId = modelId; self.modelClass = modelClass; self.usedTokens = max(0, usedTokens); self.windowTokens = max(1, windowTokens)
        self.cacheHitRatio = (cacheHitRatio?.isFinite == true) ? min(1.0, max(0.0, cacheHitRatio!)) : nil
        self.runtimeContextLimit = (runtimeContextLimit ?? 0) > 0 ? runtimeContextLimit : nil
        self.cacheThermal = cacheThermal
        self.compactionCount = max(0, compactionCount)
    }
    public static func make(
        model: String, usedTokens: Int, cacheHitRatio: Double? = nil, runtimeContextLimit: Int? = nil,
        lastPlannerTurnAt: Date? = nil, now: Date? = nil, isLive: Bool = true, compactionCount: Int = 0
    ) -> SessionContextSnapshot {
        let t = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let clampedUsed = max(0, usedTokens)
        let thermal: CacheThermalPhase = now.map {
            CacheThermalMachine.evaluate(usedTokens: clampedUsed, lastPlannerTurnAt: lastPlannerTurnAt, now: $0, isLive: isLive)
        } ?? .inactive
        return SessionContextSnapshot(
            modelId: t, modelClass: ModelClass.classify(t), usedTokens: clampedUsed,
            windowTokens: ContextWindowCatalog.windowTokens(for: t, runtimeContextLimit: runtimeContextLimit),
            cacheHitRatio: cacheHitRatio, runtimeContextLimit: runtimeContextLimit,
            cacheThermal: thermal, compactionCount: compactionCount
        )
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
    public var isPrefillThinking: Bool { streamStartedAt == nil && streamedBytes == 0 }
    public init(stepIndex: Int, startedAt: Double, streamStartedAt: Double? = nil, streamedBytes: Int = 0, modelHint: String? = nil, lastObservedActivityAt: Double? = nil) {
        self.stepIndex = stepIndex; self.startedAt = startedAt; self.streamStartedAt = streamStartedAt; self.streamedBytes = max(0, streamedBytes)
        let t = modelHint?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.modelHint = (t?.isEmpty == true) ? nil : t; self.lastObservedActivityAt = lastObservedActivityAt
    }
}

public struct LiveWaitingToolGate: Equatable, Sendable {
    public let stepIndex: Int
    public let toolName: String
    public let waitingSince: Date?

    public var isInputQuestion: Bool {
        let l = toolName.lowercased()
        return l == "ask_question" || l == "ask_user" || l == "ask_followup_question"
    }
    public var compactTag: String { Self.abbreviateToolName(toolName) }

    public init(stepIndex: Int, toolName: String, waitingSince: Date? = nil) {
        self.stepIndex = stepIndex
        let t = toolName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.toolName = t.isEmpty ? "tool" : t
        self.waitingSince = waitingSince
    }

    public static func abbreviateToolName(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lower {
        case "run_command": return "CMD"
        case "ask_question", "ask_user", "ask_followup_question": return "ASK"
        case "run_workflow": return "FLOW"
        case "edit_file": return "EDIT"
        case "write_file": return "WRITE"
        case "read_file": return "READ"
        case "delete_file": return "DEL"
        case "search_web": return "WEB"
        case "swarm": return "SWARM"
        case "cdx_err": return "CDX ERR"
        case "cdx_stalled": return "CDX STALL"
        case "cdx_wait": return "CDX WAIT"
        case "stalled": return "STALLED"
        case "": return "TOOL"
        default:
            let clean = lower.replacingOccurrences(of: "_", with: " ").uppercased()
            return clean.count <= 10 ? clean : String(clean.prefix(10))
        }
    }
}

public struct LiveStepFault: Equatable, Sendable {
    public let stepIndex: Int
    public let stepType: Int
    public let status: Int
    public let shortReason: String?

    public init(stepIndex: Int, stepType: Int, status: Int, shortReason: String? = nil) {
        self.stepIndex = stepIndex; self.stepType = stepType; self.status = status
        let t = shortReason?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.shortReason = (t?.isEmpty == false) ? t : nil
    }
}

public struct ConversationDBStepRow: Equatable, Sendable {
    public let stepIndex: Int, stepType: Int, status: Int, metadata: Data, stepPayload: Data?, errorDetails: Data?
    public init(
        stepIndex: Int,
        stepType: Int = ConversationDBStepDecoder.plannerResponseStepType,
        status: Int,
        metadata: Data,
        stepPayload: Data? = nil,
        errorDetails: Data? = nil
    ) {
        self.stepIndex = stepIndex; self.stepType = stepType; self.status = status
        self.metadata = metadata; self.stepPayload = stepPayload; self.errorDetails = errorDetails
    }
}

public struct ConversationDBTelemetry: Equatable, Sendable {
    public let completedSamples: [OutputTokenSample]
    public let activeGeneratingStep: LiveGeneratingStep?
    public let lastObservedActivityAt: Double?
    public let activeWaitingToolGate: LiveWaitingToolGate?
    public let trailingFault: LiveStepFault?
    public let compactionCount: Int
    public let latestCheckpointStepIndex: Int?
    public let lastPlannerCompletedAt: Date?
    public let runtimeContextLimit: Int?
    public let latestModelId: String?
    public let latestContextUsedTokens: Int?
    public let latestCacheHitRatio: Double?
    public let latestStepIndex: Int?

    public var isPrefillThinking: Bool { activeGeneratingStep?.isPrefillThinking == true }

    public static let empty = ConversationDBTelemetry(completedSamples: [])
    public init(
        completedSamples: [OutputTokenSample],
        activeGeneratingStep: LiveGeneratingStep? = nil,
        lastObservedActivityAt: Double? = nil,
        activeWaitingToolGate: LiveWaitingToolGate? = nil,
        trailingFault: LiveStepFault? = nil,
        compactionCount: Int = 0,
        latestCheckpointStepIndex: Int? = nil,
        lastPlannerCompletedAt: Date? = nil,
        runtimeContextLimit: Int? = nil,
        latestModelId: String? = nil,
        latestContextUsedTokens: Int? = nil,
        latestCacheHitRatio: Double? = nil,
        latestStepIndex: Int? = nil
    ) {
        self.completedSamples = completedSamples
        self.activeGeneratingStep = activeGeneratingStep
        self.lastObservedActivityAt = lastObservedActivityAt
        self.activeWaitingToolGate = activeWaitingToolGate
        self.trailingFault = trailingFault
        self.compactionCount = max(0, compactionCount)
        self.latestCheckpointStepIndex = latestCheckpointStepIndex
        self.lastPlannerCompletedAt = lastPlannerCompletedAt
        self.runtimeContextLimit = (runtimeContextLimit ?? 0) > 0 ? runtimeContextLimit : nil
        let m = latestModelId?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.latestModelId = (m?.isEmpty == false) ? m : nil
        self.latestContextUsedTokens = latestContextUsedTokens
        self.latestCacheHitRatio = (latestCacheHitRatio?.isFinite == true) ? min(1.0, max(0.0, latestCacheHitRatio!)) : nil
        self.latestStepIndex = latestStepIndex
    }
}

public enum ConversationDBStepDecoder {
    public static let userInputStepType = 14
    public static let plannerResponseStepType = 15
    public static let errorMessageStepType = 17
    public static let checkpointStepType = 23
    public static let systemMessageStepType = 101
    public static let genericStepType = 132

    public static let pendingStatusCode = 1
    public static let runningStatusCode = 2
    public static let doneStatusCode = 3
    public static let invalidStatusCode = 4
    public static let clearedStatusCode = 5
    public static let canceledStatusCode = 6
    public static let errorStatusCode = 7
    public static let generatingStatusCode = 8
    public static let waitingStatusCode = 9

    public static let maxPlausibleStreamTPS = 450.0, maxValidStepDurationSeconds = 3600.0
    private static let maxValidEpochSeconds: Int64 = 4_102_444_800
    private static let minPlausibleContextLimit = 4_096, maxPlausibleContextLimit = 10_000_000

    private struct ParsedMetadata {
        var createdAt: Double? = nil, streamStartedAt: Double? = nil, transitionGeneratingAt: Double? = nil
        var completedAt: Double? = nil, updatedAt: Double? = nil
        var toolName: String? = nil
        var inputTokens = 0, outputTokens = 0, cacheWriteTokens = 0, cacheReadTokens = 0, thinkingTokens = 0, responseTokens = 0
        var effectiveStreamStartedAt: Double? { streamStartedAt ?? transitionGeneratingAt }
        var effectiveCompletedAt: Double? { completedAt ?? updatedAt }
        var effectiveOutputTokens: Int { outputTokens > 0 ? outputTokens : ConversationDBStepDecoder.satAdd(thinkingTokens, responseTokens) }
        var effectiveContextTokens: Int {
            let s1 = ConversationDBStepDecoder.satAdd(inputTokens, effectiveOutputTokens)
            let s2 = ConversationDBStepDecoder.satAdd(s1, cacheReadTokens)
            return ConversationDBStepDecoder.satAdd(s2, cacheWriteTokens)
        }
    }

    public static func decode(
        rows: [ConversationDBStepRow],
        genMetadataBlob: Data? = nil,
        modelHint: String? = nil,
        lastObservedActivityAt: Double? = nil
    ) -> ConversationDBTelemetry {
        let genMeta = genMetadataBlob.map(parseGenMetadata)
        let resolvedModelHint = modelHint?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank ?? genMeta?.modelId
        guard !rows.isEmpty else {
            return ConversationDBTelemetry(
                completedSamples: [], activeGeneratingStep: nil, lastObservedActivityAt: lastObservedActivityAt,
                runtimeContextLimit: genMeta?.contextLimit, latestModelId: genMeta?.modelId
            )
        }
        var samples: [OutputTokenSample] = []; samples.reserveCapacity(min(rows.count, 16))
        var activeGen: LiveGeneratingStep? = nil, isSorted = true
        var waitingGate: LiveWaitingToolGate? = nil
        var latestNotableRow: ConversationDBStepRow? = nil
        var compactionCount = 0, latestCheckpointIdx: Int? = nil
        var latestPlannerTsIdx: Int? = nil, lastPlannerCompletedAt: Date? = nil
        var latestCtxIdx: Int? = nil, latestCtxUsed: Int? = nil, latestCacheHit: Double? = nil

        for row in rows {
            if row.status != Self.clearedStatusCode {
                if latestNotableRow == nil || row.stepIndex >= latestNotableRow!.stepIndex {
                    latestNotableRow = row
                }
            }

            if row.stepType == Self.checkpointStepType && row.status != Self.clearedStatusCode {
                compactionCount &+= 1
                if latestCheckpointIdx == nil || row.stepIndex > latestCheckpointIdx! { latestCheckpointIdx = row.stepIndex }
                continue
            }

            if row.stepType == Self.genericStepType && row.status == Self.waitingStatusCode {
                let meta = parseMetadata(row.metadata)
                let waitTs = meta.updatedAt ?? meta.createdAt
                let gate = LiveWaitingToolGate(
                    stepIndex: row.stepIndex,
                    toolName: meta.toolName ?? "tool",
                    waitingSince: waitTs.flatMap { ($0.isFinite && $0 > 0) ? Date(timeIntervalSince1970: $0) : nil }
                )
                if waitingGate == nil || gate.stepIndex >= waitingGate!.stepIndex { waitingGate = gate }
                continue
            }

            guard row.stepType == Self.plannerResponseStepType else { continue }
            let meta = parseMetadata(row.metadata)

            if row.status != Self.clearedStatusCode {
                if let ts = meta.completedAt ?? meta.updatedAt ?? meta.createdAt, ts.isFinite, ts > 0 {
                    if latestPlannerTsIdx == nil || row.stepIndex >= latestPlannerTsIdx! {
                        latestPlannerTsIdx = row.stepIndex
                        lastPlannerCompletedAt = Date(timeIntervalSince1970: ts)
                    }
                }
                let ctxUsed = meta.effectiveContextTokens
                if ctxUsed > 0 && (latestCtxIdx == nil || row.stepIndex >= latestCtxIdx!) {
                    latestCtxIdx = row.stepIndex
                    latestCtxUsed = ctxUsed
                    let denom = Double(meta.inputTokens) + Double(meta.cacheReadTokens)
                    latestCacheHit = denom > 0 ? Double(meta.cacheReadTokens) / denom : nil
                }
            }

            if row.status == Self.generatingStatusCode {
                if let startAt = meta.createdAt ?? meta.effectiveStreamStartedAt ?? lastObservedActivityAt, startAt.isFinite, startAt > 0 {
                    let cand = LiveGeneratingStep(stepIndex: row.stepIndex, startedAt: startAt, streamStartedAt: meta.effectiveStreamStartedAt,
                                                  streamedBytes: row.stepPayload.map(parseStreamedBytes) ?? 0,
                                                  modelHint: resolvedModelHint, lastObservedActivityAt: lastObservedActivityAt)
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

        var trailingFault: LiveStepFault? = nil
        if let latest = latestNotableRow,
           latest.stepType == Self.errorMessageStepType || latest.status == Self.errorStatusCode || latest.status == Self.invalidStatusCode {
            let rawReason = latest.errorDetails.flatMap(parseErrorDetailsReason)
                ?? (latest.stepType == Self.errorMessageStepType ? latest.stepPayload.flatMap(parseErrorMessagePayloadReason) : nil)
            let safeReason = rawReason.flatMap(redactFaultReason)
                ?? (latest.status == Self.invalidStatusCode ? "INVALID STEP" : nil)
            trailingFault = LiveStepFault(stepIndex: latest.stepIndex, stepType: latest.stepType, status: latest.status, shortReason: safeReason)
        }

        return ConversationDBTelemetry(
            completedSamples: samples,
            activeGeneratingStep: activeGen,
            lastObservedActivityAt: lastObservedActivityAt,
            activeWaitingToolGate: waitingGate,
            trailingFault: trailingFault,
            compactionCount: compactionCount,
            latestCheckpointStepIndex: latestCheckpointIdx,
            lastPlannerCompletedAt: lastPlannerCompletedAt,
            runtimeContextLimit: genMeta?.contextLimit,
            latestModelId: genMeta?.modelId,
            latestContextUsedTokens: latestCtxUsed,
            latestCacheHitRatio: latestCacheHit,
            latestStepIndex: latestNotableRow?.stepIndex
        )
    }

    public static func decodeGenMetadataContextLimit(_ data: Data) -> Int? {
        parseGenMetadata(data).contextLimit
    }

    public static func redactFaultReason(_ raw: String) -> String? {
        let firstLine = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? raw
        let trimmed = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let low = trimmed.lowercased()
        if low.contains("429") || low.contains("resource_exhausted") || low.contains("rate limit") || low.contains("quota") {
            return "429 RATE LIMIT"
        }
        if low.contains("503") || low.contains("unavailable") || low.contains("overloaded") { return "503 UNAVAILABLE" }
        if low.contains("504") || low.contains("deadline_exceeded") || low.contains("timed out") || low.contains("timeout") { return "TIMEOUT" }
        if low.contains("500") || low.contains("internal error") || low.contains("status: internal") { return "500 INTERNAL" }
        if low.contains("401") || low.contains("403") || low.contains("unauthenticated") || low.contains("permission_denied") { return "AUTH ERROR" }
        if low.contains("400") || low.contains("invalid_argument") { return "400 INVALID" }
        if low.contains("stream reading") { return "STREAM ERROR" }
        if low.contains("transport error") { return "TRANSPORT ERROR" }
        if low.contains("context") && (low.contains("limit") || low.contains("length") || low.contains("exceed") || low.contains("window")) {
            return "CONTEXT LIMIT"
        }
        if low.contains("ya29.") || low.contains("bearer ") || low.contains("sk-") { return "AUTH ERROR" }
        // Strip file paths and URLs so local filesystem or user content never leaks.
        var out = ""
        for token in trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }) {
            let s = String(token)
            if s.hasPrefix("/") || s.hasPrefix("~/") || s.contains("://") || s.contains("/Users/") || s.contains("\\") { break }
            if !out.isEmpty { out.append(" ") }
            out.append(s)
            if out.count >= 40 { break }
        }
        let clean = out.trimmingCharacters(in: CharacterSet(charactersIn: " :;,-\"'"))
        guard !clean.isEmpty else { return "STEP ERROR" }
        return clean.count > 40 ? String(clean.prefix(40)) : clean
    }

    // MARK: - Bounds-Checked Pure Protobuf Wire Helpers

    @inline(__always)
    private static func readTag(_ buf: UnsafeRawBufferPointer, _ c: inout Int, _ end: Int) -> (f: UInt64, w: UInt64)? {
        guard let tag = readVarint(buf, cursor: &c, end: end) else { return nil }
        let f = tag >> 3; return f > 0 ? (f, tag & 0x07) : nil
    }

    private static func readUTF8(_ buf: UnsafeRawBufferPointer, _ start: Int, _ end: Int, maxBytes: Int = 256) -> String? {
        guard end > start, let base = buf.baseAddress else { return nil }
        let len = min(end &- start, maxBytes)
        let ptr = base.advanced(by: start).assumingMemoryBound(to: UInt8.self)
        let str = String(decoding: UnsafeBufferPointer(start: ptr, count: len), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return str.isEmpty ? nil : str
    }

    private static func parseGenMetadata(_ data: Data) -> (contextLimit: Int?, modelId: String?) {
        guard !data.isEmpty else { return (nil, nil) }
        var limit: Int? = nil, modelId: String? = nil
        data.withUnsafeBytes { buf in
            var c = 0, end = buf.count
            while c < end {
                guard let (f, w) = readTag(buf, &c, end) else { break }
                if f == 1 && w == 2 {
                    guard let (s1, e1) = readLen(buf, &c, end) else { return }
                    var c1 = s1
                    while c1 < e1 {
                        guard let (f1, w1) = readTag(buf, &c1, e1) else { break }
                        if f1 == 19 && w1 == 2 {
                            guard let (ms, me) = readLen(buf, &c1, e1) else { break }
                            if let s = readUTF8(buf, ms, me, maxBytes: 128) { modelId = s }
                        } else if f1 == 9 && w1 == 2 {
                            guard let (s9, e9) = readLen(buf, &c1, e1) else { break }
                            var c9 = s9
                            while c9 < e9 {
                                guard let (f9, w9) = readTag(buf, &c9, e9) else { break }
                                if f9 == 10 && w9 == 2 {
                                    guard let (s10, e10) = readLen(buf, &c9, e9) else { break }
                                    var c10 = s10
                                    while c10 < e10 {
                                        guard let (f10, w10) = readTag(buf, &c10, e10) else { break }
                                        if f10 == 4 && w10 == 0 {
                                            guard let v = readVarint(buf, cursor: &c10, end: e10) else { break }
                                            let cl = clampNonNeg(v)
                                            if cl >= Self.minPlausibleContextLimit && cl <= Self.maxPlausibleContextLimit {
                                                limit = cl
                                            }
                                        } else if !skipField(w10, buf, &c10, e10) { break }
                                    }
                                } else if !skipField(w9, buf, &c9, e9) { break }
                            }
                        } else if !skipField(w1, buf, &c1, e1) { break }
                    }
                } else if !skipField(w, buf, &c, end) { return }
            }
        }
        return (limit, modelId)
    }

    private static func parseErrorDetailsReason(_ data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        var shortReason: String? = nil, fallbackMsg: String? = nil
        data.withUnsafeBytes { buf in
            var c = 0, end = buf.count
            while c < end {
                guard let (f, w) = readTag(buf, &c, end) else { break }
                if (f == 2 || f == 3) && w == 2 {
                    guard let (s, e) = readLen(buf, &c, end) else { return }
                    if let txt = readUTF8(buf, s, e, maxBytes: 256) {
                        if f == 3 { shortReason = txt } else if fallbackMsg == nil { fallbackMsg = txt }
                    }
                } else if !skipField(w, buf, &c, end) { return }
            }
        }
        return shortReason ?? fallbackMsg
    }

    private static func parseErrorMessagePayloadReason(_ data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        var shortReason: String? = nil, fallbackMsg: String? = nil
        data.withUnsafeBytes { buf in
            var c = 0, end = buf.count
            while c < end {
                guard let (f, w) = readTag(buf, &c, end) else { break }
                if f == 24 && w == 2 {
                    guard let (s24, e24) = readLen(buf, &c, end) else { return }
                    var c24 = s24
                    while c24 < e24 {
                        guard let (f24, w24) = readTag(buf, &c24, e24) else { break }
                        if f24 == 3 && w24 == 2 {
                            guard let (s3, e3) = readLen(buf, &c24, e24) else { break }
                            var c3 = s3
                            while c3 < e3 {
                                guard let (f3, w3) = readTag(buf, &c3, e3) else { break }
                                if (f3 == 2 || f3 == 3) && w3 == 2 {
                                    guard let (ts, te) = readLen(buf, &c3, e3) else { break }
                                    if let txt = readUTF8(buf, ts, te, maxBytes: 256) {
                                        if f3 == 3 { shortReason = txt } else if fallbackMsg == nil { fallbackMsg = txt }
                                    }
                                } else if !skipField(w3, buf, &c3, e3) { break }
                            }
                        } else if !skipField(w24, buf, &c24, e24) { break }
                    }
                } else if !skipField(w, buf, &c, end) { return }
            }
        }
        return shortReason ?? fallbackMsg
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
                            else if f == 7 { out.completedAt = ts } else { out.updatedAt = ts }
                        }
                    case 4:
                        // ToolCall { field 2 = tool_name }; never decode field 3 args_json
                        guard let (s, e) = readLen(buf, &c, end) else { return }
                        var tc = s
                        while tc < e {
                            guard let (tf, tw) = readTag(buf, &tc, e) else { break }
                            if tf == 2 && tw == 2 {
                                guard let (ns, ne) = readLen(buf, &tc, e) else { break }
                                if let name = readUTF8(buf, ns, ne, maxBytes: 96) { out.toolName = name }
                            } else if !skipField(tw, buf, &tc, e) { break }
                        }
                    case 9:
                        guard let (s, e) = readLen(buf, &c, end) else { return }
                        var u = s
                        while u < e {
                            guard let (uf, uw) = readTag(buf, &u, e) else { break }
                            if uw == 0 {
                                guard let v = readVarint(buf, cursor: &u, end: e) else { break }
                                let cl = clampNonNeg(v)
                                switch uf {
                                case 2: out.inputTokens = cl
                                case 3: out.outputTokens = cl
                                case 4: out.cacheWriteTokens = cl
                                case 5: out.cacheReadTokens = cl
                                case 9: out.thinkingTokens = cl
                                case 10: out.responseTokens = cl
                                default: break
                                }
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

private extension String {
    var nilIfBlank: String? { isEmpty ? nil : self }
}

public struct LiveTPSSnapshot: Equatable, Sendable {
    public let currentTPS: Double, peakTPS: Double, perSessionTPS: [String: Double], sparkline: [Double]
    public let isWorking: Bool, shouldShowInNotch: Bool, shouldShowInMenuBar: Bool, activeSubagentCount: Int
    public let activeGeneratingCount: Int, thinkingSessionCount: Int
    public var isPrefillThinking: Bool {
        isWorking && !shouldShowInNotch && (thinkingSessionCount > 0 || (activeGeneratingCount > 0 && currentTPS < LiveTPSTracker.notchHideThreshold))
    }
    public static let idle = LiveTPSSnapshot(
        currentTPS: 0, peakTPS: 0, perSessionTPS: [:], sparkline: [],
        isWorking: false, shouldShowInNotch: false, shouldShowInMenuBar: false,
        activeSubagentCount: 0, activeGeneratingCount: 0, thinkingSessionCount: 0
    )
    public init(
        currentTPS: Double, peakTPS: Double, perSessionTPS: [String: Double], sparkline: [Double],
        isWorking: Bool, shouldShowInNotch: Bool? = nil, shouldShowInMenuBar: Bool? = nil,
        activeSubagentCount: Int = 0, activeGeneratingCount: Int = 0, thinkingSessionCount: Int = 0
    ) {
        self.currentTPS = currentTPS; self.peakTPS = peakTPS; self.perSessionTPS = perSessionTPS; self.sparkline = sparkline; self.isWorking = isWorking
        self.shouldShowInNotch = shouldShowInNotch ?? (isWorking && currentTPS >= LiveTPSTracker.notchShowThreshold)
        self.shouldShowInMenuBar = shouldShowInMenuBar ?? (isWorking && currentTPS >= LiveTPSTracker.menuBarShowThreshold)
        self.activeSubagentCount = max(0, activeSubagentCount)
        self.activeGeneratingCount = max(0, activeGeneratingCount)
        self.thinkingSessionCount = max(0, thinkingSessionCount)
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

    /// Resets aggregate sparkline, per-session states, and hysteresis flags (R3 P1-1: called on source auth change
    /// so disabled external source TPS peaks/curves never resurface on subsequent AGY scans).
    public mutating func reset() {
        sparkline.removeAll(keepingCapacity: false)
        lastSparklineAppendAt = nil
        sessionStates.removeAll(keepingCapacity: false)
        isShowingInNotch = false
        isShowingInMenuBar = false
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

    @inline(__always)
    private static func isGeneratingStepHung(_ gen: LiveGeneratingStep, now: Double) -> Bool {
        let origin = gen.streamStartedAt ?? gen.startedAt
        let elapsed = (now.isFinite && origin.isFinite) ? max(0.0, now - origin) : 0.0
        let actAge: Double? = (now.isFinite && gen.lastObservedActivityAt?.isFinite == true) ? max(0.0, now - gen.lastObservedActivityAt!) : nil
        return elapsed > Self.hungStreamHardLimitSeconds || (elapsed > Self.hungStreamSoftLimitSeconds && (actAge ?? elapsed) > Self.hungStreamStaleActivitySeconds)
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
        var currentTPS = 0.0, activeGenerating = 0, thinkingSessions = 0

        for sid in busySessionIds {
            let raw = samplesBySession[sid] ?? []
            let valid = Self.isSortedAndValid(raw) ? raw : raw.filter { $0.outputTokens > 0 && $0.timestamp.isFinite }
                .sorted { $0.stepIndex != $1.stepIndex ? $0.stepIndex < $1.stepIndex : $0.timestamp < $1.timestamp }
            let genStep = hasGen ? generatingBySession[sid] : nil
            let tps = Self.updateSessionEntry(
                state: &sessionStates[sid, default: SessionState()], sortedSamples: valid,
                generatingStep: genStep, modelHint: hasHint ? modelHintBySession[sid] : nil,
                now: now, finiteNow: finiteNow, windowSeconds: winSec
            )
            perSession[sid] = tps; currentTPS += tps
            if let gen = genStep, !Self.isGeneratingStepHung(gen, now: now) {
                activeGenerating &+= 1
                if gen.isPrefillThinking || (gen.streamedBytes == 0 && tps < Self.notchHideThreshold) {
                    thinkingSessions &+= 1
                }
            }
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
        return LiveTPSSnapshot(
            currentTPS: currentTPS, peakTPS: peakTPS, perSessionTPS: perSession, sparkline: sparkline,
            isWorking: true, shouldShowInNotch: isShowingInNotch, shouldShowInMenuBar: isShowingInMenuBar,
            activeSubagentCount: activeSubs, activeGeneratingCount: activeGenerating, thinkingSessionCount: thinkingSessions
        )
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
            if Self.isGeneratingStepHung(gen, now: now) {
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

// MARK: - Notch Live Telemetry Wing Resolution (waiting(tool) > streaming > thinking > done > fallback)

public enum NotchCompactRightMode: Equatable, Sendable {
    case waiting(sessionId: String, workspace: String, surface: String?, needsConfirm: Bool, toolTag: String?)
    case streaming(tps: Double)
    case thinking(count: Int)
    case done(sessionId: String, workspace: String, surface: String?)
    case fallbackValue

    public var leftWorkspace: String? {
        switch self {
        case .waiting(_, let ws, _, _, _), .done(_, let ws, _): return ws
        case .streaming, .thinking, .fallbackValue: return nil
        }
    }
}

public enum NotchCompactWingPresentation: Equatable, Sendable {
    case alert(NotchWingPresentation, abbreviatedToolTag: String?)
    case streaming(tps: Double)
    case thinking(count: Int)
    case done(NotchWingPresentation)
    case fallbackValue

    public var leftWorkspace: String? {
        switch self {
        case .alert(let p, _), .done(let p): return p.workspace
        case .streaming, .thinking, .fallbackValue: return nil
        }
    }
}

public enum NotchLiveTelemetryWingResolver {
    public static func resolve(
        activeWing: NotchWingKind?,
        waitingToolName: String?,
        liveTPS: LiveTPSSnapshot
    ) -> NotchCompactRightMode {
        if case .waiting(let sid, let ws, let surf, let needsConfirm) = activeWing {
            let trimmed = waitingToolName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let tag = (trimmed?.isEmpty == false) ? LiveWaitingToolGate.abbreviateToolName(trimmed!) : nil
            return .waiting(sessionId: sid, workspace: ws, surface: surf, needsConfirm: needsConfirm, toolTag: tag)
        }
        if liveTPS.shouldShowInNotch {
            return .streaming(tps: liveTPS.currentTPS)
        }
        if liveTPS.isPrefillThinking {
            let n = liveTPS.thinkingSessionCount > 0 ? liveTPS.thinkingSessionCount : liveTPS.activeGeneratingCount
            return .thinking(count: max(1, n))
        }
        if case .done(let sid, let ws, let surf) = activeWing {
            return .done(sessionId: sid, workspace: ws, surface: surf)
        }
        return .fallbackValue
    }

    /// Stage 2 typed wing resolver separating `ownerSessionKey` from `triggerSource` and `delegationKey`,
    /// preserving exact priority: `alert > streaming > thinking > done > fallbackValue`.
    public static func resolvePresentation(
        activePresentation: NotchWingPresentation?,
        liveTPS: LiveTPSSnapshot
    ) -> NotchCompactWingPresentation {
        if let p = activePresentation, !p.isDone {
            let rawTool = p.toolTag?.trimmingCharacters(in: .whitespacesAndNewlines)
            let abbr = (rawTool?.isEmpty == false) ? LiveWaitingToolGate.abbreviateToolName(rawTool!) : nil
            return .alert(p, abbreviatedToolTag: abbr)
        }
        if liveTPS.shouldShowInNotch {
            return .streaming(tps: liveTPS.currentTPS)
        }
        if liveTPS.isPrefillThinking {
            let n = liveTPS.thinkingSessionCount > 0 ? liveTPS.thinkingSessionCount : liveTPS.activeGeneratingCount
            return .thinking(count: max(1, n))
        }
        if let p = activePresentation, p.isDone {
            return .done(p)
        }
        return .fallbackValue
    }
}
