import Foundation

/// Month-sharded durable usage archive under `~/Library/Application Support/AGYMonitor/archive/`.
final class UsageArchive {
    private let lock = NSLock()
    private var data = UsageArchiveData()
    private let shardDir: URL
    private let ioQueue = DispatchQueue(label: "com.kuen54.AGYMonitor.archive-io", qos: .utility)

    init() {
        let fm = FileManager.default
        shardDir = URL(fileURLWithPath: AGYLocator.archiveDir(home: NSHomeDirectory()), isDirectory: true)
        try? fm.createDirectory(at: shardDir, withIntermediateDirectories: true)

        var loaded = UsageArchiveData()
        var droppedStale = false
        for file in (try? fm.contentsOfDirectory(at: shardDir, includingPropertiesForKeys: nil)) ?? []
        where file.pathExtension == "json" {
            guard AppDate.isValidMonthKey(file.deletingPathExtension().lastPathComponent),
                  let raw = try? Data(contentsOf: file),
                  let shard = try? JSONDecoder().decode(UsageArchiveData.self, from: raw) else { continue }
            if shard.schemaVersion < UsageArchiveData.currentSchema {
                try? fm.removeItem(at: file)
                droppedStale = true
            } else if shard.schemaVersion <= UsageArchiveData.currentSchema {
                loaded.days.merge(shard.days.filter { AppDate.isValidDayKey($0.key) }) { a, _ in a }
            }
        }
        if droppedStale { UserDefaults.standard.removeObject(forKey: "archiveSweptThrough") }
        data = loaded
    }

    var dayCount: Int { dayCount(for: [.antigravity]) }
    func dayCount(for sources: Set<AgentSource> = [.antigravity]) -> Int { lock.withLock { data.days.count } }
    func yearSeconds(year: Int, sources: Set<AgentSource> = [.antigravity]) -> [String: Int] { lock.withLock { UsageArchiveLogic.yearSeconds(data, year: year) } }
    func mergeYearSeconds(_ days: [String: Int], for source: AgentSource = .antigravity) { lock.withLock { persistLocked(UsageArchiveLogic.mergeYearSeconds(days, into: &data)) } }

    func merge(daily: [DailyUsage]?, time: TimeData?, for source: AgentSource = .antigravity) {
        lock.withLock {
            persistLocked(UsageArchiveLogic.mergeDaily(daily, into: &data).union(UsageArchiveLogic.mergeTime(time, into: &data)))
        }
    }

    func overlay(mergingDaily daily: [DailyUsage]?, time: TimeData?, for source: AgentSource = .antigravity, yearMonth: String, sources: Set<AgentSource> = [.antigravity]) -> (daily: [DailyUsage], timeDays: [String: DayTimeUsage]) {
        lock.withLock {
            persistLocked(UsageArchiveLogic.mergeDaily(daily, into: &data).union(UsageArchiveLogic.mergeTime(time, into: &data)))
            return (UsageArchiveLogic.dailyBreakdown(data, yearMonth: yearMonth), UsageArchiveLogic.timeDays(data, yearMonth: yearMonth))
        }
    }

    func readOverlay(sources: Set<AgentSource>, yearMonth: String) -> (daily: [DailyUsage], timeDays: [String: DayTimeUsage]) {
        lock.withLock {
            (UsageArchiveLogic.dailyBreakdown(data, yearMonth: yearMonth), UsageArchiveLogic.timeDays(data, yearMonth: yearMonth))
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
        guard !months.isEmpty else { return }
        let shards = months.map { m in
            (m, UsageArchiveData(days: data.days.filter { AppDate.isValidDayKey($0.key) && $0.key.hasPrefix(m) }))
        }
        ioQueue.async { [shardDir] in
            for (month, shard) in shards {
                let url = shardDir.appendingPathComponent("\(month).json")
                if shard.days.isEmpty {
                    try? FileManager.default.removeItem(at: url)
                } else if let encoded = try? JSONEncoder().encode(shard) {
                    try? encoded.write(to: url, options: .atomic)
                }
            }
        }
    }
}
