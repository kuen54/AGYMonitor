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

    private let lock = NSLock()
    private var data = UsageArchiveData()
    private var ephemeralLocalData = UsageArchiveData()
    private var remoteDevices: [String: UsageArchiveData] = [:]
    private let shardDir: URL
    private let ioQueue = DispatchQueue(label: "com.kuen54.AGYMonitor.archive-io", qos: .utility)

    init(shardDir overrideDir: URL? = nil) {
        let fm = FileManager.default
        shardDir = overrideDir ?? URL(fileURLWithPath: AGYLocator.archiveDir(home: NSHomeDirectory()), isDirectory: true)
        try? fm.createDirectory(at: shardDir, withIntermediateDirectories: true)

        var loaded = UsageArchiveData()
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
            for (src, srcDays) in shard.sources {
                let valid = srcDays.filter { AppDate.isValidDayKey($0.key) }
                guard !valid.isEmpty else { continue }
                var bucket = loaded.sources[src] ?? [:]
                bucket.merge(valid) { existing, _ in existing }
                loaded.sources[src] = bucket
            }
            if wasLegacy {
                migratedMonths.insert(monthKey)
            }
        }
        if droppedStale { UserDefaults.standard.removeObject(forKey: "archiveSweptThrough") }
        data = loaded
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
    func merge(daily: [DailyUsage]?, time: TimeData?, for source: AgentSource = .antigravity) -> Set<String> {
        lock.withLock {
            let changed = UsageArchiveLogic.mergeDaily(daily, into: &data, for: source)
                .union(UsageArchiveLogic.mergeTime(time, into: &data, for: source))
            return persistLocked(changed)
        }
    }

    @discardableResult
    func mergeEphemeralLocal(daily: [DailyUsage]?, time: TimeData?, for source: AgentSource = .antigravity) -> Set<String> {
        lock.withLock {
            let changed = UsageArchiveLogic.mergeDaily(daily, into: &ephemeralLocalData, for: source)
                .union(UsageArchiveLogic.mergeTime(time, into: &ephemeralLocalData, for: source))
            return monthKeys(from: changed)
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

    // MARK: - Local-Only Export for Cloud Sync (NEVER Includes Remote Peer Data)

    func allLocalMonthKeys(useDiskArchive: Bool = true) -> Set<String> {
        lock.withLock {
            allMonthKeysLocked(in: useDiskArchive ? data : ephemeralLocalData)
        }
    }

    func exportMonthShards(_ months: Set<String>? = nil, useDiskArchive: Bool = true) -> [String: UsageArchiveData] {
        lock.withLock {
            let sourceArchive = useDiskArchive ? data : ephemeralLocalData
            let targetMonths: Set<String>
            if let requested = months {
                targetMonths = Set(requested.filter(AppDate.isValidMonthKey))
            } else {
                targetMonths = allMonthKeysLocked(in: sourceArchive)
            }
            var out: [String: UsageArchiveData] = [:]
            out.reserveCapacity(targetMonths.count)
            for monthKey in targetMonths {
                let prefix = monthKey + "-"
                var monthSources: [AgentSource: [String: ArchivedDay]] = [:]
                for (src, srcDays) in sourceArchive.sources {
                    let filtered = srcDays.filter { AppDate.isValidDayKey($0.key) && $0.key.hasPrefix(prefix) }
                    if !filtered.isEmpty { monthSources[src] = filtered }
                }
                if !monthSources.isEmpty {
                    out[monthKey] = UsageArchiveData(schemaVersion: UsageArchiveData.currentSchema, sources: monthSources)
                }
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
            data = UsageArchiveData()
            ephemeralLocalData = UsageArchiveData()
            ioQueue.async { [shardDir] in
                for file in (try? FileManager.default.contentsOfDirectory(at: shardDir, includingPropertiesForKeys: nil)) ?? []
                where file.pathExtension == "json" {
                    try? FileManager.default.removeItem(at: file)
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

    private func persistMonthsLocked(_ months: Set<String>) {
        guard !months.isEmpty else { return }
        let shards: [(String, UsageArchiveData)] = months.map { m in
            let prefix = m + "-"
            var monthSources: [AgentSource: [String: ArchivedDay]] = [:]
            for (src, srcDays) in data.sources {
                let filtered = srcDays.filter { AppDate.isValidDayKey($0.key) && $0.key.hasPrefix(prefix) }
                if !filtered.isEmpty { monthSources[src] = filtered }
            }
            return (m, UsageArchiveData(schemaVersion: UsageArchiveData.currentSchema, sources: monthSources))
        }
        ioQueue.async { [shardDir] in
            for (month, shard) in shards {
                let url = shardDir.appendingPathComponent("\(month).json")
                if shard.isEmpty {
                    try? FileManager.default.removeItem(at: url)
                } else if let encoded = try? JSONEncoder().encode(shard) {
                    try? encoded.write(to: url, options: .atomic)
                }
            }
        }
    }
}
