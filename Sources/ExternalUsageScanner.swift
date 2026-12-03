import Darwin
import Foundation
import os

// MARK: - High-Speed Read-Only External Harness Usage Scanner Shell (Codex & Claude Code)

final class ExternalUsageScanner: @unchecked Sendable {
    static let shared = ExternalUsageScanner()

    private static let pricingCacheFileName = "litellm_pricing.json"
    private static let maxLiteLLMBytes = 16 * 1024 * 1024
    private static let maxReplayFileBytes = 64 * 1024 * 1024
    private static let maxRangeCacheEntries = 24
    private static let maxYearCacheEntries = 16
    private static let maxReplayCacheEntries = 8

    let homeDir: String
    private let envCodexHome: String?
    private let envClaudeConfigDir: String?
    private let cacheDirOverride: String?

    private struct DiscoveredExternalFile {
        let path: String
        let inode: UInt64
        let mtimeNs: Int64
        let size: Int64
    }

    private struct SourceFSSig: Hashable {
        var sumLo: UInt64 = 0
        var sumHi: UInt64 = 0
        var xorLo: UInt64 = 0
        var xorHi: UInt64 = 0
        var fileCount: Int = 0

        @inline(__always)
        private static func mix64(_ x: UInt64) -> UInt64 {
            var z = x &+ 0x9E37_79B9_7F4A_7C15
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        @inline(__always)
        mutating func add(pathHash: UInt64, inode: UInt64, mtimeNs: Int64, size: Int64) {
            let h1 = Self.mix64(pathHash ^ Self.mix64(inode) ^ Self.mix64(UInt64(bitPattern: mtimeNs)))
            let h2 = Self.mix64(UInt64(bitPattern: size) ^ (pathHash &* 0x517C_C1B7_2722_0A95))
            let (sLo, carry) = sumLo.addingReportingOverflow(h1)
            sumLo = sLo
            sumHi = sumHi &+ h2 &+ (carry ? 1 : 0)
            xorLo ^= Self.mix64(h1 ^ h2)
            xorHi ^= h2
            fileCount &+= 1
        }

        @inline(__always)
        mutating func merge(_ other: SourceFSSig) {
            let (sLo, carry) = sumLo.addingReportingOverflow(other.sumLo)
            sumLo = sLo
            sumHi = sumHi &+ other.sumHi &+ (carry ? 1 : 0)
            xorLo ^= other.xorLo
            xorHi ^= other.xorHi
            fileCount &+= other.fileCount
        }

        var hexString: String {
            String(format: "%d:%016llx%016llx%016llx%016llx", fileCount, sumLo, sumHi, xorLo, xorHi)
        }
    }

    private struct CachedNonFileDir: Sendable {
        let path: String
        let devIno: UInt64
        let mtimeNs: Int64
    }

    private struct CachedFileDir: Sendable {
        let path: String
        let devIno: UInt64
        let mtimeNs: Int64
        let pathHashWithSlash: UInt64
    }

    private struct CachedDirTopology: Sendable {
        let missingRoots: [String]
        let nonFileDirs: [CachedNonFileDir]
        let fileDirs: [CachedFileDir]
    }

    private struct CacheDiskStamp: Hashable {
        let cachePath: String
        let mtimeNs: Int64
        let size: Int64
        let gapMinutes: Int
        let tzStamp: String
    }

    private struct PricingStamp: Hashable {
        let path: String
        let mtimeNs: Int64
        let size: Int64
        static let fallback = PricingStamp(path: "", mtimeNs: 0, size: 0)
    }

    private struct RangeCacheKey: Hashable {
        let source: AgentSource
        let startDayKey: String
        let endExclusiveDayKey: String
        let gapMinutes: Int
        let tzStamp: String
        let pricingStamp: PricingStamp
        let fsSig: SourceFSSig
    }

    private struct YearCacheKey: Hashable {
        let source: AgentSource
        let year: Int
        let gapMinutes: Int
        let tzStamp: String
        let fsSig: SourceFSSig
    }

    private struct ReplayCacheEntry {
        let stamp: String
        let timeline: ReplayTimeline
    }

    private let stateLock = NSLock()
    private let pricingLock = NSLock()

    private var memCacheStamp: CacheDiskStamp?
    private var memMappedCache: ExternalMappedCacheIndex?

    private var memPricingStamp: PricingStamp?
    private var memPricingCatalog: NativePricingCatalog?

    private var rangeCache: [RangeCacheKey: ExternalSourceScanReport] = [:]
    private var rangeCacheOrder: [RangeCacheKey] = []
    private var yearCache: [YearCacheKey: [String: DayTimeUsage]] = [:]
    private var yearCacheOrder: [YearCacheKey] = []
    private var replayCache: [String: ReplayCacheEntry] = [:]
    private var replayCacheOrder: [String] = []
    private var cachedTopologies: [AgentSource: CachedDirTopology] = [:]

    init(
        homeDir: String = NSHomeDirectory(),
        envCodexHome: String? = nil,
        envClaudeConfigDir: String? = nil,
        cacheDir: String? = nil
    ) {
        self.homeDir = Self.stripTrailingSlash(homeDir)
        let isDefaultHome = Self.stripTrailingSlash(homeDir) == Self.stripTrailingSlash(NSHomeDirectory())
        self.envCodexHome = envCodexHome ?? (isDefaultHome ? ProcessInfo.processInfo.environment["CODEX_HOME"] : nil)
        self.envClaudeConfigDir = envClaudeConfigDir ?? (isDefaultHome ? ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] : nil)
        self.cacheDirOverride = cacheDir.map(Self.stripTrailingSlash)
    }

    // MARK: - Public Contracts

    func hasLocalData(for source: AgentSource) -> Bool {
        guard source != .antigravity else { return false }
        for root in rootDirectories(for: source) {
            if directoryContainsJSONL(root) { return true }
        }
        return false
    }

    func sourceFingerprint(_ source: AgentSource) -> String? {
        guard source != .antigravity else { return nil }
        let sig = computeFastSignature(for: source) ?? discoverFiles(for: source).1
        guard sig.fileCount > 0 else { return nil }
        return "\(source.rawValue):\(sig.hexString)"
    }

    func scanSource(
        _ source: AgentSource,
        rangeSpec: String,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        now: Date = Date(),
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> ExternalSourceScanReport? {
        guard source != .antigravity, gapMinutes >= 1 else { return nil }
        guard let range = resolveExternalRange(rangeSpec, now: now, timeZone: timeZone) else { return nil }

        let tzStamp = NativeScannerLogic.timeZoneStamp(for: timeZone)
        let pricingStamp = currentPricingStamp()

        if let fastSig = computeFastSignature(for: source) {
            if fastSig.fileCount == 0 {
                return ExternalSourceScanReport(
                    source: source,
                    period: PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0),
                    allDays: [],
                    time: TimeData(gapMinutes: gapMinutes, days: [:]),
                    hasAnyLocalData: false
                )
            }
            let fastKey = RangeCacheKey(
                source: source,
                startDayKey: range.startDayKey,
                endExclusiveDayKey: range.endExclusiveDayKey,
                gapMinutes: gapMinutes,
                tzStamp: tzStamp,
                pricingStamp: pricingStamp,
                fsSig: fastSig
            )
            if let hit = stateLock.withLock({ rangeCache[fastKey] }) {
                return hit
            }
        }

        let (files, fsSig) = discoverFiles(for: source)
        if files.isEmpty {
            return ExternalSourceScanReport(
                source: source,
                period: PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0),
                allDays: [],
                time: TimeData(gapMinutes: gapMinutes, days: [:]),
                hasAnyLocalData: false
            )
        }

        let respKey = RangeCacheKey(
            source: source,
            startDayKey: range.startDayKey,
            endExclusiveDayKey: range.endExclusiveDayKey,
            gapMinutes: gapMinutes,
            tzStamp: tzStamp,
            pricingStamp: pricingStamp,
            fsSig: fsSig
        )
        if let hit = stateLock.withLock({ rangeCache[respKey] }) {
            return hit
        }

        // Load pricing concurrently with parsing when cold so 4 MB LiteLLM decode hides behind mmap I/O.
        let pricingGroup = DispatchGroup()
        var pricingCatalog: NativePricingCatalog = .fallback
        let usesSharedScannerPricing = (homeDir == Self.stripTrailingSlash(NSHomeDirectory()))
        let needPricingLoad: Bool = {
            if usesSharedScannerPricing {
                return pricingStamp != .fallback && !NativeUsageScanner.shared.hasWarmPricingCatalog(cacheDir: cacheDirOverride)
            }
            return pricingLock.withLock { memPricingStamp != pricingStamp || memPricingCatalog == nil }
        }()
        if needPricingLoad {
            pricingGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                pricingCatalog = self.loadPricingCatalog()
                pricingGroup.leave()
            }
        } else {
            pricingCatalog = loadPricingCatalog()
        }

        let windowPad = max(86_400, gapMinutes * 60 + 3_600)
        let resolvedSlots = resolveTargetAndTimeSlots(
            source: source,
            files: files,
            gapMinutes: gapMinutes,
            tzStamp: tzStamp,
            timeZone: timeZone,
            startEpoch: rangeSpec == "all" ? nil : (Int(floor(range.startEpoch)) - windowPad),
            endEpoch: rangeSpec == "all" ? nil : (Int(ceil(range.endEpoch)) + windowPad)
        )

        if needPricingLoad { pricingGroup.wait() }

        let report: ExternalSourceScanReport
        if let idx = resolvedSlots.index {
            if resolvedSlots.targetSlots.isEmpty && resolvedSlots.timeSlots.isEmpty {
                report = ExternalSourceScanReport(
                    source: source,
                    period: PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0),
                    allDays: [],
                    time: TimeData(gapMinutes: gapMinutes, days: [:]),
                    hasAnyLocalData: true
                )
            } else {
                report = ExternalParsersLogic.aggregateFromMappedCache(
                    source: source,
                    index: idx,
                    targetSlots: resolvedSlots.targetSlots,
                    timeSlots: resolvedSlots.timeSlots,
                    startDayKey: range.startDayKey,
                    endExclusiveDayKey: range.endExclusiveDayKey,
                    pricing: pricingCatalog,
                    homeDir: homeDir,
                    gapMinutes: gapMinutes,
                    timeZone: timeZone
                )
            }
        } else if resolvedSlots.fallbackEntries.isEmpty {
            report = ExternalSourceScanReport(
                source: source,
                period: PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0),
                allDays: [],
                time: TimeData(gapMinutes: gapMinutes, days: [:]),
                hasAnyLocalData: true
            )
        } else {
            report = ExternalParsersLogic.aggregate(
                source: source,
                entries: resolvedSlots.fallbackEntries,
                startDayKey: range.startDayKey,
                endExclusiveDayKey: range.endExclusiveDayKey,
                pricing: pricingCatalog,
                homeDir: homeDir,
                gapMinutes: gapMinutes,
                timeZone: timeZone
            )
        }

        storeRangeCache(report, for: respKey)
        return report
    }

    func scanYearTimeIntervals(
        source: AgentSource,
        year: Int,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        now: Date = Date(),
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> [String: DayTimeUsage]? {
        _ = now
        guard source != .antigravity, gapMinutes >= 1, (1970...9998).contains(year) else { return nil }
        let tzStamp = NativeScannerLogic.timeZoneStamp(for: timeZone)
        if let fastSig = computeFastSignature(for: source) {
            if fastSig.fileCount == 0 { return [:] }
            let fastKey = YearCacheKey(source: source, year: year, gapMinutes: gapMinutes, tzStamp: tzStamp, fsSig: fastSig)
            if let hit = stateLock.withLock({ yearCache[fastKey] }) {
                return hit
            }
        }
        let (files, fsSig) = discoverFiles(for: source)
        if files.isEmpty { return [:] }

        let key = YearCacheKey(source: source, year: year, gapMinutes: gapMinutes, tzStamp: tzStamp, fsSig: fsSig)
        if let hit = stateLock.withLock({ yearCache[key] }) {
            return hit
        }

        let spec = String(format: "%04d-01-01:%04d-12-31", year, year)
        let yrRange = resolveExternalRange(spec, now: now, timeZone: timeZone)
        let triples = resolveTimeTriples(
            source: source,
            files: files,
            gapMinutes: gapMinutes,
            tzStamp: tzStamp,
            timeZone: timeZone,
            startEpoch: yrRange.map { Int(floor($0.startEpoch)) - 86_400 },
            endEpoch: yrRange.map { Int(ceil($0.endEpoch)) + 86_400 }
        )
        let days = ExternalParsersLogic.aggregateYearTimeIntervals(
            triples: triples,
            year: year,
            gapMinutes: gapMinutes,
            timeZone: timeZone
        )
        storeYearCache(days, for: key)
        return days
    }

    func scanYearTime(
        source: AgentSource,
        year: Int,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        now: Date = Date(),
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> [String: Int]? {
        scanYearTimeIntervals(source: source, year: year, gapMinutes: gapMinutes, now: now, timeZone: timeZone)?
            .mapValues(\.totalSeconds)
    }

    func queryTopSessions(
        sources: Set<AgentSource>,
        filter: SessionDrillDownFilter,
        liveSessionIds: Set<String> = [],
        limit: Int = 5,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> [SessionSummaryDigest] {
        let extSources = AgentSource.allCases.filter { $0 != .antigravity && sources.contains($0) }
        guard !extSources.isEmpty else { return [] }
        let cap = max(1, limit)
        let pricing = loadPricingCatalog()
        let tzStamp = NativeScannerLogic.timeZoneStamp(for: timeZone)

        let filterEpochs: (start: Int?, end: Int?) = {
            switch filter {
            case .day(let dk):
                if let r = NativeScannerLogic.resolveRangeSpec("\(dk):\(dk)", now: Date(), timeZone: timeZone) {
                    return (Int(floor(r.startEpoch)) - 86_400, Int(ceil(r.endEpoch)) + 86_400)
                }
                return (nil, nil)
            case .workspace(_, let sEp, let eEp):
                return (Int(floor(sEp)) &- 86_400, Int(ceil(eEp)) &+ 86_400)
            }
        }()

        var combined: [SessionSummaryDigest] = []
        for src in extSources {
            let (files, _) = discoverFiles(for: src)
            guard !files.isEmpty else { continue }
            let resolvedSlots = resolveTargetAndTimeSlots(
                source: src,
                files: files,
                gapMinutes: NativeScannerLogic.defaultGapMinutes,
                tzStamp: tzStamp,
                timeZone: timeZone,
                startEpoch: filterEpochs.start,
                endEpoch: filterEpochs.end
            )
            let items: [SessionSummaryDigest]
            if let idx = resolvedSlots.index {
                items = ExternalParsersLogic.queryTopSessionsFromMappedCache(
                    source: src,
                    index: idx,
                    targetSlots: resolvedSlots.targetSlots,
                    filter: filter,
                    pricing: pricing,
                    homeDir: homeDir,
                    liveSessionIds: liveSessionIds,
                    limit: cap,
                    timeZone: timeZone
                )
            } else {
                items = ExternalParsersLogic.queryTopSessions(
                    source: src,
                    entries: resolvedSlots.fallbackEntries,
                    filter: filter,
                    pricing: pricing,
                    homeDir: homeDir,
                    liveSessionIds: liveSessionIds,
                    limit: cap,
                    timeZone: timeZone
                )
            }
            combined.append(contentsOf: items)
        }
        combined.sort {
            if $0.costUSD != $1.costUSD { return $0.costUSD > $1.costUSD }
            if $0.totalTokens != $1.totalTokens { return $0.totalTokens > $1.totalTokens }
            if $0.startedAt != $1.startedAt { return $0.startedAt > $1.startedAt }
            return $0.id < $1.id
        }
        return Array(combined.prefix(cap))
    }

    func listRecentMissions(
        sources: Set<AgentSource>,
        liveSessionIds: Set<String> = [],
        limit: Int = 30
    ) -> [ReplayMissionSummary] {
        let extSources = AgentSource.allCases.filter { $0 != .antigravity && sources.contains($0) }
        guard !extSources.isEmpty else { return [] }
        let cap = max(1, limit)
        let tz = TimeZone.autoupdatingCurrent
        let tzStamp = NativeScannerLogic.timeZoneStamp(for: tz)

        var combined: [ReplayMissionSummary] = []
        for src in extSources {
            let (files, _) = discoverFiles(for: src)
            guard !files.isEmpty else { continue }
            let entries = resolveHeaderEntries(
                source: src,
                files: files,
                gapMinutes: NativeScannerLogic.defaultGapMinutes,
                tzStamp: tzStamp,
                timeZone: tz
            )
            combined.append(contentsOf: ExternalParsersLogic.listRecentMissions(
                source: src,
                entries: entries,
                homeDir: homeDir,
                liveSessionIds: liveSessionIds,
                limit: cap
            ))
        }
        combined.sort {
            if $0.lastActiveAt != $1.lastActiveAt { return $0.lastActiveAt > $1.lastActiveAt }
            return $0.id < $1.id
        }
        return Array(combined.prefix(cap))
    }

    func loadTimeline(missionId: String) -> ReplayTimeline? {
        guard let (source, rawSid) = ExternalParsersLogic.parseNamespacedMissionId(missionId) else { return nil }
        let tz = TimeZone.autoupdatingCurrent
        let tzStamp = NativeScannerLogic.timeZoneStamp(for: tz)
        let (files, _) = discoverFiles(for: source)
        guard !files.isEmpty else { return nil }

        let entries = resolveHeaderEntries(
            source: source,
            files: files,
            gapMinutes: NativeScannerLogic.defaultGapMinutes,
            tzStamp: tzStamp,
            timeZone: tz
        )
        let matching = entries.filter { $0.sessionId == rawSid && !$0.isSubagent }.sorted { $0.path < $1.path }
        let targetEntries = matching.isEmpty ? entries.filter { $0.sessionId == rawSid }.sorted { $0.path < $1.path } : matching
        guard !targetEntries.isEmpty else { return nil }

        let stamp = targetEntries.map { "\($0.path):\($0.mtimeNs):\($0.size)" }.joined(separator: "|")
        if let cached = stateLock.withLock({ replayCache[missionId] }), cached.stamp == stamp {
            return cached.timeline
        }

        var allSteps: [ReplayRawStep] = []
        var bestCwd = targetEntries.first(where: { $0.cwd != "unknown" })?.cwd ?? "unknown"
        var bestTitle = targetEntries.first(where: { !$0.firstMsg.isEmpty })?.firstMsg ?? ""

        for entry in targetEntries {
            guard let data = readFileCapped(at: entry.path, maxBytes: Self.maxReplayFileBytes), !data.isEmpty else { continue }
            let parsed: (steps: [ReplayRawStep], cwd: String, title: String)
            switch source {
            case .codex:
                parsed = ExternalParsersLogic.parseCodexReplaySteps(
                    data: data, workspacePath: bestCwd == "unknown" ? nil : bestCwd, homeDir: homeDir
                )
            case .claudeCode:
                parsed = ExternalParsersLogic.parseClaudeReplaySteps(
                    data: data, workspacePath: bestCwd == "unknown" ? nil : bestCwd, homeDir: homeDir
                )
            case .antigravity:
                continue
            }
            if bestCwd == "unknown" && !parsed.cwd.isEmpty { bestCwd = parsed.cwd }
            if bestTitle.isEmpty && !parsed.title.isEmpty { bestTitle = parsed.title }
            let baseOffset = allSteps.count
            for s in parsed.steps {
                allSteps.append(ReplayRawStep(
                    stepIndex: baseOffset + s.stepIndex,
                    timestamp: s.timestamp, type: s.type, status: s.status, model: s.model,
                    inputTokens: s.inputTokens, cacheReadTokens: s.cacheReadTokens,
                    cacheWriteTokens: s.cacheWriteTokens, outputTokens: s.outputTokens,
                    toolNames: s.toolNames, workflowDescriptions: s.workflowDescriptions,
                    subagentTargets: s.subagentTargets, thinkingTokens: s.thinkingTokens,
                    responseTokens: s.responseTokens, ttftSec: s.ttftSec, decodeSec: s.decodeSec,
                    toolSec: s.toolSec, gateWaitSec: s.gateWaitSec, hasErrorDetails: s.hasErrorDetails,
                    editedFiles: s.editedFiles, readFiles: s.readFiles, commands: s.commands,
                    errorCategory: s.errorCategory, gateToolName: s.gateToolName
                ))
            }
        }

        let pricing = loadPricingCatalog()
        guard let timeline = ExternalParsersLogic.buildExternalTimeline(
            source: source,
            missionId: missionId,
            title: bestTitle,
            workspacePath: bestCwd,
            homeDir: homeDir,
            steps: allSteps,
            pricing: pricing
        ) else { return nil }

        storeReplayCache(ReplayCacheEntry(stamp: stamp, timeline: timeline), for: missionId)
        return timeline
    }

    func trimIdleMemory() {
        stateLock.withLock {
            memCacheStamp = nil
            memMappedCache = nil
            rangeCache.removeAll(keepingCapacity: false)
            rangeCacheOrder.removeAll(keepingCapacity: false)
            yearCache.removeAll(keepingCapacity: false)
            yearCacheOrder.removeAll(keepingCapacity: false)
            replayCache.removeAll(keepingCapacity: false)
            replayCacheOrder.removeAll(keepingCapacity: false)
            cachedTopologies.removeAll(keepingCapacity: false)
        }
        pricingLock.withLock {
            memPricingStamp = nil
            memPricingCatalog = nil
        }
        malloc_zone_pressure_relief(nil, 0)
    }

    // MARK: - Internal Helpers: Paths, Range & Read-Only Pricing

    private func cacheFilePath() -> String {
        if let dir = cacheDirOverride {
            return (dir as NSString).appendingPathComponent("external-scan-cache-v1.bin")
        }
        return AGYLocator.externalScanCachePath(home: homeDir)
    }

    private func pricingFilePath() -> String {
        let dir = cacheDirOverride ?? AGYLocator.cacheDir(home: homeDir)
        return (dir as NSString).appendingPathComponent(Self.pricingCacheFileName)
    }

    private func rootDirectories(for source: AgentSource) -> [String] {
        switch source {
        case .codex:
            return [
                AGYLocator.codexSessionsDir(home: homeDir, envCodexHome: envCodexHome),
                AGYLocator.codexArchivedSessionsDir(home: homeDir, envCodexHome: envCodexHome),
            ]
        case .claudeCode:
            return [
                AGYLocator.claudeProjectsDir(home: homeDir, envConfigDir: envClaudeConfigDir),
            ]
        case .antigravity:
            return []
        }
    }

    private func resolveExternalRange(_ spec: String, now: Date, timeZone: TimeZone) -> NativeResolvedRange? {
        if spec == "all" {
            return NativeResolvedRange(
                startDayKey: "1970-01-01",
                endExclusiveDayKey: "9999-01-01",
                startEpoch: 0,
                endEpoch: 253_370_764_800,
                endUTCEpoch: 253_370_764_800
            )
        }
        return NativeScannerLogic.resolveRangeSpec(spec, now: now, timeZone: timeZone)
    }

    private func currentPricingStamp() -> PricingStamp {
        let path = pricingFilePath()
        var st = Darwin.stat()
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0, st.st_size <= Self.maxLiteLLMBytes else {
            return .fallback
        }
        let mtimeNs = Int64(st.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(st.st_mtimespec.tv_nsec)
        return PricingStamp(path: path, mtimeNs: mtimeNs, size: Int64(st.st_size))
    }

    private func loadPricingCatalog() -> NativePricingCatalog {
        if homeDir == Self.stripTrailingSlash(NSHomeDirectory()) {
            return NativeUsageScanner.shared.sharedReadOnlyPricingCatalog(cacheDir: cacheDirOverride)
        }
        let stamp = currentPricingStamp()
        if let hit = pricingLock.withLock({ memPricingStamp == stamp ? memPricingCatalog : nil }) {
            return hit
        }
        guard stamp != .fallback else {
            pricingLock.withLock {
                memPricingStamp = .fallback
                memPricingCatalog = .fallback
            }
            return .fallback
        }
        let catalog: NativePricingCatalog
        if let data = try? Data(contentsOf: URL(fileURLWithPath: stamp.path), options: .alwaysMapped),
           data.count > 0, data.count <= Self.maxLiteLLMBytes,
           let parsed = NativePricingCatalog.parseLiteLLMJSON(data) {
            catalog = parsed
        } else if let data = readFileCapped(at: stamp.path, maxBytes: Self.maxLiteLLMBytes),
                  let parsed = NativePricingCatalog.parseLiteLLMJSON(data) {
            catalog = parsed
        } else {
            catalog = .fallback
        }
        pricingLock.withLock {
            memPricingStamp = stamp
            memPricingCatalog = catalog
        }
        return catalog
    }

    // MARK: - Fast POSIX Directory Discovery (Zero-Subprocess, Read-Only)

    @inline(__always)
    private static func fnv1a64(_ s: String) -> UInt64 {
        AppDate.withReadOnlyUTF8(s) { buf in
            var h: UInt64 = 0xCBF2_9CE4_8422_2325
            for b in buf { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01B3 }
            return h
        }
    }

    @inline(__always)
    private static func fnv1a64Continue(_ seed: UInt64, bytes: UnsafePointer<UInt8>, count: Int) -> UInt64 {
        var h = seed
        var i = 0
        while i < count {
            h = (h ^ UInt64(bytes[i])) &* 0x0000_0100_0000_01B3
            i &+= 1
        }
        return h
    }

    private static func stripTrailingSlash(_ path: String) -> String {
        guard path.count > 1 else { return path }
        var end = path.endIndex
        while end > path.index(after: path.startIndex), path[path.index(before: end)] == "/" {
            end = path.index(before: end)
        }
        return end == path.endIndex ? path : String(path[..<end])
    }

    private static func hasJSONLSuffix(_ name: UnsafePointer<UInt8>, len: Int) -> Bool {
        len > 6
            && name[len &- 6] == 0x2E && name[len &- 5] == 0x6A && name[len &- 4] == 0x73
            && name[len &- 3] == 0x6F && name[len &- 2] == 0x6E && name[len &- 1] == 0x6C
    }

    private func directoryContainsJSONL(_ root: String) -> Bool {
        var stack: [String] = [root]
        var visitedDirs = Set<UInt64>()
        while let dirPath = stack.popLast() {
            var dirSt = Darwin.stat()
            guard stat(dirPath, &dirSt) == 0, (dirSt.st_mode & S_IFMT) == S_IFDIR else { continue }
            let dirKey = (UInt64(UInt32(bitPattern: dirSt.st_dev)) << 32) ^ UInt64(dirSt.st_ino)
            guard visitedDirs.insert(dirKey).inserted else { continue }
            guard let dir = Darwin.opendir(dirPath) else { continue }
            defer { Darwin.closedir(dir) }
            let fd = Darwin.dirfd(dir)
            while let ent = Darwin.readdir(dir) {
                let nLen = Int(ent.pointee.d_namlen)
                guard nLen > 0 else { continue }
                let dType = ent.pointee.d_type
                let decision: Int = withUnsafePointer(to: &ent.pointee.d_name) { ptr in
                    ptr.withMemoryRebound(to: UInt8.self, capacity: nLen) { nb in
                        if nLen == 1 && nb[0] == 0x2E { return 0 }
                        if nLen == 2 && nb[0] == 0x2E && nb[1] == 0x2E { return 0 }
                        if Self.hasJSONLSuffix(nb, len: nLen) {
                            if dType == UInt8(DT_REG) { return 2 }
                            if dType == UInt8(DT_LNK) || dType == UInt8(DT_UNKNOWN) { return 3 }
                            return 0
                        }
                        if dType == UInt8(DT_DIR) || dType == UInt8(DT_LNK) || dType == UInt8(DT_UNKNOWN) { return 1 }
                        return 0
                    }
                }
                if decision == 2 { return true }
                if decision == 3 || decision == 1 {
                    let name: String = withUnsafePointer(to: &ent.pointee.d_name) { ptr in
                        ptr.withMemoryRebound(to: UInt8.self, capacity: nLen) { nb in
                            String(decoding: UnsafeBufferPointer(start: nb, count: nLen), as: UTF8.self)
                        }
                    }
                    if decision == 3 {
                        var st = Darwin.stat()
                        if fd >= 0 && Darwin.fstatat(fd, name, &st, 0) == 0 && (st.st_mode & S_IFMT) == S_IFREG {
                            return true
                        }
                    } else {
                        stack.append(dirPath == "/" ? "/\(name)" : "\(dirPath)/\(name)")
                    }
                }
            }
        }
        return false
    }

    private func computeFastSignature(for source: AgentSource) -> SourceFSSig? {
        guard let topo = stateLock.withLock({ cachedTopologies[source] }) else { return nil }
        var st = Darwin.stat()
        for missing in topo.missingRoots {
            if stat(missing, &st) == 0 { return nil }
        }
        let nonFileDirs = topo.nonFileDirs
        let fileDirs = topo.fileDirs
        if fileDirs.isEmpty && nonFileDirs.isEmpty { return SourceFSSig() }

        let totalWork = fileDirs.count + nonFileDirs.count
        let workerCount = min(4, max(1, totalWork >= 8 ? 4 : 1))
        if workerCount == 1 {
            for nf in nonFileDirs {
                guard stat(nf.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return nil }
                let devIno = (UInt64(UInt32(bitPattern: st.st_dev)) << 32) ^ UInt64(st.st_ino)
                let mNs = Int64(st.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(st.st_mtimespec.tv_nsec)
                if devIno != nf.devIno || mNs != nf.mtimeNs { return nil }
            }
            return fileDirs.isEmpty ? SourceFSSig() : Self.scanFileDirsSignatureSlice(fileDirs, start: 0, end: fileDirs.count)
        }

        var partialSigs = Array<SourceFSSig>(repeating: SourceFSSig(), count: workerCount)
        var failedFlag = false
        var failLock = os_unfair_lock_s()
        let nfChunk = (nonFileDirs.count + workerCount - 1) / workerCount
        let fdChunk = (fileDirs.count + workerCount - 1) / workerCount
        partialSigs.withUnsafeMutableBufferPointer { sigBuf in
            DispatchQueue.concurrentPerform(iterations: workerCount) { w in
                os_unfair_lock_lock(&failLock)
                let alreadyFailed = failedFlag
                os_unfair_lock_unlock(&failLock)
                if alreadyFailed { return }

                let nfS = w * nfChunk
                let nfE = min(nonFileDirs.count, nfS + nfChunk)
                if nfS < nfE {
                    var localSt = Darwin.stat()
                    for i in nfS..<nfE {
                        let nf = nonFileDirs[i]
                        guard stat(nf.path, &localSt) == 0, (localSt.st_mode & S_IFMT) == S_IFDIR else {
                            os_unfair_lock_lock(&failLock)
                            failedFlag = true
                            os_unfair_lock_unlock(&failLock)
                            return
                        }
                        let devIno = (UInt64(UInt32(bitPattern: localSt.st_dev)) << 32) ^ UInt64(localSt.st_ino)
                        let mNs = Int64(localSt.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(localSt.st_mtimespec.tv_nsec)
                        if devIno != nf.devIno || mNs != nf.mtimeNs {
                            os_unfair_lock_lock(&failLock)
                            failedFlag = true
                            os_unfair_lock_unlock(&failLock)
                            return
                        }
                    }
                }

                let s = w * fdChunk
                let e = min(fileDirs.count, s + fdChunk)
                guard s < e else { return }
                if let sub = Self.scanFileDirsSignatureSlice(fileDirs, start: s, end: e) {
                    sigBuf[w] = sub
                } else {
                    os_unfair_lock_lock(&failLock)
                    failedFlag = true
                    os_unfair_lock_unlock(&failLock)
                }
            }
        }
        if failedFlag { return nil }
        var total = SourceFSSig()
        for p in partialSigs { total.merge(p) }
        return total
    }

    private static func scanFileDirsSignatureSlice(_ fileDirs: [CachedFileDir], start: Int, end: Int) -> SourceFSSig? {
        var al = attrlist()
        al.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        al.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
            | attrgroup_t(ATTR_CMN_NAME)
            | attrgroup_t(ATTR_CMN_OBJTYPE)
            | attrgroup_t(ATTR_CMN_MODTIME)
            | attrgroup_t(ATTR_CMN_FILEID)
        al.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH)

        var sig = SourceFSSig()
        var aborted = false

        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 32_768) { bulkBuf in
            let bulkBase = UnsafeMutableRawPointer(bulkBuf.baseAddress!)
            let bulkLen = bulkBuf.count

            for idx in start..<end {
                let fdNode = fileDirs[idx]
                let fd = Darwin.open(fdNode.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
                guard fd >= 0 else { aborted = true; break }
                var dirSt = Darwin.stat()
                guard Darwin.fstat(fd, &dirSt) == 0, (dirSt.st_mode & S_IFMT) == S_IFDIR else {
                    Darwin.close(fd)
                    aborted = true
                    break
                }
                let devIno = (UInt64(UInt32(bitPattern: dirSt.st_dev)) << 32) ^ UInt64(dirSt.st_ino)
                let dirMNs = Int64(dirSt.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(dirSt.st_mtimespec.tv_nsec)
                if devIno != fdNode.devIno || dirMNs != fdNode.mtimeNs {
                    Darwin.close(fd)
                    aborted = true
                    break
                }

                while true {
                    let count = Darwin.getattrlistbulk(fd, &al, bulkBase, bulkLen, 0)
                    if count < 0 { aborted = true; break }
                    if count == 0 { break }
                    var ptr = UnsafeRawPointer(bulkBase)
                    for _ in 0..<count {
                        let recLen = Int(ptr.loadUnaligned(as: UInt32.self))
                        guard recLen >= 4 + MemoryLayout<attribute_set_t>.size else { aborted = true; break }
                        let ret = ptr.advanced(by: 4).loadUnaligned(as: attribute_set_t.self)
                        var cur = ptr.advanced(by: 4 + MemoryLayout<attribute_set_t>.size)

                        var namePtr: UnsafePointer<UInt8>? = nil
                        var nameLen = 0
                        if (ret.commonattr & attrgroup_t(ATTR_CMN_NAME)) != 0 {
                            let ref = cur.loadUnaligned(as: attrreference_t.self)
                            let cPtr = cur.advanced(by: Int(ref.attr_dataoffset)).assumingMemoryBound(to: CChar.self)
                            nameLen = Int(strlen(cPtr))
                            namePtr = UnsafeRawPointer(cPtr).assumingMemoryBound(to: UInt8.self)
                            cur = cur.advanced(by: MemoryLayout<attrreference_t>.size)
                        }
                        var objType: fsobj_type_t = 0
                        if (ret.commonattr & attrgroup_t(ATTR_CMN_OBJTYPE)) != 0 {
                            objType = cur.loadUnaligned(as: fsobj_type_t.self)
                            cur = cur.advanced(by: MemoryLayout<fsobj_type_t>.size)
                        }
                        var mtimeNs: Int64 = 0
                        if (ret.commonattr & attrgroup_t(ATTR_CMN_MODTIME)) != 0 {
                            let ts = cur.loadUnaligned(as: timespec.self)
                            mtimeNs = Int64(ts.tv_sec) &* 1_000_000_000 &+ Int64(ts.tv_nsec)
                            cur = cur.advanced(by: MemoryLayout<timespec>.size)
                        }
                        var fileId: UInt64 = 0
                        if (ret.commonattr & attrgroup_t(ATTR_CMN_FILEID)) != 0 {
                            fileId = cur.loadUnaligned(as: UInt64.self)
                            cur = cur.advanced(by: MemoryLayout<UInt64>.size)
                        }
                        var fsize: Int64 = 0
                        if (ret.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH)) != 0 {
                            fsize = cur.loadUnaligned(as: off_t.self)
                        }

                        if objType == fsobj_type_t(VREG.rawValue), fsize > 0, let nb = namePtr, Self.hasJSONLSuffix(nb, len: nameLen) {
                            let pHash = Self.fnv1a64Continue(fdNode.pathHashWithSlash, bytes: nb, count: nameLen)
                            sig.add(pathHash: pHash, inode: fileId, mtimeNs: mtimeNs, size: fsize)
                        } else if objType == fsobj_type_t(VLNK.rawValue) {
                            aborted = true
                            break
                        }
                        ptr = ptr.advanced(by: recLen)
                    }
                    if aborted { break }
                }
                Darwin.close(fd)
                if aborted { break }
            }
        }
        return aborted ? nil : sig
    }

    private func discoverFiles(for source: AgentSource) -> ([DiscoveredExternalFile], SourceFSSig) {
        var files: [DiscoveredExternalFile] = []
        var sig = SourceFSSig()
        var visitedDirs = Set<UInt64>()
        var seenFileDevIno = Set<UInt64>()
        var stack: [String] = []
        var missingRoots: [String] = []
        var nonFileDirs: [CachedNonFileDir] = []
        var fileDirs: [CachedFileDir] = []
        var canFastSign = true

        for root in rootDirectories(for: source) {
            let clean = Self.stripTrailingSlash(root)
            var st = Darwin.stat()
            if stat(clean, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR {
                stack.append(clean)
            } else {
                missingRoots.append(clean)
            }
        }
        guard !stack.isEmpty else {
            let emptyTopo = CachedDirTopology(missingRoots: missingRoots, nonFileDirs: [], fileDirs: [])
            stateLock.withLock { cachedTopologies[source] = emptyTopo }
            return ([], sig)
        }

        var al = attrlist()
        al.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        al.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
            | attrgroup_t(ATTR_CMN_NAME)
            | attrgroup_t(ATTR_CMN_OBJTYPE)
            | attrgroup_t(ATTR_CMN_MODTIME)
            | attrgroup_t(ATTR_CMN_FILEID)
        al.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH)

        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 65_536) { bulkBuf in
            let bulkBase = UnsafeMutableRawPointer(bulkBuf.baseAddress!)
            let bulkLen = bulkBuf.count

            while let dirPath = stack.popLast() {
                let fd = Darwin.open(dirPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
                if fd >= 0 {
                    var dirSt = Darwin.stat()
                    guard Darwin.fstat(fd, &dirSt) == 0, (dirSt.st_mode & S_IFMT) == S_IFDIR else {
                        Darwin.close(fd)
                        continue
                    }
                    let devPart = UInt64(UInt32(bitPattern: dirSt.st_dev)) << 32
                    let dirKey = devPart ^ UInt64(dirSt.st_ino)
                    guard visitedDirs.insert(dirKey).inserted else {
                        Darwin.close(fd)
                        continue
                    }
                    let dirMtimeNs = Int64(dirSt.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(dirSt.st_mtimespec.tv_nsec)
                    let dirSlashHash = Self.fnv1a64("\(dirPath)/")
                    var sawAnyJSONLInDir = false
                    var bulkOK = true
                    while true {
                        let count = Darwin.getattrlistbulk(fd, &al, bulkBase, bulkLen, 0)
                        if count < 0 { bulkOK = false; break }
                        if count == 0 { break }
                        var ptr = UnsafeRawPointer(bulkBase)
                        for _ in 0..<count {
                            let recLen = Int(ptr.loadUnaligned(as: UInt32.self))
                            guard recLen >= 4 + MemoryLayout<attribute_set_t>.size else { break }
                            let ret = ptr.advanced(by: 4).loadUnaligned(as: attribute_set_t.self)
                            var cur = ptr.advanced(by: 4 + MemoryLayout<attribute_set_t>.size)

                            var namePtr: UnsafePointer<UInt8>? = nil
                            var nameLen = 0
                            if (ret.commonattr & attrgroup_t(ATTR_CMN_NAME)) != 0 {
                                let ref = cur.loadUnaligned(as: attrreference_t.self)
                                let cPtr = cur.advanced(by: Int(ref.attr_dataoffset)).assumingMemoryBound(to: CChar.self)
                                nameLen = Int(strlen(cPtr))
                                namePtr = UnsafeRawPointer(cPtr).assumingMemoryBound(to: UInt8.self)
                                cur = cur.advanced(by: MemoryLayout<attrreference_t>.size)
                            }
                            var objType: fsobj_type_t = 0
                            if (ret.commonattr & attrgroup_t(ATTR_CMN_OBJTYPE)) != 0 {
                                objType = cur.loadUnaligned(as: fsobj_type_t.self)
                                cur = cur.advanced(by: MemoryLayout<fsobj_type_t>.size)
                            }
                            var mtimeNs: Int64 = 0
                            if (ret.commonattr & attrgroup_t(ATTR_CMN_MODTIME)) != 0 {
                                let ts = cur.loadUnaligned(as: timespec.self)
                                mtimeNs = Int64(ts.tv_sec) &* 1_000_000_000 &+ Int64(ts.tv_nsec)
                                cur = cur.advanced(by: MemoryLayout<timespec>.size)
                            }
                            var fileId: UInt64 = 0
                            if (ret.commonattr & attrgroup_t(ATTR_CMN_FILEID)) != 0 {
                                fileId = cur.loadUnaligned(as: UInt64.self)
                                cur = cur.advanced(by: MemoryLayout<UInt64>.size)
                            }
                            var fsize: Int64 = 0
                            if (ret.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH)) != 0 {
                                fsize = cur.loadUnaligned(as: off_t.self)
                            }

                            if let nb = namePtr, nameLen > 0 {
                                if objType == fsobj_type_t(VDIR.rawValue) {
                                    if !(nameLen == 1 && nb[0] == 0x2E) && !(nameLen == 2 && nb[0] == 0x2E && nb[1] == 0x2E) {
                                        let name = String(decoding: UnsafeBufferPointer(start: nb, count: nameLen), as: UTF8.self)
                                        stack.append("\(dirPath)/\(name)")
                                    }
                                } else if objType == fsobj_type_t(VREG.rawValue) {
                                    if Self.hasJSONLSuffix(nb, len: nameLen) {
                                        sawAnyJSONLInDir = true
                                        if fsize > 0 {
                                            let key = devPart ^ fileId
                                            if seenFileDevIno.insert(key).inserted {
                                                let name = String(decoding: UnsafeBufferPointer(start: nb, count: nameLen), as: UTF8.self)
                                                let fullPath = "\(dirPath)/\(name)"
                                                let pHash = Self.fnv1a64Continue(dirSlashHash, bytes: nb, count: nameLen)
                                                files.append(DiscoveredExternalFile(path: fullPath, inode: fileId, mtimeNs: mtimeNs, size: fsize))
                                                sig.add(pathHash: pHash, inode: fileId, mtimeNs: mtimeNs, size: fsize)
                                            } else {
                                                canFastSign = false
                                            }
                                        }
                                    }
                                } else if objType == fsobj_type_t(VLNK.rawValue) {
                                    canFastSign = false
                                    let name = String(decoding: UnsafeBufferPointer(start: nb, count: nameLen), as: UTF8.self)
                                    let fullPath = "\(dirPath)/\(name)"
                                    var targetSt = Darwin.stat()
                                    if stat(fullPath, &targetSt) == 0 {
                                        let mode = targetSt.st_mode & S_IFMT
                                        if mode == S_IFDIR {
                                            stack.append(fullPath)
                                        } else if mode == S_IFREG && targetSt.st_size > 0 && name.hasSuffix(".jsonl") {
                                            let key = (UInt64(UInt32(bitPattern: targetSt.st_dev)) << 32) ^ UInt64(targetSt.st_ino)
                                            if seenFileDevIno.insert(key).inserted {
                                                let mNs = Int64(targetSt.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(targetSt.st_mtimespec.tv_nsec)
                                                files.append(DiscoveredExternalFile(path: fullPath, inode: UInt64(targetSt.st_ino), mtimeNs: mNs, size: Int64(targetSt.st_size)))
                                                sig.add(pathHash: Self.fnv1a64(fullPath), inode: UInt64(targetSt.st_ino), mtimeNs: mNs, size: Int64(targetSt.st_size))
                                            }
                                        }
                                    }
                                }
                            }
                            ptr = ptr.advanced(by: recLen)
                        }
                    }
                    Darwin.close(fd)
                    if bulkOK {
                        if sawAnyJSONLInDir {
                            fileDirs.append(CachedFileDir(path: dirPath, devIno: dirKey, mtimeNs: dirMtimeNs, pathHashWithSlash: dirSlashHash))
                        } else {
                            nonFileDirs.append(CachedNonFileDir(path: dirPath, devIno: dirKey, mtimeNs: dirMtimeNs))
                        }
                        continue
                    }
                    canFastSign = false
                } else {
                    canFastSign = false
                }

                var dirSt = Darwin.stat()
                guard stat(dirPath, &dirSt) == 0, (dirSt.st_mode & S_IFMT) == S_IFDIR else { continue }
                let devPart = UInt64(UInt32(bitPattern: dirSt.st_dev)) << 32
                let dirKey = devPart ^ UInt64(dirSt.st_ino)
                guard visitedDirs.insert(dirKey).inserted else { continue }

                // Fallback POSIX opendir/readdir + fstatat
                guard let dir = Darwin.opendir(dirPath) else { continue }
                defer { Darwin.closedir(dir) }
                let dfd = Darwin.dirfd(dir)
                while let ent = Darwin.readdir(dir) {
                    let nLen = Int(ent.pointee.d_namlen)
                    guard nLen > 0 else { continue }
                    let name: String = withUnsafePointer(to: &ent.pointee.d_name) { ptr in
                        ptr.withMemoryRebound(to: UInt8.self, capacity: nLen) { nb in
                            String(decoding: UnsafeBufferPointer(start: nb, count: nLen), as: UTF8.self)
                        }
                    }
                    if name == "." || name == ".." { continue }
                    let fullPath = "\(dirPath)/\(name)"
                    var st = Darwin.stat()
                    guard dfd >= 0 && Darwin.fstatat(dfd, name, &st, 0) == 0 else { continue }
                    let mode = st.st_mode & S_IFMT
                    if mode == S_IFDIR {
                        stack.append(fullPath)
                    } else if mode == S_IFREG && st.st_size > 0 && name.hasSuffix(".jsonl") {
                        let key = (UInt64(UInt32(bitPattern: st.st_dev)) << 32) ^ UInt64(st.st_ino)
                        if seenFileDevIno.insert(key).inserted {
                            let mNs = Int64(st.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(st.st_mtimespec.tv_nsec)
                            files.append(DiscoveredExternalFile(path: fullPath, inode: UInt64(st.st_ino), mtimeNs: mNs, size: Int64(st.st_size)))
                            sig.add(pathHash: Self.fnv1a64(fullPath), inode: UInt64(st.st_ino), mtimeNs: mNs, size: Int64(st.st_size))
                        }
                    }
                }
            }
        }

        if canFastSign {
            let topo = CachedDirTopology(missingRoots: missingRoots, nonFileDirs: nonFileDirs, fileDirs: fileDirs)
            stateLock.withLock { cachedTopologies[source] = topo }
        } else {
            stateLock.withLock { _ = cachedTopologies.removeValue(forKey: source) }
        }

        return (files, sig)
    }

    // MARK: - Parallel mmap Parsing + Mapped Lazy Binary Cache ("AGYX" v2)

    private func loadMappedCacheLocked(cachePath: String, gapMinutes: Int, tzStamp: String) -> ExternalMappedCacheIndex? {
        var st = Darwin.stat()
        guard stat(cachePath, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0 else {
            memCacheStamp = nil
            memMappedCache = nil
            return nil
        }
        let mtimeNs = Int64(st.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(st.st_mtimespec.tv_nsec)
        let stamp = CacheDiskStamp(cachePath: cachePath, mtimeNs: mtimeNs, size: Int64(st.st_size), gapMinutes: gapMinutes, tzStamp: tzStamp)
        if memCacheStamp == stamp, let existing = memMappedCache {
            return existing
        }

        if let data = try? Data(contentsOf: URL(fileURLWithPath: cachePath), options: .alwaysMapped),
           let mapped = ExternalParsersLogic.openMappedCache(data, expectedTZStamp: tzStamp, expectedGapMinutes: gapMinutes) {
            memCacheStamp = stamp
            memMappedCache = mapped
            return mapped
        }
        memCacheStamp = nil
        memMappedCache = nil
        return nil
    }

    private func ensureSyncedMappedCache(
        source: AgentSource,
        files: [DiscoveredExternalFile],
        gapMinutes: Int,
        tzStamp: String,
        timeZone: TimeZone
    ) -> (index: ExternalMappedCacheIndex?, fallbackEntries: [ExternalParsedFileEntry]) {
        let cachePath = cacheFilePath()
        let currentIndex = stateLock.withLock {
            loadMappedCacheLocked(cachePath: cachePath, gapMinutes: gapMinutes, tzStamp: tzStamp)
        }

        var hitIndices: [Int] = []
        hitIndices.reserveCapacity(files.count)
        var misses: [DiscoveredExternalFile] = []
        var activeKeys = Set<ExternalCacheKey>()
        activeKeys.reserveCapacity(files.count)

        for f in files {
            let key = ExternalCacheKey(source: source, path: f.path)
            activeKeys.insert(key)
            if let idx = currentIndex?.byKey[key],
               let hdr = currentIndex?.headers[idx],
               hdr.source == source,
               (hdr.inode == f.inode || hdr.inode == 0),
               hdr.mtimeNs == f.mtimeNs,
               hdr.size == f.size {
                hitIndices.append(idx)
            } else {
                misses.append(f)
            }
        }

        let hasPruned: Bool = {
            guard let idx = currentIndex else { return false }
            for h in idx.headers where h.source == source {
                if !activeKeys.contains(ExternalCacheKey(source: h.source, path: h.path)) { return true }
            }
            return false
        }()

        if misses.isEmpty && !hasPruned, let idx = currentIndex {
            return (idx, [])
        }

        // Rebuild compact AGYX v3 in bounded 16-file batches so peak MALLOC_SMALL occupancy stays < 512 KB even on 500+ cold files.
        struct RebuildPlanItem {
            let source: AgentSource
            let path: String
            let baseSlot: Int
            let missFile: DiscoveredExternalFile?
        }

        let builtIndex: ExternalMappedCacheIndex? = stateLock.withLock {
            autoreleasepool {
                let freshBase = loadMappedCacheLocked(cachePath: cachePath, gapMinutes: gapMinutes, tzStamp: tzStamp)
                var plan: [RebuildPlanItem] = []
                plan.reserveCapacity((freshBase?.headers.count ?? 0) + files.count)

                var remainingMissCount = 0
                if let base = freshBase {
                    for i in 0..<base.headers.count {
                        let h = base.headers[i]
                        if h.source != source {
                            plan.append(RebuildPlanItem(source: h.source, path: h.path, baseSlot: i, missFile: nil))
                        }
                    }
                }

                for f in files {
                    let key = ExternalCacheKey(source: source, path: f.path)
                    if let slot = freshBase?.byKey[key],
                       let hdr = freshBase?.headers[slot],
                       hdr.source == source,
                       (hdr.inode == f.inode || hdr.inode == 0),
                       hdr.mtimeNs == f.mtimeNs,
                       hdr.size == f.size {
                        plan.append(RebuildPlanItem(source: source, path: f.path, baseSlot: slot, missFile: nil))
                    } else {
                        remainingMissCount &+= 1
                        plan.append(RebuildPlanItem(source: source, path: f.path, baseSlot: -1, missFile: f))
                    }
                }

                if remainingMissCount == 0, let base = freshBase, plan.count == base.headers.count {
                    return base
                }

                plan.sort { a, b in
                    if a.source.rawValue != b.source.rawValue { return a.source.rawValue < b.source.rawValue }
                    return a.path < b.path
                }

                var builder = ExternalCacheBuilder(estimatedBytes: max(65_536, plan.count &* 640))
                let batchSize = 16
                var chunkStart = 0
                while chunkStart < plan.count {
                    let chunkEnd = min(plan.count, chunkStart &+ batchSize)
                    autoreleasepool {
                        var chunkMissOffsets: [Int] = []
                        for pos in chunkStart..<chunkEnd where plan[pos].missFile != nil {
                            chunkMissOffsets.append(pos)
                        }

                        var parsedBatch = Array<ExternalParsedFileEntry?>(repeating: nil, count: chunkMissOffsets.count)
                        if chunkMissOffsets.count == 1 {
                            if let mf = plan[chunkMissOffsets[0]].missFile {
                                parsedBatch[0] = self.parseSingleFile(mf, source: source, gapMinutes: gapMinutes, timeZone: timeZone)
                            }
                        } else if chunkMissOffsets.count > 1 {
                            let workerCount = min(4, max(2, ProcessInfo.processInfo.activeProcessorCount), chunkMissOffsets.count)
                            var nextIdx = 0
                            var idxLock = os_unfair_lock_s()
                            parsedBatch.withUnsafeMutableBufferPointer { outBuf in
                                DispatchQueue.concurrentPerform(iterations: workerCount) { _ in
                                    while true {
                                        os_unfair_lock_lock(&idxLock)
                                        let mIdx = nextIdx
                                        nextIdx &+= 1
                                        os_unfair_lock_unlock(&idxLock)
                                        if mIdx >= chunkMissOffsets.count { break }
                                        if let mf = plan[chunkMissOffsets[mIdx]].missFile {
                                            autoreleasepool {
                                                outBuf[mIdx] = self.parseSingleFile(mf, source: source, gapMinutes: gapMinutes, timeZone: timeZone)
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        var missCursor = 0
                        for pos in chunkStart..<chunkEnd {
                            let item = plan[pos]
                            if item.baseSlot >= 0 {
                                autoreleasepool {
                                    if let existing = freshBase?.decodeFullEntry(at: item.baseSlot) {
                                        builder.appendEntry(existing)
                                    }
                                }
                            } else {
                                if let parsed = parsedBatch[missCursor] {
                                    builder.appendEntry(parsed)
                                }
                                missCursor &+= 1
                            }
                        }
                    }
                    chunkStart = chunkEnd
                }

                if builder.writeAtomically(toPath: cachePath, tzStamp: tzStamp, gapMinutes: gapMinutes) {
                    return loadMappedCacheLocked(cachePath: cachePath, gapMinutes: gapMinutes, tzStamp: tzStamp)
                }
                let encoded = builder.finalize(tzStamp: tzStamp, gapMinutes: gapMinutes)
                let inMem = ExternalParsersLogic.openMappedCache(encoded, expectedTZStamp: tzStamp, expectedGapMinutes: gapMinutes)
                memCacheStamp = nil
                memMappedCache = inMem
                return inMem
            }
        }
        malloc_zone_pressure_relief(nil, 0)
        return (builtIndex, [])
    }

    @inline(__always)
    private static func headerOverlapsWindow(_ h: ExternalCacheHeaderSlot, startEpoch: Int?, endEpoch: Int?) -> Bool {
        guard startEpoch != nil || endEpoch != nil else { return true }
        guard let f = h.firstTsEpoch, let l = h.lastTsEpoch else { return true }
        if let s = startEpoch, l < s { return false }
        if let e = endEpoch, f > e { return false }
        return true
    }

    private func resolveTargetAndTimeSlots(
        source: AgentSource,
        files: [DiscoveredExternalFile],
        gapMinutes: Int,
        tzStamp: String,
        timeZone: TimeZone,
        startEpoch: Int? = nil,
        endEpoch: Int? = nil
    ) -> (index: ExternalMappedCacheIndex?, targetSlots: [Int], timeSlots: [Int], fallbackEntries: [ExternalParsedFileEntry]) {
        let synced = ensureSyncedMappedCache(source: source, files: files, gapMinutes: gapMinutes, tzStamp: tzStamp, timeZone: timeZone)
        guard let idx = synced.index else { return (nil, [], [], synced.fallbackEntries) }

        var matchedIndices: [Int] = []
        var matchedSids = Set<String>()
        var needFullCodexCorpus = (startEpoch == nil && endEpoch == nil)
        var neededCodexHashes = Set<UInt64>()
        var allSourceIndices: [Int] = []
        allSourceIndices.reserveCapacity(files.count)

        for f in files {
            let key = ExternalCacheKey(source: source, path: f.path)
            guard let slot = idx.byKey[key] else { continue }
            allSourceIndices.append(slot)
            let hdr = idx.headers[slot]
            if Self.headerOverlapsWindow(hdr, startEpoch: startEpoch, endEpoch: endEpoch) {
                matchedIndices.append(slot)
                matchedSids.insert(hdr.sessionId)
                if source == .codex && hdr.hasForeignCodexThread {
                    if hdr.hasZeroCodexThreadHash {
                        needFullCodexCorpus = true
                    } else {
                        if hdr.sessionIdHash != 0 { neededCodexHashes.insert(hdr.sessionIdHash) }
                        for fh in hdr.foreignCodexThreadHashes { neededCodexHashes.insert(fh) }
                    }
                }
            }
        }

        let targetIndices: [Int]
        if source == .codex && needFullCodexCorpus {
            targetIndices = allSourceIndices
        } else if startEpoch != nil || endEpoch != nil {
            if matchedIndices.isEmpty { return (idx, [], [], []) }
            if source == .codex && !neededCodexHashes.isEmpty {
                // Transitive equivalence closure over shared thread_id / session_id hashes (pulls ancestor/sibling forks without scanning unrelated sessions).
                var expanded = true
                while expanded {
                    expanded = false
                    for slot in allSourceIndices {
                        let h = idx.headers[slot]
                        let hit = matchedSids.contains(h.sessionId)
                            || (h.sessionIdHash != 0 && neededCodexHashes.contains(h.sessionIdHash))
                            || h.foreignCodexThreadHashes.contains(where: { neededCodexHashes.contains($0) })
                        if hit {
                            if h.hasZeroCodexThreadHash {
                                needFullCodexCorpus = true
                                expanded = false
                                break
                            }
                            if matchedSids.insert(h.sessionId).inserted { expanded = true }
                            if h.sessionIdHash != 0 && neededCodexHashes.insert(h.sessionIdHash).inserted { expanded = true }
                            for fh in h.foreignCodexThreadHashes where neededCodexHashes.insert(fh).inserted { expanded = true }
                        }
                    }
                }
                if needFullCodexCorpus {
                    targetIndices = allSourceIndices
                } else {
                    targetIndices = allSourceIndices.filter { matchedSids.contains(idx.headers[$0].sessionId) }
                }
            } else {
                targetIndices = allSourceIndices.filter { matchedSids.contains(idx.headers[$0].sessionId) }
            }
        } else {
            targetIndices = allSourceIndices
        }

        let timeIndices = (startEpoch != nil || endEpoch != nil) ? matchedIndices : allSourceIndices
        return (idx, targetIndices, timeIndices, [])
    }

    private func resolveTimeTriples(
        source: AgentSource,
        files: [DiscoveredExternalFile],
        gapMinutes: Int,
        tzStamp: String,
        timeZone: TimeZone,
        startEpoch: Int? = nil,
        endEpoch: Int? = nil
    ) -> [NativeTimeIntervalTriple] {
        let synced = ensureSyncedMappedCache(source: source, files: files, gapMinutes: gapMinutes, tzStamp: tzStamp, timeZone: timeZone)
        guard let idx = synced.index else { return synced.fallbackEntries.flatMap(\.time) }

        var out: [NativeTimeIntervalTriple] = []
        for f in files {
            let key = ExternalCacheKey(source: source, path: f.path)
            guard let slot = idx.byKey[key] else { continue }
            let hdr = idx.headers[slot]
            guard Self.headerOverlapsWindow(hdr, startEpoch: startEpoch, endEpoch: endEpoch) else { continue }
            if let ivs = idx.decodeTimeOnly(at: slot), !ivs.isEmpty {
                out.append(contentsOf: ivs)
            }
        }
        return out
    }

    private func resolveHeaderEntries(
        source: AgentSource,
        files: [DiscoveredExternalFile],
        gapMinutes: Int,
        tzStamp: String,
        timeZone: TimeZone
    ) -> [ExternalParsedFileEntry] {
        let synced = ensureSyncedMappedCache(source: source, files: files, gapMinutes: gapMinutes, tzStamp: tzStamp, timeZone: timeZone)
        guard let idx = synced.index else { return synced.fallbackEntries }

        var out: [ExternalParsedFileEntry] = []
        out.reserveCapacity(files.count)
        for f in files {
            let key = ExternalCacheKey(source: source, path: f.path)
            if let slot = idx.byKey[key] {
                out.append(idx.decodeHeaderOnly(at: slot))
            }
        }
        return out
    }

    private func parseSingleFile(
        _ file: DiscoveredExternalFile,
        source: AgentSource,
        gapMinutes: Int,
        timeZone: TimeZone
    ) -> ExternalParsedFileEntry? {
        let fd = Darwin.open(file.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        let len = Int(st.st_size)
        guard len > 0 else { return nil }
        let inode = UInt64(st.st_ino)
        let mtimeNs = Int64(st.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(st.st_mtimespec.tv_nsec)

        let mapped = Darwin.mmap(nil, len, PROT_READ, MAP_PRIVATE, fd, 0)
        if mapped != MAP_FAILED, let ptr = mapped {
            _ = Darwin.posix_madvise(ptr, len, POSIX_MADV_SEQUENTIAL)
            defer { _ = Darwin.munmap(ptr, len) }
            let buf = UnsafeBufferPointer(start: ptr.assumingMemoryBound(to: UInt8.self), count: len)
            switch source {
            case .codex:
                return ExternalParsersLogic.parseCodexBytes(
                    buf, path: file.path, inode: inode, mtimeNs: mtimeNs, size: Int64(len),
                    gapMinutes: gapMinutes, homeDir: homeDir
                )
            case .claudeCode:
                return ExternalParsersLogic.parseClaudeBytes(
                    buf, path: file.path, inode: inode, mtimeNs: mtimeNs, size: Int64(len),
                    gapMinutes: gapMinutes, timeZone: timeZone, homeDir: homeDir
                )
            case .antigravity:
                return nil
            }
        }

        // Fallback if mmap fails on a non-standard filesystem
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: file.path)) else { return nil }
        switch source {
        case .codex:
            return ExternalParsersLogic.parseCodexData(
                data, path: file.path, inode: inode, mtimeNs: mtimeNs, size: Int64(data.count),
                gapMinutes: gapMinutes, homeDir: homeDir
            )
        case .claudeCode:
            return ExternalParsersLogic.parseClaudeData(
                data, path: file.path, inode: inode, mtimeNs: mtimeNs, size: Int64(data.count),
                gapMinutes: gapMinutes, timeZone: timeZone, homeDir: homeDir
            )
        case .antigravity:
            return nil
        }
    }

    private func readFileCapped(at path: String, maxBytes: Int) -> Data? {
        let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0 else { return nil }
        let readLen = min(Int(st.st_size), maxBytes)
        var data = Data(count: readLen)
        let got: Int = data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return -1 }
            var total = 0
            while total < readLen {
                let n = Darwin.read(fd, base.advanced(by: total), readLen - total)
                if n < 0 {
                    if errno == EINTR { continue }
                    return -1
                }
                if n == 0 { break }
                total += n
            }
            return total
        }
        guard got > 0 else { return nil }
        if got < readLen { data.removeSubrange(got..<readLen) }
        return data
    }

    // MARK: - Bounded LRU Caches

    private func storeRangeCache(_ report: ExternalSourceScanReport, for key: RangeCacheKey) {
        stateLock.withLock {
            if rangeCache[key] == nil {
                rangeCacheOrder.append(key)
                if rangeCacheOrder.count > Self.maxRangeCacheEntries {
                    let evicted = rangeCacheOrder.removeFirst()
                    rangeCache.removeValue(forKey: evicted)
                }
            }
            rangeCache[key] = report
        }
    }

    private func storeYearCache(_ days: [String: DayTimeUsage], for key: YearCacheKey) {
        stateLock.withLock {
            if yearCache[key] == nil {
                yearCacheOrder.append(key)
                if yearCacheOrder.count > Self.maxYearCacheEntries {
                    let evicted = yearCacheOrder.removeFirst()
                    yearCache.removeValue(forKey: evicted)
                }
            }
            yearCache[key] = days
        }
    }

    private func storeReplayCache(_ entry: ReplayCacheEntry, for missionId: String) {
        stateLock.withLock {
            if replayCache[missionId] == nil {
                replayCacheOrder.append(missionId)
                if replayCacheOrder.count > Self.maxReplayCacheEntries {
                    let evicted = replayCacheOrder.removeFirst()
                    replayCache.removeValue(forKey: evicted)
                }
            }
            replayCache[missionId] = entry
        }
    }
}
