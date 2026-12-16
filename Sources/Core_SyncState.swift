import Foundation

// Pure multi-device cloud sync models, hardware-migration detection, and explicit state machine.
// Zero shadow booleans: all sync lifecycle, follow-up coalescing, debounce/throttle gates,
// hardware-migration prompt suppression, and remote-device visibility live in `CloudSyncState`.

/// Both sides of an own-device month merge must obey the same export authorization.
/// Remote peer data is never an input here.
public struct SyncExportPolicy: Equatable, Sendable {
    public let enabledSources: Set<AgentSource>

    public init(enabledSources: Set<AgentSource>) {
        self.enabledSources = enabledSources
    }

    public func shard(_ local: UsageArchiveData, month: String) -> UsageArchiveData {
        local.monthShard(month, sources: enabledSources)
    }

    private static func copyNonTimeFields(from day: ArchivedDay) -> ArchivedDay {
        ArchivedDay(
            models: day.models,
            timeSeconds: 0,
            timeIntervals: nil,
            utcIntervals: nil,
            timeZoneId: nil,
            timeIsEstimated: nil,
            extraTimeLayers: nil,
            cacheCliffs: day.cacheCliffs,
            cacheCliffCost: day.cacheCliffCost,
            workspaces: day.workspaces,
            pricingRevision: day.pricingRevision
        )
    }

    private static func mergeAuthorizedDays(
        from authorized: UsageArchiveData,
        into result: inout UsageArchiveData,
        monthPrefix: String?,
        sourceDayFilter: ((String) -> Bool)? = nil,
        targetDayFilter: ((String) -> Bool)? = nil
    ) {
        for (source, days) in authorized.sources {
            for (key, day) in days where AppDate.isValidDayKey(key) {
                if let p = monthPrefix, !key.hasPrefix(p) { continue }
                let hasNonTime = !day.models.isEmpty || !(day.workspaces?.isEmpty ?? true) || day.cacheCliffs > 0 || day.cacheCliffCost > 0
                if result.sources[source]?[key] == nil {
                    if hasNonTime {
                        // P0-03: Copy ONLY non-time fields here so `mergeArchivedDayTimeEntries` imports time EXACTLY ONCE!
                        result.sources[source, default: [:]][key] = copyNonTimeFields(from: day)
                    }
                } else if let daily = UsageArchiveLogic.buildDailyUsage(dateStr: key, day: day, source: source) {
                    UsageArchiveLogic.mergeDay(daily, into: &result, for: source, pricingRevision: day.pricingRevision)
                }
            }
            // Preserve v7 per-day `timeZoneId`, `utcIntervals`, `timeIsEstimated`, and `extraTimeLayers`,
            // restricting migration strictly to eligible incoming source days and verified target months (P0-03 + R6 M4 + S1)!
            UsageArchiveLogic.mergeArchivedDayTimeEntries(
                from: authorized,
                into: &result,
                for: source,
                monthPrefix: monthPrefix,
                sourceDayFilter: sourceDayFilter,
                targetDayFilter: targetDayFilter
            )
        }
    }

    public func mergeSameDeviceMonth(
        existing: UsageArchiveData, incoming: UsageArchiveData, month: String
    ) -> UsageArchiveData {
        var result = shard(existing, month: month)
        let authorized = shard(incoming, month: month)
        Self.mergeAuthorizedDays(from: authorized, into: &result, monthPrefix: month + "-")
        return result
    }

    /// Multi-month same-device merge for `CloudSyncService.push` (P0-03 + R6 M4 + R6 S1):
    /// - Restricts cross-month TZ migration strictly to days belonging to `incomingByMonth` (`sourceDayFilter`),
    ///   so loaded adjacent neighbor months NEVER cascade-migrate into unloaded ±2 months!
    /// - Restricts emitted target days & output shards strictly to `allowedTargetMonths` (verified loaded or confirmed absent)!
    public func mergeSameDeviceMonths(
        existingByMonth: [String: UsageArchiveData],
        incomingByMonth: [String: UsageArchiveData],
        allowedTargetMonths: Set<String>? = nil
    ) -> [String: UsageArchiveData] {
        let validIncomingMonths = Set(incomingByMonth.keys.filter(AppDate.isValidMonthKey))
        let validExistingMonths = Set(existingByMonth.keys.filter(AppDate.isValidMonthKey))
        let effectiveAllowedTargets: Set<String> = {
            if let explicit = allowedTargetMonths {
                return Set(explicit.filter(AppDate.isValidMonthKey))
            }
            var allowed = validIncomingMonths.union(validExistingMonths)
            for m in validIncomingMonths {
                if let prev = Self.offsetMonthKey(m, by: -1) { allowed.insert(prev) }
                if let next = Self.offsetMonthKey(m, by: 1) { allowed.insert(next) }
            }
            return allowed
        }()

        var combinedExisting = UsageArchiveData()
        for (month, raw) in existingByMonth where AppDate.isValidMonthKey(month) {
            let s = shard(raw, month: month)
            for (src, days) in s.sources {
                for (dk, day) in days {
                    combinedExisting.sources[src, default: [:]][dk] = day
                }
            }
        }
        var combinedIncoming = UsageArchiveData()
        for (month, raw) in incomingByMonth where AppDate.isValidMonthKey(month) {
            let s = shard(raw, month: month)
            for (src, days) in s.sources {
                for (dk, day) in days {
                    combinedIncoming.sources[src, default: [:]][dk] = day
                }
            }
        }
        Self.mergeAuthorizedDays(
            from: combinedIncoming,
            into: &combinedExisting,
            monthPrefix: nil,
            sourceDayFilter: { dk in validIncomingMonths.contains(String(dk.prefix(7))) },
            targetDayFilter: { dk in effectiveAllowedTargets.contains(String(dk.prefix(7))) }
        )

        var allMonths = Set<String>()
        for m in validExistingMonths where effectiveAllowedTargets.contains(m) { allMonths.insert(m) }
        for m in validIncomingMonths where effectiveAllowedTargets.contains(m) { allMonths.insert(m) }
        for (_, days) in combinedExisting.sources {
            for dk in days.keys where AppDate.isValidDayKey(dk) {
                let m = String(dk.prefix(7))
                if effectiveAllowedTargets.contains(m) {
                    allMonths.insert(m)
                }
            }
        }

        var out: [String: UsageArchiveData] = [:]
        out.reserveCapacity(allMonths.count)
        for m in allMonths.sorted() {
            let sh = combinedExisting.monthShard(m, sources: enabledSources)
            if !sh.isEmpty || existingByMonth[m] != nil {
                out[m] = sh
            }
        }
        return out
    }

    /// Crash-safe two-phase write plan for multi-month Cloud Sync pushes (R6 M5):
    /// - `phase1Shards` are strictly non-destructive/additive (all pure receiver shards + additive staging shards for bidirectional transfers).
    /// - `phase2Shards` finalize trimmed source shards ONLY AFTER every Phase 1 destination shard is durably written.
    public struct TwoPhaseShardWritePlan: Equatable, Sendable {
        public let phase1Shards: [String: UsageArchiveData]
        public let phase2Shards: [String: UsageArchiveData]

        public init(phase1Shards: [String: UsageArchiveData], phase2Shards: [String: UsageArchiveData]) {
            self.phase1Shards = phase1Shards
            self.phase2Shards = phase2Shards
        }
    }

    /// Returns `true` iff `next` removes, shrinks, or replaces any existing day/timezone/layer in `previous`
    /// (meaning `next` MUST wait for Phase 2 after all migrated destination shards are durably persisted; R6 M5).
    public static func shardDropsOrReplacesExistingData(
        previous: UsageArchiveData,
        next: UsageArchiveData
    ) -> Bool {
        for (src, prevDays) in previous.sources {
            let nextDays = next.sources[src] ?? [:]
            for (dk, prevDay) in prevDays where AppDate.isValidDayKey(dk) {
                guard let nextDay = nextDays[dk] else {
                    if prevDay.hasAnyTimeData || !prevDay.models.isEmpty || !(prevDay.workspaces?.isEmpty ?? true) || prevDay.cacheCliffs > 0 || prevDay.cacheCliffCost > 0 {
                        return true
                    }
                    continue
                }
                if prevDay.hasPrimaryTimeData {
                    if !nextDay.hasPrimaryTimeData { return true }
                    if nextDay.timeSeconds < prevDay.timeSeconds { return true }
                    if prevDay.timeZoneId != nextDay.timeZoneId { return true }
                    if let pIvs = prevDay.timeIntervals, !pIvs.isEmpty {
                        let nIvs = nextDay.timeIntervals ?? []
                        if !ExternalParsersLogic.intervalsCover(nIvs, target: pIvs) { return true }
                    }
                    if let pUTC = prevDay.utcIntervals, !pUTC.isEmpty {
                        let nUTC = nextDay.utcIntervals ?? []
                        if !ExternalParsersLogic.utcIntervalsCover(nUTC, target: pUTC) { return true }
                    }
                }
                for pLayer in prevDay.extraTimeLayers ?? [] {
                    let stillPresent = (nextDay.extraTimeLayers ?? []).contains(pLayer)
                        || (nextDay.timeZoneId == pLayer.timeZoneId
                            && nextDay.timeSeconds >= pLayer.timeSeconds
                            && (pLayer.timeIntervals == nil || ExternalParsersLogic.intervalsCover(nextDay.timeIntervals ?? [], target: pLayer.timeIntervals ?? []))
                            && (pLayer.utcIntervals == nil || ExternalParsersLogic.utcIntervalsCover(nextDay.utcIntervals ?? [], target: pLayer.utcIntervals ?? [])))
                    if !stillPresent { return true }
                }
                for (mk, pm) in prevDay.models {
                    guard let nm = nextDay.models[mk] else { return true }
                    if nm.totalTokens < pm.totalTokens || nm.messages < pm.messages || nm.cost + 1e-9 < pm.cost {
                        return true
                    }
                }
            }
        }
        return false
    }

    /// Builds a strictly non-destructive Phase 1 staging shard preserving every existing primary & extra layer
    /// from `previous` alongside every added/migrated record from `final` (for crash-safe bidirectional transfers; R6 M5).
    public func buildAdditiveStagingShard(
        previous: UsageArchiveData,
        final: UsageArchiveData,
        month: String
    ) -> UsageArchiveData {
        var staged = shard(previous, month: month)
        let target = shard(final, month: month)
        for (src, targetDays) in target.sources {
            var bucket = staged.sources[src] ?? [:]
            for (dk, tDay) in targetDays where AppDate.isValidDayKey(dk) {
                guard var cur = bucket[dk] else {
                    bucket[dk] = tDay
                    continue
                }
                if let daily = UsageArchiveLogic.buildDailyUsage(dateStr: dk, day: tDay, source: src) {
                    var tmp = UsageArchiveData(sources: [src: [dk: cur]])
                    UsageArchiveLogic.mergeDay(daily, into: &tmp, for: src, pricingRevision: tDay.pricingRevision)
                    if let updated = tmp.sources[src]?[dk] { cur = updated }
                }
                // Preserve existing `cur` primary untouched; store any differing `tDay` primary/extra layers in `extraTimeLayers`!
                if tDay.hasPrimaryTimeData {
                    if !cur.hasPrimaryTimeData {
                        cur.timeSeconds = tDay.timeSeconds
                        cur.timeIntervals = tDay.timeIntervals
                        cur.utcIntervals = tDay.utcIntervals
                        cur.timeZoneId = tDay.timeZoneId
                        cur.timeIsEstimated = tDay.timeIsEstimated
                    } else if cur.timeZoneId == tDay.timeZoneId
                                && cur.timeSeconds == tDay.timeSeconds
                                && cur.timeIntervals == tDay.timeIntervals
                                && cur.utcIntervals == tDay.utcIntervals {
                        // Already identical
                    } else {
                        let layer = ArchivedTimeLayer(
                            timeSeconds: tDay.timeSeconds,
                            timeIntervals: tDay.timeIntervals,
                            utcIntervals: tDay.utcIntervals,
                            timeZoneId: tDay.timeZoneId,
                            timeIsEstimated: tDay.timeIsEstimated
                        )
                        var layers = cur.extraTimeLayers ?? []
                        if !layers.contains(layer) {
                            layers.append(layer)
                            cur.extraTimeLayers = layers
                        }
                    }
                }
                for layer in tDay.extraTimeLayers ?? [] {
                    var layers = cur.extraTimeLayers ?? []
                    if !layers.contains(layer) {
                        layers.append(layer)
                        cur.extraTimeLayers = layers
                    }
                }
                bucket[dk] = cur
            }
            if !bucket.isEmpty { staged.sources[src] = bucket }
        }
        return staged
    }

    /// Computes a two-phase crash-safe write plan from `existingByMonth` -> `mergedByMonth` (R6 M5):
    /// - Pure additive/receiver shards write in Phase 1.
    /// - Trimmed source shards wait for Phase 2 (and if ≥2 shards are trimmed in a bidirectional transfer,
    ///   each trimmed shard first writes a non-destructive additive staging shard in Phase 1 so no crash or
    ///   cancellation at any write boundary can lose data!).
    public func planTwoPhaseWrites(
        existingByMonth: [String: UsageArchiveData],
        existingSchemaByMonth: [String: Int],
        mergedByMonth: [String: UsageArchiveData]
    ) -> TwoPhaseShardWritePlan {
        var dirtyMonths: [String] = []
        var trimmedMonths: [String] = []
        var additiveMonths: [String] = []

        for m in mergedByMonth.keys.sorted() where AppDate.isValidMonthKey(m) {
            guard let finalShard = mergedByMonth[m] else { continue }
            if let prev = existingByMonth[m],
               existingSchemaByMonth[m] == UsageArchiveData.currentSchema,
               finalShard == prev {
                continue
            }
            if finalShard.isEmpty && existingByMonth[m] == nil {
                continue
            }
            dirtyMonths.append(m)
            if let prev = existingByMonth[m],
               Self.shardDropsOrReplacesExistingData(previous: prev, next: finalShard) {
                trimmedMonths.append(m)
            } else {
                additiveMonths.append(m)
            }
        }

        var phase1: [String: UsageArchiveData] = [:]
        var phase2: [String: UsageArchiveData] = [:]

        for m in additiveMonths {
            if let finalShard = mergedByMonth[m] {
                phase1[m] = finalShard
            }
        }

        let isBidirectionalTrim = trimmedMonths.count >= 2
        for m in trimmedMonths {
            guard let finalShard = mergedByMonth[m] else { continue }
            if isBidirectionalTrim, let prev = existingByMonth[m] {
                let staged = buildAdditiveStagingShard(previous: prev, final: finalShard, month: m)
                if staged != prev {
                    phase1[m] = staged
                }
            }
            phase2[m] = finalShard
        }

        return TwoPhaseShardWritePlan(phase1Shards: phase1, phase2Shards: phase2)
    }

    /// Shifts a valid `"YYYY-MM"` month key by `deltaMonths` (`-1` or `+1`).
    public static func offsetMonthKey(_ monthKey: String, by deltaMonths: Int) -> String? {
        guard AppDate.isValidMonthKey(monthKey),
              let y = Int(monthKey.prefix(4)),
              let m = Int(monthKey.suffix(2)) else { return nil }
        let total = y * 12 + (m - 1) + deltaMonths
        let ny = total / 12
        let nm = (total % 12) + 1
        guard (1970...9998).contains(ny), (1...12).contains(nm) else { return nil }
        return String(format: "%04d-%02d", ny, nm)
    }
}

public enum CloudSyncTiming {
    /// Debounce delay before pushing dirty local archive months to the sync folder.
    public static let localPushDebounceSeconds: Double = 5.0
    /// Debounce delay after a remote filesystem change notification before pulling peer shards.
    public static let remoteChangeDebounceSeconds: Double = 1.5
    /// Minimum interval between automatic panel-open / system-wake pull refreshes.
    public static let autoPullThrottleSeconds: Double = 30.0
}

public enum CloudSyncDestination: Codable, Equatable, Hashable, Sendable {
    case iCloudDrive
    case customFolder(path: String)

    public var isICloudDrive: Bool {
        if case .iCloudDrive = self { return true }
        return false
    }

    public var customFolderPath: String? {
        if case .customFolder(let path) = self { return CoreKit.nonEmpty(path) }
        return nil
    }

    public var storageKindRawValue: String {
        switch self {
        case .iCloudDrive: "icloud"
        case .customFolder: "customFolder"
        }
    }

    public static func fromPersisted(kind: String?, customFolderPath: String?) -> CloudSyncDestination {
        if kind == "customFolder", let cleanPath = CoreKit.nonEmpty(customFolderPath) {
            return .customFolder(path: cleanPath)
        }
        return .iCloudDrive
    }
}

public extension AGYLocator {
    static func syncRoot(for destination: CloudSyncDestination, home: String) -> String? {
        switch destination {
        case .iCloudDrive:
            return defaultICloudDriveSyncDir(home: home)
        case .customFolder(let rawPath):
            guard let trimmed = CoreKit.nonEmpty(rawPath) else { return nil }
            if trimmed == "~" { return (home as NSString).standardizingPath }
            if trimmed.hasPrefix("~/") {
                let rel = String(trimmed.dropFirst(2))
                return ((home as NSString).appendingPathComponent(rel) as NSString).standardizingPath
            }
            return (trimmed as NSString).standardizingPath
        }
    }
}

public struct SyncDeviceMeta: Identifiable, Codable, Equatable, Sendable {
    public var id: String { deviceId }
    public let deviceId: String
    public let deviceName: String
    public let hardwareModel: String
    public let appVersion: String
    public let lastSyncedAt: Double
    public let schemaVersion: Int

    public init(
        deviceId: String,
        deviceName: String,
        hardwareModel: String = "",
        appVersion: String = "",
        lastSyncedAt: Double,
        schemaVersion: Int = UsageArchiveData.currentSchema
    ) {
        let trimmedId = CoreKit.trim(deviceId)
        self.deviceId = trimmedId
        self.deviceName = CoreKit.nonEmpty(deviceName) ?? trimmedId
        self.hardwareModel = CoreKit.trim(hardwareModel)
        self.appVersion = CoreKit.trim(appVersion)
        self.lastSyncedAt = CoreKit.nonNeg(lastSyncedAt)
        self.schemaVersion = max(0, schemaVersion)
    }

    enum CodingKeys: String, CodingKey {
        case deviceId, deviceName, hardwareModel, appVersion, lastSyncedAt, schemaVersion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawId = CoreKit.trim(try c.decode(String.self, forKey: .deviceId))
        guard AGYLocator.isSafeDeviceId(rawId) else {
            throw DecodingError.dataCorruptedError(forKey: .deviceId, in: c, debugDescription: "Unsafe deviceId")
        }
        self.deviceId = rawId
        self.deviceName = CoreKit.nonEmpty(try c.decodeIfPresent(String.self, forKey: .deviceName)) ?? rawId
        self.hardwareModel = CoreKit.trim(try c.decodeIfPresent(String.self, forKey: .hardwareModel) ?? "")
        self.appVersion = CoreKit.trim(try c.decodeIfPresent(String.self, forKey: .appVersion) ?? "")
        self.lastSyncedAt = CoreKit.nonNeg(try c.decodeIfPresent(Double.self, forKey: .lastSyncedAt) ?? 0)
        self.schemaVersion = max(0, try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? UsageArchiveData.currentSchema)
    }
}

public struct SyncIdentityRecord: Codable, Equatable, Sendable {
    public let deviceId: String
    public let hardwareUUID: String
    public let deviceName: String
    public let createdAt: Double

    public init(
        deviceId: String,
        hardwareUUID: String,
        deviceName: String,
        createdAt: Double
    ) {
        let trimmedId = CoreKit.trim(deviceId)
        self.deviceId = trimmedId
        self.hardwareUUID = CoreKit.trim(hardwareUUID)
        self.deviceName = CoreKit.nonEmpty(deviceName) ?? trimmedId
        self.createdAt = CoreKit.nonNeg(createdAt)
    }

    enum CodingKeys: String, CodingKey {
        case deviceId, hardwareUUID, deviceName, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawId = CoreKit.trim(try c.decode(String.self, forKey: .deviceId))
        guard AGYLocator.isSafeDeviceId(rawId) else {
            throw DecodingError.dataCorruptedError(forKey: .deviceId, in: c, debugDescription: "Unsafe deviceId")
        }
        self.deviceId = rawId
        self.hardwareUUID = CoreKit.trim(try c.decodeIfPresent(String.self, forKey: .hardwareUUID) ?? "")
        self.deviceName = CoreKit.nonEmpty(try c.decodeIfPresent(String.self, forKey: .deviceName)) ?? rawId
        self.createdAt = CoreKit.nonNeg(try c.decodeIfPresent(Double.self, forKey: .createdAt) ?? 0)
    }

    /// Detects whether this identity record was copied from a different Mac (e.g. via Migration Assistant).
    /// Returns `PendingHardwareMigration` only when both stored and current hardware UUIDs are non-empty and differ.
    public func detectHardwareMigration(currentHardwareUUID: String) -> PendingHardwareMigration? {
        let prev = CoreKit.trim(hardwareUUID)
        let cur = CoreKit.trim(currentHardwareUUID)
        guard !prev.isEmpty, !cur.isEmpty, prev.caseInsensitiveCompare(cur) != .orderedSame else {
            return nil
        }
        return PendingHardwareMigration(
            existingDeviceId: deviceId,
            existingDeviceName: deviceName,
            previousHardwareUUID: prev,
            currentHardwareUUID: cur
        )
    }
}

public struct PendingHardwareMigration: Equatable, Sendable {
    public let existingDeviceId: String
    public let existingDeviceName: String
    public let previousHardwareUUID: String
    public let currentHardwareUUID: String

    public init(
        existingDeviceId: String,
        existingDeviceName: String,
        previousHardwareUUID: String,
        currentHardwareUUID: String
    ) {
        self.existingDeviceId = existingDeviceId
        self.existingDeviceName = existingDeviceName
        self.previousHardwareUUID = previousHardwareUUID
        self.currentHardwareUUID = currentHardwareUUID
    }
}

public enum HardwareMigrationResolution: Equatable, Sendable {
    case replaceOldDevice
    case addAsNewDevice
}

public enum CloudSyncErrorKind: String, Codable, Equatable, Sendable {
    case iCloudUnavailable
    case folderUnavailable
    case permissionDenied
    case ioFailure
}

public enum CloudSyncPhase: Equatable, Sendable {
    case disabled
    case idle
    case syncing
    case synced(lastAt: Double)
    case awaitingMigrationDecision(PendingHardwareMigration)
    case error(CloudSyncErrorKind, message: String, lastSyncedAt: Double?)

    public var isSyncing: Bool {
        if case .syncing = self { return true }
        return false
    }

    public var isDisabled: Bool {
        if case .disabled = self { return true }
        return false
    }

    public var pendingMigration: PendingHardwareMigration? {
        if case .awaitingMigrationDecision(let migration) = self { return migration }
        return nil
    }

    public var lastSyncedAt: Double? {
        switch self {
        case .synced(let at): return at
        case .error(_, _, let at): return at
        case .disabled, .idle, .syncing, .awaitingMigrationDecision: return nil
        }
    }

    public var errorKind: CloudSyncErrorKind? {
        if case .error(let kind, _, _) = self { return kind }
        return nil
    }

    public var errorMessage: String? {
        if case .error(_, let message, _) = self { return message }
        return nil
    }
}

public struct CloudSyncState: Equatable, Sendable {
    public internal(set) var isEnabled: Bool
    public internal(set) var destination: CloudSyncDestination
    public internal(set) var phase: CloudSyncPhase
    public internal(set) var identity: SyncIdentityRecord?
    public internal(set) var remoteDevices: [SyncDeviceMeta]
    public internal(set) var lastSyncedAt: Double?
    public internal(set) var lastAutoPullAt: Double?
    public internal(set) var dirtyMonths: Set<String>
    public internal(set) var hiddenDeviceIds: Set<String>
    public internal(set) var syncGeneration: UInt64
    public internal(set) var isResolvingIdentity: Bool
    public internal(set) var hasCompletedInitialSync: Bool
    public internal(set) var migrationPromptPresented: Bool
    public internal(set) var pendingPull: Bool
    public internal(set) var pendingPushAll: Bool
    public internal(set) var inFlightDirtyMonths: Set<String>
    public internal(set) var inFlightPushAll: Bool
    public internal(set) var inFlightPullRemote: Bool

    public init(
        isEnabled: Bool = false,
        destination: CloudSyncDestination = .iCloudDrive,
        identity: SyncIdentityRecord? = nil,
        remoteDevices: [SyncDeviceMeta] = [],
        lastSyncedAt: Double? = nil
    ) {
        self.isEnabled = isEnabled
        self.destination = Self.normalizedDestination(destination) ?? .iCloudDrive
        self.identity = identity
        self.remoteDevices = CloudSyncMachine.sortedRemoteDevices(
            remoteDevices,
            excludingOwnId: identity?.deviceId,
            hiddenIds: []
        )
        let validLast = lastSyncedAt.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        self.lastSyncedAt = validLast
        self.lastAutoPullAt = nil
        self.dirtyMonths = []
        self.hiddenDeviceIds = []
        self.syncGeneration = 0
        self.isResolvingIdentity = false
        self.hasCompletedInitialSync = false
        self.migrationPromptPresented = false
        self.pendingPull = false
        self.pendingPushAll = false
        self.inFlightDirtyMonths = []
        self.inFlightPushAll = false
        self.inFlightPullRemote = false
        if !isEnabled {
            self.phase = .disabled
        } else if let at = validLast {
            self.phase = .synced(lastAt: at)
        } else {
            self.phase = .idle
        }
    }

    internal static func normalizedDestination(_ dest: CloudSyncDestination) -> CloudSyncDestination? {
        switch dest {
        case .iCloudDrive:
            return .iCloudDrive
        case .customFolder(let rawPath):
            guard let clean = CoreKit.nonEmpty(rawPath) else { return nil }
            return .customFolder(path: clean)
        }
    }

    public var localDeviceId: String? { identity?.deviceId }
    public var localDeviceName: String? { identity?.deviceName }
    public var totalDeviceCount: Int { isEnabled ? (1 + remoteDevices.count) : 0 }
    public var pendingMigration: PendingHardwareMigration? { phase.pendingMigration }
    public var shouldAutoPromptMigration: Bool { pendingMigration != nil && !migrationPromptPresented }
    public var isSyncing: Bool { phase.isSyncing }
    public var canSyncNow: Bool { isEnabled && !isSyncing && !isResolvingIdentity && pendingMigration == nil }
    public var hasPendingFollowUp: Bool { !dirtyMonths.isEmpty || pendingPull || pendingPushAll }
}

public enum CloudSyncEvent: Equatable, Sendable {
    case appLaunched(now: Double)
    case appWillTerminate
    case setEnabled(Bool, now: Double)
    case setDestination(CloudSyncDestination, now: Double)
    case identityResolved(SyncIdentityRecord, now: Double)
    case hardwareMigrationDetected(PendingHardwareMigration)
    case migrationPromptShown
    case migrationPromptDeferred
    case resolveHardwareMigration(HardwareMigrationResolution)
    case identityFailed(kind: CloudSyncErrorKind, message: String, now: Double)
    case localMonthsDirtied(Set<String>, now: Double)
    case remoteChangeDetected(now: Double)
    case debouncedSyncFired(now: Double)
    case manualSyncRequested(now: Double)
    case panelOpened(now: Double)
    case systemWake(now: Double)
    case syncSucceeded(generation: UInt64, remoteDevices: [SyncDeviceMeta]?, now: Double)
    case syncFailed(generation: UInt64, kind: CloudSyncErrorKind, message: String, now: Double)
    case removeRemoteDevice(deviceId: String, now: Double)
    case remoteDeviceRemoved(deviceId: String, succeeded: Bool, errorKind: CloudSyncErrorKind?, errorMessage: String?, now: Double)
}

public enum CloudSyncEffect: Equatable, Sendable {
    case persistConfig(enabled: Bool, destination: CloudSyncDestination)
    case resolveIdentity
    case applyHardwareMigration(migration: PendingHardwareMigration, resolution: HardwareMigrationResolution)
    case startWatching(destination: CloudSyncDestination)
    case stopWatching
    case scheduleDebouncedSync(afterSeconds: Double)
    case cancelScheduledSync
    case performSync(
        generation: UInt64,
        destination: CloudSyncDestination,
        identity: SyncIdentityRecord,
        dirtyMonths: Set<String>,
        pushAllLocal: Bool,
        pullRemote: Bool
    )
    case deleteRemoteDevice(destination: CloudSyncDestination, deviceId: String)
    case clearRemoteData
}

public enum CloudSyncMachine {
    public static func sortedRemoteDevices(
        _ devices: [SyncDeviceMeta],
        excludingOwnId: String?,
        hiddenIds: Set<String>
    ) -> [SyncDeviceMeta] {
        var dedup: [String: SyncDeviceMeta] = [:]
        dedup.reserveCapacity(devices.count)
        for d in devices {
            guard AGYLocator.isSafeDeviceId(d.deviceId),
                  d.deviceId != excludingOwnId,
                  !hiddenIds.contains(d.deviceId) else { continue }
            if let existing = dedup[d.deviceId] {
                if d.lastSyncedAt >= existing.lastSyncedAt {
                    dedup[d.deviceId] = d
                }
            } else {
                dedup[d.deviceId] = d
            }
        }
        return dedup.values.sorted { a, b in
            if a.lastSyncedAt != b.lastSyncedAt { return a.lastSyncedAt > b.lastSyncedAt }
            let cmp = a.deviceName.localizedCaseInsensitiveCompare(b.deviceName)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return a.deviceId < b.deviceId
        }
    }

    public static func reduce(_ state: inout CloudSyncState, event: CloudSyncEvent) -> [CloudSyncEffect] {
        switch event {
        case .appLaunched:
            // Default-OFF invariant: never touch iCloud Drive or sync folders when disabled.
            guard state.isEnabled, !state.isResolvingIdentity, state.pendingMigration == nil else { return [] }
            if let identity = state.identity {
                return [.startWatching(destination: state.destination)]
                    + beginSync(&state, identity: identity, pushAllLocal: true, pullRemote: true)
            }
            state.isResolvingIdentity = true
            state.phase = .idle
            return [.resolveIdentity]

        case .appWillTerminate:
            guard state.isEnabled else { return [] }
            state.syncGeneration &+= 1
            state.isResolvingIdentity = false
            state.inFlightDirtyMonths = []
            state.inFlightPushAll = false
            state.inFlightPullRemote = false
            if case .syncing = state.phase {
                state.phase = state.lastSyncedAt.map { .synced(lastAt: $0) } ?? .idle
            }
            return [.stopWatching, .cancelScheduledSync]

        case .setEnabled(let enabled, _):
            guard state.isEnabled != enabled else { return [] }
            state.isEnabled = enabled
            state.syncGeneration &+= 1
            state.pendingPull = false
            state.pendingPushAll = false
            state.inFlightDirtyMonths = []
            state.inFlightPushAll = false
            state.inFlightPullRemote = false
            state.migrationPromptPresented = false
            if enabled {
                state.isResolvingIdentity = true
                state.hasCompletedInitialSync = false
                state.hiddenDeviceIds = []
                state.phase = .idle
                return [
                    .persistConfig(enabled: true, destination: state.destination),
                    .resolveIdentity,
                ]
            } else {
                state.identity = nil
                state.isResolvingIdentity = false
                state.hasCompletedInitialSync = false
                state.remoteDevices = []
                state.dirtyMonths = []
                state.hiddenDeviceIds = []
                state.lastAutoPullAt = nil
                state.phase = .disabled
                return [
                    .persistConfig(enabled: false, destination: state.destination),
                    .stopWatching,
                    .cancelScheduledSync,
                    .clearRemoteData,
                ]
            }

        case .setDestination(let rawDest, _):
            guard let nextDest = CloudSyncState.normalizedDestination(rawDest),
                  nextDest != state.destination else { return [] }
            state.destination = nextDest
            state.remoteDevices = []
            state.hiddenDeviceIds = []
            state.lastAutoPullAt = nil
            state.pendingPull = false
            state.pendingPushAll = false
            state.inFlightDirtyMonths = []
            state.inFlightPushAll = false
            state.inFlightPullRemote = false
            state.hasCompletedInitialSync = false
            state.syncGeneration &+= 1

            guard state.isEnabled else {
                return [.persistConfig(enabled: false, destination: nextDest)]
            }
            if state.pendingMigration != nil {
                return [.persistConfig(enabled: true, destination: nextDest)]
            }
            var effects: [CloudSyncEffect] = [
                .persistConfig(enabled: true, destination: nextDest),
                .stopWatching,
                .cancelScheduledSync,
                .clearRemoteData,
            ]
            if !state.isResolvingIdentity, let identity = state.identity {
                effects.append(.startWatching(destination: nextDest))
                effects += beginSync(&state, identity: identity, pushAllLocal: true, pullRemote: true)
            } else if !state.isResolvingIdentity {
                state.isResolvingIdentity = true
                state.phase = .idle
                effects.append(.resolveIdentity)
            }
            return effects

        case .identityResolved(let identity, _):
            guard state.isEnabled, AGYLocator.isSafeDeviceId(identity.deviceId) else { return [] }
            state.isResolvingIdentity = false
            state.identity = identity
            state.migrationPromptPresented = false
            state.remoteDevices = sortedRemoteDevices(
                state.remoteDevices,
                excludingOwnId: identity.deviceId,
                hiddenIds: state.hiddenDeviceIds
            )
            return [.startWatching(destination: state.destination)]
                + beginSync(&state, identity: identity, pushAllLocal: true, pullRemote: true)

        case .hardwareMigrationDetected(let migration):
            guard state.isEnabled else { return [] }
            state.identity = nil
            state.isResolvingIdentity = false
            state.syncGeneration &+= 1
            state.inFlightDirtyMonths = []
            state.inFlightPushAll = false
            state.inFlightPullRemote = false
            state.pendingPull = false
            state.pendingPushAll = false
            state.migrationPromptPresented = false
            state.phase = .awaitingMigrationDecision(migration)
            return [.stopWatching, .cancelScheduledSync]

        case .migrationPromptShown:
            guard state.pendingMigration != nil else { return [] }
            state.migrationPromptPresented = true
            return []

        case .migrationPromptDeferred:
            guard state.pendingMigration != nil else { return [] }
            state.migrationPromptPresented = true
            return []

        case .resolveHardwareMigration(let resolution):
            guard state.isEnabled,
                  !state.isResolvingIdentity,
                  let migration = state.pendingMigration else { return [] }
            state.isResolvingIdentity = true
            state.migrationPromptPresented = true
            return [.applyHardwareMigration(migration: migration, resolution: resolution)]

        case .identityFailed(let kind, let message, _):
            guard state.isEnabled else { return [] }
            state.isResolvingIdentity = false
            let msg = CoreKit.nonEmpty(message) ?? kind.rawValue
            state.phase = .error(kind, message: msg, lastSyncedAt: state.lastSyncedAt)
            return []

        case .localMonthsDirtied(let months, _):
            guard state.isEnabled else { return [] }
            let valid = Set(months.filter(AppDate.isValidMonthKey))
            guard !valid.isEmpty else { return [] }
            state.dirtyMonths.formUnion(valid)
            guard state.pendingMigration == nil, !state.isResolvingIdentity, state.identity != nil else { return [] }
            if state.phase.isSyncing {
                // Coalesced: `syncSucceeded` will immediately push `state.dirtyMonths`.
                return []
            }
            return [.scheduleDebouncedSync(afterSeconds: CloudSyncTiming.localPushDebounceSeconds)]

        case .remoteChangeDetected:
            guard state.isEnabled, state.pendingMigration == nil, !state.isResolvingIdentity, state.identity != nil else { return [] }
            state.pendingPull = true
            if state.phase.isSyncing {
                return []
            }
            return [.scheduleDebouncedSync(afterSeconds: CloudSyncTiming.remoteChangeDebounceSeconds)]

        case .debouncedSyncFired:
            guard state.isEnabled,
                  state.pendingMigration == nil,
                  !state.isResolvingIdentity,
                  !state.phase.isSyncing,
                  let identity = state.identity,
                  state.hasPendingFollowUp else { return [] }
            let needPull = state.pendingPull
            let needPushAll = state.pendingPushAll || !state.hasCompletedInitialSync
            let wasError = state.phase.errorKind != nil
            var effects: [CloudSyncEffect] = []
            if wasError {
                effects.append(.startWatching(destination: state.destination))
            }
            effects += beginSync(&state, identity: identity, pushAllLocal: needPushAll, pullRemote: needPull)
            return effects

        case .manualSyncRequested(let now):
            guard state.isEnabled, state.pendingMigration == nil, !state.isResolvingIdentity else { return [] }
            if state.identity == nil {
                state.isResolvingIdentity = true
                return [.resolveIdentity]
            }
            if state.phase.isSyncing {
                state.pendingPull = true
                state.pendingPushAll = true
                return []
            }
            guard let identity = state.identity else { return [] }
            let wasError = state.phase.errorKind != nil
            state.lastAutoPullAt = now
            var effects: [CloudSyncEffect] = [.cancelScheduledSync]
            if wasError {
                effects.append(.startWatching(destination: state.destination))
            }
            effects += beginSync(&state, identity: identity, pushAllLocal: true, pullRemote: true)
            return effects

        case .panelOpened(let now), .systemWake(let now):
            guard state.isEnabled, state.pendingMigration == nil, !state.isResolvingIdentity else { return [] }
            if state.identity == nil {
                state.isResolvingIdentity = true
                return [.resolveIdentity]
            }
            if state.phase.isSyncing {
                return []
            }
            if let last = state.lastAutoPullAt, now >= last, (now - last) < CloudSyncTiming.autoPullThrottleSeconds {
                return []
            }
            guard let identity = state.identity else { return [] }
            let wasError = state.phase.errorKind != nil
            state.lastAutoPullAt = now
            var effects: [CloudSyncEffect] = [.cancelScheduledSync]
            if wasError {
                effects.append(.startWatching(destination: state.destination))
            }
            effects += beginSync(
                &state,
                identity: identity,
                pushAllLocal: !state.hasCompletedInitialSync || state.pendingPushAll,
                pullRemote: true
            )
            return effects

        case .syncSucceeded(let gen, let remoteDevices, let now):
            guard state.isEnabled, gen == state.syncGeneration, state.phase.isSyncing else { return [] }
            let pulledRemote = state.inFlightPullRemote || remoteDevices != nil
            state.inFlightDirtyMonths = []
            state.inFlightPushAll = false
            state.inFlightPullRemote = false
            state.hasCompletedInitialSync = true
            state.lastSyncedAt = now
            if pulledRemote {
                state.lastAutoPullAt = now
            }
            if let remoteDevices {
                state.remoteDevices = sortedRemoteDevices(
                    remoteDevices,
                    excludingOwnId: state.identity?.deviceId,
                    hiddenIds: state.hiddenDeviceIds
                )
            }
            if state.hasPendingFollowUp, let identity = state.identity {
                let needPull = state.pendingPull
                let needPushAll = state.pendingPushAll
                return beginSync(&state, identity: identity, pushAllLocal: needPushAll, pullRemote: needPull)
            }
            state.phase = .synced(lastAt: now)
            return []

        case .syncFailed(let gen, let kind, let message, _):
            guard state.isEnabled, gen == state.syncGeneration, state.phase.isSyncing else { return [] }
            // Preserve unsent dirty months so the next sync retries cleanly without data loss.
            state.dirtyMonths.formUnion(state.inFlightDirtyMonths)
            if state.inFlightPushAll { state.pendingPushAll = true }
            state.inFlightDirtyMonths = []
            state.inFlightPushAll = false
            state.inFlightPullRemote = false
            state.pendingPull = false
            let msg = CoreKit.nonEmpty(message) ?? kind.rawValue
            state.phase = .error(kind, message: msg, lastSyncedAt: state.lastSyncedAt)
            return []

        case .removeRemoteDevice(let rawId, _):
            let deviceId = CoreKit.trim(rawId)
            guard state.isEnabled,
                  AGYLocator.isSafeDeviceId(deviceId),
                  deviceId != state.identity?.deviceId else { return [] }
            state.hiddenDeviceIds.insert(deviceId)
            state.remoteDevices.removeAll { $0.deviceId == deviceId }
            return [.deleteRemoteDevice(destination: state.destination, deviceId: deviceId)]

        case .remoteDeviceRemoved(let rawId, let succeeded, let errorKind, let errorMessage, _):
            let deviceId = CoreKit.trim(rawId)
            state.hiddenDeviceIds.remove(deviceId)
            if succeeded {
                state.remoteDevices.removeAll { $0.deviceId == deviceId }
            } else if state.isEnabled, let kind = errorKind {
                let msg = CoreKit.nonEmpty(errorMessage) ?? kind.rawValue
                state.phase = .error(kind, message: msg, lastSyncedAt: state.lastSyncedAt)
            }
            return []
        }
    }

    private static func beginSync(
        _ state: inout CloudSyncState,
        identity: SyncIdentityRecord,
        pushAllLocal: Bool,
        pullRemote: Bool
    ) -> [CloudSyncEffect] {
        state.syncGeneration &+= 1
        let gen = state.syncGeneration
        let dirty = state.dirtyMonths
        state.dirtyMonths = []
        state.pendingPull = false
        state.pendingPushAll = false
        state.inFlightDirtyMonths = dirty
        state.inFlightPushAll = pushAllLocal
        state.inFlightPullRemote = pullRemote
        state.phase = .syncing
        return [
            .performSync(
                generation: gen,
                destination: state.destination,
                identity: identity,
                dirtyMonths: dirty,
                pushAllLocal: pushAllLocal,
                pullRemote: pullRemote
            )
        ]
    }
}
