import Darwin
import Foundation
import SQLite3

private func scannerPosixStat(_ path: String, _ out: inout Darwin.stat) -> Int32 { stat(path, &out) }

// MARK: - Self-Contained Read-Only SQLite Helper (Zero AppKit / ProcessRunner Coupling)

private enum ScannerSQLite {
    static func withReadOnly<T>(at path: String, _ body: (OpaquePointer) -> T?) -> T? {
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        for (idx, uri) in AGYLocator.sqliteReadOnlyURIs(forPath: path).enumerated() {
            var db: OpaquePointer?
            if sqlite3_open_v2(uri, &db, flags, nil) == SQLITE_OK, let opened = db {
                if idx == 0 { sqlite3_busy_timeout(opened, 200) }
                _ = sqlite3_exec(opened, "PRAGMA cache_size = -256; PRAGMA temp_store = MEMORY; PRAGMA mmap_size = 0;", nil, nil, nil)
                let res = body(opened)
                sqlite3_close_v2(opened)
                if let valid = res { return valid }
            } else if let opened = db {
                sqlite3_close_v2(opened)
            }
        }
        return nil
    }

    static func tableColumns(in db: OpaquePointer, table: String) -> Set<String>? {
        var cols = Set<String>()
        let rc = stepEach(db, sql: "PRAGMA table_info(\(table))") { s in
            if let ptr = sqlite3_column_text(s, 1) { cols.insert(String(cString: ptr)) }
        }
        return rc == SQLITE_DONE ? cols : nil
    }

    @discardableResult
    static func stepEach(_ db: OpaquePointer, sql: String, onRow: (OpaquePointer) -> Void) -> Int32 {
        var stmt: OpaquePointer?
        let prep = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prep == SQLITE_OK, let s = stmt else {
            sqlite3_finalize(stmt)
            return prep
        }
        defer { sqlite3_finalize(s) }
        while true {
            let rc = sqlite3_step(s)
            if rc == SQLITE_ROW { onRow(s) } else { return rc }
        }
    }

    static func text(_ stmt: OpaquePointer, _ col: Int32) -> String {
        sqlite3_column_text(stmt, col).map { String(cString: $0) } ?? ""
    }

    static func bytes(_ stmt: OpaquePointer, _ col: Int32) -> Data? {
        let count = Int(sqlite3_column_bytes(stmt, col))
        guard count > 0 else { return nil }
        switch sqlite3_column_type(stmt, col) {
        case SQLITE_BLOB: return sqlite3_column_blob(stmt, col).map { Data(bytes: $0, count: count) }
        case SQLITE_TEXT: return sqlite3_column_text(stmt, col).map { Data(bytes: $0, count: count) }
        default: return nil
        }
    }
}

// MARK: - Zero-Python Native Usage Scanner Shell (mmap + POSIX dir/stat + Read-Only SQLite + v3 Cache)

final class NativeUsageScanner: @unchecked Sendable {
    static let shared = NativeUsageScanner()
    static let scanCacheFileName = "scan-cache-v3.bin"
    static let workspaceCacheFileName = "workspace-cache-v3.bin"
    static let pricingCacheFileName = "litellm_pricing.json"
    static let pricingBackoffFileName = "litellm_pricing.json.backoff"

    private static let sqliteHeader: [UInt8] = Array("SQLite format 3\0".utf8)
    private static let transcriptTail = "/.system_generated/logs/transcript.jsonl"
    private static let transcriptTailBytes: [UInt8] = Array("/.system_generated/logs/transcript.jsonl\0".utf8)
    private static let wsCacheMagic: [UInt8] = Array("AGYW".utf8)
    private static let maxLiteLLMBytes = 16 * 1024 * 1024
    private static let maxResponseCacheEntries = 16

    let homeDir: String

    // MARK: - Internal Memoization & State (Protected by Locks)

    private struct SurfaceRoot {
        let name: String
        let brainDir: String
        let conversationsDir: String?
    }

    private struct FileStatInfo {
        let inode: UInt64
        let mtimeNs: Int64
        let mtimeSec: Double
        let birthSec: Double?
        let size: Int64
        let mode: mode_t

        var isRegularFile: Bool { (mode & S_IFMT) == S_IFREG }
        var isDirectory: Bool { (mode & S_IFMT) == S_IFDIR }
    }

    private struct DBStampKey: Hashable {
        let realPath: String
        let mtimeNs: Int64
        let size: Int64
        let walMtimeNs: Int64
        let walSize: Int64
    }

    private struct JSONStampKey: Hashable {
        let realPath: String
        let mtimeNs: Int64
        let size: Int64
    }

    private struct WorkspaceCacheSig: Hashable {
        let homeDir: String
        let dbs: [DBStampKey]
        let jsons: [JSONStampKey]

        static let empty = WorkspaceCacheSig(homeDir: "", dbs: [], jsons: [])
    }

    private struct ScanCacheMemKey: Hashable {
        let cachePath: String
        let mtimeNs: Int64
        let size: Int64
        let gapMinutes: Int
        let tzStamp: String
    }

    private struct PricingMemKey: Hashable {
        let pricingPath: String
        let mtimeNs: Int64
        let size: Int64
        let effectiveOffline: Bool
    }

    private struct PricingFileKey: Hashable {
        let pricingPath: String
        let mtimeNs: Int64
        let size: Int64
    }

    private struct PricingStampKey: Hashable {
        let source: NativePricingSource
        let pricingPath: String
        let mtimeNs: Int64
        let size: Int64
        let entryCount: Int

        static let fallback = PricingStampKey(source: .fallback, pricingPath: "", mtimeNs: 0, size: 0, entryCount: 0)
    }

    private struct FSSig: Hashable {
        var sumLo: UInt64 = 0
        var sumHi: UInt64 = 0
        var xorLo: UInt64 = 0
        var xorHi: UInt64 = 0
        var fileCount: Int = 0
        var skippedEncryptedPB: Int = 0

        @inline(__always)
        private static func mix64(_ x: UInt64) -> UInt64 {
            var z = x &+ 0x9E37_79B9_7F4A_7C15
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        @inline(__always)
        mutating func addFile(pathHash: UInt64, inode: UInt64, mtimeNs: Int64, size: Int64, dbSig: NativeDBSignature) {
            let h1 = Self.mix64(pathHash ^ Self.mix64(inode) ^ Self.mix64(UInt64(bitPattern: mtimeNs)))
            let h2 = Self.mix64(
                UInt64(bitPattern: size)
                    ^ Self.mix64(UInt64(bitPattern: dbSig.dbMtimeNs))
                    ^ Self.mix64(UInt64(bitPattern: dbSig.dbSize))
                    ^ Self.mix64(UInt64(bitPattern: dbSig.walMtimeNs) &+ 0x517C_C1B7_2722_0A95)
                    ^ Self.mix64(UInt64(bitPattern: dbSig.walSize) &+ 0x9E37_79B9_7F4A_7C15)
            )
            let (sLo, carry) = sumLo.addingReportingOverflow(h1)
            sumLo = sLo
            sumHi = sumHi &+ h2 &+ (carry ? 1 : 0)
            xorLo ^= Self.mix64(h1 ^ h2)
            xorHi ^= h2
            fileCount &+= 1
        }
    }

    private struct ScanCacheSlot {
        let path: String
        let pathUTF8: [UInt8]
        let pathHash: UInt64
        let firstTsUTCEpoch: Int?
        let entry: NativeParsedFileEntry
    }

    private final class ScanCacheIndex {
        let files: [String: NativeParsedFileEntry]
        let slots: [ScanCacheSlot]
        let byInode: [UInt64: Int]
        let byInodeOverflow: [UInt64: [Int]]
        let byPathHash: [UInt64: Int]
        let byPathHashOverflow: [UInt64: [Int]]

        init(files: [String: NativeParsedFileEntry]) {
            self.files = files
            var slotArr: [ScanCacheSlot] = []
            slotArr.reserveCapacity(files.count)
            var inodeMap: [UInt64: Int] = [:]
            inodeMap.reserveCapacity(files.count)
            var inodeOv: [UInt64: [Int]] = [:]
            var pathHashMap: [UInt64: Int] = [:]
            pathHashMap.reserveCapacity(files.count)
            var pathHashOv: [UInt64: [Int]] = [:]

            for (path, entry) in files {
                let idx = slotArr.count
                let utf8 = Array(path.utf8)
                let pHash = utf8.withUnsafeBufferPointer { NativeUsageScanner.fnv1a64($0) }
                let firstEp = entry.firstTs.flatMap { NativeScannerLogic.parseISOTimestamp($0)?.epochSec }
                slotArr.append(ScanCacheSlot(path: path, pathUTF8: utf8, pathHash: pHash, firstTsUTCEpoch: firstEp, entry: entry))
                if let prev = pathHashMap[pHash] {
                    if pathHashOv[pHash] == nil { pathHashOv[pHash] = [prev, idx] }
                    else { pathHashOv[pHash]!.append(idx) }
                } else {
                    pathHashMap[pHash] = idx
                }
                if entry.inode != 0 {
                    if let prev = inodeMap[entry.inode] {
                        if inodeOv[entry.inode] == nil { inodeOv[entry.inode] = [prev, idx] }
                        else { inodeOv[entry.inode]!.append(idx) }
                    } else {
                        inodeMap[entry.inode] = idx
                    }
                }
            }
            self.slots = slotArr
            self.byInode = inodeMap
            self.byInodeOverflow = inodeOv
            self.byPathHash = pathHashMap
            self.byPathHashOverflow = pathHashOv
        }
    }

    private struct DiscoveredItem {
        let file: NativeDiscoveredFile
        let cacheHitSlotIdx: Int?
    }

    private struct DiscoveryResult {
        let items: [DiscoveredItem]
        let allCacheHits: Bool
        let staleKeys: [String]
        let skippedEncryptedPB: Int
        let fsSig: FSSig
    }

    private struct RangeResponseCacheKey: Hashable {
        let startDayKey: String
        let endExclusiveDayKey: String
        let projectFilter: String?
        let includeSessions: Bool
        let gapMinutes: Int
        let tzStamp: String
        let pricingStamp: PricingStampKey
        let dataDirsKey: [String]?
        let cachePath: String
        let wsSig: WorkspaceCacheSig
        let fsSig: FSSig
    }

    private struct YearResponseCacheKey: Hashable {
        let year: Int
        let projectFilter: String?
        let gapMinutes: Int
        let tzStamp: String
        let dataDirsKey: [String]?
        let cachePath: String
        let wsSig: WorkspaceCacheSig
        let fsSig: FSSig
    }

    private let stateLock = NSLock()
    private let pricingLock = NSLock()
    private let largeBlobFallbackLock = NSLock()

    private var memScanCacheKey: ScanCacheMemKey?
    private var memScanCacheIndex: ScanCacheIndex?

    private var memWorkspaceSig: WorkspaceCacheSig?
    private var memWorkspaceMap: [String: String] = [:]

    private var pricingState = PricingRefreshState()
    private var lastPricingCacheDir: String?
    private var memPricingKey: PricingMemKey?
    private var memPricingFileKey: PricingFileKey?
    private var memPricingCatalog: NativePricingCatalog?

    private struct BrainDirListing {
        let inode: UInt64
        let mtimeNs: Int64
        let size: Int64
        let namesBuf: [UInt8]
        let dirEntries: [(offset: Int, len: Int, dType: UInt8)]
    }

    private var rangeResponseCache: [RangeResponseCacheKey: NativeScanReport] = [:]
    private var rangeCLIBytesCache: [RangeResponseCacheKey: Data] = [:]
    private var rangeResponseOrder: [RangeResponseCacheKey] = []
    private var yearResponseCache: [YearResponseCacheKey: [String: DayTimeUsage]] = [:]
    private var yearResponseOrder: [YearResponseCacheKey] = []
    private var memConvSnapshots: [String: (sigLo: UInt64, sigHi: UInt64, count: Int, snap: ConversationsDirSnapshot)] = [:]
    private var memBrainListings: [String: BrainDirListing] = [:]

    init(homeDir: String = NSHomeDirectory()) {
        self.homeDir = Self.stripTrailingSlash(homeDir)
    }

    /// Releases transient in-memory scan/pricing/workspace caches when the app sits idle in the background.
    /// Disk caches (`scan-cache-v3.bin`, `workspace-cache-v3.bin`, `litellm_pricing.json`) remain intact for ~1.5ms reload.
    func trimIdleMemory() {
        stateLock.withLock {
            memScanCacheKey = nil
            memScanCacheIndex = nil
            memWorkspaceSig = nil
            memWorkspaceMap.removeAll(keepingCapacity: false)
            rangeResponseCache.removeAll(keepingCapacity: false)
            rangeCLIBytesCache.removeAll(keepingCapacity: false)
            rangeResponseOrder.removeAll(keepingCapacity: false)
            yearResponseCache.removeAll(keepingCapacity: false)
            yearResponseOrder.removeAll(keepingCapacity: false)
            memConvSnapshots.removeAll(keepingCapacity: false)
            memBrainListings.removeAll(keepingCapacity: false)
        }
        pricingLock.withLock {
            memPricingKey = nil
            memPricingFileKey = nil
            memPricingCatalog = nil
        }
        _ = sqlite3_release_memory(Int32.max)
        malloc_zone_pressure_relief(nil, 0)
    }

    // MARK: - Public Scan Entry Points

    func scanRange(
        _ rangeSpec: String,
        dataDirs: [String]? = nil,
        cacheDir: String? = nil,
        projectFilter: String? = nil,
        includeSessions: Bool = false,
        useCache: Bool = true,
        offline: Bool = false,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        now: Date = Date(),
        timeZone: TimeZone? = nil
    ) -> NativeScanReport? {
        scanRangeCore(
            rangeSpec,
            dataDirs: dataDirs,
            cacheDir: cacheDir,
            projectFilter: projectFilter,
            includeSessions: includeSessions,
            useCache: useCache,
            offline: offline,
            gapMinutes: gapMinutes,
            now: now,
            timeZone: timeZone
        )?.report
    }

    private func scanRangeCore(
        _ rangeSpec: String,
        dataDirs: [String]? = nil,
        cacheDir: String? = nil,
        projectFilter: String? = nil,
        includeSessions: Bool = false,
        useCache: Bool = true,
        offline: Bool = false,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        now: Date = Date(),
        timeZone: TimeZone? = nil
    ) -> (report: NativeScanReport, respKey: RangeResponseCacheKey, eligibleForRespCache: Bool)? {
        guard gapMinutes >= 1 else { return nil }
        let tz = resolveTimeZone(timeZone)
        guard let range = NativeScannerLogic.resolveRangeSpec(rangeSpec, now: now, timeZone: tz) else { return nil }

        let resolvedCacheDir = resolveCacheDir(cacheDir)
        let scanCachePath = Self.joinPath(resolvedCacheDir, Self.scanCacheFileName)
        let tzStamp = NativeScannerLogic.timeZoneStamp(for: tz)
        let (pricing, pricingStamp) = loadPricing(cacheDir: resolvedCacheDir, offline: offline, now: now)
        let surfaces = resolveSurfaceRoots(dataDirs: dataDirs)
        let (wsMap, wsSig) = loadWorkspaceMapWithSig(dataDirs: dataDirs, cacheDir: useCache ? resolvedCacheDir : nil)

        let normProject = CoreKit.nonEmpty(projectFilter)
        let projLower = normProject?.lowercased() ?? ""

        let cacheIndex: ScanCacheIndex? = useCache
            ? loadScanCacheIndex(cachePath: scanCachePath, gapMinutes: gapMinutes, tzStamp: tzStamp)
            : nil

        let discovery = discoverFiles(
            surfaces: surfaces,
            startEpoch: range.startEpoch,
            endEpoch: range.endEpoch,
            endUTCEpoch: range.endUTCEpoch,
            workspaceMap: wsMap,
            projectFilterLower: projLower,
            useCache: useCache,
            cacheIndex: cacheIndex,
            hasCustomDataDirs: dataDirs != nil
        )

        let staleKeys = discovery.staleKeys
        let allCacheHits = discovery.allCacheHits

        let respKey = RangeResponseCacheKey(
            startDayKey: range.startDayKey,
            endExclusiveDayKey: range.endExclusiveDayKey,
            projectFilter: normProject,
            includeSessions: includeSessions,
            gapMinutes: gapMinutes,
            tzStamp: tzStamp,
            pricingStamp: pricingStamp,
            dataDirsKey: dataDirs,
            cachePath: scanCachePath,
            wsSig: wsSig,
            fsSig: discovery.fsSig
        )

        if useCache && allCacheHits && staleKeys.isEmpty {
            if let hit = stateLock.withLock({ rangeResponseCache[respKey] }) {
                return (hit, respKey, true)
            }
        }

        var cacheFiles = cacheIndex?.files ?? [:]
        let resolved = resolveEntries(
            discovery.items,
            cacheIndex: cacheIndex,
            useCache: useCache,
            cacheFiles: &cacheFiles,
            staleKeys: staleKeys,
            scanCachePath: scanCachePath,
            gapMinutes: gapMinutes,
            tzStamp: tzStamp,
            timeZone: tz
        )

        let report = NativeScannerLogic.aggregate(
            entries: resolved.entries,
            startDayKey: range.startDayKey,
            endExclusiveDayKey: range.endExclusiveDayKey,
            pricing: pricing,
            homeDir: homeDir,
            includeSessions: includeSessions,
            gapMinutes: gapMinutes,
            skippedEncryptedPB: discovery.skippedEncryptedPB,
            cacheHits: resolved.cacheHits,
            cacheMisses: resolved.cacheMisses,
            cachePruned: resolved.cachePruned,
            filesFailed: resolved.filesFailed,
            cacheActive: useCache,
            timeZone: tz
        )

        let eligible = useCache && allCacheHits && resolved.cachePruned == 0
        if eligible {
            storeRangeResponse(report, for: respKey)
        }
        return (report, respKey, eligible)
    }

    func scanYearTimeIntervals(
        year: Int,
        dataDirs: [String]? = nil,
        cacheDir: String? = nil,
        projectFilter: String? = nil,
        useCache: Bool = true,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        timeZone: TimeZone? = nil
    ) -> (year: Int, gapMinutes: Int, days: [String: DayTimeUsage])? {
        guard gapMinutes >= 1, (1970...9998).contains(year) else { return nil }
        let tz = resolveTimeZone(timeZone)
        let spec = String(format: "%04d-01-01:%04d-12-31", year, year)
        guard let range = NativeScannerLogic.resolveRangeSpec(spec, now: Date(), timeZone: tz) else { return nil }

        let resolvedCacheDir = resolveCacheDir(cacheDir)
        let scanCachePath = Self.joinPath(resolvedCacheDir, Self.scanCacheFileName)
        let tzStamp = NativeScannerLogic.timeZoneStamp(for: tz)
        let surfaces = resolveSurfaceRoots(dataDirs: dataDirs)

        let normProject = CoreKit.nonEmpty(projectFilter)
        let projLower = normProject?.lowercased() ?? ""
        let (wsMap, wsSig): ([String: String], WorkspaceCacheSig) = normProject != nil
            ? loadWorkspaceMapWithSig(dataDirs: dataDirs, cacheDir: useCache ? resolvedCacheDir : nil)
            : ([:], .empty)

        let cacheIndex: ScanCacheIndex? = useCache
            ? loadScanCacheIndex(cachePath: scanCachePath, gapMinutes: gapMinutes, tzStamp: tzStamp)
            : nil

        let discovery = discoverFiles(
            surfaces: surfaces,
            startEpoch: range.startEpoch,
            endEpoch: range.endEpoch,
            endUTCEpoch: range.endUTCEpoch,
            workspaceMap: wsMap,
            projectFilterLower: projLower,
            useCache: useCache,
            cacheIndex: cacheIndex,
            hasCustomDataDirs: dataDirs != nil
        )

        let staleKeys = discovery.staleKeys
        let allCacheHits = discovery.allCacheHits

        let respKey = YearResponseCacheKey(
            year: year,
            projectFilter: normProject,
            gapMinutes: gapMinutes,
            tzStamp: tzStamp,
            dataDirsKey: dataDirs,
            cachePath: scanCachePath,
            wsSig: wsSig,
            fsSig: discovery.fsSig
        )

        if useCache && allCacheHits && staleKeys.isEmpty {
            if let hit = stateLock.withLock({ yearResponseCache[respKey] }) {
                return (year: year, gapMinutes: gapMinutes, days: hit)
            }
        }

        var cacheFiles = cacheIndex?.files ?? [:]
        let resolved = resolveEntries(
            discovery.items,
            cacheIndex: cacheIndex,
            useCache: useCache,
            cacheFiles: &cacheFiles,
            staleKeys: staleKeys,
            scanCachePath: scanCachePath,
            gapMinutes: gapMinutes,
            tzStamp: tzStamp,
            timeZone: tz
        )

        let days = NativeScannerLogic.aggregateYearTimeIntervals(
            entries: resolved.entries,
            year: year,
            gapMinutes: gapMinutes,
            timeZone: tz
        )

        if useCache && allCacheHits && resolved.cachePruned == 0 {
            storeYearResponse(days, for: respKey)
        }
        return (year: year, gapMinutes: gapMinutes, days: days)
    }

    func scanYearTime(
        year: Int,
        dataDirs: [String]? = nil,
        cacheDir: String? = nil,
        projectFilter: String? = nil,
        useCache: Bool = true,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        timeZone: TimeZone? = nil
    ) -> (year: Int, gapMinutes: Int, days: [String: Int])? {
        guard let ivs = scanYearTimeIntervals(
            year: year,
            dataDirs: dataDirs,
            cacheDir: cacheDir,
            projectFilter: projectFilter,
            useCache: useCache,
            gapMinutes: gapMinutes,
            timeZone: timeZone
        ) else { return nil }
        return (year: ivs.year, gapMinutes: ivs.gapMinutes, days: ivs.days.mapValues(\.totalSeconds))
    }

    /// CLI-compatible entry point for Golden Oracle parity testing & benchmark harness.
    func runCLIArguments(_ argv: [String], now: Date = Date()) -> Data? {
        var rangeSpec = "week"
        var dataDirs: [String] = []
        var cacheDir: String?
        var projectFilter: String?
        var noSessions = false
        var noCache = false
        var offline = false
        var gapMinutes = NativeScannerLogic.defaultGapMinutes
        var timeYear: Int?

        var i = 0
        let count = argv.count
        while i < count {
            let tok = argv[i]
            let flag: String
            let inlineValue: String?
            if tok.hasPrefix("--"), let eqIdx = tok.firstIndex(of: "=") {
                flag = String(tok[..<eqIdx])
                inlineValue = String(tok[tok.index(after: eqIdx)...])
            } else {
                flag = tok
                inlineValue = nil
            }

            func consumeValue() -> String? {
                if let v = inlineValue { return v }
                guard i + 1 < count else { return nil }
                i += 1
                return argv[i]
            }

            switch flag {
            case "--json", "--by-project", "--by-day":
                guard inlineValue == nil else { return nil }
            case "--no-sessions":
                guard inlineValue == nil else { return nil }
                noSessions = true
            case "--no-cache":
                guard inlineValue == nil else { return nil }
                noCache = true
            case "--offline":
                guard inlineValue == nil else { return nil }
                offline = true
            case "--range":
                guard let v = consumeValue() else { return nil }
                rangeSpec = v
            case "--data-dir":
                guard let v = consumeValue() else { return nil }
                dataDirs.append(v)
            case "--cache-dir":
                guard let v = consumeValue() else { return nil }
                cacheDir = v
            case "--project":
                guard let v = consumeValue() else { return nil }
                projectFilter = v
            case "--gap-minutes":
                guard let raw = consumeValue(), let parsed = Int(raw) else { return nil }
                gapMinutes = parsed
            case "--time-year":
                guard let raw = consumeValue(), let parsed = Int(raw) else { return nil }
                timeYear = parsed
            default:
                return nil
            }
            i += 1
        }

        guard gapMinutes >= 1 else { return nil }
        let effDataDirs: [String]? = dataDirs.isEmpty ? nil : dataDirs

        if let year = timeYear {
            guard let res = scanYearTime(
                year: year,
                dataDirs: effDataDirs,
                cacheDir: cacheDir,
                projectFilter: projectFilter,
                useCache: !noCache,
                gapMinutes: gapMinutes
            ) else { return nil }
            let payload: [String: Any] = [
                "script_version": NativeScannerLogic.version,
                "year": res.year,
                "gap_minutes": res.gapMinutes,
                "days": res.days,
            ]
            return try? JSONSerialization.data(withJSONObject: payload, options: [.withoutEscapingSlashes])
        }

        guard let core = scanRangeCore(
            rangeSpec,
            dataDirs: effDataDirs,
            cacheDir: cacheDir,
            projectFilter: projectFilter,
            includeSessions: !noSessions,
            useCache: !noCache,
            offline: offline,
            gapMinutes: gapMinutes,
            now: now
        ) else { return nil }

        if core.eligibleForRespCache, let cachedBytes = stateLock.withLock({ rangeCLIBytesCache[core.respKey] }) {
            return cachedBytes
        }

        let obj = core.report.toOracleJSONObject(includeSessions: !noSessions)
        guard !obj.isEmpty, JSONSerialization.isValidJSONObject(obj),
              let encoded = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else { return nil }

        if core.eligibleForRespCache {
            stateLock.withLock {
                if rangeResponseCache[core.respKey] != nil {
                    rangeCLIBytesCache[core.respKey] = encoded
                }
            }
        }
        return encoded
    }

    // MARK: - TimeZone & Path Resolution

    private func resolveTimeZone(_ override: TimeZone?) -> TimeZone {
        if let tz = override { return tz }
        if let raw = ProcessInfo.processInfo.environment["TZ"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            let cleaned = raw.hasPrefix(":") ? String(raw.dropFirst()) : raw
            if let tz = TimeZone(identifier: cleaned) { return tz }
            if let tz = TimeZone(abbreviation: cleaned) { return tz }
            if let tz = Self.parseOffsetTimeZone(cleaned) { return tz }
        }
        return TimeZone.autoupdatingCurrent
    }

    private static func parseOffsetTimeZone(_ spec: String) -> TimeZone? {
        let upper = spec.uppercased()
        let prefixLen: Int
        if upper.hasPrefix("GMT") || upper.hasPrefix("UTC") {
            prefixLen = 3
        } else {
            return nil
        }
        let rest = String(upper.dropFirst(prefixLen))
        if rest.isEmpty { return TimeZone(secondsFromGMT: 0) }
        guard let first = rest.first, first == "+" || first == "-" else { return nil }
        let sign = first == "+" ? 1 : -1
        let digitsPart = String(rest.dropFirst())
        let hh: Int
        let mm: Int
        if digitsPart.contains(":") {
            let parts = digitsPart.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2,
                  let h = Int(parts[0]), let m = Int(parts[1]),
                  (0...23).contains(h), (0...59).contains(m) else { return nil }
            hh = h
            mm = m
        } else if digitsPart.count <= 2 {
            guard let h = Int(digitsPart), (0...23).contains(h) else { return nil }
            hh = h
            mm = 0
        } else if digitsPart.count == 4 {
            let hStr = digitsPart.prefix(2)
            let mStr = digitsPart.suffix(2)
            guard let h = Int(hStr), let m = Int(mStr),
                  (0...23).contains(h), (0...59).contains(m) else { return nil }
            hh = h
            mm = m
        } else {
            return nil
        }
        return TimeZone(secondsFromGMT: sign * (hh * 3600 + mm * 60))
    }

    private func expandPath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        if trimmed == "~" { return homeDir }
        if trimmed.hasPrefix("~/") {
            return Self.joinPath(homeDir, String(trimmed.dropFirst(2)))
        }
        return (trimmed as NSString).expandingTildeInPath
    }

    private func resolveCacheDir(_ override: String?) -> String {
        if let ov = CoreKit.nonEmpty(override) {
            return Self.stripTrailingSlash(expandPath(ov))
        }
        if let env = CoreKit.nonEmpty(ProcessInfo.processInfo.environment["AGY_CACHE_DIR"]) {
            return Self.stripTrailingSlash(expandPath(env))
        }
        return Self.stripTrailingSlash(AGYLocator.cacheDir(home: homeDir))
    }

    private static func stripTrailingSlash(_ path: String) -> String {
        guard path.count > 1 else { return path }
        var end = path.endIndex
        while end > path.index(after: path.startIndex), path[path.index(before: end)] == "/" {
            end = path.index(before: end)
        }
        return end == path.endIndex ? path : String(path[..<end])
    }

    private static func withTrailingSlash(_ path: String) -> String {
        let clean = stripTrailingSlash(path)
        return clean == "/" ? "/" : clean + "/"
    }

    private static func joinPath(_ base: String, _ parts: String...) -> String {
        var cur = base
        for part in parts where !part.isEmpty {
            cur = (cur as NSString).appendingPathComponent(part)
        }
        return cur
    }

    private static func pathName(_ path: String) -> String {
        let clean = stripTrailingSlash(path)
        if clean.isEmpty || clean == "/" { return "" }
        return (clean as NSString).lastPathComponent
    }

    private static func pathParent(_ path: String) -> String {
        let clean = stripTrailingSlash(path)
        if clean.isEmpty || clean == "/" { return "/" }
        let parent = (clean as NSString).deletingLastPathComponent
        return parent.isEmpty ? "/" : stripTrailingSlash(parent)
    }

    private static let realPathLock = NSLock()
    private static var realPathMemo: [String: String] = [:]

    private static func realPath(of path: String) -> String {
        if let hit = realPathLock.withLock({ realPathMemo[path] }) { return hit }
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let out: String
        if let resolved = Darwin.realpath(path, &buf) {
            out = String(cString: resolved)
        } else {
            out = (path as NSString).standardizingPath
        }
        realPathLock.withLock {
            if realPathMemo.count >= 128 { realPathMemo.removeAll(keepingCapacity: true) }
            realPathMemo[path] = out
        }
        return out
    }

    // MARK: - Surface Discovery (100% Parity with reference_scanner.py)

    private func resolveSurfaceRoots(dataDirs: [String]?) -> [SurfaceRoot] {
        var roots: [SurfaceRoot] = []
        var seen = Set<String>()

        func add(_ label: String, _ brainDir: String, _ convDir: String?) {
            guard Self.isDirectory(brainDir) else { return }
            let real = Self.realPath(of: brainDir)
            if seen.insert(real).inserted {
                let validConv = convDir.flatMap { Self.isDirectory($0) ? Self.stripTrailingSlash($0) : nil }
                roots.append(SurfaceRoot(name: label, brainDir: Self.stripTrailingSlash(brainDir), conversationsDir: validConv))
            }
        }

        let effectiveDirs: [String]?
        if let dirs = dataDirs, !dirs.isEmpty {
            effectiveDirs = dirs
        } else if let envOv = ProcessInfo.processInfo.environment["AGY_DATA_DIR"], !envOv.isEmpty {
            let parsed = envOv.split(separator: ":").compactMap { part -> String? in
                let t = String(part).trimmingCharacters(in: .whitespacesAndNewlines)
                return t.isEmpty ? nil : t
            }
            effectiveDirs = parsed.isEmpty ? nil : parsed
        } else {
            effectiveDirs = nil
        }

        guard let eff = effectiveDirs else {
            for surface in AGYSurface.allCases {
                let root = AGYLocator.surfaceRoot(home: homeDir, surface: surface)
                add(surface.rawValue, Self.joinPath(root, "brain"), Self.joinPath(root, "conversations"))
            }
            return roots
        }

        for rawDir in eff {
            let d = Self.stripTrailingSlash(expandPath(rawDir))
            guard Self.isDirectory(d) else { continue }
            var matched = false
            for surface in AGYSurface.allCases {
                let sn = surface.rawValue
                let sub = Self.joinPath(d, sn)
                let subBrain = Self.joinPath(sub, "brain")
                let subConv = Self.joinPath(sub, "conversations")
                if Self.isDirectory(subBrain) || Self.isDirectory(subConv) {
                    matched = true
                    add(sn, subBrain, subConv)
                }
            }
            if !matched {
                let dBrain = Self.joinPath(d, "brain")
                let name = Self.pathName(d)
                if Self.isDirectory(dBrain) {
                    add(name.isEmpty ? "custom" : name, dBrain, Self.joinPath(d, "conversations"))
                } else {
                    let parent = Self.pathParent(d)
                    let parentName = Self.pathName(parent)
                    let label = (name == "brain" && !parentName.isEmpty)
                        ? parentName
                        : (name.isEmpty ? "custom" : name)
                    let conv = (name == "brain") ? Self.joinPath(parent, "conversations") : nil
                    add(label, d, conv)
                }
            }
        }
        return roots
    }

    // MARK: - Workspace Map (conversation_summaries.db + conversation_metadata.json, Memoized)

    private func loadWorkspaceMapWithSig(dataDirs: [String]?, cacheDir: String? = nil) -> ([String: String], WorkspaceCacheSig) {
        var dbCands: [String] = []
        var jsonCands: [String] = []

        if let dirs = dataDirs, !dirs.isEmpty {
            for rawDir in dirs {
                let de = Self.stripTrailingSlash(expandPath(rawDir))
                for surface in AGYSurface.allCases {
                    let sn = surface.rawValue
                    dbCands.append(Self.joinPath(de, sn, "conversation_summaries.db"))
                    dbCands.append(Self.joinPath(de, sn, "conversations", "conversation_summaries.db"))
                    jsonCands.append(Self.joinPath(de, sn, "cache", "conversation_metadata.json"))
                }
                dbCands.append(Self.joinPath(de, "conversation_summaries.db"))
                dbCands.append(Self.joinPath(de, "conversations", "conversation_summaries.db"))
                jsonCands.append(Self.joinPath(de, "cache", "conversation_metadata.json"))
                if Self.pathName(de) == "brain" {
                    let parent = Self.pathParent(de)
                    dbCands.append(Self.joinPath(parent, "conversation_summaries.db"))
                    dbCands.append(Self.joinPath(parent, "conversations", "conversation_summaries.db"))
                    jsonCands.append(Self.joinPath(parent, "cache", "conversation_metadata.json"))
                }
            }
        } else {
            for surface in AGYSurface.allCases {
                let root = AGYLocator.surfaceRoot(home: homeDir, surface: surface)
                dbCands.append(Self.joinPath(root, "conversation_summaries.db"))
                dbCands.append(Self.joinPath(root, "conversations", "conversation_summaries.db"))
                jsonCands.append(Self.joinPath(root, "cache", "conversation_metadata.json"))
            }
        }

        var seenReal = Set<String>()
        var activeDBs: [String] = []
        var activeJSONs: [String] = []
        var dbStamps: [DBStampKey] = []
        var jsonStamps: [JSONStampKey] = []

        for dp in dbCands {
            guard let st = Self.posixStat(dp), st.isRegularFile else { continue }
            let real = Self.realPath(of: dp)
            guard seenReal.insert(real).inserted else { continue }
            activeDBs.append(real)
            let wal = Self.posixStat(dp + "-wal") ?? (real != dp ? Self.posixStat(real + "-wal") : nil)
            dbStamps.append(DBStampKey(
                realPath: real,
                mtimeNs: st.mtimeNs,
                size: st.size,
                walMtimeNs: wal?.mtimeNs ?? 0,
                walSize: wal?.size ?? 0
            ))
        }

        for cp in jsonCands {
            guard let st = Self.posixStat(cp), st.isRegularFile else { continue }
            let real = Self.realPath(of: cp)
            guard seenReal.insert(real).inserted else { continue }
            activeJSONs.append(real)
            jsonStamps.append(JSONStampKey(realPath: real, mtimeNs: st.mtimeNs, size: st.size))
        }

        let sig = WorkspaceCacheSig(homeDir: homeDir, dbs: dbStamps, jsons: jsonStamps)
        if let hit = stateLock.withLock({ memWorkspaceSig == sig ? memWorkspaceMap : nil }) {
            return (hit, sig)
        }

        let wsCachePath = cacheDir.map { Self.joinPath($0, Self.workspaceCacheFileName) }
        if let path = wsCachePath, let diskHit = Self.loadWorkspaceDiskCache(at: path, expectedSig: sig) {
            stateLock.withLock {
                memWorkspaceSig = sig
                memWorkspaceMap = diskHit
            }
            return (diskHit, sig)
        }

        var out: [String: String] = [:]
        for dp in activeDBs {
            let dbMap = readSummariesDBWorkspaces(at: dp)
            for (cid, ws) in dbMap where out[cid] == nil {
                out[cid] = ws
            }
        }

        for cp in activeJSONs {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: cp)),
                  let meta = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            let convs = (meta["conversations"] as? [String: Any]) ?? meta
            for (cid, recVal) in convs where out[cid] == nil {
                guard let rec = recVal as? [String: Any] else { continue }
                let summary = (rec["summary"] as? [String: Any]) ?? rec
                let wsA = (summary["WorkspaceURIs"] as? [Any])?.compactMap { $0 as? String } ?? []
                let uris = !wsA.isEmpty
                    ? wsA
                    : ((summary["workspace_uris"] as? [Any])?.compactMap { $0 as? String } ?? [])
                if !uris.isEmpty, let best = NativeScannerLogic.pickBestWorkspace(uris, homeDir: homeDir) {
                    out[cid] = best
                }
            }
        }

        if let path = wsCachePath {
            Self.writeWorkspaceDiskCache(out, sig: sig, to: path)
        }

        stateLock.withLock {
            memWorkspaceSig = sig
            memWorkspaceMap = out
        }
        return (out, sig)
    }

    private static func encodeWorkspaceDiskSig(_ sig: WorkspaceCacheSig) -> String {
        var parts = [NativeScannerLogic.version, sig.homeDir, String(sig.dbs.count), String(sig.jsons.count)]
        for d in sig.dbs {
            parts.append("\(d.realPath)\t\(d.mtimeNs)\t\(d.size)\t\(d.walMtimeNs)\t\(d.walSize)")
        }
        for j in sig.jsons {
            parts.append("\(j.realPath)\t\(j.mtimeNs)\t\(j.size)")
        }
        return parts.joined(separator: "\n")
    }

    private static func loadWorkspaceDiskCache(at path: String, expectedSig: WorkspaceCacheSig) -> [String: String]? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), data.count >= 8 else { return nil }
        guard data.starts(with: wsCacheMagic) else { return nil }
        let text = String(decoding: data.dropFirst(4), as: UTF8.self)
        guard let sepRange = text.range(of: "\n---\n") else { return nil }
        let header = String(text[..<sepRange.lowerBound])
        guard header == encodeWorkspaceDiskSig(expectedSig) else { return nil }
        var out: [String: String] = [:]
        let body = text[sepRange.upperBound...]
        for line in body.split(separator: "\n", omittingEmptySubsequences: true) {
            if let tab = line.firstIndex(of: "\t") {
                let k = String(line[..<tab])
                let v = String(line[line.index(after: tab)...])
                if !k.isEmpty && !v.isEmpty { out[k] = v }
            }
        }
        return out
    }

    private static func writeWorkspaceDiskCache(_ map: [String: String], sig: WorkspaceCacheSig, to path: String) {
        var out = Data(wsCacheMagic)
        out.append(contentsOf: encodeWorkspaceDiskSig(sig).utf8)
        out.append(contentsOf: "\n---\n".utf8)
        for k in map.keys.sorted() {
            if let v = map[k], !k.contains("\n"), !k.contains("\t"), !v.contains("\n") {
                out.append(contentsOf: k.utf8)
                out.append(0x09)
                out.append(contentsOf: v.utf8)
                out.append(0x0A)
            }
        }
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? out.write(to: url, options: .atomic)
    }

    private func readSummariesDBWorkspaces(at dbPath: String) -> [String: String] {
        guard Self.hasSQLiteHeader(at: dbPath) else { return [:] }
        return ScannerSQLite.withReadOnly(at: dbPath) { db -> [String: String]? in
            guard let cols = ScannerSQLite.tableColumns(in: db, table: "conversation_summaries") else { return nil }
            let idCol: String
            if cols.contains("conversation_id") {
                idCol = "conversation_id"
            } else if cols.contains("id") {
                idCol = "id"
            } else {
                return [:]
            }
            let hasWs = cols.contains("workspace_uris")
            let blobCol: String? = cols.contains("raw_summary")
                ? "raw_summary"
                : (cols.contains("summary") ? "summary" : nil)

            let sql: String
            if hasWs, let bc = blobCol {
                sql = "SELECT \(idCol), workspace_uris, CASE WHEN workspace_uris IS NULL OR workspace_uris = '' OR workspace_uris = '[]' THEN \(bc) ELSE NULL END FROM conversation_summaries"
            } else if hasWs {
                sql = "SELECT \(idCol), workspace_uris, NULL FROM conversation_summaries"
            } else if let bc = blobCol {
                sql = "SELECT \(idCol), '', \(bc) FROM conversation_summaries"
            } else {
                return [:]
            }

            var out: [String: String] = [:]
            let rc = ScannerSQLite.stepEach(db, sql: sql) { stmt in
                guard sqlite3_column_type(stmt, 0) == SQLITE_TEXT else { return }
                let cid = ScannerSQLite.text(stmt, 0).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cid.isEmpty else { return }

                var uris: [String] = []
                if sqlite3_column_type(stmt, 1) == SQLITE_TEXT {
                    let wsRaw = ScannerSQLite.text(stmt, 1)
                    if !wsRaw.isEmpty {
                        if wsRaw.first == "[" {
                            if let parsed = (try? JSONSerialization.jsonObject(with: Data(wsRaw.utf8))) as? [Any] {
                                uris = parsed.compactMap { ($0 as? String).flatMap { $0.isEmpty ? nil : $0 } }
                            }
                        } else if wsRaw.hasPrefix("file://") || wsRaw.hasPrefix("/") {
                            uris = [wsRaw]
                        }
                    }
                }

                if uris.isEmpty, let blob = ScannerSQLite.bytes(stmt, 2) {
                    uris = NativeScannerLogic.decodeSummaryWorkspaceURIs(blob)
                }

                if let best = NativeScannerLogic.pickBestWorkspace(uris, homeDir: homeDir) {
                    out[cid] = best
                }
            }
            return rc == SQLITE_DONE ? out : [:]
        } ?? [:]
    }

    // MARK: - Fast Zero-Allocation POSIX Directory Discovery

    @inline(__always)
    private static func fnv1a64(_ bytes: UnsafeBufferPointer<UInt8>) -> UInt64 {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        for b in bytes {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01B3
        }
        return h
    }

    @inline(__always)
    private static func fnv1a64Path3(
        _ a: UnsafeBufferPointer<UInt8>,
        _ b: UnsafePointer<UInt8>,
        _ bLen: Int,
        _ c: [UInt8],
        _ cLen: Int
    ) -> UInt64 {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        for x in a { h = (h ^ UInt64(x)) &* 0x0000_0100_0000_01B3 }
        for i in 0..<bLen { h = (h ^ UInt64(b[i])) &* 0x0000_0100_0000_01B3 }
        for i in 0..<cLen { h = (h ^ UInt64(c[i])) &* 0x0000_0100_0000_01B3 }
        return h
    }

    private struct BrainStatHit {
        let nameOffset: Int
        let nameLen: Int
        let inode: UInt64
        let mtimeNs: Int64
        let mtimeSec: Double
        let birthSec: Double?
        let size: Int64
        let matchedSlotIdx: Int?
    }

    private struct ConversationsDirSnapshot {
        var dbMap: [String: (mtimeNs: Int64, size: Int64)] = [:]
        var walMap: [String: (mtimeNs: Int64, size: Int64)] = [:]
        var pbStems: [String] = []
        var pbStemHashes: Set<UInt64> = []
    }

    private func loadConversationsDirSnapshot(_ croot: String) -> ConversationsDirSnapshot {
        let fd = Darwin.open(croot, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        if fd >= 0 {
            defer { Darwin.close(fd) }
            var al = attrlist()
            al.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
            al.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
                | attrgroup_t(ATTR_CMN_NAME)
                | attrgroup_t(ATTR_CMN_OBJTYPE)
                | attrgroup_t(ATTR_CMN_MODTIME)
            al.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH)

            struct RawEntry {
                let kind: UInt8 // 1=db, 2=wal, 3=pb
                let stemOffset: Int
                let stemLen: Int
                let mtimeNs: Int64
                let fsize: Int64
                let stemHash: UInt64
            }

            var bulkFailed = false
            var sigLo: UInt64 = 0
            var sigHi: UInt64 = 0
            var fastCount = 0
            let hasWarmSnapshot = stateLock.withLock { memConvSnapshots[croot] != nil }
            var rawEntries: [RawEntry] = []
            var stemsBuf: [UInt8] = []
            if !hasWarmSnapshot {
                rawEntries.reserveCapacity(512)
                stemsBuf.reserveCapacity(16_384)
            }

            func scanAttrList(collectEntries: Bool, into fdUse: Int32) {
                bulkFailed = false
                sigLo = 0
                sigHi = 0
                fastCount = 0
                withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 131_072) { buf in
                    let base = UnsafeMutableRawPointer(buf.baseAddress!)
                    let bufLen = buf.count
                    while true {
                        let count = Darwin.getattrlistbulk(fdUse, &al, base, bufLen, 0)
                        if count < 0 { bulkFailed = true; break }
                        if count == 0 { break }
                        var ptr = UnsafeRawPointer(base)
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
                            var fsize: Int64 = 0
                            if (ret.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH)) != 0 {
                                fsize = cur.loadUnaligned(as: off_t.self)
                            }

                            if let nb = namePtr, nameLen > 3 {
                                var kind: UInt8 = 0
                                var sLen = 0
                                if nb[nameLen &- 3] == 0x2E && nb[nameLen &- 2] == 0x64 && nb[nameLen &- 1] == 0x62 {
                                    if objType == fsobj_type_t(VREG.rawValue) {
                                        kind = 1
                                        sLen = nameLen &- 3
                                    }
                                } else if nameLen > 7,
                                          nb[nameLen &- 7] == 0x2E && nb[nameLen &- 6] == 0x64 && nb[nameLen &- 5] == 0x62
                                              && nb[nameLen &- 4] == 0x2D && nb[nameLen &- 3] == 0x77 && nb[nameLen &- 2] == 0x61 && nb[nameLen &- 1] == 0x6C {
                                    kind = 2
                                    sLen = nameLen &- 7
                                } else if nb[nameLen &- 3] == 0x2E && nb[nameLen &- 2] == 0x70 && nb[nameLen &- 1] == 0x62 {
                                    kind = 3
                                    sLen = nameLen &- 3
                                }
                                if kind != 0 {
                                    let sBuf = UnsafeBufferPointer(start: nb, count: sLen)
                                    let sh = Self.fnv1a64(sBuf)
                                    let h1 = sh ^ (UInt64(kind) &* 0x9E37_79B9_7F4A_7C15) ^ UInt64(bitPattern: mtimeNs)
                                    let h2 = (sh &* 0xBF58_476D_1CE4_E5B9) ^ UInt64(bitPattern: fsize)
                                    sigLo = sigLo &+ h1
                                    sigHi ^= h2
                                    fastCount &+= 1
                                    if collectEntries {
                                        let off = stemsBuf.count
                                        stemsBuf.append(contentsOf: sBuf)
                                        rawEntries.append(RawEntry(kind: kind, stemOffset: off, stemLen: sLen, mtimeNs: mtimeNs, fsize: fsize, stemHash: sh))
                                    }
                                }
                            }
                            ptr = ptr.advanced(by: recLen)
                        }
                    }
                }
            }

            scanAttrList(collectEntries: !hasWarmSnapshot, into: fd)

            if !bulkFailed {
                if let cached = stateLock.withLock({ () -> ConversationsDirSnapshot? in
                    guard let hit = memConvSnapshots[croot],
                          hit.sigLo == sigLo, hit.sigHi == sigHi, hit.count == fastCount else { return nil }
                    return hit.snap
                }) {
                    return cached
                }

                if hasWarmSnapshot {
                    let fd2 = Darwin.open(croot, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
                    if fd2 >= 0 {
                        defer { Darwin.close(fd2) }
                        rawEntries.reserveCapacity(max(512, fastCount))
                        stemsBuf.reserveCapacity(max(16_384, fastCount &* 36))
                        scanAttrList(collectEntries: true, into: fd2)
                    } else {
                        bulkFailed = true
                    }
                }
            }

            if !bulkFailed {
                let totalCount = rawEntries.count

                var snap = ConversationsDirSnapshot()
                snap.dbMap.reserveCapacity(totalCount)
                stemsBuf.withUnsafeBufferPointer { sb in
                    for re in rawEntries {
                        let stem = String(decoding: UnsafeBufferPointer(start: sb.baseAddress!.advanced(by: re.stemOffset), count: re.stemLen), as: UTF8.self)
                        if re.kind == 1 {
                            snap.dbMap[stem] = (re.mtimeNs, re.fsize)
                        } else if re.kind == 2 {
                            snap.walMap[stem] = (re.mtimeNs, re.fsize)
                        } else {
                            snap.pbStems.append(stem)
                            snap.pbStemHashes.insert(re.stemHash)
                        }
                    }
                }
                stateLock.withLock {
                    if memConvSnapshots.count >= 8 { memConvSnapshots.removeAll(keepingCapacity: true) }
                    memConvSnapshots[croot] = (sigLo, sigHi, totalCount, snap)
                }
                return snap
            }
        }

        // Fallback for non-standard filesystems without getattrlistbulk
        var snap = ConversationsDirSnapshot()
        let cprefix = Self.withTrailingSlash(croot)
        Self.forEachDirEntry(at: croot) { name, _ in
            if name.hasSuffix(".db") {
                if let st = Self.posixStat(cprefix + name), st.isRegularFile {
                    snap.dbMap[String(name.dropLast(3))] = (st.mtimeNs, st.size)
                }
            } else if name.hasSuffix(".db-wal") {
                if let st = Self.posixStat(cprefix + name) {
                    snap.walMap[String(name.dropLast(7))] = (st.mtimeNs, st.size)
                }
            } else if name.hasSuffix(".pb") {
                let stem = String(name.dropLast(3))
                snap.pbStems.append(stem)
                snap.pbStemHashes.insert(AppDate.withReadOnlyUTF8(stem) { Self.fnv1a64($0) })
            }
        }
        return snap
    }

    private func discoverFiles(
        surfaces: [SurfaceRoot],
        startEpoch: Double,
        endEpoch: Double,
        endUTCEpoch: Int,
        workspaceMap: [String: String],
        projectFilterLower: String,
        useCache: Bool,
        cacheIndex: ScanCacheIndex?,
        hasCustomDataDirs: Bool
    ) -> DiscoveryResult {
        var items: [DiscoveredItem] = []
        var allCacheHits = true
        var fsSig = FSSig()
        var skippedEncryptedPB = 0

        let slotCount = cacheIndex?.slots.count ?? 0
        var seenSlots = slotCount > 0 ? [Bool](repeating: false, count: slotCount) : []
        let hasProjectFilter = !projectFilterLower.isEmpty

        let tailBytes = Self.transcriptTailBytes // includes trailing NUL ("/.system_generated/logs/transcript.jsonl\0")
        let tailLenNoNull = tailBytes.count &- 1

        for surface in surfaces {
            let convSnap: ConversationsDirSnapshot = surface.conversationsDir.map(loadConversationsDirSnapshot) ?? ConversationsDirSnapshot()
            let pbStems = convSnap.pbStems
            let pbStemHashes = convSnap.pbStemHashes
            let cprefix: String? = surface.conversationsDir.map(Self.withTrailingSlash)

            let needPBSet = !pbStems.isEmpty

            let bprefix = Self.withTrailingSlash(surface.brainDir)
            let bprefixUTF8 = Array(bprefix.utf8)
            let bprefixLen = bprefixUTF8.count

            let bfd = Darwin.open(surface.brainDir, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard bfd >= 0 else { continue }
            defer { Darwin.close(bfd) }

            var bdirStat = Darwin.stat()
            let hasBDirStat = (Darwin.fstat(bfd, &bdirStat) == 0)
            let bInode = hasBDirStat ? UInt64(bdirStat.st_ino) : 0
            let bMtimeNs = hasBDirStat ? (Int64(bdirStat.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(bdirStat.st_mtimespec.tv_nsec)) : 0
            let bSize = hasBDirStat ? Int64(bdirStat.st_size) : -1

            let namesBuf: [UInt8]
            let dirEntries: [(offset: Int, len: Int, dType: UInt8)]
            if hasBDirStat, let cachedListing = stateLock.withLock({ () -> BrainDirListing? in
                guard let hit = memBrainListings[surface.brainDir],
                      hit.inode == bInode, hit.mtimeNs == bMtimeNs, hit.size == bSize else { return nil }
                return hit
            }) {
                namesBuf = cachedListing.namesBuf
                dirEntries = cachedListing.dirEntries
            } else {
                let dupFd = Darwin.dup(bfd)
                guard dupFd >= 0, let bdir = Darwin.fdopendir(dupFd) else {
                    if dupFd >= 0 { Darwin.close(dupFd) }
                    continue
                }
                defer { Darwin.closedir(bdir) }
                var localNames: [UInt8] = []
                localNames.reserveCapacity(16_384)
                var localEntries: [(offset: Int, len: Int, dType: UInt8)] = []
                localEntries.reserveCapacity(512)

                while let entryPtr = Darwin.readdir(bdir) {
                    let dType = entryPtr.pointee.d_type
                    if dType != UInt8(DT_DIR) && dType != UInt8(DT_LNK) && dType != UInt8(DT_UNKNOWN) { continue }
                    let nameLen = Int(entryPtr.pointee.d_namlen)
                    guard nameLen > 0, nameLen &+ tailBytes.count < 1024 else { continue }
                    let startOff = localNames.count
                    let appended: Bool = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr in
                        ptr.withMemoryRebound(to: UInt8.self, capacity: nameLen) { nb in
                            if nameLen == 1 && nb[0] == 0x2E { return false }
                            if nameLen == 2 && nb[0] == 0x2E && nb[1] == 0x2E { return false }
                            localNames.append(contentsOf: UnsafeBufferPointer(start: nb, count: nameLen))
                            return true
                        }
                    }
                    if appended {
                        localEntries.append((startOff, nameLen, dType))
                    }
                }
                namesBuf = localNames
                dirEntries = localEntries
                if hasBDirStat {
                    let listing = BrainDirListing(inode: bInode, mtimeNs: bMtimeNs, size: bSize, namesBuf: localNames, dirEntries: localEntries)
                    stateLock.withLock {
                        if memBrainListings.count >= 8 { memBrainListings.removeAll(keepingCapacity: true) }
                        memBrainListings[surface.brainDir] = listing
                    }
                }
            }

            let entryCount = dirEntries.count
            guard entryCount > 0 else {
                if needPBSet { skippedEncryptedPB &+= pbStems.count }
                continue
            }

            // Cap at 4 P-core workers (stays inside one P-core L2 cluster and avoids APFS directory vnode lock contention & E-core stragglers).
            let workerCount = entryCount >= 96 ? min(4, max(2, ProcessInfo.processInfo.activeProcessorCount)) : 1
            var workerHits = [[BrainStatHit]](repeating: [], count: workerCount)
            var workerSeenSlots = [[Int]](repeating: [], count: workerCount)
            var workerPBMatches = [[(Int, Int)]](repeating: [], count: workerCount)

            namesBuf.withUnsafeBufferPointer { nbuf in
                dirEntries.withUnsafeBufferPointer { ebuf in
                    bprefixUTF8.withUnsafeBufferPointer { pbuf in
                        let scanSlice: (Int, Int, inout [BrainStatHit], inout [Int], inout [(Int, Int)]) -> Void = { lo, hi, hitsOut, seenOut, pbOut in
                            var relBuf = [CChar](repeating: 0, count: 1024)
                            for eIdx in lo..<hi {
                                let de = ebuf[eIdx]
                                let nl = de.len
                                let namePtr = nbuf.baseAddress!.advanced(by: de.offset)
                                for k in 0..<nl {
                                    relBuf[k] = CChar(bitPattern: namePtr[k])
                                }
                                if de.dType != UInt8(DT_DIR) {
                                    relBuf[nl] = 0
                                    var dirSt = Darwin.stat()
                                    guard Darwin.fstatat(bfd, relBuf, &dirSt, 0) == 0,
                                          (dirSt.st_mode & S_IFMT) == S_IFDIR else { continue }
                                }
                                for k in 0..<tailBytes.count {
                                    relBuf[nl &+ k] = CChar(bitPattern: tailBytes[k])
                                }
                                var rawSt = Darwin.stat()
                                guard Darwin.fstatat(bfd, relBuf, &rawSt, 0) == 0,
                                      rawSt.st_size > 0,
                                      (rawSt.st_mode & S_IFMT) == S_IFREG else { continue }

                                if needPBSet {
                                    let cidHash = Self.fnv1a64(UnsafeBufferPointer(start: namePtr, count: nl))
                                    if pbStemHashes.contains(cidHash) {
                                        pbOut.append((de.offset, nl))
                                    }
                                }

                                let inode = UInt64(rawSt.st_ino)
                                let mtimeNs = Int64(rawSt.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(rawSt.st_mtimespec.tv_nsec)
                                let mtimeSec = Double(rawSt.st_mtimespec.tv_sec) + Double(rawSt.st_mtimespec.tv_nsec) * 1e-9
                                let size = Int64(rawSt.st_size)
                                let fullLen = bprefixLen &+ nl &+ tailLenNoNull

                                var matchedSlotIdx: Int? = nil
                                if let idx = cacheIndex {
                                    @inline(__always) func slotMatchesPath(_ sIdx: Int) -> Bool {
                                        let slotUTF8 = idx.slots[sIdx].pathUTF8
                                        guard slotUTF8.count == fullLen else { return false }
                                        return slotUTF8.withUnsafeBufferPointer { sb -> Bool in
                                            guard memcmp(sb.baseAddress!, pbuf.baseAddress!, bprefixLen) == 0 else { return false }
                                            guard memcmp(sb.baseAddress!.advanced(by: bprefixLen), namePtr, nl) == 0 else { return false }
                                            return relBuf.withUnsafeBufferPointer { rb in
                                                memcmp(sb.baseAddress!.advanced(by: bprefixLen &+ nl), rb.baseAddress!.advanced(by: nl), tailLenNoNull) == 0
                                            }
                                        }
                                    }
                                    if let firstIdx = idx.byInode[inode] {
                                        if slotMatchesPath(firstIdx) {
                                            matchedSlotIdx = firstIdx
                                            seenOut.append(firstIdx)
                                        } else if let ov = idx.byInodeOverflow[inode] {
                                            for sIdx in ov where sIdx != firstIdx && slotMatchesPath(sIdx) {
                                                matchedSlotIdx = sIdx
                                                seenOut.append(sIdx)
                                                break
                                            }
                                        }
                                    }
                                    if matchedSlotIdx == nil && !idx.byPathHash.isEmpty {
                                        let pHash = Self.fnv1a64Path3(pbuf, namePtr, nl, tailBytes, tailLenNoNull)
                                        if let firstIdx = idx.byPathHash[pHash] {
                                            if slotMatchesPath(firstIdx) {
                                                matchedSlotIdx = firstIdx
                                                seenOut.append(firstIdx)
                                            } else if let ov = idx.byPathHashOverflow[pHash] {
                                                for sIdx in ov where sIdx != firstIdx && slotMatchesPath(sIdx) {
                                                    matchedSlotIdx = sIdx
                                                    seenOut.append(sIdx)
                                                    break
                                                }
                                            }
                                        }
                                    }
                                }

                                if !hasProjectFilter && mtimeSec < startEpoch {
                                    continue
                                }

                                let birthSec: Double? = (rawSt.st_birthtimespec.tv_sec == 0 && rawSt.st_birthtimespec.tv_nsec == 0)
                                    ? nil
                                    : Double(rawSt.st_birthtimespec.tv_sec) + Double(rawSt.st_birthtimespec.tv_nsec) * 1e-9

                                hitsOut.append(BrainStatHit(
                                    nameOffset: de.offset,
                                    nameLen: nl,
                                    inode: inode,
                                    mtimeNs: mtimeNs,
                                    mtimeSec: mtimeSec,
                                    birthSec: birthSec,
                                    size: size,
                                    matchedSlotIdx: matchedSlotIdx
                                ))
                            }
                        }

                        if workerCount == 1 {
                            scanSlice(0, entryCount, &workerHits[0], &workerSeenSlots[0], &workerPBMatches[0])
                        } else {
                            let chunk = (entryCount &+ workerCount &- 1) / workerCount
                            workerHits.withUnsafeMutableBufferPointer { whPtr in
                                workerSeenSlots.withUnsafeMutableBufferPointer { wsPtr in
                                    workerPBMatches.withUnsafeMutableBufferPointer { wpPtr in
                                        DispatchQueue.concurrentPerform(iterations: workerCount) { w in
                                            let lo = w &* chunk
                                            let hi = min(entryCount, lo &+ chunk)
                                            guard lo < hi else { return }
                                            var localHits: [BrainStatHit] = []
                                            var localSeen: [Int] = []
                                            var localPB: [(Int, Int)] = []
                                            localSeen.reserveCapacity(hi &- lo)
                                            scanSlice(lo, hi, &localHits, &localSeen, &localPB)
                                            whPtr[w] = localHits
                                            wsPtr[w] = localSeen
                                            wpPtr[w] = localPB
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            for seenChunk in workerSeenSlots {
                for sIdx in seenChunk { seenSlots[sIdx] = true }
            }

            if needPBSet {
                var tConvs = Set<String>()
                namesBuf.withUnsafeBufferPointer { nb in
                    for pbChunk in workerPBMatches {
                        for (off, ln) in pbChunk {
                            tConvs.insert(String(decoding: UnsafeBufferPointer(start: nb.baseAddress!.advanced(by: off), count: ln), as: UTF8.self))
                        }
                    }
                }
                for stem in pbStems where !tConvs.contains(stem) {
                    skippedEncryptedPB &+= 1
                }
            }

            for hitChunk in workerHits {
                for hit in hitChunk {
                    let cid: String
                    let pstr: String
                    var slotRef: ScanCacheSlot? = nil
                    if let sIdx = hit.matchedSlotIdx, let idx = cacheIndex {
                        let s = idx.slots[sIdx]
                        slotRef = s
                        pstr = s.path
                        cid = s.entry.convId
                    } else {
                        cid = namesBuf.withUnsafeBufferPointer { nb in
                            String(decoding: UnsafeBufferPointer(start: nb.baseAddress!.advanced(by: hit.nameOffset), count: hit.nameLen), as: UTF8.self)
                        }
                        pstr = bprefix + cid + Self.transcriptTail
                    }

                    let proj = workspaceMap[cid] ?? surface.name
                    if hasProjectFilter {
                        let matches = proj.lowercased().contains(projectFilterLower)
                            || surface.name.lowercased().contains(projectFilterLower)
                            || cid.lowercased().contains(projectFilterLower)
                        if !matches { continue }
                    }
                    if hit.mtimeSec < startEpoch { continue }

                    let dbInfo = convSnap.dbMap[cid]
                    let dbSig: NativeDBSignature
                    if let dbi = dbInfo {
                        if let wi = convSnap.walMap[cid] {
                            dbSig = NativeDBSignature(dbMtimeNs: dbi.mtimeNs, dbSize: dbi.size, walMtimeNs: wi.mtimeNs, walSize: wi.size)
                        } else {
                            dbSig = NativeDBSignature(dbMtimeNs: dbi.mtimeNs, dbSize: dbi.size, walMtimeNs: 0, walSize: 0)
                        }
                    } else {
                        dbSig = .zero
                    }

                    var hitSlotIdx: Int? = nil
                    if useCache, let sIdx = hit.matchedSlotIdx, let s = slotRef {
                        let cached = s.entry
                        let inodeOK = (cached.inode == hit.inode || cached.inode == 0)
                        if inodeOK && cached.mtimeNs == hit.mtimeNs && cached.size == hit.size && cached.dbSig == dbSig {
                            hitSlotIdx = sIdx
                        }
                    }

                    if (hit.birthSec == nil || hit.birthSec! > endEpoch),
                       let validSlotIdx = hitSlotIdx,
                       let idx = cacheIndex,
                       let firstEp = idx.slots[validSlotIdx].firstTsUTCEpoch,
                       firstEp >= endUTCEpoch {
                        continue
                    }

                    if hitSlotIdx == nil {
                        allCacheHits = false
                    }

                    let dbPath: String? = (dbInfo != nil && hitSlotIdx == nil) ? cprefix.map { $0 + cid + ".db" } : nil
                    let pathHash: UInt64 = slotRef?.pathHash ?? AppDate.withReadOnlyUTF8(pstr) { Self.fnv1a64($0) }
                    fsSig.addFile(pathHash: pathHash, inode: hit.inode, mtimeNs: hit.mtimeNs, size: hit.size, dbSig: dbSig)

                    let discovered = NativeDiscoveredFile(
                        path: pstr,
                        convId: cid,
                        surface: surface.name,
                        project: proj,
                        dbPath: dbPath,
                        inode: hit.inode,
                        mtimeNs: hit.mtimeNs,
                        size: hit.size,
                        dbSig: dbSig
                    )
                    items.append(DiscoveredItem(file: discovered, cacheHitSlotIdx: hitSlotIdx))
                }
            }
        }

        fsSig.skippedEncryptedPB = skippedEncryptedPB

        var staleKeys: [String] = []
        if useCache, let idx = cacheIndex, slotCount > 0 {
            var scopedPrefixes: [String] = []
            if hasCustomDataDirs {
                for s in surfaces {
                    scopedPrefixes.append(Self.withTrailingSlash(s.brainDir))
                    if let cdir = s.conversationsDir {
                        scopedPrefixes.append(Self.withTrailingSlash(cdir))
                    }
                }
            }
            for sIdx in 0..<slotCount where !seenSlots[sIdx] {
                let path = idx.slots[sIdx].path
                if scopedPrefixes.isEmpty || scopedPrefixes.contains(where: { path.hasPrefix($0) }) {
                    staleKeys.append(path)
                }
            }
        }

        return DiscoveryResult(
            items: items,
            allCacheHits: allCacheHits,
            staleKeys: staleKeys,
            skippedEncryptedPB: skippedEncryptedPB,
            fsSig: fsSig
        )
    }

    // MARK: - Parallel mmap + Read-Only SQLite Parsing & v3 Binary Cache Persistence

    private struct ResolvedEntriesResult {
        let entries: [(file: NativeDiscoveredFile, entry: NativeParsedFileEntry)]
        let cacheHits: Int
        let cacheMisses: Int
        let cachePruned: Int
        let filesFailed: Int
    }

    private func resolveEntries(
        _ items: [DiscoveredItem],
        cacheIndex: ScanCacheIndex?,
        useCache: Bool,
        cacheFiles: inout [String: NativeParsedFileEntry],
        staleKeys: [String],
        scanCachePath: String,
        gapMinutes: Int,
        tzStamp: String,
        timeZone: TimeZone
    ) -> ResolvedEntriesResult {
        var missItemIndices: [Int] = []
        missItemIndices.reserveCapacity(items.count)
        for idx in items.indices where items[idx].cacheHitSlotIdx == nil {
            missItemIndices.append(idx)
        }

        let missCount = missItemIndices.count
        let slotBuf = UnsafeMutableBufferPointer<(entry: NativeParsedFileEntry, ok: Bool)?>.allocate(capacity: max(1, missCount))
        slotBuf.initialize(repeating: nil)
        defer {
            slotBuf.deinitialize()
            slotBuf.deallocate()
        }

        if missCount == 1 {
            let file = items[missItemIndices[0]].file
            slotBuf[0] = autoreleasepool {
                self.parseSingleFile(file, gapMinutes: gapMinutes, timeZone: timeZone)
            }
        } else if missCount > 1 {
            let workerCount = min(missCount, max(2, min(8, ProcessInfo.processInfo.activeProcessorCount)))
            let cursorLock = NSLock()
            var nextPos = 0
            DispatchQueue.concurrentPerform(iterations: workerCount) { _ in
                while true {
                    let pos: Int = cursorLock.withLock {
                        guard nextPos < missCount else { return -1 }
                        let cur = nextPos
                        nextPos += 1
                        return cur
                    }
                    if pos < 0 { break }
                    let file = items[missItemIndices[pos]].file
                    slotBuf[pos] = autoreleasepool {
                        self.parseSingleFile(file, gapMinutes: gapMinutes, timeZone: timeZone)
                    }
                }
            }
        }

        var entries: [(file: NativeDiscoveredFile, entry: NativeParsedFileEntry)] = []
        entries.reserveCapacity(items.count)
        var cacheHits = 0
        var cacheMisses = 0
        var filesFailed = 0
        var cacheDirty = false
        var missPos = 0

        var cachePruned = 0
        if useCache && !staleKeys.isEmpty {
            let livePaths = Set(items.map(\.file.path))
            for k in staleKeys where !livePaths.contains(k) {
                if cacheFiles.removeValue(forKey: k) != nil {
                    cachePruned += 1
                    cacheDirty = true
                }
            }
        }

        for item in items {
            if let sIdx = item.cacheHitSlotIdx, let idx = cacheIndex {
                cacheHits += 1
                entries.append((item.file, idx.slots[sIdx].entry))
            } else {
                let parsed = slotBuf[missPos] ?? (
                    NativeParsedFileEntry(
                        convId: item.file.convId,
                        inode: item.file.inode,
                        mtimeNs: item.file.mtimeNs,
                        size: item.file.size,
                        dbSig: item.file.dbSig
                    ),
                    false
                )
                missPos += 1
                if useCache { cacheMisses += 1 }
                if !parsed.ok {
                    filesFailed += 1
                } else if useCache {
                    cacheFiles[item.file.path] = parsed.entry
                    cacheDirty = true
                }
                entries.append((item.file, parsed.entry))
            }
        }

        if useCache && cacheDirty {
            writeScanCache(cacheFiles, cachePath: scanCachePath, gapMinutes: gapMinutes, tzStamp: tzStamp)
        }

        if missCount > 0 {
            _ = sqlite3_release_memory(Int32.max)
            malloc_zone_pressure_relief(nil, 0)
        }

        return ResolvedEntriesResult(
            entries: entries,
            cacheHits: cacheHits,
            cacheMisses: cacheMisses,
            cachePruned: cachePruned,
            filesFailed: filesFailed
        )
    }

    private func parseSingleFile(
        _ file: NativeDiscoveredFile,
        gapMinutes: Int,
        timeZone: TimeZone
    ) -> (entry: NativeParsedFileEntry, ok: Bool) {
        let (sqliteCacheWrites, sqliteModels) = readSQLiteStepMetadata(at: file.dbPath)

        let fd = Darwin.open(file.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else {
            return (
                NativeParsedFileEntry(
                    convId: file.convId,
                    inode: file.inode,
                    mtimeNs: file.mtimeNs,
                    size: file.size,
                    dbSig: file.dbSig
                ),
                false
            )
        }
        defer { Darwin.close(fd) }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            return (
                NativeParsedFileEntry(
                    convId: file.convId,
                    inode: file.inode,
                    mtimeNs: file.mtimeNs,
                    size: file.size,
                    dbSig: file.dbSig
                ),
                false
            )
        }

        if st.st_size == 0 {
            return (
                NativeParsedFileEntry(
                    convId: file.convId,
                    inode: file.inode,
                    mtimeNs: file.mtimeNs,
                    size: file.size,
                    dbSig: file.dbSig
                ),
                true
            )
        }

        let mapSize = Int(st.st_size)
        let mapped = Darwin.mmap(nil, mapSize, PROT_READ, MAP_PRIVATE, fd, 0)
        if mapped != MAP_FAILED, let base = mapped {
            defer { _ = Darwin.munmap(base, mapSize) }
            if mapSize >= 65_536 {
                _ = Darwin.posix_madvise(base, mapSize, POSIX_MADV_SEQUENTIAL)
            }
            let buf = UnsafeBufferPointer(start: base.assumingMemoryBound(to: UInt8.self), count: mapSize)
            let entry = NativeScannerLogic.parseTranscriptBytes(
                buf,
                convId: file.convId,
                inode: file.inode,
                mtimeNs: file.mtimeNs,
                size: file.size,
                dbSig: file.dbSig,
                sqliteCacheWrites: sqliteCacheWrites,
                sqliteModels: sqliteModels,
                gapMinutes: gapMinutes,
                timeZone: timeZone
            )
            return (entry, true)
        }

        // Fallback if mmap returns MAP_FAILED
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: file.path)) else {
            return (
                NativeParsedFileEntry(
                    convId: file.convId,
                    inode: file.inode,
                    mtimeNs: file.mtimeNs,
                    size: file.size,
                    dbSig: file.dbSig
                ),
                false
            )
        }
        let entry = NativeScannerLogic.parseTranscriptData(
            data,
            convId: file.convId,
            inode: file.inode,
            mtimeNs: file.mtimeNs,
            size: file.size,
            dbSig: file.dbSig,
            sqliteCacheWrites: sqliteCacheWrites,
            sqliteModels: sqliteModels,
            gapMinutes: gapMinutes,
            timeZone: timeZone
        )
        return (entry, true)
    }

    private func readSQLiteStepMetadata(at dbPath: String?) -> (cacheWrites: [Int: Int], models: [Int: String]) {
        guard let dbPath = dbPath, Self.hasSQLiteHeader(at: dbPath) else { return ([:], [:]) }
        return ScannerSQLite.withReadOnly(at: dbPath) { db -> ([Int: Int], [Int: String])? in
            var cwMap: [Int: Int] = [:]
            var modelMap: [Int: String] = [:]
            var largeRowIds: [(rowId: Int64, idx: Int, byteCount: Int)] = []

            let sql = "SELECT rowid, idx, LENGTH(data), CASE WHEN LENGTH(data) <= 32768 THEN data ELSE NULL END FROM gen_metadata"
            let rc = ScannerSQLite.stepEach(db, sql: sql) { stmt in
                guard sqlite3_column_type(stmt, 1) == SQLITE_INTEGER else { return }
                let rowId = sqlite3_column_int64(stmt, 0)
                let idx = Int(sqlite3_column_int64(stmt, 1))
                let totalLen = Int(sqlite3_column_int64(stmt, 2))
                guard totalLen > 0 else { return }

                let colType = sqlite3_column_type(stmt, 3)
                if colType == SQLITE_NULL && totalLen > 32768 {
                    largeRowIds.append((rowId, idx, totalLen))
                    return
                }

                let byteCount = Int(sqlite3_column_bytes(stmt, 3))
                guard byteCount > 0 else { return }
                let rawPtr: UnsafeRawPointer?
                if colType == SQLITE_BLOB {
                    rawPtr = sqlite3_column_blob(stmt, 3)
                } else if colType == SQLITE_TEXT {
                    rawPtr = UnsafeRawPointer(sqlite3_column_text(stmt, 3))
                } else {
                    rawPtr = nil
                }
                guard let ptr = rawPtr else { return }
                let buf = UnsafeBufferPointer(start: ptr.assumingMemoryBound(to: UInt8.self), count: byteCount)
                let decoded = NativeScannerLogic.decodeGenMetadataRow(buf)
                let validF2 = decoded.stepIndices.filter { $0 >= 0 }
                let targets = !validF2.isEmpty ? validF2 : (idx >= 0 ? [idx] : [])
                for s in targets {
                    if decoded.cacheWrite > (cwMap[s] ?? 0) {
                        cwMap[s] = decoded.cacheWrite
                    }
                    if !decoded.model.isEmpty && modelMap[s] == nil {
                        modelMap[s] = decoded.model
                    }
                }
            }

            if rc == SQLITE_DONE && !largeRowIds.isEmpty {
                for item in largeRowIds {
                    var blobHandle: OpaquePointer?
                    let decoded: (stepIndices: [Int], cacheWrite: Int, model: String)?
                    if sqlite3_blob_open(db, "main", "gen_metadata", "data", item.rowId, 0, &blobHandle) == SQLITE_OK,
                       let bh = blobHandle {
                        let actualBytes = Int(sqlite3_blob_bytes(bh))
                        let streamRes = NativeScannerLogic.decodeGenMetadataStream(totalBytes: actualBytes) { off, cnt, outBuf in
                            guard cnt > 0, let base = outBuf.baseAddress else { return cnt == 0 }
                            return sqlite3_blob_read(bh, base, Int32(cnt), Int32(off)) == SQLITE_OK
                        }
                        sqlite3_blob_close(bh)
                        decoded = streamRes
                    } else {
                        if let bh = blobHandle { sqlite3_blob_close(bh) }
                        decoded = largeBlobFallbackLock.withLock {
                            var fb: (stepIndices: [Int], cacheWrite: Int, model: String)?
                            _ = ScannerSQLite.stepEach(db, sql: "SELECT data FROM gen_metadata WHERE rowid = \(item.rowId) LIMIT 1") { s in
                                let n = Int(sqlite3_column_bytes(s, 0))
                                guard n > 0 else { return }
                                let t = sqlite3_column_type(s, 0)
                                let p: UnsafeRawPointer? = (t == SQLITE_BLOB)
                                    ? sqlite3_column_blob(s, 0)
                                    : (t == SQLITE_TEXT ? UnsafeRawPointer(sqlite3_column_text(s, 0)) : nil)
                                if let p = p {
                                    fb = NativeScannerLogic.decodeGenMetadataRow(
                                        UnsafeBufferPointer(start: p.assumingMemoryBound(to: UInt8.self), count: n)
                                    )
                                }
                            }
                            _ = sqlite3_db_release_memory(db)
                            return fb
                        }
                    }

                    if let d = decoded {
                        let validF2 = d.stepIndices.filter { $0 >= 0 }
                        let targets = !validF2.isEmpty ? validF2 : (item.idx >= 0 ? [item.idx] : [])
                        for s in targets {
                            if d.cacheWrite > (cwMap[s] ?? 0) {
                                cwMap[s] = d.cacheWrite
                            }
                            if !d.model.isEmpty && modelMap[s] == nil {
                                modelMap[s] = d.model
                            }
                        }
                    }
                }
            } else if rc != SQLITE_DONE {
                // Fallback if `rowid` is unavailable (e.g. WITHOUT ROWID synthetic table)
                var fbCW: [Int: Int] = [:]
                var fbModel: [Int: String] = [:]
                let fbRC = ScannerSQLite.stepEach(db, sql: "SELECT idx, data FROM gen_metadata") { stmt in
                    guard sqlite3_column_type(stmt, 0) == SQLITE_INTEGER else { return }
                    let idx = Int(sqlite3_column_int64(stmt, 0))
                    let byteCount = Int(sqlite3_column_bytes(stmt, 1))
                    guard byteCount > 0 else { return }
                    let colType = sqlite3_column_type(stmt, 1)
                    let rawPtr: UnsafeRawPointer? = (colType == SQLITE_BLOB)
                        ? sqlite3_column_blob(stmt, 1)
                        : (colType == SQLITE_TEXT ? UnsafeRawPointer(sqlite3_column_text(stmt, 1)) : nil)
                    guard let ptr = rawPtr else { return }
                    let decoded = NativeScannerLogic.decodeGenMetadataRow(
                        UnsafeBufferPointer(start: ptr.assumingMemoryBound(to: UInt8.self), count: byteCount)
                    )
                    let validF2 = decoded.stepIndices.filter { $0 >= 0 }
                    let targets = !validF2.isEmpty ? validF2 : (idx >= 0 ? [idx] : [])
                    for s in targets {
                        if decoded.cacheWrite > (fbCW[s] ?? 0) { fbCW[s] = decoded.cacheWrite }
                        if !decoded.model.isEmpty && fbModel[s] == nil { fbModel[s] = decoded.model }
                    }
                }
                return fbRC == SQLITE_DONE ? (fbCW, fbModel) : nil
            }
            return (cwMap, modelMap)
        } ?? ([:], [:])
    }

    private func loadScanCacheIndex(cachePath: String, gapMinutes: Int, tzStamp: String) -> ScanCacheIndex? {
        guard let st = Self.posixStat(cachePath), st.isRegularFile, st.size > 0 else { return nil }
        let key = ScanCacheMemKey(
            cachePath: cachePath,
            mtimeNs: st.mtimeNs,
            size: st.size,
            gapMinutes: gapMinutes,
            tzStamp: tzStamp
        )
        if let hit = stateLock.withLock({ memScanCacheKey == key ? memScanCacheIndex : nil }) {
            return hit
        }
        let builtOpt: ScanCacheIndex? = autoreleasepool {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: cachePath), options: .alwaysMapped),
                  let decoded = NativeScannerLogic.decodeScanCacheBinary(
                      data,
                      expectedTZStamp: tzStamp,
                      expectedGapMinutes: gapMinutes
                  ) else {
                return nil
            }
            return ScanCacheIndex(files: decoded)
        }
        guard let built = builtOpt else { return nil }
        stateLock.withLock {
            memScanCacheKey = key
            memScanCacheIndex = built
        }
        return built
    }

    private func writeScanCache(
        _ files: [String: NativeParsedFileEntry],
        cachePath: String,
        gapMinutes: Int,
        tzStamp: String
    ) {
        let data = NativeScannerLogic.encodeScanCacheBinary(files: files, tzStamp: tzStamp, gapMinutes: gapMinutes)
        guard !data.isEmpty else { return }
        let url = URL(fileURLWithPath: cachePath)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try data.write(to: url, options: .atomic)
            if let st = Self.posixStat(cachePath) {
                let key = ScanCacheMemKey(
                    cachePath: cachePath,
                    mtimeNs: st.mtimeNs,
                    size: st.size,
                    gapMinutes: gapMinutes,
                    tzStamp: tzStamp
                )
                let built = ScanCacheIndex(files: files)
                stateLock.withLock {
                    memScanCacheKey = key
                    memScanCacheIndex = built
                }
            }
        } catch {
            // Best-effort cache write; scan results remain valid.
        }
    }

    // MARK: - Bounded In-Memory Response Cache (<= 16 entries)

    private func storeRangeResponse(_ report: NativeScanReport, for key: RangeResponseCacheKey) {
        stateLock.withLock {
            if rangeResponseCache[key] == nil {
                while rangeResponseOrder.count >= Self.maxResponseCacheEntries {
                    let oldest = rangeResponseOrder.removeFirst()
                    rangeResponseCache.removeValue(forKey: oldest)
                    rangeCLIBytesCache.removeValue(forKey: oldest)
                }
                rangeResponseOrder.append(key)
            }
            rangeResponseCache[key] = report
        }
    }

    private func storeYearResponse(_ days: [String: DayTimeUsage], for key: YearResponseCacheKey) {
        stateLock.withLock {
            if yearResponseCache[key] == nil {
                while yearResponseOrder.count >= Self.maxResponseCacheEntries {
                    let oldest = yearResponseOrder.removeFirst()
                    yearResponseCache.removeValue(forKey: oldest)
                }
                yearResponseOrder.append(key)
            }
            yearResponseCache[key] = days
        }
    }

    func hasWarmPricingCatalog(cacheDir: String? = nil) -> Bool {
        let dir = resolveCacheDir(cacheDir)
        let pricingPath = Self.joinPath(dir, Self.pricingCacheFileName)
        guard let st = Self.posixStat(pricingPath), st.isRegularFile else { return false }
        let fileKey = PricingFileKey(pricingPath: pricingPath, mtimeNs: st.mtimeNs, size: st.size)
        return stateLock.withLock { memPricingFileKey == fileKey && memPricingCatalog != nil }
    }

    func sharedReadOnlyPricingCatalog(cacheDir: String? = nil) -> NativePricingCatalog {
        let dir = resolveCacheDir(cacheDir)
        let pricingPath = Self.joinPath(dir, Self.pricingCacheFileName)
        if let st = Self.posixStat(pricingPath), st.isRegularFile {
            let fileKey = PricingFileKey(pricingPath: pricingPath, mtimeNs: st.mtimeNs, size: st.size)
            if let hit = stateLock.withLock({ memPricingFileKey == fileKey ? memPricingCatalog : nil }) {
                return hit
            }
        }
        return loadPricing(cacheDir: dir, offline: true, now: Date()).catalog
    }

    // MARK: - LiteLLM Pricing Loader (PricingRefreshMachine + Ephemeral URLSession)

    private func loadPricing(cacheDir: String, offline: Bool, now: Date) -> (catalog: NativePricingCatalog, stamp: PricingStampKey) {
        pricingLock.lock()
        defer { pricingLock.unlock() }

        let effectiveOffline = offline || ProcessInfo.processInfo.environment["AGY_OFFLINE_PRICING"] == "1"
        let pricingPath = Self.joinPath(cacheDir, Self.pricingCacheFileName)
        let backoffPath = Self.joinPath(cacheDir, Self.pricingBackoffFileName)
        let nowEpoch = now.timeIntervalSince1970

        let diskStat = Self.posixStat(pricingPath).flatMap { $0.isRegularFile ? $0 : nil }
        if let st = diskStat,
           (effectiveOffline || (nowEpoch - st.mtimeSec) < NativePricingCatalog.cacheTTLSeconds) {
            let memKey = PricingMemKey(
                pricingPath: pricingPath,
                mtimeNs: st.mtimeNs,
                size: st.size,
                effectiveOffline: effectiveOffline
            )
            let fastHit: NativePricingCatalog? = stateLock.withLock {
                if memPricingKey == memKey, let cat = memPricingCatalog, cat.source == .litellm {
                    return cat
                }
                return nil
            }
            if let hit = fastHit {
                let stamp = PricingStampKey(
                    source: hit.source,
                    pricingPath: pricingPath,
                    mtimeNs: st.mtimeNs,
                    size: st.size,
                    entryCount: hit.litellmEntries.count
                )
                return (hit, stamp)
            }
        }

        // Reuse already-parsed catalog for identical (path, mtimeNs, size) if available before parsing JSON
        var diskCatalog: NativePricingCatalog?
        if let st = diskStat {
            let fileKey = PricingFileKey(pricingPath: pricingPath, mtimeNs: st.mtimeNs, size: st.size)
            diskCatalog = stateLock.withLock {
                memPricingFileKey == fileKey ? memPricingCatalog : nil
            }
            if diskCatalog == nil, let data = try? Data(contentsOf: URL(fileURLWithPath: pricingPath), options: .alwaysMapped) {
                diskCatalog = NativePricingCatalog.parseLiteLLMJSON(data)
            }
        }

        let backoffMtimeEpoch = Self.posixStat(backoffPath).flatMap { $0.isRegularFile ? $0.mtimeSec : nil }

        let evalEffects: [PricingRefreshEffect] = stateLock.withLock {
            if lastPricingCacheDir != cacheDir {
                _ = PricingRefreshMachine.reduce(&pricingState, event: .reset)
                lastPricingCacheDir = cacheDir
            }
            return PricingRefreshMachine.reduce(
                &pricingState,
                event: .evaluate(
                    offline: effectiveOffline,
                    diskCacheMtimeEpoch: diskStat?.mtimeSec,
                    diskCacheValid: diskCatalog != nil,
                    backoffMtimeEpoch: backoffMtimeEpoch,
                    nowEpoch: nowEpoch
                )
            )
        }

        var chosenCatalog: NativePricingCatalog?

        func applyEffect(_ effect: PricingRefreshEffect) {
            switch effect {
            case .removeCorruptCache:
                try? FileManager.default.removeItem(atPath: pricingPath)
                stateLock.withLock {
                    if memPricingFileKey?.pricingPath == pricingPath {
                        memPricingKey = nil
                        memPricingFileKey = nil
                        memPricingCatalog = nil
                    }
                }
            case .clearBackoffMarker:
                try? FileManager.default.removeItem(atPath: backoffPath)
            case .writeBackoffMarker(let ts):
                let url = URL(fileURLWithPath: backoffPath)
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if (try? Data("1".utf8).write(to: url, options: .atomic)) != nil {
                    Self.touchFileMtime(at: backoffPath, epoch: ts)
                }
            case .touchStaleCacheGraceWindow(let newMtimeEpoch):
                Self.touchFileMtime(at: pricingPath, epoch: newMtimeEpoch)
            case .useDiskCache:
                chosenCatalog = diskCatalog ?? .fallback
            case .useFallback:
                chosenCatalog = .fallback
            case .startNetworkFetch(let generation):
                if let fetchedData = Self.fetchLiteLLMDataSync(),
                   let parsedCatalog = NativePricingCatalog.parseLiteLLMJSON(fetchedData) {
                    let url = URL(fileURLWithPath: pricingPath)
                    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let wroteOK = (try? fetchedData.write(to: url, options: .atomic)) != nil
                    let postEffects: [PricingRefreshEffect] = stateLock.withLock {
                        PricingRefreshMachine.reduce(&pricingState, event: .fetchSucceeded(generation: generation, nowEpoch: nowEpoch))
                    }
                    for post in postEffects {
                        if case .clearBackoffMarker = post, !wroteOK { continue }
                        applyEffect(post)
                    }
                    chosenCatalog = parsedCatalog
                } else {
                    let postEffects: [PricingRefreshEffect] = stateLock.withLock {
                        PricingRefreshMachine.reduce(
                            &pricingState,
                            event: .fetchFailed(generation: generation, hadUsableStaleCache: diskCatalog != nil, nowEpoch: nowEpoch)
                        )
                    }
                    for post in postEffects {
                        applyEffect(post)
                    }
                }
            }
        }

        for effect in evalEffects {
            applyEffect(effect)
        }

        let finalCatalog = chosenCatalog ?? diskCatalog ?? .fallback
        if finalCatalog.source == .litellm, let st2 = Self.posixStat(pricingPath), st2.isRegularFile {
            let memKey = PricingMemKey(
                pricingPath: pricingPath,
                mtimeNs: st2.mtimeNs,
                size: st2.size,
                effectiveOffline: effectiveOffline
            )
            let fileKey = PricingFileKey(pricingPath: pricingPath, mtimeNs: st2.mtimeNs, size: st2.size)
            stateLock.withLock {
                memPricingKey = memKey
                memPricingFileKey = fileKey
                memPricingCatalog = finalCatalog
            }
            let stamp = PricingStampKey(
                source: .litellm,
                pricingPath: pricingPath,
                mtimeNs: st2.mtimeNs,
                size: st2.size,
                entryCount: finalCatalog.litellmEntries.count
            )
            return (finalCatalog, stamp)
        }

        stateLock.withLock {
            memPricingKey = nil
            if finalCatalog.source == .fallback {
                memPricingFileKey = nil
                memPricingCatalog = nil
            }
        }
        return (
            finalCatalog,
            finalCatalog.source == .litellm
                ? PricingStampKey(source: .litellm, pricingPath: pricingPath, mtimeNs: 0, size: 0, entryCount: finalCatalog.litellmEntries.count)
                : .fallback
        )
    }

    private static func fetchLiteLLMDataSync() -> Data? {
        guard let url = URL(string: NativePricingCatalog.litellmURLString) else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 5
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpAdditionalHeaders = ["User-Agent": "AGYMonitor/\(appVersion)"]

        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        let sem = DispatchSemaphore(value: 0)
        let boxLock = NSLock()
        var receivedData: Data?

        let task = session.dataTask(with: url) { data, response, error in
            defer { sem.signal() }
            guard error == nil,
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let data = data,
                  !data.isEmpty,
                  data.count <= Self.maxLiteLLMBytes else { return }
            boxLock.withLock { receivedData = data }
        }
        task.resume()

        if sem.wait(timeout: .now() + 6.0) == .timedOut {
            task.cancel()
            return nil
        }
        return boxLock.withLock { receivedData }
    }

    // MARK: - Low-Level POSIX Primitives

    private static func posixStat(_ path: String) -> FileStatInfo? {
        var st = Darwin.stat()
        guard scannerPosixStat(path, &st) == 0 else { return nil }
        let mtimeNs = Int64(st.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(st.st_mtimespec.tv_nsec)
        let mtimeSec = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) * 1e-9
        let birthSec: Double? = (st.st_birthtimespec.tv_sec == 0 && st.st_birthtimespec.tv_nsec == 0)
            ? nil
            : Double(st.st_birthtimespec.tv_sec) + Double(st.st_birthtimespec.tv_nsec) * 1e-9
        return FileStatInfo(
            inode: UInt64(st.st_ino),
            mtimeNs: mtimeNs,
            mtimeSec: mtimeSec,
            birthSec: birthSec,
            size: Int64(st.st_size),
            mode: st.st_mode
        )
    }

    private static func isDirectory(_ path: String) -> Bool {
        posixStat(path)?.isDirectory == true
    }

    private static func hasSQLiteHeader(at path: String) -> Bool {
        let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        var buf = [UInt8](repeating: 0, count: 16)
        let n = Darwin.read(fd, &buf, 16)
        return n == 16 && buf == sqliteHeader
    }

    @discardableResult
    private static func forEachDirEntry(at dirPath: String, _ body: (String, UInt8) -> Void) -> Bool {
        guard let dir = Darwin.opendir(dirPath) else { return false }
        defer { Darwin.closedir(dir) }
        while let entryPtr = Darwin.readdir(dir) {
            let dType = entryPtr.pointee.d_type
            let nameLen = Int(entryPtr.pointee.d_namlen)
            guard nameLen > 0 else { continue }
            let name: String = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: UInt8.self, capacity: nameLen) { buf in
                    if nameLen == 1 && buf[0] == 0x2E { return "" }
                    if nameLen == 2 && buf[0] == 0x2E && buf[1] == 0x2E { return "" }
                    return String(decoding: UnsafeBufferPointer(start: buf, count: nameLen), as: UTF8.self)
                }
            }
            if !name.isEmpty {
                body(name, dType)
            }
        }
        return true
    }

    private static func touchFileMtime(at path: String, epoch: Double) {
        guard epoch.isFinite, epoch >= 0 else { return }
        let sec = Int(floor(epoch))
        let nsec = max(0, min(999_999_999, Int((epoch - Double(sec)) * 1_000_000_000.0)))
        var ts = [timespec(tv_sec: sec, tv_nsec: nsec), timespec(tv_sec: sec, tv_nsec: nsec)]
        _ = Darwin.utimensat(AT_FDCWD, path, &ts, 0)
    }
}
