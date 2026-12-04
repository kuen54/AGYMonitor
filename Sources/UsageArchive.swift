import Foundation

/// Month-sharded durable per-source usage archive under `~/Library/Application Support/AGYMonitor/archive/`.
final class UsageArchive {
    private struct SchemaVersionPeek: Decodable {
        let schemaVersion: Int
    }

    private let lock = NSLock()
    private var data = UsageArchiveData()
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

            let wasLegacy = peek.schemaVersion == 2 || peek.schemaVersion == 3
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

    func mergeYearSeconds(_ days: [String: Int], for source: AgentSource = .antigravity) {
        lock.withLock {
            persistLocked(UsageArchiveLogic.mergeYearSeconds(days, into: &data, for: source))
        }
    }

    func merge(daily: [DailyUsage]?, time: TimeData?, for source: AgentSource = .antigravity) {
        lock.withLock {
            let changed = UsageArchiveLogic.mergeDaily(daily, into: &data, for: source)
                .union(UsageArchiveLogic.mergeTime(time, into: &data, for: source))
            persistLocked(changed)
        }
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
            persistLocked(changed)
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

    func clear() {
        lock.withLock {
            data = UsageArchiveData()
            ioQueue.async { [shardDir] in
                for file in (try? FileManager.default.contentsOfDirectory(at: shardDir, includingPropertiesForKeys: nil)) ?? []
                where file.pathExtension == "json" {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }
    }

    private func persistLocked(_ changedDays: Set<String>) {
        let months = Set(changedDays.filter(AppDate.isValidDayKey).map { String($0.prefix(7)) }.filter(AppDate.isValidMonthKey))
        persistMonthsLocked(months)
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
