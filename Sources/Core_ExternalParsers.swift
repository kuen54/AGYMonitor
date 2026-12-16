import Foundation

// MARK: - Pure Read-Only Codex & Claude Code Parsers, Pricing, Binary Cache & Multi-Source Combiners (AGYCore, Foundation-only)

public struct ExternalSourceScanReport: Equatable, Sendable {
    public let source: AgentSource
    public let period: PeriodUsage
    public let allDays: [DailyUsage]
    public let time: TimeData
    public let hasAnyLocalData: Bool
    public let diagnostics: SourceScanDiagnostics
    public let workspaceDistinctPathsByName: [String: Set<String>]
    /// Exact per-day contributing local workspace paths (`dayKey -> workspaceName -> canonicalPaths`) — strictly in-memory, never persisted (M6).
    public let workspacePathsByDay: [String: [String: Set<String>]]

    public var ambiguousWorkspaceNames: Set<String> {
        Set(workspaceDistinctPathsByName.compactMap { $0.value.count > 1 ? $0.key : nil })
    }

    public init(
        source: AgentSource,
        period: PeriodUsage,
        allDays: [DailyUsage],
        time: TimeData,
        hasAnyLocalData: Bool,
        diagnostics: SourceScanDiagnostics = .completeClean,
        workspaceDistinctPathsByName: [String: Set<String>] = [:],
        workspacePathsByDay: [String: [String: Set<String>]] = [:]
    ) {
        self.source = source
        self.period = period
        self.allDays = allDays
        self.time = time
        self.hasAnyLocalData = hasAnyLocalData
        self.diagnostics = diagnostics
        self.workspaceDistinctPathsByName = workspaceDistinctPathsByName
        self.workspacePathsByDay = workspacePathsByDay
    }

    public func withDiagnostics(_ next: SourceScanDiagnostics) -> ExternalSourceScanReport {
        ExternalSourceScanReport(
            source: source,
            period: period,
            allDays: allDays,
            time: time,
            hasAnyLocalData: hasAnyLocalData,
            diagnostics: next,
            workspaceDistinctPathsByName: workspaceDistinctPathsByName,
            workspacePathsByDay: workspacePathsByDay
        )
    }

    /// Returns contributing local workspace paths scoped strictly to days within `[startDayKey...endDayKey]` (M6).
    public func workspacePaths(forDayRange startDayKey: String, endDayKey: String) -> [String: Set<String>] {
        if !workspacePathsByDay.isEmpty {
            var out: [String: Set<String>] = [:]
            for (dk, dayMap) in workspacePathsByDay where AppDate.isValidDayKey(dk) && dk >= startDayKey && dk <= endDayKey {
                for (name, paths) in dayMap where !name.isEmpty && !paths.isEmpty {
                    out[name, default: []].formUnion(paths)
                }
            }
            return out
        }
        guard !workspaceDistinctPathsByName.isEmpty else { return [:] }
        var activeNames = Set<String>()
        for d in allDays where AppDate.isValidDayKey(d.dateString) && d.dateString >= startDayKey && d.dateString <= endDayKey {
            for w in d.workspaces where w.cost > 0 || w.tokens > 0 || w.sessions > 0 {
                activeNames.insert(w.name)
            }
        }
        if activeNames.isEmpty { return [:] }
        return workspaceDistinctPathsByName.filter { activeNames.contains($0.key) }
    }

    public func dailyBreakdown(forYearMonth yearMonth: String) -> [DailyUsage]? {
        guard AppDate.isValidMonthKey(yearMonth) else { return nil }
        let prefix = yearMonth + "-"
        let filtered = allDays.filter { $0.dateString.hasPrefix(prefix) }.sorted { $0.day < $1.day }
        return filtered.isEmpty ? nil : filtered
    }
}

public struct ExternalModelTokenAccum: Codable, Equatable, Sendable {
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheWrite: Int
    public var cacheWrite1h: Int
    public var cacheRead: Int
    public var messages: Int

    public init(
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        cacheWrite: Int = 0,
        cacheWrite1h: Int = 0,
        cacheRead: Int = 0,
        messages: Int = 0
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheWrite = cacheWrite
        self.cacheWrite1h = cacheWrite1h
        self.cacheRead = cacheRead
        self.messages = messages
    }
}

public struct CodexUsageCounts: Codable, Equatable, Hashable, Sendable {
    public var inputTokens: Int
    public var cachedInputTokens: Int
    public var cacheWriteInputTokens: Int
    public var outputTokens: Int
    public var reasoningOutputTokens: Int
    public var totalTokens: Int

    public static let zero = CodexUsageCounts()

    public init(
        inputTokens: Int = 0,
        cachedInputTokens: Int = 0,
        cacheWriteInputTokens: Int = 0,
        outputTokens: Int = 0,
        reasoningOutputTokens: Int = 0,
        totalTokens: Int = 0
    ) {
        self.inputTokens = inputTokens
        self.cachedInputTokens = cachedInputTokens
        self.cacheWriteInputTokens = cacheWriteInputTokens
        self.outputTokens = outputTokens
        self.reasoningOutputTokens = reasoningOutputTokens
        self.totalTokens = totalTokens
    }

    fileprivate func covers(_ base: Self) -> Bool {
        inputTokens >= base.inputTokens && outputTokens >= base.outputTokens && totalTokens >= base.totalTokens
    }

    fileprivate func adding(_ other: Self) -> Self {
        Self(inputTokens: inputTokens &+ other.inputTokens,
             cachedInputTokens: cachedInputTokens &+ other.cachedInputTokens,
             cacheWriteInputTokens: cacheWriteInputTokens &+ other.cacheWriteInputTokens,
             outputTokens: outputTokens &+ other.outputTokens,
             reasoningOutputTokens: reasoningOutputTokens &+ other.reasoningOutputTokens,
             totalTokens: totalTokens &+ other.totalTokens)
    }

    fileprivate func subtracting(_ base: Self) -> Self {
        Self(inputTokens: max(0, inputTokens &- base.inputTokens),
             cachedInputTokens: max(0, cachedInputTokens &- base.cachedInputTokens),
             cacheWriteInputTokens: max(0, cacheWriteInputTokens &- base.cacheWriteInputTokens),
             outputTokens: max(0, outputTokens &- base.outputTokens),
             reasoningOutputTokens: max(0, reasoningOutputTokens &- base.reasoningOutputTokens),
             totalTokens: max(0, totalTokens &- base.totalTokens))
    }

    public var isAllZero: Bool {
        inputTokens == 0 && cachedInputTokens == 0 && cacheWriteInputTokens == 0
            && outputTokens == 0 && reasoningOutputTokens == 0 && totalTokens == 0
    }
}

public enum CodexRawEventKind: UInt8, Codable, Equatable, Hashable, Sendable {
    case turnContext = 0
    case tokenUsageRecord = 1
    case legacyTokenCount = 2
}

public struct CodexRawLedgerEvent: Codable, Equatable, Hashable, Sendable {
    public var epochSec: Int
    public var microsec: Int
    public var kind: CodexRawEventKind
    public var model: String?
    public var cwd: String?
    public var turnHash: UInt64
    public var respHashLo: UInt64
    public var respHashHi: UInt64
    public var threadHash: UInt64
    public var usage: CodexUsageCounts?
    public var totalUsage: CodexUsageCounts?
    public var hadInvalidUsage: Bool
    public var hadInvalidTotal: Bool

    public init(
        epochSec: Int,
        microsec: Int = 0,
        kind: CodexRawEventKind,
        model: String? = nil,
        cwd: String? = nil,
        turnHash: UInt64 = 0,
        respHashLo: UInt64 = 0,
        respHashHi: UInt64 = 0,
        threadHash: UInt64 = 0,
        usage: CodexUsageCounts? = nil,
        totalUsage: CodexUsageCounts? = nil,
        hadInvalidUsage: Bool = false,
        hadInvalidTotal: Bool = false
    ) {
        self.epochSec = epochSec
        self.microsec = microsec
        self.kind = kind
        self.model = model
        self.cwd = cwd
        self.turnHash = turnHash
        self.respHashLo = respHashLo
        self.respHashHi = respHashHi
        self.threadHash = threadHash
        self.usage = usage
        self.totalUsage = totalUsage
        self.hadInvalidUsage = hadInvalidUsage
        self.hadInvalidTotal = hadInvalidTotal
    }

    public init(
        epochSec: Int,
        microsec: Int = 0,
        kind: CodexRawEventKind,
        model: String? = nil,
        cwd: String? = nil,
        turnId: String?,
        responseId: String? = nil,
        threadId: String? = nil,
        usage: CodexUsageCounts? = nil,
        totalUsage: CodexUsageCounts? = nil,
        hadInvalidUsage: Bool = false,
        hadInvalidTotal: Bool = false
    ) {
        let r128 = ExternalParsersLogic.nonZeroHash128(responseId)
        self.init(
            epochSec: epochSec,
            microsec: microsec,
            kind: kind,
            model: model,
            cwd: cwd,
            turnHash: ExternalParsersLogic.nonZeroHash64(turnId),
            respHashLo: r128.lo,
            respHashHi: r128.hi,
            threadHash: ExternalParsersLogic.nonZeroHash64(threadId),
            usage: usage,
            totalUsage: totalUsage,
            hadInvalidUsage: hadInvalidUsage,
            hadInvalidTotal: hadInvalidTotal
        )
    }
}

public struct ExternalCacheKey: Hashable, Equatable, Sendable {
    public let source: AgentSource
    public let path: String

    public init(source: AgentSource, path: String) {
        self.source = source
        self.path = path
    }
}

public struct ExternalParsedFileEntry: Equatable, Sendable {
    public var source: AgentSource
    public var path: String
    public var inode: UInt64
    public var mtimeNs: Int64
    public var size: Int64
    public var sessionId: String
    public var cwd: String
    public var firstMsg: String
    public var firstTsEpoch: Int?
    public var lastTsEpoch: Int?
    public var threadId: String { sessionId }
    public var rootSessionId: String?
    public var parentSessionId: String?
    public var isSubagent: Bool
    public var stepCount: Int
    public var time: [NativeTimeIntervalTriple]
    public var codexEvents: [CodexRawLedgerEvent]
    public var claudeAgg: [String: [String: ExternalModelTokenAccum]]
    public var claudeAggNoTs: [String: [String: ExternalModelTokenAccum]]
    public var claudeCliffs: [String: [String: NativeCliffAccum]]
    public var claudeCliffsNoTs: [String: [String: NativeCliffAccum]]

    public init(
        source: AgentSource,
        path: String,
        inode: UInt64 = 0,
        mtimeNs: Int64 = 0,
        size: Int64 = 0,
        sessionId: String,
        cwd: String = "unknown",
        firstMsg: String = "",
        firstTsEpoch: Int? = nil,
        lastTsEpoch: Int? = nil,
        rootSessionId: String? = nil,
        parentSessionId: String? = nil,
        isSubagent: Bool = false,
        stepCount: Int = 0,
        time: [NativeTimeIntervalTriple] = [],
        codexEvents: [CodexRawLedgerEvent] = [],
        claudeAgg: [String: [String: ExternalModelTokenAccum]] = [:],
        claudeAggNoTs: [String: [String: ExternalModelTokenAccum]] = [:],
        claudeCliffs: [String: [String: NativeCliffAccum]] = [:],
        claudeCliffsNoTs: [String: [String: NativeCliffAccum]] = [:]
    ) {
        self.source = source
        self.path = path
        self.inode = inode
        self.mtimeNs = mtimeNs
        self.size = size
        self.sessionId = sessionId
        self.cwd = cwd
        self.firstMsg = firstMsg
        self.firstTsEpoch = firstTsEpoch
        self.lastTsEpoch = lastTsEpoch
        self.rootSessionId = rootSessionId
        self.parentSessionId = parentSessionId
        self.isSubagent = isSubagent
        self.stepCount = stepCount
        self.time = time
        self.codexEvents = codexEvents
        self.claudeAgg = claudeAgg
        self.claudeAggNoTs = claudeAggNoTs
        self.claudeCliffs = claudeCliffs
        self.claudeCliffsNoTs = claudeCliffsNoTs
    }

    public var hasForeignCodexThread: Bool {
        guard source == .codex else { return false }
        let sidHash = ExternalParsersLogic.nonZeroHash64(sessionId)
        return codexEvents.contains { ev in
            ev.kind == .tokenUsageRecord && ev.threadHash != sidHash
        }
    }
}

public struct ExternalCacheHeaderSlot: Sendable {
    public let source: AgentSource
    public let path: String
    public let inode: UInt64
    public let mtimeNs: Int64
    public let size: Int64
    public let sessionId: String
    public let sessionIdHash: UInt64
    public let cwd: String
    public let firstMsg: String
    public let firstTsEpoch: Int?
    public let lastTsEpoch: Int?
    public let rootSessionId: String?
    public let parentSessionId: String?
    public let isSubagent: Bool
    public let hasForeignCodexThread: Bool
    public let hasOwnCodexThread: Bool
    public let hasZeroCodexThreadHash: Bool
    public let foreignCodexThreadHashes: [UInt64]
    public let stepCount: Int
    public let payloadStart: Int
    public let timeLen: Int
    public let payloadEnd: Int
}

public final class ExternalMappedCacheIndex: @unchecked Sendable {
    public let mappedData: Data
    public let pool: [String]
    public let headers: [ExternalCacheHeaderSlot]
    public let byKey: [ExternalCacheKey: Int]

    init(
        mappedData: Data,
        pool: [String],
        headers: [ExternalCacheHeaderSlot],
        byKey: [ExternalCacheKey: Int]
    ) {
        self.mappedData = mappedData
        self.pool = pool
        self.headers = headers
        self.byKey = byKey
    }

    public func decodeHeaderOnly(at index: Int) -> ExternalParsedFileEntry {
        let h = headers[index]
        return ExternalParsedFileEntry(
            source: h.source,
            path: h.path,
            inode: h.inode,
            mtimeNs: h.mtimeNs,
            size: h.size,
            sessionId: h.sessionId,
            cwd: h.cwd,
            firstMsg: h.firstMsg,
            firstTsEpoch: h.firstTsEpoch,
            lastTsEpoch: h.lastTsEpoch,
            rootSessionId: h.rootSessionId, parentSessionId: h.parentSessionId,
            isSubagent: h.isSubagent,
            stepCount: h.stepCount
        )
    }

    public func decodeTimeOnly(at index: Int) -> [NativeTimeIntervalTriple]? {
        let h = headers[index]
        return ExternalParsersLogic.decodeMappedTimeSlice(mappedData: mappedData, header: h, pool: pool)
    }

    @discardableResult
    public func appendCodexEvents(at index: Int, into buffer: inout [CodexRawLedgerEvent]) -> Bool {
        let h = headers[index]
        return ExternalParsersLogic.appendMappedCodexEvents(mappedData: mappedData, header: h, pool: pool, into: &buffer)
    }

    public func decodeFullEntry(at index: Int) -> ExternalParsedFileEntry? {
        let h = headers[index]
        return ExternalParsersLogic.decodeMappedFullEntry(mappedData: mappedData, header: h, pool: pool)
    }
}

public struct ExternalCacheBuilder {
    fileprivate var body = ExternalParsersLogic.BinaryWriter(capacity: 65_536)
    fileprivate var pool = ExternalParsersLogic.StringInternPool()
    fileprivate var timeScratch = ExternalParsersLogic.BinaryWriter(capacity: 256)
    fileprivate var eventsScratch = ExternalParsersLogic.BinaryWriter(capacity: 2_048)
    fileprivate var entryCount: Int = 0

    public init(estimatedBytes: Int = 524_288) {
        body = ExternalParsersLogic.BinaryWriter(capacity: max(65_536, estimatedBytes))
    }

    public mutating func appendEntry(_ e: ExternalParsedFileEntry) {
        guard e.source != .antigravity else { return }
        ExternalParsersLogic.writeCacheEntry(e, into: &body, pool: &pool, timeScratch: &timeScratch, eventsScratch: &eventsScratch)
        entryCount &+= 1
    }

    public func finalize(tzStamp: String, gapMinutes: Int = NativeScannerLogic.defaultGapMinutes) -> Data {
        ExternalParsersLogic.finalizeCacheBinary(bodyBytes: body.bytes, pool: pool, entryCount: entryCount, tzStamp: tzStamp, gapMinutes: gapMinutes)
    }

    public func emitChunks(
        tzStamp: String,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        sink: (UnsafeBufferPointer<UInt8>) -> Bool
    ) -> Bool {
        ExternalParsersLogic.emitCacheBinaryChunks(bodyBytes: body.bytes, pool: pool, entryCount: entryCount, tzStamp: tzStamp, gapMinutes: gapMinutes, sink: sink)
    }
}

/// Parent edges are resolved against available rollouts only. Orphans remain playable.
public struct CodexThreadIndex: Equatable, Sendable {
    public let parents: [String: String]
    public let roots: [String: String]

    public init(_ entries: [ExternalParsedFileEntry]) {
        let codex = entries.filter { $0.source == .codex }
        let ids = Set(codex.map(\.sessionId))
        var edges: [String: String] = [:]
        for e in codex.sorted(by: { $0.path < $1.path }) where edges[e.sessionId] == nil {
            edges[e.sessionId] = [e.parentSessionId, e.rootSessionId].compactMap { $0 }
                .first { $0 != e.sessionId && ids.contains($0) }
        }
        var resolved: [String: String] = [:]
        for id in ids.sorted() where resolved[id] == nil {
            var chain = Set<String>()
            var cursor = id
            while let next = edges[cursor], resolved[cursor] == nil {
                guard chain.insert(cursor).inserted else {
                    edges.removeValue(forKey: cursor)
                    break
                }
                cursor = next
            }
            let root = resolved[cursor] ?? cursor
            resolved[cursor] = root
            for child in chain { resolved[child] = root }
        }
        parents = edges
        roots = resolved
    }

    public func root(_ id: String) -> String { roots[id] ?? id }

    public func replayChildren(of thread: String, steps: [String: [ReplayRawStep]]) -> [ReplayChildInput] {
        subtree(thread).dropFirst().enumerated().map { offset, node in
            ReplayChildInput(
                conversationId: ReplayLogic.replaySessionKey(source: .codex, sessionId: node.id),
                name: "CDX · \(offset + 1)", roleLabel: "Codex",
                kind: .subagent, parentId: ReplayLogic.replaySessionKey(source: .codex, sessionId: node.parent ?? thread),
                depth: node.depth, steps: steps[node.id] ?? [], source: .codex
            )
        }
    }

    public func subtree(_ id: String) -> [(id: String, parent: String?, depth: Int)] {
        let children = Dictionary(grouping: parents.keys.sorted()) { parents[$0]! }
        var result: [(id: String, parent: String?, depth: Int)] = [(id, nil, 0)]
        var i = 0
        while i < result.count {
            let node = result[i]
            for child in children[node.id] ?? [] {
                result.append((child, node.id, node.depth + 1))
            }
            i += 1
        }
        return result
    }
}

private extension CodexResponseKey {
    init?(_ event: CodexRawLedgerEvent) {
        guard event.kind == .tokenUsageRecord, event.respHashLo != 0 || event.respHashHi != 0,
              let u = event.usage, !u.isAllZero, u.cachedInputTokens <= u.inputTokens,
              u.reasoningOutputTokens <= u.outputTokens else { return nil }
        self.init(lo: event.respHashLo, hi: event.respHashHi)
    }
}

public struct CodexResolvedEvent: Equatable, Sendable {
    public let sessionId: String
    public let cwd: String
    public let model: String
    public let epochSec: Int
    public var microsec: Int = 0
    public var responseKey: CodexResponseKey? = nil
    public let dayKey: String
    public let uncachedInputTokens: Int
    public let cacheReadTokens: Int
    public let cacheWriteTokens: Int
    public let outputTokens: Int
    public let reasoningOutputTokens: Int
    public let cliffExcessTokens: Int
    public let isCacheCliff: Bool

    public init(
        sessionId: String, cwd: String, model: String, epochSec: Int, dayKey: String,
        uncachedInputTokens: Int, cacheReadTokens: Int, cacheWriteTokens: Int,
        outputTokens: Int, reasoningOutputTokens: Int, cliffExcessTokens: Int, isCacheCliff: Bool
    ) {
        self.sessionId = sessionId
        self.cwd = cwd
        self.model = model
        self.epochSec = epochSec
        self.dayKey = dayKey
        self.uncachedInputTokens = uncachedInputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.outputTokens = outputTokens
        self.reasoningOutputTokens = reasoningOutputTokens
        self.cliffExcessTokens = cliffExcessTokens
        self.isCacheCliff = isCacheCliff
    }
}

// MARK: - DST-Exact Local Day Bracket Table (Parity with Core_NativeScanner.swift ScannerTZTable)

private struct ExternalTZTable: Sendable {
    static let minEpoch = 0
    static let maxEpoch = 4_102_444_800 // 2100-01-01T00:00:00Z
    let initialOffset: Int
    let lastOffset: Int
    let lastEpoch: Int
    let epochs: [Int]
    let offsets: [Int]

    init(timeZone tz: TimeZone) {
        let initOff = tz.secondsFromGMT(for: Date(timeIntervalSince1970: Double(Self.minEpoch)))
        var eps: [Int] = []
        var offs: [Int] = []
        var cursor = Date(timeIntervalSince1970: Double(Self.minEpoch))
        while let next = tz.nextDaylightSavingTimeTransition(after: cursor) {
            let ep = next.timeIntervalSince1970
            if ep >= Double(Self.maxEpoch) || ep <= cursor.timeIntervalSince1970 { break }
            let epInt = Int(floor(ep))
            eps.append(epInt)
            offs.append(tz.secondsFromGMT(for: next))
            cursor = next
        }
        self.initialOffset = initOff
        self.epochs = eps
        self.offsets = offs
        self.lastEpoch = eps.last ?? Self.minEpoch
        self.lastOffset = offs.last ?? initOff
    }

    @inline(__always)
    func offsetSeconds(forEpoch ep: Int, fallback tz: TimeZone) -> Int {
        if ep >= lastEpoch && ep < Self.maxEpoch { return lastOffset }
        if ep >= Self.minEpoch && ep < Self.maxEpoch {
            if epochs.isEmpty || ep < epochs[0] { return initialOffset }
            var lo = 0
            var hi = epochs.count &- 1
            while lo < hi {
                let mid = (lo &+ hi &+ 1) >> 1
                if epochs[mid] <= ep { lo = mid } else { hi = mid &- 1 }
            }
            return offsets[lo]
        }
        return tz.secondsFromGMT(for: Date(timeIntervalSince1970: Double(ep)))
    }
}

private enum ExternalTZTableStore {
    private static let lock = NSLock()
    private static var tables: [String: ExternalTZTable] = [:]

    static func table(for tz: TimeZone) -> ExternalTZTable {
        let key = NativeScannerLogic.timeZoneStamp(for: tz)
        if let hit = lock.withLock({ tables[key] }) { return hit }
        let built = ExternalTZTable(timeZone: tz)
        lock.withLock {
            if tables.count >= 64 { tables.removeAll(keepingCapacity: true) }
            tables[key] = built
        }
        return built
    }
}

private final class ExternalDayBracketCache {
    struct Bracket {
        let startUTC: Int
        let endUTC: Int
        let dayKey: String
        let startOffsetSec: Int
        let hasDST: Bool
    }

    let timeZone: TimeZone
    private let tzTable: ExternalTZTable
    private var cache: [Int: Bracket] = [:]

    init(timeZone: TimeZone) {
        self.timeZone = timeZone
        self.tzTable = ExternalTZTableStore.table(for: timeZone)
    }

    @inline(__always)
    func offsetSec(forEpoch ep: Int) -> Int {
        tzTable.offsetSeconds(forEpoch: ep, fallback: timeZone)
    }

    @inline(__always)
    func localCivilDay(forEpoch ep: Int) -> Int {
        let localSec = ep &+ offsetSec(forEpoch: ep)
        var q = localSec / 86_400
        if localSec % 86_400 < 0 { q &-= 1 }
        return q
    }

    private static func bsearchFirst(_ loInit: Int, _ hiInit: Int, _ pred: (Int) -> Bool) -> Int {
        var lo = loInit
        var hi = hiInit
        while hi &- lo > 1 {
            let mid = lo &+ ((hi &- lo) >> 1)
            if pred(mid) { hi = mid } else { lo = mid }
        }
        return hi
    }

    func bracket(forEpoch ep: Int) -> Bracket {
        var bucket = ep / 86_400
        if ep % 86_400 < 0 { bucket &-= 1 }
        if let h = cache[bucket], h.startUTC <= ep && ep < h.endUTC { return h }
        if let h = cache[bucket &- 1], h.startUTC <= ep && ep < h.endUTC { return h }
        if let h = cache[bucket &+ 1], h.startUTC <= ep && ep < h.endUTC { return h }

        let offS = offsetSec(forEpoch: ep)
        let day = localCivilDay(forEpoch: ep)
        let dk = AppDate.formatDayKey(civilDays: day)
        let cs = day &* 86_400 &- offS
        let ce = cs &+ 86_400
        if cs <= ep && ep < ce {
            if localCivilDay(forEpoch: cs) == day
                && localCivilDay(forEpoch: ce &- 1) == day
                && offsetSec(forEpoch: cs) == offS
                && offsetSec(forEpoch: ce &- 1) == offS
                && localCivilDay(forEpoch: ce) != day
                && localCivilDay(forEpoch: cs &- 1) != day {
                let rec = Bracket(startUTC: cs, endUTC: ce, dayKey: dk, startOffsetSec: offS, hasDST: false)
                cache[bucket] = rec
                return rec
            }
        }
        let startUTC = Self.bsearchFirst(ep &- 93_600, ep) { localCivilDay(forEpoch: $0) == day }
        let endUTC = Self.bsearchFirst(ep, ep &+ 93_600) { localCivilDay(forEpoch: $0) != day }
        let sOff = offsetSec(forEpoch: startUTC)
        let eOff = offsetSec(forEpoch: endUTC &- 1)
        let rec = Bracket(startUTC: startUTC, endUTC: endUTC, dayKey: dk, startOffsetSec: sOff, hasDST: (sOff != eOff) || (endUTC &- startUTC != 86_400))
        cache[bucket] = rec
        return rec
    }

    func splitEpochInterval(startEpoch sEp: Int, endEpoch eEp: Int) -> [(dayKey: String, wallStart: Int, wallEnd: Int, duration: Int, utcStart: Int, utcEnd: Int)] {
        var pieces: [(String, Int, Int, Int, Int, Int)] = []
        var cur = sEp
        while true {
            let br = bracket(forEpoch: cur)
            let segE = eEp <= br.endUTC ? eEp : br.endUTC
            if !br.hasDST {
                pieces.append((br.dayKey, cur &- br.startUTC, segE &- br.startUTC, segE &- cur, cur, segE))
            } else {
                let comps = AppDate.parseDayKeyComponents(br.dayKey, minYear: 1970, maxYear: 9999)
                let dayEp = comps.map { AppDate.daysFromCivil(year: $0.year, month: $0.month, day: $0.day) &* 86_400 } ?? (localCivilDay(forEpoch: cur) &* 86_400)
                var sub = cur
                while true {
                    let sOff = offsetSec(forEpoch: sub)
                    let eOff = offsetSec(forEpoch: segE > sub ? (segE &- 1) : sub)
                    let nxt = (eOff == sOff) ? segE : Self.bsearchFirst(sub, segE) { offsetSec(forEpoch: $0) != sOff }
                    let ws = min(max(sub &+ sOff &- dayEp, 0), 86_400)
                    let we = min(max(nxt &+ sOff &- dayEp, 0), 86_400)
                    pieces.append((br.dayKey, ws, we, nxt &- sub, sub, nxt))
                    if nxt >= segE { break }
                    sub = nxt
                }
            }
            if segE >= eEp { break }
            cur = segE
        }
        return pieces
    }
}

// MARK: - Zero-Copy SWAR UTF-8 JSON Scanner (Internal to Core_ExternalParsers)

private enum ExtJSONScanner {
    struct StrRange {
        let start: Int
        let end: Int
        let escaped: Bool
    }

    @inline(__always)
    static func isJSONWS(_ b: UInt8) -> Bool {
        b <= 0x20 && (b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D)
    }

    @inline(__always)
    static func skipWS(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) {
        while i < end && isJSONWS(buf[i]) { i &+= 1 }
    }

    @inline(__always)
    static func hexDigit(_ b: UInt8) -> UInt8? {
        if b >= 48 && b <= 57 { return b &- 48 }
        if b >= 65 && b <= 70 { return b &- 55 }
        return (b >= 97 && b <= 102) ? (b &- 87) : nil
    }

    @inline(__always)
    static func eqASCII(_ buf: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int, _ lit: StaticString) -> Bool {
        let len = e &- s
        guard len == lit.utf8CodeUnitCount else { return false }
        return lit.withUTF8Buffer { lb in
            for k in 0..<len {
                if buf[s &+ k] != lb[k] { return false }
            }
            return true
        }
    }

    @inline(__always)
    static func findASCII(_ buf: UnsafeBufferPointer<UInt8>, from start: Int, to end: Int, needle: StaticString) -> Int? {
        let nLen = needle.utf8CodeUnitCount
        guard nLen > 0, end &- start >= nLen else { return nil }
        return needle.withUTF8Buffer { nb -> Int? in
            let first = nb[0]
            let lim = end &- nLen
            var i = start
            while i <= lim {
                if buf[i] == first {
                    var match = true
                    var k = 1
                    while k < nLen {
                        if buf[i &+ k] != nb[k] { match = false; break }
                        k &+= 1
                    }
                    if match { return i }
                }
                i &+= 1
            }
            return nil
        }
    }

    @inline(__always)
    static func scanString(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) -> StrRange? {
        guard i < end, buf[i] == 0x22 else { return nil }
        i &+= 1
        let start = i
        var escaped = false

        @inline(__always) func advanceEscape() -> Bool {
            escaped = true
            i &+= 1
            guard i < end else { return false }
            switch buf[i] {
            case 0x22, 0x5C, 0x2F, 0x62, 0x66, 0x6E, 0x72, 0x74:
                i &+= 1
                return true
            case 0x75:
                guard i &+ 5 <= end,
                      hexDigit(buf[i &+ 1]) != nil,
                      hexDigit(buf[i &+ 2]) != nil,
                      hexDigit(buf[i &+ 3]) != nil,
                      hexDigit(buf[i &+ 4]) != nil else { return false }
                i &+= 5
                return true
            default:
                return false
            }
        }

        if let base = buf.baseAddress {
            let raw = UnsafeRawPointer(base)
            while i &+ 8 <= end {
                let w = raw.loadUnaligned(fromByteOffset: i, as: UInt64.self)
                let q = w ^ 0x2222_2222_2222_2222
                let bs = w ^ 0x5C5C_5C5C_5C5C_5C5C
                let hit = ((w &- 0x2020_2020_2020_2020) & ~w
                    | (q &- 0x0101_0101_0101_0101) & ~q
                    | (bs &- 0x0101_0101_0101_0101) & ~bs) & 0x8080_8080_8080_8080
                if hit == 0 { i &+= 8; continue }
                i &+= hit.trailingZeroBitCount >> 3
                let b = buf[i]
                if b == 0x22 { let strEnd = i; i &+= 1; return StrRange(start: start, end: strEnd, escaped: escaped) }
                if b == 0x5C { guard advanceEscape() else { return nil }; continue }
                return nil
            }
        }

        while i < end {
            let b = buf[i]
            if b == 0x22 { let strEnd = i; i &+= 1; return StrRange(start: start, end: strEnd, escaped: escaped) }
            if b == 0x5C { guard advanceEscape() else { return nil }; continue }
            if b < 0x20 { return nil }
            i &+= 1
        }
        return nil
    }

    static func decodeString(_ buf: UnsafeBufferPointer<UInt8>, _ r: StrRange) -> String? {
        if !r.escaped {
            return String(decoding: UnsafeBufferPointer(rebasing: buf[r.start..<r.end]), as: UTF8.self)
        }
        var out: [UInt8] = []
        out.reserveCapacity(r.end &- r.start)
        var i = r.start
        @inline(__always) func hex4(_ p: Int) -> UInt16? {
            guard let d0 = hexDigit(buf[p]),
                  let d1 = hexDigit(buf[p &+ 1]),
                  let d2 = hexDigit(buf[p &+ 2]),
                  let d3 = hexDigit(buf[p &+ 3]) else { return nil }
            return (UInt16(d0) << 12) | (UInt16(d1) << 8) | (UInt16(d2) << 4) | UInt16(d3)
        }
        while i < r.end {
            let b = buf[i]
            if b != 0x5C { out.append(b); i &+= 1; continue }
            i &+= 1
            guard i < r.end else { return nil }
            switch buf[i] {
            case 0x22, 0x5C, 0x2F: out.append(buf[i]); i &+= 1
            case 0x62: out.append(0x08); i &+= 1
            case 0x66: out.append(0x0C); i &+= 1
            case 0x6E: out.append(0x0A); i &+= 1
            case 0x72: out.append(0x0D); i &+= 1
            case 0x74: out.append(0x09); i &+= 1
            case 0x75:
                guard i &+ 5 <= r.end, let u1 = hex4(i &+ 1) else { return nil }
                i &+= 5
                var sv = UInt32(u1)
                if (0xD800...0xDBFF).contains(u1), i &+ 6 <= r.end, buf[i] == 0x5C, buf[i &+ 1] == 0x75,
                   let u2 = hex4(i &+ 2), (0xDC00...0xDFFF).contains(u2) {
                    sv = 0x10000 + ((UInt32(u1 - 0xD800) << 10) | UInt32(u2 - 0xDC00))
                    i &+= 6
                }
                if let sc = UnicodeScalar(sv) {
                    for u in sc.utf8 { out.append(u) }
                } else {
                    out.append(contentsOf: [0xEF, 0xBF, 0xBD])
                }
            default: return nil
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func scanJSONNumber(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) -> (ok: Bool, isFloat: Bool) {
        var isFloat = false
        if i < end && buf[i] == 0x2D { i &+= 1 }
        guard i < end else { return (false, false) }
        if buf[i] == 0x30 {
            i &+= 1
        } else if buf[i] >= 0x31 && buf[i] <= 0x39 {
            while i < end && buf[i] >= 0x30 && buf[i] <= 0x39 { i &+= 1 }
        } else {
            return (false, false)
        }
        if i < end && buf[i] == 0x2E {
            isFloat = true
            i &+= 1
            let fs = i
            while i < end && buf[i] >= 0x30 && buf[i] <= 0x39 { i &+= 1 }
            if i == fs { return (false, true) }
        }
        if i < end && (buf[i] == 0x65 || buf[i] == 0x45) {
            isFloat = true
            i &+= 1
            if i < end && (buf[i] == 0x2B || buf[i] == 0x2D) { i &+= 1 }
            let es = i
            while i < end && buf[i] >= 0x30 && buf[i] <= 0x39 { i &+= 1 }
            if i == es { return (false, true) }
        }
        return (true, isFloat)
    }

    static func skipValue(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int, depth: Int = 0) -> Bool {
        guard depth <= 128 else { return false }
        skipWS(buf, &i, end)
        guard i < end else { return false }
        switch buf[i] {
        case 0x22:
            return scanString(buf, &i, end) != nil
        case 0x7B, 0x5B:
            let isObj = buf[i] == 0x7B
            let close: UInt8 = isObj ? 0x7D : 0x5D
            i &+= 1
            skipWS(buf, &i, end)
            if i < end && buf[i] == close { i &+= 1; return true }
            while i < end {
                if isObj {
                    skipWS(buf, &i, end)
                    guard scanString(buf, &i, end) != nil else { return false }
                    skipWS(buf, &i, end)
                    guard i < end, buf[i] == 0x3A else { return false }
                    i &+= 1
                }
                guard skipValue(buf, &i, end, depth: depth &+ 1) else { return false }
                skipWS(buf, &i, end)
                guard i < end else { return false }
                if buf[i] == 0x2C { i &+= 1; continue }
                if buf[i] == close { i &+= 1; return true }
                return false
            }
            return false
        case 0x74:
            guard i &+ 4 <= end, buf[i &+ 1] == 0x72, buf[i &+ 2] == 0x75, buf[i &+ 3] == 0x65 else { return false }
            i &+= 4; return true
        case 0x66:
            guard i &+ 5 <= end, buf[i &+ 1] == 0x61, buf[i &+ 2] == 0x6C, buf[i &+ 3] == 0x73, buf[i &+ 4] == 0x65 else { return false }
            i &+= 5; return true
        case 0x6E:
            guard i &+ 4 <= end, buf[i &+ 1] == 0x75, buf[i &+ 2] == 0x6C, buf[i &+ 3] == 0x6C else { return false }
            i &+= 4; return true
        case 0x2D, 0x30...0x39:
            return scanJSONNumber(buf, &i, end).ok
        default:
            return false
        }
    }

    /// Strict non-negative integer matching Python `type(n) is int and n >= 0` (rejects bool/float/null/string/neg).
    static func parseStrictNonNegInt(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) -> (ok: Bool, value: Int?) {
        skipWS(buf, &i, end)
        guard i < end else { return (false, nil) }
        let b = buf[i]
        guard b == 0x2D || (b >= 0x30 && b <= 0x39) else {
            return (skipValue(buf, &i, end, depth: 2), nil)
        }
        let start = i
        let scanned = scanJSONNumber(buf, &i, end)
        guard scanned.ok else { return (false, nil) }
        if scanned.isFloat || buf[start] == 0x2D { return (true, nil) }
        var val = 0
        var p = start
        while p < i {
            let (m, ov1) = val.multipliedReportingOverflow(by: 10)
            let (a, ov2) = m.addingReportingOverflow(Int(buf[p] &- 48))
            if ov1 || ov2 { return (true, nil) }
            val = a
            p &+= 1
        }
        return (true, val)
    }

    /// Coerced non-negative integer for Claude Code usage fields (`null`/missing -> 0, float -> truncated int >= 0).
    static func parseCoercedNonNegInt(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) -> (ok: Bool, value: Int) {
        skipWS(buf, &i, end)
        guard i < end else { return (false, 0) }
        let b = buf[i]
        if b == 0x2D || (b >= 0x30 && b <= 0x39) {
            let start = i
            let scanned = scanJSONNumber(buf, &i, end)
            guard scanned.ok else { return (false, 0) }
            if buf[start] == 0x2D { return (true, 0) }
            if !scanned.isFloat {
                var val = 0
                var p = start
                while p < i {
                    let (m, ov1) = val.multipliedReportingOverflow(by: 10)
                    let (a, ov2) = m.addingReportingOverflow(Int(buf[p] &- 48))
                    if ov1 || ov2 { return (true, Int.max) }
                    val = a
                    p &+= 1
                }
                return (true, val)
            } else {
                let s = String(decoding: UnsafeBufferPointer(rebasing: buf[start..<i]), as: UTF8.self)
                guard let d = Double(s), d.isFinite, d >= 1.0 else { return (true, 0) }
                return (true, d >= Double(Int.max) ? Int.max : Int(d))
            }
        }
        return (skipValue(buf, &i, end, depth: 2), 0)
    }

    @inline(__always)
    static func parseISO8601Bytes(_ buf: UnsafeBufferPointer<UInt8>, start rawS: Int, end rawE: Int) -> (epochSec: Int, microsec: Int, tzOffsetSec: Int)? {
        var s = rawS
        var e = rawE
        while s < e && buf[s] <= 0x20 { s &+= 1 }
        while e > s && buf[e &- 1] <= 0x20 { e &-= 1 }
        let n = e &- s
        guard n >= 20, buf[s] != 48,
              buf[s &+ 4] == 45, buf[s &+ 7] == 45,
              (buf[s &+ 10] == 84 || buf[s &+ 10] == 116 || buf[s &+ 10] == 32),
              buf[s &+ 13] == 58, buf[s &+ 16] == 58 else { return nil }

        let y = AppDate.asciiInt4(buf, s)
        let mo = AppDate.asciiInt2(buf, s &+ 5)
        let d = AppDate.asciiInt2(buf, s &+ 8)
        let hh = AppDate.asciiInt2(buf, s &+ 11)
        let mm = AppDate.asciiInt2(buf, s &+ 14)
        let ss = AppDate.asciiInt2(buf, s &+ 17)
        guard y >= 1970, y <= 9998,
              mo >= 1, mo <= 12,
              d >= 1, d <= AppDate.gregorianDaysInMonth(year: y, month: mo),
              hh >= 0, hh <= 23,
              mm >= 0, mm <= 59,
              ss >= 0, ss <= 60 else { return nil }

        let baseEp = AppDate.daysFromCivil(year: y, month: mo, day: d) &* 86_400 &+ hh &* 3600 &+ mm &* 60 &+ ss
        if n == 20 && (buf[s &+ 19] == 90 || buf[s &+ 19] == 122) {
            return (baseEp >= 0 && baseEp < 253_370_764_800) ? (baseEp, 0, 0) : nil
        }

        var usec = 0
        var tzStart = s &+ 19
        let c19 = buf[s &+ 19]
        if c19 == 46 || c19 == 44 {
            let lastB = buf[e &- 1]
            if lastB == 90 || lastB == 122 {
                tzStart = e &- 1
            } else {
                var p = s &+ 20
                var foundPlus = -1
                var foundMinus = -1
                while p < e {
                    if buf[p] == 43 && foundPlus == -1 { foundPlus = p; break }
                    if buf[p] == 45 && foundMinus == -1 { foundMinus = p }
                    p &+= 1
                }
                tzStart = foundPlus != -1 ? foundPlus : foundMinus
                guard tzStart != -1 else { return nil }
            }
            let fracStart = s &+ 20
            let fracLen = tzStart &- fracStart
            guard fracLen > 0 else { return nil }
            var acc = 0
            var k = 0
            while k < fracLen {
                let db = buf[fracStart &+ k]
                guard db >= 48 && db <= 57 else { return nil }
                if k < 6 { acc = acc &* 10 &+ Int(db &- 48) }
                k &+= 1
            }
            var pad = fracLen
            while pad < 6 { acc &*= 10; pad &+= 1 }
            usec = acc
        }

        let tzLen = e &- tzStart
        guard tzLen > 0 else { return nil }
        let tzOff: Int
        let tb0 = buf[tzStart]
        if tzLen == 1 && (tb0 == 90 || tb0 == 122) {
            tzOff = 0
        } else if tb0 == 43 || tb0 == 45 {
            let sign = (tb0 == 43) ? 1 : -1
            let remLen = tzLen &- 1
            let tzh: Int
            let tzm: Int
            if remLen == 5 && buf[tzStart &+ 3] == 58 {
                tzh = AppDate.asciiInt2(buf, tzStart &+ 1)
                tzm = AppDate.asciiInt2(buf, tzStart &+ 4)
            } else if remLen == 4 {
                tzh = AppDate.asciiInt2(buf, tzStart &+ 1)
                tzm = AppDate.asciiInt2(buf, tzStart &+ 3)
            } else if remLen == 2 {
                tzh = AppDate.asciiInt2(buf, tzStart &+ 1)
                tzm = 0
            } else {
                return nil
            }
            guard tzh >= 0 && tzh <= 23 && tzm >= 0 && tzm <= 59 else { return nil }
            tzOff = sign &* (tzh &* 3600 &+ tzm &* 60)
        } else {
            return nil
        }

        let ep = baseEp &- tzOff
        guard ep >= 0 && ep < 253_370_764_800 else { return nil }
        return (ep, usec, tzOff)
    }
}

// MARK: - ExternalParsersLogic

public enum ExternalParsersLogic {
    public static let cacheMagic: [UInt8] = Array("AGYX".utf8)
    public static let cacheFormatVersion: UInt32 = 5

    @inline(__always)
    public static func nonZeroHash64(_ s: String?) -> UInt64 {
        guard let s, !s.isEmpty else { return 0 }
        return AppDate.withReadOnlyUTF8(s) { buf in
            guard let base = buf.baseAddress else { return 0 }
            return nonZeroHash64Bytes(base, count: buf.count)
        }
    }

    @inline(__always)
    fileprivate static func nonZeroHash64Bytes(_ ptr: UnsafePointer<UInt8>, count: Int) -> UInt64 {
        guard count > 0 else { return 0 }
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        var i = 0
        while i < count {
            h = (h ^ UInt64(ptr[i])) &* 0x0000_0100_0000_01B3
            i &+= 1
        }
        return h == 0 ? 1 : h
    }

    @inline(__always)
    public static func nonZeroHash128(_ s: String?) -> (lo: UInt64, hi: UInt64) {
        guard let s, !s.isEmpty else { return (0, 0) }
        return AppDate.withReadOnlyUTF8(s) { buf in
            guard let base = buf.baseAddress else { return (0, 0) }
            return nonZeroHash128Bytes(base, count: buf.count)
        }
    }

    @inline(__always)
    fileprivate static func nonZeroHash128Bytes(_ ptr: UnsafePointer<UInt8>, count: Int) -> (lo: UInt64, hi: UInt64) {
        guard count > 0 else { return (0, 0) }
        var h1: UInt64 = 0xCBF2_9CE4_8422_2325
        var h2: UInt64 = 0x8422_2325_CBF2_9CE4
        var i = 0
        while i < count {
            let b = UInt64(ptr[i])
            h1 = (h1 ^ b) &* 0x0000_0100_0000_01B3
            h2 = (h2 ^ (b &+ 0x9E37_79B9)) &* 0xBF58_476D_1CE4_E5B9
            i &+= 1
        }
        if h1 == 0 && h2 == 0 { h1 = 1 }
        return (h1, h2)
    }

    private static let timeEpochMin = 0
    private static let timeEpochMax = 253_370_764_800 // 9999-01-01T00:00:00Z

    private static let modelOrderRank: [String: Int] = {
        var r: [String: Int] = [:]
        var idx = 0
        for c in ModelClass.allCases { r[c.rawValue] = idx; idx += 1 }
        for b in ExternalModelBucket.allCases { r[b.rawValue] = idx; idx += 1 }
        return r
    }()

    private static let externalBucketRank: [String: Int] = {
        var r: [String: Int] = [:]
        for (i, b) in ExternalModelBucket.allCases.enumerated() { r[b.rawValue] = i }
        return r
    }()

    // MARK: - Calibrated External Pricing (LiteLLM + Offline Family Fallback)

    public static let fallbackBucketPricing = ExternalPricing.fallbackBucketPricing
    public static let fallbackFamilyPricing = ExternalPricing.fallbackFamilyPricing

    public static func lookupRates(
        for modelStr: String, source: AgentSource, pricing: NativePricingCatalog = .fallback
    ) -> ExternalTokenRates {
        ExternalPricing.lookupRates(for: modelStr, source: source, pricing: pricing)
    }

    // MARK: - Multi-Source Combiners (Preserved Public Contracts + Neumaier Accuracy)

    @inline(__always)
    private static func neumaierAdd(_ sum: inout Double, _ comp: inout Double, _ value: Double) {
        let t = sum + value
        if abs(sum) >= abs(value) {
            comp += (sum - t) + value
        } else {
            comp += (value - t) + sum
        }
        sum = t
    }

    private struct CombineModelAccum {
        var name: String
        var cost = 0.0
        var costComp = 0.0
        var messages = 0
        var inputTokens = 0
        var outputTokens = 0
        var cacheRead = 0
        var cacheWrite = 0
    }

    public static func combinePeriodUsages(_ items: [PeriodUsage]) -> PeriodUsage {
        guard !items.isEmpty else { return PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0) }
        if items.count == 1 { return items[0] }
        var totalCost = 0.0, totalCostComp = 0.0
        var totalMsgs = 0, totalToks = 0, cliffs = 0
        var cliffCost = 0.0, cliffCostComp = 0.0
        var modelMap: [String: CombineModelAccum] = [:]
        var modelOrder: [String] = []
        var wsMap: [String: (cost: Double, comp: Double, tokens: Int, sessions: Int)] = [:]

        for p in items {
            neumaierAdd(&totalCost, &totalCostComp, CoreKit.nonNeg(p.cost))
            totalMsgs &+= max(0, p.totalMessages)
            totalToks &+= max(0, p.totalTokens)
            cliffs &+= max(0, p.cacheCliffs)
            neumaierAdd(&cliffCost, &cliffCostComp, CoreKit.nonNeg(p.cacheCliffCost))

            for m in p.models {
                if var prev = modelMap[m.id] {
                    neumaierAdd(&prev.cost, &prev.costComp, CoreKit.nonNeg(m.cost))
                    prev.messages &+= max(0, m.messages)
                    prev.inputTokens &+= max(0, m.inputTokens)
                    prev.outputTokens &+= max(0, m.outputTokens)
                    prev.cacheRead &+= max(0, m.cacheRead)
                    prev.cacheWrite &+= max(0, m.cacheWrite)
                    modelMap[m.id] = prev
                } else {
                    var acc = CombineModelAccum(name: m.name)
                    acc.cost = CoreKit.nonNeg(m.cost)
                    acc.messages = max(0, m.messages)
                    acc.inputTokens = max(0, m.inputTokens)
                    acc.outputTokens = max(0, m.outputTokens)
                    acc.cacheRead = max(0, m.cacheRead)
                    acc.cacheWrite = max(0, m.cacheWrite)
                    modelMap[m.id] = acc
                    modelOrder.append(m.id)
                }
            }

            for w in p.workspaces where !w.name.isEmpty {
                var cur = wsMap[w.name] ?? (0.0, 0.0, 0, 0)
                neumaierAdd(&cur.cost, &cur.comp, CoreKit.nonNeg(w.cost))
                cur.tokens &+= max(0, w.tokens)
                cur.sessions &+= max(0, w.sessions)
                wsMap[w.name] = cur
            }
        }

        let orderedModelIds = modelOrder.sorted { a, b in
            let ra = modelOrderRank[a] ?? Int.max
            let rb = modelOrderRank[b] ?? Int.max
            if ra != rb { return ra < rb }
            return a < b
        }
        let mergedModels: [ModelUsage] = orderedModelIds.compactMap { id in
            guard let a = modelMap[id] else { return nil }
            return ModelUsage(
                id: id,
                name: a.name,
                cost: NativeScannerLogic.safeCost(a.cost + a.costComp),
                messages: a.messages,
                inputTokens: a.inputTokens,
                outputTokens: a.outputTokens,
                cacheRead: a.cacheRead,
                cacheWrite: a.cacheWrite
            )
        }
        let sortedWS = Array(wsMap.map { (name, v) in
            WorkspaceUsage(name: name, cost: NativeScannerLogic.safeCost(v.cost + v.comp), tokens: v.tokens, sessions: v.sessions)
        }.sorted {
            if $0.cost != $1.cost { return $0.cost > $1.cost }
            if $0.tokens != $1.tokens { return $0.tokens > $1.tokens }
            if $0.sessions != $1.sessions { return $0.sessions > $1.sessions }
            return $0.name < $1.name
        }.prefix(5))

        return PeriodUsage(
            cost: NativeScannerLogic.safeCost(totalCost + totalCostComp),
            models: mergedModels,
            totalMessages: totalMsgs,
            totalTokens: totalToks,
            cacheCliffs: cliffs,
            cacheCliffCost: NativeScannerLogic.safeCost(cliffCost + cliffCostComp),
            workspaces: sortedWS
        )
    }

    public static func combineDailyBreakdowns(_ lists: [[DailyUsage]]) -> [DailyUsage]? {
        let flat = lists.flatMap { $0 }
        guard !flat.isEmpty else { return nil }
        var byDate: [String: [DailyUsage]] = [:]
        for d in flat { byDate[d.dateString, default: []].append(d) }
        let out = byDate.keys.sorted().compactMap { key -> DailyUsage? in
            guard let group = byDate[key], let first = group.first else { return nil }
            if group.count == 1 { return first }
            let merged = combinePeriodUsages(group.map {
                PeriodUsage(
                    cost: $0.cost,
                    models: $0.models,
                    totalMessages: $0.models.reduce(0) { $0 + $1.messages },
                    totalTokens: $0.totalTokens,
                    cacheCliffs: $0.cacheCliffs,
                    cacheCliffCost: $0.cacheCliffCost,
                    workspaces: $0.workspaces
                )
            })
            return DailyUsage(
                dateString: key,
                day: first.day,
                cost: merged.cost,
                totalTokens: merged.totalTokens,
                models: merged.models,
                cacheCliffs: merged.cacheCliffs,
                cacheCliffCost: merged.cacheCliffCost,
                workspaces: merged.workspaces
            )
        }
        return out.isEmpty ? nil : out
    }

    public static func unionDayIntervals(_ intervals: [ActiveInterval]) -> DayTimeUsage {
        let valid = intervals.filter { $0.startSec >= 0 && $0.startSec <= $0.endSec && $0.endSec <= 86_400 }
            .sorted { $0.startSec != $1.startSec ? $0.startSec < $1.startSec : $0.endSec < $1.endSec }
        guard !valid.isEmpty else { return DayTimeUsage(intervals: [], totalSeconds: 0) }
        var merged: [ActiveInterval] = []
        merged.reserveCapacity(valid.count)
        for iv in valid {
            if let last = merged.last, iv.startSec <= last.endSec {
                if iv.endSec > last.endSec || (last.model == nil && iv.model != nil) {
                    merged[merged.count - 1] = ActiveInterval(
                        startSec: last.startSec,
                        endSec: max(last.endSec, iv.endSec),
                        model: last.model ?? iv.model
                    )
                }
            } else {
                merged.append(iv)
            }
        }
        let secs = min(86_400, merged.reduce(0) { $0 + max(0, $1.endSec - $1.startSec) })
        return DayTimeUsage(intervals: merged, totalSeconds: secs)
    }

    public static func combineTimeData(_ items: [TimeData], gapMinutes: Int = 10) -> TimeData? {
        guard !items.isEmpty else { return nil }
        if items.count == 1 { return items[0] }
        var allKeys = Set<String>()
        for t in items { allKeys.formUnion(t.days.keys) }
        var out: [String: DayTimeUsage] = [:]
        out.reserveCapacity(allKeys.count)
        for key in allKeys {
            let group = items.compactMap { $0.days[key] }
            if group.count == 1 {
                out[key] = group[0]
            } else {
                var allIvs: [ActiveInterval] = []
                var ivLessSecs = 0
                var maxSingle = 0
                for d in group {
                    let s = max(0, d.totalSeconds)
                    if s > maxSingle { maxSingle = s }
                    if !d.intervals.isEmpty {
                        allIvs.append(contentsOf: d.intervals)
                    } else if s > 0 {
                        ivLessSecs &+= s
                    }
                }
                if !allIvs.isEmpty {
                    let union = unionDayIntervals(allIvs)
                    let total = min(86_400, max(union.totalSeconds &+ ivLessSecs, maxSingle))
                    out[key] = DayTimeUsage(intervals: union.intervals, totalSeconds: total)
                } else {
                    out[key] = DayTimeUsage(intervals: [], totalSeconds: min(86_400, max(ivLessSecs, maxSingle)))
                }
            }
        }
        return TimeData(gapMinutes: gapMinutes, days: out)
    }

    public static func combineYearTimeDays(_ dicts: [[String: Int]]) -> [String: Int] {
        guard !dicts.isEmpty else { return [:] }
        if dicts.count == 1 { return dicts[0] }
        var out: [String: Int] = [:]
        for d in dicts {
            for (k, v) in d where v > 0 {
                out[k] = min(86_400, (out[k] ?? 0) &+ v)
            }
        }
        return out
    }

    /// Interval-exact cross-source year-time combiner when full `TimeData` intervals are available.
    public static func combineYearTimeDays(from timeItems: [TimeData]) -> [String: Int] {
        guard let combined = combineTimeData(timeItems) else { return [:] }
        var out: [String: Int] = [:]
        out.reserveCapacity(combined.days.count)
        for (k, v) in combined.days where v.totalSeconds > 0 {
            out[k] = min(86_400, v.totalSeconds)
        }
        return out
    }

    // MARK: - Stage 3 Conserved Attribution & Time Overlap/Estimation Combiners

    public struct SourcePeriodInput: Equatable, Sendable {
        public let source: AgentSource
        public let period: PeriodUsage?
        /// Strictly local-device period for this source (zero remote dollars), used for local Git avg-cost matching.
        /// When `nil` and `hasRemoteData == false`, `period` itself is treated as local-only.
        public let localPeriod: PeriodUsage?
        public let isAvailable: Bool
        public let isPartial: Bool
        public let hasRemoteData: Bool
        public let contributingRemoteDeviceIds: Set<String>
        public let contributingDeviceCount: Int
        public let isWorkspaceTop5Truncated: Bool
        public let hasWorkspaceDroppedRowsBeforeMerge: Bool
        public let hasUnattributedRemoteWorkspaceCost: Bool
        public let ambiguousLocalWorkspaceNames: Set<String>
        public let localWorkspaceDistinctPathsByName: [String: Set<String>]
        public let localWorkspaceEvidenceComplete: Bool

        public init(
            source: AgentSource,
            period: PeriodUsage?,
            localPeriod: PeriodUsage? = nil,
            isAvailable: Bool,
            isPartial: Bool = false,
            hasRemoteData: Bool = false,
            contributingRemoteDeviceIds: Set<String> = [],
            contributingDeviceCount: Int? = nil,
            isWorkspaceTop5Truncated: Bool = false,
            hasWorkspaceDroppedRowsBeforeMerge: Bool = false,
            hasUnattributedRemoteWorkspaceCost: Bool = false,
            ambiguousLocalWorkspaceNames: Set<String> = [],
            localWorkspaceDistinctPathsByName: [String: Set<String>] = [:],
            localWorkspaceEvidenceComplete: Bool = true
        ) {
            self.source = source
            self.period = period
            self.localPeriod = localPeriod
            self.isAvailable = isAvailable
            self.isPartial = isPartial
            self.hasRemoteData = hasRemoteData || !contributingRemoteDeviceIds.isEmpty
            self.contributingRemoteDeviceIds = contributingRemoteDeviceIds
            let inferredDevices = (localPeriod != nil || (!hasRemoteData && period != nil) ? 1 : 0) + contributingRemoteDeviceIds.count
            self.contributingDeviceCount = max(0, contributingDeviceCount ?? max(hasRemoteData ? 2 : 1, inferredDevices))
            self.isWorkspaceTop5Truncated = isWorkspaceTop5Truncated
            self.hasWorkspaceDroppedRowsBeforeMerge = hasWorkspaceDroppedRowsBeforeMerge
            self.hasUnattributedRemoteWorkspaceCost = hasUnattributedRemoteWorkspaceCost
            self.ambiguousLocalWorkspaceNames = ambiguousLocalWorkspaceNames
            self.localWorkspaceDistinctPathsByName = localWorkspaceDistinctPathsByName
            self.localWorkspaceEvidenceComplete = localWorkspaceEvidenceComplete
        }
    }

    /// Detects when per-day workspace lists dropped rows before merging (multi-day Top-5 cap) or left positive daily cost unattributed (M6).
    public static func dailyListHasWorkspaceCoverageGap(_ days: [DailyUsage], tolerancePerDay: Double = 0.002) -> Bool {
        guard !days.isEmpty else { return false }
        let multiDay = days.count > 1
        for d in days {
            let dayCost = CoreKit.nonNeg(d.cost)
            if multiDay {
                if d.workspaces.count >= 5 { return true }
                guard dayCost > tolerancePerDay else { continue }
                if d.workspaces.isEmpty { return true }
                let wsSum = d.workspaces.reduce(0.0) { $0 + CoreKit.nonNeg($1.cost) }
                if (wsSum + tolerancePerDay) < dayCost { return true }
            } else if dayCost > tolerancePerDay && d.workspaces.isEmpty {
                return true
            }
        }
        return false
    }

    public struct AttributedTimeDaysResult: Equatable, Sendable {
        public let days: [String: DayTimeUsage]
        public let overlappedDayKeys: Set<String>
        public let estimatedDayKeys: Set<String>
        public let hasMergedOverlaps: Bool
        public let hasEstimatedDuration: Bool

        public init(
            days: [String: DayTimeUsage],
            overlappedDayKeys: Set<String>,
            estimatedDayKeys: Set<String>
        ) {
            self.days = days
            self.overlappedDayKeys = overlappedDayKeys
            self.estimatedDayKeys = estimatedDayKeys
            self.hasMergedOverlaps = !overlappedDayKeys.isEmpty
            self.hasEstimatedDuration = !estimatedDayKeys.isEmpty
        }

        public init(days: [String: DayTimeUsage], hasMergedOverlaps: Bool, hasEstimatedDuration: Bool) {
            self.days = days
            self.overlappedDayKeys = []
            self.estimatedDayKeys = []
            self.hasMergedOverlaps = hasMergedOverlaps
            self.hasEstimatedDuration = hasEstimatedDuration
        }

        public func hasOverlaps<S: Sequence>(in dayKeys: S) -> Bool where S.Element == String {
            dayKeys.contains { overlappedDayKeys.contains($0) }
        }

        public func hasEstimates<S: Sequence>(in dayKeys: S) -> Bool where S.Element == String {
            dayKeys.contains { estimatedDayKeys.contains($0) }
        }

        public func hasOverlaps(withPrefix prefix: String) -> Bool {
            overlappedDayKeys.contains { $0.hasPrefix(prefix) }
        }

        public func hasEstimates(withPrefix prefix: String) -> Bool {
            estimatedDayKeys.contains { $0.hasPrefix(prefix) }
        }
    }

    /// Combines multiple `PeriodUsage` items for a single source WITHOUT prematurely truncating workspaces
    /// or rounding intermediate costs, preserving exact single-denominator conservation before display formatting.
    public static func combinePeriodUsagesPreservingWorkspaces(_ items: [PeriodUsage]) -> PeriodUsage {
        guard !items.isEmpty else { return PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0) }
        if items.count == 1 { return items[0] }
        var totalCost = 0.0, totalCostComp = 0.0
        var totalMsgs = 0, totalToks = 0, cliffs = 0
        var cliffCost = 0.0, cliffCostComp = 0.0
        var modelMap: [String: CombineModelAccum] = [:]
        var modelOrder: [String] = []
        var wsMap: [String: (cost: Double, comp: Double, tokens: Int, sessions: Int)] = [:]

        for p in items {
            neumaierAdd(&totalCost, &totalCostComp, CoreKit.nonNeg(p.cost))
            totalMsgs &+= max(0, p.totalMessages)
            totalToks &+= max(0, p.totalTokens)
            cliffs &+= max(0, p.cacheCliffs)
            neumaierAdd(&cliffCost, &cliffCostComp, CoreKit.nonNeg(p.cacheCliffCost))

            for m in p.models {
                if var prev = modelMap[m.id] {
                    neumaierAdd(&prev.cost, &prev.costComp, CoreKit.nonNeg(m.cost))
                    prev.messages &+= max(0, m.messages)
                    prev.inputTokens &+= max(0, m.inputTokens)
                    prev.outputTokens &+= max(0, m.outputTokens)
                    prev.cacheRead &+= max(0, m.cacheRead)
                    prev.cacheWrite &+= max(0, m.cacheWrite)
                    modelMap[m.id] = prev
                } else {
                    var acc = CombineModelAccum(name: m.name)
                    acc.cost = CoreKit.nonNeg(m.cost)
                    acc.messages = max(0, m.messages)
                    acc.inputTokens = max(0, m.inputTokens)
                    acc.outputTokens = max(0, m.outputTokens)
                    acc.cacheRead = max(0, m.cacheRead)
                    acc.cacheWrite = max(0, m.cacheWrite)
                    modelMap[m.id] = acc
                    modelOrder.append(m.id)
                }
            }

            for w in p.workspaces where !w.name.isEmpty {
                var cur = wsMap[w.name] ?? (0.0, 0.0, 0, 0)
                neumaierAdd(&cur.cost, &cur.comp, CoreKit.nonNeg(w.cost))
                cur.tokens &+= max(0, w.tokens)
                cur.sessions &+= max(0, w.sessions)
                wsMap[w.name] = cur
            }
        }

        let orderedModelIds = modelOrder.sorted { a, b in
            let ra = modelOrderRank[a] ?? Int.max
            let rb = modelOrderRank[b] ?? Int.max
            return ra != rb ? ra < rb : a < b
        }
        let mergedModels: [ModelUsage] = orderedModelIds.compactMap { id in
            guard let a = modelMap[id] else { return nil }
            return ModelUsage(
                id: id,
                name: a.name,
                cost: CoreKit.nonNeg(a.cost + a.costComp),
                messages: a.messages,
                inputTokens: a.inputTokens,
                outputTokens: a.outputTokens,
                cacheRead: a.cacheRead,
                cacheWrite: a.cacheWrite
            )
        }
        let sortedWS = wsMap.map { (name, v) in
            WorkspaceUsage(name: name, cost: CoreKit.nonNeg(v.cost + v.comp), tokens: v.tokens, sessions: v.sessions)
        }.sorted {
            if $0.cost != $1.cost { return $0.cost > $1.cost }
            if $0.tokens != $1.tokens { return $0.tokens > $1.tokens }
            if $0.sessions != $1.sessions { return $0.sessions > $1.sessions }
            return $0.name < $1.name
        }

        return PeriodUsage(
            cost: CoreKit.nonNeg(totalCost + totalCostComp),
            models: mergedModels,
            totalMessages: totalMsgs,
            totalTokens: totalToks,
            cacheCliffs: cliffs,
            cacheCliffCost: CoreKit.nonNeg(cliffCost + cliffCostComp),
            workspaces: sortedWS
        )
    }

    /// Aggregates daily records for one source into a `PeriodUsage` without truncating workspaces.
    public static func periodUsageFromDailyPreservingWorkspaces(
        _ daily: [DailyUsage],
        fallbackWorkspaces: [WorkspaceUsage] = []
    ) -> PeriodUsage {
        let periods = daily.map {
            PeriodUsage(
                cost: $0.cost,
                models: $0.models,
                totalMessages: $0.models.reduce(0) { $0 + $1.messages },
                totalTokens: $0.totalTokens,
                cacheCliffs: $0.cacheCliffs,
                cacheCliffCost: $0.cacheCliffCost,
                workspaces: $0.workspaces
            )
        }
        let combined = combinePeriodUsagesPreservingWorkspaces(periods)
        if combined.workspaces.isEmpty && !fallbackWorkspaces.isEmpty {
            return PeriodUsage(
                cost: combined.cost,
                models: combined.models,
                totalMessages: combined.totalMessages,
                totalTokens: combined.totalTokens,
                cacheCliffs: combined.cacheCliffs,
                cacheCliffCost: combined.cacheCliffCost,
                workspaces: fallbackWorkspaces
            )
        }
        return combined
    }

    /// Combines per-source daily breakdowns while preserving exact per-`(dayKey, modelId)` contributing sources
    /// BEFORE merging across sources, so daily charts and signal plots color each day by that day's true sources.
    public static func combineAttributedDailyBreakdowns(
        _ perSourceDaily: [(source: AgentSource, daily: [DailyUsage])]
    ) -> (daily: [DailyUsage]?, dailyModelSources: [String: [String: Set<AgentSource>]]) {
        guard !perSourceDaily.isEmpty else { return (nil, [:]) }
        var dayModelSources: [String: [String: Set<AgentSource>]] = [:]
        var lists: [[DailyUsage]] = []
        lists.reserveCapacity(perSourceDaily.count)
        for item in perSourceDaily where !item.daily.isEmpty {
            lists.append(item.daily)
            for d in item.daily where AppDate.isValidDayKey(d.dateString) {
                for m in d.models where CoreKit.nonNeg(m.cost) > 0 || m.messages > 0 || m.totalTokens > 0 {
                    dayModelSources[d.dateString, default: [:]][m.id, default: []].insert(item.source)
                }
            }
        }
        let merged = combineDailyBreakdowns(lists)
        return (merged, dayModelSources)
    }

    /// Single-pass combiner that produces BOTH the Hero `PeriodUsage` AND its conserved `UsageSourceBreakdown`.
    /// Drives BOTH `period.cost` and `breakdown.totalCostUSD` from the EXACT SAME unrounded total
    /// (rounding occurs strictly at display formatting time).
    public static func combineAttributedPeriodUsages(
        _ inputs: [SourcePeriodInput]
    ) -> (period: PeriodUsage, breakdown: UsageSourceBreakdown) {
        guard !inputs.isEmpty else {
            return (PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0), .empty)
        }

        // Order canonically by AgentSource.allCases; merge duplicate source entries defensively if passed.
        var bySource: [AgentSource: SourcePeriodInput] = [:]
        for item in inputs {
            if let existing = bySource[item.source] {
                let mergedPeriod: PeriodUsage?
                switch (existing.period, item.period) {
                case (let a?, let b?): mergedPeriod = combinePeriodUsagesPreservingWorkspaces([a, b])
                case (let a?, nil): mergedPeriod = a
                case (nil, let b?): mergedPeriod = b
                case (nil, nil): mergedPeriod = nil
                }
                let mergedLocal: PeriodUsage?
                switch (existing.localPeriod, item.localPeriod) {
                case (let a?, let b?): mergedLocal = combinePeriodUsagesPreservingWorkspaces([a, b])
                case (let a?, nil): mergedLocal = a
                case (nil, let b?): mergedLocal = b
                case (nil, nil): mergedLocal = nil
                }
                let mergedRemoteIds = existing.contributingRemoteDeviceIds.union(item.contributingRemoteDeviceIds)
                var mergedPaths = existing.localWorkspaceDistinctPathsByName
                for (name, paths) in item.localWorkspaceDistinctPathsByName {
                    mergedPaths[name, default: []].formUnion(paths)
                }
                bySource[item.source] = SourcePeriodInput(
                    source: item.source,
                    period: mergedPeriod,
                    localPeriod: mergedLocal,
                    isAvailable: existing.isAvailable && item.isAvailable,
                    isPartial: existing.isPartial || item.isPartial,
                    hasRemoteData: existing.hasRemoteData || item.hasRemoteData,
                    contributingRemoteDeviceIds: mergedRemoteIds,
                    contributingDeviceCount: max(existing.contributingDeviceCount, item.contributingDeviceCount),
                    isWorkspaceTop5Truncated: existing.isWorkspaceTop5Truncated || item.isWorkspaceTop5Truncated,
                    hasWorkspaceDroppedRowsBeforeMerge: existing.hasWorkspaceDroppedRowsBeforeMerge || item.hasWorkspaceDroppedRowsBeforeMerge,
                    hasUnattributedRemoteWorkspaceCost: existing.hasUnattributedRemoteWorkspaceCost || item.hasUnattributedRemoteWorkspaceCost,
                    ambiguousLocalWorkspaceNames: existing.ambiguousLocalWorkspaceNames.union(item.ambiguousLocalWorkspaceNames),
                    localWorkspaceDistinctPathsByName: mergedPaths,
                    localWorkspaceEvidenceComplete: existing.localWorkspaceEvidenceComplete && item.localWorkspaceEvidenceComplete
                )
            } else {
                bySource[item.source] = item
            }
        }
        let orderedInputs = AgentSource.allCases.compactMap { bySource[$0] }
        let requestedSources = Set(orderedInputs.map(\.source))

        var entries: [SourceUsageShare] = []
        entries.reserveCapacity(orderedInputs.count)
        var missingSources = Set<AgentSource>()
        var partialSources = Set<AgentSource>()
        var anyRemote = false
        var allRemoteDeviceIds = Set<String>()
        var anySourceTop5Truncated = false
        var anyDroppedRowsBeforeMerge = false
        var anyUnattributedRemoteWS = false
        var anyLocalWsEvidenceIncomplete = false
        var maxSourceDeviceCount = 0
        var ambiguousLocalWsNames = Set<String>()
        var combinedLocalWsPaths: [String: Set<String>] = [:]

        var totalCost = 0.0, totalCostComp = 0.0
        var totalMsgs = 0, totalToks = 0, cliffs = 0
        var cliffCost = 0.0, cliffCostComp = 0.0
        var modelMap: [String: CombineModelAccum] = [:]
        var modelOrder: [String] = []
        var modelSourcesById: [String: Set<AgentSource>] = [:]
        var wsMap: [String: (cost: Double, comp: Double, tokens: Int, sessions: Int)] = [:]
        var localWsCostMap: [String: (cost: Double, comp: Double)] = [:]
        var wsKnownSources: [String: Set<AgentSource>] = [:]

        var nonNilPeriods: [PeriodUsage] = []
        nonNilPeriods.reserveCapacity(orderedInputs.count)

        for item in orderedInputs {
            if !item.isAvailable {
                missingSources.insert(item.source)
            } else if item.isPartial {
                partialSources.insert(item.source)
            }
            if item.hasRemoteData { anyRemote = true }
            allRemoteDeviceIds.formUnion(item.contributingRemoteDeviceIds)
            if item.isWorkspaceTop5Truncated { anySourceTop5Truncated = true }
            if item.hasWorkspaceDroppedRowsBeforeMerge { anyDroppedRowsBeforeMerge = true }
            if item.hasUnattributedRemoteWorkspaceCost { anyUnattributedRemoteWS = true }
            if !item.localWorkspaceEvidenceComplete { anyLocalWsEvidenceIncomplete = true }
            maxSourceDeviceCount = max(maxSourceDeviceCount, item.contributingDeviceCount)
            ambiguousLocalWsNames.formUnion(item.ambiguousLocalWorkspaceNames)
            for (name, paths) in item.localWorkspaceDistinctPathsByName where !name.isEmpty {
                combinedLocalWsPaths[name, default: []].formUnion(paths)
            }

            let localOnly: PeriodUsage? = item.localPeriod ?? (item.hasRemoteData ? nil : item.period)
            if let lp = localOnly {
                for w in lp.workspaces where !w.name.isEmpty {
                    let wCost = CoreKit.nonNeg(w.cost)
                    if wCost > 0 {
                        var cur = localWsCostMap[w.name] ?? (0.0, 0.0)
                        neumaierAdd(&cur.cost, &cur.comp, wCost)
                        localWsCostMap[w.name] = cur
                    }
                }
            }

            let srcCost: Double
            let srcTokens: Int
            if let p = item.period {
                nonNilPeriods.append(p)
                srcCost = CoreKit.nonNeg(p.cost)
                srcTokens = max(0, p.totalTokens)
                if p.workspaces.count >= 5 { anySourceTop5Truncated = true }

                neumaierAdd(&totalCost, &totalCostComp, srcCost)
                totalMsgs &+= max(0, p.totalMessages)
                totalToks &+= srcTokens
                cliffs &+= max(0, p.cacheCliffs)
                neumaierAdd(&cliffCost, &cliffCostComp, CoreKit.nonNeg(p.cacheCliffCost))

                for m in p.models {
                    let mCost = CoreKit.nonNeg(m.cost)
                    let mMsgs = max(0, m.messages)
                    let mIn = max(0, m.inputTokens)
                    let mOut = max(0, m.outputTokens)
                    let mCR = max(0, m.cacheRead)
                    let mCW = max(0, m.cacheWrite)
                    if mCost > 0 || mMsgs > 0 || (mIn + mOut + mCR + mCW) > 0 {
                        modelSourcesById[m.id, default: []].insert(item.source)
                    }
                    if var prev = modelMap[m.id] {
                        neumaierAdd(&prev.cost, &prev.costComp, mCost)
                        prev.messages &+= mMsgs
                        prev.inputTokens &+= mIn
                        prev.outputTokens &+= mOut
                        prev.cacheRead &+= mCR
                        prev.cacheWrite &+= mCW
                        modelMap[m.id] = prev
                    } else {
                        var acc = CombineModelAccum(name: m.name)
                        acc.cost = mCost
                        acc.messages = mMsgs
                        acc.inputTokens = mIn
                        acc.outputTokens = mOut
                        acc.cacheRead = mCR
                        acc.cacheWrite = mCW
                        modelMap[m.id] = acc
                        modelOrder.append(m.id)
                    }
                }

                for w in p.workspaces where !w.name.isEmpty {
                    let wCost = CoreKit.nonNeg(w.cost)
                    let wTok = max(0, w.tokens)
                    let wSess = max(0, w.sessions)
                    if wCost > 0 || wTok > 0 || wSess > 0 {
                        wsKnownSources[w.name, default: []].insert(item.source)
                    }
                    var cur = wsMap[w.name] ?? (0.0, 0.0, 0, 0)
                    neumaierAdd(&cur.cost, &cur.comp, wCost)
                    cur.tokens &+= wTok
                    cur.sessions &+= wSess
                    wsMap[w.name] = cur
                }
            } else {
                srcCost = 0.0
                srcTokens = 0
            }

            entries.append(SourceUsageShare(
                source: item.source,
                costUSD: srcCost,
                totalTokens: srcTokens,
                isAvailable: item.isAvailable,
                isPartial: item.isAvailable && item.isPartial
            ))
        }

        for (name, paths) in combinedLocalWsPaths where paths.count > 1 {
            ambiguousLocalWsNames.insert(name)
        }
        let exactTotalCost = CoreKit.nonNeg(totalCost + totalCostComp)
        let multiSourceOrDevice = requestedSources.count > 1 || maxSourceDeviceCount > 1 || anyRemote
        // Single-source multi-day dropped rows (before merge) OR multi-source/device top-5 cap both hide exact Hero % (M6)!
        let wsTruncated = anyDroppedRowsBeforeMerge
            || (multiSourceOrDevice && (anySourceTop5Truncated || wsMap.count > 5 || !missingSources.isEmpty || !partialSources.isEmpty))
        let wsApprox = wsTruncated || anyUnattributedRemoteWS || !missingSources.isEmpty || !partialSources.isEmpty
        // Local-only Git $/commit requires complete, untruncated local workspace totals & verified local path evidence!
        let localWsIncomplete = anyDroppedRowsBeforeMerge
            || anyLocalWsEvidenceIncomplete
            || !missingSources.isEmpty
            || !partialSources.isEmpty
            || (requestedSources.count > 1 && anySourceTop5Truncated)
        var localWsFinal: [String: Double] = [:]
        if !localWsIncomplete {
            localWsFinal.reserveCapacity(localWsCostMap.count)
            for (name, v) in localWsCostMap where !ambiguousLocalWsNames.contains(name) {
                let exact = CoreKit.nonNeg(v.cost + v.comp)
                if exact > 0 { localWsFinal[name] = exact }
            }
        }

        let combinedPeriod: PeriodUsage
        if nonNilPeriods.isEmpty {
            combinedPeriod = PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0)
        } else if nonNilPeriods.count == 1 && nonNilPeriods[0].workspaces.count <= 5 {
            let only = nonNilPeriods[0]
            combinedPeriod = PeriodUsage(
                cost: exactTotalCost,
                models: only.models,
                totalMessages: only.totalMessages,
                totalTokens: only.totalTokens,
                cacheCliffs: only.cacheCliffs,
                cacheCliffCost: CoreKit.nonNeg(only.cacheCliffCost),
                workspaces: only.workspaces
            )
        } else {
            let orderedModelIds = modelOrder.sorted { a, b in
                let ra = modelOrderRank[a] ?? Int.max
                let rb = modelOrderRank[b] ?? Int.max
                return ra != rb ? ra < rb : a < b
            }
            let mergedModels: [ModelUsage] = orderedModelIds.compactMap { id in
                guard let a = modelMap[id] else { return nil }
                return ModelUsage(
                    id: id,
                    name: a.name,
                    cost: CoreKit.nonNeg(a.cost + a.costComp),
                    messages: a.messages,
                    inputTokens: a.inputTokens,
                    outputTokens: a.outputTokens,
                    cacheRead: a.cacheRead,
                    cacheWrite: a.cacheWrite
                )
            }
            let sortedWS = Array(wsMap.map { (name, v) in
                WorkspaceUsage(name: name, cost: CoreKit.nonNeg(v.cost + v.comp), tokens: v.tokens, sessions: v.sessions)
            }.sorted {
                if $0.cost != $1.cost { return $0.cost > $1.cost }
                if $0.tokens != $1.tokens { return $0.tokens > $1.tokens }
                if $0.sessions != $1.sessions { return $0.sessions > $1.sessions }
                return $0.name < $1.name
            }.prefix(5))
            combinedPeriod = PeriodUsage(
                cost: exactTotalCost,
                models: mergedModels,
                totalMessages: totalMsgs,
                totalTokens: totalToks,
                cacheCliffs: cliffs,
                cacheCliffCost: CoreKit.nonNeg(cliffCost + cliffCostComp),
                workspaces: sortedWS
            )
        }

        let remoteCount = max(allRemoteDeviceIds.count, anyRemote ? 1 : 0)
        let breakdown = UsageSourceBreakdown(
            requestedSources: requestedSources,
            entries: entries,
            totalCostUSD: exactTotalCost,
            totalTokens: totalToks,
            modelSourcesById: modelSourcesById,
            workspaceKnownSourcesByName: wsKnownSources,
            workspaceAttributionIsTop5Truncated: wsTruncated,
            workspaceSharesAreApproximate: wsApprox,
            localWorkspaceCostByName: localWsFinal,
            ambiguousLocalWorkspaceNames: ambiguousLocalWsNames,
            localWorkspaceCostIsIncomplete: localWsIncomplete,
            localWorkspacePathsByName: combinedLocalWsPaths,
            missingSources: missingSources,
            partialSources: partialSources,
            hasRemoteData: anyRemote,
            contributingRemoteDeviceCount: remoteCount
        )
        return (combinedPeriod, breakdown)
    }

    /// Unified per-`(source, localDevice, dayKey)` scan-vs-archive authoritative selector shared across Week, Month, and Year.
    /// Same-device same-source records are NEVER double-counted: intervals union idempotently (preserving pruned archived
    /// intervals alongside newly scanned intervals), while retained seconds never regress below the higher watermark.
    public static func selectAuthoritativeLocalDayTime(
        scanned: DayTimeUsage?,
        archived: DayTimeUsage?
    ) -> DayTimeUsage? {
        let sValid: DayTimeUsage? = scanned.flatMap { ($0.totalSeconds > 0 || !$0.intervals.isEmpty || !$0.utcIntervals.isEmpty) ? $0 : nil }
        let aValid: DayTimeUsage? = archived.flatMap { ($0.totalSeconds > 0 || !$0.intervals.isEmpty || !$0.utcIntervals.isEmpty) ? $0 : nil }
        switch (sValid, aValid) {
        case (nil, nil):
            return nil
        case (let s?, nil):
            let utcU = unionUTCEpochIntervals(s.utcIntervals)
            if !s.intervals.isEmpty {
                let u = unionDayIntervals(s.intervals)
                return DayTimeUsage(
                    intervals: u.intervals,
                    totalSeconds: min(86_400, max(max(u.totalSeconds, utcU.totalSeconds), max(0, s.totalSeconds))),
                    utcIntervals: utcU.intervals
                )
            }
            return DayTimeUsage(intervals: [], totalSeconds: min(86_400, max(max(0, s.totalSeconds), utcU.totalSeconds)), utcIntervals: utcU.intervals)
        case (nil, let a?):
            let utcU = unionUTCEpochIntervals(a.utcIntervals)
            if !a.intervals.isEmpty {
                let u = unionDayIntervals(a.intervals)
                return DayTimeUsage(
                    intervals: u.intervals,
                    totalSeconds: min(86_400, max(max(u.totalSeconds, utcU.totalSeconds), max(0, a.totalSeconds))),
                    utcIntervals: utcU.intervals
                )
            }
            return DayTimeUsage(intervals: [], totalSeconds: min(86_400, max(max(0, a.totalSeconds), utcU.totalSeconds)), utcIntervals: utcU.intervals)
        case (let s?, let a?):
            let maxRetained = min(86_400, max(max(0, s.totalSeconds), max(0, a.totalSeconds)))
            let mergedUTC: (intervals: [UTCEpochInterval], totalSeconds: Int) = {
                if !s.utcIntervals.isEmpty && !a.utcIntervals.isEmpty {
                    return unionUTCEpochIntervals(s.utcIntervals + a.utcIntervals)
                }
                // R6 M1: Retain exact UTC evidence when the UTC-bearing side completely covers the other side's
                // wall-clock intervals and duration (e.g., merging a live NY fall-back scan against its own legacy archive).
                if !s.utcIntervals.isEmpty {
                    let sUTC = unionUTCEpochIntervals(s.utcIntervals)
                    let aCovered = (a.intervals.isEmpty || intervalsCover(s.intervals, target: a.intervals))
                        && sUTC.totalSeconds >= max(0, s.totalSeconds)
                        && max(0, s.totalSeconds) >= max(0, a.totalSeconds)
                    if aCovered { return sUTC }
                }
                if !a.utcIntervals.isEmpty {
                    let aUTC = unionUTCEpochIntervals(a.utcIntervals)
                    let sCovered = (s.intervals.isEmpty || intervalsCover(a.intervals, target: s.intervals))
                        && aUTC.totalSeconds >= max(0, a.totalSeconds)
                        && max(0, a.totalSeconds) >= max(0, s.totalSeconds)
                    if sCovered { return aUTC }
                }
                return ([], 0)
            }()
            if !s.intervals.isEmpty && !a.intervals.isEmpty {
                let u = unionDayIntervals(s.intervals + a.intervals)
                return DayTimeUsage(
                    intervals: u.intervals,
                    totalSeconds: min(86_400, max(max(u.totalSeconds, mergedUTC.totalSeconds), maxRetained)),
                    utcIntervals: mergedUTC.intervals
                )
            } else if !s.intervals.isEmpty {
                let u = unionDayIntervals(s.intervals)
                return DayTimeUsage(
                    intervals: u.intervals,
                    totalSeconds: min(86_400, max(max(u.totalSeconds, mergedUTC.totalSeconds), maxRetained)),
                    utcIntervals: mergedUTC.intervals
                )
            } else if !a.intervals.isEmpty {
                let u = unionDayIntervals(a.intervals)
                return DayTimeUsage(
                    intervals: u.intervals,
                    totalSeconds: min(86_400, max(max(u.totalSeconds, mergedUTC.totalSeconds), maxRetained)),
                    utcIntervals: mergedUTC.intervals
                )
            } else {
                return DayTimeUsage(intervals: [], totalSeconds: min(86_400, max(maxRetained, mergedUTC.totalSeconds)), utcIntervals: mergedUTC.intervals)
            }
        }
    }

    public struct AuthoritativeLocalDayTime: Equatable, Sendable {
        public let usage: DayTimeUsage
        public let isEstimated: Bool
        public let timeZoneId: String?

        public init(usage: DayTimeUsage, isEstimated: Bool, timeZoneId: String?) {
            self.usage = usage
            self.isEstimated = isEstimated
            self.timeZoneId = timeZoneId
        }
    }

    /// Timezone-aware local scan-vs-archive authoritative selector (M3):
    /// - Matching timezone (`archivedTimeZoneId == currentTimeZoneId`): monotonic interval union (preserves pruned morning + live afternoon).
    /// - Timezone mismatch or legacy nil-timezone archive WITH live rescan (`scanned != nil`): rebuilds cleanly in `currentTimeZoneId`
    ///   without unioning cross-timezone wall-clock intervals (prevents 10:00 UTC + 18:00 Shanghai = 3600s double-counting!).
    /// - Timezone mismatch or legacy nil-timezone archive WITHOUT live scan (`scanned == nil`, un-rescanable pruned history):
    ///   retains totalSeconds ONLY as explicitly flagged estimated (`intervals: []`, `isEstimated: true`).
    public static func selectAuthoritativeLocalDayTime(
        scanned: DayTimeUsage?,
        archived: DayTimeUsage?,
        archivedTimeZoneId: String?,
        currentTimeZoneId: String
    ) -> AuthoritativeLocalDayTime? {
        let sValid: DayTimeUsage? = scanned.flatMap { ($0.totalSeconds > 0 || !$0.intervals.isEmpty || !$0.utcIntervals.isEmpty) ? $0 : nil }
        let aValid: DayTimeUsage? = archived.flatMap { ($0.totalSeconds > 0 || !$0.intervals.isEmpty || !$0.utcIntervals.isEmpty) ? $0 : nil }
        let normArchTZ = archivedTimeZoneId.flatMap(CoreKit.nonEmpty)
        let tzMatches = (normArchTZ == currentTimeZoneId)

        switch (sValid, aValid) {
        case (nil, nil):
            return nil
        case (let s?, nil):
            let chosen = selectAuthoritativeLocalDayTime(scanned: s, archived: nil)!
            let wallSecs = chosen.intervals.isEmpty ? 0 : unionDayIntervals(chosen.intervals).totalSeconds
            let utcSecs = chosen.utcIntervals.isEmpty ? 0 : unionUTCEpochIntervals(chosen.utcIntervals).totalSeconds
            let exactSecs = max(wallSecs, utcSecs)
            let est = ((chosen.intervals.isEmpty && chosen.utcIntervals.isEmpty) && chosen.totalSeconds > 0) || (exactSecs < chosen.totalSeconds)
            return AuthoritativeLocalDayTime(usage: chosen, isEstimated: est, timeZoneId: currentTimeZoneId)
        case (nil, let a?):
            if tzMatches {
                let chosen = selectAuthoritativeLocalDayTime(scanned: nil, archived: a)!
                let wallSecs = chosen.intervals.isEmpty ? 0 : unionDayIntervals(chosen.intervals).totalSeconds
                let utcSecs = chosen.utcIntervals.isEmpty ? 0 : unionUTCEpochIntervals(chosen.utcIntervals).totalSeconds
                let exactSecs = max(wallSecs, utcSecs)
                let est = ((chosen.intervals.isEmpty && chosen.utcIntervals.isEmpty) && chosen.totalSeconds > 0) || (exactSecs < chosen.totalSeconds)
                return AuthoritativeLocalDayTime(usage: chosen, isEstimated: est, timeZoneId: currentTimeZoneId)
            }
            // Legacy/cross-timezone retained archive whose local logs are gone -> preserve duration ONLY as estimated!
            let secs = min(86_400, max(0, a.totalSeconds))
            guard secs > 0 else { return nil }
            return AuthoritativeLocalDayTime(
                usage: DayTimeUsage(intervals: [], totalSeconds: secs),
                isEstimated: true,
                timeZoneId: normArchTZ
            )
        case (let s?, let a?):
            if tzMatches {
                let chosen = selectAuthoritativeLocalDayTime(scanned: s, archived: a)!
                let wallSecs = chosen.intervals.isEmpty ? 0 : unionDayIntervals(chosen.intervals).totalSeconds
                let utcSecs = chosen.utcIntervals.isEmpty ? 0 : unionUTCEpochIntervals(chosen.utcIntervals).totalSeconds
                let exactSecs = max(wallSecs, utcSecs)
                let est = ((chosen.intervals.isEmpty && chosen.utcIntervals.isEmpty) && chosen.totalSeconds > 0) || (exactSecs < chosen.totalSeconds)
                return AuthoritativeLocalDayTime(usage: chosen, isEstimated: est, timeZoneId: currentTimeZoneId)
            }
            // M2: Unmigrated/unknown-TZ/mismatched archive: ONLY replace when scanned has complete intervals covering >= archived duration!
            let sChosen = selectAuthoritativeLocalDayTime(scanned: s, archived: nil)!
            let sWall = sChosen.intervals.isEmpty ? 0 : unionDayIntervals(sChosen.intervals).totalSeconds
            let sUTC = sChosen.utcIntervals.isEmpty ? 0 : unionUTCEpochIntervals(sChosen.utcIntervals).totalSeconds
            let sExact = max(sWall, sUTC)
            let sHasCompleteIntervals = (!sChosen.intervals.isEmpty || !sChosen.utcIntervals.isEmpty) && sExact >= sChosen.totalSeconds
            if sHasCompleteIntervals && sChosen.totalSeconds >= min(86_400, max(0, a.totalSeconds)) {
                return AuthoritativeLocalDayTime(usage: sChosen, isEstimated: false, timeZoneId: currentTimeZoneId)
            }
            let boundedSecs = min(86_400, max(max(0, a.totalSeconds), sChosen.totalSeconds))
            return AuthoritativeLocalDayTime(
                usage: DayTimeUsage(intervals: a.intervals, totalSeconds: boundedSecs, utcIntervals: a.utcIntervals),
                isEstimated: true,
                timeZoneId: normArchTZ
            )
        }
    }

    /// Returns `true` iff every second of `target` is contained within `covering` (both normalized/unioned) (S2).
    public static func intervalsCover(_ covering: [ActiveInterval], target: [ActiveInterval]) -> Bool {
        guard !target.isEmpty else { return true }
        guard !covering.isEmpty else { return false }
        let cov = unionDayIntervals(covering).intervals
        let tgt = unionDayIntervals(target).intervals
        guard !cov.isEmpty else { return false }
        var ci = 0
        for t in tgt {
            while ci < cov.count && cov[ci].endSec < t.startSec { ci &+= 1 }
            guard ci < cov.count && cov[ci].startSec <= t.startSec && cov[ci].endSec >= t.endSec else {
                return false
            }
        }
        return true
    }

    /// Returns `true` iff `scanned` (under `scanStatus == .complete`) proves exact measured coverage
    /// over 100% of the retained `archived` day so a prior `timeIsEstimated` flag may be cleared (S2 / R6 M1).
    public static func measuredScanCoversArchivedDay(
        scanned: DayTimeUsage,
        archived: DayTimeUsage,
        scanStatus: SourceScanStatus
    ) -> Bool {
        guard scanStatus == .complete else { return false }
        if !scanned.utcIntervals.isEmpty && !archived.utcIntervals.isEmpty {
            let sUTC = unionUTCEpochIntervals(scanned.utcIntervals)
            let aUTC = unionUTCEpochIntervals(archived.utcIntervals)
            guard !sUTC.intervals.isEmpty, sUTC.totalSeconds >= scanned.totalSeconds,
                  !aUTC.intervals.isEmpty, aUTC.totalSeconds >= archived.totalSeconds else { return false }
            return utcIntervalsCover(sUTC.intervals, target: aUTC.intervals)
        }
        let sUnion = unionDayIntervals(scanned.intervals)
        let sUTC = unionUTCEpochIntervals(scanned.utcIntervals)
        let sExact = max(sUnion.totalSeconds, sUTC.totalSeconds)
        guard (!sUnion.intervals.isEmpty || !sUTC.intervals.isEmpty), sExact >= scanned.totalSeconds else { return false }
        let aUnion = unionDayIntervals(archived.intervals)
        guard !aUnion.intervals.isEmpty, aUnion.totalSeconds >= archived.totalSeconds else { return false }
        return intervalsCover(sUnion.intervals, target: aUnion.intervals)
    }

    /// Offsets a valid `"YYYY-MM-DD"` day key by `delta` civil days using pure Gregorian math.
    public static func offsetDayKey(_ dayKey: String, byDays delta: Int) -> String? {
        guard let c = AppDate.parseDayKeyComponents(dayKey, minYear: 1970, maxYear: 9998) else { return nil }
        return AppDate.formatDayKey(civilDays: AppDate.daysFromCivil(year: c.year, month: c.month, day: c.day) &+ delta)
    }

    /// Resolves a `TimeZone` from a persisted `NativeScannerLogic.timeZoneStamp` (`"<id>|<std>|<dst>"`).
    public static func resolveTimeZone(fromStamp stamp: String?) -> TimeZone? {
        guard let raw = stamp.flatMap(CoreKit.nonEmpty) else { return nil }
        let parts = raw.split(separator: "|", omittingEmptySubsequences: false)
        if let first = parts.first, !first.isEmpty {
            let ident = String(first)
            if let tz = TimeZone(identifier: ident) { return tz }
            if ident == "UTC" || ident == "GMT" { return TimeZone(secondsFromGMT: 0) }
        }
        if parts.count >= 3, let std = Int(parts[1]), let dst = Int(parts[2]), dst == 0 {
            return TimeZone(secondsFromGMT: std)
        }
        return nil
    }

    private struct DayOffsetSegment {
        let utcStart: Int
        let utcEnd: Int
        let offsetSec: Int
        let wallStart: Int
        let wallEnd: Int
    }

    private static func localCivilDay(forEpochUTC epoch: Int, in tz: TimeZone) -> Int {
        let off = tz.secondsFromGMT(for: Date(timeIntervalSince1970: Double(epoch)))
        let shifted = epoch &+ off
        return shifted >= 0 ? (shifted / 86_400) : ((shifted &- 86_399) / 86_400)
    }

    private static func bsearchFirstEpoch(_ lo: Int, _ hi: Int, _ pred: (Int) -> Bool) -> Int {
        var l = lo, r = hi
        while l < r {
            let mid = l &+ ((r &- l) >> 1)
            if pred(mid) { r = mid } else { l = mid &+ 1 }
        }
        return l
    }

    /// Exact offset-segmented civil-day partition matching `Core_NativeScanner.swift:NativeTZCache.splitEpochInterval` (M1).
    /// Handles 23h spring-forward days, 25h fall-back days, 00:00 DST transitions, half-hour offsets, and date-line zones identically!
    private static func dayOffsetSegments(dayKey: String, in timeZone: TimeZone) -> (dayEp: Int, segments: [DayOffsetSegment])? {
        guard let c = AppDate.parseDayKeyComponents(dayKey, minYear: 1970, maxYear: 9998) else { return nil }
        let civilDay = AppDate.daysFromCivil(year: c.year, month: c.month, day: c.day)
        let dayEp = civilDay &* 86_400

        let initOff = timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(dayEp)))
        var probe = dayEp &- initOff &+ 43_200
        var probeDay = localCivilDay(forEpochUTC: probe, in: timeZone)
        var steps = 0
        while probeDay < civilDay && steps < 8 {
            probe &+= 43_200
            probeDay = localCivilDay(forEpochUTC: probe, in: timeZone)
            steps &+= 1
        }
        while probeDay > civilDay && steps < 8 {
            probe &-= 43_200
            probeDay = localCivilDay(forEpochUTC: probe, in: timeZone)
            steps &+= 1
        }
        guard probeDay == civilDay else { return nil }

        let startUTC = bsearchFirstEpoch(probe &- 108_000, probe) { localCivilDay(forEpochUTC: $0, in: timeZone) >= civilDay }
        let endUTC = bsearchFirstEpoch(probe, probe &+ 108_000) { localCivilDay(forEpochUTC: $0, in: timeZone) > civilDay }
        guard endUTC > startUTC else { return nil }

        var segments: [DayOffsetSegment] = []
        var sub = startUTC
        var segGuard = 0
        while sub < endUTC && segGuard < 8 {
            segGuard &+= 1
            let sOff = timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(sub)))
            let eOff = timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(endUTC &- 1)))
            let nxt = (eOff == sOff) ? endUTC : bsearchFirstEpoch(sub, endUTC) {
                timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: Double($0))) != sOff
            }
            let ws = min(max(sub &+ sOff &- dayEp, 0), 86_400)
            let we = min(max(nxt &+ sOff &- dayEp, 0), 86_400)
            if nxt > sub && we > ws {
                segments.append(DayOffsetSegment(utcStart: sub, utcEnd: nxt, offsetSec: sOff, wallStart: ws, wallEnd: we))
            }
            if nxt <= sub { break }
            sub = nxt
        }
        guard !segments.isEmpty else { return nil }
        return (dayEp, segments)
    }

    private static func dayKey(forEpochUTC epoch: Int, in timeZone: TimeZone) -> String {
        let civil = localCivilDay(forEpochUTC: epoch, in: timeZone)
        return AppDate.formatDayKey(civilDays: civil)
    }

    /// Unions overlapping/touching absolute UTC epoch intervals `[startEpoch, endEpoch)` (P0-01).
    public static func unionUTCEpochIntervals(_ intervals: [UTCEpochInterval]) -> (intervals: [UTCEpochInterval], totalSeconds: Int) {
        UTCEpochInterval.union(intervals)
    }

    /// Returns `true` iff every second of `target` UTC intervals is covered by `covering` UTC intervals (P0-02).
    public static func utcIntervalsCover(_ covering: [UTCEpochInterval], target: [UTCEpochInterval]) -> Bool {
        let tgt = unionUTCEpochIntervals(target).intervals
        guard !tgt.isEmpty else { return true }
        let cov = unionUTCEpochIntervals(covering).intervals
        guard !cov.isEmpty else { return false }
        var ci = 0
        for t in tgt {
            while ci < cov.count && cov[ci].endEpoch < t.startEpoch { ci &+= 1 }
            guard ci < cov.count && cov[ci].startEpoch <= t.startEpoch && cov[ci].endEpoch >= t.endEpoch else {
                return false
            }
        }
        return true
    }

    /// Resolves wall-clock `intervals` on `dayKey` in `timeZoneId` into exact `[UTCEpochInterval]`.
    /// Returns `nil` if `timeZoneId` cannot be resolved, or if any interval falls in a nonexistent spring-forward gap
    /// or an ambiguous fall-back repeated wall-clock hour (P0-01 + P0-02).
    public static func resolveWallIntervalsToUTC(
        dayKey: String,
        intervals: [ActiveInterval],
        timeZoneId: String
    ) -> [UTCEpochInterval]? {
        guard AppDate.isValidDayKey(dayKey),
              let tz = resolveTimeZone(fromStamp: timeZoneId) else { return nil }
        let union = unionDayIntervals(intervals)
        guard !union.intervals.isEmpty else { return [] }
        guard let (dayEp, segments) = dayOffsetSegments(dayKey: dayKey, in: tz) else { return nil }

        var out: [UTCEpochInterval] = []
        out.reserveCapacity(union.intervals.count)
        for iv in union.intervals {
            let s = max(0, min(86_400, iv.startSec))
            let e = max(s, min(86_400, iv.endSec))
            guard e > s else { continue }
            let wantDur = e &- s

            if segments.count > 1 {
                for i in 0..<segments.count {
                    for j in (i &+ 1)..<segments.count {
                        let ambS = max(segments[i].wallStart, segments[j].wallStart)
                        let ambE = min(segments[i].wallEnd, segments[j].wallEnd)
                        if ambS < ambE && max(s, ambS) < min(e, ambE) {
                            return nil
                        }
                    }
                }
            }

            var matchedWallDur = 0
            for seg in segments {
                let ovS = max(s, seg.wallStart)
                let ovE = min(e, seg.wallEnd)
                guard ovE > ovS else { continue }
                let uS = ovS &+ dayEp &- seg.offsetSec
                let uE = ovE &+ dayEp &- seg.offsetSec
                guard uS >= seg.utcStart, uE <= seg.utcEnd, uE > uS else { return nil }
                out.append(UTCEpochInterval(startEpoch: uS, endEpoch: uE, model: iv.model))
                matchedWallDur &+= (ovE &- ovS)
            }
            guard matchedWallDur == wantDur else { return nil }
        }
        return unionUTCEpochIntervals(out).intervals
    }

    /// Result of converting a single archived day-time entry onto `targetTimeZoneId` via the exact DST offset-segmented UTC timeline (M1 + P0-01).
    public struct SingleEntryRebucketResult: Equatable, Sendable {
        public let convertedCleanly: Bool
        public let intervalsByDay: [String: [ActiveInterval]]
        public let utcIntervalsByDay: [String: [UTCEpochInterval]]
        public let utcDurationByDay: [String: Int]
        public let hasTargetFallBackWallOverlap: Bool
        public let estimatedDayKeys: Set<String>
    }

    /// Converts ONE known-TZ archived day entry onto `targetTimeZoneId` using the exact wall-clock ↔ UTC offset-segment bijection (M1 + P0-01):
    /// - Spring-forward (e.g. NY 2026-03-08 23:00–23:30 & 10:00–10:30) converts exact UTC (`03:00–03:30 UTC+1d`, `14:00–14:30 UTC`) without dropping or shifting!
    /// - Nonexistent spring-forward hours (`02:00–03:00`) and ambiguous fall-back repeated hours (`01:00–02:00`) return `convertedCleanly == false`!
    /// - Retains exact `utcIntervalsByDay` per destination day so cross-device/cross-day unioning preserves disjoint fall-back hours!
    public static func rebucketSingleEntry(
        srcDayKey: String,
        entry: ArchivedDayTimeEntry,
        intoTimeZoneId targetTimeZoneId: String
    ) -> SingleEntryRebucketResult {
        let fail = SingleEntryRebucketResult(
            convertedCleanly: false,
            intervalsByDay: [:],
            utcIntervalsByDay: [:],
            utcDurationByDay: [:],
            hasTargetFallBackWallOverlap: false,
            estimatedDayKeys: []
        )
        guard AppDate.isValidDayKey(srcDayKey),
              let dstTZ = resolveTimeZone(fromStamp: targetTimeZoneId),
              let normUsage = selectAuthoritativeLocalDayTime(scanned: entry.usage, archived: nil) else {
            return fail
        }
        let origSecs = min(86_400, max(0, normUsage.totalSeconds))
        let preUTC = unionUTCEpochIntervals(normUsage.utcIntervals)

        var utcPieces: [(start: Int, end: Int, model: String?)] = []
        var totalSourceUTCSecs = 0

        if !preUTC.intervals.isEmpty && preUTC.totalSeconds >= origSecs && preUTC.totalSeconds > 0 {
            // R6 M1: Persisted exact UTC epoch intervals directly bypass ambiguous wall-clock inversion (e.g. NY fall-back 01:00)!
            utcPieces.reserveCapacity(preUTC.intervals.count)
            for u in preUTC.intervals where u.endEpoch > u.startEpoch {
                utcPieces.append((u.startEpoch, u.endEpoch, u.model))
                totalSourceUTCSecs &+= (u.endEpoch &- u.startEpoch)
            }
            guard totalSourceUTCSecs == preUTC.totalSeconds else { return fail }
        } else {
            guard let srcTZId = entry.timeZoneId.flatMap(CoreKit.nonEmpty),
                  let srcTZ = resolveTimeZone(fromStamp: srcTZId) else {
                return fail
            }
            let ivs = normUsage.intervals
            guard origSecs > 0, !ivs.isEmpty else { return fail }
            let ivUnion = unionDayIntervals(ivs)
            guard ivUnion.totalSeconds >= origSecs else { return fail }

            guard let (srcDayEp, srcSegments) = dayOffsetSegments(dayKey: srcDayKey, in: srcTZ) else {
                return fail
            }

            utcPieces.reserveCapacity(ivUnion.intervals.count)
            for iv in ivUnion.intervals {
                let s = max(0, min(86_400, iv.startSec))
                let e = max(s, min(86_400, iv.endSec))
                guard e > s else { continue }
                let wantDur = e &- s

                if srcSegments.count > 1 {
                    for i in 0..<srcSegments.count {
                        for j in (i &+ 1)..<srcSegments.count {
                            let ambS = max(srcSegments[i].wallStart, srcSegments[j].wallStart)
                            let ambE = min(srcSegments[i].wallEnd, srcSegments[j].wallEnd)
                            if ambS < ambE && max(s, ambS) < min(e, ambE) {
                                return fail
                            }
                        }
                    }
                }

                var matchedWallDur = 0
                for seg in srcSegments {
                    let ovS = max(s, seg.wallStart)
                    let ovE = min(e, seg.wallEnd)
                    guard ovE > ovS else { continue }
                    let uS = ovS &+ srcDayEp &- seg.offsetSec
                    let uE = ovE &+ srcDayEp &- seg.offsetSec
                    guard uS >= seg.utcStart, uE <= seg.utcEnd, uE > uS else { return fail }
                    utcPieces.append((uS, uE, iv.model))
                    matchedWallDur &+= (ovE &- ovS)
                    totalSourceUTCSecs &+= (uE &- uS)
                }
                guard matchedWallDur == wantDur else { return fail }
            }
            guard totalSourceUTCSecs == origSecs else { return fail }
        }
        let expectedUTCTotal = totalSourceUTCSecs

        var outIvsByDay: [String: [ActiveInterval]] = [:]
        var outUTCIvsByDay: [String: [UTCEpochInterval]] = [:]
        var outUTCSecsByDay: [String: Int] = [:]
        var outEstKeys = Set<String>()
        var totalTargetUTCSecs = 0

        for piece in utcPieces {
            var cursor = piece.start
            var guardSteps = 0
            while cursor < piece.end && guardSteps < 8 {
                guardSteps &+= 1
                let dstDayKey = dayKey(forEpochUTC: cursor, in: dstTZ)
                guard let (dstDayEp, dstSegments) = dayOffsetSegments(dayKey: dstDayKey, in: dstTZ) else {
                    return fail
                }
                guard let seg = dstSegments.first(where: { cursor >= $0.utcStart && cursor < $0.utcEnd }) else {
                    return fail
                }
                let segEnd = min(piece.end, seg.utcEnd)
                guard segEnd > cursor else { return fail }
                let localStart = max(0, min(86_400, cursor &+ seg.offsetSec &- dstDayEp))
                let localEnd = max(localStart, min(86_400, segEnd &+ seg.offsetSec &- dstDayEp))
                let dur = segEnd &- cursor
                guard (localEnd &- localStart) == dur, dur > 0 else { return fail }
                outIvsByDay[dstDayKey, default: []].append(
                    ActiveInterval(startSec: localStart, endSec: localEnd, model: piece.model)
                )
                outUTCIvsByDay[dstDayKey, default: []].append(
                    UTCEpochInterval(startEpoch: cursor, endEpoch: segEnd, model: piece.model)
                )
                outUTCSecsByDay[dstDayKey, default: 0] &+= dur
                totalTargetUTCSecs &+= dur
                if entry.isEstimated {
                    outEstKeys.insert(dstDayKey)
                }
                cursor = segEnd
            }
            guard cursor == piece.end else { return fail }
        }
        guard totalTargetUTCSecs == expectedUTCTotal else { return fail }

        var hasTargetWallOverlap = false
        for (dk, dayIvs) in outIvsByDay {
            let wallUnion = unionDayIntervals(dayIvs).totalSeconds
            let utcDur = outUTCSecsByDay[dk] ?? 0
            if wallUnion < utcDur {
                hasTargetWallOverlap = true
            }
        }

        return SingleEntryRebucketResult(
            convertedCleanly: true,
            intervalsByDay: outIvsByDay,
            utcIntervalsByDay: outUTCIvsByDay,
            utcDurationByDay: outUTCSecsByDay,
            hasTargetFallBackWallOverlap: hasTargetWallOverlap,
            estimatedDayKeys: outEstKeys
        )
    }

    /// Re-projects detailed archived/remote day-time entries (including any `extraLayers`) onto the unified UTC timeline
    /// and re-buckets them into `targetTimeZoneId` local calendar days across midnight/month/year/DST/date-line boundaries (M1 + P0-01 + P0-02 + P0-03).
    /// Retains exact `utcIntervals` on every resulting `DayTimeUsage` so downstream cross-device/cross-source unioning
    /// preserves disjoint fall-back repeated hours without wall-clock collision!
    public static func rebucketTimeEntries(
        _ entries: [String: ArchivedDayTimeEntry],
        intoTimeZoneId targetTimeZoneId: String,
        dayFilter: ((String) -> Bool)? = nil
    ) -> (days: [String: DayTimeUsage], estimatedDayKeys: Set<String>, unconvertibleDayKeys: Set<String>) {
        guard !entries.isEmpty else { return ([:], [], []) }

        var intervalsByDay: [String: [ActiveInterval]] = [:]
        var utcIntervalsByDay: [String: [UTCEpochInterval]] = [:]
        var fallbackSecsByDay: [String: Int] = [:]
        var estimatedKeys = Set<String>()
        var unconvertibleKeys = Set<String>()

        func processLayer(srcDayKey: String, usage: DayTimeUsage, timeZoneId: String?, isEstimated: Bool) {
            guard usage.totalSeconds > 0 || !usage.intervals.isEmpty || !usage.utcIntervals.isEmpty else { return }
            let normSrcTZId = timeZoneId.flatMap(CoreKit.nonEmpty)
            let normUsage = selectAuthoritativeLocalDayTime(scanned: usage, archived: nil)
            let secs = min(86_400, max(0, normUsage?.totalSeconds ?? usage.totalSeconds))
            let ivs = normUsage?.intervals ?? []
            let ivUnionSecs = ivs.isEmpty ? 0 : unionDayIntervals(ivs).totalSeconds
            let preUTC = normUsage?.utcIntervals ?? []
            let preUTCUnionSecs = preUTC.isEmpty ? 0 : unionUTCEpochIntervals(preUTC).totalSeconds
            let hasCompleteIntervals = (!ivs.isEmpty && ivUnionSecs >= secs) || (!preUTC.isEmpty && preUTCUnionSecs >= secs)

            if normSrcTZId == targetTimeZoneId {
                if !ivs.isEmpty {
                    intervalsByDay[srcDayKey, default: []].append(contentsOf: ivs)
                }
                if !preUTC.isEmpty {
                    utcIntervalsByDay[srcDayKey, default: []].append(contentsOf: preUTC)
                } else if !ivs.isEmpty, let resolvedUTC = resolveWallIntervalsToUTC(dayKey: srcDayKey, intervals: ivs, timeZoneId: targetTimeZoneId) {
                    utcIntervalsByDay[srcDayKey, default: []].append(contentsOf: resolvedUTC)
                }
                if secs > max(ivUnionSecs, preUTCUnionSecs) {
                    fallbackSecsByDay[srcDayKey] = max(fallbackSecsByDay[srcDayKey] ?? 0, secs)
                }
                if isEstimated || !hasCompleteIntervals {
                    estimatedKeys.insert(srcDayKey)
                }
                return
            }

            let layerEntry = ArchivedDayTimeEntry(usage: usage, timeZoneId: normSrcTZId, isEstimated: isEstimated)
            let single = rebucketSingleEntry(srcDayKey: srcDayKey, entry: layerEntry, intoTimeZoneId: targetTimeZoneId)
            if single.convertedCleanly {
                for (dstDayKey, dayIvs) in single.intervalsByDay {
                    intervalsByDay[dstDayKey, default: []].append(contentsOf: dayIvs)
                }
                for (dstDayKey, dayUTCIvs) in single.utcIntervalsByDay {
                    utcIntervalsByDay[dstDayKey, default: []].append(contentsOf: dayUTCIvs)
                }
                for (dstDayKey, utcDur) in single.utcDurationByDay {
                    let wallDur = unionDayIntervals(single.intervalsByDay[dstDayKey] ?? []).totalSeconds
                    if utcDur > wallDur {
                        fallbackSecsByDay[dstDayKey] = max(fallbackSecsByDay[dstDayKey] ?? 0, min(86_400, utcDur))
                    }
                }
                estimatedKeys.formUnion(single.estimatedDayKeys)
            } else {
                if secs > 0 {
                    fallbackSecsByDay[srcDayKey] = max(fallbackSecsByDay[srcDayKey] ?? 0, secs)
                    estimatedKeys.insert(srcDayKey)
                    unconvertibleKeys.insert(srcDayKey)
                }
            }
        }

        for (srcDayKey, entry) in entries where AppDate.isValidDayKey(srcDayKey) {
            processLayer(srcDayKey: srcDayKey, usage: entry.usage, timeZoneId: entry.timeZoneId, isEstimated: entry.isEstimated)
            for layer in entry.extraLayers {
                let lIvs = layer.timeIntervals ?? []
                let lUTCIvs = layer.utcIntervals ?? []
                let lUsage = DayTimeUsage(intervals: lIvs, totalSeconds: min(86_400, max(0, layer.timeSeconds)), utcIntervals: lUTCIvs)
                let lEst = (layer.timeIsEstimated == true) || (lIvs.isEmpty && lUTCIvs.isEmpty && layer.timeSeconds > 0)
                processLayer(srcDayKey: srcDayKey, usage: lUsage, timeZoneId: layer.timeZoneId, isEstimated: lEst)
            }
        }

        let allKeys = Set(intervalsByDay.keys).union(utcIntervalsByDay.keys).union(fallbackSecsByDay.keys)
        var outDays: [String: DayTimeUsage] = [:]
        var outEstimated = Set<String>()
        var outUnconvertible = Set<String>()
        outDays.reserveCapacity(allKeys.count)

        for dk in allKeys where AppDate.isValidDayKey(dk) && (dayFilter?(dk) ?? true) {
            let ivs = intervalsByDay[dk] ?? []
            let wallUnion = ivs.isEmpty ? DayTimeUsage(intervals: [], totalSeconds: 0) : unionDayIntervals(ivs)
            let utcIvs = utcIntervalsByDay[dk] ?? []
            let utcUnion = utcIvs.isEmpty ? (intervals: [UTCEpochInterval](), totalSeconds: 0) : unionUTCEpochIntervals(utcIvs)
            let exactUnionSecs = max(wallUnion.totalSeconds, utcUnion.totalSeconds)
            let fb = fallbackSecsByDay[dk] ?? 0
            let totalSecs = min(86_400, max(exactUnionSecs, fb))
            guard totalSecs > 0 || !wallUnion.intervals.isEmpty || !utcUnion.intervals.isEmpty else { continue }
            outDays[dk] = DayTimeUsage(intervals: wallUnion.intervals, totalSeconds: totalSecs, utcIntervals: utcUnion.intervals)
            if estimatedKeys.contains(dk) || (wallUnion.intervals.isEmpty && utcUnion.intervals.isEmpty) || exactUnionSecs < totalSecs {
                outEstimated.insert(dk)
            }
            if unconvertibleKeys.contains(dk) {
                outUnconvertible.insert(dk)
            }
        }
        return (outDays, outEstimated, outUnconvertible)
    }

    public static func selectAuthoritativeLocalTimeDaysDetailed(
        scanned: [String: DayTimeUsage]?,
        archived: [String: ArchivedDayTimeEntry]?,
        currentTimeZoneId: String,
        scanStatus: SourceScanStatus = .complete,
        partialDayKeys: Set<String> = [],
        dayFilter: ((String) -> Bool)? = nil
    ) -> (days: [String: DayTimeUsage], estimatedDayKeys: Set<String>) {
        // Re-bucket padded archived entries onto `currentTimeZoneId` BEFORE applying `dayFilter` (M1 + P0-01)!
        let rebucketed = archived.map {
            rebucketTimeEntries($0, intoTimeZoneId: currentTimeZoneId, dayFilter: dayFilter)
        } ?? (days: [:], estimatedDayKeys: Set<String>(), unconvertibleDayKeys: Set<String>())

        var keys = Set<String>(rebucketed.days.keys)
        if let scanned {
            for (k, d) in scanned where AppDate.isValidDayKey(k) && (dayFilter?(k) ?? true) && (d.totalSeconds > 0 || !d.intervals.isEmpty || !d.utcIntervals.isEmpty) {
                keys.insert(k)
            }
        }
        guard !keys.isEmpty else { return ([:], []) }

        var out: [String: DayTimeUsage] = [:]
        var est = Set<String>()
        out.reserveCapacity(keys.count)

        for key in keys {
            let sValid: DayTimeUsage? = scanned?[key].flatMap { ($0.totalSeconds > 0 || !$0.intervals.isEmpty || !$0.utcIntervals.isEmpty) ? selectAuthoritativeLocalDayTime(scanned: $0, archived: nil) : nil }
            let aValid: DayTimeUsage? = rebucketed.days[key]
            let aWasEst = rebucketed.estimatedDayKeys.contains(key)
            let aWasUnconvertible = rebucketed.unconvertibleDayKeys.contains(key)
            let dayStatus: SourceScanStatus = (scanStatus != .complete || partialDayKeys.contains(key)) ? .partial : .complete

            switch (sValid, aValid) {
            case (nil, nil):
                continue
            case (let s?, nil):
                out[key] = s
                let sWallUnion = s.intervals.isEmpty ? 0 : unionDayIntervals(s.intervals).totalSeconds
                let sUTCUnion = s.utcIntervals.isEmpty ? 0 : unionUTCEpochIntervals(s.utcIntervals).totalSeconds
                let sExactUnion = max(sWallUnion, sUTCUnion)
                if (s.intervals.isEmpty && s.utcIntervals.isEmpty) || sExactUnion < s.totalSeconds {
                    est.insert(key)
                }
            case (nil, let a?):
                out[key] = a
                if aWasEst { est.insert(key) }
            case (let s?, let a?):
                if aWasUnconvertible {
                    let sWallUnion = s.intervals.isEmpty ? 0 : unionDayIntervals(s.intervals).totalSeconds
                    let sUTCUnion = s.utcIntervals.isEmpty ? 0 : unionUTCEpochIntervals(s.utcIntervals).totalSeconds
                    let sExactUnion = max(sWallUnion, sUTCUnion)
                    let sHasCompleteIntervals = (!s.intervals.isEmpty || !s.utcIntervals.isEmpty) && sExactUnion >= s.totalSeconds
                    if dayStatus == .complete && sHasCompleteIntervals && s.totalSeconds >= a.totalSeconds {
                        // Complete measured scan covering >= unconvertible legacy duration cleanly upgrades!
                        out[key] = s
                    } else {
                        // M2 + R6 M3: Partial scan OR smaller scan against unknown-TZ / shortfall / DST-ambiguous archive:
                        // NEVER shrink 3600s -> 600s AND NEVER sum potential duplicates, while preserving traceable intervals!
                        let boundedSecs = min(86_400, max(a.totalSeconds, s.totalSeconds))
                        let combinedIvs = unionDayIntervals(s.intervals + a.intervals).intervals
                        out[key] = DayTimeUsage(intervals: combinedIvs, totalSeconds: boundedSecs)
                        est.insert(key)
                    }
                } else {
                    // Both `s` and `a` are in the unified `currentTimeZoneId` frame -> exact monotonic union!
                    if let merged = selectAuthoritativeLocalDayTime(scanned: s, archived: a) {
                        out[key] = merged
                        let wallUnionSecs = merged.intervals.isEmpty ? 0 : unionDayIntervals(merged.intervals).totalSeconds
                        let utcUnionSecs = merged.utcIntervals.isEmpty ? 0 : unionUTCEpochIntervals(merged.utcIntervals).totalSeconds
                        let exactUnionSecs = max(wallUnionSecs, utcUnionSecs)
                        // S2: Keep `estimated` unless measured `s` (complete!) covers 100% of retained estimated `a`!
                        let stillEstimated = (merged.intervals.isEmpty && merged.utcIntervals.isEmpty)
                            || exactUnionSecs < merged.totalSeconds
                            || (aWasEst && !measuredScanCoversArchivedDay(scanned: s, archived: a, scanStatus: dayStatus))
                        if stillEstimated {
                            est.insert(key)
                        }
                    }
                }
            }
        }
        return (out, est)
    }

    /// Merges one source's local scan map and local archive map using `selectAuthoritativeLocalDayTime`.
    public static func selectAuthoritativeLocalTimeDays(
        scanned: [String: DayTimeUsage]?,
        archived: [String: DayTimeUsage]?,
        dayFilter: ((String) -> Bool)? = nil
    ) -> [String: DayTimeUsage] {
        var keys = Set<String>()
        if let scanned {
            for (k, d) in scanned where AppDate.isValidDayKey(k) && (dayFilter?(k) ?? true) && (d.totalSeconds > 0 || !d.intervals.isEmpty) {
                keys.insert(k)
            }
        }
        if let archived {
            for (k, d) in archived where AppDate.isValidDayKey(k) && (dayFilter?(k) ?? true) && (d.totalSeconds > 0 || !d.intervals.isEmpty) {
                keys.insert(k)
            }
        }
        guard !keys.isEmpty else { return [:] }
        var out: [String: DayTimeUsage] = [:]
        out.reserveCapacity(keys.count)
        for key in keys {
            if let chosen = selectAuthoritativeLocalDayTime(scanned: scanned?[key], archived: archived?[key]) {
                out[key] = chosen
            }
        }
        return out
    }

    /// Flat interval-union combiner across sources and remote devices that tracks exact per-day overlap merging
    /// (`overlappedDayKeys`) AND per-day legacy/partial estimation (`estimatedDayKeys`, including single-record days
    /// where `intervals.isEmpty && totalSeconds > 0` or `unionSeconds < retainedSeconds`).
    public static func combineAttributedTimeDays(
        _ contributions: [[String: DayTimeUsage]],
        dayFilter: ((String) -> Bool)? = nil
    ) -> AttributedTimeDaysResult {
        guard !contributions.isEmpty else {
            return AttributedTimeDaysResult(days: [:], overlappedDayKeys: [], estimatedDayKeys: [])
        }
        var allKeys = Set<String>()
        for map in contributions {
            for (k, d) in map
            where AppDate.isValidDayKey(k) && (dayFilter?(k) ?? true) && (d.totalSeconds > 0 || !d.intervals.isEmpty) {
                allKeys.insert(k)
            }
        }
        guard !allKeys.isEmpty else {
            return AttributedTimeDaysResult(days: [:], overlappedDayKeys: [], estimatedDayKeys: [])
        }

        var out: [String: DayTimeUsage] = [:]
        out.reserveCapacity(allKeys.count)
        var overlappedDayKeys = Set<String>()
        var estimatedDayKeys = Set<String>()

        for key in allKeys {
            var group: [DayTimeUsage] = []
            for map in contributions {
                if let d = map[key], d.totalSeconds > 0 || !d.intervals.isEmpty || !d.utcIntervals.isEmpty {
                    group.append(d)
                }
            }
            guard !group.isEmpty else { continue }
            if group.count == 1 {
                let d = group[0]
                let retained = min(86_400, max(0, d.totalSeconds))
                let utcUnion = d.utcIntervals.isEmpty ? (intervals: [UTCEpochInterval](), totalSeconds: 0) : unionUTCEpochIntervals(d.utcIntervals)
                if d.intervals.isEmpty && utcUnion.intervals.isEmpty {
                    if retained > 0 { estimatedDayKeys.insert(key) }
                    out[key] = DayTimeUsage(intervals: [], totalSeconds: retained)
                } else {
                    let wallUnion = unionDayIntervals(d.intervals)
                    let exactUnionSecs = max(wallUnion.totalSeconds, utcUnion.totalSeconds)
                    let total = min(86_400, max(retained, exactUnionSecs))
                    if total > exactUnionSecs {
                        estimatedDayKeys.insert(key)
                    }
                    out[key] = DayTimeUsage(intervals: wallUnion.intervals, totalSeconds: total, utcIntervals: utcUnion.intervals)
                }
                continue
            }

            var allIvs: [ActiveInterval] = []
            var allUTCIvs: [UTCEpochInterval] = []
            var ivLessSecs = 0
            var maxSingle = 0
            var sumIndividualWallSecs = 0
            var sumIndividualUTCSecs = 0
            var allIntervalItemsHaveUTC = true
            var sawAnyIntervalItem = false
            var dayIncomplete = false

            for d in group {
                let s = min(86_400, max(0, d.totalSeconds))
                if s > maxSingle { maxSingle = s }
                let hasWall = !d.intervals.isEmpty
                let hasUTC = !d.utcIntervals.isEmpty
                if hasWall || hasUTC {
                    sawAnyIntervalItem = true
                    let singleWall = hasWall ? unionDayIntervals(d.intervals) : DayTimeUsage(intervals: [], totalSeconds: 0)
                    let singleUTC: (intervals: [UTCEpochInterval], totalSeconds: Int) = hasUTC ? unionUTCEpochIntervals(d.utcIntervals) : ([], 0)
                    if hasWall {
                        allIvs.append(contentsOf: singleWall.intervals)
                        sumIndividualWallSecs &+= singleWall.totalSeconds
                    }
                    if hasUTC && singleUTC.totalSeconds >= singleWall.totalSeconds {
                        allUTCIvs.append(contentsOf: singleUTC.intervals)
                        sumIndividualUTCSecs &+= singleUTC.totalSeconds
                    } else {
                        allIntervalItemsHaveUTC = false
                    }
                    let itemExact = max(singleWall.totalSeconds, singleUTC.totalSeconds)
                    if s > itemExact {
                        dayIncomplete = true
                    }
                } else if s > 0 {
                    ivLessSecs &+= s
                    dayIncomplete = true
                }
            }

            if sawAnyIntervalItem && allIntervalItemsHaveUTC && !allUTCIvs.isEmpty {
                // P0-01: Exact absolute UTC epoch union across all devices/sources (preserves disjoint DST fall-back repeated hours)!
                let utcUnion = unionUTCEpochIntervals(allUTCIvs)
                let wallUnion = unionDayIntervals(allIvs)
                if sumIndividualUTCSecs > utcUnion.totalSeconds {
                    overlappedDayKeys.insert(key)
                }
                let total = min(86_400, max(utcUnion.totalSeconds &+ ivLessSecs, maxSingle))
                if dayIncomplete || total > utcUnion.totalSeconds {
                    estimatedDayKeys.insert(key)
                }
                out[key] = DayTimeUsage(intervals: wallUnion.intervals, totalSeconds: total, utcIntervals: utcUnion.intervals)
            } else if !allIvs.isEmpty {
                let union = unionDayIntervals(allIvs)
                if sumIndividualWallSecs > union.totalSeconds {
                    overlappedDayKeys.insert(key)
                }
                let total = min(86_400, max(union.totalSeconds &+ ivLessSecs, maxSingle))
                if dayIncomplete || total > union.totalSeconds {
                    estimatedDayKeys.insert(key)
                }
                out[key] = DayTimeUsage(intervals: union.intervals, totalSeconds: total)
            } else {
                let total = min(86_400, max(ivLessSecs, maxSingle))
                if total > 0 || dayIncomplete {
                    estimatedDayKeys.insert(key)
                }
                out[key] = DayTimeUsage(intervals: [], totalSeconds: total)
            }
        }

        return AttributedTimeDaysResult(
            days: out,
            overlappedDayKeys: overlappedDayKeys,
            estimatedDayKeys: estimatedDayKeys
        )
    }

    public static func combineAttributedTimeData(
        _ items: [TimeData],
        gapMinutes: Int = 10
    ) -> (time: TimeData?, hasMergedOverlaps: Bool, hasEstimatedDuration: Bool) {
        guard !items.isEmpty else { return (nil, false, false) }
        let res = combineAttributedTimeDays(items.map(\.days))
        return (TimeData(gapMinutes: gapMinutes, days: res.days), res.hasMergedOverlaps, res.hasEstimatedDuration)
    }

    // MARK: - Sanitized Snippet Helpers

    private static func isCodexBoilerplateText(_ text: String) -> Bool {
        let trimmed = CoreKit.trim(text)
        guard !trimmed.isEmpty else { return true }
        let prefixes = [
            "<environment_context>", "<command-name>", "<local-command-stdout>",
            "<task-notification>", "<recommended_plugins>", "<image ", "</image>",
            "<external_codex_apps", "<AGENTS", "<INSTRUCTIONS", "<send_user_message",
            "# AGENTS.md", "<system",
        ]
        for p in prefixes where trimmed.hasPrefix(p) { return true }
        return false
    }

    private static func cleanTitleSnippet(_ raw: String, homeDir: String? = nil, maxLen: Int = 64) -> String {
        var cleaned = raw
        for tag in ["<USER_REQUEST>", "</USER_REQUEST>", "<user_request>", "</user_request>"] {
            while let r = cleaned.range(of: tag) { cleaned.removeSubrange(r) }
        }
        let sanitized = ReplayLogic.sanitizeSessionTitle(cleaned, homeDir: homeDir)
        guard sanitized.count > maxLen, maxLen >= 1 else { return sanitized }
        return maxLen == 1 ? "…" : String(sanitized.prefix(maxLen - 1)) + "…"
    }

    // MARK: - Codex JSONL High-Speed Zero-Copy Byte Parser

    private static func parseCodexUsageObject(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) -> (ok: Bool, usage: CodexUsageCounts?) {
        ExtJSONScanner.skipWS(buf, &i, end)
        guard i < end else { return (false, nil) }
        if buf[i] == 0x6E { // null
            guard i &+ 4 <= end, buf[i &+ 1] == 0x75, buf[i &+ 2] == 0x6C, buf[i &+ 3] == 0x6C else { return (false, nil) }
            i &+= 4
            return (true, nil)
        }
        guard buf[i] == 0x7B else {
            return (ExtJSONScanner.skipValue(buf, &i, end, depth: 3), nil)
        }
        i &+= 1
        ExtJSONScanner.skipWS(buf, &i, end)
        if i < end && buf[i] == 0x7D { i &+= 1; return (true, nil) }

        var inp = 0, cached = 0, cw = 0, out = 0, reason = 0, tot = 0
        var hasAnyField = false
        var hasTotalField = false
        var invalidField = false

        while i < end {
            ExtJSONScanner.skipWS(buf, &i, end)
            guard let k = ExtJSONScanner.scanString(buf, &i, end) else { return (false, nil) }
            ExtJSONScanner.skipWS(buf, &i, end)
            guard i < end, buf[i] == 0x3A else { return (false, nil) }
            i &+= 1
            ExtJSONScanner.skipWS(buf, &i, end)
            guard i < end else { return (false, nil) }

            let field: UInt8
            if !k.escaped {
                switch k.end &- k.start {
                case 12 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "input_tokens"): field = 1
                case 12 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "total_tokens"): field = 6
                case 13 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "output_tokens"): field = 4
                case 19 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "cached_input_tokens"): field = 2
                case 23 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "reasoning_output_tokens"): field = 5
                case 24 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "cache_write_input_tokens"): field = 3
                default: field = 0
                }
            } else if let ks = ExtJSONScanner.decodeString(buf, k) {
                switch ks {
                case "input_tokens": field = 1
                case "cached_input_tokens": field = 2
                case "cache_write_input_tokens": field = 3
                case "output_tokens": field = 4
                case "reasoning_output_tokens": field = 5
                case "total_tokens": field = 6
                default: field = 0
                }
            } else {
                return (false, nil)
            }

            if field != 0 {
                hasAnyField = true
                let r = ExtJSONScanner.parseStrictNonNegInt(buf, &i, end)
                guard r.ok else { return (false, nil) }
                if let v = r.value {
                    switch field {
                    case 1: inp = v
                    case 2: cached = v
                    case 3: cw = v
                    case 4: out = v
                    case 5: reason = v
                    default: tot = v; hasTotalField = true
                    }
                } else {
                    invalidField = true
                }
            } else {
                guard ExtJSONScanner.skipValue(buf, &i, end, depth: 4) else { return (false, nil) }
            }

            ExtJSONScanner.skipWS(buf, &i, end)
            guard i < end else { return (false, nil) }
            if buf[i] == 0x2C { i &+= 1; continue }
            if buf[i] == 0x7D { i &+= 1; break }
            return (false, nil)
        }

        guard hasAnyField, !invalidField else { return (true, nil) }
        if !hasTotalField { tot = inp &+ out }
        guard cached <= inp, reason <= out else { return (true, nil) }
        return (true, CodexUsageCounts(
            inputTokens: inp,
            cachedInputTokens: cached,
            cacheWriteInputTokens: cw,
            outputTokens: out,
            reasoningOutputTokens: reason,
            totalTokens: tot
        ))
    }

    private struct CodexPayloadParsed {
        var sessionId: String?
        var rootSessionId: String?
        var parentSessionId: String?
        var isSubagent = false
        var cwd: String?
        var model: String?
        var turnHash: UInt64 = 0
        var respHashLo: UInt64 = 0
        var respHashHi: UInt64 = 0
        var threadHash: UInt64 = 0
        var payloadType: String?
        var usage: CodexUsageCounts?
        var totalUsage: CodexUsageCounts?
        var hadRawUsage = false
        var hadRawTotal = false
        var hasInfoDict = false
        var userSnippet: String?
    }

    private static func extractFirstTextFromContentArray(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) -> (ok: Bool, text: String?) {
        guard i < end, buf[i] == 0x5B else { return (ExtJSONScanner.skipValue(buf, &i, end, depth: 4), nil) }
        i &+= 1
        ExtJSONScanner.skipWS(buf, &i, end)
        if i < end && buf[i] == 0x5D { i &+= 1; return (true, nil) }
        var found: String? = nil
        while i < end {
            ExtJSONScanner.skipWS(buf, &i, end)
            if found == nil && i < end && buf[i] == 0x7B {
                i &+= 1
                ExtJSONScanner.skipWS(buf, &i, end)
                var partText: String? = nil
                var partType: String? = nil
                if i < end && buf[i] == 0x7D {
                    i &+= 1
                } else {
                    while i < end {
                        ExtJSONScanner.skipWS(buf, &i, end)
                        guard let k = ExtJSONScanner.scanString(buf, &i, end) else { return (false, nil) }
                        ExtJSONScanner.skipWS(buf, &i, end)
                        guard i < end, buf[i] == 0x3A else { return (false, nil) }
                        i &+= 1
                        ExtJSONScanner.skipWS(buf, &i, end)
                        if !k.escaped && k.end &- k.start == 4 && ExtJSONScanner.eqASCII(buf, k.start, k.end, "text") && i < end && buf[i] == 0x22 {
                            guard let sr = ExtJSONScanner.scanString(buf, &i, end) else { return (false, nil) }
                            partText = ExtJSONScanner.decodeString(buf, sr)
                        } else if !k.escaped && k.end &- k.start == 4 && ExtJSONScanner.eqASCII(buf, k.start, k.end, "type") && i < end && buf[i] == 0x22 {
                            guard let sr = ExtJSONScanner.scanString(buf, &i, end) else { return (false, nil) }
                            partType = ExtJSONScanner.decodeString(buf, sr)
                        } else {
                            guard ExtJSONScanner.skipValue(buf, &i, end, depth: 5) else { return (false, nil) }
                        }
                        ExtJSONScanner.skipWS(buf, &i, end)
                        guard i < end else { return (false, nil) }
                        if buf[i] == 0x2C { i &+= 1; continue }
                        if buf[i] == 0x7D { i &+= 1; break }
                        return (false, nil)
                    }
                }
                if let pt = partText, !pt.isEmpty,
                   (partType == nil || partType == "text" || partType == "input_text"),
                   !isCodexBoilerplateText(pt) {
                    found = pt
                }
            } else {
                guard ExtJSONScanner.skipValue(buf, &i, end, depth: 4) else { return (false, nil) }
            }
            ExtJSONScanner.skipWS(buf, &i, end)
            guard i < end else { return (false, nil) }
            if buf[i] == 0x2C { i &+= 1; continue }
            if buf[i] == 0x5D { i &+= 1; return (true, found) }
            return (false, nil)
        }
        return (false, nil)
    }

    private static func parseCodexPayload(
        _ buf: UnsafeBufferPointer<UInt8>,
        _ i: inout Int,
        _ end: Int,
        wantUserSnippet: Bool
    ) -> CodexPayloadParsed? {
        ExtJSONScanner.skipWS(buf, &i, end)
        guard i < end, buf[i] == 0x7B else { return nil }
        i &+= 1
        ExtJSONScanner.skipWS(buf, &i, end)
        var p = CodexPayloadParsed()
        if i < end && buf[i] == 0x7D { i &+= 1; return p }

        var rawId: String? = nil
        var rawSessionId: String? = nil
        var roleStr: String? = nil
        var contentSnippet: String? = nil

        while i < end {
            ExtJSONScanner.skipWS(buf, &i, end)
            guard let k = ExtJSONScanner.scanString(buf, &i, end) else { return nil }
            ExtJSONScanner.skipWS(buf, &i, end)
            guard i < end, buf[i] == 0x3A else { return nil }
            i &+= 1
            ExtJSONScanner.skipWS(buf, &i, end)
            guard i < end else { return nil }

            let fk: UInt8
            if !k.escaped {
                switch k.end &- k.start {
                case 6 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "source"): fk = 16
                case 15 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "root_session_id"): fk = 17
                case 17 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "parent_session_id"): fk = 18
                case 16 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "parent_thread_id"): fk = 18
                case 2 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "id"): fk = 1
                case 3 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "cwd"): fk = 3
                case 4 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "type"): fk = 8
                case 4 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "info"): fk = 9
                case 4 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "item"): fk = 14
                case 4 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "role"): fk = 15
                case 5 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "model"): fk = 4
                case 5 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "usage"): fk = 10
                case 7 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "turn_id"): fk = 5
                case 7 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "message"): fk = 12
                case 7 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "content"): fk = 13
                case 9 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "thread_id"): fk = 7
                case 10 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "session_id"): fk = 2
                case 11 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "response_id"): fk = 6
                case 18 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "thread_token_usage"): fk = 11
                default: fk = 0
                }
            } else if let ks = ExtJSONScanner.decodeString(buf, k) {
                switch ks {
                case "id": fk = 1
                case "session_id": fk = 2
                case "cwd": fk = 3
                case "model": fk = 4
                case "turn_id": fk = 5
                case "response_id": fk = 6
                case "thread_id": fk = 7
                case "type": fk = 8
                case "info": fk = 9
                case "usage": fk = 10
                case "thread_token_usage": fk = 11
                case "message": fk = 12
                case "content": fk = 13
                case "item": fk = 14
                case "role": fk = 15
                case "source": fk = 16
                case "root_session_id": fk = 17
                case "parent_session_id", "parent_thread_id": fk = 18
                default: fk = 0
                }
            } else {
                return nil
            }

            @inline(__always) func readOptStr() -> (ok: Bool, val: String?) {
                if buf[i] == 0x22 {
                    guard let sr = ExtJSONScanner.scanString(buf, &i, end) else { return (false, nil) }
                    return (true, ExtJSONScanner.decodeString(buf, sr))
                }
                return (ExtJSONScanner.skipValue(buf, &i, end, depth: 2), nil)
            }

            @inline(__always) func readOptHash64() -> (ok: Bool, val: UInt64) {
                if buf[i] == 0x22 {
                    guard let sr = ExtJSONScanner.scanString(buf, &i, end) else { return (false, 0) }
                    if !sr.escaped, let base = buf.baseAddress {
                        return (true, nonZeroHash64Bytes(base.advanced(by: sr.start), count: sr.end &- sr.start))
                    }
                    return (true, nonZeroHash64(ExtJSONScanner.decodeString(buf, sr)))
                }
                return (ExtJSONScanner.skipValue(buf, &i, end, depth: 2), 0)
            }

            @inline(__always) func readOptHash128() -> (ok: Bool, lo: UInt64, hi: UInt64) {
                if buf[i] == 0x22 {
                    guard let sr = ExtJSONScanner.scanString(buf, &i, end) else { return (false, 0, 0) }
                    if !sr.escaped, let base = buf.baseAddress {
                        let h = nonZeroHash128Bytes(base.advanced(by: sr.start), count: sr.end &- sr.start)
                        return (true, h.lo, h.hi)
                    }
                    let h = nonZeroHash128(ExtJSONScanner.decodeString(buf, sr))
                    return (true, h.lo, h.hi)
                }
                return (ExtJSONScanner.skipValue(buf, &i, end, depth: 2), 0, 0)
            }

            switch fk {
            case 16:
                let start = i
                guard ExtJSONScanner.skipValue(buf, &i, end, depth: 2) else { return nil }
                if buf[start] == 0x7B, let source = CoreKit.jsonDict(Data(buf[start..<i])),
                   let agent = source["subagent"], !(agent is NSNull), (agent as? Bool) != false {
                    p.isSubagent = true
                    let details = agent as? [String: Any]
                    let spawn = details?["thread_spawn"] as? [String: Any] ?? details
                    p.parentSessionId = p.parentSessionId ?? CoreKit.nonEmptyStr(spawn, "parent_thread_id", "parent_session_id")
                    p.rootSessionId = p.rootSessionId ?? CoreKit.nonEmptyStr(spawn, "root_thread_id", "root_session_id")
                }
            case 17, 18:
                let r = readOptStr(); guard r.ok else { return nil }
                if let id = CoreKit.nonEmpty(r.val) {
                    if fk == 17 { p.rootSessionId = id } else { p.parentSessionId = id }
                }
            case 1:
                let r = readOptStr(); guard r.ok else { return nil }
                if let s = r.val, !s.isEmpty { rawId = s }
            case 2:
                let r = readOptStr(); guard r.ok else { return nil }
                if let s = r.val, !s.isEmpty { rawSessionId = s }
            case 3:
                let r = readOptStr(); guard r.ok else { return nil }
                if let s = r.val, !s.isEmpty { p.cwd = s }
            case 4:
                let r = readOptStr(); guard r.ok else { return nil }
                if let s = r.val, !s.isEmpty { p.model = s }
            case 5:
                let r = readOptHash64(); guard r.ok else { return nil }
                if r.val != 0 { p.turnHash = r.val }
            case 6:
                let r = readOptHash128(); guard r.ok else { return nil }
                if r.lo != 0 || r.hi != 0 { p.respHashLo = r.lo; p.respHashHi = r.hi }
            case 7:
                let r = readOptHash64(); guard r.ok else { return nil }
                if r.val != 0 { p.threadHash = r.val }
            case 8:
                let r = readOptStr(); guard r.ok else { return nil }
                p.payloadType = r.val
            case 9: // info (for event_msg token_count)
                if buf[i] == 0x7B {
                    p.hasInfoDict = true
                    i &+= 1
                    ExtJSONScanner.skipWS(buf, &i, end)
                    if i < end && buf[i] == 0x7D {
                        i &+= 1
                    } else {
                        while i < end {
                            ExtJSONScanner.skipWS(buf, &i, end)
                            guard let ik = ExtJSONScanner.scanString(buf, &i, end) else { return nil }
                            ExtJSONScanner.skipWS(buf, &i, end)
                            guard i < end, buf[i] == 0x3A else { return nil }
                            i &+= 1
                            ExtJSONScanner.skipWS(buf, &i, end)
                            guard i < end else { return nil }
                            if !ik.escaped && ik.end &- ik.start == 16 && ExtJSONScanner.eqASCII(buf, ik.start, ik.end, "last_token_usage") {
                                if buf[i] != 0x6E { p.hadRawUsage = true }
                                let u = parseCodexUsageObject(buf, &i, end)
                                guard u.ok else { return nil }
                                p.usage = u.usage
                            } else if !ik.escaped && ik.end &- ik.start == 17 && ExtJSONScanner.eqASCII(buf, ik.start, ik.end, "total_token_usage") {
                                if buf[i] != 0x6E { p.hadRawTotal = true }
                                let u = parseCodexUsageObject(buf, &i, end)
                                guard u.ok else { return nil }
                                p.totalUsage = u.usage
                            } else {
                                guard ExtJSONScanner.skipValue(buf, &i, end, depth: 3) else { return nil }
                            }
                            ExtJSONScanner.skipWS(buf, &i, end)
                            guard i < end else { return nil }
                            if buf[i] == 0x2C { i &+= 1; continue }
                            if buf[i] == 0x7D { i &+= 1; break }
                            return nil
                        }
                    }
                } else {
                    guard ExtJSONScanner.skipValue(buf, &i, end, depth: 2) else { return nil }
                }
            case 10: // usage
                if buf[i] != 0x6E { p.hadRawUsage = true }
                let u = parseCodexUsageObject(buf, &i, end)
                guard u.ok else { return nil }
                p.usage = u.usage
            case 11: // thread_token_usage
                if buf[i] != 0x6E { p.hadRawTotal = true }
                let u = parseCodexUsageObject(buf, &i, end)
                guard u.ok else { return nil }
                p.totalUsage = u.usage
            case 12: // message (for event_msg user_message)
                if wantUserSnippet && buf[i] == 0x22 {
                    guard let sr = ExtJSONScanner.scanString(buf, &i, end) else { return nil }
                    if let s = ExtJSONScanner.decodeString(buf, sr), !isCodexBoilerplateText(s) {
                        p.userSnippet = s
                    }
                } else {
                    guard ExtJSONScanner.skipValue(buf, &i, end, depth: 2) else { return nil }
                }
            case 13: // content (for response_item message role=user)
                if wantUserSnippet && buf[i] == 0x5B {
                    let r = extractFirstTextFromContentArray(buf, &i, end)
                    guard r.ok else { return nil }
                    contentSnippet = r.text
                } else if wantUserSnippet && buf[i] == 0x22 {
                    guard let sr = ExtJSONScanner.scanString(buf, &i, end) else { return nil }
                    if let s = ExtJSONScanner.decodeString(buf, sr), !isCodexBoilerplateText(s) {
                        contentSnippet = s
                    }
                } else {
                    guard ExtJSONScanner.skipValue(buf, &i, end, depth: 2) else { return nil }
                }
            case 14: // item (for event_msg item_completed UserMessage)
                if wantUserSnippet && buf[i] == 0x7B {
                    i &+= 1
                    ExtJSONScanner.skipWS(buf, &i, end)
                    var itemType: String? = nil
                    var itemText: String? = nil
                    if i < end && buf[i] == 0x7D {
                        i &+= 1
                    } else {
                        while i < end {
                            ExtJSONScanner.skipWS(buf, &i, end)
                            guard let ik = ExtJSONScanner.scanString(buf, &i, end) else { return nil }
                            ExtJSONScanner.skipWS(buf, &i, end)
                            guard i < end, buf[i] == 0x3A else { return nil }
                            i &+= 1
                            ExtJSONScanner.skipWS(buf, &i, end)
                            if !ik.escaped && ik.end &- ik.start == 4 && ExtJSONScanner.eqASCII(buf, ik.start, ik.end, "type") && i < end && buf[i] == 0x22 {
                                guard let sr = ExtJSONScanner.scanString(buf, &i, end) else { return nil }
                                itemType = ExtJSONScanner.decodeString(buf, sr)
                            } else if !ik.escaped && ik.end &- ik.start == 7 && ExtJSONScanner.eqASCII(buf, ik.start, ik.end, "content") && i < end && buf[i] == 0x5B {
                                let r = extractFirstTextFromContentArray(buf, &i, end)
                                guard r.ok else { return nil }
                                itemText = r.text
                            } else {
                                guard ExtJSONScanner.skipValue(buf, &i, end, depth: 3) else { return nil }
                            }
                            ExtJSONScanner.skipWS(buf, &i, end)
                            guard i < end else { return nil }
                            if buf[i] == 0x2C { i &+= 1; continue }
                            if buf[i] == 0x7D { i &+= 1; break }
                            return nil
                        }
                    }
                    if itemType == "UserMessage", let t = itemText {
                        p.userSnippet = t
                    }
                } else {
                    guard ExtJSONScanner.skipValue(buf, &i, end, depth: 2) else { return nil }
                }
            case 15: // role
                let r = readOptStr(); guard r.ok else { return nil }
                roleStr = r.val
            default:
                guard ExtJSONScanner.skipValue(buf, &i, end, depth: 2) else { return nil }
            }

            ExtJSONScanner.skipWS(buf, &i, end)
            guard i < end else { return nil }
            if buf[i] == 0x2C { i &+= 1; continue }
            if buf[i] == 0x7D { i &+= 1; break }
            return nil
        }

        // session_id can be the root of a spawned rollout. Only id identifies the file.
        p.sessionId = CoreKit.nonEmpty(rawId)
        p.rootSessionId = p.rootSessionId ?? CoreKit.nonEmpty(rawSessionId)
        if p.userSnippet == nil, roleStr == "user", let cs = contentSnippet {
            p.userSnippet = cs
        }
        return p
    }

    private struct CodexFullLineParsed {
        var ts: (epochSec: Int, microsec: Int, tzOffsetSec: Int)?
        var typeKind: UInt8 = 0 // 1=session_meta, 2=turn_context, 3=token_usage_record, 4=event_msg, 5=response_item
        var payload: CodexPayloadParsed?
    }

    private static func scanCodexFullLine(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        wantUserSnippet: Bool
    ) -> CodexFullLineParsed? {
        var i = start
        guard i < end, buf[i] == 0x7B else { return nil }
        i &+= 1
        ExtJSONScanner.skipWS(buf, &i, end)
        var res = CodexFullLineParsed()
        if i < end && buf[i] == 0x7D {
            i &+= 1; ExtJSONScanner.skipWS(buf, &i, end)
            return i == end ? res : nil
        }

        var payloadStart = -1
        var payloadEnd = -1

        while i < end {
            ExtJSONScanner.skipWS(buf, &i, end)
            guard let k = ExtJSONScanner.scanString(buf, &i, end) else { return nil }
            ExtJSONScanner.skipWS(buf, &i, end)
            guard i < end, buf[i] == 0x3A else { return nil }
            i &+= 1
            ExtJSONScanner.skipWS(buf, &i, end)
            guard i < end else { return nil }

            let field: UInt8
            if !k.escaped {
                switch k.end &- k.start {
                case 4 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "type"): field = 2
                case 7 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "payload"): field = 3
                case 9 where ExtJSONScanner.eqASCII(buf, k.start, k.end, "timestamp"): field = 1
                default: field = 0
                }
            } else if let ks = ExtJSONScanner.decodeString(buf, k) {
                switch ks {
                case "timestamp": field = 1
                case "type": field = 2
                case "payload": field = 3
                default: field = 0
                }
            } else {
                return nil
            }

            switch field {
            case 1:
                if buf[i] == 0x22 {
                    guard let sr = ExtJSONScanner.scanString(buf, &i, end) else { return nil }
                    if !sr.escaped {
                        res.ts = ExtJSONScanner.parseISO8601Bytes(buf, start: sr.start, end: sr.end)
                    } else if let dec = ExtJSONScanner.decodeString(buf, sr) {
                        res.ts = AppDate.withReadOnlyUTF8(dec) { ExtJSONScanner.parseISO8601Bytes($0, start: 0, end: $0.count) }
                    }
                } else {
                    guard ExtJSONScanner.skipValue(buf, &i, end, depth: 1) else { return nil }
                }
            case 2:
                if buf[i] == 0x22 {
                    guard let sr = ExtJSONScanner.scanString(buf, &i, end) else { return nil }
                    if !sr.escaped {
                        let ln = sr.end &- sr.start
                        if ln == 12 && ExtJSONScanner.eqASCII(buf, sr.start, sr.end, "session_meta") { res.typeKind = 1 }
                        else if ln == 12 && ExtJSONScanner.eqASCII(buf, sr.start, sr.end, "turn_context") { res.typeKind = 2 }
                        else if ln == 18 && ExtJSONScanner.eqASCII(buf, sr.start, sr.end, "token_usage_record") { res.typeKind = 3 }
                        else if ln == 9 && ExtJSONScanner.eqASCII(buf, sr.start, sr.end, "event_msg") { res.typeKind = 4 }
                        else if ln == 13 && ExtJSONScanner.eqASCII(buf, sr.start, sr.end, "response_item") { res.typeKind = 5 }
                    } else if let s = ExtJSONScanner.decodeString(buf, sr) {
                        switch s {
                        case "session_meta": res.typeKind = 1
                        case "turn_context": res.typeKind = 2
                        case "token_usage_record": res.typeKind = 3
                        case "event_msg": res.typeKind = 4
                        case "response_item": res.typeKind = 5
                        default: break
                        }
                    }
                } else {
                    guard ExtJSONScanner.skipValue(buf, &i, end, depth: 1) else { return nil }
                }
            case 3:
                if res.typeKind == 1 || res.typeKind == 2 || res.typeKind == 3 || res.typeKind == 4
                    || (res.typeKind == 5 && wantUserSnippet) {
                    if buf[i] == 0x7B {
                        guard let pl = parseCodexPayload(buf, &i, end, wantUserSnippet: wantUserSnippet) else { return nil }
                        res.payload = pl
                    } else {
                        guard ExtJSONScanner.skipValue(buf, &i, end, depth: 1) else { return nil }
                    }
                } else {
                    let ps = i
                    guard ExtJSONScanner.skipValue(buf, &i, end, depth: 1) else { return nil }
                    if buf[ps] == 0x7B {
                        payloadStart = ps
                        payloadEnd = i
                    }
                }
            default:
                guard ExtJSONScanner.skipValue(buf, &i, end, depth: 1) else { return nil }
            }

            ExtJSONScanner.skipWS(buf, &i, end)
            guard i < end else { return nil }
            if buf[i] == 0x2C { i &+= 1; continue }
            if buf[i] == 0x7D { i &+= 1; break }
            return nil
        }

        ExtJSONScanner.skipWS(buf, &i, end)
        guard i == end else { return nil }

        // Deferred payload parse if `payload` appeared before `type` in the JSON object.
        if res.payload == nil && payloadStart >= 0,
           (res.typeKind == 1 || res.typeKind == 2 || res.typeKind == 3 || res.typeKind == 4 || (res.typeKind == 5 && wantUserSnippet)) {
            var pi = payloadStart
            res.payload = parseCodexPayload(buf, &pi, payloadEnd, wantUserSnippet: wantUserSnippet)
        }
        return res
    }

    /// Fast O(1) header extractor for compact Codex rollout JSONL lines starting with `{"timestamp":"...`
    /// Returns `(ts, typeKind, payloadOffset)` where `typeKind == 99` means known skippable line (skip immediately!).
    @inline(__always)
    private static func matchCodexFastHead(
        _ buf: UnsafeBufferPointer<UInt8>,
        start s: Int,
        end e: Int,
        wantUserSnippet: Bool
    ) -> (ts: (epochSec: Int, microsec: Int, tzOffsetSec: Int), typeKind: UInt8, payloadStart: Int)? {
        // Expect `{"timestamp":"` (14 bytes) at byte 0
        guard e &- s >= 36,
              buf[s] == 0x7B,
              buf[s &+ 1] == 0x22, buf[s &+ 2] == 0x74, buf[s &+ 3] == 0x69, buf[s &+ 4] == 0x6D,
              buf[s &+ 5] == 0x65, buf[s &+ 6] == 0x73, buf[s &+ 7] == 0x74, buf[s &+ 8] == 0x61,
              buf[s &+ 9] == 0x6D, buf[s &+ 10] == 0x70, buf[s &+ 11] == 0x22, buf[s &+ 12] == 0x3A,
              buf[s &+ 13] == 0x22 else { return nil }

        let tsStart = s &+ 14
        let tsLim = min(e, tsStart &+ 48)
        var i = tsStart
        while i < tsLim && buf[i] != 0x22 { i &+= 1 }
        guard i < tsLim, let ts = ExtJSONScanner.parseISO8601Bytes(buf, start: tsStart, end: i) else { return nil }
        i &+= 1 // past closing '"'
        guard i < e, buf[i] == 0x2C else { return nil } // ','
        i &+= 1

        // Optional `"ordinal":<digits>,`
        if i &+ 11 < e,
           buf[i] == 0x22, buf[i &+ 1] == 0x6F, buf[i &+ 2] == 0x72, buf[i &+ 3] == 0x64,
           buf[i &+ 4] == 0x69, buf[i &+ 5] == 0x6E, buf[i &+ 6] == 0x61, buf[i &+ 7] == 0x6C,
           buf[i &+ 8] == 0x22, buf[i &+ 9] == 0x3A {
            i &+= 10
            while i < e && buf[i] >= 48 && buf[i] <= 57 { i &+= 1 }
            guard i < e, buf[i] == 0x2C else { return nil }
            i &+= 1
        }

        // Expect `"type":"`
        guard i &+ 10 < e,
              buf[i] == 0x22, buf[i &+ 1] == 0x74, buf[i &+ 2] == 0x79, buf[i &+ 3] == 0x70,
              buf[i &+ 4] == 0x65, buf[i &+ 5] == 0x22, buf[i &+ 6] == 0x3A, buf[i &+ 7] == 0x22 else { return nil }
        i &+= 8
        let tStart = i
        let tLim = min(e, tStart &+ 48)
        while i < tLim && buf[i] != 0x22 { i &+= 1 }
        guard i < tLim else { return nil }
        let tEnd = i
        let tLen = tEnd &- tStart
        i &+= 1 // past '"'

        var typeKind: UInt8 = 99
        if tLen == 13 && buf[tStart] == 0x72 && ExtJSONScanner.eqASCII(buf, tStart, tEnd, "response_item") {
            if !wantUserSnippet { return (ts, 99, -1) }
            let peekEnd = min(e, i &+ 220)
            if ExtJSONScanner.findASCII(buf, from: i, to: peekEnd, needle: "\"role\":\"user\"") == nil {
                return (ts, 99, -1)
            }
            typeKind = 5
        } else if tLen == 9 && buf[tStart] == 0x65 && ExtJSONScanner.eqASCII(buf, tStart, tEnd, "event_msg") {
            let peekEnd = min(e, i &+ 260)
            if ExtJSONScanner.findASCII(buf, from: i, to: peekEnd, needle: "\"token_count\"") != nil {
                typeKind = 4
            } else if wantUserSnippet && (
                ExtJSONScanner.findASCII(buf, from: i, to: peekEnd, needle: "\"user_message\"") != nil
                    || ExtJSONScanner.findASCII(buf, from: i, to: min(e, i &+ 360), needle: "\"UserMessage\"") != nil
            ) {
                typeKind = 4
            } else {
                return (ts, 99, -1)
            }
        } else if tLen == 18 && buf[tStart] == 0x74 && ExtJSONScanner.eqASCII(buf, tStart, tEnd, "token_usage_record") {
            typeKind = 3
        } else if tLen == 12 && buf[tStart] == 0x74 && ExtJSONScanner.eqASCII(buf, tStart, tEnd, "turn_context") {
            typeKind = 2
        } else if tLen == 12 && buf[tStart] == 0x73 && ExtJSONScanner.eqASCII(buf, tStart, tEnd, "session_meta") {
            typeKind = 1
        } else {
            return (ts, 99, -1)
        }

        // Expect `,"payload":{` immediately following `"type":"..."`
        if i &+ 12 <= e,
           buf[i] == 0x2C,
           ExtJSONScanner.eqASCII(buf, i &+ 1, i &+ 11, "\"payload\":"),
           buf[i &+ 11] == 0x7B {
            return (ts, typeKind, i &+ 11)
        }
        return (ts, typeKind, -1)
    }

    public static func parseCodexBytes(
        _ buf: UnsafeBufferPointer<UInt8>,
        path: String,
        inode: UInt64 = 0,
        mtimeNs: Int64 = 0,
        size: Int64 = 0,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        homeDir: String? = nil
    ) -> ExternalParsedFileEntry {
        let fileStem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let totalLen = buf.count
        guard totalLen > 0, let base = buf.baseAddress else {
            return ExternalParsedFileEntry(
                source: .codex, path: path, inode: inode, mtimeNs: mtimeNs, size: size,
                sessionId: "missing-meta:\(fileStem)"
            )
        }

        var sessionId = ""
        var cwd = "unknown"
        var firstMsg = ""
        var firstTsEpoch: Int? = nil
        var lastTsEpoch: Int? = nil
        var timeEpochs: [Int] = []
        timeEpochs.reserveCapacity(min(totalLen / 512, 4096))
        var lastTimeEpoch = Int.min
        var modelEvents: [(epoch: Int, bucket: ExternalModelBucket)] = []
        var currentBucket: ExternalModelBucket? = nil
        var codexEvents: [CodexRawLedgerEvent] = []
        var rootId: String?, parentId: String?, fallbackId: String?
        var isSubagent = false

        @inline(__always) func recordEpoch(_ ep: Int) {
            if ep != lastTimeEpoch {
                timeEpochs.append(ep)
                lastTimeEpoch = ep
            }
            if let cur = firstTsEpoch {
                if ep < cur { firstTsEpoch = ep }
            } else {
                firstTsEpoch = ep
            }
            if let cur = lastTsEpoch {
                if ep > cur { lastTsEpoch = ep }
            } else {
                lastTsEpoch = ep
            }
        }

        var lineStart = 0
        while lineStart < totalLen {
            var lineEnd = totalLen
            if let nl = memchr(base.advanced(by: lineStart), 0x0A, totalLen &- lineStart) {
                lineEnd = UnsafePointer(nl.assumingMemoryBound(to: UInt8.self)) - base
            }
            var s = lineStart
            var e = lineEnd
            lineStart = lineEnd &+ 1
            if e > s && buf[e &- 1] == 0x0D { e &-= 1 }
            guard e > s else { continue }

            // Both header paths feed the same metadata lock and usage decoder.
            let parsed: CodexFullLineParsed
            if let fast = matchCodexFastHead(buf, start: s, end: e, wantUserSnippet: firstMsg.isEmpty),
               fast.typeKind == 99 || fast.payloadStart >= 0 {
                recordEpoch(fast.ts.epochSec)
                if fast.typeKind == 99 { continue }
                var pi = fast.payloadStart
                parsed = CodexFullLineParsed(ts: fast.ts, typeKind: fast.typeKind,
                    payload: parseCodexPayload(buf, &pi, e, wantUserSnippet: firstMsg.isEmpty))
            } else {
                while s < e && ExtJSONScanner.isJSONWS(buf[s]) { s &+= 1 }
                while e > s && ExtJSONScanner.isJSONWS(buf[e &- 1]) { e &-= 1 }
                guard e > s, buf[s] == 0x7B, buf[e &- 1] == 0x7D,
                      let full = scanCodexFullLine(buf, start: s, end: e, wantUserSnippet: firstMsg.isEmpty) else { continue }
                parsed = full
                if let ts = parsed.ts { recordEpoch(ts.epochSec) }
            }
            guard let pl = parsed.payload else { continue }
            if parsed.typeKind == 1 {
                guard sessionId.isEmpty else { continue }
                fallbackId = fallbackId ?? pl.rootSessionId
                guard let sid = pl.sessionId, AGYLocator.isSafeConversationId(sid) else { continue }
                sessionId = sid
                parentId = pl.parentSessionId.flatMap { $0 == sid ? nil : $0 }
                rootId = pl.rootSessionId.flatMap { $0 == sid ? nil : $0 } ?? parentId ?? sid
                if parentId == nil, rootId != sid { parentId = rootId }
                isSubagent = pl.isSubagent || parentId != nil
                cwd = pl.cwd ?? "unknown"
                continue
            }
            if firstMsg.isEmpty, (parsed.typeKind == 4 || parsed.typeKind == 5), let snip = pl.userSnippet {
                let cleaned = cleanTitleSnippet(snip, homeDir: homeDir, maxLen: 80)
                if !cleaned.isEmpty { firstMsg = cleaned }
            }
            guard let ts = parsed.ts else { continue }
            switch parsed.typeKind {
            case 2:
                if let m = pl.model, !m.isEmpty, !m.hasPrefix("<") {
                    let b = ExternalModelBucket.classify(m, source: .codex)
                    currentBucket = b
                    modelEvents.append((ts.epochSec, b))
                }
                let cwdOv = (pl.cwd == cwd) ? nil : pl.cwd
                codexEvents.append(CodexRawLedgerEvent(
                    epochSec: ts.epochSec, microsec: ts.microsec, kind: .turnContext,
                    model: pl.model, cwd: cwdOv, turnHash: pl.turnHash
                ))
            case 3:
                let bucket = pl.model.map { ExternalModelBucket.classify($0, source: .codex) } ?? currentBucket
                if let bucket { modelEvents.append((ts.epochSec, bucket)) }
                codexEvents.append(CodexRawLedgerEvent(
                    epochSec: ts.epochSec, microsec: ts.microsec, kind: .tokenUsageRecord, model: pl.model,
                    turnHash: pl.turnHash, respHashLo: pl.respHashLo, respHashHi: pl.respHashHi, threadHash: pl.threadHash,
                    usage: pl.usage, totalUsage: pl.totalUsage
                ))
            case 4:
                if pl.payloadType == "token_count", pl.hasInfoDict {
                    if let cb = currentBucket { modelEvents.append((ts.epochSec, cb)) }
                    codexEvents.append(CodexRawLedgerEvent(
                        epochSec: ts.epochSec, microsec: ts.microsec, kind: .legacyTokenCount, model: pl.model,
                        usage: pl.usage, totalUsage: pl.totalUsage,
                        hadInvalidUsage: pl.hadRawUsage && pl.usage == nil,
                        hadInvalidTotal: pl.hadRawTotal && pl.totalUsage == nil
                    ))
                }
            default:
                break
            }
        }

        if sessionId.isEmpty { sessionId = fallbackId ?? "missing-meta:\(fileStem)" }
        let timeIvs = buildFileTimeTriples(epochs: &timeEpochs, modelEvents: &modelEvents, gapMinutes: gapMinutes)
        return ExternalParsedFileEntry(
            source: .codex,
            path: path,
            inode: inode,
            mtimeNs: mtimeNs,
            size: size,
            sessionId: sessionId,
            cwd: cwd,
            firstMsg: firstMsg,
            firstTsEpoch: firstTsEpoch,
            lastTsEpoch: lastTsEpoch,
            rootSessionId: rootId ?? sessionId, parentSessionId: parentId,
            isSubagent: isSubagent,
            stepCount: codexResponseCount(codexEvents),
            time: timeIvs,
            codexEvents: codexEvents
        )
    }

    public static func parseCodexData(
        _ data: Data,
        path: String = "rollout.jsonl",
        inode: UInt64 = 0,
        mtimeNs: Int64 = 0,
        size: Int64 = 0,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        homeDir: String? = nil
    ) -> ExternalParsedFileEntry {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
                return ExternalParsedFileEntry(source: .codex, path: path, inode: inode, mtimeNs: mtimeNs, size: size, sessionId: "missing-meta:\(stem)")
            }
            return parseCodexBytes(
                UnsafeBufferPointer(start: base, count: raw.count),
                path: path, inode: inode, mtimeNs: mtimeNs, size: size,
                gapMinutes: gapMinutes, homeDir: homeDir
            )
        }
    }

    // MARK: - Shared response reconciliation for cache, ledger and replay

    private static func codexResponseCount(_ events: [CodexRawLedgerEvent]) -> Int {
        var count = 0
        reconcileThread(events) { _, _, _, _ in count += 1 }
        return count
    }

    /// Only subtract records not already represented in a cumulative checkpoint.
    /// An initial last_token_usage excludes inherited history, including after a reset.
    private static func reconcileThread(
        _ events: [CodexRawLedgerEvent],
        emit: (CodexRawLedgerEvent, CodexUsageCounts, String, String?) -> Void
    ) {
        var seenRows = Set<CodexRawLedgerEvent>()
        var seen = Set<CodexResponseKey>()
        var checkpoints = Set<CodexUsageCounts>()
        var previous: CodexUsageCounts?
        var pending = CodexUsageCounts.zero
        var lastRecord: CodexUsageCounts?
        var turnModels: [UInt64: String] = [:]
        var model = "unknown"
        var cwd: String?
        let ordered = events.sorted {
            if $0.epochSec != $1.epochSec { return $0.epochSec < $1.epochSec }
            if $0.microsec != $1.microsec { return $0.microsec < $1.microsec }
            return $0.kind.rawValue < $1.kind.rawValue
        }
        // A checkpoint may precede the corresponding record in another copy.
        let recordTotals = Set(ordered.compactMap { CodexResponseKey($0) == nil ? nil : $0.totalUsage })
        for ev in ordered where seenRows.insert(ev).inserted {
            if ev.kind == .turnContext {
                model = CoreKit.nonEmpty(ev.model) ?? "unknown"
                if let c = CoreKit.nonEmpty(ev.cwd) { cwd = c }
                if ev.turnHash != 0 { turnModels[ev.turnHash] = model }
                lastRecord = nil
                continue
            }
            let resolvedModel = CoreKit.nonEmpty(ev.model) ?? turnModels[ev.turnHash] ?? model
            if ev.kind == .tokenUsageRecord {
                guard let key = CodexResponseKey(ev), seen.insert(key).inserted, let u = ev.usage else { continue }
                emit(ev, u, resolvedModel, cwd)
                lastRecord = u
                if let total = ev.totalUsage {
                    previous = total
                    checkpoints.insert(total)
                    pending = .zero
                } else {
                    pending = pending.adding(u)
                }
                continue
            }
            guard !ev.hadInvalidUsage, !ev.hadInvalidTotal else { continue }
            let delta: CodexUsageCounts
            if let total = ev.totalUsage {
                guard checkpoints.insert(total).inserted else {
                    if total == previous { lastRecord = nil }
                    continue
                }
                let base = (previous ?? .zero).adding(pending)
                if let last = ev.usage, previous == nil || !total.covers(base) {
                    // Identical consecutive responses can be distinguished when
                    // the total proves that a second full delta was added.
                    let advanced = !base.isAllZero && total == base.adding(last)
                    delta = lastRecord == last && !advanced ? .zero : last
                } else if total.covers(base) {
                    delta = total.subtracting(base)
                } else {
                    delta = total
                }
                previous = total
                pending = .zero
                lastRecord = nil
                if recordTotals.contains(total) { continue }
            } else if let last = ev.usage {
                defer { lastRecord = nil }
                guard last != lastRecord else { continue }
                delta = last
                pending = pending.adding(last)
            } else { continue }
            guard !delta.isAllZero, delta.cachedInputTokens <= delta.inputTokens,
                  delta.reasoningOutputTokens <= delta.outputTokens else { continue }
            emit(ev, delta, resolvedModel, cwd)
        }
    }

    private static func streamCodexLedger(
        entries: [ExternalParsedFileEntry], timeZone: TimeZone,
        hasForeign: (Int) -> Bool,
        append: (Int, inout [CodexRawLedgerEvent]) -> Void,
        emit: (CodexResolvedEvent) -> Void
    ) {
        let indices = entries.indices.filter { entries[$0].source == .codex }.sorted { entries[$0].path < entries[$1].path }
        let groups = Dictionary(grouping: indices) { entries[$0].sessionId }
        let tz = ExternalDayBracketCache(timeZone: timeZone)
        var ids = Set<CodexResponseKey>()
        // Prefer the original even if a lexically earlier fork contains its own new responses.
        // Only prefetch IDs for copied records, never retain the whole mapped ledger.
        var owners: [CodexResponseKey: UInt64] = [:]
        var buffer: [CodexRawLedgerEvent] = []
        for i in indices where hasForeign(i) {
            buffer.removeAll(keepingCapacity: true)
            append(i, &buffer)
            let own = nonZeroHash64(entries[i].sessionId)
            for ev in buffer where ev.threadHash != 0 && ev.threadHash != own {
                if let key = CodexResponseKey(ev) { owners[key] = ev.threadHash }
            }
        }
        if !owners.isEmpty {
            let referenced = Set(owners.values)
            var confirmed: [CodexResponseKey: UInt64] = [:]
            for i in indices where referenced.contains(nonZeroHash64(entries[i].sessionId)) {
                buffer.removeAll(keepingCapacity: true)
                append(i, &buffer)
                let own = nonZeroHash64(entries[i].sessionId)
                for ev in buffer where ev.threadHash == own {
                    if let key = CodexResponseKey(ev), owners[key] == own { confirmed[key] = own }
                }
            }
            owners = confirmed
        }
        for (sid, slots) in groups.sorted(by: { entries[$0.value[0]].path < entries[$1.value[0]].path }) {
            buffer.removeAll(keepingCapacity: true)
            for i in slots { append(i, &buffer) }
            let cwd = slots.lazy.map { entries[$0].cwd }.first { $0 != "unknown" } ?? "unknown"
            let own = nonZeroHash64(sid)
            var prior: [UInt64: (input: Int, read: Int)] = [:]
            reconcileThread(buffer) { ev, delta, model, override in
                if let key = CodexResponseKey(ev) {
                    guard owners[key] == nil || owners[key] == own, ids.insert(key).inserted else { return }
                }
                let thread = ev.threadHash == 0 ? own : ev.threadHash
                let input = delta.inputTokens - delta.cachedInputTokens
                let read = delta.cachedInputTokens
                let cliff = prior[thread].map {
                    NativeScannerLogic.cacheCliffExcessTokens(prevInput: $0.input, prevCacheRead: $0.read,
                                                              currInput: input, currCacheRead: read)
                } ?? (false, 0)
                prior[thread] = (input, read)
                var result = CodexResolvedEvent(
                    sessionId: sid, cwd: override ?? cwd, model: model, epochSec: ev.epochSec,
                    dayKey: tz.bracket(forEpoch: ev.epochSec).dayKey,
                    uncachedInputTokens: input, cacheReadTokens: read, cacheWriteTokens: delta.cacheWriteInputTokens,
                    outputTokens: delta.outputTokens, reasoningOutputTokens: delta.reasoningOutputTokens,
                    cliffExcessTokens: cliff.1, isCacheCliff: cliff.0
                )
                result.microsec = ev.microsec
                result.responseKey = CodexResponseKey(ev)
                emit(result)
            }
        }
    }

    public static func resolveCodexLedger(
        entries: [ExternalParsedFileEntry],
        timeZone: TimeZone = .current
    ) -> [CodexResolvedEvent] {
        var ledger: [CodexResolvedEvent] = []
        streamCodexLedger(entries: entries, timeZone: timeZone, hasForeign: { entries[$0].hasForeignCodexThread }, append: { i, buffer in
            buffer.append(contentsOf: entries[i].codexEvents)
        }) { ledger.append($0) }
        return ledger.sorted { ($0.epochSec, $0.microsec) < ($1.epochSec, $1.microsec) }
    }

    // MARK: - Claude Code JSONL High-Speed Zero-Copy Byte Parser

    private struct ClaudeMessageParsed {
        var msgId: String?
        var model: String?
        var hasUsage = false
        var inp = 0
        var out = 0
        var cwTop = 0
        var cw5m = 0
        var cw1h = 0
        var cr = 0
        var userText: String?
    }

    private static func parseClaudeMessageObject(
        _ buf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        isAssistant: Bool,
        wantUserText: Bool
    ) -> ClaudeMessageParsed? {
        var i = start
        guard i < end else { return nil }
        if !isAssistant && wantUserText && buf[i] == 0x22 {
            guard let sr = ExtJSONScanner.scanString(buf, &i, end) else { return nil }
            var res = ClaudeMessageParsed()
            res.userText = ExtJSONScanner.decodeString(buf, sr)
            return res
        }
        guard buf[i] == 0x7B else { return nil }
        i &+= 1
        ExtJSONScanner.skipWS(buf, &i, end)
        var res = ClaudeMessageParsed()
        if i < end && buf[i] == 0x7D { return res }

        while i < end {
            ExtJSONScanner.skipWS(buf, &i, end)
            guard let k = ExtJSONScanner.scanString(buf, &i, end) else { return nil }
            ExtJSONScanner.skipWS(buf, &i, end)
            guard i < end, buf[i] == 0x3A else { return nil }
            i &+= 1
            ExtJSONScanner.skipWS(buf, &i, end)
            guard i < end else { return nil }

            let kl = k.end &- k.start
            if isAssistant && !k.escaped && kl == 2 && ExtJSONScanner.eqASCII(buf, k.start, k.end, "id") && buf[i] == 0x22 {
                guard let sr = ExtJSONScanner.scanString(buf, &i, end) else { return nil }
                res.msgId = ExtJSONScanner.decodeString(buf, sr)
            } else if isAssistant && !k.escaped && kl == 5 && ExtJSONScanner.eqASCII(buf, k.start, k.end, "model") && buf[i] == 0x22 {
                guard let sr = ExtJSONScanner.scanString(buf, &i, end) else { return nil }
                res.model = ExtJSONScanner.decodeString(buf, sr)
            } else if isAssistant && !k.escaped && kl == 5 && ExtJSONScanner.eqASCII(buf, k.start, k.end, "usage") && buf[i] == 0x7B {
                res.hasUsage = true
                i &+= 1
                ExtJSONScanner.skipWS(buf, &i, end)
                if i < end && buf[i] == 0x7D {
                    i &+= 1
                } else {
                    while i < end {
                        ExtJSONScanner.skipWS(buf, &i, end)
                        guard let uk = ExtJSONScanner.scanString(buf, &i, end) else { return nil }
                        ExtJSONScanner.skipWS(buf, &i, end)
                        guard i < end, buf[i] == 0x3A else { return nil }
                        i &+= 1
                        ExtJSONScanner.skipWS(buf, &i, end)
                        guard i < end else { return nil }
                        let ul = uk.end &- uk.start
                        if !uk.escaped && ul == 12 && ExtJSONScanner.eqASCII(buf, uk.start, uk.end, "input_tokens") {
                            let r = ExtJSONScanner.parseCoercedNonNegInt(buf, &i, end); guard r.ok else { return nil }
                            res.inp = r.value
                        } else if !uk.escaped && ul == 13 && ExtJSONScanner.eqASCII(buf, uk.start, uk.end, "output_tokens") {
                            let r = ExtJSONScanner.parseCoercedNonNegInt(buf, &i, end); guard r.ok else { return nil }
                            res.out = r.value
                        } else if !uk.escaped && ul == 27 && ExtJSONScanner.eqASCII(buf, uk.start, uk.end, "cache_creation_input_tokens") {
                            let r = ExtJSONScanner.parseCoercedNonNegInt(buf, &i, end); guard r.ok else { return nil }
                            res.cwTop = r.value
                        } else if !uk.escaped && ul == 23 && ExtJSONScanner.eqASCII(buf, uk.start, uk.end, "cache_read_input_tokens") {
                            let r = ExtJSONScanner.parseCoercedNonNegInt(buf, &i, end); guard r.ok else { return nil }
                            res.cr = r.value
                        } else if !uk.escaped && ul == 14 && ExtJSONScanner.eqASCII(buf, uk.start, uk.end, "cache_creation") && buf[i] == 0x7B {
                            i &+= 1
                            ExtJSONScanner.skipWS(buf, &i, end)
                            if i < end && buf[i] == 0x7D {
                                i &+= 1
                            } else {
                                while i < end {
                                    ExtJSONScanner.skipWS(buf, &i, end)
                                    guard let ck = ExtJSONScanner.scanString(buf, &i, end) else { return nil }
                                    ExtJSONScanner.skipWS(buf, &i, end)
                                    guard i < end, buf[i] == 0x3A else { return nil }
                                    i &+= 1
                                    ExtJSONScanner.skipWS(buf, &i, end)
                                    guard i < end else { return nil }
                                    let cl = ck.end &- ck.start
                                    if !ck.escaped && cl == 25 && ExtJSONScanner.eqASCII(buf, ck.start, ck.end, "ephemeral_1h_input_tokens") {
                                        let r = ExtJSONScanner.parseCoercedNonNegInt(buf, &i, end); guard r.ok else { return nil }
                                        res.cw1h = r.value
                                    } else if !ck.escaped && cl == 25 && ExtJSONScanner.eqASCII(buf, ck.start, ck.end, "ephemeral_5m_input_tokens") {
                                        let r = ExtJSONScanner.parseCoercedNonNegInt(buf, &i, end); guard r.ok else { return nil }
                                        res.cw5m = r.value
                                    } else {
                                        guard ExtJSONScanner.skipValue(buf, &i, end, depth: 5) else { return nil }
                                    }
                                    ExtJSONScanner.skipWS(buf, &i, end)
                                    guard i < end else { return nil }
                                    if buf[i] == 0x2C { i &+= 1; continue }
                                    if buf[i] == 0x7D { i &+= 1; break }
                                    return nil
                                }
                            }
                        } else {
                            guard ExtJSONScanner.skipValue(buf, &i, end, depth: 4) else { return nil }
                        }
                        ExtJSONScanner.skipWS(buf, &i, end)
                        guard i < end else { return nil }
                        if buf[i] == 0x2C { i &+= 1; continue }
                        if buf[i] == 0x7D { i &+= 1; break }
                        return nil
                    }
                }
            } else if !isAssistant && wantUserText && !k.escaped && kl == 7 && ExtJSONScanner.eqASCII(buf, k.start, k.end, "content") {
                if buf[i] == 0x22 {
                    guard let sr = ExtJSONScanner.scanString(buf, &i, end) else { return nil }
                    res.userText = ExtJSONScanner.decodeString(buf, sr)
                } else if buf[i] == 0x5B {
                    let r = extractFirstTextFromContentArray(buf, &i, end)
                    guard r.ok else { return nil }
                    res.userText = r.text
                } else {
                    guard ExtJSONScanner.skipValue(buf, &i, end, depth: 3) else { return nil }
                }
            } else {
                guard ExtJSONScanner.skipValue(buf, &i, end, depth: 3) else { return nil }
            }

            ExtJSONScanner.skipWS(buf, &i, end)
            guard i < end else { return nil }
            if buf[i] == 0x2C { i &+= 1; continue }
            if buf[i] == 0x7D { i &+= 1; break }
            return nil
        }
        return res
    }

    private struct ClaudeDedupRecord {
        var dayKey: String
        var hasNoTimestamp: Bool
        var model: String
        var inp: Int
        var out: Int
        var cw: Int
        var cw1h: Int
        var cr: Int
    }

    /// Derive a safe fallback workspace name from Claude Code's encoded project directory name (e.g. `-Users-alice-Dev-Repo` -> `Repo`).
    public static func inferClaudeProjectFallbackName(fromPath path: String, homeDir: String?) -> String {
        let comps = path.split(separator: "/").map(String.init)
        guard let projIdx = comps.lastIndex(of: "projects"), projIdx + 1 < comps.count else { return "unknown" }
        let encoded = comps[projIdx + 1]
        guard !encoded.isEmpty else { return "unknown" }
        if let home = homeDir, !home.isEmpty {
            let homeNorm = home.hasSuffix("/") ? String(home.dropLast()) : home
            let homeEnc = homeNorm.replacingOccurrences(of: "/", with: "-")
            if encoded == homeEnc { return "~" }
            if encoded.hasPrefix(homeEnc + "-") {
                let tail = String(encoded.dropFirst(homeEnc.count + 1))
                if let last = tail.split(separator: "-").last, !last.isEmpty {
                    return String(last)
                }
                return tail.isEmpty ? "~" : tail
            }
        }
        // Strip leading `-Users-<name>` or `-home-<name>` without exposing username
        let parts = encoded.split(separator: "-").map(String.init)
        if parts.count >= 2 && (parts[0].lowercased() == "users" || parts[0].lowercased() == "home") {
            if parts.count == 2 { return "~" }
            return parts.last ?? "unknown"
        }
        return parts.last ?? "unknown"
    }

    public static func parseClaudeBytes(
        _ buf: UnsafeBufferPointer<UInt8>,
        path: String,
        inode: UInt64 = 0,
        mtimeNs: Int64 = 0,
        size: Int64 = 0,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        timeZone: TimeZone = .current,
        homeDir: String? = nil
    ) -> ExternalParsedFileEntry {
        let fileStem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let isSub = path.contains("/subagents/")
        let totalLen = buf.count
        guard totalLen > 0, let base = buf.baseAddress else {
            return ExternalParsedFileEntry(
                source: .claudeCode, path: path, inode: inode, mtimeNs: mtimeNs, size: size,
                sessionId: fileStem, cwd: inferClaudeProjectFallbackName(fromPath: path, homeDir: homeDir),
                isSubagent: isSub
            )
        }

        let tzCache = ExternalDayBracketCache(timeZone: timeZone)
        var ldS = -1, ldE = -1, ldKey = ""
        @inline(__always) func dayKeyFor(_ ep: Int) -> String {
            if !(ldS <= ep && ep < ldE) {
                let br = tzCache.bracket(forEpoch: ep)
                ldS = br.startUTC
                ldE = br.endUTC
                ldKey = br.dayKey
            }
            return ldKey
        }

        var sessionId = ""
        var cwd = ""
        var firstMsg = ""
        var firstTsEpoch: Int? = nil
        var lastTsEpoch: Int? = nil
        var timeEpochs: [Int] = []
        timeEpochs.reserveCapacity(min(totalLen / 512, 4096))
        var lastTimeEpoch = Int.min
        var modelEvents: [(epoch: Int, bucket: ExternalModelBucket)] = []
        var records: [ClaudeDedupRecord] = []
        var seenById: [String: Int] = [:]

        @inline(__always) func recordEpoch(_ ep: Int) {
            if ep != lastTimeEpoch {
                timeEpochs.append(ep)
                lastTimeEpoch = ep
            }
            if let cur = firstTsEpoch {
                if ep < cur { firstTsEpoch = ep }
            } else {
                firstTsEpoch = ep
            }
            if let cur = lastTsEpoch {
                if ep > cur { lastTsEpoch = ep }
            } else {
                lastTsEpoch = ep
            }
        }

        var lineStart = 0
        while lineStart < totalLen {
            var lineEnd = totalLen
            if let nl = memchr(base.advanced(by: lineStart), 0x0A, totalLen &- lineStart) {
                lineEnd = UnsafePointer(nl.assumingMemoryBound(to: UInt8.self)) - base
            }
            var s = lineStart
            var e = lineEnd
            lineStart = lineEnd &+ 1
            while s < e && ExtJSONScanner.isJSONWS(buf[s]) { s &+= 1 }
            while e > s && ExtJSONScanner.isJSONWS(buf[e &- 1]) { e &-= 1 }
            guard e > s, buf[s] == 0x7B, buf[e &- 1] == 0x7D else { continue }

            // Single-pass top-level SWAR scan (never recurses into nested objects unless `message` is needed!)
            var i = s &+ 1
            ExtJSONScanner.skipWS(buf, &i, e)
            if i < e && buf[i] == 0x7D { continue }

            var lineType: UInt8 = 0 // 1=assistant, 2=user, 0=other
            var lineTs: (epochSec: Int, microsec: Int, tzOffsetSec: Int)? = nil
            var reqId: String? = nil
            var msgRangeStart = -1
            var msgRangeEnd = -1
            var lineValid = true

            while i < e {
                ExtJSONScanner.skipWS(buf, &i, e)
                guard let k = ExtJSONScanner.scanString(buf, &i, e) else { lineValid = false; break }
                ExtJSONScanner.skipWS(buf, &i, e)
                guard i < e, buf[i] == 0x3A else { lineValid = false; break }
                i &+= 1
                ExtJSONScanner.skipWS(buf, &i, e)
                guard i < e else { lineValid = false; break }

                let kl = k.end &- k.start
                if !k.escaped && kl == 4 && ExtJSONScanner.eqASCII(buf, k.start, k.end, "type") {
                    if buf[i] == 0x22 {
                        guard let sr = ExtJSONScanner.scanString(buf, &i, e) else { lineValid = false; break }
                        if !sr.escaped {
                            let vl = sr.end &- sr.start
                            if vl == 9 && ExtJSONScanner.eqASCII(buf, sr.start, sr.end, "assistant") { lineType = 1 }
                            else if vl == 4 && ExtJSONScanner.eqASCII(buf, sr.start, sr.end, "user") { lineType = 2 }
                        } else if let dec = ExtJSONScanner.decodeString(buf, sr) {
                            if dec == "assistant" { lineType = 1 } else if dec == "user" { lineType = 2 }
                        }
                    } else {
                        guard ExtJSONScanner.skipValue(buf, &i, e, depth: 1) else { lineValid = false; break }
                    }
                } else if !k.escaped && kl == 9 && ExtJSONScanner.eqASCII(buf, k.start, k.end, "timestamp") {
                    if buf[i] == 0x22 {
                        guard let sr = ExtJSONScanner.scanString(buf, &i, e) else { lineValid = false; break }
                        if !sr.escaped {
                            lineTs = ExtJSONScanner.parseISO8601Bytes(buf, start: sr.start, end: sr.end)
                        } else if let dec = ExtJSONScanner.decodeString(buf, sr) {
                            lineTs = AppDate.withReadOnlyUTF8(dec) { ExtJSONScanner.parseISO8601Bytes($0, start: 0, end: $0.count) }
                        }
                    } else {
                        guard ExtJSONScanner.skipValue(buf, &i, e, depth: 1) else { lineValid = false; break }
                    }
                } else if !k.escaped && kl == 9 && ExtJSONScanner.eqASCII(buf, k.start, k.end, "sessionId") {
                    if sessionId.isEmpty && buf[i] == 0x22 {
                        guard let sr = ExtJSONScanner.scanString(buf, &i, e) else { lineValid = false; break }
                        if let v = ExtJSONScanner.decodeString(buf, sr), !v.isEmpty { sessionId = v }
                    } else {
                        guard ExtJSONScanner.skipValue(buf, &i, e, depth: 1) else { lineValid = false; break }
                    }
                } else if !k.escaped && kl == 3 && ExtJSONScanner.eqASCII(buf, k.start, k.end, "cwd") {
                    if cwd.isEmpty && buf[i] == 0x22 {
                        guard let sr = ExtJSONScanner.scanString(buf, &i, e) else { lineValid = false; break }
                        if let v = ExtJSONScanner.decodeString(buf, sr), !v.isEmpty { cwd = v }
                    } else {
                        guard ExtJSONScanner.skipValue(buf, &i, e, depth: 1) else { lineValid = false; break }
                    }
                } else if !k.escaped && kl == 9 && ExtJSONScanner.eqASCII(buf, k.start, k.end, "requestId") {
                    if buf[i] == 0x22 {
                        guard let sr = ExtJSONScanner.scanString(buf, &i, e) else { lineValid = false; break }
                        reqId = ExtJSONScanner.decodeString(buf, sr)
                    } else {
                        guard ExtJSONScanner.skipValue(buf, &i, e, depth: 1) else { lineValid = false; break }
                    }
                } else if !k.escaped && kl == 7 && ExtJSONScanner.eqASCII(buf, k.start, k.end, "message") {
                    let ms = i
                    guard ExtJSONScanner.skipValue(buf, &i, e, depth: 1) else { lineValid = false; break }
                    msgRangeStart = ms
                    msgRangeEnd = i
                } else {
                    guard ExtJSONScanner.skipValue(buf, &i, e, depth: 1) else { lineValid = false; break }
                }

                ExtJSONScanner.skipWS(buf, &i, e)
                guard i < e else { lineValid = false; break }
                if buf[i] == 0x2C { i &+= 1; continue }
                if buf[i] == 0x7D { i &+= 1; break }
                lineValid = false; break
            }

            ExtJSONScanner.skipWS(buf, &i, e)
            guard lineValid && i == e else { continue }

            if let ts = lineTs {
                recordEpoch(ts.epochSec)
            }

            // Capture first user message on main session files only
            if lineType == 2 && !isSub && firstMsg.isEmpty && msgRangeStart >= 0 {
                if let parsed = parseClaudeMessageObject(buf, start: msgRangeStart, end: msgRangeEnd, isAssistant: false, wantUserText: true),
                   let rawTxt = parsed.userText, !isCodexBoilerplateText(rawTxt) {
                    let cleaned = cleanTitleSnippet(rawTxt, homeDir: homeDir, maxLen: 80)
                    if !cleaned.isEmpty { firstMsg = cleaned }
                }
                continue
            }

            guard lineType == 1 && msgRangeStart >= 0 else { continue }
            guard let msg = parseClaudeMessageObject(buf, start: msgRangeStart, end: msgRangeEnd, isAssistant: true, wantUserText: false) else {
                continue
            }

            let rawModel = msg.model ?? ""
            if let ts = lineTs, !rawModel.isEmpty, !rawModel.hasPrefix("<") {
                modelEvents.append((ts.epochSec, ExternalModelBucket.classify(rawModel, source: .claudeCode)))
            }

            guard msg.hasUsage else { continue }
            let inp = msg.inp
            let out = msg.out
            let cw1h = msg.cw1h
            let cw = max(msg.cwTop, msg.cw5m &+ cw1h)
            let cr = msg.cr
            if inp == 0 && out == 0 && cw == 0 && cr == 0 { continue }

            let noTs = (lineTs == nil)
            let dk: String = if let ts = lineTs {
                dayKeyFor(ts.epochSec)
            } else if let fep = firstTsEpoch {
                dayKeyFor(fep)
            } else {
                "unknown"
            }

            let dedupKey: String? = {
                if let mid = msg.msgId, !mid.isEmpty { return mid }
                if let rid = reqId, !rid.isEmpty { return "req:\(rid)" }
                return nil
            }()

            if let key = dedupKey, let existingIdx = seenById[key] {
                var rec = records[existingIdx]
                rec.inp = max(rec.inp, inp)
                rec.out = max(rec.out, out)
                rec.cw1h = max(rec.cw1h, cw1h)
                rec.cw = max(max(rec.cw, cw), rec.cw1h)
                rec.cr = max(rec.cr, cr)
                if rec.model.isEmpty && !rawModel.isEmpty { rec.model = rawModel }
                if rec.hasNoTimestamp && !noTs {
                    rec.dayKey = dk
                    rec.hasNoTimestamp = false
                }
                records[existingIdx] = rec
            } else {
                let idx = records.count
                records.append(ClaudeDedupRecord(
                    dayKey: dk,
                    hasNoTimestamp: noTs,
                    model: rawModel,
                    inp: inp,
                    out: out,
                    cw: max(cw, cw1h),
                    cw1h: cw1h,
                    cr: cr
                ))
                if let key = dedupKey { seenById[key] = idx }
            }
        }

        // Fold deduplicated Claude messages into range-agnostic per-day/model buckets & cliffs
        var agg: [String: [String: ExternalModelTokenAccum]] = [:]
        var aggNoTs: [String: [String: ExternalModelTokenAccum]] = [:]
        var cliffs: [String: [String: NativeCliffAccum]] = [:]
        var cliffsNoTs: [String: [String: NativeCliffAccum]] = [:]

        var prevInp = 0, prevCR = 0, hasPrev = false
        for r in records {
            if r.hasNoTimestamp {
                var dm = aggNoTs[r.dayKey] ?? [:]
                var acc = dm[r.model] ?? ExternalModelTokenAccum()
                acc.inputTokens &+= r.inp
                acc.outputTokens &+= r.out
                acc.cacheWrite &+= r.cw
                acc.cacheWrite1h &+= r.cw1h
                acc.cacheRead &+= r.cr
                acc.messages &+= 1
                dm[r.model] = acc
                aggNoTs[r.dayKey] = dm
            } else {
                var dm = agg[r.dayKey] ?? [:]
                var acc = dm[r.model] ?? ExternalModelTokenAccum()
                acc.inputTokens &+= r.inp
                acc.outputTokens &+= r.out
                acc.cacheWrite &+= r.cw
                acc.cacheWrite1h &+= r.cw1h
                acc.cacheRead &+= r.cr
                acc.messages &+= 1
                dm[r.model] = acc
                agg[r.dayKey] = dm
            }

            if hasPrev {
                let (isCliff, excess) = NativeScannerLogic.cacheCliffExcessTokens(
                    prevInput: prevInp, prevCacheRead: prevCR, currInput: r.inp, currCacheRead: r.cr
                )
                if isCliff {
                    if r.hasNoTimestamp {
                        var cm = cliffsNoTs[r.dayKey] ?? [:]
                        var cur = cm[r.model] ?? NativeCliffAccum()
                        cur.count &+= 1
                        cur.excessTokens &+= excess
                        cm[r.model] = cur
                        cliffsNoTs[r.dayKey] = cm
                    } else {
                        var cm = cliffs[r.dayKey] ?? [:]
                        var cur = cm[r.model] ?? NativeCliffAccum()
                        cur.count &+= 1
                        cur.excessTokens &+= excess
                        cm[r.model] = cur
                        cliffs[r.dayKey] = cm
                    }
                }
            }
            prevInp = r.inp
            prevCR = r.cr
            hasPrev = true
        }

        if sessionId.isEmpty { sessionId = fileStem }
        if cwd.isEmpty { cwd = inferClaudeProjectFallbackName(fromPath: path, homeDir: homeDir) }
        let timeIvs = buildFileTimeTriples(epochs: &timeEpochs, modelEvents: &modelEvents, gapMinutes: gapMinutes)

        return ExternalParsedFileEntry(
            source: .claudeCode,
            path: path,
            inode: inode,
            mtimeNs: mtimeNs,
            size: size,
            sessionId: sessionId,
            cwd: cwd,
            firstMsg: firstMsg,
            firstTsEpoch: firstTsEpoch,
            lastTsEpoch: lastTsEpoch,
            isSubagent: isSub,
            stepCount: records.count,
            time: timeIvs,
            claudeAgg: agg,
            claudeAggNoTs: aggNoTs,
            claudeCliffs: cliffs,
            claudeCliffsNoTs: cliffsNoTs
        )
    }

    public static func parseClaudeData(
        _ data: Data,
        path: String = "session.jsonl",
        inode: UInt64 = 0,
        mtimeNs: Int64 = 0,
        size: Int64 = 0,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        timeZone: TimeZone = .current,
        homeDir: String? = nil
    ) -> ExternalParsedFileEntry {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
                return ExternalParsedFileEntry(source: .claudeCode, path: path, inode: inode, mtimeNs: mtimeNs, size: size, sessionId: stem)
            }
            return parseClaudeBytes(
                UnsafeBufferPointer(start: base, count: raw.count),
                path: path, inode: inode, mtimeNs: mtimeNs, size: size,
                gapMinutes: gapMinutes, timeZone: timeZone, homeDir: homeDir
            )
        }
    }

    // MARK: - Active Time Gap Merging & DST-Exact Day Splitting

    private static func buildFileTimeTriples(
        epochs: inout [Int],
        modelEvents: inout [(epoch: Int, bucket: ExternalModelBucket)],
        gapMinutes: Int
    ) -> [NativeTimeIntervalTriple] {
        guard !epochs.isEmpty else { return [] }
        epochs.sort()
        let gapSec = max(0, gapMinutes) &* 60
        var merged: [(start: Int, end: Int)] = []
        merged.reserveCapacity(min(epochs.count, 32))
        for t in epochs {
            if !merged.isEmpty && t &- merged[merged.count &- 1].end <= gapSec {
                if t > merged[merged.count &- 1].end { merged[merged.count &- 1].end = t }
            } else {
                merged.append((t, t))
            }
        }
        var counts: [[String: Int]] = Array(repeating: [:], count: merged.count)
        if !modelEvents.isEmpty {
            modelEvents.sort { $0.epoch < $1.epoch }
            var mi = 0
            for (ep, b) in modelEvents {
                while mi < merged.count && merged[mi].end < ep { mi &+= 1 }
                if mi < merged.count {
                    counts[mi][b.rawValue, default: 0] &+= 1
                }
            }
        }
        var out: [NativeTimeIntervalTriple] = []
        out.reserveCapacity(merged.count)
        for (idx, iv) in merged.enumerated() {
            out.append(NativeTimeIntervalTriple(startEpoch: iv.start, endEpoch: iv.end, modelCounts: counts[idx]))
        }
        return out
    }

    private static func mergeTimeTriples(_ triples: [NativeTimeIntervalTriple], gapSeconds: Int) -> [NativeTimeIntervalTriple] {
        guard !triples.isEmpty else { return [] }
        let sorted = triples.sorted {
            if $0.startEpoch != $1.startEpoch { return $0.startEpoch < $1.startEpoch }
            return $0.endEpoch < $1.endEpoch
        }
        var merged: [NativeTimeIntervalTriple] = []
        merged.reserveCapacity(sorted.count)
        for t in sorted {
            if !merged.isEmpty && t.startEpoch &- merged[merged.count &- 1].endEpoch <= gapSeconds {
                let lastIdx = merged.count &- 1
                if t.endEpoch > merged[lastIdx].endEpoch { merged[lastIdx].endEpoch = t.endEpoch }
                for (cls, n) in t.modelCounts {
                    merged[lastIdx].modelCounts[cls, default: 0] &+= n
                }
            } else {
                merged.append(t)
            }
        }
        return merged
    }

    private static func dominantExternalBucket(_ counts: [String: Int]) -> String? {
        guard !counts.isEmpty else { return nil }
        var bestKey: String? = nil
        var bestCount = -1
        var bestRank = Int.max
        for (k, v) in counts {
            let rank = externalBucketRank[k] ?? Int.max
            if v > bestCount || (v == bestCount && rank < bestRank) {
                bestKey = k
                bestCount = v
                bestRank = rank
            }
        }
        return bestKey
    }

    public static func buildTimeDays(
        _ timeTriples: [NativeTimeIntervalTriple],
        startDayKey: String,
        endExclusiveDayKey: String,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        timeZone: TimeZone = .current
    ) -> [String: DayTimeUsage] {
        guard let sc = AppDate.parseDayKeyComponents(startDayKey, minYear: 1970, maxYear: 9999),
              let ec = AppDate.parseDayKeyComponents(endExclusiveDayKey, minYear: 1970, maxYear: 9999) else {
            return [:]
        }
        let sDay = AppDate.daysFromCivil(year: sc.year, month: sc.month, day: sc.day)
        let eDay = AppDate.daysFromCivil(year: ec.year, month: ec.month, day: ec.day)
        guard sDay < eDay else { return [:] }

        var days: [String: DayTimeUsage] = [:]
        // Avoid allocating millions of empty day slots for "all" multi-millennium ranges
        let spanDays = eDay &- sDay
        let prefillEmpty = spanDays <= 400
        if prefillEmpty {
            days.reserveCapacity(spanDays)
            for z in sDay..<eDay {
                days[AppDate.formatDayKey(civilDays: z)] = DayTimeUsage(intervals: [], totalSeconds: 0)
            }
        }
        guard !timeTriples.isEmpty else { return days }

        let tzCache = ExternalDayBracketCache(timeZone: timeZone)
        let gapSec = max(0, gapMinutes) &* 60
        let merged = mergeTimeTriples(timeTriples, gapSeconds: gapSec)

        var dayPieces: [String: [(start: Int, end: Int, model: String?)]] = [:]
        var dayUTCPieces: [String: [UTCEpochInterval]] = [:]
        var dayUTCSecs: [String: Int] = [:]
        var curS = -1, curE = -1, curKey = "", curDST = true

        @inline(__always) func inRange(_ dk: String) -> Bool {
            prefillEmpty ? (days[dk] != nil) : (startDayKey <= dk && dk < endExclusiveDayKey)
        }

        for triple in merged {
            let sEp = triple.startEpoch
            let eEp = triple.endEpoch
            let mdl = dominantExternalBucket(triple.modelCounts)
            if !(!curDST && curS <= sEp && eEp <= curE) {
                let br = tzCache.bracket(forEpoch: sEp)
                curS = br.startUTC
                curE = br.endUTC
                curKey = br.dayKey
                curDST = br.hasDST
            }
            if !curDST && curS <= sEp && eEp <= curE {
                if inRange(curKey) {
                    dayPieces[curKey, default: []].append((sEp &- curS, eEp &- curS, mdl))
                    dayUTCPieces[curKey, default: []].append(UTCEpochInterval(startEpoch: sEp, endEpoch: eEp, model: mdl))
                    dayUTCSecs[curKey, default: 0] &+= (eEp &- sEp)
                }
                continue
            }
            for piece in tzCache.splitEpochInterval(startEpoch: sEp, endEpoch: eEp) {
                if inRange(piece.dayKey) {
                    dayPieces[piece.dayKey, default: []].append((piece.wallStart, piece.wallEnd, mdl))
                    dayUTCPieces[piece.dayKey, default: []].append(UTCEpochInterval(startEpoch: piece.utcStart, endEpoch: piece.utcEnd, model: mdl))
                    dayUTCSecs[piece.dayKey, default: 0] &+= piece.duration
                }
            }
        }

        for (dk, rawPieces) in dayPieces {
            let sorted = rawPieces.count > 1
                ? rawPieces.sorted { $0.start != $1.start ? $0.start < $1.start : $0.end < $1.end }
                : rawPieces
            var union: [ActiveInterval] = []
            union.reserveCapacity(sorted.count)
            for p in sorted {
                if !union.isEmpty && p.start <= union[union.count &- 1].endSec {
                    let prev = union[union.count &- 1]
                    union[union.count &- 1] = ActiveInterval(
                        startSec: prev.startSec,
                        endSec: max(prev.endSec, p.end),
                        model: prev.model ?? p.model
                    )
                } else {
                    union.append(ActiveInterval(startSec: p.start, endSec: p.end, model: p.model))
                }
            }
            let clampedSecs = min(86_400, dayUTCSecs[dk] ?? 0)
            let utcMerged = unionUTCEpochIntervals(dayUTCPieces[dk] ?? []).intervals
            days[dk] = DayTimeUsage(intervals: union, totalSeconds: clampedSecs, utcIntervals: utcMerged)
        }
        return days
    }

    // MARK: - Aggregation (Codex & Claude Code -> ExternalSourceScanReport & YearTime & Drill-Down)

    private struct BucketAccum {
        var inputTokens = 0
        var outputTokens = 0
        var cacheWrite = 0
        var cacheRead = 0
        var messages = 0
        var cost = 0.0
        var costComp = 0.0

        var totalTokens: Int { inputTokens &+ outputTokens &+ cacheWrite &+ cacheRead }
        var effectiveCost: Double { cost + costComp }

        @inline(__always)
        mutating func addCost(_ c: Double) {
            ExternalParsersLogic.neumaierAdd(&cost, &costComp, c)
        }

        mutating func add(_ other: BucketAccum) {
            inputTokens &+= other.inputTokens
            outputTokens &+= other.outputTokens
            cacheWrite &+= other.cacheWrite
            cacheRead &+= other.cacheRead
            messages &+= other.messages
            addCost(other.cost)
            costComp += other.costComp
        }
    }

    private struct WorkspaceMission: Hashable, Sendable {
        let workspace: String
        let missionId: String
    }

    private struct WsAccum {
        var cost = 0.0
        var costComp = 0.0
        var tokens = 0
        var sessions = 0

        @inline(__always)
        mutating func addCost(_ c: Double) {
            ExternalParsersLogic.neumaierAdd(&cost, &costComp, c)
        }
        var effectiveCost: Double { cost + costComp }
    }

    private static func formatBuckets(_ map: [ExternalModelBucket: BucketAccum]) -> (models: [ModelUsage], unroundedCost: Double, totalMessages: Int, totalTokens: Int) {
        var out: [ModelUsage] = []
        out.reserveCapacity(map.count)
        var totalCost = 0.0, totalComp = 0.0
        var totalMsgs = 0, totalToks = 0
        for b in ExternalModelBucket.allCases {
            guard let acc = map[b], acc.messages > 0 || acc.totalTokens > 0 || acc.effectiveCost > 0 else { continue }
            let mcCost = acc.effectiveCost
            neumaierAdd(&totalCost, &totalComp, mcCost)
            totalMsgs &+= acc.messages
            totalToks &+= acc.totalTokens
            out.append(ModelUsage(
                id: b.rawValue,
                name: b.displayName,
                cost: NativeScannerLogic.safeCost(mcCost),
                messages: acc.messages,
                inputTokens: acc.inputTokens,
                outputTokens: acc.outputTokens,
                cacheRead: acc.cacheRead,
                cacheWrite: acc.cacheWrite
            ))
        }
        return (out, totalCost + totalComp, totalMsgs, totalToks)
    }

    private static func formatTopWorkspaces(_ map: [String: WsAccum], limit: Int = 5) -> [WorkspaceUsage] {
        let filtered = map.filter { $0.value.sessions > 0 && ($0.value.effectiveCost > 0.0 || $0.value.tokens > 0) }
        guard !filtered.isEmpty else { return [] }
        let ranked = filtered.sorted { a, b in
            let ac = a.value.effectiveCost
            let bc = b.value.effectiveCost
            if ac != bc { return ac > bc }
            if a.value.tokens != b.value.tokens { return a.value.tokens > b.value.tokens }
            if a.value.sessions != b.value.sessions { return a.value.sessions > b.value.sessions }
            return a.key < b.key
        }
        return ranked.prefix(limit).map { (name, acc) in
            WorkspaceUsage(name: name, cost: NativeScannerLogic.safeCost(acc.effectiveCost), tokens: acc.tokens, sessions: acc.sessions)
        }
    }

    public static func aggregate(
        source: AgentSource,
        entries: [ExternalParsedFileEntry],
        startDayKey: String,
        endExclusiveDayKey: String,
        pricing: NativePricingCatalog = .fallback,
        homeDir: String = "",
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        timeZone: TimeZone = .current
    ) -> ExternalSourceScanReport {
        let sourceEntries = entries.filter { $0.source == source }
        guard !sourceEntries.isEmpty else {
            return ExternalSourceScanReport(
                source: source,
                period: PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0),
                allDays: [],
                time: TimeData(gapMinutes: gapMinutes, days: [:]),
                hasAnyLocalData: false
            )
        }

        var rateCache: [String: ExternalTokenRates] = [:]
        @inline(__always) func ratesFor(_ model: String) -> ExternalTokenRates {
            if let hit = rateCache[model] { return hit }
            let r = lookupRates(for: model, source: source, pricing: pricing)
            if rateCache.count < 4096 { rateCache[model] = r }
            return r
        }

        var wsNameCache: [String: String] = [:]
        @inline(__always) func wsNameFor(_ cwd: String) -> String {
            if let hit = wsNameCache[cwd] { return hit }
            let name = ReplayLogic.resolveWorkspaceDisplayName(cwd, homeDir: homeDir)
            wsNameCache[cwd] = name
            return name
        }

        var grand: [ExternalModelBucket: BucketAccum] = [:]
        var daysModels: [String: [ExternalModelBucket: BucketAccum]] = [:]
        var dayCliffs: [String: (count: Int, cost: Double, comp: Double)] = [:]
        var totalCliffs = 0
        var totalCliffCost = 0.0, totalCliffComp = 0.0
        var wsTotals: [String: WsAccum] = [:]
        var dayWs: [String: [String: WsAccum]] = [:]
        var wsDistinctPaths: [String: Set<String>] = [:]
        var wsPathsByDay: [String: [String: Set<String>]] = [:]
        func recordWsPath(_ ws: String, rawCwd: String, dayKey: String? = nil) {
            let trimmed = CoreKit.trim(rawCwd)
            guard !ws.isEmpty, ws != "unknown", ws != "~", !trimmed.isEmpty, trimmed != "unknown" else { return }
            let canonical = URL(fileURLWithPath: trimmed).standardizedFileURL.path
            wsDistinctPaths[ws, default: []].insert(canonical)
            if let dk = dayKey, AppDate.isValidDayKey(dk) {
                wsPathsByDay[dk, default: [:]][ws, default: []].insert(canonical)
            }
        }

        switch source {
        case .codex:
            let tree = CodexThreadIndex(sourceEntries)
            let ledger = resolveCodexLedger(entries: sourceEntries, timeZone: timeZone)
            // Group session presence per workspace (period-wide and per-day)
            var sessWsTotals: [WorkspaceMission: (ws: String, cost: Double, comp: Double, tokens: Int)] = [:]
            var daySessWs: [String: [WorkspaceMission: (ws: String, cost: Double, comp: Double, tokens: Int)]] = [:]

            for ev in ledger where startDayKey <= ev.dayKey && ev.dayKey < endExclusiveDayKey {
                let bucket = ExternalModelBucket.classify(ev.model, source: .codex)
                let rates = ratesFor(ev.model)
                let cost = rates.costUSD(
                    input: ev.uncachedInputTokens,
                    output: ev.outputTokens,
                    cacheWrite: ev.cacheWriteTokens,
                    cacheRead: ev.cacheReadTokens
                )
                let evTokens = ev.uncachedInputTokens &+ ev.outputTokens &+ ev.cacheWriteTokens &+ ev.cacheReadTokens

                var g = grand[bucket] ?? BucketAccum()
                g.inputTokens &+= ev.uncachedInputTokens
                g.outputTokens &+= ev.outputTokens
                g.cacheWrite &+= ev.cacheWriteTokens
                g.cacheRead &+= ev.cacheReadTokens
                g.messages &+= 1
                g.addCost(cost)
                grand[bucket] = g

                var dm = daysModels[ev.dayKey] ?? [:]
                var d = dm[bucket] ?? BucketAccum()
                d.inputTokens &+= ev.uncachedInputTokens
                d.outputTokens &+= ev.outputTokens
                d.cacheWrite &+= ev.cacheWriteTokens
                d.cacheRead &+= ev.cacheReadTokens
                d.messages &+= 1
                d.addCost(cost)
                dm[bucket] = d
                daysModels[ev.dayKey] = dm

                if ev.isCacheCliff {
                    let diff = (rates.inputPerM * 1e-6) - (rates.cacheReadPerM * 1e-6)
                    let cCost = (ev.cliffExcessTokens > 0 && diff > 0) ? (Double(ev.cliffExcessTokens) * diff) : 0.0
                    totalCliffs &+= 1
                    neumaierAdd(&totalCliffCost, &totalCliffComp, cCost)
                    var dc = dayCliffs[ev.dayKey] ?? (0, 0.0, 0.0)
                    dc.count &+= 1
                    neumaierAdd(&dc.cost, &dc.comp, cCost)
                    dayCliffs[ev.dayKey] = dc
                }

                let ws = wsNameFor(ev.cwd)
                if evTokens > 0 || cost > 0 { recordWsPath(ws, rawCwd: ev.cwd, dayKey: ev.dayKey) }
                let session = WorkspaceMission(workspace: ws, missionId: tree.root(ev.sessionId))
                var sw = sessWsTotals[session] ?? (ws, 0.0, 0.0, 0)
                neumaierAdd(&sw.cost, &sw.comp, cost)
                sw.tokens &+= evTokens
                sessWsTotals[session] = sw

                var dsMap = daySessWs[ev.dayKey] ?? [:]
                var dsw = dsMap[session] ?? (ws, 0.0, 0.0, 0)
                neumaierAdd(&dsw.cost, &dsw.comp, cost)
                dsw.tokens &+= evTokens
                dsMap[session] = dsw
                daySessWs[ev.dayKey] = dsMap
            }

            for (_, sw) in sessWsTotals where sw.tokens > 0 || (sw.cost + sw.comp) > 0 {
                var cur = wsTotals[sw.ws] ?? WsAccum()
                cur.addCost(sw.cost + sw.comp)
                cur.tokens &+= sw.tokens
                cur.sessions &+= 1
                wsTotals[sw.ws] = cur
            }
            for (dk, dsMap) in daySessWs {
                var dwMap: [String: WsAccum] = [:]
                for (_, sw) in dsMap where sw.tokens > 0 || (sw.cost + sw.comp) > 0 {
                    var cur = dwMap[sw.ws] ?? WsAccum()
                    cur.addCost(sw.cost + sw.comp)
                    cur.tokens &+= sw.tokens
                    cur.sessions &+= 1
                    dwMap[sw.ws] = cur
                }
                dayWs[dk] = dwMap
            }

        case .claudeCode:
            // Group files by sessionId so subagent files count as part of the parent session in workspace stats
            var sessWsTotals: [String: (ws: String, cost: Double, comp: Double, tokens: Int)] = [:]
            var daySessWs: [String: [String: (ws: String, cost: Double, comp: Double, tokens: Int)]] = [:]

            for e in sourceEntries {
                let ws = wsNameFor(e.cwd)

                func ingestAgg(_ map: [String: [String: ExternalModelTokenAccum]], allowUnknownDay: Bool) {
                    for dk in map.keys.sorted() where (startDayKey <= dk && dk < endExclusiveDayKey) || (allowUnknownDay && dk == "unknown") {
                        let inner = map[dk]!
                        for modelStr in inner.keys.sorted() {
                            let s = inner[modelStr]!
                            let bucket = ExternalModelBucket.classify(modelStr, source: .claudeCode)
                            let rates = ratesFor(modelStr)
                            let cw5m = max(0, s.cacheWrite &- s.cacheWrite1h)
                            let cost = rates.costUSD(
                                input: s.inputTokens,
                                output: s.outputTokens,
                                cacheWrite5m: cw5m,
                                cacheWrite1h: s.cacheWrite1h,
                                cacheRead: s.cacheRead
                            )
                            let toks = s.inputTokens &+ s.outputTokens &+ s.cacheWrite &+ s.cacheRead

                            var g = grand[bucket] ?? BucketAccum()
                            g.inputTokens &+= s.inputTokens
                            g.outputTokens &+= s.outputTokens
                            g.cacheWrite &+= s.cacheWrite
                            g.cacheRead &+= s.cacheRead
                            g.messages &+= s.messages
                            g.addCost(cost)
                            grand[bucket] = g

                            if AppDate.isValidDayKey(dk) {
                                var dm = daysModels[dk] ?? [:]
                                var d = dm[bucket] ?? BucketAccum()
                                d.inputTokens &+= s.inputTokens
                                d.outputTokens &+= s.outputTokens
                                d.cacheWrite &+= s.cacheWrite
                                d.cacheRead &+= s.cacheRead
                                d.messages &+= s.messages
                                d.addCost(cost)
                                dm[bucket] = d
                                daysModels[dk] = dm

                                var dsMap = daySessWs[dk] ?? [:]
                                var dsw = dsMap[e.sessionId] ?? (ws, 0.0, 0.0, 0)
                                neumaierAdd(&dsw.cost, &dsw.comp, cost)
                                dsw.tokens &+= toks
                                dsMap[e.sessionId] = dsw
                                daySessWs[dk] = dsMap
                            }

                            if toks > 0 || cost > 0 { recordWsPath(ws, rawCwd: e.cwd, dayKey: AppDate.isValidDayKey(dk) ? dk : nil) }
                            var sw = sessWsTotals[e.sessionId] ?? (ws, 0.0, 0.0, 0)
                            neumaierAdd(&sw.cost, &sw.comp, cost)
                            sw.tokens &+= toks
                            sessWsTotals[e.sessionId] = sw
                        }
                    }
                }

                func ingestCliffs(_ map: [String: [String: NativeCliffAccum]], allowUnknownDay: Bool) {
                    for dk in map.keys.sorted() where (startDayKey <= dk && dk < endExclusiveDayKey) || (allowUnknownDay && dk == "unknown") {
                        for (modelStr, rec) in map[dk]! where rec.count > 0 {
                            let rates = ratesFor(modelStr)
                            let diff = (rates.inputPerM * 1e-6) - (rates.cacheReadPerM * 1e-6)
                            let cCost = (rec.excessTokens > 0 && diff > 0) ? (Double(rec.excessTokens) * diff) : 0.0
                            totalCliffs &+= rec.count
                            neumaierAdd(&totalCliffCost, &totalCliffComp, cCost)
                            if AppDate.isValidDayKey(dk) {
                                var dc = dayCliffs[dk] ?? (0, 0.0, 0.0)
                                dc.count &+= rec.count
                                neumaierAdd(&dc.cost, &dc.comp, cCost)
                                dayCliffs[dk] = dc
                            }
                        }
                    }
                }

                ingestAgg(e.claudeAgg, allowUnknownDay: false)
                ingestAgg(e.claudeAggNoTs, allowUnknownDay: true)
                ingestCliffs(e.claudeCliffs, allowUnknownDay: false)
                ingestCliffs(e.claudeCliffsNoTs, allowUnknownDay: true)
            }

            for (_, sw) in sessWsTotals where sw.tokens > 0 || (sw.cost + sw.comp) > 0 {
                var cur = wsTotals[sw.ws] ?? WsAccum()
                cur.addCost(sw.cost + sw.comp)
                cur.tokens &+= sw.tokens
                cur.sessions &+= 1
                wsTotals[sw.ws] = cur
            }
            for (dk, dsMap) in daySessWs {
                var dwMap: [String: WsAccum] = [:]
                for (_, sw) in dsMap where sw.tokens > 0 || (sw.cost + sw.comp) > 0 {
                    var cur = dwMap[sw.ws] ?? WsAccum()
                    cur.addCost(sw.cost + sw.comp)
                    cur.tokens &+= sw.tokens
                    cur.sessions &+= 1
                    dwMap[sw.ws] = cur
                }
                dayWs[dk] = dwMap
            }

        case .antigravity:
            break
        }

        let timeTriples = sourceEntries.flatMap(\.time)
        let timeDays = buildTimeDays(
            timeTriples,
            startDayKey: startDayKey,
            endExclusiveDayKey: endExclusiveDayKey,
            gapMinutes: gapMinutes,
            timeZone: timeZone
        )

        let grandFormatted = formatBuckets(grand)
        let period = PeriodUsage(
            cost: NativeScannerLogic.safeCost(grandFormatted.unroundedCost),
            models: grandFormatted.models,
            totalMessages: grandFormatted.totalMessages,
            totalTokens: grandFormatted.totalTokens,
            cacheCliffs: totalCliffs,
            cacheCliffCost: NativeScannerLogic.safeCost(totalCliffCost + totalCliffComp),
            workspaces: formatTopWorkspaces(wsTotals)
        )

        var allDays: [DailyUsage] = []
        allDays.reserveCapacity(daysModels.count)
        for dk in daysModels.keys.sorted() where AppDate.isValidDayKey(dk) {
            let fm = formatBuckets(daysModels[dk]!)
            guard !fm.models.isEmpty else { continue }
            let dc = dayCliffs[dk]
            let dayNum = AppDate.parseDayKeyComponents(dk)?.day ?? 0
            allDays.append(DailyUsage(
                dateString: dk,
                day: dayNum,
                cost: NativeScannerLogic.safeCost(fm.unroundedCost),
                totalTokens: fm.totalTokens,
                models: fm.models,
                cacheCliffs: dc?.count ?? 0,
                cacheCliffCost: NativeScannerLogic.safeCost(dc.map { $0.cost + $0.comp } ?? 0.0),
                workspaces: formatTopWorkspaces(dayWs[dk] ?? [:])
            ))
        }

        return ExternalSourceScanReport(
            source: source,
            period: period,
            allDays: allDays,
            time: TimeData(gapMinutes: gapMinutes, days: timeDays),
            hasAnyLocalData: true,
            workspaceDistinctPathsByName: wsDistinctPaths,
            workspacePathsByDay: wsPathsByDay
        )
    }

    public static func streamCodexLedgerFromMapped(
        index: ExternalMappedCacheIndex,
        slots: [Int],
        timeZone: TimeZone = .current,
        emit: (CodexResolvedEvent) -> Void
    ) {
        streamCodexLedger(entries: slots.map { index.decodeHeaderOnly(at: $0) }, timeZone: timeZone,
            hasForeign: { index.headers[slots[$0]].hasForeignCodexThread },
            append: { i, buffer in _ = index.appendCodexEvents(at: slots[i], into: &buffer) }, emit: emit)
    }

    public static func aggregateFromMappedCache(
        source: AgentSource,
        index: ExternalMappedCacheIndex,
        targetSlots: [Int],
        timeSlots: [Int],
        startDayKey: String,
        endExclusiveDayKey: String,
        pricing: NativePricingCatalog = .fallback,
        homeDir: String = "",
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        timeZone: TimeZone = .current
    ) -> ExternalSourceScanReport {
        if source != .codex {
            let entries = targetSlots.compactMap { index.decodeFullEntry(at: $0) }
            if entries.isEmpty {
                return ExternalSourceScanReport(
                    source: source,
                    period: PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0),
                    allDays: [],
                    time: TimeData(gapMinutes: gapMinutes, days: [:]),
                    hasAnyLocalData: true
                )
            }
            return aggregate(
                source: source, entries: entries, startDayKey: startDayKey, endExclusiveDayKey: endExclusiveDayKey,
                pricing: pricing, homeDir: homeDir, gapMinutes: gapMinutes, timeZone: timeZone
            )
        }

        var rateCache: [String: ExternalTokenRates] = [:]
        @inline(__always) func ratesFor(_ model: String) -> ExternalTokenRates {
            if let hit = rateCache[model] { return hit }
            let r = lookupRates(for: model, source: .codex, pricing: pricing)
            if rateCache.count < 256 { rateCache[model] = r }
            return r
        }

        var wsNameCache: [String: String] = [:]
        @inline(__always) func wsNameFor(_ cwd: String) -> String {
            if let hit = wsNameCache[cwd] { return hit }
            let name = ReplayLogic.resolveWorkspaceDisplayName(cwd, homeDir: homeDir)
            wsNameCache[cwd] = name
            return name
        }

        var grand: [ExternalModelBucket: BucketAccum] = [:]
        var daysModels: [String: [ExternalModelBucket: BucketAccum]] = [:]
        var dayCliffs: [String: (count: Int, cost: Double, comp: Double)] = [:]
        var totalCliffs = 0
        var totalCliffCost = 0.0, totalCliffComp = 0.0
        var wsTotals: [String: WsAccum] = [:]
        var dayWs: [String: [String: WsAccum]] = [:]
        var wsDistinctPaths: [String: Set<String>] = [:]
        var wsPathsByDay: [String: [String: Set<String>]] = [:]
        var sessWsTotals: [WorkspaceMission: (ws: String, cost: Double, comp: Double, tokens: Int)] = [:]
        var daySessWs: [String: [WorkspaceMission: (ws: String, cost: Double, comp: Double, tokens: Int)]] = [:]

        let tree = CodexThreadIndex(index.headers.indices.map { index.decodeHeaderOnly(at: $0) })
        streamCodexLedgerFromMapped(index: index, slots: targetSlots, timeZone: timeZone) { ev in
            guard startDayKey <= ev.dayKey && ev.dayKey < endExclusiveDayKey else { return }
            let bucket = ExternalModelBucket.classify(ev.model, source: .codex)
            let rates = ratesFor(ev.model)
            let cost = rates.costUSD(
                input: ev.uncachedInputTokens, output: ev.outputTokens,
                cacheWrite: ev.cacheWriteTokens, cacheRead: ev.cacheReadTokens
            )
            let evTokens = ev.uncachedInputTokens &+ ev.outputTokens &+ ev.cacheWriteTokens &+ ev.cacheReadTokens

            var g = grand[bucket] ?? BucketAccum()
            g.inputTokens &+= ev.uncachedInputTokens
            g.outputTokens &+= ev.outputTokens
            g.cacheWrite &+= ev.cacheWriteTokens
            g.cacheRead &+= ev.cacheReadTokens
            g.messages &+= 1
            g.addCost(cost)
            grand[bucket] = g

            var dm = daysModels[ev.dayKey] ?? [:]
            var d = dm[bucket] ?? BucketAccum()
            d.inputTokens &+= ev.uncachedInputTokens
            d.outputTokens &+= ev.outputTokens
            d.cacheWrite &+= ev.cacheWriteTokens
            d.cacheRead &+= ev.cacheReadTokens
            d.messages &+= 1
            d.addCost(cost)
            dm[bucket] = d
            daysModels[ev.dayKey] = dm

            if ev.isCacheCliff {
                let diff = (rates.inputPerM * 1e-6) - (rates.cacheReadPerM * 1e-6)
                let cCost = (ev.cliffExcessTokens > 0 && diff > 0) ? (Double(ev.cliffExcessTokens) * diff) : 0.0
                totalCliffs &+= 1
                neumaierAdd(&totalCliffCost, &totalCliffComp, cCost)
                var dc = dayCliffs[ev.dayKey] ?? (0, 0.0, 0.0)
                dc.count &+= 1
                neumaierAdd(&dc.cost, &dc.comp, cCost)
                dayCliffs[ev.dayKey] = dc
            }

            let ws = wsNameFor(ev.cwd)
            if evTokens > 0 || cost > 0 {
                let trimmed = CoreKit.trim(ev.cwd)
                if !ws.isEmpty && ws != "unknown" && ws != "~" && !trimmed.isEmpty && trimmed != "unknown" {
                    let canonical = URL(fileURLWithPath: trimmed).standardizedFileURL.path
                    wsDistinctPaths[ws, default: []].insert(canonical)
                    if AppDate.isValidDayKey(ev.dayKey) {
                        wsPathsByDay[ev.dayKey, default: [:]][ws, default: []].insert(canonical)
                    }
                }
            }
            let session = WorkspaceMission(workspace: ws, missionId: tree.root(ev.sessionId))
            var sw = sessWsTotals[session] ?? (ws, 0.0, 0.0, 0)
            neumaierAdd(&sw.cost, &sw.comp, cost)
            sw.tokens &+= evTokens
            sessWsTotals[session] = sw

            var dsMap = daySessWs[ev.dayKey] ?? [:]
            var dsw = dsMap[session] ?? (ws, 0.0, 0.0, 0)
            neumaierAdd(&dsw.cost, &dsw.comp, cost)
            dsw.tokens &+= evTokens
            dsMap[session] = dsw
            daySessWs[ev.dayKey] = dsMap
        }

        for (_, sw) in sessWsTotals where sw.tokens > 0 || (sw.cost + sw.comp) > 0 {
            var cur = wsTotals[sw.ws] ?? WsAccum()
            cur.addCost(sw.cost + sw.comp)
            cur.tokens &+= sw.tokens
            cur.sessions &+= 1
            wsTotals[sw.ws] = cur
        }
        for (dk, dsMap) in daySessWs {
            var dwMap: [String: WsAccum] = [:]
            for (_, sw) in dsMap where sw.tokens > 0 || (sw.cost + sw.comp) > 0 {
                var cur = dwMap[sw.ws] ?? WsAccum()
                cur.addCost(sw.cost + sw.comp)
                cur.tokens &+= sw.tokens
                cur.sessions &+= 1
                dwMap[sw.ws] = cur
            }
            dayWs[dk] = dwMap
        }

        var timeTriples: [NativeTimeIntervalTriple] = []
        for slot in timeSlots {
            if let ivs = index.decodeTimeOnly(at: slot), !ivs.isEmpty {
                timeTriples.append(contentsOf: ivs)
            }
        }
        let timeDays = buildTimeDays(
            timeTriples, startDayKey: startDayKey, endExclusiveDayKey: endExclusiveDayKey,
            gapMinutes: gapMinutes, timeZone: timeZone
        )

        let grandFormatted = formatBuckets(grand)
        let period = PeriodUsage(
            cost: NativeScannerLogic.safeCost(grandFormatted.unroundedCost),
            models: grandFormatted.models,
            totalMessages: grandFormatted.totalMessages,
            totalTokens: grandFormatted.totalTokens,
            cacheCliffs: totalCliffs,
            cacheCliffCost: NativeScannerLogic.safeCost(totalCliffCost + totalCliffComp),
            workspaces: formatTopWorkspaces(wsTotals)
        )

        var allDays: [DailyUsage] = []
        allDays.reserveCapacity(daysModels.count)
        for dk in daysModels.keys.sorted() where AppDate.isValidDayKey(dk) {
            let fm = formatBuckets(daysModels[dk]!)
            guard !fm.models.isEmpty else { continue }
            let dc = dayCliffs[dk]
            let dayNum = AppDate.parseDayKeyComponents(dk)?.day ?? 0
            allDays.append(DailyUsage(
                dateString: dk, day: dayNum, cost: NativeScannerLogic.safeCost(fm.unroundedCost),
                totalTokens: fm.totalTokens, models: fm.models, cacheCliffs: dc?.count ?? 0,
                cacheCliffCost: NativeScannerLogic.safeCost(dc.map { $0.cost + $0.comp } ?? 0.0),
                workspaces: formatTopWorkspaces(dayWs[dk] ?? [:])
            ))
        }

        return ExternalSourceScanReport(
            source: .codex, period: period, allDays: allDays,
            time: TimeData(gapMinutes: gapMinutes, days: timeDays), hasAnyLocalData: true,
            workspaceDistinctPathsByName: wsDistinctPaths,
            workspacePathsByDay: wsPathsByDay
        )
    }

    public static func aggregateYearTimeIntervals(
        source: AgentSource,
        entries: [ExternalParsedFileEntry],
        year: Int,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        timeZone: TimeZone = .current
    ) -> [String: DayTimeUsage] {
        guard (1970...9998).contains(year) else { return [:] }
        let triples = entries.filter { $0.source == source }.flatMap(\.time)
        return aggregateYearTimeIntervals(triples: triples, year: year, gapMinutes: gapMinutes, timeZone: timeZone)
    }

    public static func aggregateYearTimeIntervals(
        triples: [NativeTimeIntervalTriple],
        year: Int,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        timeZone: TimeZone = .current
    ) -> [String: DayTimeUsage] {
        guard (1970...9998).contains(year) else { return [:] }
        let startKey = AppDate.formatDayKey(year: year, month: 1, day: 1)
        let endKey = AppDate.formatDayKey(year: year &+ 1, month: 1, day: 1)
        return buildTimeDays(triples, startDayKey: startKey, endExclusiveDayKey: endKey, gapMinutes: gapMinutes, timeZone: timeZone)
    }

    public static func aggregateYearTime(
        source: AgentSource,
        entries: [ExternalParsedFileEntry],
        year: Int,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        timeZone: TimeZone = .current
    ) -> [String: Int] {
        aggregateYearTimeIntervals(source: source, entries: entries, year: year, gapMinutes: gapMinutes, timeZone: timeZone)
            .mapValues(\.totalSeconds)
    }

    // MARK: - Namespaced Session IDs, Drill-Down Top Sessions & Recent Missions

    public static func namespacedMissionId(source: AgentSource, rawSessionId: String) -> String {
        let cleanRaw = sanitizeRawSessionId(rawSessionId)
        return ReplayLogic.replaySessionKey(source: source, sessionId: cleanRaw)
    }

    public static func parseNamespacedMissionId(_ missionId: String) -> (source: AgentSource, rawSessionId: String)? {
        if missionId.hasPrefix("cdx:") {
            let raw = String(missionId.dropFirst(4))
            guard AGYLocator.isSafeConversationId(raw) else { return nil }
            return (.codex, raw)
        }
        if missionId.hasPrefix("cc:") {
            let raw = String(missionId.dropFirst(3))
            guard AGYLocator.isSafeConversationId(raw) else { return nil }
            return (.claudeCode, raw)
        }
        return nil
    }

    private static func sanitizeRawSessionId(_ raw: String) -> String {
        var out = String()
        out.reserveCapacity(raw.count)
        for sc in raw.unicodeScalars {
            if sc == "/" || sc == "\\" || sc.value < 0x20 || sc.value == 0x7F { continue }
            out.unicodeScalars.append(sc)
        }
        while out.hasPrefix(".") { out.removeFirst() }
        return out.replacingOccurrences(of: "..", with: "_")
    }

    public static func queryTopSessions(
        source: AgentSource,
        entries: [ExternalParsedFileEntry],
        filter: SessionDrillDownFilter,
        pricing: NativePricingCatalog = .fallback,
        homeDir: String = "",
        liveSessionIds: Set<String> = [],
        limit: Int = 5,
        timeZone: TimeZone = .current
    ) -> [SessionSummaryDigest] {
        let sourceEntries = entries.filter { $0.source == source }
        guard !sourceEntries.isEmpty else { return [] }

        let tree = CodexThreadIndex(sourceEntries)
        var metaBySid: [String: (cwd: String, title: String, firstTs: Int, lastTs: Int, subagentCount: Int, timeIvs: [NativeTimeIntervalTriple])] = [:]
        for e in sourceEntries {
            let sid = tree.root(e.sessionId)
            var cur = metaBySid[sid] ?? (e.cwd, "", Int.max, 0, 0, [])
            if cur.cwd == "unknown" && e.cwd != "unknown" { cur.cwd = e.cwd }
            if cur.title.isEmpty && !e.firstMsg.isEmpty { cur.title = e.firstMsg }
            if let f = e.firstTsEpoch, f < cur.firstTs { cur.firstTs = f }
            if let l = e.lastTsEpoch, l > cur.lastTs { cur.lastTs = l }
            if e.sessionId == sid {
                if e.cwd != "unknown" { cur.cwd = e.cwd }
                if !e.firstMsg.isEmpty { cur.title = e.firstMsg }
            }
            if e.isSubagent { cur.subagentCount &+= 1 }
            cur.timeIvs.append(contentsOf: e.time)
            metaBySid[sid] = cur
        }

        var rateCache: [String: ExternalTokenRates] = [:]
        @inline(__always) func ratesFor(_ m: String) -> ExternalTokenRates {
            if let hit = rateCache[m] { return hit }
            let r = lookupRates(for: m, source: source, pricing: pricing)
            rateCache[m] = r
            return r
        }

        struct SessAccum {
            var cost = 0.0
            var comp = 0.0
            var tokens = 0
            var bucketTokens: [ExternalModelBucket: Int] = [:]
            var minEpoch = Int.max
            var maxEpoch = 0
        }
        var accBySid: [String: SessAccum] = [:]

        switch source {
        case .codex:
            let ledger = resolveCodexLedger(entries: sourceEntries, timeZone: timeZone)
            for ev in ledger {
                let matches: Bool
                switch filter {
                case .day(let dayKey):
                    matches = (ev.dayKey == dayKey)
                case .workspace(let name, let startEpoch, let endEpoch):
                    let ws = ReplayLogic.resolveWorkspaceDisplayName(ev.cwd, homeDir: homeDir)
                    let ep = Double(ev.epochSec)
                    matches = (ws == name) && (ep >= startEpoch && ep < endEpoch)
                }
                guard matches else { continue }
                let b = ExternalModelBucket.classify(ev.model, source: .codex)
                let rates = ratesFor(ev.model)
                let cost = rates.costUSD(
                    input: ev.uncachedInputTokens, output: ev.outputTokens,
                    cacheWrite: ev.cacheWriteTokens, cacheRead: ev.cacheReadTokens
                )
                let toks = ev.uncachedInputTokens &+ ev.outputTokens &+ ev.cacheWriteTokens &+ ev.cacheReadTokens
                var acc = accBySid[tree.root(ev.sessionId)] ?? SessAccum()
                neumaierAdd(&acc.cost, &acc.comp, cost)
                acc.tokens &+= toks
                acc.bucketTokens[b, default: 0] &+= toks
                if ev.epochSec < acc.minEpoch { acc.minEpoch = ev.epochSec }
                if ev.epochSec > acc.maxEpoch { acc.maxEpoch = ev.epochSec }
                accBySid[tree.root(ev.sessionId)] = acc
            }

        case .claudeCode:
            let tzCache = ExternalDayBracketCache(timeZone: timeZone)
            let rangeBounds: (startDay: String, endDay: String, wsName: String)? = {
                switch filter {
                case .day: return nil
                case .workspace(let name, let sEp, let eEp):
                    let sd = tzCache.bracket(forEpoch: Int(floor(sEp))).dayKey
                    let ed = tzCache.bracket(forEpoch: max(Int(floor(sEp)), Int(ceil(eEp)) &- 1)).dayKey
                    return (sd, ed, name)
                }
            }()

            for e in sourceEntries {
                let ws = ReplayLogic.resolveWorkspaceDisplayName(e.cwd, homeDir: homeDir)
                if let rb = rangeBounds, ws != rb.wsName { continue }
                for (dk, inner) in e.claudeAgg {
                    switch filter {
                    case .day(let dayKey):
                        guard dk == dayKey else { continue }
                    case .workspace:
                        guard let rb = rangeBounds, dk >= rb.startDay && dk <= rb.endDay else { continue }
                    }
                    for (modelStr, s) in inner {
                        let b = ExternalModelBucket.classify(modelStr, source: .claudeCode)
                        let rates = ratesFor(modelStr)
                        let cw5m = max(0, s.cacheWrite &- s.cacheWrite1h)
                        let cost = rates.costUSD(
                            input: s.inputTokens, output: s.outputTokens,
                            cacheWrite5m: cw5m, cacheWrite1h: s.cacheWrite1h, cacheRead: s.cacheRead
                        )
                        let toks = s.inputTokens &+ s.outputTokens &+ s.cacheWrite &+ s.cacheRead
                        var acc = accBySid[e.sessionId] ?? SessAccum()
                        neumaierAdd(&acc.cost, &acc.comp, cost)
                        acc.tokens &+= toks
                        acc.bucketTokens[b, default: 0] &+= toks
                        accBySid[e.sessionId] = acc
                    }
                }
            }

        case .antigravity:
            return []
        }

        var out: [SessionSummaryDigest] = []
        out.reserveCapacity(accBySid.count)
        for (sid, acc) in accBySid where acc.tokens > 0 || (acc.cost + acc.comp) > 0 {
            let meta = metaBySid[sid]
            let nsId = namespacedMissionId(source: source, rawSessionId: sid)
            let rawTitle = meta?.title ?? ""
            let fallbackTitle = "\(source.displayName) \(sid.prefix(8))"
            let title = cleanTitleSnippet(rawTitle, homeDir: homeDir, maxLen: 64)
            let wsLabel = ReplayLogic.resolveWorkspaceDisplayName(meta?.cwd ?? "unknown", homeDir: homeDir)

            var bestBucket: ExternalModelBucket = .externalOther
            var bestTok = -1
            for b in ExternalModelBucket.allCases {
                let t = acc.bucketTokens[b] ?? 0
                if t > bestTok { bestTok = t; bestBucket = b }
            }

            let startSec: Double = {
                if acc.minEpoch < Int.max { return Double(acc.minEpoch) }
                if let f = meta?.firstTs, f < Int.max { return Double(f) }
                return 0
            }()
            let durSec: Double = {
                if let ivs = meta?.timeIvs, !ivs.isEmpty {
                    let merged = mergeTimeTriples(ivs, gapSeconds: NativeScannerLogic.defaultGapMinutes * 60)
                    let active = merged.reduce(0) { $0 + max(0, $1.endEpoch - $1.startEpoch) }
                    if active > 0 { return Double(active) }
                }
                if acc.maxEpoch >= acc.minEpoch && acc.minEpoch < Int.max {
                    return Double(acc.maxEpoch - acc.minEpoch)
                }
                if let m = meta, m.lastTs >= m.firstTs && m.firstTs < Int.max {
                    return Double(m.lastTs - m.firstTs)
                }
                return 0
            }()

            out.append(SessionSummaryDigest(
                id: nsId,
                title: title.isEmpty ? fallbackTitle : title,
                workspaceLabel: wsLabel,
                topology: (meta?.subagentCount ?? 0) > 0 ? .subagentTree : .solo,
                dominantModel: bestBucket.fallbackModelClass,
                durationSec: durSec,
                costUSD: NativeScannerLogic.safeCost(acc.cost + acc.comp),
                totalTokens: acc.tokens,
                startedAt: startSec,
                isPlayable: true,
                isLive: liveSessionIds.contains(nsId),
                source: source
            ))
        }

        out.sort {
            if $0.costUSD != $1.costUSD { return $0.costUSD > $1.costUSD }
            if $0.totalTokens != $1.totalTokens { return $0.totalTokens > $1.totalTokens }
            if $0.startedAt != $1.startedAt { return $0.startedAt > $1.startedAt }
            return $0.id < $1.id
        }
        return Array(out.prefix(max(1, limit)))
    }

    public static func queryTopSessionsFromMappedCache(
        source: AgentSource,
        index: ExternalMappedCacheIndex,
        targetSlots: [Int],
        filter: SessionDrillDownFilter,
        pricing: NativePricingCatalog = .fallback,
        homeDir: String = "",
        liveSessionIds: Set<String> = [],
        limit: Int = 5,
        timeZone: TimeZone = .current
    ) -> [SessionSummaryDigest] {
        guard !targetSlots.isEmpty else { return [] }
        if source != .codex {
            let entries = targetSlots.compactMap { index.decodeFullEntry(at: $0) }
            return queryTopSessions(
                source: source, entries: entries, filter: filter, pricing: pricing,
                homeDir: homeDir, liveSessionIds: liveSessionIds, limit: limit, timeZone: timeZone
            )
        }

        var rateCache: [String: ExternalTokenRates] = [:]
        @inline(__always) func ratesFor(_ m: String) -> ExternalTokenRates {
            if let hit = rateCache[m] { return hit }
            let r = lookupRates(for: m, source: .codex, pricing: pricing)
            if rateCache.count < 256 { rateCache[m] = r }
            return r
        }

        struct SessAccum {
            var cost = 0.0
            var comp = 0.0
            var tokens = 0
            var bucketTokens: [ExternalModelBucket: Int] = [:]
            var minEpoch = Int.max
            var maxEpoch = 0
        }
        var accBySid: [String: SessAccum] = [:]
        var wsNameCache: [String: String] = [:]

        let tree = CodexThreadIndex(index.headers.indices.map { index.decodeHeaderOnly(at: $0) })
        streamCodexLedgerFromMapped(index: index, slots: targetSlots, timeZone: timeZone) { ev in
            let matches: Bool
            switch filter {
            case .day(let dayKey):
                matches = (ev.dayKey == dayKey)
            case .workspace(let name, let startEpoch, let endEpoch):
                let ws: String
                if let hit = wsNameCache[ev.cwd] {
                    ws = hit
                } else {
                    let resolved = ReplayLogic.resolveWorkspaceDisplayName(ev.cwd, homeDir: homeDir)
                    wsNameCache[ev.cwd] = resolved
                    ws = resolved
                }
                let ep = Double(ev.epochSec)
                matches = (ws == name) && (ep >= startEpoch && ep < endEpoch)
            }
            guard matches else { return }
            let b = ExternalModelBucket.classify(ev.model, source: .codex)
            let rates = ratesFor(ev.model)
            let cost = rates.costUSD(
                input: ev.uncachedInputTokens, output: ev.outputTokens,
                cacheWrite: ev.cacheWriteTokens, cacheRead: ev.cacheReadTokens
            )
            let toks = ev.uncachedInputTokens &+ ev.outputTokens &+ ev.cacheWriteTokens &+ ev.cacheReadTokens
            var acc = accBySid[tree.root(ev.sessionId)] ?? SessAccum()
            neumaierAdd(&acc.cost, &acc.comp, cost)
            acc.tokens &+= toks
            acc.bucketTokens[b, default: 0] &+= toks
            if ev.epochSec < acc.minEpoch { acc.minEpoch = ev.epochSec }
            if ev.epochSec > acc.maxEpoch { acc.maxEpoch = ev.epochSec }
            accBySid[tree.root(ev.sessionId)] = acc
        }

        guard !accBySid.isEmpty else { return [] }

        var metaBySid: [String: (cwd: String, title: String, firstTs: Int, lastTs: Int, subagentCount: Int, slots: [Int])] = [:]
        let sortedSlots = targetSlots.sorted { index.headers[$0].path < index.headers[$1].path }
        for slot in sortedSlots {
            let h = index.headers[slot]
            let sid = tree.root(h.sessionId)
            guard h.source == .codex, accBySid[sid] != nil else { continue }
            var cur = metaBySid[sid] ?? (h.cwd, "", Int.max, 0, 0, [])
            if cur.cwd == "unknown" && h.cwd != "unknown" { cur.cwd = h.cwd }
            if cur.title.isEmpty && !h.firstMsg.isEmpty { cur.title = h.firstMsg }
            if let f = h.firstTsEpoch, f < cur.firstTs { cur.firstTs = f }
            if let l = h.lastTsEpoch, l > cur.lastTs { cur.lastTs = l }
            if h.sessionId == sid {
                if h.cwd != "unknown" { cur.cwd = h.cwd }
                if !h.firstMsg.isEmpty { cur.title = h.firstMsg }
            }
            if h.isSubagent { cur.subagentCount &+= 1 }
            cur.slots.append(slot)
            metaBySid[sid] = cur
        }

        let sortedSids = accBySid.keys.filter {
            let a = accBySid[$0]!
            return a.tokens > 0 || (a.cost + a.comp) > 0
        }

        var out: [SessionSummaryDigest] = []
        out.reserveCapacity(sortedSids.count)
        for sid in sortedSids {
            let acc = accBySid[sid]!
            let meta = metaBySid[sid]
            let nsId = namespacedMissionId(source: .codex, rawSessionId: sid)
            let rawTitle = meta?.title ?? ""
            let fallbackTitle = "\(AgentSource.codex.displayName) \(sid.prefix(8))"
            let title = cleanTitleSnippet(rawTitle, homeDir: homeDir, maxLen: 64)
            let wsLabel = ReplayLogic.resolveWorkspaceDisplayName(meta?.cwd ?? "unknown", homeDir: homeDir)

            var bestBucket: ExternalModelBucket = .externalOther
            var bestTok = -1
            for b in ExternalModelBucket.allCases {
                let t = acc.bucketTokens[b] ?? 0
                if t > bestTok { bestTok = t; bestBucket = b }
            }

            let startSec: Double = {
                if acc.minEpoch < Int.max { return Double(acc.minEpoch) }
                if let f = meta?.firstTs, f < Int.max { return Double(f) }
                return 0
            }()
            let durSec: Double = {
                if let slots = meta?.slots, !slots.isEmpty {
                    var ivs: [NativeTimeIntervalTriple] = []
                    for sl in slots {
                        if let t = index.decodeTimeOnly(at: sl), !t.isEmpty { ivs.append(contentsOf: t) }
                    }
                    if !ivs.isEmpty {
                        let merged = mergeTimeTriples(ivs, gapSeconds: NativeScannerLogic.defaultGapMinutes * 60)
                        let active = merged.reduce(0) { $0 + max(0, $1.endEpoch - $1.startEpoch) }
                        if active > 0 { return Double(active) }
                    }
                }
                if acc.maxEpoch >= acc.minEpoch && acc.minEpoch < Int.max {
                    return Double(acc.maxEpoch - acc.minEpoch)
                }
                if let m = meta, m.lastTs >= m.firstTs && m.firstTs < Int.max {
                    return Double(m.lastTs - m.firstTs)
                }
                return 0
            }()

            out.append(SessionSummaryDigest(
                id: nsId,
                title: title.isEmpty ? fallbackTitle : title,
                workspaceLabel: wsLabel,
                topology: (meta?.subagentCount ?? 0) > 0 ? .subagentTree : .solo,
                dominantModel: bestBucket.fallbackModelClass,
                durationSec: durSec,
                costUSD: NativeScannerLogic.safeCost(acc.cost + acc.comp),
                totalTokens: acc.tokens,
                startedAt: startSec,
                isPlayable: true,
                isLive: liveSessionIds.contains(nsId),
                source: .codex
            ))
        }

        out.sort {
            if $0.costUSD != $1.costUSD { return $0.costUSD > $1.costUSD }
            if $0.totalTokens != $1.totalTokens { return $0.totalTokens > $1.totalTokens }
            if $0.startedAt != $1.startedAt { return $0.startedAt > $1.startedAt }
            return $0.id < $1.id
        }
        return Array(out.prefix(max(1, limit)))
    }

    public static func listRecentMissions(
        source: AgentSource,
        entries: [ExternalParsedFileEntry],
        homeDir: String = "",
        liveSessionIds: Set<String> = [],
        limit: Int = 30
    ) -> [ReplayMissionSummary] {
        let sourceEntries = entries.filter { $0.source == source }
        guard !sourceEntries.isEmpty else { return [] }

        let tree = CodexThreadIndex(sourceEntries)
        var childIds = Set<String>()
        var liveRoots = Set<String>()
        // The lightweight Codex index counts unique responses. Loaded timelines also
        // include user and tool steps. Episodes remain a presentation-only fold.
        let hasEvents = source == .codex && sourceEntries.contains { !$0.codexEvents.isEmpty }
        var responses: [String: Int] = [:]
        if hasEvents {
            for event in resolveCodexLedger(entries: sourceEntries) {
                responses[tree.root(event.sessionId), default: 0] += 1
            }
        }
        var bySid: [String: (cwd: String, title: String, startTs: Double, lastTs: Double, steps: Int, subagents: Int)] = [:]
        for e in sourceEntries {
            let mtimeSec = Double(e.mtimeNs) * 1e-9
            let start = e.firstTsEpoch.map(Double.init) ?? mtimeSec
            let end = e.lastTsEpoch.map(Double.init) ?? mtimeSec
            let sid = tree.root(e.sessionId)
            var cur = bySid[sid] ?? (e.cwd, "", start, end, 0, 0)
            if source == .codex, e.sessionId == sid {
                if e.cwd != "unknown" { cur.cwd = e.cwd }
                if !e.firstMsg.isEmpty { cur.title = e.firstMsg }
            }
            if liveSessionIds.contains(namespacedMissionId(source: source, rawSessionId: e.sessionId)) {
                liveRoots.insert(sid)
            }
            if cur.cwd == "unknown" && e.cwd != "unknown" { cur.cwd = e.cwd }
            if cur.title.isEmpty && !e.firstMsg.isEmpty { cur.title = e.firstMsg }
            if start > 0 && (cur.startTs == 0 || start < cur.startTs) { cur.startTs = start }
            if end > cur.lastTs { cur.lastTs = end }
            cur.steps &+= e.stepCount
            if source == .codex {
                if sid != e.sessionId, childIds.insert(e.sessionId).inserted { cur.subagents += 1 }
            } else if e.isSubagent { cur.subagents += 1 }
            bySid[sid] = cur
        }

        var out: [ReplayMissionSummary] = []
        out.reserveCapacity(bySid.count)
        for (sid, m) in bySid where m.lastTs > 0 {
            let nsId = namespacedMissionId(source: source, rawSessionId: sid)
            let cleaned = cleanTitleSnippet(m.title, homeDir: homeDir, maxLen: 64)
            let title = cleaned.isEmpty ? "\(source.displayName) \(sid.prefix(8))" : cleaned
            let wsLabel = ReplayLogic.resolveWorkspaceDisplayName(m.cwd, homeDir: homeDir)
            out.append(ReplayMissionSummary(
                id: nsId,
                title: title,
                workspaceLabel: wsLabel,
                topology: m.subagents > 0 ? .subagentTree : .solo,
                startedAt: m.startTs,
                lastActiveAt: m.lastTs,
                durationSec: max(0, m.lastTs - m.startTs),
                trackCount: 1 + m.subagents,
                stepCount: hasEvents ? (responses[sid] ?? 0) : (source == .codex ? m.steps : max(1, m.steps)),
                isLive: liveRoots.contains(sid),
                source: source
            ))
        }
        out.sort {
            if $0.lastActiveAt != $1.lastActiveAt { return $0.lastActiveAt > $1.lastActiveAt }
            return $0.id < $1.id
        }
        return Array(out.prefix(max(1, limit)))
    }

    // MARK: - On-Demand External Black Box Replay Parsers (Privacy-Sanitized)

    private static let claudeEditTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit", "edit_file", "write_file"]
    private static let claudeReadTools: Set<String> = ["Read", "Glob", "Grep", "LS", "read_file", "view_file"]

    private static func forEachJSONLObject(_ data: Data, maxLineBytes: Int = .max, _ body: ([String: Any]) -> Void) {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let total = raw.count
            var lineStart = 0
            while lineStart < total {
                var lineEnd = total
                if let nl = memchr(base.advanced(by: lineStart), 0x0A, total &- lineStart) {
                    lineEnd = UnsafePointer(nl.assumingMemoryBound(to: UInt8.self)) - base
                }
                var s = lineStart
                var e = lineEnd
                lineStart = lineEnd &+ 1
                while s < e && base[s] <= 0x20 { s &+= 1 }
                while e > s && base[e &- 1] <= 0x20 { e &-= 1 }
                if e > s && e - s <= maxLineBytes && base[s] == 0x7B && base[e &- 1] == 0x7D {
                    let slice = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base.advanced(by: s)), count: e &- s, deallocator: .none)
                    autoreleasepool {
                        if let obj = CoreKit.jsonDict(slice) { body(obj) }
                    }
                }
            }
        }
    }

    private static func appendUniqueSanitized(_ value: String?, to array: inout [String], seen: inout Set<String>, limit: Int) {
        guard let v = value, !v.isEmpty, array.count < limit, seen.insert(v).inserted else { return }
        array.append(v)
    }

    public static func parseCodexReplaySteps(
        data: Data,
        workspacePath: String? = nil,
        homeDir: String? = nil
    ) -> (steps: [ReplayRawStep], cwd: String, title: String) {
        let entry = parseCodexData(data, homeDir: homeDir)
        let steps = codexReplaySteps(entries: [entry], workspacePath: workspacePath, homeDir: homeDir) { _ in data }
        return (steps[entry.sessionId] ?? [], workspacePath ?? entry.cwd, entry.firstMsg)
    }

    /// Read one mapped rollout at a time. Only compact ledger rows and sanitized
    /// operations survive a file boundary. All tracks share one response-ID set.
    public static func codexReplaySteps(
        entries: [ExternalParsedFileEntry], workspacePath: String? = nil, homeDir: String? = nil,
        read: (ExternalParsedFileEntry) -> Data?
    ) -> [String: [ReplayRawStep]] {
        var files: [ExternalParsedFileEntry] = []
        var operations: [String: [ReplayRawStep]] = [:]
        for entry in entries.sorted(by: { $0.path < $1.path }) where entry.source == .codex {
            guard let data = read(entry) else { continue }
            let file = entry.codexEvents.isEmpty ? parseCodexData(data, path: entry.path, homeDir: homeDir) : entry
            files.append(file)
            let cwd = workspacePath ?? (file.cwd == "unknown" ? nil : file.cwd)
            operations[file.sessionId, default: []].append(contentsOf: codexOperations(data, workspacePath: cwd, homeDir: homeDir))
        }
        var result: [String: [ReplayRawStep]] = [:]
        for (id, steps) in operations {
            var starts: [UInt64: Int] = [:]
            var unique = Set<ReplayRawStep>()
            var paired: [ReplayRawStep] = []
            for var step in steps.sorted(by: { $0.timestamp < $1.timestamp }) {
                if step.type == "CALL_OUTPUT" {
                    if let key = step.callKey, let index = starts.removeValue(forKey: key) {
                        paired[index].status = "DONE"
                        paired[index].toolSec = max(0, step.timestamp - paired[index].timestamp)
                    }
                    continue
                }
                // The local step ordinal distinguishes identical sibling operations.
                guard unique.insert(step).inserted else { continue }
                if step.type == "TOOL_CALL", let key = step.callKey {
                    if starts[key] != nil { continue }
                    starts[key] = paired.count
                }
                step.stepIndex = paired.count
                paired.append(step)
            }
            result[id] = paired
        }
        for ev in resolveCodexLedger(entries: files) {
            var step = ReplayRawStep(
                stepIndex: result[ev.sessionId]?.count ?? 0,
                timestamp: Double(ev.epochSec) + Double(ev.microsec) / 1_000_000,
                type: "PLANNER_RESPONSE", status: "DONE", model: ev.model,
                inputTokens: ev.uncachedInputTokens, cacheReadTokens: ev.cacheReadTokens,
                cacheWriteTokens: ev.cacheWriteTokens, outputTokens: ev.outputTokens,
                thinkingTokens: ev.reasoningOutputTokens, responseTokens: ev.outputTokens - ev.reasoningOutputTokens
            )
            step.responseKey = ev.responseKey
            result[ev.sessionId, default: []].append(step)
        }
        return result.mapValues { steps in
            var sorted = steps.sorted { $0.timestamp < $1.timestamp }
            for i in sorted.indices { sorted[i].stepIndex = i }
            return sorted
        }
    }

    private static func codexOperations(_ data: Data, workspacePath: String?, homeDir: String?) -> [ReplayRawStep] {
        var steps: [ReplayRawStep] = []
        var cwd = workspacePath ?? ""
        var currentModel: String?
        var stepIdx = 0

        // Bound Foundation's JSON object allocations for large image/world-state
        // payloads. The byte ledger above scans every line without this display cap.
        forEachJSONLObject(data, maxLineBytes: 4 * 1024 * 1024) { obj in
            guard let type = obj["type"] as? String, let pl = obj["payload"] as? [String: Any] else { return }
            if type == "session_meta" {
                return
            }
            guard let tsStr = obj["timestamp"] as? String,
                  let ts = AppDate.parseISO8601(tsStr)?.timeIntervalSince1970, ts > 0 else { return }
            let effWorkspace = cwd.isEmpty ? workspacePath : cwd

            switch type {
            case "turn_context":
                if let m = CoreKit.nonEmpty(pl["model"] as? String) { currentModel = m }
                if let c = CoreKit.nonEmpty(pl["cwd"] as? String) { cwd = c }

            case "event_msg":
                guard let et = pl["type"] as? String else { return }
                switch et {
                case "user_message":
                    steps.append(ReplayRawStep(stepIndex: stepIdx, timestamp: ts, type: "USER_INPUT", status: "DONE"))
                    stepIdx += 1

                case "item_completed":
                    guard let item = pl["item"] as? [String: Any], let itype = item["type"] as? String else { return }
                    let key = CoreKit.nonEmptyStr(item, "call_id", "callId")
                        ?? CoreKit.nonEmptyStr(pl, "call_id", "callId") ?? CoreKit.nonEmpty(item["id"] as? String)
                    let before = steps.count
                    defer {
                        if steps.count > before, let key { steps[before].callKey = nonZeroHash64(key) }
                    }
                    switch itype {
                    case "UserMessage":
                        steps.append(ReplayRawStep(stepIndex: stepIdx, timestamp: ts, type: "USER_INPUT", status: "DONE"))
                        stepIdx += 1

                    case "CommandExecution":
                        var cmds: [String] = []
                        var seen = Set<String>()
                        if let parsedCmds = item["parsed_cmd"] as? [[String: Any]] {
                            for pc in parsedCmds {
                                if let rawCmd = pc["cmd"] as? String {
                                    appendUniqueSanitized(ReplayLogic.sanitizeCommandHead(rawCmd), to: &cmds, seen: &seen, limit: 8)
                                }
                            }
                        }
                        if cmds.isEmpty {
                            if let arr = item["command"] as? [String], !arr.isEmpty {
                                let joined = arr.count >= 3 && (arr[0].hasSuffix("sh") || arr[0].hasSuffix("zsh") || arr[0].hasSuffix("bash")) && arr[1] == "-lc"
                                    ? arr[2] : arr.joined(separator: " ")
                                appendUniqueSanitized(ReplayLogic.sanitizeCommandHead(joined), to: &cmds, seen: &seen, limit: 8)
                            } else if let str = item["command"] as? String {
                                appendUniqueSanitized(ReplayLogic.sanitizeCommandHead(str), to: &cmds, seen: &seen, limit: 8)
                            }
                        }
                        let exitCode = (item["exit_code"] ?? item["exitCode"]) as? Int
                        let nonzero = (exitCode ?? 0) != 0
                        if nonzero, let exitCode {
                            let head = cmds.first ?? "run_command"
                            if cmds.isEmpty { cmds.append(head) }
                            cmds[0] = "\(head) · exit \(exitCode)"
                        }
                        var dur = 0.0
                        if let d = item["duration"] as? [String: Any] {
                            dur = Double(max(0, d["secs"] as? Int ?? 0)) + Double(max(0, d["nanos"] as? Int ?? 0)) * 1e-9
                        }
                        steps.append(ReplayRawStep(
                            stepIndex: stepIdx, timestamp: ts, type: "GENERIC", status: nonzero ? "NONZERO_EXIT" : "DONE",
                            model: currentModel, toolNames: ["run_command"], toolSec: dur, commands: cmds
                        ))
                        steps[steps.count - 1].commandExitCode = exitCode
                        stepIdx += 1

                    case "FileChange":
                        var edited: [String] = []
                        var seen = Set<String>()
                        let changes = item["changes"] as? [String: Any]
                        let rows = item["changes"] as? [[String: Any]] ?? []
                        let paths = changes?.keys.sorted() ?? rows.compactMap { CoreKit.nonEmptyStr($0, "path", "file_path") }
                        for rawPath in paths {
                            appendUniqueSanitized(ReplayLogic.sanitizeFilePath(rawPath, workspacePath: effWorkspace, homeDir: homeDir), to: &edited, seen: &seen, limit: 12)
                        }
                        steps.append(ReplayRawStep(
                            stepIndex: stepIdx, timestamp: ts, type: "GENERIC", status: "DONE",
                            model: currentModel, toolNames: ["edit_file"], editedFiles: edited
                        ))
                        stepIdx += 1

                    case "SubAgentActivity", "ImageView", "Extension":
                        // Allowlisted summaries only. Exclude prompts, extension data,
                        // image URLs, world_state, and encrypted reasoning.
                        let tool = itype == "SubAgentActivity" ? "subagent_activity" : (itype == "ImageView" ? "view_image" : "extension")
                        steps.append(ReplayRawStep(stepIndex: stepIdx, timestamp: ts, type: "GENERIC",
                            status: "DONE", model: currentModel, toolNames: [tool]))
                        stepIdx += 1

                    case "McpToolCall":
                        let toolName = CoreKit.nonEmpty(item["tool"] as? String) ?? CoreKit.nonEmpty(item["server"] as? String) ?? "mcp_tool"
                        let isErr = (item["result"] as? [String: Any])?["isError"] as? Bool ?? false
                        steps.append(ReplayRawStep(
                            stepIndex: stepIdx, timestamp: ts, type: "GENERIC", status: isErr ? "ERROR" : "DONE",
                            model: currentModel, toolNames: [toolName], hasErrorDetails: isErr,
                            errorCategory: isErr ? "STEP_ERROR" : nil
                        ))
                        stepIdx += 1

                    default:
                        break
                    }

                case "turn_aborted", "turn_failed", "task_failed", "error":
                    let reason = CoreKit.nonEmptyStr(pl, "reason", "message", "error")
                    steps.append(ReplayRawStep(
                        stepIndex: stepIdx, timestamp: ts, type: "ERROR_MESSAGE", status: "ERROR",
                        model: currentModel, hasErrorDetails: true,
                        errorCategory: ReplayLogic.sanitizeErrorCategory(reason) ?? "STEP_ERROR"
                    ))
                    stepIdx += 1

                case "exec_approval_request", "apply_patch_approval_request":
                    let gate = et == "exec_approval_request" ? "run_command" : "apply_patch"
                    steps.append(ReplayRawStep(
                        stepIndex: stepIdx, timestamp: ts, type: "GENERIC", status: "WAITING",
                        model: currentModel, toolNames: [gate], gateToolName: gate
                    ))
                    stepIdx += 1

                default:
                    break
                }

            case "response_item":
                guard let rt = pl["type"] as? String else { return }
                let key = CoreKit.nonEmpty(pl["call_id"] as? String).map { nonZeroHash64($0) }
                if rt == "function_call_output" || rt == "custom_tool_call_output" {
                    guard let key else { return }
                    var output = ReplayRawStep(stepIndex: stepIdx, timestamp: ts, type: "CALL_OUTPUT", status: "DONE")
                    output.callKey = key
                    steps.append(output)
                    stepIdx += 1
                } else if rt == "function_call" || rt == "custom_tool_call" {
                    guard let name = CoreKit.nonEmpty(pl["name"] as? String) else { return }
                    var cmds: [String] = [], edited: [String] = [], read: [String] = []
                    var seenC = Set<String>(), seenE = Set<String>(), seenR = Set<String>()
                    let argsDict: [String: Any]? = {
                        if let d = pl["arguments"] as? [String: Any] { return d }
                        if let s = pl["arguments"] as? String { return CoreKit.jsonDict(s) }
                        if let d = pl["input"] as? [String: Any] { return d }
                        if let s = pl["input"] as? String { return CoreKit.jsonDict(s) }
                        return nil
                    }()
                    if name == "exec" || name == "shell" || name == "shell_command" || name == "exec_command" {
                        if let rawCmd = CoreKit.nonEmptyStr(argsDict, "cmd", "command", "command_line") {
                            appendUniqueSanitized(ReplayLogic.sanitizeCommandHead(rawCmd), to: &cmds, seen: &seenC, limit: 8)
                        } else if let arr = argsDict?["command"] as? [String], !arr.isEmpty {
                            appendUniqueSanitized(ReplayLogic.sanitizeCommandHead(arr.joined(separator: " ")), to: &cmds, seen: &seenC, limit: 8)
                        }
                    } else if name == "apply_patch" || name == "write_file" || name == "edit_file" {
                        if let p = CoreKit.nonEmptyStr(argsDict, "path", "file_path", "target_file") {
                            appendUniqueSanitized(ReplayLogic.sanitizeFilePath(p, workspacePath: effWorkspace, homeDir: homeDir), to: &edited, seen: &seenE, limit: 12)
                        }
                    } else if name == "read_file" || name == "view_file" {
                        if let p = CoreKit.nonEmptyStr(argsDict, "path", "file_path") {
                            appendUniqueSanitized(ReplayLogic.sanitizeFilePath(p, workspacePath: effWorkspace, homeDir: homeDir), to: &read, seen: &seenR, limit: 12)
                        }
                    }
                    steps.append(ReplayRawStep(
                        stepIndex: stepIdx, timestamp: ts, type: "TOOL_CALL", status: key == nil ? "DONE" : "RUNNING",
                        model: currentModel, toolNames: [name],
                        editedFiles: edited, readFiles: read, commands: cmds
                    ))
                    steps[steps.count - 1].callKey = key
                    stepIdx += 1
                }

            default:
                break
            }
        }
        return steps
    }

    public static func parseClaudeReplaySteps(
        data: Data,
        workspacePath: String? = nil,
        homeDir: String? = nil
    ) -> (steps: [ReplayRawStep], cwd: String, title: String) {
        var steps: [ReplayRawStep] = []
        var cwd = workspacePath ?? ""
        var title = ""
        var stepIdx = 0
        var seenMsgIdx: [String: Int] = [:]

        forEachJSONLObject(data) { obj in
            if cwd.isEmpty, let c = CoreKit.nonEmpty(obj["cwd"] as? String) { cwd = c }
            guard let tsStr = obj["timestamp"] as? String,
                  let ts = AppDate.parseISO8601(tsStr)?.timeIntervalSince1970, ts > 0,
                  let type = obj["type"] as? String else { return }
            let effWorkspace = cwd.isEmpty ? workspacePath : cwd

            if type == "user" {
                var hasErrResult = false
                var errHint: String? = nil
                if let msg = obj["message"] as? [String: Any] {
                    if let content = msg["content"] as? String {
                        if title.isEmpty && !isCodexBoilerplateText(content) {
                            title = cleanTitleSnippet(content, homeDir: homeDir, maxLen: 64)
                        }
                    } else if let blocks = msg["content"] as? [[String: Any]] {
                        for b in blocks {
                            let bt = b["type"] as? String
                            if bt == "text", title.isEmpty, let txt = b["text"] as? String, !isCodexBoilerplateText(txt) {
                                title = cleanTitleSnippet(txt, homeDir: homeDir, maxLen: 64)
                            } else if bt == "tool_result", (b["is_error"] as? Bool) == true {
                                hasErrResult = true
                                errHint = b["content"] as? String
                            }
                        }
                    }
                }
                if hasErrResult {
                    steps.append(ReplayRawStep(
                        stepIndex: stepIdx, timestamp: ts, type: "ERROR_MESSAGE", status: "ERROR",
                        hasErrorDetails: true, errorCategory: ReplayLogic.sanitizeErrorCategory(errHint) ?? "STEP_ERROR"
                    ))
                } else {
                    steps.append(ReplayRawStep(stepIndex: stepIdx, timestamp: ts, type: "USER_INPUT", status: "DONE"))
                }
                stepIdx += 1
            } else if type == "assistant", let msg = obj["message"] as? [String: Any] {
                let model = CoreKit.nonEmpty(msg["model"] as? String)
                let usage = msg["usage"] as? [String: Any]
                let inp = max(0, usage?["input_tokens"] as? Int ?? 0)
                let out = max(0, usage?["output_tokens"] as? Int ?? 0)
                let cr = max(0, usage?["cache_read_input_tokens"] as? Int ?? 0)
                let ccDetail = usage?["cache_creation"] as? [String: Any]
                let cw1h = max(0, ccDetail?["ephemeral_1h_input_tokens"] as? Int ?? 0)
                let cw5m = max(0, ccDetail?["ephemeral_5m_input_tokens"] as? Int ?? 0)
                let cw = max(max(0, usage?["cache_creation_input_tokens"] as? Int ?? 0), cw5m + cw1h)

                var tools: [String] = [], edited: [String] = [], read: [String] = [], cmds: [String] = [], subTargets: [String] = []
                var seenE = Set<String>(), seenR = Set<String>(), seenC = Set<String>()
                if let blocks = msg["content"] as? [[String: Any]] {
                    for b in blocks where (b["type"] as? String) == "tool_use" {
                        guard let name = CoreKit.nonEmpty(b["name"] as? String) else { continue }
                        tools.append(name)
                        let input = b["input"] as? [String: Any]
                        if claudeEditTools.contains(name),
                           let p = CoreKit.nonEmptyStr(input, "file_path", "path", "notebook_path") {
                            appendUniqueSanitized(ReplayLogic.sanitizeFilePath(p, workspacePath: effWorkspace, homeDir: homeDir), to: &edited, seen: &seenE, limit: 12)
                        } else if claudeReadTools.contains(name),
                                  let p = CoreKit.nonEmptyStr(input, "file_path", "path") {
                            appendUniqueSanitized(ReplayLogic.sanitizeFilePath(p, workspacePath: effWorkspace, homeDir: homeDir), to: &read, seen: &seenR, limit: 12)
                        } else if name == "Bash", let cmd = CoreKit.nonEmptyStr(input, "command", "cmd") {
                            appendUniqueSanitized(ReplayLogic.sanitizeCommandHead(cmd), to: &cmds, seen: &seenC, limit: 8)
                        } else if name == "Task" || name == "Agent",
                                  let sub = CoreKit.nonEmptyStr(input, "subagent_type", "description", "name") {
                            subTargets.append(sub)
                        }
                    }
                }

                let dedupKey: String? = CoreKit.nonEmpty(msg["id"] as? String)
                    ?? CoreKit.nonEmpty(obj["requestId"] as? String).map { "req:\($0)" }

                if let key = dedupKey, let idx = seenMsgIdx[key] {
                    let prev = steps[idx]
                    steps[idx] = ReplayRawStep(
                        stepIndex: prev.stepIndex,
                        timestamp: prev.timestamp,
                        type: prev.type,
                        status: prev.status,
                        model: prev.model ?? model,
                        inputTokens: max(prev.inputTokens, inp),
                        cacheReadTokens: max(prev.cacheReadTokens, cr),
                        cacheWriteTokens: max(prev.cacheWriteTokens, cw),
                        outputTokens: max(prev.outputTokens, out),
                        toolNames: prev.toolNames + tools,
                        subagentTargets: prev.subagentTargets + subTargets,
                        editedFiles: Array(Set(prev.editedFiles + edited)).sorted(),
                        readFiles: Array(Set(prev.readFiles + read)).sorted(),
                        commands: Array(Set(prev.commands + cmds)).sorted()
                    )
                } else {
                    if let key = dedupKey { seenMsgIdx[key] = steps.count }
                    steps.append(ReplayRawStep(
                        stepIndex: stepIdx, timestamp: ts, type: "PLANNER_RESPONSE", status: "DONE", model: model,
                        inputTokens: inp, cacheReadTokens: cr, cacheWriteTokens: cw, outputTokens: out,
                        toolNames: tools, subagentTargets: subTargets,
                        editedFiles: edited, readFiles: read, commands: cmds
                    ))
                    stepIdx += 1
                }
            }
        }
        return (steps, cwd, title)
    }

    public static func buildExternalTimeline(
        source: AgentSource,
        missionId: String,
        title: String,
        workspacePath: String,
        homeDir: String,
        steps: [ReplayRawStep],
        children: [ReplayChildInput] = [],
        pricing: NativePricingCatalog = .fallback
    ) -> ReplayTimeline? {
        guard !steps.isEmpty || children.contains(where: { !$0.steps.isEmpty }) else { return nil }
        let wsLabel = ReplayLogic.resolveWorkspaceDisplayName(workspacePath, homeDir: homeDir)
        let cleanTitle = cleanTitleSnippet(title, homeDir: homeDir, maxLen: 64)
        let meta = ReplayMissionMeta(
            conversationId: missionId,
            title: cleanTitle.isEmpty ? "\(source.displayName) \(missionId.prefix(12))" : cleanTitle,
            workspaceLabel: wsLabel
        )
        return ReplayLogic.buildTimeline(meta: meta, rootSteps: steps, children: children, boardEvents: [],
                                         source: source, pricing: pricing)
    }

    // MARK: - Separate Binary Cache Codec ("AGYX" v1)

    fileprivate struct StringInternPool {
        var indexByString: [String: Int] = [:]
        var strings: [String] = []
        mutating func intern(_ s: String) -> Int {
            if let id = indexByString[s] { return id }
            let id = strings.count
            strings.append(s)
            indexByString[s] = id
            return id
        }
    }

    fileprivate struct BinaryWriter {
        var bytes: [UInt8] = []
        init(capacity: Int = 4096) { bytes.reserveCapacity(capacity) }
        mutating func writeUInt8(_ v: UInt8) { bytes.append(v) }
        mutating func writeBool(_ b: Bool) { bytes.append(b ? 1 : 0) }
        mutating func writeUInt32LE(_ v: UInt32) {
            bytes.append(UInt8(truncatingIfNeeded: v))
            bytes.append(UInt8(truncatingIfNeeded: v >> 8))
            bytes.append(UInt8(truncatingIfNeeded: v >> 16))
            bytes.append(UInt8(truncatingIfNeeded: v >> 24))
        }
        mutating func writeUInt64LE(_ v: UInt64) {
            for shift in stride(from: 0, to: 64, by: 8) {
                bytes.append(UInt8(truncatingIfNeeded: v >> shift))
            }
        }
        mutating func writeInt64LE(_ v: Int64) { writeUInt64LE(UInt64(bitPattern: v)) }
        mutating func writeVarint(_ v: UInt64) {
            var x = v
            while true {
                let b = UInt8(x & 0x7F)
                x >>= 7
                if x != 0 { bytes.append(b | 0x80) } else { bytes.append(b); break }
            }
        }
        mutating func writeNonNegInt(_ v: Int) { writeVarint(UInt64(max(0, v))) }
        mutating func writeString(_ s: String) {
            let utf8 = s.utf8
            writeVarint(UInt64(utf8.count))
            bytes.append(contentsOf: utf8)
        }
        mutating func writeInterned(_ s: String, pool: inout StringInternPool) { writeVarint(UInt64(pool.intern(s))) }
        mutating func writeOptionalInterned(_ s: String?, pool: inout StringInternPool) {
            if let s = s { writeUInt8(1); writeInterned(s, pool: &pool) } else { writeUInt8(0) }
        }
        mutating func writeOptionalString(_ s: String?) {
            if let s = s { writeUInt8(1); writeString(s) } else { writeUInt8(0) }
        }
        mutating func writeOptionalEpoch(_ ep: Int?) {
            if let ep = ep { writeUInt8(1); writeInt64LE(Int64(ep)) } else { writeUInt8(0) }
        }
        mutating func writeCodexCounts(_ u: CodexUsageCounts) {
            writeNonNegInt(u.inputTokens)
            writeNonNegInt(u.cachedInputTokens)
            writeNonNegInt(u.cacheWriteInputTokens)
            writeNonNegInt(u.outputTokens)
            writeNonNegInt(u.reasoningOutputTokens)
            writeNonNegInt(u.totalTokens)
        }
        mutating func writeClaudeAgg(_ m: [String: [String: ExternalModelTokenAccum]], pool: inout StringInternPool) {
            writeVarint(UInt64(m.count))
            for dk in m.keys.sorted() {
                writeInterned(dk, pool: &pool)
                let inner = m[dk]!
                writeVarint(UInt64(inner.count))
                for mk in inner.keys.sorted() {
                    writeInterned(mk, pool: &pool)
                    let a = inner[mk]!
                    writeNonNegInt(a.inputTokens)
                    writeNonNegInt(a.outputTokens)
                    writeNonNegInt(a.cacheWrite)
                    writeNonNegInt(a.cacheWrite1h)
                    writeNonNegInt(a.cacheRead)
                    writeNonNegInt(a.messages)
                }
            }
        }
        mutating func writeCliffs(_ m: [String: [String: NativeCliffAccum]], pool: inout StringInternPool) {
            writeVarint(UInt64(m.count))
            for dk in m.keys.sorted() {
                writeInterned(dk, pool: &pool)
                let inner = m[dk]!
                writeVarint(UInt64(inner.count))
                for mk in inner.keys.sorted() {
                    writeInterned(mk, pool: &pool)
                    let c = inner[mk]!
                    writeNonNegInt(c.count)
                    writeNonNegInt(c.excessTokens)
                }
            }
        }
    }

    private struct BinaryReader {
        let buf: UnsafeBufferPointer<UInt8>
        let end: Int
        var pos: Int = 0
        var remaining: Int { end &- pos }

        mutating func readUInt8() -> UInt8? {
            guard pos < end else { return nil }
            let v = buf[pos]; pos &+= 1; return v
        }
        mutating func readBool() -> Bool? {
            guard let b = readUInt8() else { return nil }
            return b == 0 ? false : (b == 1 ? true : nil)
        }
        mutating func readUInt32LE() -> UInt32? {
            guard remaining >= 4 else { return nil }
            let v = UInt32(buf[pos]) | (UInt32(buf[pos &+ 1]) << 8) | (UInt32(buf[pos &+ 2]) << 16) | (UInt32(buf[pos &+ 3]) << 24)
            pos &+= 4; return v
        }
        mutating func readUInt64LE() -> UInt64? {
            guard remaining >= 8 else { return nil }
            var v: UInt64 = 0
            for k in 0..<8 { v |= UInt64(buf[pos &+ k]) << UInt64(k &* 8) }
            pos &+= 8; return v
        }
        mutating func readInt64LE() -> Int64? { readUInt64LE().map(Int64.init(bitPattern:)) }
        mutating func readVarint() -> UInt64? {
            guard pos < end else { return nil }
            let b0 = buf[pos]; pos &+= 1
            if b0 < 0x80 { return UInt64(b0) }
            var res = UInt64(b0 & 0x7F)
            var shift: UInt64 = 7
            while pos < end {
                let b = buf[pos]; pos &+= 1
                if shift == 63 && b > 1 { return nil }
                res |= UInt64(b & 0x7F) << shift
                if b < 0x80 { return res }
                shift &+= 7
                if shift >= 64 { return nil }
            }
            return nil
        }
        mutating func readNonNegInt() -> Int? {
            guard let v = readVarint(), v <= UInt64(Int.max) else { return nil }
            return Int(v)
        }
        mutating func readBoundedCount(minBytesPerItem: Int = 1) -> Int? {
            guard let raw = readVarint() else { return nil }
            guard raw <= UInt64(remaining / max(1, minBytesPerItem)) else { return nil }
            return Int(raw)
        }
        mutating func readString() -> String? {
            guard let len = readBoundedCount(minBytesPerItem: 1) else { return nil }
            if len == 0 { return "" }
            let s = pos; pos &+= len
            return String(bytes: UnsafeBufferPointer(rebasing: buf[s..<pos]), encoding: .utf8)
        }
        @inline(__always)
        mutating func readInterned(_ table: [String]) -> String? {
            guard let id = readNonNegInt(), id < table.count else { return nil }
            return table[id]
        }
        mutating func readOptionalInterned(_ table: [String]) -> (ok: Bool, value: String?) {
            guard let flag = readUInt8() else { return (false, nil) }
            if flag == 0 { return (true, nil) }
            if flag == 1, let s = readInterned(table) { return (true, s) }
            return (false, nil)
        }
        mutating func readOptionalString() -> (ok: Bool, value: String?) {
            guard let flag = readUInt8() else { return (false, nil) }
            if flag == 0 { return (true, nil) }
            if flag == 1, let s = readString() { return (true, s) }
            return (false, nil)
        }
        mutating func readOptionalEpoch() -> (ok: Bool, value: Int?) {
            guard let flag = readUInt8() else { return (false, nil) }
            if flag == 0 { return (true, nil) }
            if flag == 1, let v = readInt64LE() { return (true, Int(v)) }
            return (false, nil)
        }
        mutating func readCodexCounts() -> CodexUsageCounts? {
            guard let a = readNonNegInt(), let b = readNonNegInt(), let c = readNonNegInt(),
                  let d = readNonNegInt(), let e = readNonNegInt(), let f = readNonNegInt() else { return nil }
            return CodexUsageCounts(
                inputTokens: a, cachedInputTokens: b, cacheWriteInputTokens: c,
                outputTokens: d, reasoningOutputTokens: e, totalTokens: f
            )
        }
        mutating func readClaudeAgg(_ table: [String]) -> [String: [String: ExternalModelTokenAccum]]? {
            guard let outer = readBoundedCount(minBytesPerItem: 2) else { return nil }
            var out: [String: [String: ExternalModelTokenAccum]] = [:]
            out.reserveCapacity(outer)
            for _ in 0..<outer {
                guard let dk = readInterned(table), let innerN = readBoundedCount(minBytesPerItem: 7) else { return nil }
                var inner: [String: ExternalModelTokenAccum] = [:]
                inner.reserveCapacity(innerN)
                for _ in 0..<innerN {
                    guard let mk = readInterned(table),
                          let inp = readNonNegInt(), let o = readNonNegInt(), let cw = readNonNegInt(),
                          let cw1h = readNonNegInt(), let cr = readNonNegInt(), let msgs = readNonNegInt() else { return nil }
                    inner[mk] = ExternalModelTokenAccum(inputTokens: inp, outputTokens: o, cacheWrite: cw, cacheWrite1h: cw1h, cacheRead: cr, messages: msgs)
                }
                out[dk] = inner
            }
            return out
        }
        mutating func readCliffs(_ table: [String]) -> [String: [String: NativeCliffAccum]]? {
            guard let outer = readBoundedCount(minBytesPerItem: 2) else { return nil }
            var out: [String: [String: NativeCliffAccum]] = [:]
            out.reserveCapacity(outer)
            for _ in 0..<outer {
                guard let dk = readInterned(table), let innerN = readBoundedCount(minBytesPerItem: 3) else { return nil }
                var inner: [String: NativeCliffAccum] = [:]
                inner.reserveCapacity(innerN)
                for _ in 0..<innerN {
                    guard let mk = readInterned(table), let cnt = readNonNegInt(), let ex = readNonNegInt() else { return nil }
                    inner[mk] = NativeCliffAccum(count: cnt, excessTokens: ex)
                }
                out[dk] = inner
            }
            return out
        }
    }

    @inline(__always)
    private static func fnv1a32(_ buf: UnsafeBufferPointer<UInt8>, count: Int, seed: UInt32 = 0x811C_9DC5) -> UInt32 {
        var h: UInt32 = seed
        for i in 0..<count {
            h ^= UInt32(buf[i])
            h = h &* 0x0100_0193
        }
        return h
    }

    private static func sourceCode(_ source: AgentSource) -> UInt8 {
        switch source {
        case .antigravity: 0
        case .codex: 1
        case .claudeCode: 2
        }
    }

    private static func sourceFromCode(_ code: UInt8) -> AgentSource? {
        switch code {
        case 1: .codex
        case 2: .claudeCode
        default: nil
        }
    }

    fileprivate static func writeCacheEntry(
        _ e: ExternalParsedFileEntry,
        into body: inout BinaryWriter,
        pool: inout StringInternPool,
        timeScratch: inout BinaryWriter,
        eventsScratch: inout BinaryWriter
    ) {
        let sidHash = nonZeroHash64(e.sessionId)
        var hasForeign = false
        var hasOwn = false
        var hasZeroThread = false
        var foreignHashes: [UInt64] = []
        if e.source == .codex {
            for ev in e.codexEvents where ev.kind == .tokenUsageRecord {
                if ev.threadHash == sidHash && sidHash != 0 {
                    hasOwn = true
                } else {
                    hasForeign = true
                    if ev.threadHash == 0 {
                        hasZeroThread = true
                    } else if !foreignHashes.contains(ev.threadHash) {
                        foreignHashes.append(ev.threadHash)
                    }
                }
            }
            if foreignHashes.count > 1 { foreignHashes.sort() }
        }

        body.writeUInt8(sourceCode(e.source))
        body.writeString(e.path)
        body.writeUInt64LE(e.inode)
        body.writeInt64LE(e.mtimeNs)
        body.writeInt64LE(e.size)
        body.writeString(e.sessionId)
        body.writeString(e.rootSessionId ?? "")
        body.writeString(e.parentSessionId ?? "")
        body.writeInterned(e.cwd, pool: &pool)
        body.writeString(e.firstMsg)
        body.writeOptionalEpoch(e.firstTsEpoch)
        body.writeOptionalEpoch(e.lastTsEpoch)
        var headerFlags: UInt8 = 0
        if e.isSubagent { headerFlags |= 1 }
        if hasForeign { headerFlags |= 2 }
        if hasOwn { headerFlags |= 4 }
        if hasZeroThread { headerFlags |= 8 }
        body.writeUInt8(headerFlags)
        if hasForeign {
            body.writeVarint(UInt64(foreignHashes.count))
            for fh in foreignHashes { body.writeUInt64LE(fh) }
        }
        body.writeNonNegInt(e.stepCount)

        timeScratch.bytes.removeAll(keepingCapacity: true)
        timeScratch.writeVarint(UInt64(e.time.count))
        for iv in e.time {
            timeScratch.writeInt64LE(Int64(iv.startEpoch))
            timeScratch.writeVarint(UInt64(max(0, iv.endEpoch &- iv.startEpoch)))
            timeScratch.writeVarint(UInt64(iv.modelCounts.count))
            for k in iv.modelCounts.keys.sorted() {
                timeScratch.writeInterned(k, pool: &pool)
                timeScratch.writeNonNegInt(iv.modelCounts[k]!)
            }
        }

        eventsScratch.bytes.removeAll(keepingCapacity: true)
        if e.source == .codex {
            eventsScratch.writeVarint(UInt64(e.codexEvents.count))
            for ev in e.codexEvents {
                eventsScratch.writeUInt8(ev.kind.rawValue)
                eventsScratch.writeInt64LE(Int64(ev.epochSec))
                eventsScratch.writeNonNegInt(ev.microsec)
                eventsScratch.writeOptionalInterned(ev.model, pool: &pool)
                switch ev.kind {
                case .turnContext:
                    eventsScratch.writeOptionalInterned(ev.cwd, pool: &pool)
                    var tFlags: UInt8 = 0
                    if ev.turnHash != 0 { tFlags |= 1 }
                    eventsScratch.writeUInt8(tFlags)
                    if ev.turnHash != 0 { eventsScratch.writeUInt64LE(ev.turnHash) }
                case .tokenUsageRecord:
                    var flags: UInt8 = 0
                    if ev.threadHash == sidHash && sidHash != 0 { flags |= 1 }
                    else if ev.threadHash != 0 { flags |= 2 }
                    if ev.usage != nil { flags |= 4 }
                    if ev.totalUsage != nil { flags |= 8 }
                    if ev.respHashLo != 0 || ev.respHashHi != 0 { flags |= 16 }
                    if ev.turnHash != 0 { flags |= 32 }
                    eventsScratch.writeUInt8(flags)
                    if (flags & 16) != 0 {
                        eventsScratch.writeUInt64LE(ev.respHashLo)
                        eventsScratch.writeUInt64LE(ev.respHashHi)
                    }
                    if (flags & 2) != 0 { eventsScratch.writeUInt64LE(ev.threadHash) }
                    if (flags & 32) != 0 { eventsScratch.writeUInt64LE(ev.turnHash) }
                    if let u = ev.usage { eventsScratch.writeCodexCounts(u) }
                    if let t = ev.totalUsage { eventsScratch.writeCodexCounts(t) }
                case .legacyTokenCount:
                    var flags: UInt8 = 0
                    if ev.usage != nil { flags |= 1 }
                    if ev.totalUsage != nil { flags |= 2 }
                    if ev.hadInvalidUsage { flags |= 4 }
                    if ev.hadInvalidTotal { flags |= 8 }
                    eventsScratch.writeUInt8(flags)
                    if let u = ev.usage { eventsScratch.writeCodexCounts(u) }
                    if let t = ev.totalUsage { eventsScratch.writeCodexCounts(t) }
                }
            }
        } else {
            eventsScratch.writeClaudeAgg(e.claudeAgg, pool: &pool)
            eventsScratch.writeClaudeAgg(e.claudeAggNoTs, pool: &pool)
            eventsScratch.writeCliffs(e.claudeCliffs, pool: &pool)
            eventsScratch.writeCliffs(e.claudeCliffsNoTs, pool: &pool)
        }

        let timeLen = timeScratch.bytes.count
        let totalPayloadLen = timeLen &+ eventsScratch.bytes.count
        body.writeUInt32LE(UInt32(clamping: totalPayloadLen))
        body.writeUInt32LE(UInt32(clamping: timeLen))
        body.bytes.append(contentsOf: timeScratch.bytes)
        body.bytes.append(contentsOf: eventsScratch.bytes)
    }

    fileprivate static func finalizeCacheBinary(
        bodyBytes: [UInt8],
        pool: StringInternPool,
        entryCount: Int,
        tzStamp: String,
        gapMinutes: Int
    ) -> Data {
        var w = BinaryWriter(capacity: bodyBytes.count &+ pool.strings.count &* 16 &+ 64)
        for b in cacheMagic { w.writeUInt8(b) }
        w.writeUInt32LE(cacheFormatVersion)
        w.writeString(NativeScannerLogic.version)
        w.writeString(tzStamp)
        w.writeUInt32LE(UInt32(max(0, gapMinutes)))
        w.writeVarint(UInt64(pool.strings.count))
        for s in pool.strings { w.writeString(s) }
        w.writeVarint(UInt64(max(0, entryCount)))
        w.bytes.append(contentsOf: bodyBytes)

        let crc = w.bytes.withUnsafeBufferPointer { fnv1a32($0, count: $0.count) }
        w.writeUInt32LE(crc)
        return Data(w.bytes)
    }

    fileprivate static func emitCacheBinaryChunks(
        bodyBytes: [UInt8],
        pool: StringInternPool,
        entryCount: Int,
        tzStamp: String,
        gapMinutes: Int,
        sink: (UnsafeBufferPointer<UInt8>) -> Bool
    ) -> Bool {
        var hdr = BinaryWriter(capacity: pool.strings.count &* 16 &+ 64)
        for b in cacheMagic { hdr.writeUInt8(b) }
        hdr.writeUInt32LE(cacheFormatVersion)
        hdr.writeString(NativeScannerLogic.version)
        hdr.writeString(tzStamp)
        hdr.writeUInt32LE(UInt32(max(0, gapMinutes)))
        hdr.writeVarint(UInt64(pool.strings.count))
        for s in pool.strings { hdr.writeString(s) }
        hdr.writeVarint(UInt64(max(0, entryCount)))

        let h1 = hdr.bytes.withUnsafeBufferPointer { fnv1a32($0, count: $0.count) }
        let crc = bodyBytes.withUnsafeBufferPointer { fnv1a32($0, count: $0.count, seed: h1) }
        let crcBytes: [UInt8] = [
            UInt8(truncatingIfNeeded: crc),
            UInt8(truncatingIfNeeded: crc >> 8),
            UInt8(truncatingIfNeeded: crc >> 16),
            UInt8(truncatingIfNeeded: crc >> 24),
        ]

        return hdr.bytes.withUnsafeBufferPointer(sink)
            && bodyBytes.withUnsafeBufferPointer(sink)
            && crcBytes.withUnsafeBufferPointer(sink)
    }

    public static func resolveCodexTargetSlots(
        headers: [ExternalCacheHeaderSlot],
        allSourceIndices: [Int],
        matchedIndices: [Int],
        hasWindowFilter: Bool
    ) -> [Int] {
        guard hasWindowFilter else { return allSourceIndices }
        guard !matchedIndices.isEmpty else { return [] }

        var matchedSids = Set<String>()
        for slot in matchedIndices {
            matchedSids.insert(headers[slot].sessionId)
        }

        // Seed foreign hashes from ALL files sharing matchedSids (including out-of-window sibling rollout files)
        var neededHashes = Set<UInt64>()
        for slot in allSourceIndices where matchedSids.contains(headers[slot].sessionId) {
            let h = headers[slot]
            if h.hasForeignCodexThread {
                if h.hasZeroCodexThreadHash { return allSourceIndices }
                if h.sessionIdHash != 0 { neededHashes.insert(h.sessionIdHash) }
                for fh in h.foreignCodexThreadHashes { neededHashes.insert(fh) }
            }
        }

        if neededHashes.isEmpty {
            return allSourceIndices.filter { matchedSids.contains(headers[$0].sessionId) }
        }

        var expanded = true
        while expanded {
            expanded = false
            for slot in allSourceIndices {
                let h = headers[slot]
                let hit = matchedSids.contains(h.sessionId)
                    || (h.sessionIdHash != 0 && neededHashes.contains(h.sessionIdHash))
                    || h.foreignCodexThreadHashes.contains(where: { neededHashes.contains($0) })
                if hit {
                    if h.hasZeroCodexThreadHash { return allSourceIndices }
                    if matchedSids.insert(h.sessionId).inserted { expanded = true }
                    if h.sessionIdHash != 0 && neededHashes.insert(h.sessionIdHash).inserted { expanded = true }
                    for fh in h.foreignCodexThreadHashes where neededHashes.insert(fh).inserted { expanded = true }
                }
            }
        }
        return allSourceIndices.filter { matchedSids.contains(headers[$0].sessionId) }
    }

    public static func encodeExternalCacheBinary(
        entries: [ExternalCacheKey: ExternalParsedFileEntry],
        tzStamp: String,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes
    ) -> Data {
        var builder = ExternalCacheBuilder(estimatedBytes: max(256, entries.count &* 192))
        let sortedKeys = entries.keys.sorted { a, b in
            if a.source.rawValue != b.source.rawValue { return a.source.rawValue < b.source.rawValue }
            return a.path < b.path
        }
        for key in sortedKeys {
            if let e = entries[key], e.source != .antigravity {
                builder.appendEntry(e)
            }
        }
        return builder.finalize(tzStamp: tzStamp, gapMinutes: gapMinutes)
    }

    public static func openMappedCache(
        _ mappedData: Data,
        expectedTZStamp: String,
        expectedGapMinutes: Int = NativeScannerLogic.defaultGapMinutes
    ) -> ExternalMappedCacheIndex? {
        guard mappedData.count >= 20 else { return nil }
        let parsed: (pool: [String], headers: [ExternalCacheHeaderSlot], byKey: [ExternalCacheKey: Int])? = mappedData.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let fullBuf = UnsafeBufferPointer(start: base, count: mappedData.count)
            let payloadEnd = fullBuf.count &- 4

            let expectedCRC = UInt32(fullBuf[payloadEnd])
                | (UInt32(fullBuf[payloadEnd &+ 1]) << 8)
                | (UInt32(fullBuf[payloadEnd &+ 2]) << 16)
                | (UInt32(fullBuf[payloadEnd &+ 3]) << 24)
            guard fnv1a32(fullBuf, count: payloadEnd) == expectedCRC else { return nil }

            var r = BinaryReader(buf: fullBuf, end: payloadEnd)
            for m in cacheMagic {
                guard let b = r.readUInt8(), b == m else { return nil }
            }
            guard let fmtVer = r.readUInt32LE(), fmtVer == cacheFormatVersion else { return nil }
            guard let ver = r.readString(), ver == NativeScannerLogic.version else { return nil }
            guard let tz = r.readString(), tz == expectedTZStamp else { return nil }
            guard let gap = r.readUInt32LE(), Int(gap) == expectedGapMinutes else { return nil }

            guard let poolCount = r.readBoundedCount(minBytesPerItem: 1) else { return nil }
            var pool: [String] = []
            pool.reserveCapacity(poolCount)
            for _ in 0..<poolCount {
                guard let s = r.readString() else { return nil }
                pool.append(s)
            }

            guard let entryCount = r.readBoundedCount(minBytesPerItem: 24) else { return nil }
            var headers: [ExternalCacheHeaderSlot] = []
            headers.reserveCapacity(entryCount)
            var byKey: [ExternalCacheKey: Int] = [:]
            byKey.reserveCapacity(entryCount)

            for _ in 0..<entryCount {
                guard let sCode = r.readUInt8(), let source = sourceFromCode(sCode),
                      let path = r.readString(), !path.isEmpty,
                      let inode = r.readUInt64LE(),
                      let mtimeNs = r.readInt64LE(),
                      let size = r.readInt64LE(),
                      let sessionId = r.readString(), !sessionId.isEmpty,
                      let root = r.readString(), let parent = r.readString(),
                      let cwd = r.readInterned(pool),
                      let firstMsg = r.readString() else { return nil }
                let fTs = r.readOptionalEpoch(); guard fTs.ok else { return nil }
                let lTs = r.readOptionalEpoch(); guard lTs.ok else { return nil }
                guard let flags = r.readUInt8(), (flags & ~0x0F) == 0 else { return nil }
                var foreignHashes: [UInt64] = []
                if (flags & 2) != 0 {
                    guard let fCount = r.readBoundedCount(minBytesPerItem: 8) else { return nil }
                    if fCount > 0 {
                        foreignHashes.reserveCapacity(fCount)
                        for _ in 0..<fCount {
                            guard let fh = r.readUInt64LE() else { return nil }
                            foreignHashes.append(fh)
                        }
                    }
                }
                guard let stepCount = r.readNonNegInt(),
                      let payloadLenU32 = r.readUInt32LE(),
                      let timeLenU32 = r.readUInt32LE() else { return nil }
                let payloadLen = Int(payloadLenU32)
                let timeLen = Int(timeLenU32)
                guard timeLen <= payloadLen, payloadLen <= r.remaining else { return nil }
                let pStart = r.pos
                let pEnd = pStart &+ payloadLen
                r.pos = pEnd

                let idx = headers.count
                headers.append(ExternalCacheHeaderSlot(
                    source: source,
                    path: path,
                    inode: inode,
                    mtimeNs: mtimeNs,
                    size: size,
                    sessionId: sessionId,
                    sessionIdHash: nonZeroHash64(sessionId),
                    cwd: cwd,
                    firstMsg: firstMsg,
                    firstTsEpoch: fTs.value,
                    lastTsEpoch: lTs.value,
                    rootSessionId: CoreKit.nonEmpty(root), parentSessionId: CoreKit.nonEmpty(parent),
                    isSubagent: (flags & 1) != 0,
                    hasForeignCodexThread: (flags & 2) != 0,
                    hasOwnCodexThread: (flags & 4) != 0,
                    hasZeroCodexThreadHash: (flags & 8) != 0,
                    foreignCodexThreadHashes: foreignHashes,
                    stepCount: stepCount,
                    payloadStart: pStart,
                    timeLen: timeLen,
                    payloadEnd: pEnd
                ))
                byKey[ExternalCacheKey(source: source, path: path)] = idx
            }
            guard r.pos == payloadEnd else { return nil }
            return (pool, headers, byKey)
        }
        guard let p = parsed else { return nil }
        return ExternalMappedCacheIndex(mappedData: mappedData, pool: p.pool, headers: p.headers, byKey: p.byKey)
    }

    private static func decodeTimeSliceFromBuffer(
        _ fullBuf: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        pool: [String]
    ) -> [NativeTimeIntervalTriple]? {
        guard start >= 0, end >= start, end <= fullBuf.count else { return nil }
        var r = BinaryReader(buf: fullBuf, end: end, pos: start)
        guard let timeCount = r.readBoundedCount(minBytesPerItem: 10) else { return nil }
        var timeIvs: [NativeTimeIntervalTriple] = []
        timeIvs.reserveCapacity(timeCount)
        for _ in 0..<timeCount {
            guard let sEp64 = r.readInt64LE(),
                  let delta = r.readVarint(),
                  sEp64 >= Int64(timeEpochMin), sEp64 < Int64(timeEpochMax),
                  delta <= UInt64(timeEpochMax),
                  let eEp64 = Int64(exactly: UInt64(sEp64) &+ delta),
                  eEp64 >= sEp64, eEp64 < Int64(timeEpochMax),
                  let mcCount = r.readBoundedCount(minBytesPerItem: 2) else { return nil }
            var mc: [String: Int] = [:]
            mc.reserveCapacity(mcCount)
            for _ in 0..<mcCount {
                guard let bk = r.readInterned(pool),
                      externalBucketRank[bk] != nil,
                      let n = r.readNonNegInt(), n >= 1 else { return nil }
                mc[bk] = n
            }
            timeIvs.append(NativeTimeIntervalTriple(startEpoch: Int(sEp64), endEpoch: Int(eEp64), modelCounts: mc))
        }
        guard r.pos == end else { return nil }
        return timeIvs
    }

    fileprivate static func decodeMappedTimeSlice(
        mappedData: Data,
        header: ExternalCacheHeaderSlot,
        pool: [String]
    ) -> [NativeTimeIntervalTriple]? {
        mappedData.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let fullBuf = UnsafeBufferPointer(start: base, count: raw.count)
            return decodeTimeSliceFromBuffer(fullBuf, start: header.payloadStart, end: header.payloadStart &+ header.timeLen, pool: pool)
        }
    }

    fileprivate static func appendMappedCodexEvents(
        mappedData: Data,
        header: ExternalCacheHeaderSlot,
        pool: [String],
        into codexEvents: inout [CodexRawLedgerEvent]
    ) -> Bool {
        guard header.source == .codex else { return false }
        return mappedData.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            let fullBuf = UnsafeBufferPointer(start: base, count: raw.count)
            let timeEnd = header.payloadStart &+ header.timeLen
            guard timeEnd >= 0, header.payloadEnd >= timeEnd, header.payloadEnd <= fullBuf.count else { return false }
            var r = BinaryReader(buf: fullBuf, end: header.payloadEnd, pos: timeEnd)
            let sidHash = nonZeroHash64(header.sessionId)
            guard let evCount = r.readBoundedCount(minBytesPerItem: 10) else { return false }
            for _ in 0..<evCount {
                guard let kRaw = r.readUInt8(), let kind = CodexRawEventKind(rawValue: kRaw),
                      let ep64 = r.readInt64LE(), let usec = r.readNonNegInt() else { return false }
                let mdl = r.readOptionalInterned(pool); guard mdl.ok else { return false }
                switch kind {
                case .turnContext:
                    let c = r.readOptionalInterned(pool); guard c.ok else { return false }
                    guard let tFlags = r.readUInt8(), (tFlags & ~0x1) == 0 else { return false }
                    var tHash: UInt64 = 0
                    if (tFlags & 1) != 0 {
                        guard let th = r.readUInt64LE() else { return false }
                        tHash = th
                    }
                    codexEvents.append(CodexRawLedgerEvent(epochSec: Int(ep64), microsec: usec, kind: .turnContext, model: mdl.value, cwd: c.value, turnHash: tHash))
                case .tokenUsageRecord:
                    guard let flags = r.readUInt8(), (flags & ~0x3F) == 0 else { return false }
                    var rLo: UInt64 = 0, rHi: UInt64 = 0
                    if (flags & 16) != 0 {
                        guard let lo = r.readUInt64LE(), let hi = r.readUInt64LE() else { return false }
                        rLo = lo; rHi = hi
                    }
                    var threadHash: UInt64 = 0
                    if (flags & 1) != 0 { threadHash = sidHash }
                    else if (flags & 2) != 0 {
                        guard let th = r.readUInt64LE() else { return false }
                        threadHash = th
                    }
                    var tHash: UInt64 = 0
                    if (flags & 32) != 0 {
                        guard let th = r.readUInt64LE() else { return false }
                        tHash = th
                    }
                    var u: CodexUsageCounts? = nil
                    if (flags & 4) != 0 {
                        guard let parsed = r.readCodexCounts() else { return false }
                        u = parsed
                    }
                    var t: CodexUsageCounts? = nil
                    if (flags & 8) != 0 {
                        guard let parsed = r.readCodexCounts() else { return false }
                        t = parsed
                    }
                    codexEvents.append(CodexRawLedgerEvent(
                        epochSec: Int(ep64), microsec: usec, kind: .tokenUsageRecord, model: mdl.value,
                        turnHash: tHash, respHashLo: rLo, respHashHi: rHi, threadHash: threadHash, usage: u, totalUsage: t
                    ))
                case .legacyTokenCount:
                    guard let flags = r.readUInt8(), (flags & ~0x0F) == 0 else { return false }
                    var u: CodexUsageCounts? = nil
                    if (flags & 1) != 0 {
                        guard let parsed = r.readCodexCounts() else { return false }
                        u = parsed
                    }
                    var t: CodexUsageCounts? = nil
                    if (flags & 2) != 0 {
                        guard let parsed = r.readCodexCounts() else { return false }
                        t = parsed
                    }
                    codexEvents.append(CodexRawLedgerEvent(
                        epochSec: Int(ep64), microsec: usec, kind: .legacyTokenCount, model: mdl.value,
                        usage: u, totalUsage: t,
                        hadInvalidUsage: (flags & 4) != 0,
                        hadInvalidTotal: (flags & 8) != 0
                    ))
                }
            }
            return r.pos == header.payloadEnd
        }
    }

    fileprivate static func decodeMappedFullEntry(
        mappedData: Data,
        header: ExternalCacheHeaderSlot,
        pool: [String]
    ) -> ExternalParsedFileEntry? {
        mappedData.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let fullBuf = UnsafeBufferPointer(start: base, count: raw.count)
            let timeEnd = header.payloadStart &+ header.timeLen
            guard let timeIvs = decodeTimeSliceFromBuffer(fullBuf, start: header.payloadStart, end: timeEnd, pool: pool) else { return nil }

            var r = BinaryReader(buf: fullBuf, end: header.payloadEnd, pos: timeEnd)
            var codexEvents: [CodexRawLedgerEvent] = []
            var claudeAgg: [String: [String: ExternalModelTokenAccum]] = [:]
            var claudeAggNoTs: [String: [String: ExternalModelTokenAccum]] = [:]
            var claudeCliffs: [String: [String: NativeCliffAccum]] = [:]
            var claudeCliffsNoTs: [String: [String: NativeCliffAccum]] = [:]

            if header.source == .codex {
                let sidHash = nonZeroHash64(header.sessionId)
                guard let evCount = r.readBoundedCount(minBytesPerItem: 10) else { return nil }
                codexEvents.reserveCapacity(evCount)
                for _ in 0..<evCount {
                    guard let kRaw = r.readUInt8(), let kind = CodexRawEventKind(rawValue: kRaw),
                          let ep64 = r.readInt64LE(), let usec = r.readNonNegInt() else { return nil }
                    let mdl = r.readOptionalInterned(pool); guard mdl.ok else { return nil }
                    switch kind {
                    case .turnContext:
                        let c = r.readOptionalInterned(pool); guard c.ok else { return nil }
                        guard let tFlags = r.readUInt8(), (tFlags & ~0x1) == 0 else { return nil }
                        var tHash: UInt64 = 0
                        if (tFlags & 1) != 0 {
                            guard let th = r.readUInt64LE() else { return nil }
                            tHash = th
                        }
                        codexEvents.append(CodexRawLedgerEvent(epochSec: Int(ep64), microsec: usec, kind: .turnContext, model: mdl.value, cwd: c.value, turnHash: tHash))
                    case .tokenUsageRecord:
                        guard let flags = r.readUInt8(), (flags & ~0x3F) == 0 else { return nil }
                        var rLo: UInt64 = 0, rHi: UInt64 = 0
                        if (flags & 16) != 0 {
                            guard let lo = r.readUInt64LE(), let hi = r.readUInt64LE() else { return nil }
                            rLo = lo; rHi = hi
                        }
                        var threadHash: UInt64 = 0
                        if (flags & 1) != 0 { threadHash = sidHash }
                        else if (flags & 2) != 0 {
                            guard let th = r.readUInt64LE() else { return nil }
                            threadHash = th
                        }
                        var tHash: UInt64 = 0
                        if (flags & 32) != 0 {
                            guard let th = r.readUInt64LE() else { return nil }
                            tHash = th
                        }
                        var u: CodexUsageCounts? = nil
                        if (flags & 4) != 0 {
                            guard let parsed = r.readCodexCounts() else { return nil }
                            u = parsed
                        }
                        var t: CodexUsageCounts? = nil
                        if (flags & 8) != 0 {
                            guard let parsed = r.readCodexCounts() else { return nil }
                            t = parsed
                        }
                        codexEvents.append(CodexRawLedgerEvent(
                            epochSec: Int(ep64), microsec: usec, kind: .tokenUsageRecord, model: mdl.value,
                            turnHash: tHash, respHashLo: rLo, respHashHi: rHi, threadHash: threadHash, usage: u, totalUsage: t
                        ))
                    case .legacyTokenCount:
                        guard let flags = r.readUInt8(), (flags & ~0x0F) == 0 else { return nil }
                        var u: CodexUsageCounts? = nil
                        if (flags & 1) != 0 {
                            guard let parsed = r.readCodexCounts() else { return nil }
                            u = parsed
                        }
                        var t: CodexUsageCounts? = nil
                        if (flags & 2) != 0 {
                            guard let parsed = r.readCodexCounts() else { return nil }
                            t = parsed
                        }
                        codexEvents.append(CodexRawLedgerEvent(
                            epochSec: Int(ep64), microsec: usec, kind: .legacyTokenCount, model: mdl.value,
                            usage: u, totalUsage: t,
                            hadInvalidUsage: (flags & 4) != 0,
                            hadInvalidTotal: (flags & 8) != 0
                        ))
                    }
                }
            } else {
                guard let a1 = r.readClaudeAgg(pool),
                      let a2 = r.readClaudeAgg(pool),
                      let c1 = r.readCliffs(pool),
                      let c2 = r.readCliffs(pool) else { return nil }
                claudeAgg = a1
                claudeAggNoTs = a2
                claudeCliffs = c1
                claudeCliffsNoTs = c2
            }
            guard r.pos == header.payloadEnd else { return nil }

            return ExternalParsedFileEntry(
                source: header.source,
                path: header.path,
                inode: header.inode,
                mtimeNs: header.mtimeNs,
                size: header.size,
                sessionId: header.sessionId,
                cwd: header.cwd,
                firstMsg: header.firstMsg,
                firstTsEpoch: header.firstTsEpoch,
                lastTsEpoch: header.lastTsEpoch,
                rootSessionId: header.rootSessionId, parentSessionId: header.parentSessionId,
                isSubagent: header.isSubagent,
                stepCount: header.stepCount,
                time: timeIvs,
                codexEvents: codexEvents,
                claudeAgg: claudeAgg,
                claudeAggNoTs: claudeAggNoTs,
                claudeCliffs: claudeCliffs,
                claudeCliffsNoTs: claudeCliffsNoTs
            )
        }
    }

    public static func decodeExternalCacheBinary(
        _ data: Data,
        expectedTZStamp: String,
        expectedGapMinutes: Int = NativeScannerLogic.defaultGapMinutes
    ) -> [ExternalCacheKey: ExternalParsedFileEntry]? {
        guard let index = openMappedCache(data, expectedTZStamp: expectedTZStamp, expectedGapMinutes: expectedGapMinutes) else {
            return nil
        }
        var out: [ExternalCacheKey: ExternalParsedFileEntry] = [:]
        out.reserveCapacity(index.headers.count)
        for i in 0..<index.headers.count {
            guard let full = index.decodeFullEntry(at: i) else { return nil }
            out[ExternalCacheKey(source: full.source, path: full.path)] = full
        }
        return out
    }
}
