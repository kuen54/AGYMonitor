import CoreServices
import Darwin
import Foundation

// MARK: - Hardware Identity & Transport Errors

struct CloudSyncTransportError: Error, Equatable, Sendable {
    let kind: CloudSyncErrorKind
    let message: String
}

enum DeviceHardwareInfo {
    static func currentHardwareUUID() -> String? {
        var bytes = [UInt8](repeating: 0, count: 16)
        var timeout = timespec(tv_sec: 5, tv_nsec: 0)
        let rc: Int32 = bytes.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return -1 }
            return gethostuuid(base, &timeout)
        }
        guard rc == 0 else { return nil }
        let tuple: uuid_t = (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        )
        return UUID(uuid: tuple).uuidString
    }

    static func currentDeviceName() -> String {
        if let localized = Host.current().localizedName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !localized.isEmpty {
            return localized
        }
        let host = ProcessInfo.processInfo.hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        return host.isEmpty ? "Mac" : host
    }

    static func currentHardwareModel() -> String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return "Mac" }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buf, &size, nil, 0) == 0 else { return "Mac" }
        let model = String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)
        return model.isEmpty ? "Mac" : model
    }
}

// MARK: - Sync Identity Store

enum SyncIdentityResolution: Equatable, Sendable {
    case ready(SyncIdentityRecord)
    case migrationRequired(PendingHardwareMigration)
}

final class SyncIdentityStore {
    private let homeDir: String
    private let hardwareUUIDProvider: () -> String?
    private let deviceNameProvider: () -> String
    private let nowProvider: () -> Double

    init(
        homeDir: String = NSHomeDirectory(),
        hardwareUUIDProvider: @escaping () -> String? = DeviceHardwareInfo.currentHardwareUUID,
        deviceNameProvider: @escaping () -> String = DeviceHardwareInfo.currentDeviceName,
        nowProvider: @escaping () -> Double = { Date().timeIntervalSince1970 }
    ) {
        self.homeDir = homeDir
        self.hardwareUUIDProvider = hardwareUUIDProvider
        self.deviceNameProvider = deviceNameProvider
        self.nowProvider = nowProvider
    }

    var identityFileURL: URL {
        URL(fileURLWithPath: AGYLocator.syncIdentityPath(home: homeDir), isDirectory: false)
    }

    func resolveIdentity() throws -> SyncIdentityResolution {
        let currentHW = (hardwareUUIDProvider() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let currentName = deviceNameProvider()
        let url = identityFileURL
        let fm = FileManager.default

        if fm.fileExists(atPath: url.path) {
            let raw: Data
            do {
                raw = try Data(contentsOf: url)
            } catch {
                throw Self.classifyLocalError(error)
            }
            let record: SyncIdentityRecord
            do {
                record = try JSONDecoder().decode(SyncIdentityRecord.self, from: raw)
            } catch {
                throw CloudSyncTransportError(kind: .ioFailure, message: "Invalid sync identity record: \(error.localizedDescription)")
            }
            if let migration = record.detectHardwareMigration(currentHardwareUUID: currentHW) {
                return .migrationRequired(migration)
            }
            let resolvedHW = record.hardwareUUID.isEmpty ? currentHW : record.hardwareUUID
            let updated = SyncIdentityRecord(
                deviceId: record.deviceId,
                hardwareUUID: resolvedHW,
                deviceName: currentName,
                createdAt: record.createdAt > 0 ? record.createdAt : nowProvider()
            )
            if updated != record {
                try persistIdentity(updated)
            }
            return .ready(updated)
        }

        let newId = UUID().uuidString.lowercased()
        let fresh = SyncIdentityRecord(
            deviceId: newId,
            hardwareUUID: currentHW,
            deviceName: currentName,
            createdAt: nowProvider()
        )
        try persistIdentity(fresh)
        return .ready(fresh)
    }

    func applyHardwareMigration(
        migration: PendingHardwareMigration,
        resolution: HardwareMigrationResolution
    ) throws -> SyncIdentityRecord {
        let currentName = deviceNameProvider()
        let now = nowProvider()

        let existingCreatedAt: Double = {
            guard let raw = try? Data(contentsOf: identityFileURL),
                  let existing = try? JSONDecoder().decode(SyncIdentityRecord.self, from: raw),
                  existing.createdAt > 0 else { return now }
            return existing.createdAt
        }()

        let next: SyncIdentityRecord
        switch resolution {
        case .replaceOldDevice:
            next = SyncIdentityRecord(
                deviceId: migration.existingDeviceId,
                hardwareUUID: migration.currentHardwareUUID,
                deviceName: currentName,
                createdAt: existingCreatedAt
            )
        case .addAsNewDevice:
            var freshId = UUID().uuidString.lowercased()
            while freshId == migration.existingDeviceId {
                freshId = UUID().uuidString.lowercased()
            }
            next = SyncIdentityRecord(
                deviceId: freshId,
                hardwareUUID: migration.currentHardwareUUID,
                deviceName: currentName,
                createdAt: now
            )
        }
        try persistIdentity(next)
        return next
    }

    private func persistIdentity(_ record: SyncIdentityRecord) throws {
        let dirURL = identityFileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(record)
            try data.write(to: identityFileURL, options: .atomic)
        } catch {
            throw Self.classifyLocalError(error)
        }
    }

    private static func classifyLocalError(_ error: Error) -> CloudSyncTransportError {
        if let err = error as? CloudSyncTransportError { return err }
        let ns = error as NSError
        if Self.isPermissionNSError(ns) {
            return CloudSyncTransportError(kind: .permissionDenied, message: ns.localizedDescription)
        }
        return CloudSyncTransportError(kind: .ioFailure, message: ns.localizedDescription)
    }

    fileprivate static func isPermissionNSError(_ ns: NSError) -> Bool {
        if ns.domain == NSCocoaErrorDomain {
            if ns.code == NSFileReadNoPermissionError
                || ns.code == NSFileWriteNoPermissionError
                || ns.code == NSFileWriteVolumeReadOnlyError {
                return true
            }
        }
        if ns.domain == NSPOSIXErrorDomain {
            if ns.code == Int(EACCES) || ns.code == Int(EPERM) || ns.code == Int(EROFS) {
                return true
            }
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isPermissionNSError(underlying)
        }
        return false
    }

    fileprivate static func isMissingNSError(_ ns: NSError) -> Bool {
        if ns.domain == NSCocoaErrorDomain {
            if ns.code == NSFileNoSuchFileError || ns.code == NSFileReadNoSuchFileError {
                return true
            }
        }
        if ns.domain == NSPOSIXErrorDomain {
            if ns.code == Int(ENOENT) || ns.code == Int(ENOTDIR) || ns.code == Int(ENXIO) {
                return true
            }
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isMissingNSError(underlying)
        }
        return false
    }
}

// MARK: - Pluggable Sync Transport Protocol

struct SyncPullPayload: Equatable, Sendable {
    let remoteDevices: [SyncDeviceMeta]
    let remoteShards: [String: UsageArchiveData]
    let triggeredDownloads: Int
}

protocol SyncTransport: AnyObject {
    var destination: CloudSyncDestination { get }
    func resolveRootURL() -> URL?
    func validateAvailability() throws
    func push(
        identity: SyncIdentityRecord,
        meta: SyncDeviceMeta,
        monthShards: [String: UsageArchiveData],
        policy: SyncExportPolicy,
        isCurrent: @escaping () -> Bool
    ) throws
    func pull(
        ownDeviceId: String,
        excludingDeviceIds: Set<String>
    ) throws -> SyncPullPayload
    func removeRemoteDevice(
        deviceId: String,
        ownDeviceId: String
    ) throws
    func startWatching(
        ownDeviceId: String,
        onRemoteChange: @escaping () -> Void
    )
    func stopWatching()
}

// MARK: - Folder Sync Transport (iCloud Drive & Custom Folders)

final class FolderSyncTransport: SyncTransport {
    private struct SchemaVersionPeek: Decodable {
        let schemaVersion: Int
    }

    struct IOHooks {
        /// High-level override returning `nil` ONLY when the shard genuinely does not exist (`ENOENT`); throws on any real read error.
        let readExistingShard: ((URL) throws -> Data?)?
        /// Low-level `lstat` override returning `0` if path exists, or positive POSIX `errno` on failure.
        let lstatErrno: ((String) -> Int32)?
        /// Low-level `NSFileCoordinator.coordinate(readingItemAt:)` override returning optional `coordErr`.
        let coordinateRead: ((URL, (URL) -> Void) -> NSError?)?
        /// Low-level `Data(contentsOf:)` override inside the coordinator read accessor.
        let readFileContents: ((URL) throws -> Data)?
        let writeFile: ((Data, URL, @escaping () -> Bool) throws -> Void)?

        init(
            readExistingShard: ((URL) throws -> Data?)? = nil,
            lstatErrno: ((String) -> Int32)? = nil,
            coordinateRead: ((URL, (URL) -> Void) -> NSError?)? = nil,
            readFileContents: ((URL) throws -> Data)? = nil,
            writeFile: ((Data, URL, @escaping () -> Bool) throws -> Void)? = nil
        ) {
            self.readExistingShard = readExistingShard
            self.lstatErrno = lstatErrno
            self.coordinateRead = coordinateRead
            self.readFileContents = readFileContents
            self.writeFile = writeFile
        }

        static let live = IOHooks()
    }

    let destination: CloudSyncDestination
    private let homeDir: String
    private let watchQueue = DispatchQueue(label: "com.kuen54.AGYMonitor.cloudsync.watch", qos: .utility)
    private let watcher = SyncDirectoryWatcher()
    private let stateLock = NSLock()
    private var lastPeerFingerprint: String?
    var ioHooks: IOHooks

    init(
        destination: CloudSyncDestination,
        homeDir: String = NSHomeDirectory(),
        ioHooks: IOHooks = .live
    ) {
        self.destination = destination
        self.homeDir = homeDir
        self.ioHooks = ioHooks
    }

    deinit {
        stopWatching()
    }

    func resolveRootURL() -> URL? {
        guard let rootPath = AGYLocator.syncRoot(for: destination, home: homeDir) else { return nil }
        return URL(fileURLWithPath: rootPath, isDirectory: true)
    }

    func validateAvailability() throws {
        let rootPath = try requireRootPath()
        let fm = FileManager.default

        if destination.isICloudDrive {
            let cloudContainer = (rootPath as NSString).deletingLastPathComponent
            var isContainerDir: ObjCBool = false
            let containerExists = fm.fileExists(atPath: cloudContainer, isDirectory: &isContainerDir) && isContainerDir.boolValue
            if !containerExists && fm.ubiquityIdentityToken == nil {
                throw CloudSyncTransportError(kind: .iCloudUnavailable, message: "iCloud Drive is unavailable")
            }
            if !containerExists {
                throw CloudSyncTransportError(kind: .iCloudUnavailable, message: "iCloud Drive directory is unavailable")
            }
            try ensureDirectoryExists(atPath: rootPath)
            try ensureDirectoryExists(atPath: AGYLocator.syncDevicesDir(root: rootPath))
        } else {
            var isRootDir: ObjCBool = false
            guard fm.fileExists(atPath: rootPath, isDirectory: &isRootDir), isRootDir.boolValue else {
                throw CloudSyncTransportError(kind: .folderUnavailable, message: "Sync folder is unavailable")
            }
            try ensureDirectoryExists(atPath: AGYLocator.syncDevicesDir(root: rootPath))
        }
    }

    func push(
        identity: SyncIdentityRecord,
        meta: SyncDeviceMeta,
        monthShards: [String: UsageArchiveData],
        policy: SyncExportPolicy,
        isCurrent: @escaping () -> Bool
    ) throws {
        guard AGYLocator.isSafeDeviceId(identity.deviceId) else {
            throw CloudSyncTransportError(kind: .ioFailure, message: "Unsafe local device identifier")
        }
        try validateAvailability()
        let rootPath = try requireRootPath()
        guard let deviceDir = AGYLocator.syncDeviceDir(root: rootPath, deviceId: identity.deviceId),
              let metaPath = AGYLocator.syncDeviceMetaPath(root: rootPath, deviceId: identity.deviceId) else {
            throw CloudSyncTransportError(kind: .ioFailure, message: "Could not resolve local device sync paths")
        }

        try ensureDirectoryExists(atPath: deviceDir)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        // P0-03 + R6 M4/M5: Inspect incoming months AND ±1 adjacent months, distinguishing genuine `ENOENT`
        // from ANY read/decode error. NEVER overwrite unread or read-failed shards, and NEVER trim a source shard
        // before its receiving destination shard is durably written!
        var normalizedIncoming: [String: UsageArchiveData] = [:]
        var monthsToInspect = Set<String>()
        for monthKey in monthShards.keys.sorted() {
            guard isCurrent() else { return }
            guard AppDate.isValidMonthKey(monthKey), let rawShard = monthShards[monthKey] else { continue }
            let sh = policy.shard(rawShard, month: monthKey)
            guard !sh.isEmpty else { continue }
            normalizedIncoming[monthKey] = sh
            monthsToInspect.insert(monthKey)
            if let prevM = SyncExportPolicy.offsetMonthKey(monthKey, by: -1) { monthsToInspect.insert(prevM) }
            if let nextM = SyncExportPolicy.offsetMonthKey(monthKey, by: 1) { monthsToInspect.insert(nextM) }
        }

        var existingByMonth: [String: UsageArchiveData] = [:]
        var existingSchemaByMonth: [String: Int] = [:]
        var verifiedMonths = Set<String>()
        for monthKey in monthsToInspect.sorted() {
            guard isCurrent() else { return }
            guard let shardPath = AGYLocator.syncDeviceShardPath(root: rootPath, deviceId: identity.deviceId, yearMonth: monthKey) else { continue }
            let shardURL = URL(fileURLWithPath: shardPath, isDirectory: false)
            let maybeRaw: Data?
            do {
                if let customRead = ioHooks.readExistingShard {
                    maybeRaw = try customRead(shardURL)
                } else {
                    maybeRaw = try coordinatedReadIfExists(from: shardURL)
                }
            } catch {
                throw classifyError(error)
            }
            guard let existingRaw = maybeRaw else {
                // Confirmed genuinely absent (`ENOENT`): safe to emit if incoming/migration targets this month.
                verifiedMonths.insert(monthKey)
                continue
            }
            let peek: SchemaVersionPeek
            do {
                peek = try JSONDecoder().decode(SchemaVersionPeek.self, from: existingRaw)
            } catch {
                throw CloudSyncTransportError(kind: .ioFailure, message: "Corrupt existing cloud shard \(monthKey): \(error.localizedDescription)")
            }
            if peek.schemaVersion < 2 {
                // Obsolete legacy v1 shard is safe to replace cleanly.
                verifiedMonths.insert(monthKey)
                continue
            }
            guard peek.schemaVersion <= UsageArchiveData.currentSchema else {
                throw CloudSyncTransportError(kind: .ioFailure, message: "Unsupported newer schema v\(peek.schemaVersion) in cloud shard \(monthKey)")
            }
            let existingDecoded: UsageArchiveData
            do {
                existingDecoded = try JSONDecoder().decode(UsageArchiveData.self, from: existingRaw)
            } catch {
                throw CloudSyncTransportError(kind: .ioFailure, message: "Failed to decode existing cloud shard \(monthKey): \(error.localizedDescription)")
            }
            existingByMonth[monthKey] = existingDecoded
            existingSchemaByMonth[monthKey] = peek.schemaVersion
            verifiedMonths.insert(monthKey)
        }

        let mergedByMonth = policy.mergeSameDeviceMonths(
            existingByMonth: existingByMonth,
            incomingByMonth: normalizedIncoming,
            allowedTargetMonths: verifiedMonths
        )
        let writePlan = policy.planTwoPhaseWrites(
            existingByMonth: existingByMonth,
            existingSchemaByMonth: existingSchemaByMonth,
            mergedByMonth: mergedByMonth
        )

        func writePhase(_ shards: [String: UsageArchiveData]) throws -> Bool {
            for monthKey in shards.keys.sorted() {
                guard isCurrent() else { return false }
                guard verifiedMonths.contains(monthKey),
                      AppDate.isValidMonthKey(monthKey),
                      let shardToWrite = shards[monthKey],
                      let shardPath = AGYLocator.syncDeviceShardPath(root: rootPath, deviceId: identity.deviceId, yearMonth: monthKey) else {
                    throw CloudSyncTransportError(kind: .ioFailure, message: "Refusing to write unverified cloud shard \(monthKey)")
                }
                let shardURL = URL(fileURLWithPath: shardPath, isDirectory: false)
                let encoded: Data
                do {
                    encoded = try encoder.encode(shardToWrite)
                } catch {
                    throw CloudSyncTransportError(kind: .ioFailure, message: "Failed to encode shard \(monthKey): \(error.localizedDescription)")
                }
                if let customWrite = ioHooks.writeFile {
                    do {
                        try customWrite(encoded, shardURL, isCurrent)
                    } catch {
                        throw classifyError(error)
                    }
                } else {
                    try coordinatedWrite(data: encoded, to: shardURL, isCurrent: isCurrent)
                }
                guard isCurrent() else { return false }
            }
            return true
        }

        // Phase 1: Write ALL additive/destination shards first (plus non-destructive staging shards for bidirectional transfers).
        guard try writePhase(writePlan.phase1Shards) else { return }
        // Phase 2: ONLY after 100% of Phase 1 writes succeeded and generation is still current, finalize trimmed source shards!
        guard try writePhase(writePlan.phase2Shards) else { return }

        guard isCurrent() else { return }
        let metaData: Data
        do {
            metaData = try encoder.encode(meta)
        } catch {
            throw CloudSyncTransportError(kind: .ioFailure, message: "Failed to encode device metadata: \(error.localizedDescription)")
        }
        let metaURL = URL(fileURLWithPath: metaPath, isDirectory: false)
        if let customWrite = ioHooks.writeFile {
            do {
                try customWrite(metaData, metaURL, isCurrent)
            } catch {
                throw classifyError(error)
            }
        } else {
            try coordinatedWrite(data: metaData, to: metaURL, isCurrent: isCurrent)
        }
    }

    func pull(
        ownDeviceId: String,
        excludingDeviceIds: Set<String>
    ) throws -> SyncPullPayload {
        try validateAvailability()
        let rootPath = try requireRootPath()
        let devicesDirPath = AGYLocator.syncDevicesDir(root: rootPath)
        let devicesDirURL = URL(fileURLWithPath: devicesDirPath, isDirectory: true)
        let fm = FileManager.default

        let deviceEntries = try coordinatedDirectoryContents(at: devicesDirURL)
        var remoteDevices: [SyncDeviceMeta] = []
        var remoteShards: [String: UsageArchiveData] = [:]
        var triggeredDownloads = 0

        for entryURL in deviceEntries {
            let entryName = entryURL.lastPathComponent
            if AGYLocator.icloudPlaceholderUnderlyingName(entryName) != nil {
                try? fm.startDownloadingUbiquitousItem(at: entryURL)
                triggeredDownloads += 1
                continue
            }
            guard AGYLocator.isSafeDeviceId(entryName),
                  entryName != ownDeviceId,
                  !excludingDeviceIds.contains(entryName),
                  AppFS.isDir(entryURL.path) else {
                continue
            }

            let files: [URL]
            do {
                files = try coordinatedDirectoryContents(at: entryURL)
            } catch let err as CloudSyncTransportError where err.kind == .permissionDenied {
                throw err
            } catch {
                continue
            }

            var meta: SyncDeviceMeta?
            var mergedArchive = UsageArchiveData()
            var latestMtime: Double = 0

            for fileURL in files {
                let fileName = fileURL.lastPathComponent
                if let underlying = AGYLocator.icloudPlaceholderUnderlyingName(fileName) {
                    if underlying == AGYLocator.syncDeviceMetaFileName
                        || AGYLocator.syncShardMonthKey(fromFilename: underlying) != nil {
                        try? fm.startDownloadingUbiquitousItem(at: fileURL)
                        triggeredDownloads += 1
                    }
                    continue
                }

                if fileName == AGYLocator.syncDeviceMetaFileName {
                    do {
                        let raw = try coordinatedRead(from: fileURL)
                        let decoded = try JSONDecoder().decode(SyncDeviceMeta.self, from: raw)
                        if decoded.deviceId == entryName {
                            meta = decoded
                        }
                    } catch let err as CloudSyncTransportError where err.kind == .permissionDenied {
                        throw err
                    } catch {
                        NSLog("AGYMonitor: CloudSync skipping unreadable metadata for %@: %@", entryName, error.localizedDescription)
                    }
                    continue
                }

                guard let monthKey = AGYLocator.syncShardMonthKey(fromFilename: fileName) else { continue }
                do {
                    let raw = try coordinatedRead(from: fileURL)
                    guard let peek = try? JSONDecoder().decode(SchemaVersionPeek.self, from: raw),
                          peek.schemaVersion >= 2,
                          peek.schemaVersion <= UsageArchiveData.currentSchema else {
                        continue
                    }
                    let shard = try JSONDecoder().decode(UsageArchiveData.self, from: raw)
                    let prefix = monthKey + "-"
                    for (src, srcDays) in shard.sources {
                        var bucket = mergedArchive.sources[src] ?? [:]
                        var addedAny = false
                        for (dayKey, day) in srcDays where AppDate.isValidDayKey(dayKey) && dayKey.hasPrefix(prefix) {
                            bucket[dayKey] = day
                            addedAny = true
                        }
                        if addedAny {
                            mergedArchive.sources[src] = bucket
                        }
                    }
                    if let st = AppFS.stat(fileURL.path), st.mtime > latestMtime {
                        latestMtime = st.mtime
                    }
                } catch let err as CloudSyncTransportError where err.kind == .permissionDenied {
                    throw err
                } catch {
                    NSLog("AGYMonitor: CloudSync skipping unreadable shard %@/%@: %@", entryName, fileName, error.localizedDescription)
                }
            }

            if let resolvedMeta = meta {
                remoteDevices.append(resolvedMeta)
                if !mergedArchive.isEmpty {
                    remoteShards[entryName] = mergedArchive
                }
            } else if !mergedArchive.isEmpty {
                remoteDevices.append(SyncDeviceMeta(
                    deviceId: entryName,
                    deviceName: entryName,
                    lastSyncedAt: latestMtime
                ))
                remoteShards[entryName] = mergedArchive
            }
        }

        let fp = Self.peerDirectoryFingerprint(devicesDir: Self.canonicalPath(devicesDirPath), ownDeviceId: ownDeviceId)
        stateLock.withLock { lastPeerFingerprint = fp }

        return SyncPullPayload(
            remoteDevices: remoteDevices,
            remoteShards: remoteShards,
            triggeredDownloads: triggeredDownloads
        )
    }

    func removeRemoteDevice(deviceId: String, ownDeviceId: String) throws {
        guard AGYLocator.isSafeDeviceId(deviceId), deviceId != ownDeviceId else { return }
        try validateAvailability()
        let rootPath = try requireRootPath()
        guard let targetPath = AGYLocator.syncDeviceDir(root: rootPath, deviceId: deviceId) else { return }
        try coordinatedDelete(at: URL(fileURLWithPath: targetPath, isDirectory: true))
        let devicesDirPath = AGYLocator.syncDevicesDir(root: rootPath)
        let fp = Self.peerDirectoryFingerprint(devicesDir: Self.canonicalPath(devicesDirPath), ownDeviceId: ownDeviceId)
        stateLock.withLock { lastPeerFingerprint = fp }
    }

    func startWatching(ownDeviceId: String, onRemoteChange: @escaping () -> Void) {
        stopWatching()
        guard let rootPath = AGYLocator.syncRoot(for: destination, home: homeDir) else { return }
        let devicesDirPath = AGYLocator.syncDevicesDir(root: rootPath)
        guard AppFS.isDir(devicesDirPath) else { return }

        let normDevicesDir = Self.canonicalPath(devicesDirPath)
        let ownPrefix = (normDevicesDir as NSString).appendingPathComponent(ownDeviceId)
        let initialFP = Self.peerDirectoryFingerprint(devicesDir: normDevicesDir, ownDeviceId: ownDeviceId)
        stateLock.withLock { lastPeerFingerprint = initialFP }

        watcher.start(directoryPath: normDevicesDir, queue: watchQueue) { [weak self] changedPaths, mustScan in
            guard let self = self else { return }
            var sawPeerPath = false
            var sawDirectoryLevelEvent = mustScan || changedPaths.isEmpty

            for raw in changedPaths {
                let std = (raw as NSString).standardizingPath
                let p = (std == normDevicesDir || std.hasPrefix(normDevicesDir + "/"))
                    ? std
                    : Self.canonicalPath(std)
                if p == ownPrefix || p.hasPrefix(ownPrefix + "/") {
                    continue
                }
                if p == normDevicesDir {
                    sawDirectoryLevelEvent = true
                    continue
                }
                if p.hasPrefix(normDevicesDir + "/") {
                    let rel = String(p.dropFirst(normDevicesDir.count + 1))
                    let firstComp = rel.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? ""
                    if !firstComp.isEmpty && firstComp != ownDeviceId {
                        sawPeerPath = true
                        break
                    }
                }
            }

            guard sawPeerPath || sawDirectoryLevelEvent else { return }
            let nextFP = Self.peerDirectoryFingerprint(devicesDir: normDevicesDir, ownDeviceId: ownDeviceId)
            let changed = self.stateLock.withLock { () -> Bool in
                if self.lastPeerFingerprint != nextFP {
                    self.lastPeerFingerprint = nextFP
                    return true
                }
                return false
            }
            if changed {
                onRemoteChange()
            }
        }
    }

    func stopWatching() {
        watcher.stop()
    }

    // MARK: - Coordinated File I/O Helpers

    private func requireRootPath() throws -> String {
        guard let root = AGYLocator.syncRoot(for: destination, home: homeDir), !root.isEmpty else {
            throw CloudSyncTransportError(
                kind: destination.isICloudDrive ? .iCloudUnavailable : .folderUnavailable,
                message: "Sync destination path is not configured"
            )
        }
        return root
    }

    private func ensureDirectoryExists(atPath path: String) throws {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDir) {
            if isDir.boolValue { return }
            throw CloudSyncTransportError(
                kind: destination.isICloudDrive ? .iCloudUnavailable : .folderUnavailable,
                message: "Sync path exists but is not a directory"
            )
        }
        do {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        } catch {
            throw classifyError(error)
        }
    }

    private func coordinatedDirectoryContents(at dirURL: URL) throws -> [URL] {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordErr: NSError?
        var readErr: Error?
        var items: [URL] = []
        coordinator.coordinate(readingItemAt: dirURL, options: .withoutChanges, error: &coordErr) { targetURL in
            do {
                // Must pass options: [] (NOT .skipsHiddenFiles) so `.icloud` evicted placeholders remain visible.
                items = try FileManager.default.contentsOfDirectory(
                    at: targetURL,
                    includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                    options: []
                )
            } catch {
                readErr = error
            }
        }
        if let err = readErr ?? coordErr {
            throw classifyError(err)
        }
        return items
    }

    /// Strict missing-shard predicate for `FolderSyncTransport.push` reads (R7 P0-2):
    /// Returns `true` ONLY for genuine `ENOENT` (POSIX `ENOENT`, or Cocoa `NSFileReadNoSuchFileError`/`NSFileNoSuchFileError`
    /// whose underlying POSIX error, if present, is ALSO `ENOENT`). NEVER classifies `ENXIO`, `ENOTDIR`, `EIO`, or `EPERM` as absent!
    static func isStrictPushReadENOENT(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain {
            return ns.code == Int(ENOENT)
        }
        if ns.domain == NSCocoaErrorDomain && (ns.code == NSFileReadNoSuchFileError || ns.code == NSFileNoSuchFileError) {
            if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
                return isStrictPushReadENOENT(underlying)
            }
            return true
        }
        return false
    }

    private func probeLstatErrno(atPath path: String) -> Int32 {
        if let hook = ioHooks.lstatErrno {
            return hook(path)
        }
        var st = Darwin.stat()
        return Darwin.lstat(path, &st) == 0 ? 0 : errno
    }

    /// Reads an existing shard via `NSFileCoordinator`, returning `nil` ONLY when confirmed absent (`ENOENT`),
    /// and throwing `CloudSyncTransportError` on ANY real I/O, permission, `ENXIO`/`ENOTDIR`, or coordinator error (R6 M5 + R7 P0-2).
    private func coordinatedReadIfExists(from url: URL) throws -> Data? {
        let initialErr = probeLstatErrno(atPath: url.path)
        if initialErr != 0 {
            if initialErr == ENOENT { return nil }
            throw classifyError(NSError(domain: NSPOSIXErrorDomain, code: Int(initialErr)))
        }
        var coordErr: NSError?
        var readErr: Error?
        var data: Data?
        let readAccessor: (URL) -> Void = { targetURL in
            do {
                if let customReadContents = self.ioHooks.readFileContents {
                    data = try customReadContents(targetURL)
                } else {
                    data = try Data(contentsOf: targetURL)
                }
            } catch {
                readErr = error
            }
        }
        if let customCoord = ioHooks.coordinateRead {
            coordErr = customCoord(url, readAccessor)
        } else {
            let coordinator = NSFileCoordinator(filePresenter: nil)
            coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordErr, byAccessor: readAccessor)
        }
        if let err = readErr ?? coordErr {
            // R7 P0-2: After `lstat` confirmed the shard existed, treat read failure as absent ONLY if the error
            // is strictly `ENOENT` AND a follow-up `lstat` confirms the file genuinely disappeared (`ENOENT`).
            if Self.isStrictPushReadENOENT(err) && probeLstatErrno(atPath: url.path) == ENOENT {
                return nil
            }
            throw classifyError(err)
        }
        guard let result = data else {
            throw CloudSyncTransportError(kind: .ioFailure, message: "Failed to read \(url.lastPathComponent)")
        }
        return result
    }

    private func coordinatedRead(from url: URL) throws -> Data {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordErr: NSError?
        var readErr: Error?
        var data: Data?
        coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordErr) { targetURL in
            do {
                data = try Data(contentsOf: targetURL)
            } catch {
                readErr = error
            }
        }
        if let err = readErr ?? coordErr {
            throw classifyError(err)
        }
        guard let result = data else {
            throw CloudSyncTransportError(kind: .ioFailure, message: "Failed to read \(url.lastPathComponent)")
        }
        return result
    }

    private func coordinatedWrite(data: Data, to url: URL, isCurrent: @escaping () -> Bool) throws {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordErr: NSError?
        var writeErr: Error?
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordErr) { targetURL in
            do {
                // Coordination can block while a source is being disabled.
                guard isCurrent() else { return }
                try data.write(to: targetURL, options: .atomic)
            } catch {
                writeErr = error
            }
        }
        if let err = writeErr ?? coordErr {
            throw classifyError(err)
        }
    }

    private func coordinatedDelete(at url: URL) throws {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordErr: NSError?
        var removeErr: Error?
        coordinator.coordinate(writingItemAt: url, options: .forDeleting, error: &coordErr) { targetURL in
            do {
                if FileManager.default.fileExists(atPath: targetURL.path) {
                    try FileManager.default.removeItem(at: targetURL)
                }
            } catch {
                removeErr = error
            }
        }
        if let err = removeErr ?? coordErr {
            throw classifyError(err)
        }
    }

    private func classifyError(_ error: Error) -> CloudSyncTransportError {
        if let err = error as? CloudSyncTransportError { return err }
        let ns = error as NSError
        if SyncIdentityStore.isPermissionNSError(ns) {
            return CloudSyncTransportError(kind: .permissionDenied, message: ns.localizedDescription)
        }
        if SyncIdentityStore.isMissingNSError(ns) {
            return CloudSyncTransportError(
                kind: destination.isICloudDrive ? .iCloudUnavailable : .folderUnavailable,
                message: ns.localizedDescription
            )
        }
        return CloudSyncTransportError(kind: .ioFailure, message: ns.localizedDescription)
    }

    private static func canonicalPath(_ path: String) -> String {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        if realpath(path, &buf) != nil {
            let resolved = String(cString: buf)
            if !resolved.isEmpty { return resolved }
        }
        return (path as NSString).standardizingPath
    }

    private static func peerDirectoryFingerprint(devicesDir: String, ownDeviceId: String) -> String {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: devicesDir) else { return "" }
        var hasher = Hasher()
        var count = 0
        for name in entries.sorted() {
            if name == ownDeviceId { continue }
            if AGYLocator.icloudPlaceholderUnderlyingName(name) != nil {
                hasher.combine(name)
                count += 1
                continue
            }
            guard AGYLocator.isSafeDeviceId(name) else { continue }
            let peerDir = (devicesDir as NSString).appendingPathComponent(name)
            guard AppFS.isDir(peerDir),
                  let files = try? FileManager.default.contentsOfDirectory(atPath: peerDir) else { continue }
            hasher.combine(name)
            for file in files.sorted() {
                let isRelevant = file == AGYLocator.syncDeviceMetaFileName
                    || AGYLocator.syncShardMonthKey(fromFilename: file) != nil
                    || AGYLocator.icloudPlaceholderUnderlyingName(file) != nil
                guard isRelevant else { continue }
                let full = (peerDir as NSString).appendingPathComponent(file)
                hasher.combine(file)
                var st = Darwin.stat()
                if stat(full, &st) == 0 {
                    hasher.combine(st.st_ino)
                    hasher.combine(st.st_mtimespec.tv_sec)
                    hasher.combine(st.st_mtimespec.tv_nsec)
                    hasher.combine(st.st_size)
                }
                count += 1
            }
        }
        return "\(count):\(hasher.finalize())"
    }
}

// MARK: - File-Granularity Sync Directory Watcher (FSEvents + DispatchSource Fallback)

private final class SyncDirectoryWatcher {
    private final class Box {
        let handler: ([String], Bool) -> Void
        init(_ handler: @escaping ([String], Bool) -> Void) { self.handler = handler }
    }

    private let lock = NSLock()
    private var stream: FSEventStreamRef?
    private var fallbackSource: DispatchSourceFileSystemObject?

    deinit {
        stop()
    }

    func start(directoryPath: String, queue: DispatchQueue, onEvents: @escaping ([String], Bool) -> Void) {
        stop()
        guard !directoryPath.isEmpty else { return }

        if startFSEvents(directoryPath: directoryPath, queue: queue, onEvents: onEvents) {
            return
        }
        startDispatchSourceFallback(directoryPath: directoryPath, queue: queue, onEvents: onEvents)
    }

    func stop() {
        let (activeStream, activeSource) = lock.withLock { () -> (FSEventStreamRef?, DispatchSourceFileSystemObject?) in
            let s = stream
            let src = fallbackSource
            stream = nil
            fallbackSource = nil
            return (s, src)
        }
        if let s = activeStream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
        }
        if let src = activeSource {
            src.cancel()
        }
    }

    private func startFSEvents(
        directoryPath: String,
        queue: DispatchQueue,
        onEvents: @escaping ([String], Bool) -> Void
    ) -> Bool {
        let box = Box(onEvents)
        var ctx = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(box).toOpaque(),
            retain: { ptr in
                guard let p = ptr else { return nil }
                _ = Unmanaged<Box>.fromOpaque(p).retain()
                return p
            },
            release: { ptr in
                if let p = ptr { Unmanaged<Box>.fromOpaque(p).release() }
            },
            copyDescription: nil
        )
        let cb: FSEventStreamCallback = { _, info, numEvents, eventPaths, eventFlags, _ in
            guard let info else { return }
            let b = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
            let ptrs = eventPaths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            var paths: [String] = []
            paths.reserveCapacity(numEvents)
            var mustScan = false
            let scanMask = UInt32(
                kFSEventStreamEventFlagMustScanSubDirs
                    | kFSEventStreamEventFlagRootChanged
                    | kFSEventStreamEventFlagMount
                    | kFSEventStreamEventFlagUnmount
            )
            for i in 0..<numEvents {
                paths.append(String(cString: ptrs[i]))
                if (eventFlags[i] & scanMask) != 0 {
                    mustScan = true
                }
            }
            b.handler(paths, mustScan)
        }

        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let created = withExtendedLifetime(box, {
            FSEventStreamCreate(
                kCFAllocatorDefault,
                cb,
                &ctx,
                [directoryPath] as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                0.5,
                flags
            )
        }) else {
            return false
        }
        FSEventStreamSetDispatchQueue(created, queue)
        if FSEventStreamStart(created) {
            lock.withLock { stream = created }
            return true
        }
        FSEventStreamInvalidate(created)
        FSEventStreamRelease(created)
        return false
    }

    private func startDispatchSourceFallback(
        directoryPath: String,
        queue: DispatchQueue,
        onEvents: @escaping ([String], Bool) -> Void
    ) {
        let fd = Darwin.open(directoryPath, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend],
            queue: queue
        )
        source.setEventHandler {
            onEvents([directoryPath], true)
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        lock.withLock { fallbackSource = source }
        source.resume()
    }
}

// MARK: - Cloud Sync Service Shell

final class CloudSyncService {
    private let homeDir: String
    private let identityStore: SyncIdentityStore
    private let transportFactory: (CloudSyncDestination) -> SyncTransport
    private let appVersionString: String
    private let syncQueue = DispatchQueue(label: "com.kuen54.AGYMonitor.cloudsync", qos: .utility)

    private var activeTransport: SyncTransport?
    private var debouncedSyncWork: DispatchWorkItem?
    private lazy var cachedDeviceName: String = DeviceHardwareInfo.currentDeviceName()
    private lazy var cachedHardwareModel: String = DeviceHardwareInfo.currentHardwareModel()

    init(
        homeDir: String = NSHomeDirectory(),
        identityStore: SyncIdentityStore? = nil,
        appVersionString: String = appVersion,
        transportFactory: ((CloudSyncDestination) -> SyncTransport)? = nil
    ) {
        self.homeDir = homeDir
        self.identityStore = identityStore ?? SyncIdentityStore(homeDir: homeDir)
        self.appVersionString = appVersionString
        self.transportFactory = transportFactory ?? { FolderSyncTransport(destination: $0, homeDir: homeDir) }
    }

    deinit {
        cancelScheduledSync()
        stopWatching()
    }

    func localDeviceName() -> String {
        cachedDeviceName
    }

    func syncFolderURL(for destination: CloudSyncDestination) -> URL? {
        guard let rootPath = AGYLocator.syncRoot(for: destination, home: homeDir) else { return nil }
        return URL(fileURLWithPath: rootPath, isDirectory: true)
    }

    func resolveIdentity(completion: @escaping (Result<SyncIdentityResolution, CloudSyncTransportError>) -> Void) {
        syncQueue.async { [identityStore] in
            do {
                let res = try identityStore.resolveIdentity()
                DispatchQueue.main.async { completion(.success(res)) }
            } catch let err as CloudSyncTransportError {
                DispatchQueue.main.async { completion(.failure(err)) }
            } catch {
                let wrapped = CloudSyncTransportError(kind: .ioFailure, message: error.localizedDescription)
                DispatchQueue.main.async { completion(.failure(wrapped)) }
            }
        }
    }

    func applyHardwareMigration(
        migration: PendingHardwareMigration,
        resolution: HardwareMigrationResolution,
        completion: @escaping (Result<SyncIdentityRecord, CloudSyncTransportError>) -> Void
    ) {
        syncQueue.async { [identityStore] in
            do {
                let rec = try identityStore.applyHardwareMigration(migration: migration, resolution: resolution)
                DispatchQueue.main.async { completion(.success(rec)) }
            } catch let err as CloudSyncTransportError {
                DispatchQueue.main.async { completion(.failure(err)) }
            } catch {
                let wrapped = CloudSyncTransportError(kind: .ioFailure, message: error.localizedDescription)
                DispatchQueue.main.async { completion(.failure(wrapped)) }
            }
        }
    }

    func startWatching(
        destination: CloudSyncDestination,
        ownDeviceId: String,
        onRemoteChange: @escaping () -> Void
    ) {
        syncQueue.async { [weak self] in
            guard let self = self else { return }
            let transport = self.transport(for: destination)
            // Ensure sync folder exists before watching when available; fail silently here
            // since performSync will surface availability errors cleanly via CloudSyncMachine.
            try? transport.validateAvailability()
            transport.startWatching(ownDeviceId: ownDeviceId) {
                DispatchQueue.main.async(execute: onRemoteChange)
            }
        }
    }

    func stopWatching() {
        syncQueue.async { [weak self] in
            self?.activeTransport?.stopWatching()
        }
    }

    func scheduleDebouncedSync(afterSeconds delay: Double, onFire: @escaping () -> Void) {
        debouncedSyncWork.schedule(after: max(0.1, delay), on: .main, onFire)
    }

    func cancelScheduledSync() {
        debouncedSyncWork.cancelAndClear()
    }

    func performSync(
        destination: CloudSyncDestination,
        identity: SyncIdentityRecord,
        shouldPush: Bool,
        monthShardsToPush: [String: UsageArchiveData],
        policy: SyncExportPolicy,
        isCurrent: @escaping () -> Bool,
        pullRemote: Bool,
        excludingDeviceIds: Set<String>,
        completion: @escaping (Result<SyncPullPayload?, CloudSyncTransportError>) -> Void
    ) {
        let model = cachedHardwareModel
        let ver = appVersionString
        syncQueue.async { [weak self] in
            guard let self = self else { return }
            let transport = self.transport(for: destination)
            do {
                if shouldPush && isCurrent() {
                    let meta = SyncDeviceMeta(
                        deviceId: identity.deviceId,
                        deviceName: identity.deviceName,
                        hardwareModel: model,
                        appVersion: ver,
                        lastSyncedAt: Date().timeIntervalSince1970,
                        schemaVersion: UsageArchiveData.currentSchema
                    )
                    try transport.push(identity: identity, meta: meta, monthShards: monthShardsToPush,
                                       policy: policy, isCurrent: isCurrent)
                }
                let pulled: SyncPullPayload? = pullRemote
                    ? try transport.pull(ownDeviceId: identity.deviceId, excludingDeviceIds: excludingDeviceIds)
                    : nil
                DispatchQueue.main.async { completion(.success(pulled)) }
            } catch let err as CloudSyncTransportError {
                DispatchQueue.main.async { completion(.failure(err)) }
            } catch {
                let wrapped = CloudSyncTransportError(kind: .ioFailure, message: error.localizedDescription)
                DispatchQueue.main.async { completion(.failure(wrapped)) }
            }
        }
    }

    func deleteRemoteDevice(
        destination: CloudSyncDestination,
        deviceId: String,
        ownDeviceId: String,
        completion: @escaping (Result<Void, CloudSyncTransportError>) -> Void
    ) {
        syncQueue.async { [weak self] in
            guard let self = self else { return }
            let transport = self.transport(for: destination)
            do {
                try transport.removeRemoteDevice(deviceId: deviceId, ownDeviceId: ownDeviceId)
                DispatchQueue.main.async { completion(.success(())) }
            } catch let err as CloudSyncTransportError {
                DispatchQueue.main.async { completion(.failure(err)) }
            } catch {
                let wrapped = CloudSyncTransportError(kind: .ioFailure, message: error.localizedDescription)
                DispatchQueue.main.async { completion(.failure(wrapped)) }
            }
        }
    }

    private func transport(for destination: CloudSyncDestination) -> SyncTransport {
        if let active = activeTransport, active.destination == destination {
            return active
        }
        activeTransport?.stopWatching()
        let next = transportFactory(destination)
        activeTransport = next
        return next
    }
}
