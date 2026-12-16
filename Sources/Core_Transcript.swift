import Foundation

// MARK: - Antigravity transcript & annotation parsing — pure core

public enum TranscriptStepType: String, Codable, Equatable, Sendable {
    case userInput = "USER_INPUT", plannerResponse = "PLANNER_RESPONSE"
    case systemMessage = "SYSTEM_MESSAGE", generic = "GENERIC"
    case checkpoint = "CHECKPOINT", errorMessage = "ERROR_MESSAGE", unknown = "UNKNOWN"
    public init(rawStepType: String?) {
        self = rawStepType.flatMap { TranscriptStepType(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()) } ?? .unknown
    }
}

public enum TranscriptStepStatus: String, Codable, Equatable, Sendable {
    case running = "RUNNING", done = "DONE", error = "ERROR", invalid = "INVALID", unknown = "UNKNOWN"
    public init(rawStatus: String?) {
        self = rawStatus.flatMap { TranscriptStepStatus(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()) } ?? .unknown
    }
}

public struct TranscriptStep: Equatable, Sendable {
    public let stepIndex: Int, source: String?, type: TranscriptStepType, status: TranscriptStepStatus, createdAt: Date?, model: String?
    public let inputTokens: Int, outputTokens: Int, cacheReadTokens: Int, cacheWriteTokens: Int
    public let userInstruction: String?, toolNames: [String], hasAskQuestion: Bool, invokesSubagent: Bool

    public var totalTokens: Int { TranscriptParse.saturatingTotal(inputTokens, outputTokens, cacheReadTokens, cacheWriteTokens) }

    public init(
        stepIndex: Int, source: String? = nil, type: TranscriptStepType, status: TranscriptStepStatus,
        createdAt: Date? = nil, model: String? = nil, inputTokens: Int = 0, outputTokens: Int = 0,
        cacheReadTokens: Int = 0, cacheWriteTokens: Int = 0, userInstruction: String? = nil,
        toolNames: [String] = [], hasAskQuestion: Bool = false, invokesSubagent: Bool = false
    ) {
        self.stepIndex = stepIndex; self.source = source; self.type = type; self.status = status
        self.createdAt = createdAt; self.model = model
        self.inputTokens = inputTokens; self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens; self.cacheWriteTokens = cacheWriteTokens
        self.userInstruction = userInstruction; self.toolNames = toolNames
        self.hasAskQuestion = hasAskQuestion; self.invokesSubagent = invokesSubagent
    }
}

public typealias TranscriptTailState = TranscriptSummary

public struct TranscriptSummary: Equatable, Sendable {
    public let title: String?, instruction: String?, lastStepType: TranscriptStepType?, lastStepStatus: TranscriptStepStatus?
    public let lastStepAt: Date?, lastModel: String?, pendingToolNames: [String], isWaitingForQuestion: Bool
    public var latestModel: String?, latestContextUsedTokens: Int?, latestCacheHitRatio: Double?, recentOutputSamples: [OutputTokenSample]
    public let lastStepIndex: Int?, lastPlannerTimestamp: Date?, checkpointCount: Int
    public let liveActivity: String?
    public var lastStepHadError: Bool {
        lastStepType == .errorMessage || lastStepStatus == .error || lastStepStatus == .invalid
    }
    public static let empty = TranscriptSummary(title: nil, instruction: nil)

    public init(
        title: String?, instruction: String?, lastStepType: TranscriptStepType? = nil, lastStepStatus: TranscriptStepStatus? = nil,
        lastStepAt: Date? = nil, lastModel: String? = nil, pendingToolNames: [String] = [], isWaitingForQuestion: Bool = false,
        latestModel: String? = nil, latestContextUsedTokens: Int? = nil, latestCacheHitRatio: Double? = nil, recentOutputSamples: [OutputTokenSample] = [],
        lastStepIndex: Int? = nil, lastPlannerTimestamp: Date? = nil, checkpointCount: Int = 0, liveActivity: String? = nil
    ) {
        self.title = title; self.instruction = instruction; self.lastStepType = lastStepType; self.lastStepStatus = lastStepStatus
        self.lastStepAt = lastStepAt; self.lastModel = lastModel ?? latestModel; self.pendingToolNames = pendingToolNames
        self.isWaitingForQuestion = isWaitingForQuestion; self.latestModel = latestModel ?? lastModel
        self.latestContextUsedTokens = latestContextUsedTokens; self.latestCacheHitRatio = latestCacheHitRatio
        self.recentOutputSamples = recentOutputSamples
        self.lastStepIndex = lastStepIndex; self.lastPlannerTimestamp = lastPlannerTimestamp; self.checkpointCount = max(0, checkpointCount)
        self.liveActivity = liveActivity.flatMap(CoreKit.nonEmpty)
    }

    public func inferredStatus(notFullyIdle: Bool? = nil, now: Date? = nil, busyRecencySeconds: TimeInterval = 180) -> (status: SessionStatus, waitingFor: String?) {
        if isWaitingForQuestion { return (.waiting, "input needed") }
        if lastStepStatus == .running || notFullyIdle == true { return (.busy, nil) }
        if notFullyIdle == false || lastStepHadError { return (.idle, nil) }
        let isRecent = (now != nil && lastStepAt != nil) ? (now!.timeIntervalSince(lastStepAt!) <= busyRecencySeconds) : true
        return (isRecent && (!pendingToolNames.isEmpty || (lastStepType == .userInput && lastStepStatus == .done))) ? (.busy, nil) : (.idle, nil)
    }
}

public enum TranscriptParse {
    private static let questionToolNames: Set<String> = ["ask_question", "ask_user", "ask_followup_question"]
    private static let subagentToolNames: Set<String> = ["invoke_subagent", "define_subagent", "swarm", "run_workflow"]
    public static let junkPrefixes = [
        "<task-notification", "<local-command", "<command-name", "<command-message",
        "<system-reminder", "<SYSTEM_MESSAGE>", "[Request interrupted", "Caveat:",
        "The following is a <SYSTEM_MESSAGE>",
    ]

    @inline(__always)
    internal static func saturatingTotal(_ a: Int, _ b: Int, _ c: Int, _ d: Int) -> Int {
        let r1 = a.addingReportingOverflow(b); let s1 = r1.overflow ? Int.max : r1.partialValue
        let r2 = s1.addingReportingOverflow(c); let s2 = r2.overflow ? Int.max : r2.partialValue
        let r3 = s2.addingReportingOverflow(d); return r3.overflow ? Int.max : r3.partialValue
    }

    public static func scan(_ buffer: Data, fileMtime: TimeInterval? = nil) -> TranscriptSummary {
        buffer.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return .empty }
            return scanBytes(UnsafeBufferPointer(start: base, count: raw.count), fileMtime: fileMtime)
        }
    }

    public static func scanBuffer(_ buf: UnsafeBufferPointer<UInt8>, fileMtime: TimeInterval? = nil) -> TranscriptSummary {
        scanBytes(buf, fileMtime: fileMtime)
    }

    public static func scan(text: String, fileMtime: TimeInterval? = nil) -> TranscriptSummary {
        AppDate.withReadOnlyUTF8(text) { scanBytes($0, fileMtime: fileMtime) }
    }

    public static func parseStep(_ line: String) -> TranscriptStep? {
        AppDate.withReadOnlyUTF8(line) { buf -> TranscriptStep? in
            guard let rec = scanLineObject(buf, start: 0, end: buf.count, decodeFull: true), rec.hasStep else { return nil }
            let tools: [String] = rec.toolCallsRange.map { var i = $0.start; return scanToolCalls(buf, &i, $0.end, collectNames: true).names } ?? []
            return TranscriptStep(
                stepIndex: rec.stepIndex, source: rec.sourceRange.flatMap { decodeJSONString(buf, $0) },
                type: rec.stepType, status: rec.status, createdAt: rec.createdAtEpoch.map(Date.init(timeIntervalSince1970:)),
                model: rec.modelRange.flatMap { decodeTrimmedString(buf, $0) },
                inputTokens: rec.inp, outputTokens: rec.out, cacheReadTokens: rec.cr, cacheWriteTokens: rec.cw,
                userInstruction: rec.stepType == .userInput ? rec.contentRange.flatMap { decodeJSONString(buf, $0) }.flatMap(extractUserRequest) : nil,
                toolNames: tools,
                hasAskQuestion: !tools.isEmpty && tools.contains { questionToolNames.contains($0) },
                invokesSubagent: !tools.isEmpty && tools.contains { subagentToolNames.contains($0) }
            )
        }
    }

    // MARK: - Zero-Copy UTF-8 Streaming Scanner

    private struct StrRange { let start: Int, end: Int, escaped: Bool }
    private struct LineRecord {
        var hasStep = false, stepIndex = 0, stepType: TranscriptStepType = .unknown, status: TranscriptStepStatus = .unknown
        var createdAtEpoch: Double? = nil, sourceRange: StrRange? = nil, modelRange: StrRange? = nil
        var contentRange: StrRange? = nil, aiTitleRange: StrRange? = nil, lastPromptRange: StrRange? = nil
        var toolCallsRange: (start: Int, end: Int)? = nil, toolCount = 0, rawTypeKind: UInt8 = 0
        var inp = 0, out = 0, cr = 0, cw = 0
    }

    private static func scanBytes(_ buf: UnsafeBufferPointer<UInt8>, fileMtime: TimeInterval?) -> TranscriptSummary {
        let maxTurnDur = 1800.0, epochFloor = 946_684_800.0, totalLen = buf.count
        guard totalLen > 0 else { return .empty }

        var titleRange: StrRange? = nil, instruction: String? = nil
        var hasLast = false, lastIdx = 0, lastType: TranscriptStepType = .unknown, lastStatus: TranscriptStepStatus = .unknown
        var lastEpoch: Double? = nil, lastPlannerEpoch: Double? = nil, checkpointCount = 0
        var lastStepModel: StrRange? = nil, lastSeenModel: StrRange? = nil, latestPlannerModel: StrRange? = nil
        var latestCtx: Int? = nil, latestCacheRatio: Double? = nil
        var samples: [Int: OutputTokenSample] = [:]
        var activeToolCount = 0, activeToolRange: (start: Int, end: Int)? = nil, completedTools = 0
        var latestToolRange: (start: Int, end: Int)? = nil
        var pIdx: Int? = nil, pStart = 0.0, pTok = 0, pExpTools = 0, pSeenGen = 0, pEndTs: Double? = nil

        @inline(__always) func recordPending(_ idx: Int, endTs: Double) {
            let d = endTs - pStart
            samples[idx] = OutputTokenSample(stepIndex: idx, timestamp: endTs, outputTokens: pTok, durationSeconds: d >= 1.0 ? d : nil)
            if lastPlannerEpoch == nil || endTs > lastPlannerEpoch! { lastPlannerEpoch = endTs }
        }

        var lineStart = 0
        while lineStart < totalLen {
            var lineEnd = totalLen
            if let base = buf.baseAddress, let nl = memchr(base.advanced(by: lineStart), 0x0A, totalLen &- lineStart) {
                lineEnd = UnsafePointer(nl.assumingMemoryBound(to: UInt8.self)) - base
            }
            var s = lineStart, e = lineEnd
            lineStart = lineEnd &+ 1
            while s < e && isJSONWS(buf[s]) { s &+= 1 }
            while e > s && isJSONWS(buf[e &- 1]) { e &-= 1 }
            guard s < e, buf[s] == 0x7B, buf[e &- 1] == 0x7D,
                  let rec = scanLineObject(buf, start: s, end: e, decodeFull: false) else { continue }

            if rec.rawTypeKind == 1, let r = rec.aiTitleRange, r.end > r.start { titleRange = r }
            else if rec.rawTypeKind == 2, let r = rec.lastPromptRange, let str = decodeJSONString(buf, r),
                    !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { instruction = str }

            if rec.hasStep {
                if let pi = pIdx, rec.stepIndex > pi {
                    if rec.stepType == .generic {
                        pSeenGen &+= 1
                        if let ts = rec.createdAtEpoch, ts >= pStart, (ts - pStart) <= maxTurnDur {
                            let ext = max(pEndTs ?? ts, ts); pEndTs = ext; recordPending(pi, endTs: ext)
                        }
                        if pSeenGen >= max(1, pExpTools) { pIdx = nil }
                    } else {
                        if (rec.stepType == .plannerResponse || (pExpTools > 0 && rec.stepType == .systemMessage)),
                           pSeenGen == 0, pEndTs == nil, let ts = rec.createdAtEpoch, ts >= pStart, (ts - pStart) <= maxTurnDur {
                            recordPending(pi, endTs: ts)
                        }
                        pIdx = nil
                    }
                }
                hasLast = true; lastIdx = rec.stepIndex; lastType = rec.stepType; lastStatus = rec.status; lastEpoch = rec.createdAtEpoch
                let hasModel = rec.modelRange.map { !isBlankRange(buf, $0) } ?? false
                lastStepModel = hasModel ? rec.modelRange : nil
                if hasModel { lastSeenModel = rec.modelRange }

                switch rec.stepType {
                case .userInput:
                    if let cr = rec.contentRange, let rawC = decodeJSONString(buf, cr), let p = extractUserRequest(rawC) { instruction = p }
                    activeToolCount = 0; activeToolRange = nil; completedTools = 0
                case .plannerResponse:
                    if hasModel { latestPlannerModel = rec.modelRange }
                    if let ts = rec.createdAtEpoch, lastPlannerEpoch == nil || ts > lastPlannerEpoch! { lastPlannerEpoch = ts }
                    let used = saturatingTotal(rec.inp, rec.out, rec.cr, rec.cw)
                    if used > 0 {
                        latestCtx = used
                        let denom = Double(rec.inp) + Double(rec.cr)
                        latestCacheRatio = denom > 0 ? Double(rec.cr) / denom : nil
                    }
                    if rec.out > 0, let ts = rec.createdAtEpoch {
                        samples[rec.stepIndex] = OutputTokenSample(stepIndex: rec.stepIndex, timestamp: ts, outputTokens: rec.out)
                        pIdx = rec.stepIndex; pStart = ts; pTok = rec.out; pExpTools = rec.toolCount; pSeenGen = 0; pEndTs = nil
                    }
                    activeToolCount = (rec.status == .error || rec.status == .invalid) ? 0 : rec.toolCount
                    activeToolRange = (rec.status == .error || rec.status == .invalid) ? nil : rec.toolCallsRange
                    if rec.toolCount > 0, let tr = rec.toolCallsRange { latestToolRange = tr }
                    completedTools = 0
                case .generic:
                    if rec.status == .done || rec.status == .error || rec.status == .invalid { completedTools &+= 1 }
                case .checkpoint:
                    checkpointCount &+= 1
                    activeToolCount = 0; activeToolRange = nil; completedTools = 0
                case .errorMessage:
                    activeToolCount = 0; activeToolRange = nil; completedTools = 0
                case .systemMessage, .unknown: break
                }
            } else if rec.rawTypeKind == 3 {
                if let txt = parseUserInstruction(String(decoding: UnsafeBufferPointer(rebasing: buf[s..<e]), as: UTF8.self)) { instruction = txt }
            }
        }

        if let pi = pIdx, hasLast && lastIdx == pi, let mt = fileMtime, mt.isFinite, mt > epochFloor, mt >= pStart, (mt - pStart) <= maxTurnDur {
            recordPending(pi, endTs: mt)
        }
        let pendingTools: [String]
        if activeToolCount > 0 && completedTools < activeToolCount, let rng = activeToolRange {
            var i = rng.start
            let decoded = scanToolCalls(buf, &i, rng.end, collectNames: true).names
            pendingTools = completedTools >= decoded.count ? [] : Array(decoded.dropFirst(completedTools))
        } else { pendingTools = [] }

        let liveActivity: String? = {
            let activityRange = activeToolRange ?? latestToolRange
            if let rng = activityRange, let extracted = extractLiveActivityFromToolCalls(buf, start: rng.start, end: rng.end, dropCompleted: activeToolRange != nil ? completedTools : 0) {
                return extracted
            }
            if let firstPending = pendingTools.first(where: { $0 != "swarm_wait" && $0 != "update_steps" }) {
                return SessionLogic.formatLiveActivity(toolName: firstPending, arguments: nil, rawInput: nil)
            }
            if hasLast && lastType == .plannerResponse && lastStatus == .running {
                return "Thinking…"
            }
            return nil
        }()

        let lastModel = (lastStepModel ?? lastSeenModel).flatMap { decodeTrimmedString(buf, $0) }
        let sorted = samples.values.sorted { $0.stepIndex != $1.stepIndex ? $0.stepIndex < $1.stepIndex : $0.timestamp < $1.timestamp }
        return TranscriptSummary(
            title: cleaned(titleRange.flatMap { decodeJSONString(buf, $0) }), instruction: cleaned(instruction),
            lastStepType: hasLast ? lastType : nil, lastStepStatus: hasLast ? lastStatus : nil,
            lastStepAt: hasLast ? lastEpoch.map(Date.init(timeIntervalSince1970:)) : nil, lastModel: lastModel,
            pendingToolNames: pendingTools, isWaitingForQuestion: !pendingTools.isEmpty && pendingTools.contains { questionToolNames.contains($0) },
            latestModel: latestPlannerModel.flatMap { decodeTrimmedString(buf, $0) } ?? lastModel,
            latestContextUsedTokens: latestCtx, latestCacheHitRatio: latestCacheRatio, recentOutputSamples: Array(sorted.suffix(12)),
            lastStepIndex: hasLast ? lastIdx : nil,
            lastPlannerTimestamp: lastPlannerEpoch.map(Date.init(timeIntervalSince1970:)),
            checkpointCount: checkpointCount,
            liveActivity: liveActivity
        )
    }

    private static func extractLiveActivityFromToolCalls(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        dropCompleted: Int
    ) -> String? {
        guard start >= 0, end > start, end <= buf.count, (end - start) <= 65_536 else { return nil }
        guard let base = buf.baseAddress else { return nil }
        let data = Data(bytes: base.advanced(by: start), count: end - start)
        guard let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]], !arr.isEmpty else { return nil }
        let slice = dropCompleted > 0 && dropCompleted < arr.count ? Array(arr.dropFirst(dropCompleted)) : arr
        let candidates = slice.isEmpty ? arr : slice
        for tc in candidates.reversed() {
            guard let rawName = CoreKit.nonEmptyStr(tc, "name", "tool_name") else { continue }
            let norm = rawName.hasPrefix("default_api:") ? String(rawName.dropFirst(12)) : rawName
            if norm == "swarm_wait" || norm == "update_steps" { continue }
            let args: [String: Any]? = {
                if let d = tc["arguments"] as? [String: Any] { return d }
                if let d = tc["args"] as? [String: Any] { return d }
                if let s = tc["arguments"] as? String { return CoreKit.jsonDict(s) }
                if let s = tc["args"] as? String { return CoreKit.jsonDict(s) }
                return nil
            }()
            let rawInput = (tc["arguments"] as? String) ?? (tc["args"] as? String)
            if let formatted = SessionLogic.formatLiveActivity(toolName: norm, arguments: args, rawInput: rawInput) {
                return formatted
            }
        }
        return nil
    }

    // MARK: - Single-Pass UTF-8 JSON Line Parser

    @inline(__always) private static func isJSONWS(_ b: UInt8) -> Bool { b <= 0x20 && (b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D) }
    @inline(__always) private static func skipWS(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) { while i < end && isJSONWS(buf[i]) { i &+= 1 } }
    @inline(__always) private static func hexDigit(_ b: UInt8) -> UInt8? {
        if b >= 48 && b <= 57 { return b &- 48 }
        if b >= 65 && b <= 70 { return b &- 55 }
        return (b >= 97 && b <= 102) ? (b &- 87) : nil
    }

    @inline(__always)
    private static func scanJSONString(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) -> StrRange? {
        guard i < end, buf[i] == 0x22 else { return nil }
        i &+= 1; let start = i; var escaped = false
        if let base = buf.baseAddress {
            let raw = UnsafeRawPointer(base)
            while i &+ 8 <= end {
                let w = raw.loadUnaligned(fromByteOffset: i, as: UInt64.self)
                let q = w ^ 0x2222_2222_2222_2222, bs = w ^ 0x5C5C_5C5C_5C5C_5C5C
                let hit = ((w &- 0x2020_2020_2020_2020) & ~w | (q &- 0x0101_0101_0101_0101) & ~q | (bs &- 0x0101_0101_0101_0101) & ~bs) & 0x8080_8080_8080_8080
                if hit == 0 { i &+= 8; continue }
                i &+= hit.trailingZeroBitCount >> 3
                let b = buf[i]
                if b == 0x22 { let strEnd = i; i &+= 1; return StrRange(start: start, end: strEnd, escaped: escaped) }
                if b == 0x5C { escaped = true; i &+= 2; if i > end { return nil }; continue }
                return nil
            }
        }
        while i < end {
            let b = buf[i]
            if b == 0x22 { let strEnd = i; i &+= 1; return StrRange(start: start, end: strEnd, escaped: escaped) }
            if b == 0x5C { escaped = true; i &+= 2; if i > end { return nil }; continue }
            if b < 0x20 { return nil }
            i &+= 1
        }
        return nil
    }

    private static func skipJSONValue(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int, depth: Int = 0) -> Bool {
        guard depth <= 128 else { return false }
        skipWS(buf, &i, end); guard i < end else { return false }
        switch buf[i] {
        case 0x22: return scanJSONString(buf, &i, end) != nil
        case 0x7B, 0x5B:
            let isObj = buf[i] == 0x7B, close: UInt8 = isObj ? 0x7D : 0x5D
            i &+= 1; skipWS(buf, &i, end)
            if i < end && buf[i] == close { i &+= 1; return true }
            while i < end {
                if isObj {
                    skipWS(buf, &i, end); guard scanJSONString(buf, &i, end) != nil else { return false }
                    skipWS(buf, &i, end); guard i < end, buf[i] == 0x3A else { return false }; i &+= 1
                }
                guard skipJSONValue(buf, &i, end, depth: depth + 1) else { return false }
                skipWS(buf, &i, end); guard i < end else { return false }
                if buf[i] == 0x2C { i &+= 1; continue }
                if buf[i] == close { i &+= 1; return true }
                return false
            }
            return false
        case 0x74: guard i &+ 4 <= end, buf[i &+ 1] == 0x72, buf[i &+ 2] == 0x75, buf[i &+ 3] == 0x65 else { return false }; i &+= 4; return true
        case 0x66: guard i &+ 5 <= end, buf[i &+ 1] == 0x61, buf[i &+ 2] == 0x6C, buf[i &+ 3] == 0x73, buf[i &+ 4] == 0x65 else { return false }; i &+= 5; return true
        case 0x6E: guard i &+ 4 <= end, buf[i &+ 1] == 0x75, buf[i &+ 2] == 0x6C, buf[i &+ 3] == 0x6C else { return false }; i &+= 4; return true
        case 0x2D, 0x30...0x39: return skipJSONNumber(buf, &i, end)
        default: return false
        }
    }

    private static func skipJSONNumber(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) -> Bool {
        if i < end && buf[i] == 0x2D { i &+= 1 }
        guard i < end else { return false }
        if buf[i] == 0x30 { i &+= 1 }
        else if buf[i] >= 0x31 && buf[i] <= 0x39 { while i < end && buf[i] >= 0x30 && buf[i] <= 0x39 { i &+= 1 } }
        else { return false }
        if i < end && buf[i] == 0x2E {
            i &+= 1; let fs = i; while i < end && buf[i] >= 0x30 && buf[i] <= 0x39 { i &+= 1 }; if i == fs { return false }
        }
        if i < end && (buf[i] == 0x65 || buf[i] == 0x45) {
            i &+= 1; if i < end && (buf[i] == 0x2B || buf[i] == 0x2D) { i &+= 1 }
            let es = i; while i < end && buf[i] >= 0x30 && buf[i] <= 0x39 { i &+= 1 }; if i == es { return false }
        }
        return true
    }

    private static func parseJSONInt(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) -> (ok: Bool, value: Int?) {
        skipWS(buf, &i, end); guard i < end else { return (false, nil) }
        guard buf[i] == 0x2D || (buf[i] >= 0x30 && buf[i] <= 0x39) else { return (skipJSONValue(buf, &i, end), nil) }
        let start = i; guard skipJSONNumber(buf, &i, end) else { return (false, nil) }
        var neg = false, p = start, val: Int64 = 0
        if buf[p] == 0x2D { neg = true; p &+= 1 }
        while p < i {
            let c = buf[p]; if c < 0x30 || c > 0x39 { return (true, nil) }
            let (m, ov1) = val.multipliedReportingOverflow(by: 10), (a, ov2) = m.addingReportingOverflow(Int64(c &- 0x30))
            if ov1 || ov2 { return (true, nil) }
            val = a; p &+= 1
        }
        return (true, neg ? Int(-val) : Int(val))
    }

    @inline(__always)
    private static func eqASCII(_ buf: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int, _ lit: StaticString, upper: Bool = false) -> Bool {
        var a = s, b = e
        if upper { while a < b && isJSONWS(buf[a]) { a &+= 1 }; while b > a && isJSONWS(buf[b &- 1]) { b &-= 1 } }
        let len = b &- a; guard len == lit.utf8CodeUnitCount else { return false }
        return lit.withUTF8Buffer { lb in
            for k in 0..<len {
                var c = buf[a &+ k]; if upper && c >= 97 && c <= 122 { c &-= 32 }
                if c != lb[k] { return false }
            }
            return true
        }
    }

    @inline(__always)
    private static func isBlankRange(_ buf: UnsafeBufferPointer<UInt8>, _ r: StrRange) -> Bool {
        if r.escaped { return decodeTrimmedString(buf, r) == nil }
        var s = r.start; while s < r.end && isJSONWS(buf[s]) { s &+= 1 }; return s == r.end
    }

    private static func decodeTrimmedString(_ buf: UnsafeBufferPointer<UInt8>, _ r: StrRange) -> String? {
        if !r.escaped {
            var s = r.start, e = r.end
            while s < e && isJSONWS(buf[s]) { s &+= 1 }; while e > s && isJSONWS(buf[e &- 1]) { e &-= 1 }
            guard s < e else { return nil }
            if buf[s] < 128 && buf[e &- 1] < 128 { return String(decoding: UnsafeBufferPointer(rebasing: buf[s..<e]), as: UTF8.self) }
        }
        guard let raw = decodeJSONString(buf, r) else { return nil }
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    private static func decodeJSONString(_ buf: UnsafeBufferPointer<UInt8>, _ r: StrRange) -> String? {
        if !r.escaped { return String(decoding: UnsafeBufferPointer(rebasing: buf[r.start..<r.end]), as: UTF8.self) }
        var out: [UInt8] = []; out.reserveCapacity(r.end &- r.start)
        var i = r.start
        @inline(__always) func hex4(_ p: Int) -> UInt16? {
            guard let d0 = hexDigit(buf[p]), let d1 = hexDigit(buf[p &+ 1]), let d2 = hexDigit(buf[p &+ 2]), let d3 = hexDigit(buf[p &+ 3]) else { return nil }
            return (UInt16(d0) << 12) | (UInt16(d1) << 8) | (UInt16(d2) << 4) | UInt16(d3)
        }
        while i < r.end {
            let b = buf[i]; if b != 0x5C { out.append(b); i &+= 1; continue }
            i &+= 1; guard i < r.end else { return nil }
            switch buf[i] {
            case 0x22, 0x5C, 0x2F: out.append(buf[i]); i &+= 1
            case 0x62: out.append(0x08); i &+= 1; case 0x66: out.append(0x0C); i &+= 1
            case 0x6E: out.append(0x0A); i &+= 1; case 0x72: out.append(0x0D); i &+= 1; case 0x74: out.append(0x09); i &+= 1
            case 0x75:
                guard i &+ 5 <= r.end, let u1 = hex4(i &+ 1) else { return nil }
                i &+= 5; var sv = UInt32(u1)
                if (0xD800...0xDBFF).contains(u1), i &+ 6 <= r.end, buf[i] == 0x5C, buf[i &+ 1] == 0x75,
                   let u2 = hex4(i &+ 2), (0xDC00...0xDFFF).contains(u2) {
                    sv = 0x10000 + ((UInt32(u1 - 0xD800) << 10) | UInt32(u2 - 0xDC00)); i &+= 6
                }
                if let sc = UnicodeScalar(sv) { for u in sc.utf8 { out.append(u) } } else { out.append(contentsOf: [0xEF, 0xBF, 0xBD]) }
            default: return nil
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func scanToolCalls(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int, collectNames: Bool) -> (ok: Bool, count: Int, names: [String]) {
        skipWS(buf, &i, end); guard i < end else { return (false, 0, []) }
        guard buf[i] == 0x5B else { return (skipJSONValue(buf, &i, end), 0, []) }
        i &+= 1; skipWS(buf, &i, end)
        if i < end && buf[i] == 0x5D { i &+= 1; return (true, 0, []) }
        var count = 0, names: [String] = []
        while i < end {
            skipWS(buf, &i, end); guard i < end else { return (false, 0, []) }
            if buf[i] == 0x7B {
                i &+= 1; skipWS(buf, &i, end)
                var nameR: StrRange? = nil, toolR: StrRange? = nil
                if i < end && buf[i] == 0x7D { i &+= 1 }
                else {
                    while i < end {
                        skipWS(buf, &i, end); guard let k = scanJSONString(buf, &i, end) else { return (false, 0, []) }
                        skipWS(buf, &i, end); guard i < end, buf[i] == 0x3A else { return (false, 0, []) }; i &+= 1; skipWS(buf, &i, end)
                        if !k.escaped && i < end && buf[i] == 0x22 && eqASCII(buf, k.start, k.end, "name") {
                            guard let v = scanJSONString(buf, &i, end) else { return (false, 0, []) }; nameR = v
                        } else if !k.escaped && i < end && buf[i] == 0x22 && eqASCII(buf, k.start, k.end, "tool_name") {
                            guard let v = scanJSONString(buf, &i, end) else { return (false, 0, []) }; toolR = v
                        } else if !skipJSONValue(buf, &i, end) { return (false, 0, []) }
                        skipWS(buf, &i, end); guard i < end else { return (false, 0, []) }
                        if buf[i] == 0x2C { i &+= 1; continue }; if buf[i] == 0x7D { i &+= 1; break }; return (false, 0, [])
                    }
                }
                if let r = nameR ?? toolR, r.end > r.start {
                    if collectNames { if let s = decodeJSONString(buf, r), !s.isEmpty { names.append(s); count &+= 1 } }
                    else { count &+= 1 }
                }
            } else if !skipJSONValue(buf, &i, end) { return (false, 0, []) }
            skipWS(buf, &i, end); guard i < end else { return (false, 0, []) }
            if buf[i] == 0x2C { i &+= 1; continue }; if buf[i] == 0x5D { i &+= 1; return (true, count, names) }; return (false, 0, [])
        }
        return (false, 0, [])
    }

    private static func scanLineObject(_ buf: UnsafeBufferPointer<UInt8>, start: Int, end: Int, decodeFull: Bool) -> LineRecord? {
        var i = start
        skipWS(buf, &i, end); guard i < end, buf[i] == 0x7B else { return nil }; i &+= 1; skipWS(buf, &i, end)
        if i < end && buf[i] == 0x7D { i &+= 1; skipWS(buf, &i, end); return i == end ? LineRecord() : nil }

        var rec = LineRecord(), sawIdx = false, hasCR = false, hasCW = false
        @inline(__always) func readStr() -> (ok: Bool, r: StrRange?) {
            if buf[i] == 0x22 { guard let v = scanJSONString(buf, &i, end) else { return (false, nil) }; return (true, v) }
            return (skipJSONValue(buf, &i, end), nil)
        }
        @inline(__always) func readNonNegInt(_ dst: inout Int, overwrite: Bool = true) -> Bool {
            let r = parseJSONInt(buf, &i, end); guard r.ok else { return false }
            if overwrite, let v = r.value { dst = max(0, v) }
            return true
        }
        while i < end {
            skipWS(buf, &i, end); guard let k = scanJSONString(buf, &i, end) else { return nil }
            skipWS(buf, &i, end); guard i < end, buf[i] == 0x3A else { return nil }; i &+= 1; skipWS(buf, &i, end); guard i < end else { return nil }
            let ks = k.start, ke = k.end
            if !k.escaped {
                switch ke &- ks {
                case 4 where eqASCII(buf, ks, ke, "type"):
                    let r = readStr(); guard r.ok else { return nil }
                    if let v = r.r {
                        if !v.escaped {
                            if eqASCII(buf, v.start, v.end, "PLANNER_RESPONSE", upper: true) { rec.stepType = .plannerResponse }
                            else if eqASCII(buf, v.start, v.end, "GENERIC", upper: true) { rec.stepType = .generic }
                            else if eqASCII(buf, v.start, v.end, "USER_INPUT", upper: true) { rec.stepType = .userInput }
                            else if eqASCII(buf, v.start, v.end, "SYSTEM_MESSAGE", upper: true) { rec.stepType = .systemMessage }
                            else if eqASCII(buf, v.start, v.end, "CHECKPOINT", upper: true) { rec.stepType = .checkpoint }
                            else if eqASCII(buf, v.start, v.end, "ERROR_MESSAGE", upper: true) { rec.stepType = .errorMessage }
                            else if eqASCII(buf, v.start, v.end, "ai-title") { rec.rawTypeKind = 1 }
                            else if eqASCII(buf, v.start, v.end, "last-prompt") { rec.rawTypeKind = 2 }
                            else if eqASCII(buf, v.start, v.end, "user") { rec.rawTypeKind = 3 }
                            else { rec.stepType = .unknown }
                        } else if let s = decodeJSONString(buf, v) {
                            rec.stepType = TranscriptStepType(rawStepType: s)
                            if s == "ai-title" { rec.rawTypeKind = 1 } else if s == "last-prompt" { rec.rawTypeKind = 2 } else if s == "user" { rec.rawTypeKind = 3 }
                        } else { return nil }
                    }
                case 5 where eqASCII(buf, ks, ke, "model"):
                    let r = readStr(); guard r.ok else { return nil }; if let v = r.r { rec.modelRange = v }
                case 6 where eqASCII(buf, ks, ke, "status"):
                    let r = readStr(); guard r.ok else { return nil }
                    if let v = r.r {
                        if !v.escaped {
                            if eqASCII(buf, v.start, v.end, "DONE", upper: true) { rec.status = .done }
                            else if eqASCII(buf, v.start, v.end, "RUNNING", upper: true) { rec.status = .running }
                            else if eqASCII(buf, v.start, v.end, "ERROR", upper: true) { rec.status = .error }
                            else if eqASCII(buf, v.start, v.end, "INVALID", upper: true) { rec.status = .invalid }
                            else { rec.status = .unknown }
                        } else if let s = decodeJSONString(buf, v) { rec.status = TranscriptStepStatus(rawStatus: s) } else { return nil }
                    }
                case 6 where decodeFull && eqASCII(buf, ks, ke, "source"):
                    let r = readStr(); guard r.ok else { return nil }; if let v = r.r { rec.sourceRange = v }
                case 7 where eqASCII(buf, ks, ke, "content"):
                    let r = readStr(); guard r.ok else { return nil }; if let v = r.r { rec.contentRange = v }
                case 7 where eqASCII(buf, ks, ke, "aiTitle"):
                    let r = readStr(); guard r.ok else { return nil }; if let v = r.r { rec.aiTitleRange = v }
                case 10 where eqASCII(buf, ks, ke, "step_index"):
                    let r = parseJSONInt(buf, &i, end); guard r.ok else { return nil }; sawIdx = true; if let v = r.value { rec.stepIndex = v }
                case 10 where eqASCII(buf, ks, ke, "created_at"):
                    let r = readStr(); guard r.ok else { return nil }
                    if let v = r.r {
                        if !v.escaped { rec.createdAtEpoch = AppDate.parseISO8601Epoch(buf, start: v.start, end: v.end) }
                        else if let s = decodeJSONString(buf, v) { rec.createdAtEpoch = AppDate.parseISO8601(s)?.timeIntervalSince1970 }
                        else { return nil }
                    }
                case 10 where eqASCII(buf, ks, ke, "tool_calls"):
                    let ts = i; let r = scanToolCalls(buf, &i, end, collectNames: false); guard r.ok else { return nil }
                    rec.toolCount = r.count; rec.toolCallsRange = (ts, i)
                case 10 where eqASCII(buf, ks, ke, "cache_read"): guard readNonNegInt(&rec.cr, overwrite: !hasCR) else { return nil }
                case 10 where eqASCII(buf, ks, ke, "lastPrompt"):
                    let r = readStr(); guard r.ok else { return nil }; if let v = r.r { rec.lastPromptRange = v }
                case 11 where eqASCII(buf, ks, ke, "cache_write"): guard readNonNegInt(&rec.cw, overwrite: !hasCW) else { return nil }
                case 12 where eqASCII(buf, ks, ke, "input_tokens"): guard readNonNegInt(&rec.inp) else { return nil }
                case 13 where eqASCII(buf, ks, ke, "output_tokens"): guard readNonNegInt(&rec.out) else { return nil }
                case 17 where eqASCII(buf, ks, ke, "cache_read_tokens"):
                    let r = parseJSONInt(buf, &i, end); guard r.ok else { return nil }; if let v = r.value { rec.cr = max(0, v); hasCR = true }
                case 18 where eqASCII(buf, ks, ke, "cache_write_tokens"):
                    let r = parseJSONInt(buf, &i, end); guard r.ok else { return nil }; if let v = r.value { rec.cw = max(0, v); hasCW = true }
                default: guard skipJSONValue(buf, &i, end) else { return nil }
                }
            } else if !skipJSONValue(buf, &i, end) { return nil }
            skipWS(buf, &i, end); guard i < end else { return nil }
            if buf[i] == 0x2C { i &+= 1; continue }; if buf[i] == 0x7D { i &+= 1; break }; return nil
        }
        skipWS(buf, &i, end); guard i == end else { return nil }
        rec.hasStep = sawIdx || rec.stepType != .unknown
        return rec
    }

    // MARK: - Prompt & Annotation Helpers

    public static func extractUserRequest(_ rawContent: String) -> String? {
        var cand: String
        if let open = rawContent.range(of: "<USER_REQUEST>", options: .literal) {
            let after = rawContent[open.upperBound...]
            cand = after.range(of: "</USER_REQUEST>", options: .literal).map { String(after[..<$0.lowerBound]) } ?? String(after)
        } else { cand = rawContent }
        for tag in ["ADDITIONAL_METADATA", "USER_SETTINGS_CHANGE", "SYSTEM_MESSAGE"] {
            let o = "<\(tag)>", c = "</\(tag)>"
            while let r = cand.range(of: o, options: .literal) {
                if let e = cand.range(of: c, options: .literal, range: r.upperBound..<cand.endIndex) { cand.removeSubrange(r.lowerBound..<e.upperBound) }
                else { cand.removeSubrange(r.lowerBound..<cand.endIndex); break }
            }
        }
        let trimmed = cand.trimmingCharacters(in: .whitespacesAndNewlines)
        return (!trimmed.isEmpty && !isJunk(trimmed)) ? cleaned(trimmed) : nil
    }

    public static func parseAnnotationTitle(_ pbtxt: String) -> String? {
        AppDate.withReadOnlyUTF8(pbtxt) { buf in
            let n = buf.count; var i = 0
            while i < n {
                var lineEnd = n
                if let base = buf.baseAddress, let nl = memchr(base.advanced(by: i), 0x0A, n &- i) {
                    lineEnd = UnsafePointer(nl.assumingMemoryBound(to: UInt8.self)) - base
                }
                var s = i, e = lineEnd; i = lineEnd &+ 1
                while s < e && isJSONWS(buf[s]) { s &+= 1 }; while e > s && isJSONWS(buf[e &- 1]) { e &-= 1 }
                guard e &- s >= 7, eqASCII(buf, s, s &+ 6, "title:") else { continue }
                s &+= 6; while s < e && (buf[s] == 32 || buf[s] == 9) { s &+= 1 }
                guard s < e, buf[s] == 0x22 else { continue }
                if let clean = cleaned(unescapePbtxtBytes(buf, start: s &+ 1, end: e)) { return clean }
            }
            return nil
        }
    }

    private static func unescapePbtxtBytes(_ buf: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> String {
        var out: [UInt8] = []; out.reserveCapacity(end &- start)
        var i = start
        while i < end {
            let b = buf[i]; if b == 0x22 { break }
            if b != 0x5C { out.append(b); i &+= 1; continue }
            i &+= 1; guard i < end else { break }
            let esc = buf[i]
            switch esc {
            case 0x6E: out.append(0x0A); i &+= 1; case 0x72: out.append(0x0D); i &+= 1
            case 0x74: out.append(0x09); i &+= 1; case 0x22, 0x27, 0x5C: out.append(esc); i &+= 1
            case 48...55:
                var oct: UInt8 = 0, cnt = 0
                while i < end, cnt < 3, buf[i] >= 48 && buf[i] <= 55 { oct = oct &* 8 &+ (buf[i] &- 48); i &+= 1; cnt &+= 1 }
                out.append(oct)
            case 0x78, 0x58:
                i &+= 1; var hex: UInt8 = 0, cnt = 0
                while i < end, cnt < 2, let d = hexDigit(buf[i]) { hex = (hex << 4) | d; i &+= 1; cnt &+= 1 }
                if cnt > 0 { out.append(hex) }
            default: out.append(esc); i &+= 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func extractMetaField(_ line: String, kind: UInt8, requireNonBlank: Bool) -> String? {
        AppDate.withReadOnlyUTF8(line) { buf -> String? in
            guard let rec = scanLineObject(buf, start: 0, end: buf.count, decodeFull: false), rec.rawTypeKind == kind,
                  let r = (kind == 1 ? rec.aiTitleRange : rec.lastPromptRange), let s = decodeJSONString(buf, r) else { return nil }
            return (requireNonBlank ? !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : !s.isEmpty) ? s : nil
        }
    }
    public static func parseAITitle(_ line: String) -> String? { extractMetaField(line, kind: 1, requireNonBlank: false) }
    public static func parseLastPrompt(_ line: String) -> String? { extractMetaField(line, kind: 2, requireNonBlank: true) }

    public static func parseUserInstruction(_ line: String) -> String? {
        guard let data = line.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["type"] as? String) == "user", (obj["isMeta"] as? Bool) != true, let msg = obj["message"] as? [String: Any] else { return nil }
        let text: String
        if let s = msg["content"] as? String { text = s }
        else if let arr = msg["content"] as? [[String: Any]] {
            text = arr.compactMap { ($0["type"] as? String) == "text" ? ($0["text"] as? String) : nil }.joined(separator: "\n")
        } else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.isEmpty || isJunk(trimmed)) ? nil : text
    }

    public static func isJunk(_ trimmed: String) -> Bool { junkPrefixes.contains { trimmed.hasPrefix($0) } }

    public static func cleaned(_ raw: String?) -> String? {
        guard let raw = raw, !raw.isEmpty else { return nil }
        var out = ""; out.reserveCapacity(min(raw.utf8.count, 300))
        var inWS = true, charCount = 0
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            let ws = v < 128 ? (v == 32 || (v >= 9 && v <= 13))
                : ((v == 0x85 || v == 0xA0 || (v >= 0x1680 && v <= 0x3000)) && CharacterSet.whitespacesAndNewlines.contains(scalar))
            if ws { inWS = true }
            else {
                if inWS && !out.isEmpty { out.append(" "); charCount &+= 1; if charCount >= 300 { break } }
                inWS = false; out.unicodeScalars.append(scalar); charCount &+= 1; if charCount >= 300 { break }
            }
        }
        if out.isEmpty { return nil }
        if out.hasPrefix("@") && out.count > 60 && !out.dropFirst().contains(" ") {
            let base = (out.dropFirst().trimmingCharacters(in: CharacterSet(charactersIn: "\"")) as NSString).lastPathComponent
            if !base.isEmpty { out = "@" + base }
        }
        return out.count > 300 ? String(out.prefix(300)) : out
    }
}
