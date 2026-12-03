import Darwin
import Foundation
import SQLite3

private func scannerPosixStat(_ path: String, _ out: inout Darwin.stat) -> Int32 { stat(path, &out) }

// MARK: - Zero-Python Native Usage Scanner Shell (mmap + POSIX dir/stat + Read-Only SQLite + v3 Cache)

final class NativeUsageScanner: @unchecked Sendable {
    static let shared = NativeUsageScanner()
    static let scanCacheFileName = "scan-cache-v3.bin"
    static let pricingCacheFileName = "litellm_pricing.json"
    static let pricingBackoffFileName = "litellm_pricing.json.backoff"

    private static let sqliteHeader: [UInt8] = Array("SQLite format 3\0".utf8)
    private static let transcriptTail = "/.system_generated/logs/transcript.jsonl"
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

    private struct FileSigEntry: Hashable {
        let path: String
        let inode: UInt64
        let mtimeNs: Int64
        let size: Int64
        let dbSig: NativeDBSignature

        func hash(into hasher: inout Hasher) {
            hasher.combine(path)
            hasher.combine(inode)
            hasher.combine(mtimeNs)
            hasher.combine(size)
            hasher.combine(dbSig.dbMtimeNs)
            hasher.combine(dbSig.dbSize)
            hasher.combine(dbSig.walMtimeNs)
            hasher.combine(dbSig.walSize)
        }
    }

    private struct FSSig: Hashable {
        let files: [FileSigEntry]
        let skippedEncryptedPB: Int
    }

    private struct DiscoveredItem {
        let file: NativeDiscoveredFile
        let cacheEntry: NativeParsedFileEntry?
    }

    private struct DiscoveryResult {
        let items: [DiscoveredItem]
        let seenPaths: Set<String>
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

    private var memScanCacheKey: ScanCacheMemKey?
    private var memScanCacheFiles: [String: NativeParsedFileEntry] = [:]

    private var memWorkspaceSig: WorkspaceCacheSig?
    private var memWorkspaceMap: [String: String] = [:]

    private var pricingState = PricingRefreshState()
    private var lastPricingCacheDir: String?
    private var memPricingKey: PricingMemKey?
    private var memPricingFileKey: PricingFileKey?
    private var memPricingCatalog: NativePricingCatalog?

    private var rangeResponseCache: [RangeResponseCacheKey: NativeScanReport] = [:]
    private var rangeResponseOrder: [RangeResponseCacheKey] = []
    private var yearResponseCache: [YearResponseCacheKey: [String: Int]] = [:]
    private var yearResponseOrder: [YearResponseCacheKey] = []

    init(homeDir: String = NSHomeDirectory()) {
        self.homeDir = Self.stripTrailingSlash(homeDir)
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
        guard gapMinutes >= 1 else { return nil }
        let tz = resolveTimeZone(timeZone)
        guard let range = NativeScannerLogic.resolveRangeSpec(rangeSpec, now: now, timeZone: tz) else { return nil }

        let resolvedCacheDir = resolveCacheDir(cacheDir)
        let scanCachePath = Self.joinPath(resolvedCacheDir, Self.scanCacheFileName)
        let tzStamp = NativeScannerLogic.timeZoneStamp(for: tz)
        let (pricing, pricingStamp) = loadPricing(cacheDir: resolvedCacheDir, offline: offline, now: now)
        let surfaces = resolveSurfaceRoots(dataDirs: dataDirs)
        let (wsMap, wsSig) = loadWorkspaceMapWithSig(dataDirs: dataDirs)

        let normProject = CoreKit.nonEmpty(projectFilter)
        let projLower = normProject?.lowercased() ?? ""

        var cacheFiles = useCache
            ? loadScanCache(cachePath: scanCachePath, gapMinutes: gapMinutes, tzStamp: tzStamp)
            : [:]

        let discovery = discoverFiles(
            surfaces: surfaces,
            startEpoch: range.startEpoch,
            endEpoch: range.endEpoch,
            endUTCEpoch: range.endUTCEpoch,
            workspaceMap: wsMap,
            projectFilterLower: projLower,
            useCache: useCache,
            cacheFiles: cacheFiles
        )

        let staleKeys = useCache
            ? computeStaleCacheKeys(cacheFiles: cacheFiles, seenPaths: discovery.seenPaths, surfaces: surfaces, hasCustomDataDirs: dataDirs != nil)
            : []
        let allCacheHits = discovery.items.allSatisfy { $0.cacheEntry != nil }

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
                return hit
            }
        }

        let resolved = resolveEntries(
            discovery.items,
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

        if useCache && allCacheHits && resolved.cachePruned == 0 {
            storeRangeResponse(report, for: respKey)
        }
        return report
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
            ? loadWorkspaceMapWithSig(dataDirs: dataDirs)
            : ([:], .empty)

        var cacheFiles = useCache
            ? loadScanCache(cachePath: scanCachePath, gapMinutes: gapMinutes, tzStamp: tzStamp)
            : [:]

        let discovery = discoverFiles(
            surfaces: surfaces,
            startEpoch: range.startEpoch,
            endEpoch: range.endEpoch,
            endUTCEpoch: range.endUTCEpoch,
            workspaceMap: wsMap,
            projectFilterLower: projLower,
            useCache: useCache,
            cacheFiles: cacheFiles
        )

        let staleKeys = useCache
            ? computeStaleCacheKeys(cacheFiles: cacheFiles, seenPaths: discovery.seenPaths, surfaces: surfaces, hasCustomDataDirs: dataDirs != nil)
            : []
        let allCacheHits = discovery.items.allSatisfy { $0.cacheEntry != nil }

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

        let resolved = resolveEntries(
            discovery.items,
            useCache: useCache,
            cacheFiles: &cacheFiles,
            staleKeys: staleKeys,
            scanCachePath: scanCachePath,
            gapMinutes: gapMinutes,
            tzStamp: tzStamp,
            timeZone: tz
        )

        let days = NativeScannerLogic.aggregateYearTime(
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

        guard let report = scanRange(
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

        let obj = report.toOracleJSONObject(includeSessions: !noSessions)
        guard !obj.isEmpty, JSONSerialization.isValidJSONObject(obj) else { return nil }
        return try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes])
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

    private static func realPath(of path: String) -> String {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        if let resolved = Darwin.realpath(path, &buf) {
            return String(cString: resolved)
        }
        return (path as NSString).standardizingPath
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

    private func loadWorkspaceMapWithSig(dataDirs: [String]?) -> ([String: String], WorkspaceCacheSig) {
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

        stateLock.withLock {
            memWorkspaceSig = sig
            memWorkspaceMap = out
        }
        return (out, sig)
    }

    private func readSummariesDBWorkspaces(at dbPath: String) -> [String: String] {
        guard Self.hasSQLiteHeader(at: dbPath) else { return [:] }
        return AppSQLite.withReadOnly(at: dbPath) { db -> [String: String]? in
            guard let cols = AppSQLite.tableColumns(in: db, table: "conversation_summaries") else { return nil }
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
            let rc = AppSQLite.stepEach(db, sql: sql) { stmt in
                guard sqlite3_column_type(stmt, 0) == SQLITE_TEXT else { return }
                let cid = AppSQLite.text(stmt, 0).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cid.isEmpty else { return }

                var uris: [String] = []
                if sqlite3_column_type(stmt, 1) == SQLITE_TEXT {
                    let wsRaw = AppSQLite.text(stmt, 1)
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

                if uris.isEmpty, let blob = AppSQLite.bytes(stmt, 2) {
                    uris = NativeScannerLogic.decodeSummaryWorkspaceURIs(blob)
                }

                if let best = NativeScannerLogic.pickBestWorkspace(uris, homeDir: homeDir) {
                    out[cid] = best
                }
            }
            return rc == SQLITE_DONE ? out : [:]
        } ?? [:]
    }

    // MARK: - Fast POSIX Directory Discovery

    private func discoverFiles(
        surfaces: [SurfaceRoot],
        startEpoch: Double,
        endEpoch: Double,
        endUTCEpoch: Int,
        workspaceMap: [String: String],
        projectFilterLower: String,
        useCache: Bool,
        cacheFiles: [String: NativeParsedFileEntry]
    ) -> DiscoveryResult {
        var items: [DiscoveredItem] = []
        var seenPaths = Set<String>()
        var sigParts: [FileSigEntry] = []
        var skippedEncryptedPB = 0

        for surface in surfaces {
            var tConvs = Set<String>()
            var dbMap: [String: (path: String, mtimeNs: Int64, size: Int64)] = [:]
            var walMap: [String: (mtimeNs: Int64, size: Int64)] = [:]
            var pbStems: [String] = []

            if let croot = surface.conversationsDir {
                let cprefix = Self.withTrailingSlash(croot)
                Self.forEachDirEntry(at: croot) { name, _ in
                    if name.hasSuffix(".db") {
                        let full = cprefix + name
                        if let st = Self.posixStat(full), st.isRegularFile {
                            let stem = String(name.dropLast(3))
                            dbMap[stem] = (full, st.mtimeNs, st.size)
                        }
                    } else if name.hasSuffix(".db-wal") {
                        let full = cprefix + name
                        if let st = Self.posixStat(full) {
                            let stem = String(name.dropLast(7))
                            walMap[stem] = (st.mtimeNs, st.size)
                        }
                    } else if name.hasSuffix(".pb") {
                        pbStems.append(String(name.dropLast(3)))
                    }
                }
            }

            let bprefix = Self.withTrailingSlash(surface.brainDir)
            let openedBrain = Self.forEachDirEntry(at: surface.brainDir) { cid, dType in
                let isDir: Bool
                if dType == UInt8(DT_DIR) {
                    isDir = true
                } else if dType == UInt8(DT_LNK) || dType == UInt8(DT_UNKNOWN) {
                    isDir = Self.isDirectory(bprefix + cid)
                } else {
                    isDir = false
                }
                guard isDir else { return }

                let pstr = bprefix + cid + Self.transcriptTail
                guard let st = Self.posixStat(pstr), st.size > 0, st.isRegularFile else { return }

                // Record before projectFilter & mtime < startEpoch so valid cached entries
                // outside the queried window are never falsely pruned.
                tConvs.insert(cid)
                seenPaths.insert(pstr)

                let proj = workspaceMap[cid] ?? surface.name
                if !projectFilterLower.isEmpty {
                    let matches = proj.lowercased().contains(projectFilterLower)
                        || surface.name.lowercased().contains(projectFilterLower)
                        || cid.lowercased().contains(projectFilterLower)
                    if !matches { return }
                }

                if st.mtimeSec < startEpoch { return }

                let dbPath: String?
                let dbSig: NativeDBSignature
                if let dbi = dbMap[cid] {
                    dbPath = dbi.path
                    if let wi = walMap[cid] {
                        dbSig = NativeDBSignature(dbMtimeNs: dbi.mtimeNs, dbSize: dbi.size, walMtimeNs: wi.mtimeNs, walSize: wi.size)
                    } else {
                        dbSig = NativeDBSignature(dbMtimeNs: dbi.mtimeNs, dbSize: dbi.size, walMtimeNs: 0, walSize: 0)
                    }
                } else {
                    dbPath = nil
                    dbSig = .zero
                }

                var ce: NativeParsedFileEntry? = useCache ? cacheFiles[pstr] : nil
                if let hit = ce {
                    let inodeOK = (hit.inode == st.inode || hit.inode == 0)
                    if !(inodeOK && hit.mtimeNs == st.mtimeNs && hit.size == st.size && hit.dbSig == dbSig) {
                        ce = nil
                    }
                }

                // CE-08 birth-time / cached first_ts >= end_utc_ep skip
                if (st.birthSec == nil || st.birthSec! > endEpoch),
                   let hit = ce,
                   let firstTs = hit.firstTs,
                   let parsedTs = NativeScannerLogic.parseISOTimestamp(firstTs),
                   parsedTs.epochSec >= endUTCEpoch {
                    return
                }

                let discovered = NativeDiscoveredFile(
                    path: pstr,
                    convId: cid,
                    surface: surface.name,
                    project: proj,
                    dbPath: dbPath,
                    inode: st.inode,
                    mtimeNs: st.mtimeNs,
                    size: st.size,
                    dbSig: dbSig
                )
                items.append(DiscoveredItem(file: discovered, cacheEntry: ce))
                sigParts.append(FileSigEntry(path: pstr, inode: st.inode, mtimeNs: st.mtimeNs, size: st.size, dbSig: dbSig))
            }

            if openedBrain {
                for stem in pbStems where !tConvs.contains(stem) {
                    skippedEncryptedPB += 1
                }
            }
        }

        sigParts.sort { $0.path < $1.path }
        return DiscoveryResult(
            items: items,
            seenPaths: seenPaths,
            skippedEncryptedPB: skippedEncryptedPB,
            fsSig: FSSig(files: sigParts, skippedEncryptedPB: skippedEncryptedPB)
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

    private func computeStaleCacheKeys(
        cacheFiles: [String: NativeParsedFileEntry],
        seenPaths: Set<String>,
        surfaces: [SurfaceRoot],
        hasCustomDataDirs: Bool
    ) -> [String] {
        guard !cacheFiles.isEmpty else { return [] }
        var scopedPrefixes: [String] = []
        if hasCustomDataDirs {
            for s in surfaces {
                scopedPrefixes.append(Self.withTrailingSlash(s.brainDir))
                if let cdir = s.conversationsDir {
                    scopedPrefixes.append(Self.withTrailingSlash(cdir))
                }
            }
        }
        var stale: [String] = []
        for k in cacheFiles.keys where !seenPaths.contains(k) {
            if scopedPrefixes.isEmpty || scopedPrefixes.contains(where: { k.hasPrefix($0) }) {
                stale.append(k)
            }
        }
        return stale
    }

    private func resolveEntries(
        _ items: [DiscoveredItem],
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
        for idx in items.indices where items[idx].cacheEntry == nil {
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

        for item in items {
            if let hit = item.cacheEntry {
                cacheHits += 1
                entries.append((item.file, hit))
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

        var cachePruned = 0
        if useCache {
            if !staleKeys.isEmpty {
                for k in staleKeys { cacheFiles.removeValue(forKey: k) }
                cachePruned = staleKeys.count
                cacheDirty = true
            }
            if cacheDirty {
                writeScanCache(cacheFiles, cachePath: scanCachePath, gapMinutes: gapMinutes, tzStamp: tzStamp)
            }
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
        let real = Self.realPath(of: dbPath)
        return AppSQLite.withReadOnly(at: real) { db -> ([Int: Int], [Int: String])? in
            var cwMap: [Int: Int] = [:]
            var modelMap: [Int: String] = [:]
            let rc = AppSQLite.stepEach(db, sql: "SELECT idx, data FROM gen_metadata") { stmt in
                guard sqlite3_column_type(stmt, 0) == SQLITE_INTEGER else { return }
                let idx = Int(sqlite3_column_int64(stmt, 0))
                let byteCount = Int(sqlite3_column_bytes(stmt, 1))
                guard byteCount > 0 else { return }
                let colType = sqlite3_column_type(stmt, 1)
                let rawPtr: UnsafeRawPointer?
                if colType == SQLITE_BLOB {
                    rawPtr = sqlite3_column_blob(stmt, 1)
                } else if colType == SQLITE_TEXT {
                    rawPtr = UnsafeRawPointer(sqlite3_column_text(stmt, 1))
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
            return rc == SQLITE_DONE ? (cwMap, modelMap) : nil
        } ?? ([:], [:])
    }

    private func loadScanCache(cachePath: String, gapMinutes: Int, tzStamp: String) -> [String: NativeParsedFileEntry] {
        guard let st = Self.posixStat(cachePath), st.isRegularFile, st.size > 0 else { return [:] }
        let key = ScanCacheMemKey(
            cachePath: cachePath,
            mtimeNs: st.mtimeNs,
            size: st.size,
            gapMinutes: gapMinutes,
            tzStamp: tzStamp
        )
        if let hit = stateLock.withLock({ memScanCacheKey == key ? memScanCacheFiles : nil }) {
            return hit
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: cachePath)),
              let decoded = NativeScannerLogic.decodeScanCacheBinary(
                  data,
                  expectedTZStamp: tzStamp,
                  expectedGapMinutes: gapMinutes
              ) else {
            return [:]
        }
        stateLock.withLock {
            memScanCacheKey = key
            memScanCacheFiles = decoded
        }
        return decoded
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
                stateLock.withLock {
                    memScanCacheKey = key
                    memScanCacheFiles = files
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
                }
                rangeResponseOrder.append(key)
            }
            rangeResponseCache[key] = report
        }
    }

    private func storeYearResponse(_ days: [String: Int], for key: YearResponseCacheKey) {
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
            if diskCatalog == nil, let data = try? Data(contentsOf: URL(fileURLWithPath: pricingPath)) {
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
