import Foundation

// MARK: - Pure Zero-Python Native Usage Scanner Contracts & Reducers (AGYCore, Foundation-only)

public enum NativePricingSource: String, Codable, Equatable, Sendable {
    case fallback = "fallback"
    case litellm = "litellm"
}

public struct NativeTokenRates: Codable, Equatable, Sendable {
    public let inputPerM: Double
    public let outputPerM: Double
    public let cacheWritePerM: Double
    public let cacheReadPerM: Double

    public init(inputPerM: Double, outputPerM: Double, cacheWritePerM: Double, cacheReadPerM: Double) {
        self.inputPerM = inputPerM
        self.outputPerM = outputPerM
        self.cacheWritePerM = cacheWritePerM
        self.cacheReadPerM = cacheReadPerM
    }

    @inline(__always)
    public func costUSD(input: Int, output: Int, cacheWrite: Int, cacheRead: Int) -> Double {
        Double(input) * (inputPerM * 1e-6)
            + Double(output) * (outputPerM * 1e-6)
            + Double(cacheWrite) * (cacheWritePerM * 1e-6)
            + Double(cacheRead) * (cacheReadPerM * 1e-6)
    }
}

public struct NativePricingCatalog: Equatable, Sendable {
    public static let cacheTTLSeconds: Double = 86_400
    public static let backoffTTLSeconds: Double = 3_600
    public static let litellmURLString = "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json"

    public static let fallbackClassPricing: [ModelClass: NativeTokenRates] = [
        .carbon:   NativeTokenRates(inputPerM: 4.00, outputPerM: 20.00, cacheWritePerM: 5.00,   cacheReadPerM: 0.20),
        .argon:    NativeTokenRates(inputPerM: 4.00, outputPerM: 20.00, cacheWritePerM: 5.00,   cacheReadPerM: 0.20),
        .neon:     NativeTokenRates(inputPerM: 3.00, outputPerM: 15.00, cacheWritePerM: 3.75,   cacheReadPerM: 0.15),
        .hydrogen: NativeTokenRates(inputPerM: 1.50, outputPerM: 7.50,  cacheWritePerM: 1.875,  cacheReadPerM: 0.075),
        .flash:    NativeTokenRates(inputPerM: 1.50, outputPerM: 7.50,  cacheWritePerM: 1.875,  cacheReadPerM: 0.15),
        .claude:   NativeTokenRates(inputPerM: 3.00, outputPerM: 15.00, cacheWritePerM: 3.75,   cacheReadPerM: 0.30),
        .other:    NativeTokenRates(inputPerM: 0.15, outputPerM: 0.60,  cacheWritePerM: 0.1875, cacheReadPerM: 0.0375),
    ]

    public let source: NativePricingSource
    public let classPricing: [ModelClass: NativeTokenRates]
    public let litellmEntries: [String: NativeTokenRates]

    public static let fallback = NativePricingCatalog(
        source: .fallback,
        classPricing: fallbackClassPricing,
        litellmEntries: [:]
    )

    public init(source: NativePricingSource, classPricing: [ModelClass: NativeTokenRates], litellmEntries: [String: NativeTokenRates] = [:]) {
        self.source = source
        self.classPricing = classPricing
        self.litellmEntries = litellmEntries
    }

    public static func parseLiteLLMJSON(_ data: Data) -> NativePricingCatalog? {
        nil
    }

    public func lookupLiteLLMPricing(_ modelStr: String) -> NativeTokenRates? {
        nil
    }

    public func lookupFallbackPricing(_ modelStr: String) -> NativeTokenRates {
        let cls = ModelClass.classify(modelStr)
        return classPricing[cls] ?? Self.fallbackClassPricing[cls] ?? Self.fallbackClassPricing[.other]!
    }

    public func resolvedRates(for modelStr: String) -> NativeTokenRates {
        lookupLiteLLMPricing(modelStr) ?? lookupFallbackPricing(modelStr)
    }

    public func costForMessage(input: Int, output: Int, cacheWrite: Int, cacheRead: Int, model: String) -> Double {
        resolvedRates(for: model).costUSD(input: input, output: output, cacheWrite: cacheWrite, cacheRead: cacheRead)
    }
}

// MARK: - LiteLLM Pricing Refresh & Backoff State Machine (No Shadow Booleans)

public enum PricingRefreshPhase: Equatable, Sendable {
    case fallback
    case cachedFresh(cachedAtEpoch: Double)
    case cachedStale(cachedAtEpoch: Double)
    case fetching(generation: Int, previousCachedAtEpoch: Double?)
    case backoff(untilEpoch: Double)
}

public struct PricingRefreshState: Equatable, Sendable {
    public var phase: PricingRefreshPhase
    public var generation: Int

    public init(phase: PricingRefreshPhase = .fallback, generation: Int = 0) {
        self.phase = phase
        self.generation = generation
    }

    public var isFetching: Bool {
        if case .fetching = phase { return true }
        return false
    }
}

public enum PricingRefreshEvent: Equatable, Sendable {
    case evaluate(offline: Bool, diskCacheMtimeEpoch: Double?, diskCacheValid: Bool, backoffMtimeEpoch: Double?, nowEpoch: Double)
    case fetchSucceeded(generation: Int, nowEpoch: Double)
    case fetchFailed(generation: Int, hadUsableStaleCache: Bool, nowEpoch: Double)
    case reset
}

public enum PricingRefreshEffect: Equatable, Sendable {
    case useDiskCache
    case useFallback
    case startNetworkFetch(generation: Int)
    case writeBackoffMarker(nowEpoch: Double)
    case clearBackoffMarker
    case touchStaleCacheGraceWindow(newMtimeEpoch: Double)
    case removeCorruptCache
}

public enum PricingRefreshMachine {
    @discardableResult
    public static func reduce(_ state: inout PricingRefreshState, event: PricingRefreshEvent) -> [PricingRefreshEffect] {
        []
    }
}

// MARK: - Per-File Parsed Structures & Binary Scan Cache Schema (v3)

public struct NativeDBSignature: Codable, Equatable, Sendable {
    public let dbMtimeNs: Int64
    public let dbSize: Int64
    public let walMtimeNs: Int64
    public let walSize: Int64

    public static let zero = NativeDBSignature(dbMtimeNs: 0, dbSize: 0, walMtimeNs: 0, walSize: 0)

    public init(dbMtimeNs: Int64, dbSize: Int64, walMtimeNs: Int64, walSize: Int64) {
        self.dbMtimeNs = dbMtimeNs
        self.dbSize = dbSize
        self.walMtimeNs = walMtimeNs
        self.walSize = walSize
    }
}

public struct NativeStepRecord: Codable, Equatable, Sendable {
    public var dayKey: String
    public var model: String
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheWrite: Int
    public var cacheRead: Int
    public var hasNoTimestamp: Bool

    public init(dayKey: String, model: String, inputTokens: Int, outputTokens: Int, cacheWrite: Int, cacheRead: Int, hasNoTimestamp: Bool) {
        self.dayKey = dayKey
        self.model = model
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheWrite = cacheWrite
        self.cacheRead = cacheRead
        self.hasNoTimestamp = hasNoTimestamp
    }
}

public struct NativeModelTokenAccum: Codable, Equatable, Sendable {
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheWrite: Int
    public var cacheRead: Int
    public var messages: Int

    public init(inputTokens: Int = 0, outputTokens: Int = 0, cacheWrite: Int = 0, cacheRead: Int = 0, messages: Int = 0) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheWrite = cacheWrite
        self.cacheRead = cacheRead
        self.messages = messages
    }
}

public struct NativeCliffAccum: Codable, Equatable, Sendable {
    public var count: Int
    public var excessTokens: Int

    public init(count: Int = 0, excessTokens: Int = 0) {
        self.count = count
        self.excessTokens = excessTokens
    }
}

public struct NativeTimeIntervalTriple: Codable, Equatable, Sendable {
    public var startEpoch: Int
    public var endEpoch: Int
    public var modelCounts: [String: Int]

    public init(startEpoch: Int, endEpoch: Int, modelCounts: [String: Int]) {
        self.startEpoch = startEpoch
        self.endEpoch = endEpoch
        self.modelCounts = modelCounts
    }
}

public struct NativeDayLineCounters: Codable, Equatable, Sendable {
    public var rawUsage: Int
    public var uniqueMessages: Int
    public var nullMsgId: Int
    public var usageUpgraded: Int

    public static let zero = NativeDayLineCounters()

    public init(rawUsage: Int = 0, uniqueMessages: Int = 0, nullMsgId: Int = 0, usageUpgraded: Int = 0) {
        self.rawUsage = rawUsage
        self.uniqueMessages = uniqueMessages
        self.nullMsgId = nullMsgId
        self.usageUpgraded = usageUpgraded
    }
}

public struct NativeParsedFileEntry: Codable, Equatable, Sendable {
    public var convId: String
    public var inode: UInt64
    public var mtimeNs: Int64
    public var size: Int64
    public var dbSig: NativeDBSignature
    public var peekTs: String?
    public var firstMsg: String
    public var firstTs: String?
    public var agg: [String: [String: NativeModelTokenAccum]]
    public var aggNoTs: [String: [String: NativeModelTokenAccum]]
    public var cliffs: [String: [String: NativeCliffAccum]]
    public var cliffsNoTs: [String: [String: NativeCliffAccum]]
    public var cpSteps: [Int]
    public var cpByDay: [String: Int]
    public var cpNoTs: Int
    public var steps: [Int: NativeStepRecord]
    public var unindexed: [NativeStepRecord]
    public var countersByDay: [String: NativeDayLineCounters]
    public var countersNoTs: NativeDayLineCounters
    public var skippedLines: Int
    public var sentinelTsLines: Int
    public var sqliteSupplementedSteps: Int
    public var prefilteredLines: Int
    public var nullTsLines: Int
    public var time: [NativeTimeIntervalTriple]
    public var timeEventLines: Int

    public init(
        convId: String, inode: UInt64 = 0, mtimeNs: Int64 = 0, size: Int64 = 0, dbSig: NativeDBSignature = .zero,
        peekTs: String? = nil, firstMsg: String = "", firstTs: String? = nil,
        agg: [String: [String: NativeModelTokenAccum]] = [:], aggNoTs: [String: [String: NativeModelTokenAccum]] = [:],
        cliffs: [String: [String: NativeCliffAccum]] = [:], cliffsNoTs: [String: [String: NativeCliffAccum]] = [:],
        cpSteps: [Int] = [], cpByDay: [String: Int] = [:], cpNoTs: Int = 0,
        steps: [Int: NativeStepRecord] = [:], unindexed: [NativeStepRecord] = [],
        countersByDay: [String: NativeDayLineCounters] = [:], countersNoTs: NativeDayLineCounters = .zero,
        skippedLines: Int = 0, sentinelTsLines: Int = 0, sqliteSupplementedSteps: Int = 0,
        prefilteredLines: Int = 0, nullTsLines: Int = 0, time: [NativeTimeIntervalTriple] = [], timeEventLines: Int = 0
    ) {
        self.convId = convId
        self.inode = inode
        self.mtimeNs = mtimeNs
        self.size = size
        self.dbSig = dbSig
        self.peekTs = peekTs
        self.firstMsg = firstMsg
        self.firstTs = firstTs
        self.agg = agg
        self.aggNoTs = aggNoTs
        self.cliffs = cliffs
        self.cliffsNoTs = cliffsNoTs
        self.cpSteps = cpSteps
        self.cpByDay = cpByDay
        self.cpNoTs = cpNoTs
        self.steps = steps
        self.unindexed = unindexed
        self.countersByDay = countersByDay
        self.countersNoTs = countersNoTs
        self.skippedLines = skippedLines
        self.sentinelTsLines = sentinelTsLines
        self.sqliteSupplementedSteps = sqliteSupplementedSteps
        self.prefilteredLines = prefilteredLines
        self.nullTsLines = nullTsLines
        self.time = time
        self.timeEventLines = timeEventLines
    }
}

public struct NativeDiscoveredFile: Equatable, Sendable {
    public let path: String
    public let convId: String
    public let surface: String
    public let project: String
    public let dbPath: String?
    public let inode: UInt64
    public let mtimeNs: Int64
    public let size: Int64
    public let dbSig: NativeDBSignature

    public init(
        path: String, convId: String, surface: String, project: String, dbPath: String?,
        inode: UInt64, mtimeNs: Int64, size: Int64, dbSig: NativeDBSignature
    ) {
        self.path = path
        self.convId = convId
        self.surface = surface
        self.project = project
        self.dbPath = dbPath
        self.inode = inode
        self.mtimeNs = mtimeNs
        self.size = size
        self.dbSig = dbSig
    }
}

public struct NativeScanDiagnostics: Codable, Equatable, Sendable {
    public var rawUsageLines: Int
    public var uniqueMessages: Int
    public var nullMsgIdLines: Int
    public var usageUpgradedLines: Int
    public var skippedLines: Int
    public var sentinelTsLines: Int
    public var skippedEncryptedPB: Int
    public var sqliteSupplementedSteps: Int
    public var filesFailed: Int
    public var nullTsLines: Int
    public var prefilteredLines: Int
    public var cacheHitFiles: Int
    public var cacheMissFiles: Int
    public var cachePrunedFiles: Int
    public var timeEventLines: Int
    public var checkpointSteps: Int

    public var inflationFactor: Double? {
        guard uniqueMessages > 0 else { return nil }
        return ((Double(rawUsageLines) / Double(uniqueMessages)) * 1000.0).rounded() / 1000.0
    }

    public init(
        rawUsageLines: Int = 0, uniqueMessages: Int = 0, nullMsgIdLines: Int = 0, usageUpgradedLines: Int = 0,
        skippedLines: Int = 0, sentinelTsLines: Int = 0, skippedEncryptedPB: Int = 0, sqliteSupplementedSteps: Int = 0,
        filesFailed: Int = 0, nullTsLines: Int = 0, prefilteredLines: Int = 0, cacheHitFiles: Int = 0,
        cacheMissFiles: Int = 0, cachePrunedFiles: Int = 0, timeEventLines: Int = 0, checkpointSteps: Int = 0
    ) {
        self.rawUsageLines = rawUsageLines
        self.uniqueMessages = uniqueMessages
        self.nullMsgIdLines = nullMsgIdLines
        self.usageUpgradedLines = usageUpgradedLines
        self.skippedLines = skippedLines
        self.sentinelTsLines = sentinelTsLines
        self.skippedEncryptedPB = skippedEncryptedPB
        self.sqliteSupplementedSteps = sqliteSupplementedSteps
        self.filesFailed = filesFailed
        self.nullTsLines = nullTsLines
        self.prefilteredLines = prefilteredLines
        self.cacheHitFiles = cacheHitFiles
        self.cacheMissFiles = cacheMissFiles
        self.cachePrunedFiles = cachePrunedFiles
        self.timeEventLines = timeEventLines
        self.checkpointSteps = checkpointSteps
    }
}

public struct NativeSessionReport: Equatable, Sendable {
    public let sessionId: String
    public let surface: String
    public let project: String
    public let firstMessage: String
    public let timestamp: String?
    public let models: [ModelUsage]
    public let totalCost: Double
    public let cacheCliffs: Int
    public let cacheCliffCost: Double

    public init(
        sessionId: String, surface: String, project: String, firstMessage: String, timestamp: String?,
        models: [ModelUsage], totalCost: Double, cacheCliffs: Int, cacheCliffCost: Double
    ) {
        self.sessionId = sessionId
        self.surface = surface
        self.project = project
        self.firstMessage = firstMessage
        self.timestamp = timestamp
        self.models = models
        self.totalCost = totalCost
        self.cacheCliffs = cacheCliffs
        self.cacheCliffCost = cacheCliffCost
    }
}

public struct NativeScanReport: Equatable, Sendable {
    public let scriptVersion: String
    public let pricingSource: NativePricingSource
    public let modelPricing: [ModelClass: NativeTokenRates]
    public let period: PeriodUsage
    public let dailyBreakdown: [DailyUsage]
    public let time: TimeData
    public let sessions: [NativeSessionReport]?
    public let diagnostics: NativeScanDiagnostics

    public init(
        scriptVersion: String = NativeScannerLogic.version,
        pricingSource: NativePricingSource = .fallback,
        modelPricing: [ModelClass: NativeTokenRates] = NativePricingCatalog.fallbackClassPricing,
        period: PeriodUsage,
        dailyBreakdown: [DailyUsage],
        time: TimeData,
        sessions: [NativeSessionReport]? = nil,
        diagnostics: NativeScanDiagnostics = NativeScanDiagnostics()
    ) {
        self.scriptVersion = scriptVersion
        self.pricingSource = pricingSource
        self.modelPricing = modelPricing
        self.period = period
        self.dailyBreakdown = dailyBreakdown
        self.time = time
        self.sessions = sessions
        self.diagnostics = diagnostics
    }

    public func dailyBreakdown(forYearMonth yearMonth: String) -> [DailyUsage]? {
        guard AppDate.isValidMonthKey(yearMonth) else { return nil }
        let prefix = yearMonth + "-"
        let filtered = dailyBreakdown.filter { $0.dateString.hasPrefix(prefix) }
        return filtered.isEmpty ? nil : filtered
    }

    public func toOracleJSONObject(includeSessions: Bool) -> [String: Any] {
        [:]
    }
}

public struct NativeResolvedRange: Equatable, Sendable {
    public let startDayKey: String
    public let endExclusiveDayKey: String
    public let startEpoch: Double
    public let endEpoch: Double
    public let endUTCEpoch: Int

    public init(startDayKey: String, endExclusiveDayKey: String, startEpoch: Double, endEpoch: Double, endUTCEpoch: Int) {
        self.startDayKey = startDayKey
        self.endExclusiveDayKey = endExclusiveDayKey
        self.startEpoch = startEpoch
        self.endEpoch = endEpoch
        self.endUTCEpoch = endUTCEpoch
    }
}

public enum NativeScannerLogic {
    public static let version = "3.0.0"
    public static let scanCacheFormatVersion: UInt32 = 3
    public static let defaultGapMinutes = 10

    public static func decodeGenMetadataRow(_ blob: Data) -> (stepIndices: [Int], cacheWrite: Int, model: String) {
        blob.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return ([], 0, "") }
            return decodeGenMetadataRow(UnsafeBufferPointer(start: base, count: raw.count))
        }
    }

    public static func decodeGenMetadataRow(_ buf: UnsafeBufferPointer<UInt8>) -> (stepIndices: [Int], cacheWrite: Int, model: String) {
        ([], 0, "")
    }

    public static func mergeGenMetadataRows(_ rows: [(index: Int, data: Data)]) -> (cacheWritesByStep: [Int: Int], modelsByStep: [Int: String]) {
        ([:], [:])
    }

    public static func decodeSummaryWorkspaceURIs(_ blob: Data) -> [String] {
        []
    }

    public static func normalizeWorkspaceURI(_ raw: String) -> String? {
        nil
    }

    public static func pickBestWorkspace(_ uris: [String], homeDir: String) -> String? {
        nil
    }

    public static func workspaceDisplayName(_ project: String, homeDir: String) -> String {
        "unknown"
    }

    public static func isSentinelTimestamp(_ raw: String?) -> Bool {
        false
    }

    public static func parseISOTimestamp(_ raw: String) -> (epochSec: Int, microsec: Int, tzOffsetSec: Int)? {
        nil
    }

    public static func formatISOFromEpoch(epochSec: Int, microsec: Int, tzOffsetSec: Int) -> String {
        ""
    }

    public static func cacheCliffExcessTokens(prevInput: Int, prevCacheRead: Int, currInput: Int, currCacheRead: Int) -> (isCliff: Bool, excessTokens: Int) {
        (false, 0)
    }

    public static func resolveRangeSpec(_ spec: String, now: Date = Date(), timeZone: TimeZone = .current) -> NativeResolvedRange? {
        nil
    }

    public static func parseTranscriptBytes(
        _ buf: UnsafeBufferPointer<UInt8>,
        convId: String,
        inode: UInt64 = 0,
        mtimeNs: Int64 = 0,
        size: Int64 = 0,
        dbSig: NativeDBSignature = .zero,
        sqliteCacheWrites: [Int: Int] = [:],
        sqliteModels: [Int: String] = [:],
        gapMinutes: Int = defaultGapMinutes,
        timeZone: TimeZone = .current
    ) -> NativeParsedFileEntry {
        NativeParsedFileEntry(convId: convId, inode: inode, mtimeNs: mtimeNs, size: size, dbSig: dbSig)
    }

    public static func parseTranscriptData(
        _ data: Data,
        convId: String,
        inode: UInt64 = 0,
        mtimeNs: Int64 = 0,
        size: Int64 = 0,
        dbSig: NativeDBSignature = .zero,
        sqliteCacheWrites: [Int: Int] = [:],
        sqliteModels: [Int: String] = [:],
        gapMinutes: Int = defaultGapMinutes,
        timeZone: TimeZone = .current
    ) -> NativeParsedFileEntry {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return NativeParsedFileEntry(convId: convId, inode: inode, mtimeNs: mtimeNs, size: size, dbSig: dbSig)
            }
            return parseTranscriptBytes(
                UnsafeBufferPointer(start: base, count: raw.count),
                convId: convId, inode: inode, mtimeNs: mtimeNs, size: size, dbSig: dbSig,
                sqliteCacheWrites: sqliteCacheWrites, sqliteModels: sqliteModels,
                gapMinutes: gapMinutes, timeZone: timeZone
            )
        }
    }

    public static func aggregate(
        entries: [(file: NativeDiscoveredFile, entry: NativeParsedFileEntry)],
        startDayKey: String,
        endExclusiveDayKey: String,
        pricing: NativePricingCatalog,
        homeDir: String,
        includeSessions: Bool = false,
        gapMinutes: Int = defaultGapMinutes,
        skippedEncryptedPB: Int = 0,
        cacheHits: Int = 0,
        cacheMisses: Int = 0,
        cachePruned: Int = 0,
        filesFailed: Int = 0,
        cacheActive: Bool = true,
        timeZone: TimeZone = .current
    ) -> NativeScanReport {
        NativeScanReport(
            period: PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0),
            dailyBreakdown: [],
            time: TimeData(gapMinutes: gapMinutes, days: [:])
        )
    }

    public static func aggregateYearTime(
        entries: [(file: NativeDiscoveredFile, entry: NativeParsedFileEntry)],
        year: Int,
        gapMinutes: Int = defaultGapMinutes,
        timeZone: TimeZone = .current
    ) -> [String: Int] {
        [:]
    }

    public static func timeZoneStamp(for tz: TimeZone) -> String {
        "\(tz.identifier)|\(tz.secondsFromGMT(for: Date(timeIntervalSince1970: 1_767_225_600)))|\(tz.secondsFromGMT(for: Date(timeIntervalSince1970: 1_782_864_000)))"
    }

    public static func encodeScanCacheBinary(
        files: [String: NativeParsedFileEntry],
        tzStamp: String,
        gapMinutes: Int = defaultGapMinutes
    ) -> Data {
        Data()
    }

    public static func decodeScanCacheBinary(
        _ data: Data,
        expectedTZStamp: String,
        expectedGapMinutes: Int = defaultGapMinutes
    ) -> [String: NativeParsedFileEntry]? {
        nil
    }
}
