import Foundation

/// Month-sharded durable per-source usage archive under `~/Library/Application Support/AGYMonitor/archive/`.
/// Strictly enforces the anti-double-count invariant:
/// - `data` (and `shardDir` on disk) contains ONLY this device's own local usage.
/// - `ephemeralLocalData` holds in-memory-only local usage when `archiveHistoryLocally == false` and Cloud Sync is enabled.
/// - `remoteDevices` holds peer devices' synced shards in memory ONLY and is combined exclusively at read/projection time.
final class UsageArchive {
    private struct SchemaVersionPeek: Decodable {
        let schemaVersion: Int
    }

    struct DiskIOHooks {
        let writeData: ((Data, URL) throws -> Void)?
        let removeItem: ((URL) throws -> Void)?

        init(
            writeData: ((Data, URL) throws -> Void)? = nil,
            removeItem: ((URL) throws -> Void)? = nil
        ) {
            self.writeData = writeData
            self.removeItem = removeItem
        }

        static let live = DiskIOHooks()
    }

    private let lock = NSLock()
    private var data = UsageArchiveData()
    private var ephemeralLocalData = UsageArchiveData()
    private var remoteDevices: [String: UsageArchiveData] = [:]
    /// Last confirmed on-disk shard snapshot per month (for crash-safe two-phase local writes; R7 P0-3).
    private var persistedShardsByMonth: [String: UsageArchiveData] = [:]
    private var persistedSchemaByMonth: [String: Int] = [:]
    /// Months whose on-disk shard is out of date or previously failed to persist; retried on subsequent calls even when `changedMonths` is empty.
    private var dirtyPendingMonths: Set<String> = []
    private var persistGeneration: UInt64 = 0
    private let shardDir: URL
    private let ioQueue = DispatchQueue(label: "com.kuen54.AGYMonitor.archive-io", qos: .utility)
    var diskIOHooks: DiskIOHooks

    init(shardDir overrideDir: URL? = nil, diskIOHooks: DiskIOHooks = .live) {
        let fm = FileManager.default
        shardDir = overrideDir ?? URL(fileURLWithPath: AGYLocator.archiveDir(home: NSHomeDirectory()), isDirectory: true)
        self.diskIOHooks = diskIOHooks
        try? fm.createDirectory(at: shardDir, withIntermediateDirectories: true)

        var loaded = UsageArchiveData()
        var loadedByMonth: [String: UsageArchiveData] = [:]
        var loadedSchemaByMonth: [String: Int] = [:]
        var droppedStale = false
        var migratedMonths = Set<String>()

        for file in (try? fm.contentsOfDirectory(at: shardDir, includingPropertiesForKeys: nil)) ?? []
        where file.pathExtension == "json" {
            let monthKey = file.deletingPathExtension().lastPathComponent
            guard AppDate.isValidMonthKey(monthKey),
                  let raw = try? Data(contentsOf: file),
                  let peek = try? JSONDecoder().decode(SchemaVersionPeek.self, from: raw) else { continue }

            if peek.schemaVersion < 2 {
                try? fm.removeItem(at: file)
                droppedStale = true
                continue
            }
            guard peek.schemaVersion <= UsageArchiveData.currentSchema,
                  let shard = try? JSONDecoder().decode(UsageArchiveData.self, from: raw) else { continue }

            let wasLegacy = peek.schemaVersion < UsageArchiveData.currentSchema
            var monthOnlyShard = UsageArchiveData()
            for (src, srcDays) in shard.sources {
                let valid = srcDays.filter { AppDate.isValidDayKey($0.key) }
                guard !valid.isEmpty else { continue }
                var bucket = loaded.sources[src] ?? [:]
                bucket.merge(valid) { existing, _ in existing }
                loaded.sources[src] = bucket
                let matchingMonth = valid.filter { $0.key.hasPrefix(monthKey + "-") }
                if !matchingMonth.isEmpty {
                    monthOnlyShard.sources[src] = matchingMonth
                }
            }
            if !monthOnlyShard.isEmpty {
                loadedByMonth[monthKey] = monthOnlyShard
                loadedSchemaByMonth[monthKey] = peek.schemaVersion
            }
            if wasLegacy {
                migratedMonths.insert(monthKey)
            }
        }
        if droppedStale { UserDefaults.standard.removeObject(forKey: "archiveSweptThrough") }
        data = loaded
        persistedShardsByMonth = loadedByMonth
        persistedSchemaByMonth = loadedSchemaByMonth
        if !migratedMonths.isEmpty {
            lock.withLock {
                persistMonthsLocked(migratedMonths)
            }
        }
    }

    var dayCount: Int { dayCount(for: [.antigravity]) }

    func dayCount(for sources: Set<AgentSource> = [.antigravity]) -> Int {
        lock.withLock {
            var uniqueDays = Set<String>()
            for src in sources {
                for key in (data.sources[src]?.keys ?? [:].keys) where AppDate.isValidDayKey(key) {
                    uniqueDays.insert(key)
                }
            }
            return uniqueDays.count
        }
    }

    func yearSeconds(year: Int, sources: Set<AgentSource> = [.antigravity]) -> [String: Int] {
        lock.withLock { UsageArchiveLogic.yearSeconds(data, year: year, sources: sources) }
    }

    @discardableResult
    func mergeYearSeconds(_ days: [String: Int], for source: AgentSource = .antigravity) -> Set<String> {
        lock.withLock {
            persistLocked(UsageArchiveLogic.mergeYearSeconds(days, into: &data, for: source))
        }
    }

    @discardableResult
    func merge(daily: [DailyUsage]?, time: TimeData?, for source: AgentSource = .antigravity, timeZoneId: String? = nil) -> Set<String> {
        mergeDetailed(daily: daily, time: time, for: source, timeZoneId: timeZoneId).changedMonths
    }

    func mergeDetailed(
        daily: [DailyUsage]?,
        time: TimeData?,
        for source: AgentSource = .antigravity,
        timeZoneId: String? = nil,
        scanStatus: SourceScanStatus = .complete,
        coveredRange: (start: String, end: String)? = nil,
        partialDayKeys: Set<String> = []
    ) -> (changedMonths: Set<String>, changedTimeDays: Set<String>) {
        lock.withLock {
            let dailyChanged = UsageArchiveLogic.mergeDaily(daily, into: &data, for: source)
            let timeChanged = UsageArchiveLogic.mergeTime(
                time,
                into: &data,
                for: source,
                timeZoneId: timeZoneId,
                scanStatus: scanStatus,
                coveredRange: coveredRange,
                partialDayKeys: partialDayKeys
            )
            let months = persistLocked(dailyChanged.union(timeChanged))
            return (months, timeChanged)
        }
    }

    @discardableResult
    func mergeEphemeralLocal(daily: [DailyUsage]?, time: TimeData?, for source: AgentSource = .antigravity, timeZoneId: String? = nil) -> Set<String> {
        mergeEphemeralLocalDetailed(daily: daily, time: time, for: source, timeZoneId: timeZoneId).changedMonths
    }

    func mergeEphemeralLocalDetailed(
        daily: [DailyUsage]?,
        time: TimeData?,
        for source: AgentSource = .antigravity,
        timeZoneId: String? = nil,
        scanStatus: SourceScanStatus = .complete,
        coveredRange: (start: String, end: String)? = nil,
        partialDayKeys: Set<String> = []
    ) -> (changedMonths: Set<String>, changedTimeDays: Set<String>) {
        lock.withLock {
            let dailyChanged = UsageArchiveLogic.mergeDaily(daily, into: &ephemeralLocalData, for: source)
            let timeChanged = UsageArchiveLogic.mergeTime(
                time,
                into: &ephemeralLocalData,
                for: source,
                timeZoneId: timeZoneId,
                scanStatus: scanStatus,
                coveredRange: coveredRange,
                partialDayKeys: partialDayKeys
            )
            return (monthKeys(from: dailyChanged.union(timeChanged)), timeChanged)
        }
    }

    /// Deterministic test barrier ensuring all queued archive disk writes have completed on `ioQueue` (S5).
    func flushPendingWritesForTesting() {
        ioQueue.sync {}
    }

    var hasPendingDiskWrites: Bool {
        lock.withLock { !dirtyPendingMonths.isEmpty }
    }

    func retryPendingDiskWrites() {
        lock.withLock {
            guard !dirtyPendingMonths.isEmpty else { return }
            scheduleDirtyPersistenceLocked()
        }
    }

    func clearEphemeralLocal() {
        lock.withLock { ephemeralLocalData = UsageArchiveData() }
    }

    func overlay(
        mergingDaily daily: [DailyUsage]?,
        time: TimeData?,
        for source: AgentSource = .antigravity,
        yearMonth: String,
        sources: Set<AgentSource> = [.antigravity]
    ) -> (daily: [DailyUsage], timeDays: [String: DayTimeUsage]) {
        lock.withLock {
            let changed = UsageArchiveLogic.mergeDaily(daily, into: &data, for: source)
                .union(UsageArchiveLogic.mergeTime(time, into: &data, for: source))
            _ = persistLocked(changed)
            return (
                UsageArchiveLogic.dailyBreakdown(data, yearMonth: yearMonth, sources: sources),
                UsageArchiveLogic.timeDays(data, yearMonth: yearMonth, sources: sources)
            )
        }
    }

    func readOverlay(sources: Set<AgentSource>, yearMonth: String) -> (daily: [DailyUsage], timeDays: [String: DayTimeUsage]) {
        lock.withLock {
            (
                UsageArchiveLogic.dailyBreakdown(data, yearMonth: yearMonth, sources: sources),
                UsageArchiveLogic.timeDays(data, yearMonth: yearMonth, sources: sources)
            )
        }
    }

    func readTimeDaysInRange(source: AgentSource, startDayKey: String, endDayKey: String) -> [String: DayTimeUsage] {
        lock.withLock {
            UsageArchiveLogic.timeDaysInRange(data, startDayKey: startDayKey, endDayKey: endDayKey, source: source)
        }
    }

    func readTimeDaysDetailedInRange(source: AgentSource, startDayKey: String, endDayKey: String) -> [String: ArchivedDayTimeEntry] {
        lock.withLock {
            UsageArchiveLogic.timeDaysDetailedInRange(data, startDayKey: startDayKey, endDayKey: endDayKey, source: source)
        }
    }

    func readTimeDaysDetailedPadded(source: AgentSource, startDayKey: String, endDayKey: String) -> [String: ArchivedDayTimeEntry] {
        lock.withLock {
            UsageArchiveLogic.timeDaysDetailedPadded(data, startDayKey: startDayKey, endDayKey: endDayKey, source: source)
        }
    }

    func readYearTimeDays(source: AgentSource, year: Int) -> [String: DayTimeUsage] {
        lock.withLock {
            UsageArchiveLogic.yearTimeDays(data, year: year, source: source)
        }
    }

    func readYearTimeDaysDetailed(source: AgentSource, year: Int) -> [String: ArchivedDayTimeEntry] {
        lock.withLock {
            UsageArchiveLogic.yearTimeDaysDetailed(data, year: year, source: source)
        }
    }

    func readYearTimeDaysDetailedPadded(source: AgentSource, year: Int) -> [String: ArchivedDayTimeEntry] {
        lock.withLock {
            UsageArchiveLogic.yearTimeDaysDetailedPadded(data, year: year, source: source)
        }
    }

    // MARK: - Local-Only Export for Cloud Sync (NEVER Includes Remote Peer Data)

    func allLocalMonthKeys(useDiskArchive: Bool = true) -> Set<String> {
        lock.withLock {
            allMonthKeysLocked(in: useDiskArchive ? data : ephemeralLocalData)
        }
    }

    func earliestRebuildDay(for source: AgentSource) -> String? {
        lock.withLock { data.earliestRebuildDay(for: source) }
    }

    func exportMonthShards(
        _ months: Set<String>? = nil, useDiskArchive: Bool = true, policy: SyncExportPolicy
    ) -> [String: UsageArchiveData] {
        lock.withLock {
            let local = useDiskArchive ? data : ephemeralLocalData
            let targets = months ?? allMonthKeysLocked(in: local)
            var out: [String: UsageArchiveData] = [:]
            for month in targets {
                let shard = policy.shard(local, month: month)
                if !shard.isEmpty { out[month] = shard }
            }
            return out
        }
    }

    // MARK: - Isolated Remote Peer Device Cache & Read-Time Unified Projections

    var hasRemoteDeviceData: Bool {
        lock.withLock { !remoteDevices.isEmpty }
    }

    func setRemoteDeviceShards(_ shards: [String: UsageArchiveData], excludingDeviceIds: Set<String> = []) {
        lock.withLock {
            var filtered: [String: UsageArchiveData] = [:]
            filtered.reserveCapacity(shards.count)
            for (deviceId, shard) in shards {
                guard AGYLocator.isSafeDeviceId(deviceId),
                      !excludingDeviceIds.contains(deviceId),
                      !shard.isEmpty else { continue }
                filtered[deviceId] = shard
            }
            remoteDevices = filtered
        }
    }

    func removeRemoteDeviceShard(deviceId: String) {
        lock.withLock {
            _ = remoteDevices.removeValue(forKey: deviceId)
        }
    }

    func clearRemoteDeviceShards() {
        lock.withLock {
            remoteDevices.removeAll()
        }
    }

    func remoteDeviceShardsSnapshot() -> [String: UsageArchiveData] {
        lock.withLock { remoteDevices }
    }

    func readUnifiedOverlay(
        sources: Set<AgentSource>,
        yearMonth: String,
        includeLocalArchive: Bool = true,
        excludingDeviceIds: Set<String> = []
    ) -> (daily: [DailyUsage], timeDays: [String: DayTimeUsage]) {
        lock.withLock {
            let localData = includeLocalArchive ? data : UsageArchiveData()
            return (
                MultiDeviceArchiveLogic.dailyBreakdown(
                    local: localData,
                    remoteDevices: remoteDevices,
                    yearMonth: yearMonth,
                    sources: sources,
                    excludingDeviceIds: excludingDeviceIds
                ),
                MultiDeviceArchiveLogic.timeDays(
                    local: localData,
                    remoteDevices: remoteDevices,
                    yearMonth: yearMonth,
                    sources: sources,
                    excludingDeviceIds: excludingDeviceIds
                )
            )
        }
    }

    func unifiedYearSeconds(
        year: Int,
        sources: Set<AgentSource> = [.antigravity],
        includeLocalArchive: Bool = true,
        excludingDeviceIds: Set<String> = []
    ) -> [String: Int] {
        lock.withLock {
            let localData = includeLocalArchive ? data : UsageArchiveData()
            return MultiDeviceArchiveLogic.yearSeconds(
                local: localData,
                remoteDevices: remoteDevices,
                year: year,
                sources: sources,
                excludingDeviceIds: excludingDeviceIds
            )
        }
    }

    func overlayCurrentMonth(
        localDaily: [DailyUsage]?,
        localTime: TimeData?,
        localToday: PeriodUsage,
        localWeek: PeriodUsage,
        localMonth: PeriodUsage,
        yearMonth: String,
        todayKey: String,
        weekStartKey: String,
        weekEndKey: String,
        usageSources: Set<AgentSource>,
        timeSources: Set<AgentSource>,
        gapMinutes: Int = 10,
        excludingDeviceIds: Set<String> = []
    ) -> CurrentMonthBundle {
        lock.withLock {
            MultiDeviceArchiveLogic.overlayCurrentMonth(
                localDaily: localDaily,
                localTime: localTime,
                localToday: localToday,
                localWeek: localWeek,
                localMonth: localMonth,
                remoteDevices: remoteDevices,
                yearMonth: yearMonth,
                todayKey: todayKey,
                weekStartKey: weekStartKey,
                weekEndKey: weekEndKey,
                usageSources: usageSources,
                timeSources: timeSources,
                gapMinutes: gapMinutes,
                excludingDeviceIds: excludingDeviceIds
            )
        }
    }

    func combineHistoricalScanWithRemote(
        localDaily: [DailyUsage]?,
        localTime: TimeData?,
        localMonth: PeriodUsage,
        yearMonth: String,
        usageSources: Set<AgentSource>,
        timeSources: Set<AgentSource>,
        gapMinutes: Int = 10,
        excludingDeviceIds: Set<String> = []
    ) -> (month: PeriodUsage, daily: [DailyUsage]?, time: TimeData?) {
        lock.withLock {
            guard !remoteDevices.isEmpty else {
                return (localMonth, localDaily, localTime)
            }
            let unifiedMonth = MultiDeviceArchiveLogic.combineLocalAndRemotePeriod(
                local: localMonth,
                remoteDevices: remoteDevices,
                yearMonth: yearMonth,
                sources: usageSources,
                excludingDeviceIds: excludingDeviceIds
            )
            let unifiedDaily = MultiDeviceArchiveLogic.combineLocalAndRemoteDaily(
                local: localDaily,
                remoteDevices: remoteDevices,
                yearMonth: yearMonth,
                sources: usageSources,
                excludingDeviceIds: excludingDeviceIds
            )
            let unifiedTime = MultiDeviceArchiveLogic.combineLocalAndRemoteTime(
                local: localTime,
                remoteDevices: remoteDevices,
                yearMonth: yearMonth,
                sources: timeSources,
                gapMinutes: gapMinutes,
                excludingDeviceIds: excludingDeviceIds
            )
            return (unifiedMonth, unifiedDaily, unifiedTime)
        }
    }

    func combineLocalYearDaysWithRemote(
        localDays: [String: DayTimeUsage],
        year: Int,
        sources: Set<AgentSource>,
        excludingDeviceIds: Set<String> = []
    ) -> [String: Int] {
        lock.withLock {
            MultiDeviceArchiveLogic.combineLocalAndRemoteYearSeconds(
                localDays: localDays,
                remoteDevices: remoteDevices,
                year: year,
                sources: sources,
                excludingDeviceIds: excludingDeviceIds
            )
        }
    }

    func clear() {
        lock.withLock {
            persistGeneration &+= 1
            data = UsageArchiveData()
            ephemeralLocalData = UsageArchiveData()
            persistedShardsByMonth.removeAll()
            persistedSchemaByMonth.removeAll()
            dirtyPendingMonths.removeAll()
            let hooks = diskIOHooks
            ioQueue.async { [shardDir] in
                for file in (try? FileManager.default.contentsOfDirectory(at: shardDir, includingPropertiesForKeys: nil)) ?? []
                where file.pathExtension == "json" {
                    if let removeHook = hooks.removeItem {
                        try? removeHook(file)
                    } else {
                        try? FileManager.default.removeItem(at: file)
                    }
                }
            }
        }
    }

    private func monthKeys(from changedDays: Set<String>) -> Set<String> {
        Set(changedDays.filter(AppDate.isValidDayKey).map { String($0.prefix(7)) }.filter(AppDate.isValidMonthKey))
    }

    private func allMonthKeysLocked(in archiveData: UsageArchiveData) -> Set<String> {
        var months = Set<String>()
        for srcDays in archiveData.sources.values {
            for dayKey in srcDays.keys where AppDate.isValidDayKey(dayKey) {
                let ym = String(dayKey.prefix(7))
                if AppDate.isValidMonthKey(ym) { months.insert(ym) }
            }
        }
        return months
    }

    @discardableResult
    private func persistLocked(_ changedDays: Set<String>) -> Set<String> {
        let months = monthKeys(from: changedDays)
        persistMonthsLocked(months)
        return months
    }

    /// Crash-safe two-phase local shard persistence (R7 P0-3):
    /// - Reuses `SyncExportPolicy.planTwoPhaseWrites`: Phase 1 writes all additive/destination shards (plus
    ///   non-destructive additive staging shards for bidirectional cross-month migrations); Phase 2 trims/deletes
    ///   source shards ONLY AFTER 100% of Phase 1 writes succeed!
    /// - Tracks every unpersisted/failed month in `dirtyPendingMonths` so a subsequent scan/merge retries cleanly
    ///   even when `changedMonths` is empty!
    private func persistMonthsLocked(_ months: Set<String>) {
        dirtyPendingMonths.formUnion(months.filter(AppDate.isValidMonthKey))
        guard !dirtyPendingMonths.isEmpty else { return }
        scheduleDirtyPersistenceLocked()
    }

    private func scheduleDirtyPersistenceLocked() {
        let gen = persistGeneration
        ioQueue.async { [weak self] in
            guard let self else { return }
            self.executeTwoPhaseDiskPersist(expectedGeneration: gen)
        }
    }

    private func executeTwoPhaseDiskPersist(expectedGeneration gen: UInt64) {
        let allSources = Set(AgentSource.allCases)
        let policy = SyncExportPolicy(enabledSources: allSources)

        let snapshot: (
            plan: SyncExportPolicy.TwoPhaseShardWritePlan,
            targetByMonth: [String: UsageArchiveData],
            hooks: DiskIOHooks
        )? = lock.withLock {
            guard persistGeneration == gen, !dirtyPendingMonths.isEmpty else { return nil }
            let months = dirtyPendingMonths
            var existingByMonth: [String: UsageArchiveData] = [:]
            var existingSchemaByMonth: [String: Int] = [:]
            var targetByMonth: [String: UsageArchiveData] = [:]
            for m in months {
                if let prev = persistedShardsByMonth[m] {
                    existingByMonth[m] = prev
                    existingSchemaByMonth[m] = persistedSchemaByMonth[m] ?? UsageArchiveData.currentSchema
                }
                targetByMonth[m] = data.monthShard(m, sources: allSources)
            }
            let plan = policy.planTwoPhaseWrites(
                existingByMonth: existingByMonth,
                existingSchemaByMonth: existingSchemaByMonth,
                mergedByMonth: targetByMonth
            )
            // Clear any dirty months that already match durable on-disk state (no writes needed).
            let plannedMonths = Set(plan.phase1Shards.keys).union(plan.phase2Shards.keys)
            for m in months where !plannedMonths.contains(m) {
                dirtyPendingMonths.remove(m)
            }
            if plannedMonths.isEmpty { return nil }
            return (plan, targetByMonth, diskIOHooks)
        }

        guard let (plan, targetByMonth, hooks) = snapshot else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        func commitSingleShard(month: String, shard: UsageArchiveData, isFinalForMonth: Bool) -> Bool {
            let stillCurrent = lock.withLock { persistGeneration == gen }
            guard stillCurrent else { return false }
            let url = shardDir.appendingPathComponent("\(month).json")
            do {
                if shard.isEmpty {
                    if let removeHook = hooks.removeItem {
                        try removeHook(url)
                    } else if FileManager.default.fileExists(atPath: url.path) {
                        try FileManager.default.removeItem(at: url)
                    }
                } else {
                    let encoded = try encoder.encode(shard)
                    if let writeHook = hooks.writeData {
                        try writeHook(encoded, url)
                    } else {
                        try encoded.write(to: url, options: .atomic)
                    }
                }
            } catch {
                // Leave `month` in `dirtyPendingMonths` and abort dependent Phase 2 writes!
                return false
            }

            lock.withLock {
                guard persistGeneration == gen else { return }
                if shard.isEmpty {
                    persistedShardsByMonth.removeValue(forKey: month)
                    persistedSchemaByMonth.removeValue(forKey: month)
                } else {
                    persistedShardsByMonth[month] = shard
                    persistedSchemaByMonth[month] = UsageArchiveData.currentSchema
                }
                if isFinalForMonth,
                   let plannedFinal = targetByMonth[month],
                   data.monthShard(month, sources: allSources) == plannedFinal {
                    dirtyPendingMonths.remove(month)
                }
            }
            return true
        }

        // Phase 1: Write ALL additive/receiving shards (plus bidirectional non-destructive staging shards) FIRST!
        // If ANY Phase 1 write fails, STOP IMMEDIATELY so NO trimmed source shard is modified or deleted on disk!
        for month in plan.phase1Shards.keys.sorted() {
            guard let shard = plan.phase1Shards[month] else { continue }
            let isFinal = (plan.phase2Shards[month] == nil)
            if !commitSingleShard(month: month, shard: shard, isFinalForMonth: isFinal) {
                return
            }
        }

        // Phase 2: ONLY after 100% of Phase 1 writes succeeded cleanly, finalize/trim/delete source shards!
        for month in plan.phase2Shards.keys.sorted() {
            guard let shard = plan.phase2Shards[month] else { continue }
            if !commitSingleShard(month: month, shard: shard, isFinalForMonth: true) {
                return
            }
        }
    }
}
