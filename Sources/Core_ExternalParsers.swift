import Foundation

// MARK: - Pure Read-Only Codex & Claude Code Parsers, Pricing, Binary Cache & Multi-Source Combiners (AGYCore, Foundation-only)

public struct ExternalSourceScanReport: Equatable, Sendable {
    public let source: AgentSource
    public let period: PeriodUsage
    public let allDays: [DailyUsage]
    public let time: TimeData
    public let hasAnyLocalData: Bool

    public init(
        source: AgentSource,
        period: PeriodUsage,
        allDays: [DailyUsage],
        time: TimeData,
        hasAnyLocalData: Bool
    ) {
        self.source = source
        self.period = period
        self.allDays = allDays
        self.time = time
        self.hasAnyLocalData = hasAnyLocalData
    }

    public func dailyBreakdown(forYearMonth yearMonth: String) -> [DailyUsage]? {
        guard AppDate.isValidMonthKey(yearMonth) else { return nil }
        let prefix = yearMonth + "-"
        let filtered = allDays.filter { $0.dateString.hasPrefix(prefix) }.sorted { $0.day < $1.day }
        return filtered.isEmpty ? nil : filtered
    }
}

public struct ExternalTokenRates: Codable, Equatable, Sendable {
    public let inputPerM: Double
    public let outputPerM: Double
    public let cacheWritePerM: Double
    public let cacheWrite1hPerM: Double
    public let cacheReadPerM: Double

    public init(
        inputPerM: Double,
        outputPerM: Double,
        cacheWritePerM: Double,
        cacheWrite1hPerM: Double? = nil,
        cacheReadPerM: Double
    ) {
        self.inputPerM = inputPerM
        self.outputPerM = outputPerM
        self.cacheWritePerM = cacheWritePerM
        self.cacheWrite1hPerM = cacheWrite1hPerM ?? (inputPerM * 2.0)
        self.cacheReadPerM = cacheReadPerM
    }

    public init(from native: NativeTokenRates, cacheWrite1hPerM: Double? = nil) {
        self.inputPerM = native.inputPerM
        self.outputPerM = native.outputPerM
        self.cacheWritePerM = native.cacheWritePerM
        self.cacheWrite1hPerM = cacheWrite1hPerM ?? (native.inputPerM * 2.0)
        self.cacheReadPerM = native.cacheReadPerM
    }

    @inline(__always)
    public func costUSD(input: Int, output: Int, cacheWrite5m: Int, cacheWrite1h: Int, cacheRead: Int) -> Double {
        Double(max(0, input)) * (inputPerM * 1e-6)
            + Double(max(0, output)) * (outputPerM * 1e-6)
            + Double(max(0, cacheWrite5m)) * (cacheWritePerM * 1e-6)
            + Double(max(0, cacheWrite1h)) * (cacheWrite1hPerM * 1e-6)
            + Double(max(0, cacheRead)) * (cacheReadPerM * 1e-6)
    }

    @inline(__always)
    public func costUSD(input: Int, output: Int, cacheWrite: Int, cacheRead: Int) -> Double {
        costUSD(input: input, output: output, cacheWrite5m: cacheWrite, cacheWrite1h: 0, cacheRead: cacheRead)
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

public struct CodexResolvedEvent: Equatable, Sendable {
    public let sessionId: String
    public let cwd: String
    public let model: String
    public let epochSec: Int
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

    func splitEpochInterval(startEpoch sEp: Int, endEpoch eEp: Int) -> [(dayKey: String, wallStart: Int, wallEnd: Int, duration: Int)] {
        var pieces: [(String, Int, Int, Int)] = []
        var cur = sEp
        while true {
            let br = bracket(forEpoch: cur)
            let segE = eEp <= br.endUTC ? eEp : br.endUTC
            if !br.hasDST {
                pieces.append((br.dayKey, cur &- br.startUTC, segE &- br.startUTC, segE &- cur))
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
                    pieces.append((br.dayKey, ws, we, nxt &- sub))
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
    public static let cacheFormatVersion: UInt32 = 4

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

    public static let fallbackBucketPricing: [ExternalModelBucket: ExternalTokenRates] = [
        .gptAstra:      ExternalTokenRates(inputPerM: 8.00,  outputPerM: 40.00, cacheWritePerM: 10.00,  cacheWrite1hPerM: 16.00, cacheReadPerM: 0.40),
        .gptSol:        ExternalTokenRates(inputPerM: 2.00,  outputPerM: 10.00, cacheWritePerM: 2.50,   cacheWrite1hPerM: 4.00,  cacheReadPerM: 0.10),
        .gptCodex:      ExternalTokenRates(inputPerM: 1.75,  outputPerM: 14.00, cacheWritePerM: 2.1875, cacheWrite1hPerM: 3.50,  cacheReadPerM: 0.175),
        .claudeFable:   ExternalTokenRates(inputPerM: 10.00, outputPerM: 50.00, cacheWritePerM: 12.50,  cacheWrite1hPerM: 20.00, cacheReadPerM: 1.00),
        .claudeOpus:    ExternalTokenRates(inputPerM: 5.00,  outputPerM: 25.00, cacheWritePerM: 6.25,   cacheWrite1hPerM: 10.00, cacheReadPerM: 0.50),
        .claudeSonnet:  ExternalTokenRates(inputPerM: 3.00,  outputPerM: 15.00, cacheWritePerM: 3.75,   cacheWrite1hPerM: 6.00,  cacheReadPerM: 0.30),
        .claudeHaiku:   ExternalTokenRates(inputPerM: 1.00,  outputPerM: 5.00,  cacheWritePerM: 1.25,   cacheWrite1hPerM: 2.00,  cacheReadPerM: 0.10),
        .externalOther: ExternalTokenRates(inputPerM: 0.15,  outputPerM: 0.60,  cacheWritePerM: 0.1875, cacheWrite1hPerM: 0.30,  cacheReadPerM: 0.0375),
    ]

    public static let fallbackFamilyPricing: [(pattern: String, rates: ExternalTokenRates)] = [
        ("gpt-6.2-astra*",      ExternalTokenRates(inputPerM: 8.00,  outputPerM: 40.00, cacheWritePerM: 10.00,  cacheWrite1hPerM: 16.00, cacheReadPerM: 0.40)),
        ("gpt-6*-astra*",       ExternalTokenRates(inputPerM: 10.00, outputPerM: 50.00, cacheWritePerM: 12.50,  cacheWrite1hPerM: 20.00, cacheReadPerM: 1.00)),
        ("gpt-6.2-sol*",        ExternalTokenRates(inputPerM: 2.00,  outputPerM: 10.00, cacheWritePerM: 2.50,   cacheWrite1hPerM: 4.00,  cacheReadPerM: 0.10)),
        ("gpt-6.1-sol*",        ExternalTokenRates(inputPerM: 2.00,  outputPerM: 10.00, cacheWritePerM: 2.50,   cacheWrite1hPerM: 4.00,  cacheReadPerM: 0.10)),
        ("gpt-6*-sol*",         ExternalTokenRates(inputPerM: 2.00,  outputPerM: 10.00, cacheWritePerM: 2.50,   cacheWrite1hPerM: 4.00,  cacheReadPerM: 0.20)),
        ("gpt-5.6-sol*",        ExternalTokenRates(inputPerM: 5.00,  outputPerM: 30.00, cacheWritePerM: 6.25,   cacheWrite1hPerM: 10.00, cacheReadPerM: 0.50)),
        ("gpt-5.4-mini*",       ExternalTokenRates(inputPerM: 0.75,  outputPerM: 4.50,  cacheWritePerM: 0.9375, cacheWrite1hPerM: 1.50,  cacheReadPerM: 0.075)),
        ("gpt-5.4*",            ExternalTokenRates(inputPerM: 2.50,  outputPerM: 15.00, cacheWritePerM: 3.125,  cacheWrite1hPerM: 5.00,  cacheReadPerM: 0.25)),
        ("gpt-5.3*",            ExternalTokenRates(inputPerM: 1.75,  outputPerM: 14.00, cacheWritePerM: 2.1875, cacheWrite1hPerM: 3.50,  cacheReadPerM: 0.175)),
        ("gpt-5.2*",            ExternalTokenRates(inputPerM: 1.75,  outputPerM: 14.00, cacheWritePerM: 2.1875, cacheWrite1hPerM: 3.50,  cacheReadPerM: 0.175)),
        ("gpt-5.1-codex-mini*", ExternalTokenRates(inputPerM: 0.25,  outputPerM: 2.00,  cacheWritePerM: 0.3125, cacheWrite1hPerM: 0.50,  cacheReadPerM: 0.025)),
        ("gpt-5.1*",            ExternalTokenRates(inputPerM: 1.25,  outputPerM: 10.00, cacheWritePerM: 1.5625, cacheWrite1hPerM: 2.50,  cacheReadPerM: 0.125)),
        ("gpt-5-mini*",         ExternalTokenRates(inputPerM: 0.25,  outputPerM: 2.00,  cacheWritePerM: 0.3125, cacheWrite1hPerM: 0.50,  cacheReadPerM: 0.025)),
        ("gpt-5*",              ExternalTokenRates(inputPerM: 1.25,  outputPerM: 10.00, cacheWritePerM: 1.5625, cacheWrite1hPerM: 2.50,  cacheReadPerM: 0.125)),
        ("codex-mini*",         ExternalTokenRates(inputPerM: 0.25,  outputPerM: 2.00,  cacheWritePerM: 0.3125, cacheWrite1hPerM: 0.50,  cacheReadPerM: 0.025)),
        ("codex*",              ExternalTokenRates(inputPerM: 1.75,  outputPerM: 14.00, cacheWritePerM: 2.1875, cacheWrite1hPerM: 3.50,  cacheReadPerM: 0.175)),
        ("claude-fable-5-2*",   ExternalTokenRates(inputPerM: 8.00,  outputPerM: 40.00, cacheWritePerM: 10.00,  cacheWrite1hPerM: 16.00, cacheReadPerM: 0.20)),
        ("claude-fable*",       ExternalTokenRates(inputPerM: 10.00, outputPerM: 50.00, cacheWritePerM: 12.50,  cacheWrite1hPerM: 20.00, cacheReadPerM: 1.00)),
        ("claude-opus-5-5*",    ExternalTokenRates(inputPerM: 4.00,  outputPerM: 20.00, cacheWritePerM: 5.00,   cacheWrite1hPerM: 8.00,  cacheReadPerM: 0.20)),
        ("claude-opus*",        ExternalTokenRates(inputPerM: 5.00,  outputPerM: 25.00, cacheWritePerM: 6.25,   cacheWrite1hPerM: 10.00, cacheReadPerM: 0.50)),
        ("claude-sonnet*",      ExternalTokenRates(inputPerM: 3.00,  outputPerM: 15.00, cacheWritePerM: 3.75,   cacheWrite1hPerM: 6.00,  cacheReadPerM: 0.30)),
        ("claude-haiku*",       ExternalTokenRates(inputPerM: 1.00,  outputPerM: 5.00,  cacheWritePerM: 1.25,   cacheWrite1hPerM: 2.00,  cacheReadPerM: 0.10)),
    ]

    private static let dotProviderPrefixes: Set<String> = [
        "aws", "anthropic", "bedrock", "vertex_ai", "azure_ai", "perplexity",
        "us", "eu", "au", "apac", "global",
    ]

    private static func stripDotProviderPrefixes(_ raw: String) -> String {
        var cur = raw
        while let dot = cur.firstIndex(of: ".") {
            let head = cur[..<dot].lowercased()
            if dotProviderPrefixes.contains(head) {
                cur = String(cur[cur.index(after: dot)...])
            } else {
                break
            }
        }
        return cur
    }

    public static func lookupRates(
        for modelStr: String,
        source: AgentSource,
        pricing: NativePricingCatalog = .fallback
    ) -> ExternalTokenRates {
        let trimmed = CoreKit.trim(modelStr)
        if !trimmed.isEmpty {
            if let hit = pricing.lookupLiteLLMPricing(trimmed) {
                return ExternalTokenRates(from: hit)
            }
            let dotStripped = stripDotProviderPrefixes(trimmed)
            if dotStripped != trimmed, let hit = pricing.lookupLiteLLMPricing(dotStripped) {
                return ExternalTokenRates(from: hit)
            }
            let lower = trimmed.lowercased()
            let bareSlash = lower.lastIndex(of: "/").map { String(lower[lower.index(after: $0)...]) } ?? lower
            let bare = stripDotProviderPrefixes(bareSlash)
            let bareHyphen = bare.contains("claude") ? bare.replacingOccurrences(of: ".", with: "-") : bare
            for (pat, rates) in fallbackFamilyPricing {
                if NativePricingCatalog.fnmatchCase(bare, pattern: pat)
                    || NativePricingCatalog.fnmatchCase(bareHyphen, pattern: pat)
                    || NativePricingCatalog.fnmatchCase(lower, pattern: pat) {
                    return rates
                }
            }
        }
        let bucket = ExternalModelBucket.classify(trimmed, source: source)
        return fallbackBucketPricing[bucket] ?? fallbackBucketPricing[.externalOther]!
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

        p.sessionId = rawId ?? rawSessionId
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
        var stepCount = 0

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

            // Fast O(1) header path for standard Codex JSONL lines
            if let fast = matchCodexFastHead(buf, start: s, end: e, wantUserSnippet: firstMsg.isEmpty) {
                recordEpoch(fast.ts.epochSec)
                if fast.typeKind == 99 { continue }

                var payloadOpt: CodexPayloadParsed? = nil
                if fast.payloadStart >= 0 {
                    var pi = fast.payloadStart
                    payloadOpt = parseCodexPayload(buf, &pi, e, wantUserSnippet: firstMsg.isEmpty)
                } else if let full = scanCodexFullLine(buf, start: s, end: e, wantUserSnippet: firstMsg.isEmpty) {
                    payloadOpt = full.payload
                }
                guard let pl = payloadOpt else { continue }

                switch fast.typeKind {
                case 1: // session_meta
                    if let sid = pl.sessionId, !sid.isEmpty { sessionId = sid }
                    if let c = pl.cwd, !c.isEmpty { cwd = c }
                case 2: // turn_context
                    if let m = pl.model, !m.isEmpty, !m.hasPrefix("<") {
                        let b = ExternalModelBucket.classify(m, source: .codex)
                        currentBucket = b
                        modelEvents.append((fast.ts.epochSec, b))
                    }
                    let cwdOv = (pl.cwd == cwd) ? nil : pl.cwd
                    codexEvents.append(CodexRawLedgerEvent(
                        epochSec: fast.ts.epochSec, microsec: fast.ts.microsec, kind: .turnContext,
                        model: pl.model, cwd: cwdOv, turnHash: pl.turnHash
                    ))
                case 3: // token_usage_record
                    if let cb = currentBucket { modelEvents.append((fast.ts.epochSec, cb)) }
                    stepCount &+= 1
                    codexEvents.append(CodexRawLedgerEvent(
                        epochSec: fast.ts.epochSec, microsec: fast.ts.microsec, kind: .tokenUsageRecord,
                        turnHash: pl.turnHash, respHashLo: pl.respHashLo, respHashHi: pl.respHashHi, threadHash: pl.threadHash,
                        usage: pl.usage, totalUsage: pl.totalUsage
                    ))
                case 4: // event_msg
                    if pl.payloadType == "token_count" {
                        guard pl.hasInfoDict else { continue }
                        if let cb = currentBucket { modelEvents.append((fast.ts.epochSec, cb)) }
                        stepCount &+= 1
                        codexEvents.append(CodexRawLedgerEvent(
                            epochSec: fast.ts.epochSec, microsec: fast.ts.microsec, kind: .legacyTokenCount,
                            usage: pl.usage, totalUsage: pl.totalUsage,
                            hadInvalidUsage: pl.hadRawUsage && pl.usage == nil,
                            hadInvalidTotal: pl.hadRawTotal && pl.totalUsage == nil
                        ))
                    } else if firstMsg.isEmpty, let snip = pl.userSnippet {
                        let cleaned = cleanTitleSnippet(snip, homeDir: homeDir, maxLen: 80)
                        if !cleaned.isEmpty { firstMsg = cleaned }
                    }
                case 5: // response_item (only reaches here when firstMsg is empty & role=="user")
                    if firstMsg.isEmpty, let snip = pl.userSnippet {
                        let cleaned = cleanTitleSnippet(snip, homeDir: homeDir, maxLen: 80)
                        if !cleaned.isEmpty { firstMsg = cleaned }
                    }
                default:
                    break
                }
                continue
            }

            // General fallback for non-standard whitespace/key ordering (e.g., hand-crafted JSONL)
            while s < e && ExtJSONScanner.isJSONWS(buf[s]) { s &+= 1 }
            while e > s && ExtJSONScanner.isJSONWS(buf[e &- 1]) { e &-= 1 }
            guard e > s, buf[s] == 0x7B, buf[e &- 1] == 0x7D,
                  let parsed = scanCodexFullLine(buf, start: s, end: e, wantUserSnippet: firstMsg.isEmpty) else { continue }
            if let ts = parsed.ts {
                recordEpoch(ts.epochSec)
            }
            guard let pl = parsed.payload else { continue }
            if parsed.typeKind == 1 {
                if let sid = pl.sessionId, !sid.isEmpty { sessionId = sid }
                if let c = pl.cwd, !c.isEmpty { cwd = c }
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
                if let cb = currentBucket { modelEvents.append((ts.epochSec, cb)) }
                stepCount &+= 1
                codexEvents.append(CodexRawLedgerEvent(
                    epochSec: ts.epochSec, microsec: ts.microsec, kind: .tokenUsageRecord,
                    turnHash: pl.turnHash, respHashLo: pl.respHashLo, respHashHi: pl.respHashHi, threadHash: pl.threadHash,
                    usage: pl.usage, totalUsage: pl.totalUsage
                ))
            case 4:
                if pl.payloadType == "token_count", pl.hasInfoDict {
                    if let cb = currentBucket { modelEvents.append((ts.epochSec, cb)) }
                    stepCount &+= 1
                    codexEvents.append(CodexRawLedgerEvent(
                        epochSec: ts.epochSec, microsec: ts.microsec, kind: .legacyTokenCount,
                        usage: pl.usage, totalUsage: pl.totalUsage,
                        hadInvalidUsage: pl.hadRawUsage && pl.usage == nil,
                        hadInvalidTotal: pl.hadRawTotal && pl.totalUsage == nil
                    ))
                }
            default:
                break
            }
        }

        if sessionId.isEmpty { sessionId = "missing-meta:\(fileStem)" }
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
            isSubagent: false,
            stepCount: stepCount,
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

    // MARK: - Codex Cross-File Deduplication Ledger (Exact Parity with local-cc-cost/scripts/analyze_usage.py)

    public static func resolveCodexLedger(
        entries: [ExternalParsedFileEntry],
        timeZone: TimeZone = .current
    ) -> [CodexResolvedEvent] {
        guard !entries.isEmpty else { return [] }

        // Group by sessionId preserving deterministic file path order
        let sortedEntries = entries.sorted { $0.path < $1.path }
        var sessionOrder: [String] = []
        var sessions: [String: (cwd: String, events: [CodexRawLedgerEvent])] = [:]
        sessions.reserveCapacity(sortedEntries.count)
        for e in sortedEntries where e.source == .codex {
            if var cur = sessions[e.sessionId] {
                if cur.cwd == "unknown" && e.cwd != "unknown" { cur.cwd = e.cwd }
                cur.events.append(contentsOf: e.codexEvents)
                sessions[e.sessionId] = cur
            } else {
                sessionOrder.append(e.sessionId)
                sessions[e.sessionId] = (cwd: e.cwd, events: e.codexEvents)
            }
        }

        // Prefer original threads (`thread_id == session_id`) when a fork includes copied response records.
        let orderedSessions: [(sid: String, order: Int, isOrig: Bool)] = sessionOrder.enumerated().map { idx, sid in
            let evs = sessions[sid]!.events
            let sidHash = nonZeroHash64(sid)
            let isOrig = sidHash != 0 && evs.contains { $0.kind == .tokenUsageRecord && $0.threadHash == sidHash }
            return (sid, idx, isOrig)
        }.sorted { a, b in
            if a.isOrig != b.isOrig { return a.isOrig && !b.isOrig }
            return a.order < b.order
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

        struct RespHash128: Hashable {
            let lo: UInt64
            let hi: UInt64
        }

        var globalResponseIds = Set<RespHash128>()
        var ledger: [CodexResolvedEvent] = []
        ledger.reserveCapacity(min(1024, entries.count &* 8))

        for item in orderedSessions {
            let sid = item.sid
            let sess = sessions[sid]!
            guard !sess.events.isEmpty else { continue }

            var recordTurns = Set<UInt64>()
            for ev in sess.events where ev.kind == .tokenUsageRecord {
                if (ev.respHashLo != 0 || ev.respHashHi != 0), ev.usage != nil {
                    recordTurns.insert(ev.turnHash)
                }
            }

            let sortedEvents = sess.events.sorted { a, b in
                if a.epochSec != b.epochSec { return a.epochSec < b.epochSec }
                if a.microsec != b.microsec { return a.microsec < b.microsec }
                return a.kind.rawValue < b.kind.rawValue
            }

            var model = "unknown"
            var cwd = sess.cwd
            var previous: CodexUsageCounts? = nil
            var currentTurn: UInt64 = 0
            var seenRows = Set<CodexRawLedgerEvent>()
            seenRows.reserveCapacity(sortedEvents.count)
            var turnModels: [UInt64: String] = [:]
            var legacyCheckpoints = Set<CodexUsageCounts>()

            // Sequential cache-cliff tracker per session
            var prevUncached = 0
            var prevCacheRead = 0
            var hasPrevTurn = false

            for ev in sortedEvents {
                guard seenRows.insert(ev).inserted else { continue }

                switch ev.kind {
                case .turnContext:
                    model = (ev.model?.isEmpty == false) ? ev.model! : "unknown"
                    if let c = ev.cwd, !c.isEmpty { cwd = c }
                    currentTurn = ev.turnHash
                    if currentTurn != 0 {
                        turnModels[currentTurn] = model
                    }
                    continue

                case .tokenUsageRecord:
                    guard (ev.respHashLo != 0 || ev.respHashHi != 0), let last = ev.usage else { continue }
                    guard globalResponseIds.insert(RespHash128(lo: ev.respHashLo, hi: ev.respHashHi)).inserted else { continue }
                    let delta = last
                    guard !delta.isAllZero else { continue }
                    guard delta.cachedInputTokens <= delta.inputTokens,
                          delta.reasoningOutputTokens <= delta.outputTokens else { continue }

                    let evModel = (ev.turnHash != 0 ? turnModels[ev.turnHash] : nil) ?? model
                    let uncached = max(0, delta.inputTokens &- delta.cachedInputTokens)
                    let cr = delta.cachedInputTokens
                    let cw = delta.cacheWriteInputTokens
                    let out = delta.outputTokens
                    let (isCliff, excess): (Bool, Int) = hasPrevTurn
                        ? NativeScannerLogic.cacheCliffExcessTokens(prevInput: prevUncached, prevCacheRead: prevCacheRead, currInput: uncached, currCacheRead: cr)
                        : (false, 0)
                    prevUncached = uncached
                    prevCacheRead = cr
                    hasPrevTurn = true

                    ledger.append(CodexResolvedEvent(
                        sessionId: sid,
                        cwd: cwd,
                        model: evModel,
                        epochSec: ev.epochSec,
                        dayKey: dayKeyFor(ev.epochSec),
                        uncachedInputTokens: uncached,
                        cacheReadTokens: cr,
                        cacheWriteTokens: cw,
                        outputTokens: out,
                        reasoningOutputTokens: delta.reasoningOutputTokens,
                        cliffExcessTokens: excess,
                        isCacheCliff: isCliff
                    ))

                case .legacyTokenCount:
                    if ev.hadInvalidTotal || ev.hadInvalidUsage { continue }
                    let total = ev.totalUsage
                    let last = ev.usage
                    if total == nil && last == nil { continue }

                    if let t = total {
                        guard legacyCheckpoints.insert(t).inserted else { continue }
                    }

                    let delta: CodexUsageCounts
                    if let t = total {
                        if let prev = previous {
                            if t.inputTokens < prev.inputTokens || t.outputTokens < prev.outputTokens || t.totalTokens < prev.totalTokens {
                                delta = last ?? t
                            } else {
                                delta = CodexUsageCounts(
                                    inputTokens: max(0, t.inputTokens &- prev.inputTokens),
                                    cachedInputTokens: max(0, t.cachedInputTokens &- prev.cachedInputTokens),
                                    cacheWriteInputTokens: max(0, t.cacheWriteInputTokens &- prev.cacheWriteInputTokens),
                                    outputTokens: max(0, t.outputTokens &- prev.outputTokens),
                                    reasoningOutputTokens: max(0, t.reasoningOutputTokens &- prev.reasoningOutputTokens),
                                    totalTokens: max(0, t.totalTokens &- prev.totalTokens)
                                )
                            }
                        } else {
                            // First cumulative total may include inherited fork history; prefer `last_token_usage`.
                            delta = last ?? t
                        }
                        previous = t
                    } else {
                        let d = last!
                        delta = d
                        let base = previous ?? .zero
                        previous = CodexUsageCounts(
                            inputTokens: base.inputTokens &+ d.inputTokens,
                            cachedInputTokens: base.cachedInputTokens &+ d.cachedInputTokens,
                            cacheWriteInputTokens: base.cacheWriteInputTokens &+ d.cacheWriteInputTokens,
                            outputTokens: base.outputTokens &+ d.outputTokens,
                            reasoningOutputTokens: base.reasoningOutputTokens &+ d.reasoningOutputTokens,
                            totalTokens: base.totalTokens &+ d.totalTokens
                        )
                    }

                    // Turns with valid token_usage_records supersede legacy events while keeping baselines advancing.
                    if !recordTurns.isEmpty && (recordTurns.contains(currentTurn) || recordTurns.contains(0) || currentTurn == 0) {
                        continue
                    }
                    guard !delta.isAllZero else { continue }
                    guard delta.cachedInputTokens <= delta.inputTokens,
                          delta.reasoningOutputTokens <= delta.outputTokens else { continue }

                    let evModel = (ev.turnHash != 0 ? turnModels[ev.turnHash] : nil) ?? model
                    let uncached = max(0, delta.inputTokens &- delta.cachedInputTokens)
                    let cr = delta.cachedInputTokens
                    let cw = delta.cacheWriteInputTokens
                    let out = delta.outputTokens
                    let (isCliff, excess): (Bool, Int) = hasPrevTurn
                        ? NativeScannerLogic.cacheCliffExcessTokens(prevInput: prevUncached, prevCacheRead: prevCacheRead, currInput: uncached, currCacheRead: cr)
                        : (false, 0)
                    prevUncached = uncached
                    prevCacheRead = cr
                    hasPrevTurn = true

                    ledger.append(CodexResolvedEvent(
                        sessionId: sid,
                        cwd: cwd,
                        model: evModel,
                        epochSec: ev.epochSec,
                        dayKey: dayKeyFor(ev.epochSec),
                        uncachedInputTokens: uncached,
                        cacheReadTokens: cr,
                        cacheWriteTokens: cw,
                        outputTokens: out,
                        reasoningOutputTokens: delta.reasoningOutputTokens,
                        cliffExcessTokens: excess,
                        isCacheCliff: isCliff
                    ))
                }
            }
        }

        return ledger.sorted { $0.epochSec < $1.epochSec }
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
                    dayUTCSecs[curKey, default: 0] &+= (eEp &- sEp)
                }
                continue
            }
            for piece in tzCache.splitEpochInterval(startEpoch: sEp, endEpoch: eEp) {
                if inRange(piece.dayKey) {
                    dayPieces[piece.dayKey, default: []].append((piece.wallStart, piece.wallEnd, mdl))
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
            days[dk] = DayTimeUsage(intervals: union, totalSeconds: clampedSecs)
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

        switch source {
        case .codex:
            let ledger = resolveCodexLedger(entries: sourceEntries, timeZone: timeZone)
            // Group session presence per workspace (period-wide and per-day)
            var sessWsTotals: [String: (ws: String, cost: Double, comp: Double, tokens: Int)] = [:]
            var daySessWs: [String: [String: (ws: String, cost: Double, comp: Double, tokens: Int)]] = [:]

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
                var sw = sessWsTotals[ev.sessionId] ?? (ws, 0.0, 0.0, 0)
                if sw.ws == "unknown" && ws != "unknown" { sw.ws = ws }
                neumaierAdd(&sw.cost, &sw.comp, cost)
                sw.tokens &+= evTokens
                sessWsTotals[ev.sessionId] = sw

                var dsMap = daySessWs[ev.dayKey] ?? [:]
                var dsw = dsMap[ev.sessionId] ?? (ws, 0.0, 0.0, 0)
                if dsw.ws == "unknown" && ws != "unknown" { dsw.ws = ws }
                neumaierAdd(&dsw.cost, &dsw.comp, cost)
                dsw.tokens &+= evTokens
                dsMap[ev.sessionId] = dsw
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
            hasAnyLocalData: true
        )
    }

    public static func streamCodexLedgerFromMapped(
        index: ExternalMappedCacheIndex,
        slots: [Int],
        timeZone: TimeZone = .current,
        emit: (CodexResolvedEvent) -> Void
    ) {
        guard !slots.isEmpty else { return }
        let sortedSlots = slots.sorted { index.headers[$0].path < index.headers[$1].path }
        var sessionOrder: [String] = []
        var sessions: [String: (cwd: String, slots: [Int], isOrig: Bool)] = [:]
        sessions.reserveCapacity(sortedSlots.count)

        for slot in sortedSlots {
            let h = index.headers[slot]
            guard h.source == .codex else { continue }
            if var cur = sessions[h.sessionId] {
                if cur.cwd == "unknown" && h.cwd != "unknown" { cur.cwd = h.cwd }
                if h.hasOwnCodexThread { cur.isOrig = true }
                cur.slots.append(slot)
                sessions[h.sessionId] = cur
            } else {
                sessionOrder.append(h.sessionId)
                sessions[h.sessionId] = (cwd: h.cwd, slots: [slot], isOrig: h.hasOwnCodexThread)
            }
        }

        let orderedSids: [String] = sessionOrder.enumerated().map { idx, sid in
            (sid: sid, order: idx, isOrig: sessions[sid]!.isOrig)
        }.sorted { a, b in
            if a.isOrig != b.isOrig { return a.isOrig && !b.isOrig }
            return a.order < b.order
        }.map(\.sid)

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

        struct RespHash128: Hashable {
            let lo: UInt64
            let hi: UInt64
        }

        var globalResponseIds = Set<RespHash128>()
        let scratchCap = min(1024, max(32, sortedSlots.count &* 48))
        let turnCap = min(512, max(16, sortedSlots.count &* 24))
        var evBuf: [CodexRawLedgerEvent] = []
        evBuf.reserveCapacity(scratchCap)
        var seenRows = Set<CodexRawLedgerEvent>(minimumCapacity: scratchCap)
        var recordTurns = Set<UInt64>(minimumCapacity: turnCap)
        var turnModels: [UInt64: String] = [:]
        turnModels.reserveCapacity(turnCap)
        var legacyCheckpoints = Set<CodexUsageCounts>(minimumCapacity: turnCap)

        for sid in orderedSids {
            let sess = sessions[sid]!
            evBuf.removeAll(keepingCapacity: true)
            for slot in sess.slots {
                _ = index.appendCodexEvents(at: slot, into: &evBuf)
            }
            guard !evBuf.isEmpty else { continue }

            recordTurns.removeAll(keepingCapacity: true)
            for ev in evBuf where ev.kind == .tokenUsageRecord {
                if (ev.respHashLo != 0 || ev.respHashHi != 0), ev.usage != nil {
                    recordTurns.insert(ev.turnHash)
                }
            }

            evBuf.sort { a, b in
                if a.epochSec != b.epochSec { return a.epochSec < b.epochSec }
                if a.microsec != b.microsec { return a.microsec < b.microsec }
                return a.kind.rawValue < b.kind.rawValue
            }

            var model = "unknown"
            var cwd = sess.cwd
            var previous: CodexUsageCounts? = nil
            var currentTurn: UInt64 = 0
            seenRows.removeAll(keepingCapacity: true)
            turnModels.removeAll(keepingCapacity: true)
            legacyCheckpoints.removeAll(keepingCapacity: true)

            var prevUncached = 0
            var prevCacheRead = 0
            var hasPrevTurn = false

            for ev in evBuf {
                guard seenRows.insert(ev).inserted else { continue }

                switch ev.kind {
                case .turnContext:
                    model = (ev.model?.isEmpty == false) ? ev.model! : "unknown"
                    if let c = ev.cwd, !c.isEmpty { cwd = c }
                    currentTurn = ev.turnHash
                    if currentTurn != 0 { turnModels[currentTurn] = model }
                    continue

                case .tokenUsageRecord:
                    guard (ev.respHashLo != 0 || ev.respHashHi != 0), let last = ev.usage else { continue }
                    guard globalResponseIds.insert(RespHash128(lo: ev.respHashLo, hi: ev.respHashHi)).inserted else { continue }
                    let delta = last
                    guard !delta.isAllZero,
                          delta.cachedInputTokens <= delta.inputTokens,
                          delta.reasoningOutputTokens <= delta.outputTokens else { continue }

                    let evModel = (ev.turnHash != 0 ? turnModels[ev.turnHash] : nil) ?? model
                    let uncached = max(0, delta.inputTokens &- delta.cachedInputTokens)
                    let cr = delta.cachedInputTokens
                    let cw = delta.cacheWriteInputTokens
                    let out = delta.outputTokens
                    let (isCliff, excess): (Bool, Int) = hasPrevTurn
                        ? NativeScannerLogic.cacheCliffExcessTokens(prevInput: prevUncached, prevCacheRead: prevCacheRead, currInput: uncached, currCacheRead: cr)
                        : (false, 0)
                    prevUncached = uncached
                    prevCacheRead = cr
                    hasPrevTurn = true

                    emit(CodexResolvedEvent(
                        sessionId: sid, cwd: cwd, model: evModel, epochSec: ev.epochSec, dayKey: dayKeyFor(ev.epochSec),
                        uncachedInputTokens: uncached, cacheReadTokens: cr, cacheWriteTokens: cw,
                        outputTokens: out, reasoningOutputTokens: delta.reasoningOutputTokens,
                        cliffExcessTokens: excess, isCacheCliff: isCliff
                    ))

                case .legacyTokenCount:
                    if ev.hadInvalidTotal || ev.hadInvalidUsage { continue }
                    let total = ev.totalUsage
                    let last = ev.usage
                    if total == nil && last == nil { continue }
                    if let t = total {
                        guard legacyCheckpoints.insert(t).inserted else { continue }
                    }

                    let delta: CodexUsageCounts
                    if let t = total {
                        if let prev = previous {
                            if t.inputTokens < prev.inputTokens || t.outputTokens < prev.outputTokens || t.totalTokens < prev.totalTokens {
                                delta = last ?? t
                            } else {
                                delta = CodexUsageCounts(
                                    inputTokens: max(0, t.inputTokens &- prev.inputTokens),
                                    cachedInputTokens: max(0, t.cachedInputTokens &- prev.cachedInputTokens),
                                    cacheWriteInputTokens: max(0, t.cacheWriteInputTokens &- prev.cacheWriteInputTokens),
                                    outputTokens: max(0, t.outputTokens &- prev.outputTokens),
                                    reasoningOutputTokens: max(0, t.reasoningOutputTokens &- prev.reasoningOutputTokens),
                                    totalTokens: max(0, t.totalTokens &- prev.totalTokens)
                                )
                            }
                        } else {
                            delta = last ?? t
                        }
                        previous = t
                    } else {
                        let d = last!
                        delta = d
                        let base = previous ?? .zero
                        previous = CodexUsageCounts(
                            inputTokens: base.inputTokens &+ d.inputTokens,
                            cachedInputTokens: base.cachedInputTokens &+ d.cachedInputTokens,
                            cacheWriteInputTokens: base.cacheWriteInputTokens &+ d.cacheWriteInputTokens,
                            outputTokens: base.outputTokens &+ d.outputTokens,
                            reasoningOutputTokens: base.reasoningOutputTokens &+ d.reasoningOutputTokens,
                            totalTokens: base.totalTokens &+ d.totalTokens
                        )
                    }

                    if !recordTurns.isEmpty && (recordTurns.contains(currentTurn) || recordTurns.contains(0) || currentTurn == 0) {
                        continue
                    }
                    guard !delta.isAllZero,
                          delta.cachedInputTokens <= delta.inputTokens,
                          delta.reasoningOutputTokens <= delta.outputTokens else { continue }

                    let evModel = (ev.turnHash != 0 ? turnModels[ev.turnHash] : nil) ?? model
                    let uncached = max(0, delta.inputTokens &- delta.cachedInputTokens)
                    let cr = delta.cachedInputTokens
                    let cw = delta.cacheWriteInputTokens
                    let out = delta.outputTokens
                    let (isCliff, excess): (Bool, Int) = hasPrevTurn
                        ? NativeScannerLogic.cacheCliffExcessTokens(prevInput: prevUncached, prevCacheRead: prevCacheRead, currInput: uncached, currCacheRead: cr)
                        : (false, 0)
                    prevUncached = uncached
                    prevCacheRead = cr
                    hasPrevTurn = true

                    emit(CodexResolvedEvent(
                        sessionId: sid, cwd: cwd, model: evModel, epochSec: ev.epochSec, dayKey: dayKeyFor(ev.epochSec),
                        uncachedInputTokens: uncached, cacheReadTokens: cr, cacheWriteTokens: cw,
                        outputTokens: out, reasoningOutputTokens: delta.reasoningOutputTokens,
                        cliffExcessTokens: excess, isCacheCliff: isCliff
                    ))
                }
            }
        }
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
        var sessWsTotals: [String: (ws: String, cost: Double, comp: Double, tokens: Int)] = [:]
        var daySessWs: [String: [String: (ws: String, cost: Double, comp: Double, tokens: Int)]] = [:]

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
            var sw = sessWsTotals[ev.sessionId] ?? (ws, 0.0, 0.0, 0)
            if sw.ws == "unknown" && ws != "unknown" { sw.ws = ws }
            neumaierAdd(&sw.cost, &sw.comp, cost)
            sw.tokens &+= evTokens
            sessWsTotals[ev.sessionId] = sw

            var dsMap = daySessWs[ev.dayKey] ?? [:]
            var dsw = dsMap[ev.sessionId] ?? (ws, 0.0, 0.0, 0)
            if dsw.ws == "unknown" && ws != "unknown" { dsw.ws = ws }
            neumaierAdd(&dsw.cost, &dsw.comp, cost)
            dsw.tokens &+= evTokens
            dsMap[ev.sessionId] = dsw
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
            time: TimeData(gapMinutes: gapMinutes, days: timeDays), hasAnyLocalData: true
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
        switch source {
        case .codex:       return "cdx:\(cleanRaw)"
        case .claudeCode:  return "cc:\(cleanRaw)"
        case .antigravity: return cleanRaw
        }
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

        var metaBySid: [String: (cwd: String, title: String, firstTs: Int, lastTs: Int, subagentCount: Int, timeIvs: [NativeTimeIntervalTriple])] = [:]
        for e in sourceEntries {
            var cur = metaBySid[e.sessionId] ?? (e.cwd, "", Int.max, 0, 0, [])
            if cur.cwd == "unknown" && e.cwd != "unknown" { cur.cwd = e.cwd }
            if cur.title.isEmpty && !e.firstMsg.isEmpty { cur.title = e.firstMsg }
            if let f = e.firstTsEpoch, f < cur.firstTs { cur.firstTs = f }
            if let l = e.lastTsEpoch, l > cur.lastTs { cur.lastTs = l }
            if e.isSubagent { cur.subagentCount &+= 1 }
            cur.timeIvs.append(contentsOf: e.time)
            metaBySid[e.sessionId] = cur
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
                var acc = accBySid[ev.sessionId] ?? SessAccum()
                neumaierAdd(&acc.cost, &acc.comp, cost)
                acc.tokens &+= toks
                acc.bucketTokens[b, default: 0] &+= toks
                if ev.epochSec < acc.minEpoch { acc.minEpoch = ev.epochSec }
                if ev.epochSec > acc.maxEpoch { acc.maxEpoch = ev.epochSec }
                accBySid[ev.sessionId] = acc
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
                isLive: liveSessionIds.contains(nsId) || liveSessionIds.contains(sid),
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
            var acc = accBySid[ev.sessionId] ?? SessAccum()
            neumaierAdd(&acc.cost, &acc.comp, cost)
            acc.tokens &+= toks
            acc.bucketTokens[b, default: 0] &+= toks
            if ev.epochSec < acc.minEpoch { acc.minEpoch = ev.epochSec }
            if ev.epochSec > acc.maxEpoch { acc.maxEpoch = ev.epochSec }
            accBySid[ev.sessionId] = acc
        }

        guard !accBySid.isEmpty else { return [] }

        var metaBySid: [String: (cwd: String, title: String, firstTs: Int, lastTs: Int, subagentCount: Int, slots: [Int])] = [:]
        let sortedSlots = targetSlots.sorted { index.headers[$0].path < index.headers[$1].path }
        for slot in sortedSlots {
            let h = index.headers[slot]
            guard h.source == .codex, accBySid[h.sessionId] != nil else { continue }
            var cur = metaBySid[h.sessionId] ?? (h.cwd, "", Int.max, 0, 0, [])
            if cur.cwd == "unknown" && h.cwd != "unknown" { cur.cwd = h.cwd }
            if cur.title.isEmpty && !h.firstMsg.isEmpty { cur.title = h.firstMsg }
            if let f = h.firstTsEpoch, f < cur.firstTs { cur.firstTs = f }
            if let l = h.lastTsEpoch, l > cur.lastTs { cur.lastTs = l }
            if h.isSubagent { cur.subagentCount &+= 1 }
            cur.slots.append(slot)
            metaBySid[h.sessionId] = cur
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
                isLive: liveSessionIds.contains(nsId) || liveSessionIds.contains(sid),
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

        var bySid: [String: (cwd: String, title: String, startTs: Double, lastTs: Double, steps: Int, subagents: Int)] = [:]
        for e in sourceEntries {
            let mtimeSec = Double(e.mtimeNs) * 1e-9
            let start = e.firstTsEpoch.map(Double.init) ?? mtimeSec
            let end = e.lastTsEpoch.map(Double.init) ?? mtimeSec
            var cur = bySid[e.sessionId] ?? (e.cwd, "", start, end, 0, 0)
            if cur.cwd == "unknown" && e.cwd != "unknown" { cur.cwd = e.cwd }
            if cur.title.isEmpty && !e.firstMsg.isEmpty { cur.title = e.firstMsg }
            if start > 0 && (cur.startTs == 0 || start < cur.startTs) { cur.startTs = start }
            if end > cur.lastTs { cur.lastTs = end }
            cur.steps &+= e.stepCount
            if e.isSubagent { cur.subagents &+= 1 }
            bySid[e.sessionId] = cur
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
                stepCount: max(1, m.steps),
                isLive: liveSessionIds.contains(nsId) || liveSessionIds.contains(sid),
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

    private static func forEachJSONLObject(_ data: Data, _ body: ([String: Any]) -> Void) {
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
                if e > s && base[s] == 0x7B && base[e &- 1] == 0x7D {
                    let slice = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base.advanced(by: s)), count: e &- s, deallocator: .none)
                    if let obj = CoreKit.jsonDict(slice) {
                        body(obj)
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
        var steps: [ReplayRawStep] = []
        var cwd = workspacePath ?? ""
        var title = ""
        var currentModel: String? = nil
        var turnModels: [String: String] = [:]
        var seenResponseIds = Set<String>()
        var stepIdx = 0

        forEachJSONLObject(data) { obj in
            guard let type = obj["type"] as? String, let pl = obj["payload"] as? [String: Any] else { return }
            if type == "session_meta" {
                if let c = CoreKit.nonEmpty(pl["cwd"] as? String), cwd.isEmpty { cwd = c }
                return
            }
            guard let tsStr = obj["timestamp"] as? String,
                  let ts = AppDate.parseISO8601(tsStr)?.timeIntervalSince1970, ts > 0 else { return }
            let effWorkspace = cwd.isEmpty ? workspacePath : cwd

            switch type {
            case "turn_context":
                if let m = CoreKit.nonEmpty(pl["model"] as? String) { currentModel = m }
                if let c = CoreKit.nonEmpty(pl["cwd"] as? String) { cwd = c }
                if let tid = CoreKit.nonEmpty(pl["turn_id"] as? String), let m = currentModel { turnModels[tid] = m }

            case "token_usage_record":
                guard let rid = CoreKit.nonEmpty(pl["response_id"] as? String), seenResponseIds.insert(rid).inserted,
                      let u = pl["usage"] as? [String: Any] else { return }
                let inpRaw = max(0, u["input_tokens"] as? Int ?? 0)
                let cr = max(0, u["cached_input_tokens"] as? Int ?? 0)
                let cw = max(0, u["cache_write_input_tokens"] as? Int ?? 0)
                let out = max(0, u["output_tokens"] as? Int ?? 0)
                let reason = max(0, u["reasoning_output_tokens"] as? Int ?? 0)
                let uncached = max(0, inpRaw - cr)
                let tid = pl["turn_id"] as? String
                let mdl = tid.flatMap { turnModels[$0] } ?? currentModel
                steps.append(ReplayRawStep(
                    stepIndex: stepIdx, timestamp: ts, type: "PLANNER_RESPONSE", status: "DONE", model: mdl,
                    inputTokens: uncached, cacheReadTokens: cr, cacheWriteTokens: cw, outputTokens: out,
                    thinkingTokens: reason, responseTokens: max(0, out - reason)
                ))
                stepIdx += 1

            case "event_msg":
                guard let et = pl["type"] as? String else { return }
                switch et {
                case "user_message":
                    if title.isEmpty, let msg = pl["message"] as? String, !isCodexBoilerplateText(msg) {
                        title = cleanTitleSnippet(msg, homeDir: homeDir, maxLen: 64)
                    }
                    steps.append(ReplayRawStep(stepIndex: stepIdx, timestamp: ts, type: "USER_INPUT", status: "DONE"))
                    stepIdx += 1

                case "item_completed":
                    guard let item = pl["item"] as? [String: Any], let itype = item["type"] as? String else { return }
                    switch itype {
                    case "UserMessage":
                        if title.isEmpty, let content = item["content"] as? [[String: Any]] {
                            for part in content {
                                if let txt = part["text"] as? String, !isCodexBoilerplateText(txt) {
                                    title = cleanTitleSnippet(txt, homeDir: homeDir, maxLen: 64)
                                    break
                                }
                            }
                        }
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
                        let exitCode = item["exit_code"] as? Int ?? 0
                        let isErr = exitCode != 0
                        var dur = 0.0
                        if let d = item["duration"] as? [String: Any] {
                            dur = Double(max(0, d["secs"] as? Int ?? 0)) + Double(max(0, d["nanos"] as? Int ?? 0)) * 1e-9
                        }
                        steps.append(ReplayRawStep(
                            stepIndex: stepIdx, timestamp: ts, type: "GENERIC", status: isErr ? "ERROR" : "DONE",
                            model: currentModel, toolNames: ["run_command"], toolSec: dur, hasErrorDetails: isErr,
                            commands: cmds, errorCategory: isErr ? "EXIT_ERROR" : nil
                        ))
                        stepIdx += 1

                    case "FileChange":
                        var edited: [String] = []
                        var seen = Set<String>()
                        if let changes = item["changes"] as? [String: Any] {
                            for rawPath in changes.keys.sorted() {
                                appendUniqueSanitized(ReplayLogic.sanitizeFilePath(rawPath, workspacePath: effWorkspace, homeDir: homeDir), to: &edited, seen: &seen, limit: 12)
                            }
                        }
                        steps.append(ReplayRawStep(
                            stepIndex: stepIdx, timestamp: ts, type: "GENERIC", status: "DONE",
                            model: currentModel, toolNames: ["edit_file"], editedFiles: edited
                        ))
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

                case "turn_aborted", "error":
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
                if rt == "message", (pl["role"] as? String) == "user" {
                    if title.isEmpty, let content = pl["content"] as? [[String: Any]] {
                        for part in content {
                            if let txt = part["text"] as? String, !isCodexBoilerplateText(txt) {
                                title = cleanTitleSnippet(txt, homeDir: homeDir, maxLen: 64)
                                break
                            }
                        }
                    }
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
                        stepIndex: stepIdx, timestamp: ts, type: "GENERIC", status: "DONE",
                        model: currentModel, toolNames: [name],
                        editedFiles: edited, readFiles: read, commands: cmds
                    ))
                    stepIdx += 1
                }

            default:
                break
            }
        }
        return (steps, cwd, title)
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
        pricing: NativePricingCatalog = .fallback
    ) -> ReplayTimeline? {
        guard !steps.isEmpty else { return nil }
        let wsLabel = ReplayLogic.resolveWorkspaceDisplayName(workspacePath, homeDir: homeDir)
        let cleanTitle = cleanTitleSnippet(title, homeDir: homeDir, maxLen: 64)
        let meta = ReplayMissionMeta(
            conversationId: missionId,
            title: cleanTitle.isEmpty ? "\(source.displayName) \(missionId.prefix(12))" : cleanTitle,
            workspaceLabel: wsLabel
        )
        let base = ReplayLogic.buildTimeline(meta: meta, rootSteps: steps, children: [], boardEvents: [])
        guard !base.tracks.isEmpty else { return nil }

        // Recompute exact external cost across steps using calibrated external pricing
        var exactCost = 0.0, exactComp = 0.0
        var dominantBucketCounts: [ExternalModelBucket: Int] = [:]
        for s in steps {
            if let m = s.model, !m.isEmpty {
                let b = ExternalModelBucket.classify(m, source: source)
                let toks = max(0, s.inputTokens) + max(0, s.cacheReadTokens) + max(0, s.cacheWriteTokens) + max(0, s.outputTokens)
                dominantBucketCounts[b, default: 0] += max(1, toks)
                let rates = lookupRates(for: m, source: source, pricing: pricing)
                neumaierAdd(&exactCost, &exactComp, rates.costUSD(
                    input: s.inputTokens, output: s.outputTokens, cacheWrite: s.cacheWriteTokens, cacheRead: s.cacheReadTokens
                ))
            }
        }
        let bestBucket = dominantBucketCounts.max(by: { $0.value < $1.value })?.key ?? .externalOther
        let totalCostUSD = NativeScannerLogic.safeCost(exactCost + exactComp)
        let scale = base.totalCostUSD > 0 ? (totalCostUSD / base.totalCostUSD) : 0.0
        let retryWasteUSD = base.totalCostUSD > 0 ? NativeScannerLogic.safeCost(base.retryWasteUSD * scale) : 0.0
        let retryPct = totalCostUSD > 0 ? min(100, max(0, Int((retryWasteUSD / totalCostUSD * 100.0).rounded()))) : 0

        let adjustedTracks: [ReplayTrack] = base.tracks.map { t in
            let segs = t.segments.map { seg in
                ReplaySegment(
                    id: seg.id, kind: seg.kind, startSec: seg.startSec, endSec: seg.endSec,
                    stepCount: seg.stepCount, errorCount: seg.errorCount,
                    estimatedCostUSD: base.totalCostUSD > 0 ? NativeScannerLogic.safeCost(seg.estimatedCostUSD * scale) : seg.estimatedCostUSD,
                    label: seg.label, thinkingTokens: seg.thinkingTokens, ttftSec: seg.ttftSec, decodeSec: seg.decodeSec,
                    toolName: seg.toolName, isError: seg.isError, digest: seg.digest
                )
            }
            return ReplayTrack(
                id: t.id, name: t.name, roleLabel: t.roleLabel, kind: t.kind,
                parentTrackId: t.parentTrackId, depth: t.depth, modelClass: bestBucket.fallbackModelClass,
                segments: segs, totalTokens: t.totalTokens, outputTokens: t.outputTokens,
                estimatedCostUSD: totalCostUSD, retryCount: t.retryCount, retryWasteUSD: retryWasteUSD,
                anatomy: t.anatomy
            )
        }

        return ReplayTimeline(
            id: base.id, title: base.title, workspaceLabel: base.workspaceLabel, topology: base.topology,
            dateLabel: base.dateLabel, totalDurationSec: base.totalDurationSec, tracks: adjustedTracks, beams: base.beams,
            totalCostUSD: totalCostUSD, totalTokens: base.totalTokens, retryWasteUSD: retryWasteUSD,
            retryWastePercent: retryPct, humanWaitSec: base.humanWaitSec, humanWaitPercent: base.humanWaitPercent,
            totalRetryLoops: base.totalRetryLoops, anatomy: base.anatomy, source: source
        )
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
                switch ev.kind {
                case .turnContext:
                    eventsScratch.writeOptionalInterned(ev.model, pool: &pool)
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
                switch kind {
                case .turnContext:
                    let mdl = r.readOptionalInterned(pool); guard mdl.ok else { return false }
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
                        epochSec: Int(ep64), microsec: usec, kind: .tokenUsageRecord,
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
                        epochSec: Int(ep64), microsec: usec, kind: .legacyTokenCount,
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
                    switch kind {
                    case .turnContext:
                        let mdl = r.readOptionalInterned(pool); guard mdl.ok else { return nil }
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
                            epochSec: Int(ep64), microsec: usec, kind: .tokenUsageRecord,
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
                            epochSec: Int(ep64), microsec: usec, kind: .legacyTokenCount,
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
