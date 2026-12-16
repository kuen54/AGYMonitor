import Darwin
import Foundation
import os

/// Atomic authorization guard passed from `UsageStore` / `SessionReplayService` into `ExternalUsageScanner`.
/// `runCritical` shares the caller's authorization lock with epoch/source mutation (`advance` / `update`),
/// guaranteeing that fast syscalls (`Darwin.open`, `Darwin.rename`) execute ONLY while authorized and can never
/// race past a completed source disable or epoch advance.
struct ExternalAuthGuard: @unchecked Sendable {
    let isCurrent: @Sendable () -> Bool
    let runCritical: @Sendable (_ op: () -> Int32) -> Int32?

    static let alwaysAuthorized = ExternalAuthGuard(
        isCurrent: { true },
        runCritical: { $0() }
    )

    static func checking(_ isCurrent: (@Sendable () -> Bool)?) -> ExternalAuthGuard {
        guard let isCurrent else { return .alwaysAuthorized }
        return ExternalAuthGuard(
            isCurrent: isCurrent,
            runCritical: { op in isCurrent() ? op() : nil }
        )
    }
}

// MARK: - High-Speed Read-Only External Harness Usage Scanner Shell (Codex & Claude Code)

final class ExternalUsageScanner: @unchecked Sendable {
    static let shared = ExternalUsageScanner()

    private static let pricingCacheFileName = "litellm_pricing.json"
    private static let maxLiteLLMBytes = 16 * 1024 * 1024
    private static let maxClaudeReplayFileBytes = 64 * 1024 * 1024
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

    struct DirEnumHooks: @unchecked Sendable {
        var bulkRead: (_ dirPath: String, _ fd: Int32, _ attrList: UnsafeMutablePointer<attrlist>, _ buf: UnsafeMutableRawPointer, _ bufLen: Int, _ options: UInt64) -> Int32
        var fallbackOpenDirFD: (_ dirPath: String) -> Int32
        var fallbackReadDir: (_ dirPath: String, _ dir: UnsafeMutablePointer<DIR>) -> (entry: UnsafeMutablePointer<dirent>?, error: Int32)
        var fallbackCloseDir: (_ dir: UnsafeMutablePointer<DIR>) -> Void
        var statLinkTarget: ((_ fullPath: String, _ st: UnsafeMutablePointer<Darwin.stat>) -> Int32)?

        static let live = DirEnumHooks(
            bulkRead: { _, fd, al, buf, len, opts in
                Darwin.getattrlistbulk(fd, al, buf, len, opts)
            },
            fallbackOpenDirFD: { Darwin.open($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC) },
            fallbackReadDir: { _, dir in
                errno = 0
                let ent = Darwin.readdir(dir)
                return (ent, ent == nil ? errno : 0)
            },
            fallbackCloseDir: { _ = Darwin.closedir($0) },
            statLinkTarget: nil
        )
    }

    var dirEnumHooks: DirEnumHooks = .live
    /// Optional diagnostic/test hooks invoked right when an authorized external dir/file/cache-commit I/O executes (nil in production).
    var onExternalIOAttempt: (@Sendable (AgentSource, String, String) -> Void)?
    var onCacheCommitAttempt: (@Sendable (AgentSource, String) -> Void)?
    /// Test-only hooks fired right before atomic auth-locked fallback dir open, AGYX cold read open, temp file open, and final rename (`nil` in production).
    var onBeforeFallbackDirOpen: (@Sendable (AgentSource, String) -> Void)?
    var onBeforeCacheColdOpen: (@Sendable (AgentSource, String) -> Void)?
    var onBeforeCacheTmpOpen: (@Sendable (AgentSource, String, String) -> Void)?
    var onBeforeCacheRename: (@Sendable (AgentSource, String, String) -> Void)?
    /// Test-only hook fired ONLY when an actual syscall (`"open"`, `"dir_fallback_open"`, `"cache_cold_open"`, `"cache_tmp_open"`, `"rename"`) executed inside `authGuard.runCritical` (`nil` in production).
    var onActualSyscall: (@Sendable (AgentSource, String, String) -> Void)?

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

    struct ExternalYearTimeScanOutcome: Equatable, Sendable {
        let days: [String: DayTimeUsage]
        let diagnostics: SourceScanDiagnostics
    }

    private struct DiscoveredFilesOutcome {
        let files: [DiscoveredExternalFile]
        let sig: SourceFSSig
        let failedDirectoryCount: Int
        let failedFileCount: Int
    }

    private enum ParsedFileOutcome {
        case parsed(ExternalParsedFileEntry)
        case vanished
        case readFailed
    }

    private static func buildScanDiagnostics(
        discoveredFiles: Int,
        failedFiles: Int,
        failedDirs: Int,
        missingDateRanges: [String] = []
    ) -> SourceScanDiagnostics {
        let clampedFailedFiles = max(0, failedFiles)
        let clampedFailedDirs = max(0, failedDirs)
        let readable = max(0, discoveredFiles - clampedFailedFiles)
        if clampedFailedFiles == 0 && clampedFailedDirs == 0 && missingDateRanges.isEmpty {
            return SourceScanDiagnostics(
                status: .complete,
                discoveredFileCount: discoveredFiles,
                readableFileCount: readable,
                failedFileCount: 0,
                failedDirectoryCount: 0,
                missingDateRanges: []
            )
        }
        if readable == 0 && (clampedFailedFiles > 0 || clampedFailedDirs > 0) {
            return SourceScanDiagnostics(
                status: .failed,
                discoveredFileCount: discoveredFiles,
                readableFileCount: 0,
                failedFileCount: clampedFailedFiles,
                failedDirectoryCount: clampedFailedDirs,
                missingDateRanges: missingDateRanges
            )
        }
        return SourceScanDiagnostics(
            status: .partial,
            discoveredFileCount: discoveredFiles,
            readableFileCount: readable,
            failedFileCount: clampedFailedFiles,
            failedDirectoryCount: clampedFailedDirs,
            missingDateRanges: missingDateRanges
        )
    }

    // MARK: - Public Contracts

    func hasLocalData(
        for source: AgentSource,
        isCurrent: (@Sendable () -> Bool)? = nil,
        authGuard: ExternalAuthGuard? = nil
    ) -> Bool {
        let guardObj = authGuard ?? .checking(isCurrent)
        let alive = guardObj.isCurrent
        guard source != .antigravity, alive() else { return false }
        for root in rootDirectories(for: source) {
            guard alive() else { return false }
            if directoryContainsJSONL(root, source: source, authGuard: guardObj) { return true }
        }
        return false
    }

    func sourceFingerprint(
        _ source: AgentSource,
        isCurrent: (@Sendable () -> Bool)? = nil,
        authGuard: ExternalAuthGuard? = nil
    ) -> String? {
        let guardObj = authGuard ?? .checking(isCurrent)
        let alive = guardObj.isCurrent
        guard source != .antigravity, alive() else { return nil }
        if let fastSig = computeFastSignature(for: source, authGuard: guardObj) {
            guard alive() else { return nil }
            guard fastSig.fileCount > 0 else { return nil }
            return "\(source.rawValue):\(fastSig.hexString)"
        }
        guard alive() else { return nil }
        let disc = discoverFilesDetailed(for: source, authGuard: guardObj)
        guard alive() else { return nil }
        if disc.failedDirectoryCount > 0 || disc.failedFileCount > 0 {
            return "\(source.rawValue):\(disc.sig.hexString):err=\(disc.failedDirectoryCount):\(disc.failedFileCount)"
        }
        guard disc.sig.fileCount > 0 else { return nil }
        return "\(source.rawValue):\(disc.sig.hexString)"
    }

    func scanSource(
        _ source: AgentSource,
        rangeSpec: String,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        now: Date = Date(),
        timeZone: TimeZone = .autoupdatingCurrent,
        isCurrent: (@Sendable () -> Bool)? = nil,
        authGuard: ExternalAuthGuard? = nil
    ) -> ExternalSourceScanReport? {
        let outcome = scanSourceOutcome(source, rangeSpec: rangeSpec, gapMinutes: gapMinutes, now: now, timeZone: timeZone, isCurrent: isCurrent, authGuard: authGuard)
        return outcome.diagnostics.isFailed ? nil : outcome.report
    }

    func scanSourceOutcome(
        _ source: AgentSource,
        rangeSpec: String,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        now: Date = Date(),
        timeZone: TimeZone = .autoupdatingCurrent,
        isCurrent: (@Sendable () -> Bool)? = nil,
        authGuard: ExternalAuthGuard? = nil
    ) -> (report: ExternalSourceScanReport?, diagnostics: SourceScanDiagnostics) {
        let guardObj = authGuard ?? .checking(isCurrent)
        let alive = guardObj.isCurrent
        guard source != .antigravity, gapMinutes >= 1, alive() else {
            return (nil, .failedAll(missingDateRanges: [rangeSpec]))
        }
        guard let range = resolveExternalRange(rangeSpec, now: now, timeZone: timeZone) else {
            return (nil, .failedAll(missingDateRanges: [rangeSpec]))
        }

        let tzStamp = NativeScannerLogic.timeZoneStamp(for: timeZone)
        let pricingStamp = currentPricingStamp()

        if let fastSig = computeFastSignature(for: source, authGuard: guardObj) {
            guard alive() else {
                return (nil, .failedAll(missingDateRanges: [rangeSpec]))
            }
            if fastSig.fileCount == 0 {
                let emptyReport = ExternalSourceScanReport(
                    source: source,
                    period: PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0),
                    allDays: [],
                    time: TimeData(gapMinutes: gapMinutes, days: [:]),
                    hasAnyLocalData: false,
                    diagnostics: .completeClean
                )
                return (emptyReport, .completeClean)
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
            if let hit = stateLock.withLock({ rangeCache[fastKey] }), hit.diagnostics.isComplete {
                return alive() ? (hit, hit.diagnostics) : (nil, .failedAll(missingDateRanges: [rangeSpec]))
            }
        }
        guard alive() else {
            return (nil, .failedAll(missingDateRanges: [rangeSpec]))
        }

        let disc = discoverFilesDetailed(for: source, authGuard: guardObj)
        // P0-A: An aborted discovery (!alive()) MUST NOT be classified as a clean empty .complete scan!
        guard alive() else {
            return (nil, .failedAll(missingDateRanges: [rangeSpec]))
        }
        let files = disc.files
        let fsSig = disc.sig
        if files.isEmpty {
            let diag = Self.buildScanDiagnostics(
                discoveredFiles: 0,
                failedFiles: disc.failedFileCount,
                failedDirs: disc.failedDirectoryCount,
                missingDateRanges: (disc.failedFileCount > 0 || disc.failedDirectoryCount > 0) ? [rangeSpec] : []
            )
            if diag.isFailed {
                return (nil, diag)
            }
            let emptyReport = ExternalSourceScanReport(
                source: source,
                period: PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0),
                allDays: [],
                time: TimeData(gapMinutes: gapMinutes, days: [:]),
                hasAnyLocalData: false,
                diagnostics: diag
            )
            return (emptyReport, diag)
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
        if disc.failedDirectoryCount == 0 && disc.failedFileCount == 0,
           let hit = stateLock.withLock({ rangeCache[respKey] }),
           hit.diagnostics.isComplete {
            return alive() ? (hit, hit.diagnostics) : (nil, .failedAll(missingDateRanges: [rangeSpec]))
        }
        guard alive() else {
            return (nil, .failedAll(missingDateRanges: [rangeSpec]))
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
            endEpoch: rangeSpec == "all" ? nil : (Int(ceil(range.endEpoch)) + windowPad),
            authGuard: guardObj
        )

        if needPricingLoad { pricingGroup.wait() }
        guard alive() else {
            return (nil, .failedAll(missingDateRanges: [rangeSpec]))
        }

        let totalFailedFiles = disc.failedFileCount &+ resolvedSlots.failedFileCount
        let diagnostics = Self.buildScanDiagnostics(
            discoveredFiles: files.count &+ disc.failedFileCount,
            failedFiles: totalFailedFiles,
            failedDirs: disc.failedDirectoryCount,
            missingDateRanges: (totalFailedFiles > 0 || disc.failedDirectoryCount > 0) ? [rangeSpec] : []
        )
        if diagnostics.isFailed {
            return (nil, diagnostics)
        }

        let baseReport: ExternalSourceScanReport
        if let idx = resolvedSlots.index {
            if resolvedSlots.targetSlots.isEmpty && resolvedSlots.timeSlots.isEmpty {
                baseReport = ExternalSourceScanReport(
                    source: source,
                    period: PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0),
                    allDays: [],
                    time: TimeData(gapMinutes: gapMinutes, days: [:]),
                    hasAnyLocalData: true,
                    diagnostics: diagnostics
                )
            } else {
                baseReport = ExternalParsersLogic.aggregateFromMappedCache(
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
                ).withDiagnostics(diagnostics)
            }
        } else if resolvedSlots.fallbackEntries.isEmpty {
            baseReport = ExternalSourceScanReport(
                source: source,
                period: PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0),
                allDays: [],
                time: TimeData(gapMinutes: gapMinutes, days: [:]),
                hasAnyLocalData: true,
                diagnostics: diagnostics
            )
        } else {
            baseReport = ExternalParsersLogic.aggregate(
                source: source,
                entries: resolvedSlots.fallbackEntries,
                startDayKey: range.startDayKey,
                endExclusiveDayKey: range.endExclusiveDayKey,
                pricing: pricingCatalog,
                homeDir: homeDir,
                gapMinutes: gapMinutes,
                timeZone: timeZone
            ).withDiagnostics(diagnostics)
        }

        guard alive() else {
            return (nil, .failedAll(missingDateRanges: [rangeSpec]))
        }
        if diagnostics.isComplete {
            storeRangeCache(baseReport, for: respKey)
        }
        return (baseReport, diagnostics)
    }

    func scanYearTimeOutcome(
        source: AgentSource,
        year: Int,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        now: Date = Date(),
        timeZone: TimeZone = .autoupdatingCurrent,
        isCurrent: (@Sendable () -> Bool)? = nil,
        authGuard: ExternalAuthGuard? = nil
    ) -> ExternalYearTimeScanOutcome {
        let guardObj = authGuard ?? .checking(isCurrent)
        let alive = guardObj.isCurrent
        guard source != .antigravity, gapMinutes >= 1, (1970...9998).contains(year), alive() else {
            return ExternalYearTimeScanOutcome(days: [:], diagnostics: .failedAll(missingDateRanges: ["\(year)"]))
        }
        let tzStamp = NativeScannerLogic.timeZoneStamp(for: timeZone)
        if let fastSig = computeFastSignature(for: source, authGuard: guardObj) {
            guard alive() else {
                return ExternalYearTimeScanOutcome(days: [:], diagnostics: .failedAll(missingDateRanges: ["\(year)"]))
            }
            if fastSig.fileCount == 0 {
                return ExternalYearTimeScanOutcome(days: [:], diagnostics: .completeClean)
            }
            let fastKey = YearCacheKey(source: source, year: year, gapMinutes: gapMinutes, tzStamp: tzStamp, fsSig: fastSig)
            if let hit = stateLock.withLock({ yearCache[fastKey] }) {
                return alive()
                    ? ExternalYearTimeScanOutcome(days: hit, diagnostics: .completeClean)
                    : ExternalYearTimeScanOutcome(days: [:], diagnostics: .failedAll(missingDateRanges: ["\(year)"]))
            }
        }
        guard alive() else {
            return ExternalYearTimeScanOutcome(days: [:], diagnostics: .failedAll(missingDateRanges: ["\(year)"]))
        }
        let disc = discoverFilesDetailed(for: source, authGuard: guardObj)
        guard alive() else {
            return ExternalYearTimeScanOutcome(days: [:], diagnostics: .failedAll(missingDateRanges: ["\(year)"]))
        }
        let files = disc.files
        let fsSig = disc.sig
        if files.isEmpty {
            let diag = Self.buildScanDiagnostics(
                discoveredFiles: 0,
                failedFiles: disc.failedFileCount,
                failedDirs: disc.failedDirectoryCount,
                missingDateRanges: (disc.failedFileCount > 0 || disc.failedDirectoryCount > 0) ? ["\(year)"] : []
            )
            return ExternalYearTimeScanOutcome(days: [:], diagnostics: diag)
        }

        let key = YearCacheKey(source: source, year: year, gapMinutes: gapMinutes, tzStamp: tzStamp, fsSig: fsSig)
        if disc.failedDirectoryCount == 0 && disc.failedFileCount == 0,
           let hit = stateLock.withLock({ yearCache[key] }) {
            return alive()
                ? ExternalYearTimeScanOutcome(days: hit, diagnostics: .completeClean)
                : ExternalYearTimeScanOutcome(days: [:], diagnostics: .failedAll(missingDateRanges: ["\(year)"]))
        }
        guard alive() else {
            return ExternalYearTimeScanOutcome(days: [:], diagnostics: .failedAll(missingDateRanges: ["\(year)"]))
        }

        let spec = String(format: "%04d-01-01:%04d-12-31", year, year)
        let yrRange = resolveExternalRange(spec, now: now, timeZone: timeZone)
        let resolvedTriples = resolveTimeTriplesDetailed(
            source: source,
            files: files,
            gapMinutes: gapMinutes,
            tzStamp: tzStamp,
            timeZone: timeZone,
            startEpoch: yrRange.map { Int(floor($0.startEpoch)) - 86_400 },
            endEpoch: yrRange.map { Int(ceil($0.endEpoch)) + 86_400 },
            authGuard: guardObj
        )
        guard alive() else {
            return ExternalYearTimeScanOutcome(days: [:], diagnostics: .failedAll(missingDateRanges: ["\(year)"]))
        }
        let totalFailedFiles = disc.failedFileCount &+ resolvedTriples.failedFileCount
        let diagnostics = Self.buildScanDiagnostics(
            discoveredFiles: files.count &+ disc.failedFileCount,
            failedFiles: totalFailedFiles,
            failedDirs: disc.failedDirectoryCount,
            missingDateRanges: (totalFailedFiles > 0 || disc.failedDirectoryCount > 0) ? ["\(year)"] : []
        )
        if diagnostics.isFailed {
            return ExternalYearTimeScanOutcome(days: [:], diagnostics: diagnostics)
        }
        let days = ExternalParsersLogic.aggregateYearTimeIntervals(
            triples: resolvedTriples.triples,
            year: year,
            gapMinutes: gapMinutes,
            timeZone: timeZone
        )
        guard alive() else {
            return ExternalYearTimeScanOutcome(days: [:], diagnostics: .failedAll(missingDateRanges: ["\(year)"]))
        }
        if diagnostics.isComplete {
            storeYearCache(days, for: key)
        }
        return ExternalYearTimeScanOutcome(days: days, diagnostics: diagnostics)
    }

    func scanYearTimeIntervals(
        source: AgentSource,
        year: Int,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        now: Date = Date(),
        timeZone: TimeZone = .autoupdatingCurrent,
        isCurrent: (@Sendable () -> Bool)? = nil,
        authGuard: ExternalAuthGuard? = nil
    ) -> [String: DayTimeUsage]? {
        let outcome = scanYearTimeOutcome(source: source, year: year, gapMinutes: gapMinutes, now: now, timeZone: timeZone, isCurrent: isCurrent, authGuard: authGuard)
        return outcome.diagnostics.isFailed ? nil : outcome.days
    }

    func scanYearTime(
        source: AgentSource,
        year: Int,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        now: Date = Date(),
        timeZone: TimeZone = .autoupdatingCurrent,
        isCurrent: (@Sendable () -> Bool)? = nil,
        authGuard: ExternalAuthGuard? = nil
    ) -> [String: Int]? {
        scanYearTimeIntervals(source: source, year: year, gapMinutes: gapMinutes, now: now, timeZone: timeZone, isCurrent: isCurrent, authGuard: authGuard)?
            .mapValues(\.totalSeconds)
    }

    func queryTopSessions(
        sources: Set<AgentSource>,
        filter: SessionDrillDownFilter,
        liveSessionIds: Set<String> = [],
        limit: Int = 5,
        timeZone: TimeZone = .autoupdatingCurrent,
        isCurrent: (@Sendable () -> Bool)? = nil,
        authGuardForSource: (@Sendable (AgentSource) -> ExternalAuthGuard)? = nil
    ) -> [SessionSummaryDigest] {
        let fallbackGuard = ExternalAuthGuard.checking(isCurrent)
        let alive = fallbackGuard.isCurrent
        guard alive() else { return [] }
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
            let srcGuard = authGuardForSource?(src) ?? fallbackGuard
            guard alive(), srcGuard.isCurrent() else { return [] }
            let (files, _) = discoverFiles(for: src, authGuard: srcGuard)
            guard alive(), srcGuard.isCurrent(), !files.isEmpty else { continue }
            let resolvedSlots = resolveTargetAndTimeSlots(
                source: src,
                files: files,
                gapMinutes: NativeScannerLogic.defaultGapMinutes,
                tzStamp: tzStamp,
                timeZone: timeZone,
                startEpoch: filterEpochs.start,
                endEpoch: filterEpochs.end,
                authGuard: srcGuard
            )
            guard alive(), srcGuard.isCurrent() else { return [] }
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
        guard alive() else { return [] }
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
        limit: Int = 30,
        isCurrent: (@Sendable () -> Bool)? = nil,
        authGuardForSource: (@Sendable (AgentSource) -> ExternalAuthGuard)? = nil
    ) -> [ReplayMissionSummary] {
        let fallbackGuard = ExternalAuthGuard.checking(isCurrent)
        let alive = fallbackGuard.isCurrent
        guard alive() else { return [] }
        let extSources = AgentSource.allCases.filter { $0 != .antigravity && sources.contains($0) }
        guard !extSources.isEmpty else { return [] }
        let cap = max(1, limit)
        let tz = TimeZone.autoupdatingCurrent
        let tzStamp = NativeScannerLogic.timeZoneStamp(for: tz)

        var combined: [ReplayMissionSummary] = []
        for src in extSources {
            let srcGuard = authGuardForSource?(src) ?? fallbackGuard
            guard alive(), srcGuard.isCurrent() else { return [] }
            let (files, _) = discoverFiles(for: src, authGuard: srcGuard)
            guard alive(), srcGuard.isCurrent(), !files.isEmpty else { continue }
            let entries = resolveHeaderEntries(
                source: src,
                files: files,
                gapMinutes: NativeScannerLogic.defaultGapMinutes,
                tzStamp: tzStamp,
                timeZone: tz,
                countResponses: src == .codex,
                authGuard: srcGuard
            )
            guard alive(), srcGuard.isCurrent() else { return [] }
            combined.append(contentsOf: ExternalParsersLogic.listRecentMissions(
                source: src,
                entries: entries,
                homeDir: homeDir,
                liveSessionIds: liveSessionIds,
                limit: cap
            ))
        }
        guard alive() else { return [] }
        combined.sort {
            if $0.lastActiveAt != $1.lastActiveAt { return $0.lastActiveAt > $1.lastActiveAt }
            return $0.id < $1.id
        }
        return Array(combined.prefix(cap))
    }

    /// Shared discovery includes active and archived sessions via rootDirectories.
    func codexReplayFiles(
        threadIds: Set<String>,
        isCurrent: (@Sendable () -> Bool)? = nil,
        authGuard: ExternalAuthGuard? = nil
    ) -> [ExternalParsedFileEntry] {
        let guardObj = authGuard ?? .checking(isCurrent)
        let alive = guardObj.isCurrent
        guard !threadIds.isEmpty, alive() else { return [] }
        let tz = TimeZone.autoupdatingCurrent
        let files = discoverFiles(for: .codex, authGuard: guardObj).0
        guard alive(), !files.isEmpty else { return [] }
        let entries = resolveHeaderEntries(
            source: .codex,
            files: files,
            gapMinutes: NativeScannerLogic.defaultGapMinutes,
            tzStamp: NativeScannerLogic.timeZoneStamp(for: tz),
            timeZone: tz,
            authGuard: guardObj
        )
        guard alive() else { return [] }
        let tree = CodexThreadIndex(entries)
        let ids = Set(threadIds.flatMap { tree.subtree($0).map(\.id) })
        return entries.filter { ids.contains($0.sessionId) }.sorted { $0.path < $1.path }
    }

    func loadCodexSteps(
        _ entries: [ExternalParsedFileEntry],
        isCurrent: (@Sendable () -> Bool)? = nil,
        authGuard: ExternalAuthGuard? = nil
    ) -> [String: [ReplayRawStep]] {
        let guardObj = authGuard ?? .checking(isCurrent)
        guard guardObj.isCurrent() else { return [:] }
        return ExternalParsersLogic.codexReplaySteps(entries: entries, homeDir: homeDir) { entry in
            guard guardObj.isCurrent() else { return nil }
            self.onExternalIOAttempt?(.codex, "file", entry.path)
            guard guardObj.isCurrent() else { return nil }
            return self.readFileMappedOrRead(at: entry.path, source: .codex, authGuard: guardObj)
        }
    }

    func loadTimeline(
        missionId: String,
        isCurrent: (@Sendable () -> Bool)? = nil,
        authGuard: ExternalAuthGuard? = nil
    ) -> ReplayTimeline? {
        let guardObj = authGuard ?? .checking(isCurrent)
        let alive = guardObj.isCurrent
        guard alive(), let (source, rawSid) = ExternalParsersLogic.parseNamespacedMissionId(missionId) else { return nil }
        let targetEntries: [ExternalParsedFileEntry]
        if source == .codex {
            targetEntries = codexReplayFiles(threadIds: [rawSid], authGuard: guardObj)
        } else {
            let tz = TimeZone.autoupdatingCurrent
            let files = discoverFiles(for: source, authGuard: guardObj).0
            guard alive(), !files.isEmpty else { return nil }
            let entries = resolveHeaderEntries(
                source: source,
                files: files,
                gapMinutes: NativeScannerLogic.defaultGapMinutes,
                tzStamp: NativeScannerLogic.timeZoneStamp(for: tz),
                timeZone: tz,
                authGuard: guardObj
            )
                .filter { $0.sessionId == rawSid }.sorted { $0.path < $1.path }
            let main = entries.filter { !$0.isSubagent }
            targetEntries = main.isEmpty ? entries : main
        }
        guard alive(), !targetEntries.isEmpty else { return nil }

        let pricing = loadPricingCatalog()
        guard alive() else { return nil }
        let stamp = "\(pricing.replaySignature)|" + targetEntries.map { "\($0.inode):\($0.path):\($0.mtimeNs):\($0.size)" }.joined(separator: "|")
        if let cached = stateLock.withLock({ replayCache[missionId] }), cached.stamp == stamp {
            return alive() ? cached.timeline : nil
        }

        var allSteps: [ReplayRawStep] = []
        var children: [ReplayChildInput] = []
        let direct = targetEntries.filter { $0.sessionId == rawSid }
        var bestCwd = direct.first(where: { $0.cwd != "unknown" })?.cwd ?? "unknown"
        var bestTitle = direct.first(where: { !$0.firstMsg.isEmpty })?.firstMsg ?? ""
        if source == .codex {
            guard alive() else { return nil }
            let tracks = loadCodexSteps(targetEntries, authGuard: guardObj)
            guard alive() else { return nil }
            allSteps = tracks[rawSid] ?? []
            children = CodexThreadIndex(targetEntries).replayChildren(of: rawSid, steps: tracks)
        }
        for entry in targetEntries where source == .claudeCode {
            guard alive() else { return nil }
            onExternalIOAttempt?(.claudeCode, "file", entry.path)
            guard alive() else { return nil }
            guard let data = readFileCapped(at: entry.path, maxBytes: Self.maxClaudeReplayFileBytes, source: .claudeCode, authGuard: guardObj), !data.isEmpty else { continue }
            let parsed = ExternalParsersLogic.parseClaudeReplaySteps(
                data: data, workspacePath: bestCwd == "unknown" ? nil : bestCwd, homeDir: homeDir
            )
            if bestCwd == "unknown" && !parsed.cwd.isEmpty { bestCwd = parsed.cwd }
            if bestTitle.isEmpty && !parsed.title.isEmpty { bestTitle = parsed.title }
            for var step in parsed.steps {
                step.stepIndex = allSteps.count
                allSteps.append(step)
            }
        }

        guard alive(), let timeline = ExternalParsersLogic.buildExternalTimeline(
            source: source,
            missionId: missionId,
            title: bestTitle,
            workspacePath: bestCwd,
            homeDir: homeDir,
            steps: allSteps, children: children,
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

    func loadPricingCatalog() -> NativePricingCatalog {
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

    private func directoryContainsJSONL(_ root: String, source: AgentSource, authGuard: ExternalAuthGuard) -> Bool {
        let alive = authGuard.isCurrent
        var stack: [String] = [root]
        var visitedDirs = Set<UInt64>()
        while let dirPath = stack.popLast() {
            guard alive() else { return false }
            var dirSt = Darwin.stat()
            guard stat(dirPath, &dirSt) == 0, (dirSt.st_mode & S_IFMT) == S_IFDIR else { continue }
            let dirKey = (UInt64(UInt32(bitPattern: dirSt.st_dev)) << 32) ^ UInt64(dirSt.st_ino)
            guard visitedDirs.insert(dirKey).inserted else { continue }
            guard alive() else { return false }
            onExternalIOAttempt?(source, "dir", dirPath)
            guard alive() else { return false }
            guard let dirFD = authGuard.runCritical({
                Darwin.open(dirPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            }) else { return false }
            guard dirFD >= 0 else { continue }
            guard let dir = Darwin.fdopendir(dirFD) else {
                Darwin.close(dirFD)
                continue
            }
            defer { Darwin.closedir(dir) }
            let fd = Darwin.dirfd(dir)
            while let ent = Darwin.readdir(dir) {
                guard alive() else { return false }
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

    private func computeFastSignature(for source: AgentSource, authGuard: ExternalAuthGuard) -> SourceFSSig? {
        let alive = authGuard.isCurrent
        guard alive(), let topo = stateLock.withLock({ cachedTopologies[source] }) else { return nil }
        var st = Darwin.stat()
        for missing in topo.missingRoots {
            guard alive() else { return nil }
            if stat(missing, &st) == 0 || (errno != ENOENT && errno != ENOTDIR) { return nil }
        }
        let nonFileDirs = topo.nonFileDirs
        let fileDirs = topo.fileDirs
        if fileDirs.isEmpty && nonFileDirs.isEmpty { return alive() ? SourceFSSig() : nil }

        let ioHook = onExternalIOAttempt
        let totalWork = fileDirs.count + nonFileDirs.count
        let workerCount = min(4, max(1, totalWork >= 8 ? 4 : 1))
        if workerCount == 1 {
            for nf in nonFileDirs {
                guard alive() else { return nil }
                guard stat(nf.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return nil }
                let devIno = (UInt64(UInt32(bitPattern: st.st_dev)) << 32) ^ UInt64(st.st_ino)
                let mNs = Int64(st.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(st.st_mtimespec.tv_nsec)
                if devIno != nf.devIno || mNs != nf.mtimeNs { return nil }
            }
            return fileDirs.isEmpty
                ? (alive() ? SourceFSSig() : nil)
                : Self.scanFileDirsSignatureSlice(fileDirs, start: 0, end: fileDirs.count, source: source, hooks: dirEnumHooks, authGuard: authGuard, ioHook: ioHook)
        }

        let hooks = dirEnumHooks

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
                if alreadyFailed || !alive() { return }

                let nfS = w * nfChunk
                let nfE = min(nonFileDirs.count, nfS + nfChunk)
                if nfS < nfE {
                    var localSt = Darwin.stat()
                    for i in nfS..<nfE {
                        if !alive() {
                            os_unfair_lock_lock(&failLock)
                            failedFlag = true
                            os_unfair_lock_unlock(&failLock)
                            return
                        }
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
                if let sub = Self.scanFileDirsSignatureSlice(fileDirs, start: s, end: e, source: source, hooks: hooks, authGuard: authGuard, ioHook: ioHook) {
                    sigBuf[w] = sub
                } else {
                    os_unfair_lock_lock(&failLock)
                    failedFlag = true
                    os_unfair_lock_unlock(&failLock)
                }
            }
        }
        if failedFlag || !alive() { return nil }
        var total = SourceFSSig()
        for p in partialSigs { total.merge(p) }
        return total
    }

    private static func scanFileDirsSignatureSlice(
        _ fileDirs: [CachedFileDir],
        start: Int,
        end: Int,
        source: AgentSource,
        hooks: DirEnumHooks,
        authGuard: ExternalAuthGuard,
        ioHook: (@Sendable (AgentSource, String, String) -> Void)? = nil
    ) -> SourceFSSig? {
        let alive = authGuard.isCurrent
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
                if !alive() { aborted = true; break }
                let fdNode = fileDirs[idx]
                ioHook?(source, "dir", fdNode.path)
                if !alive() { aborted = true; break }
                guard let fd = authGuard.runCritical({
                    Darwin.open(fdNode.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
                }) else { aborted = true; break }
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
                    if !alive() { aborted = true; break }
                    let count = hooks.bulkRead(fdNode.path, fd, &al, bulkBase, bulkLen, 0)
                    if !alive() { aborted = true; break }
                    if count < 0 { aborted = true; break }
                    if count == 0 { break }
                    var ptr = UnsafeRawPointer(bulkBase)
                    for _ in 0..<count {
                        let recLen = Int(ptr.loadUnaligned(as: UInt32.self))
                        guard recLen >= 4 + MemoryLayout<attribute_set_t>.size else { aborted = true; break }
                        let ret = ptr.advanced(by: 4).loadUnaligned(as: attribute_set_t.self)
                        var cur = ptr.advanced(by: 4 + MemoryLayout<attribute_set_t>.size)

                        var namePtr: UnsafePointer<UInt8>? = nil
                        var nameCPtr: UnsafePointer<CChar>? = nil
                        var nameLen = 0
                        if (ret.commonattr & attrgroup_t(ATTR_CMN_NAME)) != 0 {
                            let ref = cur.loadUnaligned(as: attrreference_t.self)
                            let cPtr = cur.advanced(by: Int(ref.attr_dataoffset)).assumingMemoryBound(to: CChar.self)
                            nameLen = Int(strlen(cPtr))
                            nameCPtr = cPtr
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
                            // M5: Verify actual R_OK permission so chmod 000 on a cached JSONL file invalidates fast signature!
                            if let cp = nameCPtr, Darwin.faccessat(fd, cp, R_OK, 0) != 0 {
                                aborted = true
                                break
                            }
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

    private func discoverFiles(for source: AgentSource, authGuard: ExternalAuthGuard) -> ([DiscoveredExternalFile], SourceFSSig) {
        let res = discoverFilesDetailed(for: source, authGuard: authGuard)
        return (res.files, res.sig)
    }

    private func discoverFilesDetailed(for source: AgentSource, authGuard: ExternalAuthGuard) -> DiscoveredFilesOutcome {
        let alive = authGuard.isCurrent
        guard alive() else {
            return DiscoveredFilesOutcome(files: [], sig: SourceFSSig(), failedDirectoryCount: 0, failedFileCount: 0)
        }
        var files: [DiscoveredExternalFile] = []
        var sig = SourceFSSig()
        var visitedDirs = Set<UInt64>()
        var seenFileDevIno = Set<UInt64>()
        var stack: [String] = []
        var missingRoots: [String] = []
        var nonFileDirs: [CachedNonFileDir] = []
        var fileDirs: [CachedFileDir] = []
        var canFastSign = true
        var failedDirectoryCount = 0
        var failedFileCount = 0
        var aborted = false

        for root in rootDirectories(for: source) {
            guard alive() else {
                return DiscoveredFilesOutcome(files: [], sig: SourceFSSig(), failedDirectoryCount: 0, failedFileCount: 0)
            }
            let clean = Self.stripTrailingSlash(root)
            var st = Darwin.stat()
            if stat(clean, &st) == 0 {
                if (st.st_mode & S_IFMT) == S_IFDIR {
                    stack.append(clean)
                } else {
                    missingRoots.append(clean)
                }
            } else {
                let err = errno
                if err == ENOENT || err == ENOTDIR {
                    missingRoots.append(clean)
                } else {
                    failedDirectoryCount &+= 1
                    canFastSign = false
                }
            }
        }
        guard !stack.isEmpty else {
            if canFastSign && failedDirectoryCount == 0 && failedFileCount == 0 && alive() {
                let emptyTopo = CachedDirTopology(missingRoots: missingRoots, nonFileDirs: [], fileDirs: [])
                stateLock.withLock { cachedTopologies[source] = emptyTopo }
            } else if alive() {
                stateLock.withLock { _ = cachedTopologies.removeValue(forKey: source) }
            }
            return DiscoveredFilesOutcome(files: [], sig: sig, failedDirectoryCount: failedDirectoryCount, failedFileCount: failedFileCount)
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
                if !alive() { aborted = true; break }
                onExternalIOAttempt?(source, "dir", dirPath)
                if !alive() { aborted = true; break }
                var alreadyMarkedVisited = false
                guard let fd = authGuard.runCritical({
                    Darwin.open(dirPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
                }) else { aborted = true; break }
                if fd >= 0 {
                    var dirSt = Darwin.stat()
                    if Darwin.fstat(fd, &dirSt) != 0 {
                        let fstatErr = errno
                        Darwin.close(fd)
                        canFastSign = false
                        if fstatErr != ENOENT && fstatErr != ENOTDIR {
                            failedDirectoryCount &+= 1
                        }
                        continue
                    }
                    guard (dirSt.st_mode & S_IFMT) == S_IFDIR else {
                        Darwin.close(fd)
                        continue
                    }
                    let devPart = UInt64(UInt32(bitPattern: dirSt.st_dev)) << 32
                    let dirKey = devPart ^ UInt64(dirSt.st_ino)
                    guard visitedDirs.insert(dirKey).inserted else {
                        Darwin.close(fd)
                        continue
                    }
                    alreadyMarkedVisited = true

                    // P0-04: Buffer per-directory bulk results before committing so mid-stream bulk failure
                    // (e.g. batch 2 EIO) cleanly discards partial bulk state and re-reads the entire dir via fallback!
                    let dirMtimeNs = Int64(dirSt.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(dirSt.st_mtimespec.tv_nsec)
                    let dirSlashHash = Self.fnv1a64("\(dirPath)/")
                    var sawAnyJSONLInDir = false
                    var bulkOK = true
                    var bulkCanFastSign = canFastSign
                    var dirSubdirs: [String] = []
                    var dirFiles: [(file: DiscoveredExternalFile, devIno: UInt64, pHash: UInt64)] = []
                    var dirFailedFiles = 0
                    var dirFailedDirs = 0

                    while true {
                        if !alive() { aborted = true; break }
                        let count = dirEnumHooks.bulkRead(dirPath, fd, &al, bulkBase, bulkLen, 0)
                        if !alive() { aborted = true; break }
                        if count < 0 { bulkOK = false; break }
                        if count == 0 { break }
                        var ptr = UnsafeRawPointer(bulkBase)
                        for _ in 0..<count {
                            if !alive() { aborted = true; break }
                            let recLen = Int(ptr.loadUnaligned(as: UInt32.self))
                            guard recLen >= 4 + MemoryLayout<attribute_set_t>.size else { bulkOK = false; break }
                            let ret = ptr.advanced(by: 4).loadUnaligned(as: attribute_set_t.self)
                            var cur = ptr.advanced(by: 4 + MemoryLayout<attribute_set_t>.size)

                            var namePtr: UnsafePointer<UInt8>? = nil
                            var nameCPtr: UnsafePointer<CChar>? = nil
                            var nameLen = 0
                            if (ret.commonattr & attrgroup_t(ATTR_CMN_NAME)) != 0 {
                                let ref = cur.loadUnaligned(as: attrreference_t.self)
                                let cPtr = cur.advanced(by: Int(ref.attr_dataoffset)).assumingMemoryBound(to: CChar.self)
                                nameLen = Int(strlen(cPtr))
                                nameCPtr = cPtr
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
                                        dirSubdirs.append("\(dirPath)/\(name)")
                                    }
                                } else if objType == fsobj_type_t(VREG.rawValue) {
                                    if Self.hasJSONLSuffix(nb, len: nameLen) {
                                        sawAnyJSONLInDir = true
                                        if fsize > 0 {
                                            if let cp = nameCPtr, Darwin.faccessat(fd, cp, R_OK, 0) != 0 {
                                                dirFailedFiles &+= 1
                                                bulkCanFastSign = false
                                                ptr = ptr.advanced(by: recLen)
                                                continue
                                            }
                                            let key = devPart ^ fileId
                                            let name = String(decoding: UnsafeBufferPointer(start: nb, count: nameLen), as: UTF8.self)
                                            let fullPath = "\(dirPath)/\(name)"
                                            let pHash = Self.fnv1a64Continue(dirSlashHash, bytes: nb, count: nameLen)
                                            dirFiles.append((DiscoveredExternalFile(path: fullPath, inode: fileId, mtimeNs: mtimeNs, size: fsize), key, pHash))
                                        }
                                    }
                                } else if objType == fsobj_type_t(VLNK.rawValue) {
                                    bulkCanFastSign = false
                                    let name = String(decoding: UnsafeBufferPointer(start: nb, count: nameLen), as: UTF8.self)
                                    let fullPath = "\(dirPath)/\(name)"
                                    var targetSt = Darwin.stat()
                                    let statRC: Int32 = dirEnumHooks.statLinkTarget?(fullPath, &targetSt) ?? stat(fullPath, &targetSt)
                                    if statRC == 0 {
                                        let mode = targetSt.st_mode & S_IFMT
                                        if mode == S_IFDIR {
                                            dirSubdirs.append(fullPath)
                                        } else if mode == S_IFREG && targetSt.st_size > 0 && name.hasSuffix(".jsonl") {
                                            if Darwin.access(fullPath, R_OK) != 0 {
                                                dirFailedFiles &+= 1
                                            } else {
                                                let key = (UInt64(UInt32(bitPattern: targetSt.st_dev)) << 32) ^ UInt64(targetSt.st_ino)
                                                let mNs = Int64(targetSt.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(targetSt.st_mtimespec.tv_nsec)
                                                dirFiles.append((DiscoveredExternalFile(path: fullPath, inode: UInt64(targetSt.st_ino), mtimeNs: mNs, size: Int64(targetSt.st_size)), key, Self.fnv1a64(fullPath)))
                                            }
                                        }
                                    } else {
                                        let err = errno
                                        // R6 M6: Match fallback path — account ANY non-ENOENT/ENOTDIR/ELOOP symlink target stat error
                                        // regardless of `.jsonl` suffix so unreadable symlinked subtrees never report complete!
                                        if err != ENOENT && err != ENOTDIR && err != ELOOP {
                                            if name.hasSuffix(".jsonl") {
                                                dirFailedFiles &+= 1
                                            } else {
                                                dirFailedDirs &+= 1
                                            }
                                        }
                                    }
                                }
                            }
                            ptr = ptr.advanced(by: recLen)
                        }
                        if !bulkOK { break }
                    }
                    Darwin.close(fd)
                    if aborted { break }
                    if bulkOK {
                        canFastSign = bulkCanFastSign
                        failedFileCount &+= dirFailedFiles
                        failedDirectoryCount &+= dirFailedDirs
                        stack.append(contentsOf: dirSubdirs)
                        for item in dirFiles {
                            if seenFileDevIno.insert(item.devIno).inserted {
                                files.append(item.file)
                                sig.add(pathHash: item.pHash, inode: item.file.inode, mtimeNs: item.file.mtimeNs, size: item.file.size)
                            } else {
                                canFastSign = false
                            }
                        }
                        if sawAnyJSONLInDir {
                            fileDirs.append(CachedFileDir(path: dirPath, devIno: dirKey, mtimeNs: dirMtimeNs, pathHashWithSlash: dirSlashHash))
                        } else {
                            nonFileDirs.append(CachedNonFileDir(path: dirPath, devIno: dirKey, mtimeNs: dirMtimeNs))
                        }
                        continue
                    }
                    canFastSign = false
                } else {
                    let openErr = errno
                    canFastSign = false
                    if openErr != ENOENT && openErr != ENOTDIR {
                        // Fallback below will verify; if opendir also fails we count the directory failure once.
                    }
                }

                // P0-04: Fallback POSIX opendir/readdir + fstatat inherits `alreadyMarkedVisited` from failed bulk pass!
                if !alreadyMarkedVisited {
                    var dirSt = Darwin.stat()
                    guard stat(dirPath, &dirSt) == 0 else {
                        let err = errno
                        if err != ENOENT && err != ENOTDIR { failedDirectoryCount &+= 1 }
                        continue
                    }
                    guard (dirSt.st_mode & S_IFMT) == S_IFDIR else { continue }
                    let devPart = UInt64(UInt32(bitPattern: dirSt.st_dev)) << 32
                    let dirKey = devPart ^ UInt64(dirSt.st_ino)
                    guard visitedDirs.insert(dirKey).inserted else { continue }
                }

                if !alive() { aborted = true; break }
                onBeforeFallbackDirOpen?(source, dirPath)
                if !alive() { aborted = true; break }
                let fbOpenFD = dirEnumHooks.fallbackOpenDirFD
                guard let fbFD = authGuard.runCritical({
                    fbOpenFD(dirPath)
                }) else { aborted = true; break }
                onActualSyscall?(source, "dir_fallback_open", dirPath)
                if fbFD < 0 {
                    let err = errno
                    canFastSign = false
                    if err != ENOENT && err != ENOTDIR { failedDirectoryCount &+= 1 }
                    continue
                }
                guard let dir = Darwin.fdopendir(fbFD) else {
                    let err = errno
                    Darwin.close(fbFD)
                    canFastSign = false
                    if err != ENOENT && err != ENOTDIR { failedDirectoryCount &+= 1 }
                    continue
                }
                defer { dirEnumHooks.fallbackCloseDir(dir) }
                let dfd = Darwin.dirfd(dir)
                while true {
                    if !alive() { aborted = true; break }
                    let readRes = dirEnumHooks.fallbackReadDir(dirPath, dir)
                    guard let ent = readRes.entry else {
                        if readRes.error != 0 {
                            failedDirectoryCount &+= 1
                            canFastSign = false
                        }
                        break
                    }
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
                    guard dfd >= 0 && Darwin.fstatat(dfd, name, &st, 0) == 0 else {
                        let err = errno
                        if err != ENOENT && err != ENOTDIR && err != ELOOP {
                            if name.hasSuffix(".jsonl") {
                                failedFileCount &+= 1
                            } else {
                                failedDirectoryCount &+= 1
                            }
                            canFastSign = false
                        }
                        continue
                    }
                    let mode = st.st_mode & S_IFMT
                    if mode == S_IFDIR {
                        stack.append(fullPath)
                    } else if mode == S_IFREG && st.st_size > 0 && name.hasSuffix(".jsonl") {
                        if Darwin.faccessat(dfd, name, R_OK, 0) != 0 {
                            failedFileCount &+= 1
                            canFastSign = false
                            continue
                        }
                        let key = (UInt64(UInt32(bitPattern: st.st_dev)) << 32) ^ UInt64(st.st_ino)
                        if seenFileDevIno.insert(key).inserted {
                            let mNs = Int64(st.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(st.st_mtimespec.tv_nsec)
                            files.append(DiscoveredExternalFile(path: fullPath, inode: UInt64(st.st_ino), mtimeNs: mNs, size: Int64(st.st_size)))
                            sig.add(pathHash: Self.fnv1a64(fullPath), inode: UInt64(st.st_ino), mtimeNs: mNs, size: Int64(st.st_size))
                        }
                    }
                }
                if aborted { break }
            }
        }

        if aborted || !alive() {
            return DiscoveredFilesOutcome(files: [], sig: SourceFSSig(), failedDirectoryCount: 0, failedFileCount: 0)
        }

        if canFastSign && failedDirectoryCount == 0 && failedFileCount == 0 {
            let topo = CachedDirTopology(missingRoots: missingRoots, nonFileDirs: nonFileDirs, fileDirs: fileDirs)
            stateLock.withLock { cachedTopologies[source] = topo }
        } else {
            stateLock.withLock { _ = cachedTopologies.removeValue(forKey: source) }
        }

        return DiscoveredFilesOutcome(files: files, sig: sig, failedDirectoryCount: failedDirectoryCount, failedFileCount: failedFileCount)
    }

    // MARK: - Parallel mmap Parsing + Mapped Lazy Binary Cache ("AGYX" v2)

    private func openMappedCacheFromDisk(
        cachePath: String,
        gapMinutes: Int,
        tzStamp: String,
        source: AgentSource,
        authGuard: ExternalAuthGuard
    ) -> (stamp: CacheDiskStamp, index: ExternalMappedCacheIndex)? {
        guard authGuard.isCurrent() else { return nil }
        onBeforeCacheColdOpen?(source, cachePath)
        guard authGuard.isCurrent() else { return nil }
        guard let fd = authGuard.runCritical({
            Darwin.open(cachePath, O_RDONLY | O_CLOEXEC)
        }) else {
            return nil
        }
        onActualSyscall?(source, "cache_cold_open", cachePath)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var fdSt = Darwin.stat()
        guard Darwin.fstat(fd, &fdSt) == 0, (fdSt.st_mode & S_IFMT) == S_IFREG, fdSt.st_size > 0 else {
            return nil
        }
        let len = Int(fdSt.st_size)
        let mtimeNs = Int64(fdSt.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(fdSt.st_mtimespec.tv_nsec)
        let stamp = CacheDiskStamp(cachePath: cachePath, mtimeNs: mtimeNs, size: Int64(fdSt.st_size), gapMinutes: gapMinutes, tzStamp: tzStamp)
        guard authGuard.isCurrent() else { return nil }

        let data: Data
        let mapped = Darwin.mmap(nil, len, PROT_READ, MAP_PRIVATE, fd, 0)
        if mapped != MAP_FAILED, let ptr = mapped {
            guard authGuard.isCurrent() else {
                _ = Darwin.munmap(ptr, len)
                return nil
            }
            data = Data(bytesNoCopy: ptr, count: len, deallocator: .custom { p, l in
                _ = Darwin.munmap(p, l)
            })
        } else {
            guard case .data(let d) = Self.readAllFromFD(fd, expectedSize: len, isCurrent: authGuard.isCurrent), !d.isEmpty else {
                return nil
            }
            data = d
        }
        guard authGuard.isCurrent(),
              let index = ExternalParsersLogic.openMappedCache(data, expectedTZStamp: tzStamp, expectedGapMinutes: gapMinutes) else {
            return nil
        }
        return (stamp, index)
    }

    private func loadMappedCacheUnlocked(
        cachePath: String,
        gapMinutes: Int,
        tzStamp: String,
        source: AgentSource,
        authGuard: ExternalAuthGuard
    ) -> ExternalMappedCacheIndex? {
        guard authGuard.isCurrent() else { return nil }
        var st = Darwin.stat()
        guard stat(cachePath, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0 else {
            stateLock.withLock {
                memCacheStamp = nil
                memMappedCache = nil
            }
            return nil
        }
        let mtimeNs = Int64(st.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(st.st_mtimespec.tv_nsec)
        let stamp = CacheDiskStamp(cachePath: cachePath, mtimeNs: mtimeNs, size: Int64(st.st_size), gapMinutes: gapMinutes, tzStamp: tzStamp)
        if let hit = stateLock.withLock({ memCacheStamp == stamp ? memMappedCache : nil }) {
            return hit
        }
        guard let loaded = openMappedCacheFromDisk(
            cachePath: cachePath,
            gapMinutes: gapMinutes,
            tzStamp: tzStamp,
            source: source,
            authGuard: authGuard
        ) else {
            if authGuard.isCurrent() {
                stateLock.withLock {
                    if memCacheStamp == stamp {
                        memCacheStamp = nil
                        memMappedCache = nil
                    }
                }
            }
            return nil
        }
        stateLock.withLock {
            memCacheStamp = loaded.stamp
            memMappedCache = loaded.index
        }
        return loaded.index
    }

    private func loadMappedCacheLocked(
        cachePath: String,
        gapMinutes: Int,
        tzStamp: String,
        source: AgentSource,
        authGuard: ExternalAuthGuard
    ) -> ExternalMappedCacheIndex? {
        guard authGuard.isCurrent() else { return nil }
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

        if let loaded = openMappedCacheFromDisk(
            cachePath: cachePath,
            gapMinutes: gapMinutes,
            tzStamp: tzStamp,
            source: source,
            authGuard: authGuard
        ) {
            memCacheStamp = loaded.stamp
            memMappedCache = loaded.index
            return loaded.index
        }
        if authGuard.isCurrent() {
            memCacheStamp = nil
            memMappedCache = nil
        }
        return nil
    }

    private func ensureSyncedMappedCache(
        source: AgentSource,
        files: [DiscoveredExternalFile],
        gapMinutes: Int,
        tzStamp: String,
        timeZone: TimeZone,
        authGuard: ExternalAuthGuard
    ) -> (index: ExternalMappedCacheIndex?, fallbackEntries: [ExternalParsedFileEntry], failedFileCount: Int) {
        let alive = authGuard.isCurrent
        guard alive() else { return (nil, [], 0) }
        let cachePath = cacheFilePath()
        let currentIndex = loadMappedCacheUnlocked(
            cachePath: cachePath,
            gapMinutes: gapMinutes,
            tzStamp: tzStamp,
            source: source,
            authGuard: authGuard
        )
        guard alive() else { return (nil, [], 0) }

        var hitIndices: [Int] = []
        hitIndices.reserveCapacity(files.count)
        var misses: [DiscoveredExternalFile] = []
        var activeKeys = Set<ExternalCacheKey>()
        activeKeys.reserveCapacity(files.count)
        var unreadableHitCount = 0

        for f in files {
            guard alive() else { return (nil, [], 0) }
            let key = ExternalCacheKey(source: source, path: f.path)
            activeKeys.insert(key)
            if let idx = currentIndex?.byKey[key],
               let hdr = currentIndex?.headers[idx],
               hdr.source == source,
               (hdr.inode == f.inode || hdr.inode == 0),
               hdr.mtimeNs == f.mtimeNs,
               hdr.size == f.size {
                if Darwin.access(f.path, R_OK) == 0 {
                    hitIndices.append(idx)
                } else {
                    let err = errno
                    if err != ENOENT {
                        unreadableHitCount &+= 1
                        misses.append(f)
                    }
                }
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

        if misses.isEmpty && !hasPruned && unreadableHitCount == 0, let idx = currentIndex {
            return alive() ? (idx, [], 0) : (nil, [], 0)
        }

        // Rebuild compact AGYX v3 in bounded 16-file batches so peak MALLOC_SMALL occupancy stays < 512 KB even on 500+ cold files.
        struct RebuildPlanItem {
            let source: AgentSource
            let path: String
            let baseSlot: Int
            let missFile: DiscoveredExternalFile?
        }

        var failedParseCount = 0
        var abortedRebuild = false
        let builtIndex: ExternalMappedCacheIndex? = stateLock.withLock {
            autoreleasepool {
                guard alive() else { abortedRebuild = true; return nil }
                let freshBase = loadMappedCacheLocked(
                    cachePath: cachePath,
                    gapMinutes: gapMinutes,
                    tzStamp: tzStamp,
                    source: source,
                    authGuard: authGuard
                )
                guard alive() else { abortedRebuild = true; return nil }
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
                    guard alive() else { abortedRebuild = true; return nil }
                    let key = ExternalCacheKey(source: source, path: f.path)
                    if let slot = freshBase?.byKey[key],
                       let hdr = freshBase?.headers[slot],
                       hdr.source == source,
                       (hdr.inode == f.inode || hdr.inode == 0),
                       hdr.mtimeNs == f.mtimeNs,
                       hdr.size == f.size,
                       Darwin.access(f.path, R_OK) == 0 {
                        plan.append(RebuildPlanItem(source: source, path: f.path, baseSlot: slot, missFile: nil))
                    } else {
                        remainingMissCount &+= 1
                        plan.append(RebuildPlanItem(source: source, path: f.path, baseSlot: -1, missFile: f))
                    }
                }

                if remainingMissCount == 0, let base = freshBase, plan.count == base.headers.count {
                    return alive() ? base : nil
                }

                plan.sort { a, b in
                    if a.source.rawValue != b.source.rawValue { return a.source.rawValue < b.source.rawValue }
                    return a.path < b.path
                }

                var builder = ExternalCacheBuilder(estimatedBytes: max(65_536, plan.count &* 640))
                let batchSize = 16
                var chunkStart = 0
                while chunkStart < plan.count {
                    guard alive() else { abortedRebuild = true; return nil }
                    let chunkEnd = min(plan.count, chunkStart &+ batchSize)
                    autoreleasepool {
                        var chunkMissOffsets: [Int] = []
                        for pos in chunkStart..<chunkEnd where plan[pos].missFile != nil {
                            chunkMissOffsets.append(pos)
                        }

                        var parsedBatch = Array<ParsedFileOutcome>(repeating: .vanished, count: chunkMissOffsets.count)
                        if chunkMissOffsets.count == 1 {
                            if alive(), let mf = plan[chunkMissOffsets[0]].missFile {
                                parsedBatch[0] = self.parseSingleFile(mf, source: source, gapMinutes: gapMinutes, timeZone: timeZone, authGuard: authGuard)
                            }
                        } else if chunkMissOffsets.count > 1 {
                            let workerCount = min(4, max(2, ProcessInfo.processInfo.activeProcessorCount), chunkMissOffsets.count)
                            var nextIdx = 0
                            var idxLock = os_unfair_lock_s()
                            parsedBatch.withUnsafeMutableBufferPointer { outBuf in
                                DispatchQueue.concurrentPerform(iterations: workerCount) { _ in
                                    while true {
                                        if !alive() { break }
                                        os_unfair_lock_lock(&idxLock)
                                        let mIdx = nextIdx
                                        nextIdx &+= 1
                                        os_unfair_lock_unlock(&idxLock)
                                        if mIdx >= chunkMissOffsets.count { break }
                                        if !alive() { break }
                                        if let mf = plan[chunkMissOffsets[mIdx]].missFile {
                                            autoreleasepool {
                                                outBuf[mIdx] = self.parseSingleFile(mf, source: source, gapMinutes: gapMinutes, timeZone: timeZone, authGuard: authGuard)
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        guard alive() else { return }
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
                                switch parsedBatch[missCursor] {
                                case .parsed(let parsed):
                                    builder.appendEntry(parsed)
                                case .readFailed:
                                    failedParseCount &+= 1
                                case .vanished:
                                    break
                                }
                                missCursor &+= 1
                            }
                        }
                    }
                    chunkStart = chunkEnd
                }

                guard alive() else { abortedRebuild = true; return nil }
                if failedParseCount > 0 {
                    // Never persist a partial cache over good disk cache or treat failed files as clean fast-sign topology.
                    cachedTopologies.removeValue(forKey: source)
                    let encoded = builder.finalize(tzStamp: tzStamp, gapMinutes: gapMinutes)
                    let inMem = ExternalParsersLogic.openMappedCache(encoded, expectedTZStamp: tzStamp, expectedGapMinutes: gapMinutes)
                    return inMem
                }

                guard alive() else { abortedRebuild = true; return nil }
                onCacheCommitAttempt?(source, cachePath)
                guard alive() else { abortedRebuild = true; return nil }
                if Self.writeCacheChunksAtomically(
                    builder: builder,
                    toPath: cachePath,
                    tzStamp: tzStamp,
                    gapMinutes: gapMinutes,
                    source: source,
                    authGuard: authGuard,
                    onBeforeTmpOpen: onBeforeCacheTmpOpen,
                    onBeforeRename: onBeforeCacheRename,
                    onActualSyscall: onActualSyscall
                ) {
                    return alive()
                        ? loadMappedCacheLocked(cachePath: cachePath, gapMinutes: gapMinutes, tzStamp: tzStamp, source: source, authGuard: authGuard)
                        : nil
                }
                guard alive() else { abortedRebuild = true; return nil }
                let encoded = builder.finalize(tzStamp: tzStamp, gapMinutes: gapMinutes)
                let inMem = ExternalParsersLogic.openMappedCache(encoded, expectedTZStamp: tzStamp, expectedGapMinutes: gapMinutes)
                memCacheStamp = nil
                memMappedCache = inMem
                return inMem
            }
        }
        if abortedRebuild || !alive() {
            return (nil, [], 0)
        }
        malloc_zone_pressure_relief(nil, 0)
        return (builtIndex, [], failedParseCount)
    }

    private static func writeCacheChunksAtomically(
        builder: ExternalCacheBuilder,
        toPath path: String,
        tzStamp: String,
        gapMinutes: Int,
        source: AgentSource,
        authGuard: ExternalAuthGuard,
        onBeforeTmpOpen: (@Sendable (AgentSource, String, String) -> Void)? = nil,
        onBeforeRename: (@Sendable (AgentSource, String, String) -> Void)? = nil,
        onActualSyscall: (@Sendable (AgentSource, String, String) -> Void)? = nil
    ) -> Bool {
        let alive = authGuard.isCurrent
        guard alive() else { return false }
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        guard alive() else { return false }
        let tmpPath = "\(path).tmp-\(ProcessInfo.processInfo.processIdentifier)-\(UInt32.random(in: 0...UInt32.max))"
        onBeforeTmpOpen?(source, tmpPath, path)
        guard alive() else { return false }
        guard let fd = authGuard.runCritical({
            Darwin.open(tmpPath, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        }) else {
            return false
        }
        onActualSyscall?(source, "cache_tmp_open", tmpPath)
        guard fd >= 0 else { return false }

        let wroteOK = builder.emitChunks(tzStamp: tzStamp, gapMinutes: gapMinutes) { buf in
            guard alive() else { return false }
            guard buf.count > 0, let base = buf.baseAddress else { return true }
            var written = 0
            while written < buf.count {
                let n = Darwin.write(fd, base.advanced(by: written), buf.count &- written)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                written &+= n
            }
            return true
        }
        _ = Darwin.close(fd)
        guard wroteOK, alive() else {
            _ = Darwin.unlink(tmpPath)
            return false
        }
        onBeforeRename?(source, tmpPath, path)
        guard let renameRC = authGuard.runCritical({
            Darwin.rename(tmpPath, path)
        }) else {
            _ = Darwin.unlink(tmpPath)
            return false
        }
        onActualSyscall?(source, "rename", path)
        guard renameRC == 0 else {
            _ = Darwin.unlink(tmpPath)
            return false
        }
        return true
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
        endEpoch: Int? = nil,
        authGuard: ExternalAuthGuard
    ) -> (index: ExternalMappedCacheIndex?, targetSlots: [Int], timeSlots: [Int], fallbackEntries: [ExternalParsedFileEntry], failedFileCount: Int) {
        let alive = authGuard.isCurrent
        guard alive() else { return (nil, [], [], [], 0) }
        let synced = ensureSyncedMappedCache(source: source, files: files, gapMinutes: gapMinutes, tzStamp: tzStamp, timeZone: timeZone, authGuard: authGuard)
        guard alive() else { return (nil, [], [], [], 0) }
        guard let idx = synced.index else { return (nil, [], [], synced.fallbackEntries, synced.failedFileCount) }

        let hasWindow = (startEpoch != nil || endEpoch != nil)
        var matchedIndices: [Int] = []
        var matchedSids = Set<String>()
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
            }
        }

        let targetIndices: [Int]
        if source == .codex {
            targetIndices = ExternalParsersLogic.resolveCodexTargetSlots(
                headers: idx.headers,
                allSourceIndices: allSourceIndices,
                matchedIndices: matchedIndices,
                hasWindowFilter: hasWindow
            )
        } else if hasWindow {
            if matchedIndices.isEmpty { return (idx, [], [], [], synced.failedFileCount) }
            targetIndices = allSourceIndices.filter { matchedSids.contains(idx.headers[$0].sessionId) }
        } else {
            targetIndices = allSourceIndices
        }

        let timeIndices = hasWindow ? matchedIndices : allSourceIndices
        return (idx, targetIndices, timeIndices, [], synced.failedFileCount)
    }

    private func resolveTimeTriplesDetailed(
        source: AgentSource,
        files: [DiscoveredExternalFile],
        gapMinutes: Int,
        tzStamp: String,
        timeZone: TimeZone,
        startEpoch: Int? = nil,
        endEpoch: Int? = nil,
        authGuard: ExternalAuthGuard
    ) -> (triples: [NativeTimeIntervalTriple], failedFileCount: Int) {
        let alive = authGuard.isCurrent
        guard alive() else { return ([], 0) }
        let synced = ensureSyncedMappedCache(source: source, files: files, gapMinutes: gapMinutes, tzStamp: tzStamp, timeZone: timeZone, authGuard: authGuard)
        guard alive() else { return ([], 0) }
        guard let idx = synced.index else { return (synced.fallbackEntries.flatMap(\.time), synced.failedFileCount) }

        var out: [NativeTimeIntervalTriple] = []
        var decodeFailed = 0
        for f in files {
            guard alive() else { return ([], 0) }
            let key = ExternalCacheKey(source: source, path: f.path)
            guard let slot = idx.byKey[key] else { continue }
            let hdr = idx.headers[slot]
            guard Self.headerOverlapsWindow(hdr, startEpoch: startEpoch, endEpoch: endEpoch) else { continue }
            if let ivs = idx.decodeTimeOnly(at: slot) {
                if !ivs.isEmpty { out.append(contentsOf: ivs) }
            } else {
                decodeFailed &+= 1
            }
        }
        return (out, synced.failedFileCount &+ decodeFailed)
    }

    private func resolveHeaderEntries(
        source: AgentSource,
        files: [DiscoveredExternalFile],
        gapMinutes: Int,
        tzStamp: String,
        timeZone: TimeZone,
        countResponses: Bool = false,
        authGuard: ExternalAuthGuard
    ) -> [ExternalParsedFileEntry] {
        let alive = authGuard.isCurrent
        guard alive() else { return [] }
        let synced = ensureSyncedMappedCache(source: source, files: files, gapMinutes: gapMinutes, tzStamp: tzStamp, timeZone: timeZone, authGuard: authGuard)
        guard alive() else { return [] }
        guard let idx = synced.index else { return synced.fallbackEntries }

        var counts: [String: Int] = [:]
        if countResponses {
            guard alive() else { return [] }
            let slots = files.compactMap { idx.byKey[ExternalCacheKey(source: source, path: $0.path)] }
            ExternalParsersLogic.streamCodexLedgerFromMapped(index: idx, slots: slots, timeZone: timeZone) {
                counts[$0.sessionId, default: 0] += 1
            }
        }
        var out: [ExternalParsedFileEntry] = []
        out.reserveCapacity(files.count)
        for f in files {
            guard alive() else { return [] }
            let key = ExternalCacheKey(source: source, path: f.path)
            if let slot = idx.byKey[key] {
                var header = idx.decodeHeaderOnly(at: slot)
                if countResponses { header.stepCount = counts.removeValue(forKey: header.sessionId) ?? 0 }
                out.append(header)
            }
        }
        return out
    }

    private enum FDReadOutcome {
        case data(Data)
        case aborted
        case failed
    }

    private static func readAllFromFD(
        _ fd: Int32,
        expectedSize: Int,
        maxBytes: Int? = nil,
        isCurrent: () -> Bool
    ) -> FDReadOutcome {
        let cap = maxBytes.map { min(expectedSize, $0) } ?? expectedSize
        guard cap > 0 else { return .data(Data()) }
        var out = Data()
        out.reserveCapacity(cap)
        let chunkSize = 65_536
        var buf = [UInt8](repeating: 0, count: min(chunkSize, cap))
        var total = 0
        while total < cap {
            guard isCurrent() else { return .aborted }
            let want = min(buf.count, cap &- total)
            let n: Int = buf.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base, want)
            }
            if n < 0 {
                if errno == EINTR { continue }
                return .failed
            }
            if n == 0 { break }
            out.append(contentsOf: buf[0..<n])
            total &+= n
        }
        guard isCurrent() else { return .aborted }
        return .data(out)
    }

    private func parseSingleFile(
        _ file: DiscoveredExternalFile,
        source: AgentSource,
        gapMinutes: Int,
        timeZone: TimeZone,
        authGuard: ExternalAuthGuard
    ) -> ParsedFileOutcome {
        guard authGuard.isCurrent() else { return .vanished }
        onExternalIOAttempt?(source, "file", file.path)
        guard authGuard.isCurrent() else { return .vanished }
        guard let fd = authGuard.runCritical({
            Darwin.open(file.path, O_RDONLY | O_CLOEXEC)
        }) else {
            return .vanished
        }
        onActualSyscall?(source, "open", file.path)
        if fd < 0 {
            return errno == ENOENT ? .vanished : .readFailed
        }
        defer { Darwin.close(fd) }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0 else { return .readFailed }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return .vanished }
        let len = Int(st.st_size)
        guard len > 0 else { return .vanished }
        let inode = UInt64(st.st_ino)
        let mtimeNs = Int64(st.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(st.st_mtimespec.tv_nsec)
        guard authGuard.isCurrent() else { return .vanished }

        let mapped = Darwin.mmap(nil, len, PROT_READ, MAP_PRIVATE, fd, 0)
        if mapped != MAP_FAILED, let ptr = mapped {
            _ = Darwin.posix_madvise(ptr, len, POSIX_MADV_SEQUENTIAL)
            defer { _ = Darwin.munmap(ptr, len) }
            guard authGuard.isCurrent() else { return .vanished }
            let buf = UnsafeBufferPointer(start: ptr.assumingMemoryBound(to: UInt8.self), count: len)
            switch source {
            case .codex:
                return .parsed(ExternalParsersLogic.parseCodexBytes(
                    buf, path: file.path, inode: inode, mtimeNs: mtimeNs, size: Int64(len),
                    gapMinutes: gapMinutes, homeDir: homeDir
                ))
            case .claudeCode:
                return .parsed(ExternalParsersLogic.parseClaudeBytes(
                    buf, path: file.path, inode: inode, mtimeNs: mtimeNs, size: Int64(len),
                    gapMinutes: gapMinutes, timeZone: timeZone, homeDir: homeDir
                ))
            case .antigravity:
                return .vanished
            }
        }

        // Fallback if mmap fails on a non-standard filesystem: read directly from already-opened `fd` (NEVER re-open by path!).
        let readRes = Self.readAllFromFD(fd, expectedSize: len, isCurrent: authGuard.isCurrent)
        let data: Data
        switch readRes {
        case .data(let d):
            data = d
        case .aborted:
            return .vanished
        case .failed:
            return .readFailed
        }
        guard authGuard.isCurrent() else { return .vanished }
        switch source {
        case .codex:
            return .parsed(ExternalParsersLogic.parseCodexData(
                data, path: file.path, inode: inode, mtimeNs: mtimeNs, size: Int64(data.count),
                gapMinutes: gapMinutes, homeDir: homeDir
            ))
        case .claudeCode:
            return .parsed(ExternalParsersLogic.parseClaudeData(
                data, path: file.path, inode: inode, mtimeNs: mtimeNs, size: Int64(data.count),
                gapMinutes: gapMinutes, timeZone: timeZone, homeDir: homeDir
            ))
        case .antigravity:
            return .vanished
        }
    }

    private func readFileMappedOrRead(
        at path: String,
        source: AgentSource,
        authGuard: ExternalAuthGuard
    ) -> Data? {
        guard authGuard.isCurrent() else { return nil }
        guard let fd = authGuard.runCritical({
            Darwin.open(path, O_RDONLY | O_CLOEXEC)
        }) else { return nil }
        onActualSyscall?(source, "open", path)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0 else { return nil }
        let len = Int(st.st_size)
        guard authGuard.isCurrent() else { return nil }
        let mapped = Darwin.mmap(nil, len, PROT_READ, MAP_PRIVATE, fd, 0)
        if mapped != MAP_FAILED, let ptr = mapped {
            _ = Darwin.posix_madvise(ptr, len, POSIX_MADV_SEQUENTIAL)
            guard authGuard.isCurrent() else {
                _ = Darwin.munmap(ptr, len)
                return nil
            }
            return Data(bytesNoCopy: ptr, count: len, deallocator: .custom { p, l in
                _ = Darwin.munmap(p, l)
            })
        }
        guard case .data(let data) = Self.readAllFromFD(fd, expectedSize: len, isCurrent: authGuard.isCurrent), !data.isEmpty else {
            return nil
        }
        return data
    }

    private func readFileCapped(
        at path: String,
        maxBytes: Int,
        source: AgentSource? = nil,
        authGuard: ExternalAuthGuard = .alwaysAuthorized
    ) -> Data? {
        guard authGuard.isCurrent() else { return nil }
        guard let fd = authGuard.runCritical({
            Darwin.open(path, O_RDONLY | O_CLOEXEC)
        }) else { return nil }
        if let source { onActualSyscall?(source, "open", path) }
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0 else { return nil }
        guard case .data(let data) = Self.readAllFromFD(fd, expectedSize: Int(st.st_size), maxBytes: maxBytes, isCurrent: authGuard.isCurrent), !data.isEmpty else {
            return nil
        }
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
