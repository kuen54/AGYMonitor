import Darwin
import Foundation
import SQLite3

private func scannerPosixStat(_ path: String, _ out: inout Darwin.stat) -> Int32 { stat(path, &out) }

// MARK: - Self-Contained Read-Only SQLite Helper (Zero AppKit / ProcessRunner Coupling)

private enum ScannerSQLite {
    enum ReadOnlyAttempt<T> {
        case ok(T)
        case retryNextURI
        case abortIOError
    }

    static func withReadOnlyOutcome<T>(at path: String, _ body: (OpaquePointer) -> ReadOnlyAttempt<T>) -> T? {
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        for (idx, uri) in AGYLocator.sqliteReadOnlyURIs(forPath: path).enumerated() {
            var db: OpaquePointer?
            if sqlite3_open_v2(uri, &db, flags, nil) == SQLITE_OK, let opened = db {
                if idx == 0 { sqlite3_busy_timeout(opened, 200) }
                _ = sqlite3_exec(opened, "PRAGMA cache_size = -256; PRAGMA temp_store = MEMORY; PRAGMA mmap_size = 0;", nil, nil, nil)
                let attempt = body(opened)
                sqlite3_close_v2(opened)
                switch attempt {
                case .ok(let valid):
                    return valid
                case .retryNextURI:
                    continue
                case .abortIOError:
                    return nil
                }
            } else if let opened = db {
                sqlite3_close_v2(opened)
            }
        }
        return nil
    }

    static func withReadOnly<T>(at path: String, _ body: (OpaquePointer) -> T?) -> T? {
        withReadOnlyOutcome(at: path) { db in
            if let valid = body(db) { return .ok(valid) }
            return .retryNextURI
        }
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

// MARK: - Zero-Python Native Usage Scanner Shell (mmap + POSIX dir/stat + Read-Only SQLite + v4 Cache)

final class NativeUsageScanner: @unchecked Sendable {
    static let shared = NativeUsageScanner()
    static let scanCacheFileName = "scan-cache-v4.bin"
    private static let legacyV3ScanCacheFileName = "scan-cache-v3.bin"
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

    /// Test-only hook for injecting `sqlite3_blob_read` return codes on >32 KiB streaming rows (`nil` in production).
    /// Parameters: `(blobHandle, dst, byteCount, offset, windowIndex)` -> SQLite return code (e.g. `SQLITE_OK`, `SQLITE_IOERR`).
    var sqliteBlobReadHook: ((_ blob: OpaquePointer, _ dst: UnsafeMutableRawPointer, _ length: Int32, _ offset: Int32, _ windowIndex: Int) -> Int32)?

    // MARK: - Internal Memoization & State (Protected by Locks)

    private struct SurfaceRoot {
        let name: String
        let brainDir: String
        let conversationsDir: String?
    }

    private struct FileStatInfo {
        let dev: dev_t
        let inode: UInt64
        let mtimeNs: Int64
        let mtimeSec: Double
        let ctimeNs: Int64
        let birthSec: Double?
        let size: Int64
        let mode: mode_t
        let uid: uid_t
        let gid: gid_t
        let flags: UInt32

        var isRegularFile: Bool { (mode & S_IFMT) == S_IFREG }
        var isDirectory: Bool { (mode & S_IFMT) == S_IFDIR }

        var readableStamp: ReadableStatStamp {
            ReadableStatStamp(
                dev: dev,
                ctimeNs: ctimeNs,
                mode: mode & 0o7777,
                uid: uid,
                gid: gid,
                flags: flags
            )
        }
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
        let pathOffset: Int
        let pathLen: Int
        let pathHash: UInt64
        let convIdHash: UInt64
        let entry: NativeParsedFileEntry
    }

    private final class ScanCacheIndex {
        let files: [String: NativeParsedFileEntry]
        let pathBytes: [UInt8]
        let slots: [ScanCacheSlot]
        let byInode: [UInt64: Int]
        let byInodeOverflow: [UInt64: [Int]]
        let byPathHash: [UInt64: Int]
        let byPathHashOverflow: [UInt64: [Int]]
        private var lazyByPath: [String: Int]? = nil
        private var lazyFirstTsEpoch: [Int: Int] = [:]
        private let lazyLock = NSLock()

        init(files: [String: NativeParsedFileEntry]) {
            self.files = files
            var flatPaths: [UInt8] = []
            flatPaths.reserveCapacity(files.count &* 112)
            var slotArr: [ScanCacheSlot] = []
            slotArr.reserveCapacity(files.count)
            var inodeMap: [UInt64: Int] = [:]
            inodeMap.reserveCapacity(files.count)
            var inodeOv: [UInt64: [Int]] = [:]
            var pathHashMap: [UInt64: Int] = [:]
            var pathHashOv: [UInt64: [Int]] = [:]

            for (path, entry) in files {
                let idx = slotArr.count
                let off = flatPaths.count
                let pHash: UInt64 = AppDate.withReadOnlyUTF8(path) { buf in
                    flatPaths.append(contentsOf: buf)
                    return NativeUsageScanner.fnv1a64(buf)
                }
                let cHash: UInt64 = AppDate.withReadOnlyUTF8(entry.convId) { NativeUsageScanner.fastHash64($0) }
                let len = flatPaths.count &- off
                slotArr.append(ScanCacheSlot(path: path, pathOffset: off, pathLen: len, pathHash: pHash, convIdHash: cHash, entry: entry))
                if entry.inode != 0 {
                    if let prev = inodeMap[entry.inode] {
                        if inodeOv[entry.inode] == nil { inodeOv[entry.inode] = [prev, idx] }
                        else { inodeOv[entry.inode]!.append(idx) }
                    } else {
                        inodeMap[entry.inode] = idx
                    }
                } else {
                    if let prev = pathHashMap[pHash] {
                        if pathHashOv[pHash] == nil { pathHashOv[pHash] = [prev, idx] }
                        else { pathHashOv[pHash]!.append(idx) }
                    } else {
                        pathHashMap[pHash] = idx
                    }
                }
            }
            self.pathBytes = flatPaths
            self.slots = slotArr
            self.byInode = inodeMap
            self.byInodeOverflow = inodeOv
            self.byPathHash = pathHashMap
            self.byPathHashOverflow = pathHashOv
        }

        func firstTsUTCEpoch(forSlot sIdx: Int) -> Int? {
            lazyLock.lock()
            if let cached = lazyFirstTsEpoch[sIdx] {
                lazyLock.unlock()
                return cached == Int.min ? nil : cached
            }
            lazyLock.unlock()
            let parsed = slots[sIdx].entry.firstTs.flatMap { NativeScannerLogic.parseISOTimestamp($0)?.epochSec }
            lazyLock.lock()
            lazyFirstTsEpoch[sIdx] = parsed ?? Int.min
            lazyLock.unlock()
            return parsed
        }

        func lookupByPath(_ path: String) -> Int? {
            lazyLock.lock()
            defer { lazyLock.unlock() }
            if let map = lazyByPath {
                return map[path]
            }
            var map: [String: Int] = [:]
            map.reserveCapacity(slots.count)
            for (i, s) in slots.enumerated() {
                map[s.path] = i
            }
            lazyByPath = map
            return map[path]
        }
    }

    private struct DiscoveredItem {
        let file: NativeDiscoveredFile
        let cacheHitSlotIdx: Int?
        let dbAccessFailed: Bool
    }

    private struct DiscoveryResult {
        let items: [DiscoveredItem]
        let allCacheHits: Bool
        let staleKeys: [String]
        let skippedEncryptedPB: Int
        let fsSig: FSSig
        let failedDirectoryCount: Int
        let failedFileCount: Int
    }

    private static func buildScanDiagnostics(
        discoveredItems: Int,
        failedResolveFiles: Int,
        failedDiscoveryFiles: Int,
        failedDirs: Int,
        missingDateRanges: [String] = []
    ) -> SourceScanDiagnostics {
        let totalFailedFiles = max(0, failedResolveFiles) &+ max(0, failedDiscoveryFiles)
        let clampedDirs = max(0, failedDirs)
        let readable = max(0, discoveredItems &- max(0, failedResolveFiles))
        let discoveredTotal = discoveredItems &+ max(0, failedDiscoveryFiles)
        if totalFailedFiles == 0 && clampedDirs == 0 && missingDateRanges.isEmpty {
            return SourceScanDiagnostics(
                status: .complete,
                discoveredFileCount: discoveredTotal,
                readableFileCount: readable,
                failedFileCount: 0,
                failedDirectoryCount: 0,
                missingDateRanges: []
            )
        }
        if readable == 0 && (totalFailedFiles > 0 || clampedDirs > 0) {
            return SourceScanDiagnostics(
                status: .failed,
                discoveredFileCount: discoveredTotal,
                readableFileCount: 0,
                failedFileCount: totalFailedFiles,
                failedDirectoryCount: clampedDirs,
                missingDateRanges: missingDateRanges
            )
        }
        return SourceScanDiagnostics(
            status: .partial,
            discoveredFileCount: discoveredTotal,
            readableFileCount: readable,
            failedFileCount: totalFailedFiles,
            failedDirectoryCount: clampedDirs,
            missingDateRanges: missingDateRanges
        )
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
    private let attrBulkBufLock = NSLock()
    private var attrBulkScratchPtr: UnsafeMutableRawPointer? = nil
    private static let attrBulkScratchBytes = 196_608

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

    private struct DevInodeKey: Hashable {
        let dev: dev_t
        let inode: UInt64
    }

    private struct ReadableStatStamp: Equatable {
        let dev: dev_t
        let ctimeNs: Int64
        let mode: mode_t
        let uid: uid_t
        let gid: gid_t
        let flags: UInt32
    }

    private var rangeResponseCache: [RangeResponseCacheKey: NativeScanReport] = [:]
    private var rangeCLIBytesCache: [RangeResponseCacheKey: Data] = [:]
    private var rangeResponseOrder: [RangeResponseCacheKey] = []
    private var yearResponseCache: [YearResponseCacheKey: [String: DayTimeUsage]] = [:]
    private var yearResponseOrder: [YearResponseCacheKey] = []
    private var memConvSnapshotCreds: (euid: uid_t, egid: gid_t)?
    private var memConvSnapshots: [String: (sigLo: UInt64, sigHi: UInt64, count: Int, snap: ConversationsDirSnapshot)] = [:]
    private var memBrainListings: [String: BrainDirListing] = [:]
    private var memReadableCreds: (euid: uid_t, egid: gid_t)?
    private var memReadableInodes: [DevInodeKey: ReadableStatStamp] = [:]

    init(homeDir: String = NSHomeDirectory()) {
        self.homeDir = Self.stripTrailingSlash(homeDir)
    }

    deinit {
        if let ptr = attrBulkScratchPtr {
            ptr.deallocate()
        }
    }

    /// Releases transient in-memory scan/pricing/workspace caches when the app sits idle in the background.
    /// Disk caches (`scan-cache-v4.bin`, `workspace-cache-v3.bin`, `litellm_pricing.json`) remain intact for ~1.5ms reload.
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
            memConvSnapshotCreds = nil
            memConvSnapshots.removeAll(keepingCapacity: false)
            memBrainListings.removeAll(keepingCapacity: false)
            memReadableCreds = nil
            memReadableInodes.removeAll(keepingCapacity: false)
        }
        pricingLock.withLock {
            memPricingKey = nil
            memPricingFileKey = nil
            memPricingCatalog = nil
        }
        attrBulkBufLock.withLock {
            if let ptr = attrBulkScratchPtr {
                ptr.deallocate()
                attrBulkScratchPtr = nil
            }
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

    func scanRangeOutcome(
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
    ) -> (report: NativeScanReport?, diagnostics: SourceScanDiagnostics) {
        guard let core = scanRangeCore(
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
        ) else {
            return (nil, .failedAll(missingDateRanges: [rangeSpec]))
        }
        return core.diagnostics.isFailed ? (nil, core.diagnostics) : (core.report, core.diagnostics)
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
    ) -> (report: NativeScanReport, diagnostics: SourceScanDiagnostics, respKey: RangeResponseCacheKey, eligibleForRespCache: Bool)? {
        guard gapMinutes >= 1 else { return nil }
        let tz = resolveTimeZone(timeZone)
        guard let range = NativeScannerLogic.resolveRangeSpec(rangeSpec, now: now, timeZone: tz) else { return nil }

        let resolvedCacheDir = resolveCacheDir(cacheDir)
        let scanCachePath = Self.joinPath(resolvedCacheDir, Self.scanCacheFileName)
        let tzStamp = NativeScannerLogic.timeZoneStamp(for: tz)

        let needColdCacheLoad = useCache && stateLock.withLock {
            memScanCacheKey?.cachePath != scanCachePath
                || memScanCacheKey?.gapMinutes != gapMinutes
                || memScanCacheKey?.tzStamp != tzStamp
                || memScanCacheIndex == nil
        }

        var asyncCacheIndex: ScanCacheIndex? = nil
        let cacheGroup: DispatchGroup? = needColdCacheLoad ? DispatchGroup() : nil
        if let cg = cacheGroup {
            cg.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                asyncCacheIndex = self.loadScanCacheIndex(cachePath: scanCachePath, gapMinutes: gapMinutes, tzStamp: tzStamp)
                cg.leave()
            }
        }

        let (pricing, pricingStamp) = loadPricing(cacheDir: resolvedCacheDir, offline: offline, now: now)
        let (surfaces, rootFailedDirs) = resolveSurfaceRoots(dataDirs: dataDirs)
        let (wsMap, wsSig) = loadWorkspaceMapWithSig(dataDirs: dataDirs, cacheDir: useCache ? resolvedCacheDir : nil)

        var prefetchedConvOutcomes: [String: (snapshot: ConversationsDirSnapshot, failedDirectoryCount: Int)]? = nil
        if cacheGroup != nil {
            var map: [String: (snapshot: ConversationsDirSnapshot, failedDirectoryCount: Int)] = [:]
            for s in surfaces {
                if let croot = s.conversationsDir, map[croot] == nil {
                    map[croot] = loadConversationsDirSnapshot(croot)
                }
            }
            prefetchedConvOutcomes = map
        }

        let normProject = CoreKit.nonEmpty(projectFilter)
        let projLower = normProject?.lowercased() ?? ""

        let cacheIndex: ScanCacheIndex?
        if let cg = cacheGroup {
            cg.wait()
            cacheIndex = asyncCacheIndex
        } else {
            cacheIndex = useCache
                ? loadScanCacheIndex(cachePath: scanCachePath, gapMinutes: gapMinutes, tzStamp: tzStamp)
                : nil
        }

        let discovery = discoverFiles(
            surfaces: surfaces,
            startEpoch: range.startEpoch,
            endEpoch: range.endEpoch,
            endUTCEpoch: range.endUTCEpoch,
            workspaceMap: wsMap,
            projectFilterLower: projLower,
            useCache: useCache,
            cacheIndex: cacheIndex,
            hasCustomDataDirs: dataDirs != nil,
            prefetchedConvOutcomes: prefetchedConvOutcomes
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

        let totalFailedDirs = rootFailedDirs &+ discovery.failedDirectoryCount
        if useCache && allCacheHits && staleKeys.isEmpty && totalFailedDirs == 0 && discovery.failedFileCount == 0 {
            if let hit = stateLock.withLock({ rangeResponseCache[respKey] }), hit.diagnostics.filesFailed == 0 {
                let diag = Self.buildScanDiagnostics(
                    discoveredItems: discovery.items.count,
                    failedResolveFiles: 0,
                    failedDiscoveryFiles: 0,
                    failedDirs: 0
                )
                return (hit, diag, respKey, true)
            }
        }

        var cacheFiles = cacheIndex?.files ?? [:]
        let resolved = resolveEntries(
            discovery.items,
            workspaceMap: wsMap,
            cacheIndex: cacheIndex,
            useCache: useCache,
            cacheFiles: &cacheFiles,
            staleKeys: staleKeys,
            scanCachePath: scanCachePath,
            gapMinutes: gapMinutes,
            tzStamp: tzStamp,
            timeZone: tz
        )

        let totalFailedFiles = discovery.failedFileCount &+ resolved.filesFailed
        let diagnostics = Self.buildScanDiagnostics(
            discoveredItems: discovery.items.count,
            failedResolveFiles: resolved.filesFailed,
            failedDiscoveryFiles: discovery.failedFileCount,
            failedDirs: totalFailedDirs,
            missingDateRanges: (totalFailedFiles > 0 || totalFailedDirs > 0) ? [rangeSpec] : []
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
            filesFailed: totalFailedFiles,
            cacheActive: useCache,
            timeZone: tz
        )

        let eligible = useCache && allCacheHits && resolved.cachePruned == 0 && diagnostics.isComplete
        if eligible {
            storeRangeResponse(report, for: respKey)
        }
        return (report, diagnostics, respKey, eligible)
    }

    func scanYearTimeOutcome(
        year: Int,
        dataDirs: [String]? = nil,
        cacheDir: String? = nil,
        projectFilter: String? = nil,
        useCache: Bool = true,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        timeZone: TimeZone? = nil
    ) -> (year: Int, gapMinutes: Int, days: [String: DayTimeUsage], diagnostics: SourceScanDiagnostics)? {
        guard gapMinutes >= 1, (1970...9998).contains(year) else { return nil }
        let tz = resolveTimeZone(timeZone)
        let spec = String(format: "%04d-01-01:%04d-12-31", year, year)
        guard let range = NativeScannerLogic.resolveRangeSpec(spec, now: Date(), timeZone: tz) else { return nil }

        let resolvedCacheDir = resolveCacheDir(cacheDir)
        let scanCachePath = Self.joinPath(resolvedCacheDir, Self.scanCacheFileName)
        let tzStamp = NativeScannerLogic.timeZoneStamp(for: tz)
        let (surfaces, rootFailedDirs) = resolveSurfaceRoots(dataDirs: dataDirs)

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

        let totalFailedDirs = rootFailedDirs &+ discovery.failedDirectoryCount
        if useCache && allCacheHits && staleKeys.isEmpty && totalFailedDirs == 0 && discovery.failedFileCount == 0 {
            if let hit = stateLock.withLock({ yearResponseCache[respKey] }) {
                let diag = Self.buildScanDiagnostics(
                    discoveredItems: discovery.items.count,
                    failedResolveFiles: 0,
                    failedDiscoveryFiles: 0,
                    failedDirs: 0
                )
                return (year: year, gapMinutes: gapMinutes, days: hit, diagnostics: diag)
            }
        }

        var cacheFiles = cacheIndex?.files ?? [:]
        let resolved = resolveEntries(
            discovery.items,
            workspaceMap: wsMap,
            cacheIndex: cacheIndex,
            useCache: useCache,
            cacheFiles: &cacheFiles,
            staleKeys: staleKeys,
            scanCachePath: scanCachePath,
            gapMinutes: gapMinutes,
            tzStamp: tzStamp,
            timeZone: tz
        )

        let totalFailedFiles = discovery.failedFileCount &+ resolved.filesFailed
        let diagnostics = Self.buildScanDiagnostics(
            discoveredItems: discovery.items.count,
            failedResolveFiles: resolved.filesFailed,
            failedDiscoveryFiles: discovery.failedFileCount,
            failedDirs: totalFailedDirs,
            missingDateRanges: (totalFailedFiles > 0 || totalFailedDirs > 0) ? ["\(year)"] : []
        )
        if diagnostics.isFailed {
            return (year: year, gapMinutes: gapMinutes, days: [:], diagnostics: diagnostics)
        }

        let days = NativeScannerLogic.aggregateYearTimeIntervals(
            entries: resolved.entries,
            year: year,
            gapMinutes: gapMinutes,
            timeZone: tz
        )

        if useCache && allCacheHits && resolved.cachePruned == 0 && diagnostics.isComplete {
            storeYearResponse(days, for: respKey)
        }
        return (year: year, gapMinutes: gapMinutes, days: days, diagnostics: diagnostics)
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
        guard let out = scanYearTimeOutcome(
            year: year,
            dataDirs: dataDirs,
            cacheDir: cacheDir,
            projectFilter: projectFilter,
            useCache: useCache,
            gapMinutes: gapMinutes,
            timeZone: timeZone
        ), !out.diagnostics.isFailed else { return nil }
        return (year: out.year, gapMinutes: out.gapMinutes, days: out.days)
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

    private func resolveSurfaceRoots(dataDirs: [String]?) -> (roots: [SurfaceRoot], failedDirectoryCount: Int) {
        var roots: [SurfaceRoot] = []
        var seen = Set<String>()
        var failedDirCount = 0

        func checkDir(_ path: String) -> Bool {
            switch Self.posixStatOutcome(path) {
            case .entry(let info):
                return info.isDirectory
            case .absent:
                return false
            case .error:
                failedDirCount &+= 1
                return false
            }
        }

        func add(_ label: String, _ brainDir: String, _ convDir: String?) {
            guard checkDir(brainDir) else { return }
            let real = Self.realPath(of: brainDir)
            if seen.insert(real).inserted {
                let validConv = convDir.flatMap { checkDir($0) ? Self.stripTrailingSlash($0) : nil }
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
            return (roots, failedDirCount)
        }

        for rawDir in eff {
            let d = Self.stripTrailingSlash(expandPath(rawDir))
            guard checkDir(d) else { continue }
            var matched = false
            for surface in AGYSurface.allCases {
                let sn = surface.rawValue
                let sub = Self.joinPath(d, sn)
                let subBrain = Self.joinPath(sub, "brain")
                let subConv = Self.joinPath(sub, "conversations")
                let hasSubBrain = checkDir(subBrain)
                let hasSubConv = checkDir(subConv)
                if hasSubBrain || hasSubConv {
                    matched = true
                    if hasSubBrain {
                        let real = Self.realPath(of: subBrain)
                        if seen.insert(real).inserted {
                            roots.append(SurfaceRoot(name: sn, brainDir: Self.stripTrailingSlash(subBrain), conversationsDir: hasSubConv ? Self.stripTrailingSlash(subConv) : nil))
                        }
                    }
                }
            }
            if !matched {
                let dBrain = Self.joinPath(d, "brain")
                let name = Self.pathName(d)
                if checkDir(dBrain) {
                    let real = Self.realPath(of: dBrain)
                    if seen.insert(real).inserted {
                        let convPath = Self.joinPath(d, "conversations")
                        let validConv = checkDir(convPath) ? Self.stripTrailingSlash(convPath) : nil
                        roots.append(SurfaceRoot(name: name.isEmpty ? "custom" : name, brainDir: Self.stripTrailingSlash(dBrain), conversationsDir: validConv))
                    }
                } else {
                    let parent = Self.pathParent(d)
                    let parentName = Self.pathName(parent)
                    let label = (name == "brain" && !parentName.isEmpty)
                        ? parentName
                        : (name.isEmpty ? "custom" : name)
                    let conv = (name == "brain") ? Self.joinPath(parent, "conversations") : nil
                    let real = Self.realPath(of: d)
                    if seen.insert(real).inserted {
                        let validConv = conv.flatMap { checkDir($0) ? Self.stripTrailingSlash($0) : nil }
                        roots.append(SurfaceRoot(name: label, brainDir: Self.stripTrailingSlash(d), conversationsDir: validConv))
                    }
                }
            }
        }
        return (roots, failedDirCount)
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
    private static func fastHash64(_ bytes: UnsafeBufferPointer<UInt8>) -> UInt64 {
        let count = bytes.count
        guard let base = bytes.baseAddress, count > 0 else { return 0x9E37_79B9_7F4A_7C15 }
        let raw = UnsafeRawPointer(base)
        var h: UInt64 = 0x9E37_79B9_7F4A_7C15 ^ UInt64(bitPattern: Int64(count))
        var i = 0
        while i &+ 8 <= count {
            let w = raw.advanced(by: i).loadUnaligned(as: UInt64.self)
            h = (h ^ w) &* 0xBF58_476D_1CE4_E5B9
            h ^= h >> 31
            i &+= 8
        }
        if i < count {
            var tail: UInt64 = 0
            var sh: UInt64 = 0
            while i < count {
                tail |= UInt64(base[i]) << sh
                sh &+= 8
                i &+= 1
            }
            h = (h ^ tail) &* 0x94D0_49BB_1331_11EB
            h ^= h >> 31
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

    private struct ConvFileEntry {
        let stem: String
        let stemOffset: Int
        let stemLen: Int
        let mtimeNs: Int64
        let size: Int64
        /// 0 = unreadable (`R_OK` denied), 1 = readable (`R_OK` granted), 2 = unknown (must probe via `readableSnapshot` + `access`).
        let readableState: UInt8
    }

    private struct ConversationsDirSnapshot {
        var stemsBuf: [UInt8] = []
        var dbMap: [String: ConvFileEntry] = [:]
        var dbByHash: [UInt64: ConvFileEntry] = [:]
        var dbHashCollisions: Set<UInt64> = []
        var walMap: [String: ConvFileEntry] = [:]
        var walByHash: [UInt64: ConvFileEntry] = [:]
        var walHashCollisions: Set<UInt64> = []
        var pbStems: [String] = []
        var pbSet: Set<String> = []
        var pbByHash: [UInt64: (offset: Int, len: Int)] = [:]
        var pbHashCollisions: Set<UInt64> = []
        var pbStemHashes: Set<UInt64> = []
        var dbStatFailedStems: Set<String> = []
        var walStatFailedStems: Set<String> = []
    }

    private func loadConversationsDirSnapshot(_ croot: String) -> (snapshot: ConversationsDirSnapshot, failedDirectoryCount: Int) {
        let curEuid = Darwin.geteuid()
        let curEgid = Darwin.getegid()
        let fd = Darwin.open(croot, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        if fd < 0 {
            let err = errno
            if err == ENOENT || err == ENOTDIR {
                return (ConversationsDirSnapshot(), 0)
            }
            return (ConversationsDirSnapshot(), 1)
        }
        if fd >= 0 {
            defer { Darwin.close(fd) }
            var al = attrlist()
            al.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
            al.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
                | attrgroup_t(ATTR_CMN_NAME)
                | attrgroup_t(ATTR_CMN_OBJTYPE)
                | attrgroup_t(ATTR_CMN_MODTIME)
                | attrgroup_t(ATTR_CMN_USERACCESS)
            al.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH)

            struct RawEntry {
                let kind: UInt8 // 1=db, 2=wal, 3=pb
                let stemOffset: Int
                let stemLen: Int
                let mtimeNs: Int64
                let fsize: Int64
                let stemHash: UInt64
                let readableState: UInt8
            }

            let warmCached: (sigLo: UInt64, sigHi: UInt64, count: Int, snap: ConversationsDirSnapshot)? = stateLock.withLock {
                if let creds = memConvSnapshotCreds, creds.euid == curEuid, creds.egid == curEgid {
                    return memConvSnapshots[croot]
                }
                memConvSnapshotCreds = (curEuid, curEgid)
                memConvSnapshots.removeAll(keepingCapacity: true)
                return nil
            }
            let hasWarmSnapshot = warmCached != nil

            var bulkFailed = false
            var sigLo: UInt64 = 0
            var sigHi: UInt64 = 0
            var fastCount = 0
            var warmMatches = hasWarmSnapshot
            var seenDBCount = 0
            var seenWALCount = 0
            var seenPBCount = 0
            var sawStatFailedOrSymlink = false
            var rawEntries: [RawEntry] = []
            var stemsBuf: [UInt8] = []
            var dbStatFailedStems = Set<String>()
            var walStatFailedStems = Set<String>()
            if !hasWarmSnapshot {
                rawEntries.reserveCapacity(512)
                stemsBuf.reserveCapacity(16_384)
            }

            func scanAttrList(collectEntries: Bool, into fdUse: Int32) {
                bulkFailed = false
                sigLo = 0
                sigHi = 0
                fastCount = 0
                warmMatches = !collectEntries && (warmCached != nil)
                seenDBCount = 0
                seenWALCount = 0
                seenPBCount = 0
                sawStatFailedOrSymlink = false
                if collectEntries {
                    rawEntries.removeAll(keepingCapacity: true)
                    stemsBuf.removeAll(keepingCapacity: true)
                    dbStatFailedStems.removeAll(keepingCapacity: false)
                    walStatFailedStems.removeAll(keepingCapacity: false)
                }
                let warmSnap = warmCached?.snap
                let runWithBuf: (UnsafeMutableRawPointer, Int) -> Void = { base, bufLen in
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
                            var nameCPtr: UnsafePointer<CChar>? = nil
                            var nameLen = 0
                            if (ret.commonattr & attrgroup_t(ATTR_CMN_NAME)) != 0 {
                                let ref = cur.loadUnaligned(as: attrreference_t.self)
                                let cPtr = cur.advanced(by: Int(ref.attr_dataoffset)).assumingMemoryBound(to: CChar.self)
                                var rawAttrLen = Int(ref.attr_length)
                                if rawAttrLen > 0 {
                                    while rawAttrLen > 0 && cPtr[rawAttrLen &- 1] == 0 {
                                        rawAttrLen &-= 1
                                    }
                                    nameLen = rawAttrLen
                                } else {
                                    nameLen = Int(strlen(cPtr))
                                }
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
                            var hasUserAccess = false
                            var userAccess: UInt32 = 0
                            if (ret.commonattr & attrgroup_t(ATTR_CMN_USERACCESS)) != 0 {
                                userAccess = cur.loadUnaligned(as: UInt32.self)
                                hasUserAccess = true
                                cur = cur.advanced(by: MemoryLayout<UInt32>.size)
                            }
                            var fsize: Int64 = 0
                            if (ret.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH)) != 0 {
                                fsize = cur.loadUnaligned(as: off_t.self)
                            }

                            if let nb = namePtr, nameLen > 3 {
                                var kind: UInt8 = 0
                                var sLen = 0
                                var entryMtimeNs = mtimeNs
                                var entrySize = fsize
                                var readableState: UInt8 = hasUserAccess ? (((userAccess & UInt32(R_OK)) != 0) ? 1 : 0) : 2

                                if nb[nameLen &- 3] == 0x2E && nb[nameLen &- 2] == 0x64 && nb[nameLen &- 1] == 0x62 {
                                    if objType == fsobj_type_t(VREG.rawValue) {
                                        kind = 1
                                        sLen = nameLen &- 3
                                    } else if objType == fsobj_type_t(VLNK.rawValue), let cp = nameCPtr {
                                        sawStatFailedOrSymlink = true
                                        warmMatches = false
                                        var lnkSt = Darwin.stat()
                                        if Darwin.fstatat(fdUse, cp, &lnkSt, 0) == 0 {
                                            if (lnkSt.st_mode & S_IFMT) == S_IFREG {
                                                kind = 1
                                                sLen = nameLen &- 3
                                                entryMtimeNs = Int64(lnkSt.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(lnkSt.st_mtimespec.tv_nsec)
                                                entrySize = Int64(lnkSt.st_size)
                                                readableState = (Darwin.faccessat(fdUse, cp, R_OK, 0) == 0) ? 1 : 0
                                            }
                                        } else {
                                            let err = errno
                                            if err != ENOENT && err != ENOTDIR && err != ELOOP && collectEntries {
                                                let stem = String(decoding: UnsafeBufferPointer(start: nb, count: nameLen &- 3), as: UTF8.self)
                                                dbStatFailedStems.insert(stem)
                                            }
                                        }
                                    }
                                } else if nameLen > 7,
                                          nb[nameLen &- 7] == 0x2E && nb[nameLen &- 6] == 0x64 && nb[nameLen &- 5] == 0x62
                                              && nb[nameLen &- 4] == 0x2D && nb[nameLen &- 3] == 0x77 && nb[nameLen &- 2] == 0x61 && nb[nameLen &- 1] == 0x6C {
                                    if objType == fsobj_type_t(VLNK.rawValue), let cp = nameCPtr {
                                        sawStatFailedOrSymlink = true
                                        warmMatches = false
                                        var lnkSt = Darwin.stat()
                                        if Darwin.fstatat(fdUse, cp, &lnkSt, 0) == 0 {
                                            kind = 2
                                            sLen = nameLen &- 7
                                            entryMtimeNs = Int64(lnkSt.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(lnkSt.st_mtimespec.tv_nsec)
                                            entrySize = Int64(lnkSt.st_size)
                                            readableState = (Darwin.faccessat(fdUse, cp, R_OK, 0) == 0) ? 1 : 0
                                        } else {
                                            let err = errno
                                            if err != ENOENT && err != ENOTDIR && err != ELOOP && collectEntries {
                                                let stem = String(decoding: UnsafeBufferPointer(start: nb, count: nameLen &- 7), as: UTF8.self)
                                                walStatFailedStems.insert(stem)
                                            }
                                        }
                                    } else {
                                        kind = 2
                                        sLen = nameLen &- 7
                                    }
                                } else if nb[nameLen &- 3] == 0x2E && nb[nameLen &- 2] == 0x70 && nb[nameLen &- 1] == 0x62 {
                                    kind = 3
                                    sLen = nameLen &- 3
                                    readableState = 1
                                }

                                if kind != 0 {
                                    let sBuf = UnsafeBufferPointer(start: nb, count: sLen)
                                    let sh = (kind == 3) ? Self.fnv1a64(sBuf) : Self.fastHash64(sBuf)
                                    let sh2 = (kind == 3) ? Self.fastHash64(sBuf) : Self.fnv1a64(sBuf)
                                    let h1 = sh ^ (UInt64(kind) &* 0x9E37_79B9_7F4A_7C15) ^ UInt64(bitPattern: entryMtimeNs) ^ (UInt64(readableState) &* 0x517C_C1B7_2722_0A95)
                                    let h2 = (sh2 &* 0xBF58_476D_1CE4_E5B9) ^ UInt64(bitPattern: entrySize) ^ (UInt64(sLen) &* 0x94D0_49BB_1331_11EB)
                                    sigLo = sigLo &+ h1
                                    sigHi ^= h2
                                    fastCount &+= 1

                                    // Exact byte-level stem + metadata verification against cached snapshot (P1-1 + P1-3).
                                    if !collectEntries && warmMatches, let ws = warmSnap {
                                        if kind == 1 {
                                            seenDBCount &+= 1
                                            if !ws.dbHashCollisions.contains(sh) {
                                                if let e = ws.dbByHash[sh],
                                                   e.stemLen == sLen,
                                                   e.mtimeNs == entryMtimeNs,
                                                   e.size == entrySize,
                                                   e.readableState == readableState,
                                                   ws.stemsBuf.withUnsafeBufferPointer({ sb in
                                                       guard let sbBase = sb.baseAddress else { return false }
                                                       return memcmp(sbBase.advanced(by: e.stemOffset), nb, sLen) == 0
                                                   }) {
                                                    // Exact match
                                                } else {
                                                    warmMatches = false
                                                }
                                            } else {
                                                let stemStr = String(decoding: sBuf, as: UTF8.self)
                                                if let e = ws.dbMap[stemStr],
                                                   e.mtimeNs == entryMtimeNs,
                                                   e.size == entrySize,
                                                   e.readableState == readableState {
                                                    // Exact match
                                                } else {
                                                    warmMatches = false
                                                }
                                            }
                                        } else if kind == 2 {
                                            seenWALCount &+= 1
                                            if !ws.walHashCollisions.contains(sh) {
                                                if let e = ws.walByHash[sh],
                                                   e.stemLen == sLen,
                                                   e.mtimeNs == entryMtimeNs,
                                                   e.size == entrySize,
                                                   e.readableState == readableState,
                                                   ws.stemsBuf.withUnsafeBufferPointer({ sb in
                                                       guard let sbBase = sb.baseAddress else { return false }
                                                       return memcmp(sbBase.advanced(by: e.stemOffset), nb, sLen) == 0
                                                   }) {
                                                    // Exact match
                                                } else {
                                                    warmMatches = false
                                                }
                                            } else {
                                                let stemStr = String(decoding: sBuf, as: UTF8.self)
                                                if let e = ws.walMap[stemStr],
                                                   e.mtimeNs == entryMtimeNs,
                                                   e.size == entrySize,
                                                   e.readableState == readableState {
                                                    // Exact match
                                                } else {
                                                    warmMatches = false
                                                }
                                            }
                                        } else {
                                            seenPBCount &+= 1
                                            if !ws.pbHashCollisions.contains(sh) {
                                                if let e = ws.pbByHash[sh],
                                                   e.len == sLen,
                                                   ws.stemsBuf.withUnsafeBufferPointer({ sb in
                                                       guard let sbBase = sb.baseAddress else { return false }
                                                       return memcmp(sbBase.advanced(by: e.offset), nb, sLen) == 0
                                                   }) {
                                                    // Exact match
                                                } else {
                                                    warmMatches = false
                                                }
                                            } else {
                                                let stemStr = String(decoding: sBuf, as: UTF8.self)
                                                if !ws.pbSet.contains(stemStr) {
                                                    warmMatches = false
                                                }
                                            }
                                        }
                                    }

                                    if collectEntries {
                                        let off = stemsBuf.count
                                        stemsBuf.append(contentsOf: sBuf)
                                        rawEntries.append(RawEntry(
                                            kind: kind,
                                            stemOffset: off,
                                            stemLen: sLen,
                                            mtimeNs: entryMtimeNs,
                                            fsize: entrySize,
                                            stemHash: sh,
                                            readableState: readableState
                                        ))
                                    }
                                }
                            }
                            ptr = ptr.advanced(by: recLen)
                        }
                    }
                }
                if attrBulkBufLock.try() {
                    defer { attrBulkBufLock.unlock() }
                    let ptr: UnsafeMutableRawPointer
                    if let existing = attrBulkScratchPtr {
                        ptr = existing
                    } else {
                        ptr = UnsafeMutableRawPointer.allocate(byteCount: Self.attrBulkScratchBytes, alignment: 16)
                        attrBulkScratchPtr = ptr
                    }
                    runWithBuf(ptr, Self.attrBulkScratchBytes)
                } else {
                    withUnsafeTemporaryAllocation(of: UInt8.self, capacity: Self.attrBulkScratchBytes) { buf in
                        runWithBuf(UnsafeMutableRawPointer(buf.baseAddress!), buf.count)
                    }
                }
            }

            scanAttrList(collectEntries: !hasWarmSnapshot, into: fd)

            if !bulkFailed {
                if warmMatches,
                   !sawStatFailedOrSymlink,
                   let hit = warmCached,
                   hit.sigLo == sigLo,
                   hit.sigHi == sigHi,
                   hit.count == fastCount,
                   seenDBCount == hit.snap.dbMap.count,
                   seenWALCount == hit.snap.walMap.count,
                   seenPBCount == hit.snap.pbStems.count {
                    return (hit.snap, 0)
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
                snap.stemsBuf = stemsBuf
                snap.dbMap.reserveCapacity(totalCount)
                snap.dbByHash.reserveCapacity(totalCount)
                snap.dbStatFailedStems = dbStatFailedStems
                snap.walStatFailedStems = walStatFailedStems
                snap.stemsBuf.withUnsafeBufferPointer { sb in
                    for re in rawEntries {
                        let stem = String(decoding: UnsafeBufferPointer(start: sb.baseAddress!.advanced(by: re.stemOffset), count: re.stemLen), as: UTF8.self)
                        if re.kind == 1 {
                            let entry = ConvFileEntry(
                                stem: stem,
                                stemOffset: re.stemOffset,
                                stemLen: re.stemLen,
                                mtimeNs: re.mtimeNs,
                                size: re.fsize,
                                readableState: re.readableState
                            )
                            snap.dbMap[stem] = entry
                            if snap.dbByHash.updateValue(entry, forKey: re.stemHash) != nil {
                                snap.dbHashCollisions.insert(re.stemHash)
                            }
                        } else if re.kind == 2 {
                            let entry = ConvFileEntry(
                                stem: stem,
                                stemOffset: re.stemOffset,
                                stemLen: re.stemLen,
                                mtimeNs: re.mtimeNs,
                                size: re.fsize,
                                readableState: re.readableState
                            )
                            snap.walMap[stem] = entry
                            if snap.walByHash.updateValue(entry, forKey: re.stemHash) != nil {
                                snap.walHashCollisions.insert(re.stemHash)
                            }
                        } else {
                            snap.pbStems.append(stem)
                            snap.pbSet.insert(stem)
                            if snap.pbByHash.updateValue((re.stemOffset, re.stemLen), forKey: re.stemHash) != nil {
                                snap.pbHashCollisions.insert(re.stemHash)
                            }
                            snap.pbStemHashes.insert(re.stemHash)
                        }
                    }
                }
                if !sawStatFailedOrSymlink && dbStatFailedStems.isEmpty && walStatFailedStems.isEmpty {
                    stateLock.withLock {
                        if let creds = memConvSnapshotCreds, creds.euid == curEuid, creds.egid == curEgid {
                            if memConvSnapshots.count >= 8 { memConvSnapshots.removeAll(keepingCapacity: true) }
                            memConvSnapshots[croot] = (sigLo, sigHi, totalCount, snap)
                        }
                    }
                } else {
                    stateLock.withLock {
                        _ = memConvSnapshots.removeValue(forKey: croot)
                    }
                }
                return (snap, 0)
            }
        }

        // Fallback for non-standard filesystems without getattrlistbulk
        var snap = ConversationsDirSnapshot()
        let cprefix = Self.withTrailingSlash(croot)
        let readableSnap: [DevInodeKey: ReadableStatStamp] = stateLock.withLock {
            if let creds = memReadableCreds, creds.euid == curEuid, creds.egid == curEgid {
                return memReadableInodes
            }
            memReadableCreds = (curEuid, curEgid)
            memReadableInodes.removeAll(keepingCapacity: true)
            return [:]
        }
        var verifiedReadable: [(DevInodeKey, ReadableStatStamp)] = []
        var evictedReadable: [DevInodeKey] = []

        func probeFallbackReadable(path: String, st: FileStatInfo) -> UInt8 {
            let key = DevInodeKey(dev: st.dev, inode: st.inode)
            let stamp = st.readableStamp
            if readableSnap[key] == stamp { return 1 }
            if Darwin.access(path, R_OK) == 0 {
                verifiedReadable.append((key, stamp))
                return 1
            }
            evictedReadable.append(key)
            return 0
        }

        let dirOK = Self.forEachDirEntry(at: croot) { name, _ in
            if name.hasSuffix(".db") {
                let stem = String(name.dropLast(3))
                let fullPath = cprefix + name
                switch Self.posixStatOutcome(fullPath) {
                case .entry(let st):
                    if st.isRegularFile {
                        let readable = probeFallbackReadable(path: fullPath, st: st)
                        let off = snap.stemsBuf.count
                        let h: UInt64 = AppDate.withReadOnlyUTF8(stem) { buf in
                            snap.stemsBuf.append(contentsOf: buf)
                            return Self.fastHash64(buf)
                        }
                        let entry = ConvFileEntry(
                            stem: stem,
                            stemOffset: off,
                            stemLen: snap.stemsBuf.count &- off,
                            mtimeNs: st.mtimeNs,
                            size: st.size,
                            readableState: readable
                        )
                        snap.dbMap[stem] = entry
                        if snap.dbByHash.updateValue(entry, forKey: h) != nil {
                            snap.dbHashCollisions.insert(h)
                        }
                    }
                case .absent:
                    break
                case .error:
                    snap.dbStatFailedStems.insert(stem)
                }
            } else if name.hasSuffix(".db-wal") {
                let stem = String(name.dropLast(7))
                let fullPath = cprefix + name
                switch Self.posixStatOutcome(fullPath) {
                case .entry(let st):
                    let readable = probeFallbackReadable(path: fullPath, st: st)
                    let off = snap.stemsBuf.count
                    let h: UInt64 = AppDate.withReadOnlyUTF8(stem) { buf in
                        snap.stemsBuf.append(contentsOf: buf)
                        return Self.fastHash64(buf)
                    }
                    let entry = ConvFileEntry(
                        stem: stem,
                        stemOffset: off,
                        stemLen: snap.stemsBuf.count &- off,
                        mtimeNs: st.mtimeNs,
                        size: st.size,
                        readableState: readable
                    )
                    snap.walMap[stem] = entry
                    if snap.walByHash.updateValue(entry, forKey: h) != nil {
                        snap.walHashCollisions.insert(h)
                    }
                case .absent:
                    break
                case .error:
                    snap.walStatFailedStems.insert(stem)
                }
            } else if name.hasSuffix(".pb") {
                let stem = String(name.dropLast(3))
                let off = snap.stemsBuf.count
                let h: UInt64 = AppDate.withReadOnlyUTF8(stem) { buf in
                    snap.stemsBuf.append(contentsOf: buf)
                    return Self.fnv1a64(buf)
                }
                snap.pbStems.append(stem)
                snap.pbSet.insert(stem)
                if snap.pbByHash.updateValue((off, snap.stemsBuf.count &- off), forKey: h) != nil {
                    snap.pbHashCollisions.insert(h)
                }
                snap.pbStemHashes.insert(h)
            }
        }
        if !verifiedReadable.isEmpty || !evictedReadable.isEmpty {
            stateLock.withLock {
                if let creds = memReadableCreds, creds.euid == curEuid, creds.egid == curEgid {
                    if memReadableInodes.count >= 8_192 {
                        memReadableInodes.removeAll(keepingCapacity: true)
                    }
                    for (k, s) in verifiedReadable { memReadableInodes[k] = s }
                    for k in evictedReadable { memReadableInodes.removeValue(forKey: k) }
                }
            }
        }
        return (snap, dirOK ? 0 : 1)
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
        hasCustomDataDirs: Bool,
        prefetchedConvOutcomes: [String: (snapshot: ConversationsDirSnapshot, failedDirectoryCount: Int)]? = nil
    ) -> DiscoveryResult {
        var items: [DiscoveredItem] = []
        var allCacheHits = true
        var fsSig = FSSig()
        var skippedEncryptedPB = 0
        var failedDirectoryCount = 0
        var failedFileCount = 0

        let slotCount = cacheIndex?.slots.count ?? 0
        var seenSlots = slotCount > 0 ? [Bool](repeating: false, count: slotCount) : []
        let hasProjectFilter = !projectFilterLower.isEmpty

        let tailBytes = Self.transcriptTailBytes // includes trailing NUL ("/.system_generated/logs/transcript.jsonl\0")
        let tailLenNoNull = tailBytes.count &- 1
        let matchingWsCids: Set<String> = hasProjectFilter
            ? Set(workspaceMap.compactMap { $0.value.lowercased().contains(projectFilterLower) ? $0.key : nil })
            : []
        let curEuid = Darwin.geteuid()
        let curEgid = Darwin.getegid()
        let readableSnapshot: [DevInodeKey: ReadableStatStamp] = stateLock.withLock {
            if let creds = memReadableCreds, creds.euid == curEuid, creds.egid == curEgid {
                return memReadableInodes
            }
            memReadableCreds = (curEuid, curEgid)
            memReadableInodes.removeAll(keepingCapacity: true)
            return [:]
        }
        var convVerifiedReadable: [(DevInodeKey, ReadableStatStamp)] = []
        var convEvictedReadable: [DevInodeKey] = []

        func checkConvFileReadableFallback(path: String) -> Bool {
            switch Self.posixStatOutcome(path) {
            case .absent:
                return true
            case .error:
                return false
            case .entry(let st):
                let key = DevInodeKey(dev: st.dev, inode: st.inode)
                let stamp = st.readableStamp
                if readableSnapshot[key] == stamp { return true }
                if Darwin.access(path, R_OK) == 0 {
                    convVerifiedReadable.append((key, stamp))
                    return true
                }
                convEvictedReadable.append(key)
                return false
            }
        }

        for surface in surfaces {
            let convOutcome: (snapshot: ConversationsDirSnapshot, failedDirectoryCount: Int) = surface.conversationsDir.map {
                prefetchedConvOutcomes?[$0] ?? loadConversationsDirSnapshot($0)
            } ?? (ConversationsDirSnapshot(), 0)
            let convSnap = convOutcome.snapshot
            if convOutcome.failedDirectoryCount > 0 {
                failedDirectoryCount &+= convOutcome.failedDirectoryCount
                allCacheHits = false
            }
            let pbStems = convSnap.pbStems
            let pbStemHashes = convSnap.pbStemHashes
            let cprefix: String? = surface.conversationsDir.map(Self.withTrailingSlash)
            let needPBSet = !pbStems.isEmpty

            let bprefix = Self.withTrailingSlash(surface.brainDir)
            let bprefixUTF8 = Array(bprefix.utf8)
            let bprefixLen = bprefixUTF8.count

            let bfd = Darwin.open(surface.brainDir, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            if bfd < 0 {
                let err = errno
                if err != ENOENT && err != ENOTDIR {
                    failedDirectoryCount &+= 1
                    allCacheHits = false
                }
                continue
            }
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
                    failedDirectoryCount &+= 1
                    allCacheHits = false
                    continue
                }
                defer { Darwin.closedir(bdir) }
                var localNames: [UInt8] = []
                localNames.reserveCapacity(16_384)
                var localEntries: [(offset: Int, len: Int, dType: UInt8)] = []
                localEntries.reserveCapacity(512)

                var readdirFailed = false
                while true {
                    errno = 0
                    guard let entryPtr = Darwin.readdir(bdir) else {
                        if errno != 0 { readdirFailed = true }
                        break
                    }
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
                if readdirFailed {
                    failedDirectoryCount &+= 1
                    allCacheHits = false
                } else if hasBDirStat {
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
            var workerFailedFiles = [Int](repeating: 0, count: workerCount)
            var workerVerifiedReadable = [[(DevInodeKey, ReadableStatStamp)]](repeating: [], count: workerCount)
            var workerEvictedReadable = [[DevInodeKey]](repeating: [], count: workerCount)
            let surfaceNameMatchesFilter = hasProjectFilter && surface.name.lowercased().contains(projectFilterLower)

            let flatPathStorage = cacheIndex?.pathBytes ?? []
            flatPathStorage.withUnsafeBufferPointer { flatPtr in
                let flatBase = flatPtr.baseAddress
                namesBuf.withUnsafeBufferPointer { nbuf in
                    dirEntries.withUnsafeBufferPointer { ebuf in
                        bprefixUTF8.withUnsafeBufferPointer { pbuf in
                            tailBytes.withUnsafeBufferPointer { tbuf in
                                let tailBase = tbuf.baseAddress!
                                let tailCount = tailBytes.count
                                let scanSlice: (Int, Int, inout [BrainStatHit], inout [Int], inout [(Int, Int)], inout Int, inout [(DevInodeKey, ReadableStatStamp)], inout [DevInodeKey]) -> Void = { lo, hi, hitsOut, seenOut, pbOut, failedOut, verifiedOut, evictedOut in
                                    @inline(__always) func cidMatchesProject(_ namePtr: UnsafePointer<UInt8>, _ nl: Int) -> Bool {
                                        if !hasProjectFilter || surfaceNameMatchesFilter { return true }
                                        let cidStr = String(decoding: UnsafeBufferPointer(start: namePtr, count: nl), as: UTF8.self)
                                        return matchingWsCids.contains(cidStr) || cidStr.lowercased().contains(projectFilterLower)
                                    }
                                    withUnsafeTemporaryAllocation(of: CChar.self, capacity: 1024) { relBuf in
                                        let relBase = relBuf.baseAddress!
                                        for eIdx in lo..<hi {
                                            let de = ebuf[eIdx]
                                            let nl = de.len
                                            let namePtr = nbuf.baseAddress!.advanced(by: de.offset)
                                            _ = Darwin.memcpy(relBase, namePtr, nl)
                                            if de.dType != UInt8(DT_DIR) {
                                                relBase[nl] = 0
                                                var dirSt = Darwin.stat()
                                                guard Darwin.fstatat(bfd, relBase, &dirSt, 0) == 0 else {
                                                    let err = errno
                                                    if err != ENOENT && err != ENOTDIR, cidMatchesProject(namePtr, nl) {
                                                        failedOut &+= 1
                                                    }
                                                    continue
                                                }
                                                guard (dirSt.st_mode & S_IFMT) == S_IFDIR else { continue }
                                            }
                                            _ = Darwin.memcpy(relBase.advanced(by: nl), tailBase, tailCount)
                                            var rawSt = Darwin.stat()
                                            guard Darwin.fstatat(bfd, relBase, &rawSt, 0) == 0 else {
                                                let err = errno
                                                if err != ENOENT && err != ENOTDIR, cidMatchesProject(namePtr, nl) {
                                                    failedOut &+= 1
                                                }
                                                continue
                                            }
                                            guard rawSt.st_size > 0,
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
                                            if let idx = cacheIndex, let fBase = flatBase {
                                                @inline(__always) func slotMatchesPath(_ sIdx: Int) -> Bool {
                                                    let slot = idx.slots[sIdx]
                                                    guard slot.pathLen == fullLen else { return false }
                                                    let sb = fBase.advanced(by: slot.pathOffset)
                                                    guard memcmp(sb, pbuf.baseAddress!, bprefixLen) == 0 else { return false }
                                                    guard memcmp(sb.advanced(by: bprefixLen), namePtr, nl) == 0 else { return false }
                                                    return memcmp(sb.advanced(by: bprefixLen &+ nl), tailBase, tailLenNoNull) == 0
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

                                            // P1-2: Determine project ownership BEFORE faccessat / error counting
                                            // (after PB pairing & path survival above) so an unreadable transcript
                                            // excluded by projectFilter never fails or marks partial the filtered query.
                                            if hasProjectFilter && !surfaceNameMatchesFilter {
                                                let cidStr = String(decoding: UnsafeBufferPointer(start: namePtr, count: nl), as: UTF8.self)
                                                let matches = matchingWsCids.contains(cidStr)
                                                    || cidStr.lowercased().contains(projectFilterLower)
                                                if !matches {
                                                    if matchedSlotIdx == nil, let idx = cacheIndex,
                                                       let pIdx = idx.lookupByPath(bprefix + cidStr + Self.transcriptTail) {
                                                        seenOut.append(pIdx)
                                                    }
                                                    continue
                                                }
                                            }

                                            if mtimeSec < startEpoch {
                                                continue
                                            }

                                            // M5: Verify actual file read permission for in-range transcripts BEFORE allowing
                                            // scan-cache-v4 / response cache hit; memoized in-process per exact (dev, ctimeNs, mode, uid, gid, flags).
                                            let devIno = DevInodeKey(dev: rawSt.st_dev, inode: inode)
                                            let ctimeNs = Int64(rawSt.st_ctimespec.tv_sec) &* 1_000_000_000 &+ Int64(rawSt.st_ctimespec.tv_nsec)
                                            let readStamp = ReadableStatStamp(
                                                dev: rawSt.st_dev,
                                                ctimeNs: ctimeNs,
                                                mode: rawSt.st_mode & 0o7777,
                                                uid: rawSt.st_uid,
                                                gid: rawSt.st_gid,
                                                flags: rawSt.st_flags
                                            )
                                            if readableSnapshot[devIno] != readStamp {
                                                guard Darwin.faccessat(bfd, relBase, R_OK, 0) == 0 else {
                                                    failedOut &+= 1
                                                    evictedOut.append(devIno)
                                                    continue
                                                }
                                                verifiedOut.append((devIno, readStamp))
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
                                }

                                if workerCount == 1 {
                                    scanSlice(0, entryCount, &workerHits[0], &workerSeenSlots[0], &workerPBMatches[0], &workerFailedFiles[0], &workerVerifiedReadable[0], &workerEvictedReadable[0])
                                } else {
                                    let chunk = (entryCount &+ workerCount &- 1) / workerCount
                                    workerHits.withUnsafeMutableBufferPointer { whPtr in
                                        workerSeenSlots.withUnsafeMutableBufferPointer { wsPtr in
                                            workerPBMatches.withUnsafeMutableBufferPointer { wpPtr in
                                                workerFailedFiles.withUnsafeMutableBufferPointer { wfPtr in
                                                    workerVerifiedReadable.withUnsafeMutableBufferPointer { wvPtr in
                                                        workerEvictedReadable.withUnsafeMutableBufferPointer { wePtr in
                                                            DispatchQueue.concurrentPerform(iterations: workerCount) { w in
                                                                let lo = w &* chunk
                                                                let hi = min(entryCount, lo &+ chunk)
                                                                guard lo < hi else { return }
                                                                var localHits: [BrainStatHit] = []
                                                                var localSeen: [Int] = []
                                                                var localPB: [(Int, Int)] = []
                                                                var localFailed = 0
                                                                var localVerified: [(DevInodeKey, ReadableStatStamp)] = []
                                                                var localEvicted: [DevInodeKey] = []
                                                                localSeen.reserveCapacity(hi &- lo)
                                                                scanSlice(lo, hi, &localHits, &localSeen, &localPB, &localFailed, &localVerified, &localEvicted)
                                                                whPtr[w] = localHits
                                                                wsPtr[w] = localSeen
                                                                wpPtr[w] = localPB
                                                                wfPtr[w] = localFailed
                                                                wvPtr[w] = localVerified
                                                                wePtr[w] = localEvicted
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            let hasReadableUpdates = workerVerifiedReadable.contains { !$0.isEmpty } || workerEvictedReadable.contains { !$0.isEmpty }
            if hasReadableUpdates {
                stateLock.withLock {
                    if let creds = memReadableCreds, creds.euid == curEuid, creds.egid == curEgid {
                        if memReadableInodes.count >= 8_192 {
                            memReadableInodes.removeAll(keepingCapacity: true)
                        }
                        for chunk in workerVerifiedReadable {
                            for (ino, st) in chunk { memReadableInodes[ino] = st }
                        }
                        for chunk in workerEvictedReadable {
                            for ino in chunk { memReadableInodes.removeValue(forKey: ino) }
                        }
                    }
                }
            }

            for fCount in workerFailedFiles where fCount > 0 {
                failedFileCount &+= fCount
                allCacheHits = false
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

            let hasWALs = !convSnap.walMap.isEmpty
            let hasDBs = !convSnap.dbMap.isEmpty
            let hasDBCollisions = !convSnap.dbHashCollisions.isEmpty
            let hasWALCollisions = !convSnap.walHashCollisions.isEmpty
            var surfaceHitCount = 0
            for hitChunk in workerHits { surfaceHitCount &+= hitChunk.count }
            if surfaceHitCount > 0 { items.reserveCapacity(items.count &+ surfaceHitCount) }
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
                        if let idx = cacheIndex, let pIdx = idx.lookupByPath(pstr) {
                            seenSlots[pIdx] = true
                        }
                    }

                    let proj: String = hasProjectFilter ? (workspaceMap[cid] ?? surface.name) : ""

                    // P1-1: ALWAYS verify exact stem equality on hash lookup (never treat 64-bit hash hit as name equality).
                    let dbInfo: ConvFileEntry?
                    let cHash = slotRef?.convIdHash
                    if hasDBs {
                        if let ch = cHash, (!hasDBCollisions || !convSnap.dbHashCollisions.contains(ch)) {
                            if let cand = convSnap.dbByHash[ch], cand.stem == cid {
                                dbInfo = cand
                            } else {
                                dbInfo = nil
                            }
                        } else {
                            dbInfo = convSnap.dbMap[cid]
                        }
                    } else {
                        dbInfo = nil
                    }
                    let walInfo: ConvFileEntry?
                    if hasWALs {
                        if let ch = cHash, (!hasWALCollisions || !convSnap.walHashCollisions.contains(ch)) {
                            if let cand = convSnap.walByHash[ch], cand.stem == cid {
                                walInfo = cand
                            } else {
                                walInfo = nil
                            }
                        } else {
                            walInfo = convSnap.walMap[cid]
                        }
                    } else {
                        walInfo = nil
                    }

                    // P1-3: Distinguish absent optional DB (ENOENT) from existing DB/WAL that failed stat or lacks R_OK.
                    let dbStatFailed = convSnap.dbStatFailedStems.contains(cid)
                    let walStatFailed = convSnap.walStatFailedStems.contains(cid)
                    var dbAccessFailed = dbStatFailed || walStatFailed
                    if !dbAccessFailed, let dbi = dbInfo {
                        if dbi.readableState == 0 {
                            dbAccessFailed = true
                        } else if dbi.readableState == 2, let cp = cprefix {
                            if !checkConvFileReadableFallback(path: cp + cid + ".db") {
                                dbAccessFailed = true
                            }
                        }
                    }
                    if !dbAccessFailed, dbInfo != nil, let wi = walInfo {
                        if wi.readableState == 0 {
                            dbAccessFailed = true
                        } else if wi.readableState == 2, let cp = cprefix {
                            if !checkConvFileReadableFallback(path: cp + cid + ".db-wal") {
                                dbAccessFailed = true
                            }
                        }
                    }

                    let dbSig: NativeDBSignature
                    if let dbi = dbInfo {
                        if let wi = walInfo {
                            dbSig = NativeDBSignature(dbMtimeNs: dbi.mtimeNs, dbSize: dbi.size, walMtimeNs: wi.mtimeNs, walSize: wi.size)
                        } else {
                            dbSig = NativeDBSignature(dbMtimeNs: dbi.mtimeNs, dbSize: dbi.size, walMtimeNs: 0, walSize: 0)
                        }
                    } else {
                        dbSig = .zero
                    }

                    var hitSlotIdx: Int? = nil
                    if useCache, !dbAccessFailed, let sIdx = hit.matchedSlotIdx, let s = slotRef {
                        let cached = s.entry
                        let inodeOK = (cached.inode == hit.inode || cached.inode == 0)
                        if inodeOK && cached.mtimeNs == hit.mtimeNs && cached.size == hit.size && cached.dbSig == dbSig {
                            hitSlotIdx = sIdx
                        }
                    }

                    if (hit.birthSec == nil || hit.birthSec! > endEpoch),
                       let validSlotIdx = hitSlotIdx,
                       let idx = cacheIndex,
                       let firstEp = idx.firstTsUTCEpoch(forSlot: validSlotIdx),
                       firstEp >= endUTCEpoch {
                        continue
                    }

                    if hitSlotIdx == nil {
                        allCacheHits = false
                    }

                    let dbPath: String? = ((dbInfo != nil || dbStatFailed) && hitSlotIdx == nil) ? cprefix.map { $0 + cid + ".db" } : nil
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
                    items.append(DiscoveredItem(file: discovered, cacheHitSlotIdx: hitSlotIdx, dbAccessFailed: dbAccessFailed))
                }
            }
        }

        if !convVerifiedReadable.isEmpty || !convEvictedReadable.isEmpty {
            stateLock.withLock {
                if let creds = memReadableCreds, creds.euid == curEuid, creds.egid == curEgid {
                    if memReadableInodes.count >= 8_192 {
                        memReadableInodes.removeAll(keepingCapacity: true)
                    }
                    for (k, s) in convVerifiedReadable { memReadableInodes[k] = s }
                    for k in convEvictedReadable { memReadableInodes.removeValue(forKey: k) }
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
            fsSig: fsSig,
            failedDirectoryCount: failedDirectoryCount,
            failedFileCount: failedFileCount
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
        workspaceMap: [String: String]? = nil,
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
            let item = items[missItemIndices[0]]
            slotBuf[0] = autoreleasepool {
                self.parseSingleFile(item.file, dbAccessFailed: item.dbAccessFailed, gapMinutes: gapMinutes, timeZone: timeZone)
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
                    let item = items[missItemIndices[pos]]
                    slotBuf[pos] = autoreleasepool {
                        self.parseSingleFile(item.file, dbAccessFailed: item.dbAccessFailed, gapMinutes: gapMinutes, timeZone: timeZone)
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
            let resolvedFile: NativeDiscoveredFile
            if item.file.project.isEmpty, let wsMap = workspaceMap {
                let f = item.file
                resolvedFile = NativeDiscoveredFile(
                    path: f.path,
                    convId: f.convId,
                    surface: f.surface,
                    project: wsMap[f.convId] ?? f.surface,
                    dbPath: f.dbPath,
                    inode: f.inode,
                    mtimeNs: f.mtimeNs,
                    size: f.size,
                    dbSig: f.dbSig
                )
            } else {
                resolvedFile = item.file
            }
            if let sIdx = item.cacheHitSlotIdx, let idx = cacheIndex {
                cacheHits += 1
                entries.append((resolvedFile, idx.slots[sIdx].entry))
            } else {
                let parsed = slotBuf[missPos] ?? (
                    NativeParsedFileEntry(
                        convId: resolvedFile.convId,
                        inode: resolvedFile.inode,
                        mtimeNs: resolvedFile.mtimeNs,
                        size: resolvedFile.size,
                        dbSig: resolvedFile.dbSig
                    ),
                    false
                )
                missPos += 1
                if useCache { cacheMisses += 1 }
                if !parsed.ok {
                    filesFailed += 1
                } else if useCache {
                    cacheFiles[resolvedFile.path] = parsed.entry
                    cacheDirty = true
                }
                entries.append((resolvedFile, parsed.entry))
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
        dbAccessFailed: Bool = false,
        gapMinutes: Int,
        timeZone: TimeZone
    ) -> (entry: NativeParsedFileEntry, ok: Bool) {
        let sqliteMeta: (cacheWrites: [Int: Int], models: [Int: String], ok: Bool) = dbAccessFailed
            ? ([:], [:], false)
            : readSQLiteStepMetadata(at: file.dbPath)
        let sqliteCacheWrites = sqliteMeta.cacheWrites
        let sqliteModels = sqliteMeta.models
        let sqliteOK = sqliteMeta.ok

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
                sqliteOK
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
            return (entry, sqliteOK)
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
        return (entry, sqliteOK)
    }

    private func readSQLiteStepMetadata(at dbPath: String?) -> (cacheWrites: [Int: Int], models: [Int: String], ok: Bool) {
        guard let dbPath = dbPath else { return ([:], [:], true) }
        switch Self.checkSQLiteHeader(at: dbPath) {
        case .absent, .notSQLite:
            return ([:], [:], true)
        case .readFailed:
            return ([:], [:], false)
        case .sqlite:
            break
        }
        // If a -wal sidecar exists, verify it is readable so SQLite's immutable=1 fallback never silently drops WAL rows.
        let walPath = dbPath + "-wal"
        switch Self.posixStatOutcome(walPath) {
        case .absent:
            break
        case .error:
            return ([:], [:], false)
        case .entry:
            if Darwin.access(walPath, R_OK) != 0 {
                let err = errno
                if err != ENOENT && err != ENOTDIR {
                    return ([:], [:], false)
                }
            }
        }
        guard let result = ScannerSQLite.withReadOnlyOutcome(at: dbPath, { db -> ScannerSQLite.ReadOnlyAttempt<([Int: Int], [Int: String])> in
            guard let cols = ScannerSQLite.tableColumns(in: db, table: "gen_metadata") else {
                return .retryNextURI
            }
            // Valid readable SQLite DB without a gen_metadata table (or without idx/data columns): not an error.
            guard cols.contains("idx"), cols.contains("data") else {
                return .ok(([:], [:]))
            }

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
                    var blobReadFailed = false
                    if sqlite3_blob_open(db, "main", "gen_metadata", "data", item.rowId, 0, &blobHandle) == SQLITE_OK,
                       let bh = blobHandle {
                        let actualBytes = Int(sqlite3_blob_bytes(bh))
                        var streamBlobReadFailed = false
                        var windowIndex = 0
                        if actualBytes < 0 {
                            streamBlobReadFailed = true
                            decoded = nil
                        } else {
                            let blobReadHook = self.sqliteBlobReadHook
                            let streamRes = NativeScannerLogic.decodeGenMetadataStream(totalBytes: actualBytes) { off, cnt, outBuf in
                                guard cnt > 0, let base = outBuf.baseAddress else { return cnt == 0 }
                                let currentWindow = windowIndex
                                windowIndex &+= 1
                                let readRC: Int32
                                if let hook = blobReadHook {
                                    readRC = hook(bh, base, Int32(cnt), Int32(off), currentWindow)
                                } else {
                                    readRC = sqlite3_blob_read(bh, base, Int32(cnt), Int32(off))
                                }
                                if readRC != SQLITE_OK {
                                    streamBlobReadFailed = true
                                    return false
                                }
                                return true
                            }
                            decoded = streamBlobReadFailed ? nil : streamRes
                        }
                        sqlite3_blob_close(bh)
                        if streamBlobReadFailed { blobReadFailed = true }
                    } else {
                        if let bh = blobHandle { sqlite3_blob_close(bh) }
                        let fbRes: (decoded: (stepIndices: [Int], cacheWrite: Int, model: String)?, rc: Int32) = largeBlobFallbackLock.withLock {
                            var fb: (stepIndices: [Int], cacheWrite: Int, model: String)?
                            let stepRC = ScannerSQLite.stepEach(db, sql: "SELECT data FROM gen_metadata WHERE rowid = \(item.rowId) LIMIT 1") { s in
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
                            return (fb, stepRC)
                        }
                        decoded = fbRes.decoded
                        if fbRes.rc != SQLITE_DONE { blobReadFailed = true }
                    }
                    // P1-B: Once DB opened & queried successfully via `?mode=ro`, NEVER fall back to
                    // `?mode=ro&immutable=1` (which ignores WAL and could report 0 rows as success!).
                    if blobReadFailed { return .abortIOError }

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
                return fbRC == SQLITE_DONE ? .ok((fbCW, fbModel)) : .abortIOError
            }
            return .ok((cwMap, modelMap))
        }) else {
            return ([:], [:], false)
        }
        return (result.0, result.1, true)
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
            if url.lastPathComponent == Self.scanCacheFileName {
                let legacyV3Path = url.deletingLastPathComponent()
                    .appendingPathComponent(Self.legacyV3ScanCacheFileName).path
                _ = Darwin.unlink(legacyV3Path)
            }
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

    private enum StatOutcome {
        case entry(FileStatInfo)
        case absent
        case error(Int32)
    }

    private static func posixStatOutcome(_ path: String) -> StatOutcome {
        var st = Darwin.stat()
        if scannerPosixStat(path, &st) == 0 {
            let mtimeNs = Int64(st.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(st.st_mtimespec.tv_nsec)
            let mtimeSec = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) * 1e-9
            let ctimeNs = Int64(st.st_ctimespec.tv_sec) &* 1_000_000_000 &+ Int64(st.st_ctimespec.tv_nsec)
            let birthSec: Double? = (st.st_birthtimespec.tv_sec == 0 && st.st_birthtimespec.tv_nsec == 0)
                ? nil
                : Double(st.st_birthtimespec.tv_sec) + Double(st.st_birthtimespec.tv_nsec) * 1e-9
            return .entry(FileStatInfo(
                dev: st.st_dev,
                inode: UInt64(st.st_ino),
                mtimeNs: mtimeNs,
                mtimeSec: mtimeSec,
                ctimeNs: ctimeNs,
                birthSec: birthSec,
                size: Int64(st.st_size),
                mode: st.st_mode,
                uid: st.st_uid,
                gid: st.st_gid,
                flags: st.st_flags
            ))
        }
        let err = errno
        if err == ENOENT || err == ENOTDIR { return .absent }
        return .error(err)
    }

    private static func posixStat(_ path: String) -> FileStatInfo? {
        if case .entry(let info) = posixStatOutcome(path) { return info }
        return nil
    }

    private static func isDirectory(_ path: String) -> Bool {
        posixStat(path)?.isDirectory == true
    }

    private enum SQLiteHeaderCheck {
        case sqlite
        case notSQLite
        case absent
        case readFailed
    }

    private static func checkSQLiteHeader(at path: String) -> SQLiteHeaderCheck {
        let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC)
        if fd < 0 {
            let err = errno
            return (err == ENOENT || err == ENOTDIR) ? .absent : .readFailed
        }
        defer { Darwin.close(fd) }
        var buf = [UInt8](repeating: 0, count: 16)
        let n = Darwin.read(fd, &buf, 16)
        if n < 0 {
            return .readFailed
        }
        return (n == 16 && buf == sqliteHeader) ? .sqlite : .notSQLite
    }

    private static func hasSQLiteHeader(at path: String) -> Bool {
        checkSQLiteHeader(at: path) == .sqlite
    }

    @discardableResult
    private static func forEachDirEntry(at dirPath: String, _ body: (String, UInt8) -> Void) -> Bool {
        guard let dir = Darwin.opendir(dirPath) else { return false }
        defer { Darwin.closedir(dir) }
        var readErr = false
        while true {
            errno = 0
            guard let entryPtr = Darwin.readdir(dir) else {
                if errno != 0 { readErr = true }
                break
            }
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
        return !readErr
    }

    private static func touchFileMtime(at path: String, epoch: Double) {
        guard epoch.isFinite, epoch >= 0 else { return }
        let sec = Int(floor(epoch))
        let nsec = max(0, min(999_999_999, Int((epoch - Double(sec)) * 1_000_000_000.0)))
        var ts = [timespec(tv_sec: sec, tv_nsec: nsec), timespec(tv_sec: sec, tv_nsec: nsec)]
        _ = Darwin.utimensat(AT_FDCWD, path, &ts, 0)
    }
}
