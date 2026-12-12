import Foundation
import Testing
@testable import AGYCore

@Suite("Core_CloudSync")
struct CloudSyncTests {

    // MARK: - AGYLocator Cloud Sync Path Safety & iCloud Placeholder Parsing

    @Test("AGYLocator resolves sync paths and rejects unsafe deviceIds / invalid month keys")
    func locatorSyncPathsAndSafety() {
        let home = "/Users/demo"
        #expect(AGYLocator.syncIdentityPath(home: home) == "/Users/demo/Library/Application Support/AGYMonitor/sync-identity.json")
        #expect(AGYLocator.defaultICloudDriveSyncDir(home: home) == "/Users/demo/Library/Mobile Documents/com~apple~CloudDocs/AGYMonitor")

        #expect(AGYLocator.syncRoot(for: .iCloudDrive, home: home) == "/Users/demo/Library/Mobile Documents/com~apple~CloudDocs/AGYMonitor")
        #expect(AGYLocator.syncRoot(for: .customFolder(path: "~/Dropbox/AGYSync"), home: home) == "/Users/demo/Dropbox/AGYSync")
        #expect(AGYLocator.syncRoot(for: .customFolder(path: "/Volumes/Shared/AGY"), home: home) == "/Volumes/Shared/AGY")
        #expect(AGYLocator.syncRoot(for: .customFolder(path: "   \n  "), home: home) == nil)

        let root = "/Users/demo/Sync"
        let validId = "550E8400-E29B-41D4-A716-446655440000"
        #expect(AGYLocator.isSafeDeviceId(validId))
        #expect(AGYLocator.isSafeDeviceId("mac-studio_01.local"))
        #expect(AGYLocator.syncDevicesDir(root: root) == "/Users/demo/Sync/devices")
        #expect(AGYLocator.syncDeviceDir(root: root, deviceId: validId) == "/Users/demo/Sync/devices/\(validId)")
        #expect(AGYLocator.syncDeviceMetaPath(root: root, deviceId: validId) == "/Users/demo/Sync/devices/\(validId)/device.json")
        #expect(AGYLocator.syncDeviceShardPath(root: root, deviceId: validId, yearMonth: "2026-12") == "/Users/demo/Sync/devices/\(validId)/2026-12.json")

        // Reject invalid month keys
        for badYM in ["", "2026-13", "2026-00", "../2026-12", "2026-12-01", "unknown"] {
            #expect(AGYLocator.syncDeviceShardPath(root: root, deviceId: validId, yearMonth: badYM) == nil)
        }

        // Reject unsafe device IDs
        let unsafeIds = [
            "", " ", "\t\n", " leading", "trailing ",
            ".", "..", ".hidden", "../evil", "a/b", "a\\b", "a..b",
            "bad\0id", "bad\nid", "bad\u{007F}id", "bad\u{0085}id",
        ]
        for bad in unsafeIds {
            #expect(!AGYLocator.isSafeDeviceId(bad), "Expected unsafe deviceId rejected: \(bad.debugDescription)")
            #expect(AGYLocator.syncDeviceDir(root: root, deviceId: bad) == nil)
            #expect(AGYLocator.syncDeviceMetaPath(root: root, deviceId: bad) == nil)
            #expect(AGYLocator.syncDeviceShardPath(root: root, deviceId: bad, yearMonth: "2026-12") == nil)
        }

        // Empty root rejected
        #expect(AGYLocator.syncDeviceDir(root: "   ", deviceId: validId) == nil)
    }

    @Test("AGYLocator parses macOS .icloud evicted placeholders and shard month keys cleanly")
    func locatorICloudPlaceholderAndShardFilename() {
        #expect(AGYLocator.icloudPlaceholderUnderlyingName(".2026-12.json.icloud") == "2026-12.json")
        #expect(AGYLocator.icloudPlaceholderUnderlyingName(".device.json.icloud") == "device.json")
        #expect(AGYLocator.icloudPlaceholderUnderlyingName(".2025-01.json.icloud") == "2025-01.json")

        for nonPlaceholder in [
            "", "2026-12.json", "device.json", ".DS_Store",
            ".icloud", "..icloud", "...icloud", "....icloud",
            "..hidden.json.icloud", "../evil.json.icloud", ".a/b.json.icloud",
            ".a\\b.json.icloud", ".2026-12.json.ICLOUD", ". .icloud",
        ] {
            #expect(AGYLocator.icloudPlaceholderUnderlyingName(nonPlaceholder) == nil,
                    "Expected nil for \(nonPlaceholder.debugDescription)")
        }

        #expect(AGYLocator.syncShardMonthKey(fromFilename: "2026-12.json") == "2026-12")
        #expect(AGYLocator.syncShardMonthKey(fromFilename: "device.json") == nil)
        #expect(AGYLocator.syncShardMonthKey(fromFilename: ".2026-12.json.icloud") == nil)
        #expect(AGYLocator.syncShardMonthKey(fromFilename: "2026-13.json") == nil)
        #expect(AGYLocator.syncShardMonthKey(fromFilename: "../2026-12.json") == nil)
    }

    // MARK: - Models, Codable Validation & Hardware Migration Detection

    @Test("SyncIdentityRecord detects hardware UUID changes case-insensitively and rejects unsafe decoded IDs")
    func identityHardwareMigrationAndCodableGuard() throws {
        let id = SyncIdentityRecord(
            deviceId: "dev-studio",
            hardwareUUID: "A1B2C3D4-0000-1111-2222-333344445555",
            deviceName: "Mac Studio",
            createdAt: 1_700_000_000
        )

        // Same UUID (different case) -> no migration
        #expect(id.detectHardwareMigration(currentHardwareUUID: "a1b2c3d4-0000-1111-2222-333344445555") == nil)
        // Empty current UUID -> no false positive
        #expect(id.detectHardwareMigration(currentHardwareUUID: "  ") == nil)

        // Different hardware UUID -> PendingHardwareMigration
        let mig = id.detectHardwareMigration(currentHardwareUUID: "FFFFFFFF-9999-8888-7777-666655554444")
        #expect(mig == PendingHardwareMigration(
            existingDeviceId: "dev-studio",
            existingDeviceName: "Mac Studio",
            previousHardwareUUID: "A1B2C3D4-0000-1111-2222-333344445555",
            currentHardwareUUID: "FFFFFFFF-9999-8888-7777-666655554444"
        ))

        // Codable round-trip
        let roundTripped = try JSONDecoder().decode(SyncIdentityRecord.self, from: try JSONEncoder().encode(id))
        #expect(roundTripped == id)

        // Unsafe deviceId in JSON must fail decoding
        let evilIdentity = Data("""
        {"deviceId":"../escape","hardwareUUID":"abc","deviceName":"Evil","createdAt":100}
        """.utf8)
        #expect(throws: Error.self) {
            _ = try JSONDecoder().decode(SyncIdentityRecord.self, from: evilIdentity)
        }

        let evilMeta = Data("""
        {"deviceId":"a/b","deviceName":"Evil","hardwareModel":"Mac","appVersion":"3.1.0","lastSyncedAt":100,"schemaVersion":5}
        """.utf8)
        #expect(throws: Error.self) {
            _ = try JSONDecoder().decode(SyncDeviceMeta.self, from: evilMeta)
        }

        // Destination persistence helpers
        #expect(CloudSyncDestination.fromPersisted(kind: nil, customFolderPath: nil) == .iCloudDrive)
        #expect(CloudSyncDestination.fromPersisted(kind: "customFolder", customFolderPath: "   ") == .iCloudDrive)
        #expect(CloudSyncDestination.fromPersisted(kind: "customFolder", customFolderPath: "/tmp/sync") == .customFolder(path: "/tmp/sync"))
        #expect(CloudSyncDestination.iCloudDrive.storageKindRawValue == "icloud")
        #expect(CloudSyncDestination.customFolder(path: "/tmp/sync").storageKindRawValue == "customFolder")
    }

    // MARK: - CloudSyncMachine State Transitions

    @Test("Default-OFF invariant: disabled CloudSyncMachine emits ZERO effects on launch, panel open, wake, or local/remote dirties")
    func defaultOffEmitsZeroEffects() {
        var state = CloudSyncState()
        #expect(!state.isEnabled)
        #expect(state.phase == .disabled)
        #expect(state.totalDeviceCount == 0)
        #expect(!state.canSyncNow)

        #expect(CloudSyncMachine.reduce(&state, event: .appLaunched(now: 1000)).isEmpty)
        #expect(CloudSyncMachine.reduce(&state, event: .panelOpened(now: 1005)).isEmpty)
        #expect(CloudSyncMachine.reduce(&state, event: .systemWake(now: 1010)).isEmpty)
        #expect(CloudSyncMachine.reduce(&state, event: .localMonthsDirtied(["2026-12"], now: 1015)).isEmpty)
        #expect(CloudSyncMachine.reduce(&state, event: .remoteChangeDetected(now: 1020)).isEmpty)
        #expect(CloudSyncMachine.reduce(&state, event: .manualSyncRequested(now: 1025)).isEmpty)
        #expect(CloudSyncMachine.reduce(&state, event: .debouncedSyncFired(now: 1030)).isEmpty)
        #expect(CloudSyncMachine.reduce(&state, event: .appWillTerminate).isEmpty)
        #expect(state.phase == .disabled)
    }

    @Test("Enable -> resolve identity -> initial sync -> debounce/throttle -> follow-up coalescing -> disable stale guard")
    func fullLifecycleCoalescingAndStaleGuard() {
        var state = CloudSyncState()
        let identity = SyncIdentityRecord(deviceId: "dev-a", hardwareUUID: "HW-A", deviceName: "Mac Studio", createdAt: 1000)
        let peerB = SyncDeviceMeta(deviceId: "dev-b", deviceName: "MacBook Pro", hardwareModel: "Mac15,6", appVersion: "3.1.0", lastSyncedAt: 2000)
        let peerC = SyncDeviceMeta(deviceId: "dev-c", deviceName: "Mac mini", hardwareModel: "Mac14,3", appVersion: "3.1.0", lastSyncedAt: 2500)
        let selfEcho = SyncDeviceMeta(deviceId: "dev-a", deviceName: "Mac Studio", lastSyncedAt: 2600)

        // 1. Enable Cloud Sync
        let e1 = CloudSyncMachine.reduce(&state, event: .setEnabled(true, now: 1000))
        #expect(state.isEnabled)
        #expect(state.isResolvingIdentity)
        #expect(e1 == [.persistConfig(enabled: true, destination: .iCloudDrive), .resolveIdentity])

        // 2. Identity resolves -> starts watcher and performs initial full sync
        let e2 = CloudSyncMachine.reduce(&state, event: .identityResolved(identity, now: 1001))
        #expect(state.phase == .syncing)
        #expect(state.localDeviceName == "Mac Studio")
        let gen1 = state.syncGeneration
        #expect(e2 == [
            .startWatching(destination: .iCloudDrive),
            .performSync(generation: gen1, destination: .iCloudDrive, identity: identity, dirtyMonths: [], pushAllLocal: true, pullRemote: true),
        ])

        // 3. While syncing, local month dirtied & remote change arrives -> coalesced without parallel sync!
        #expect(CloudSyncMachine.reduce(&state, event: .localMonthsDirtied(["2026-12", "invalid"], now: 1002)).isEmpty)
        #expect(state.dirtyMonths == ["2026-12"])
        #expect(CloudSyncMachine.reduce(&state, event: .remoteChangeDetected(now: 1003)).isEmpty)
        #expect(state.pendingPull)

        // 4. First sync succeeds -> peer list sorted desc by lastSyncedAt (self filtered out!), AND immediately triggers coalesced follow-up!
        let e4 = CloudSyncMachine.reduce(&state, event: .syncSucceeded(generation: gen1, remoteDevices: [peerB, selfEcho, peerC], now: 1005))
        #expect(state.remoteDevices.map(\.deviceId) == ["dev-c", "dev-b"])
        #expect(state.totalDeviceCount == 3)
        #expect(state.phase == .syncing)
        let gen2 = state.syncGeneration
        #expect(gen2 == gen1 + 1)
        #expect(e4 == [
            .performSync(generation: gen2, destination: .iCloudDrive, identity: identity, dirtyMonths: ["2026-12"], pushAllLocal: false, pullRemote: true),
        ])

        // 5. Follow-up sync succeeds with nil remoteDevices (push-only style) -> preserves peer list and transitions to .synced
        let e5 = CloudSyncMachine.reduce(&state, event: .syncSucceeded(generation: gen2, remoteDevices: nil, now: 1010))
        #expect(e5.isEmpty)
        #expect(state.phase == .synced(lastAt: 1010))
        #expect(state.remoteDevices.map(\.deviceId) == ["dev-c", "dev-b"])

        // 6. Panel open within 30s throttle is skipped; after 30s triggers pull
        #expect(CloudSyncMachine.reduce(&state, event: .panelOpened(now: 1025)).isEmpty)
        let e6 = CloudSyncMachine.reduce(&state, event: .panelOpened(now: 1041))
        #expect(state.phase == .syncing)
        let gen3 = state.syncGeneration
        #expect(e6 == [
            .cancelScheduledSync,
            .performSync(generation: gen3, destination: .iCloudDrive, identity: identity, dirtyMonths: [], pushAllLocal: false, pullRemote: true),
        ])

        // 7. Local dirty during idle schedules 5s debounce; failure restores dirtyMonths!
        _ = CloudSyncMachine.reduce(&state, event: .syncSucceeded(generation: gen3, remoteDevices: [peerB, peerC], now: 1042))
        let e7 = CloudSyncMachine.reduce(&state, event: .localMonthsDirtied(["2026-11"], now: 1045))
        #expect(e7 == [.scheduleDebouncedSync(afterSeconds: CloudSyncTiming.localPushDebounceSeconds)])
        let e8 = CloudSyncMachine.reduce(&state, event: .debouncedSyncFired(now: 1050))
        let gen4 = state.syncGeneration
        #expect(e8 == [
            .performSync(generation: gen4, destination: .iCloudDrive, identity: identity, dirtyMonths: ["2026-11"], pushAllLocal: false, pullRemote: false),
        ])

        // Fail gen4 -> dirty month "2026-11" is restored so it's never lost, and lastSyncedAt (1042) is preserved in .error!
        _ = CloudSyncMachine.reduce(&state, event: .syncFailed(generation: gen4, kind: .iCloudUnavailable, message: "iCloud signed out", now: 1052))
        #expect(state.dirtyMonths == ["2026-11"])
        #expect(state.phase == .error(.iCloudUnavailable, message: "iCloud signed out", lastSyncedAt: 1042))

        // Manual retry from .error re-attaches watcher and retries with restored dirty months!
        let eRetry = CloudSyncMachine.reduce(&state, event: .manualSyncRequested(now: 1060))
        let gen5 = state.syncGeneration
        #expect(eRetry == [
            .cancelScheduledSync,
            .startWatching(destination: .iCloudDrive),
            .performSync(generation: gen5, destination: .iCloudDrive, identity: identity, dirtyMonths: ["2026-11"], pushAllLocal: true, pullRemote: true),
        ])

        // Disable mid-sync -> clears remote data, stops watcher, ignores stale completion of gen5!
        let eOff = CloudSyncMachine.reduce(&state, event: .setEnabled(false, now: 1062))
        #expect(state.phase == .disabled)
        #expect(state.remoteDevices.isEmpty)
        #expect(eOff == [
            .persistConfig(enabled: false, destination: .iCloudDrive),
            .stopWatching,
            .cancelScheduledSync,
            .clearRemoteData,
        ])
        #expect(CloudSyncMachine.reduce(&state, event: .syncSucceeded(generation: gen5, remoteDevices: [peerB], now: 1065)).isEmpty)
        #expect(state.phase == .disabled)
        #expect(state.remoteDevices.isEmpty)
    }

    @Test("Hardware migration pauses sync, suppresses repeat auto-prompts, and resumes cleanly after resolution")
    func hardwareMigrationPromptSuppressionAndResolution() {
        var state = CloudSyncState(isEnabled: true, destination: .iCloudDrive)
        let migration = PendingHardwareMigration(
            existingDeviceId: "old-mac-id",
            existingDeviceName: "Old MacBook",
            previousHardwareUUID: "HW-OLD",
            currentHardwareUUID: "HW-NEW"
        )

        // App launch triggers identity resolution
        #expect(CloudSyncMachine.reduce(&state, event: .appLaunched(now: 1000)) == [.resolveIdentity])

        // Migration detected -> stops watcher, awaits decision, shouldAutoPromptMigration == true
        let eMig = CloudSyncMachine.reduce(&state, event: .hardwareMigrationDetected(migration))
        #expect(eMig == [.stopWatching, .cancelScheduledSync])
        #expect(state.phase == .awaitingMigrationDecision(migration))
        #expect(state.pendingMigration == migration)
        #expect(state.shouldAutoPromptMigration)
        #expect(!state.canSyncNow)

        // Manual sync / panel open / remote changes MUST NOT sync while awaiting decision
        #expect(CloudSyncMachine.reduce(&state, event: .manualSyncRequested(now: 1005)).isEmpty)
        #expect(CloudSyncMachine.reduce(&state, event: .panelOpened(now: 1050)).isEmpty)
        #expect(CloudSyncMachine.reduce(&state, event: .remoteChangeDetected(now: 1051)).isEmpty)

        // Auto-prompt shown once -> shouldAutoPromptMigration flips to false (zero spam!), pendingMigration stays active
        #expect(CloudSyncMachine.reduce(&state, event: .migrationPromptShown).isEmpty)
        #expect(!state.shouldAutoPromptMigration)
        #expect(state.pendingMigration == migration)

        // Deferring keeps migration pending without re-prompting
        #expect(CloudSyncMachine.reduce(&state, event: .migrationPromptDeferred).isEmpty)
        #expect(!state.shouldAutoPromptMigration)
        #expect(state.pendingMigration == migration)

        // User resolves via .replaceOldDevice (double-dispatch guarded by isResolvingIdentity)
        let eRes = CloudSyncMachine.reduce(&state, event: .resolveHardwareMigration(.replaceOldDevice))
        #expect(eRes == [.applyHardwareMigration(migration: migration, resolution: .replaceOldDevice)])
        #expect(CloudSyncMachine.reduce(&state, event: .resolveHardwareMigration(.addAsNewDevice)).isEmpty)

        // Identity updated -> clears migration state, starts watcher, runs full sync!
        let updatedIdentity = SyncIdentityRecord(deviceId: "old-mac-id", hardwareUUID: "HW-NEW", deviceName: "New MacBook", createdAt: 1000)
        let eDone = CloudSyncMachine.reduce(&state, event: .identityResolved(updatedIdentity, now: 1060))
        #expect(state.pendingMigration == nil)
        #expect(!state.shouldAutoPromptMigration)
        #expect(state.phase == .syncing)
        #expect(eDone == [
            .startWatching(destination: .iCloudDrive),
            .performSync(generation: state.syncGeneration, destination: .iCloudDrive, identity: updatedIdentity, dirtyMonths: [], pushAllLocal: true, pullRemote: true),
        ])
    }

    @Test("Destination switching and remote device removal protect own device and handle errors cleanly")
    func destinationSwitchAndRemoteDeviceRemoval() {
        let identity = SyncIdentityRecord(deviceId: "dev-self", hardwareUUID: "HW-1", deviceName: "My Mac", createdAt: 1000)
        let peer = SyncDeviceMeta(deviceId: "dev-peer", deviceName: "Work Mac", lastSyncedAt: 2000)
        var state = CloudSyncState(isEnabled: true, destination: .iCloudDrive, identity: identity, remoteDevices: [peer], lastSyncedAt: 2000)

        // Never remove own device or unsafe deviceId
        #expect(CloudSyncMachine.reduce(&state, event: .removeRemoteDevice(deviceId: "dev-self", now: 2100)).isEmpty)
        #expect(CloudSyncMachine.reduce(&state, event: .removeRemoteDevice(deviceId: "../evil", now: 2100)).isEmpty)
        #expect(state.remoteDevices.count == 1)

        // Remove peer -> optimistically hides and emits delete effect
        let eDel = CloudSyncMachine.reduce(&state, event: .removeRemoteDevice(deviceId: "dev-peer", now: 2100))
        #expect(eDel == [.deleteRemoteDevice(destination: .iCloudDrive, deviceId: "dev-peer")])
        #expect(state.remoteDevices.isEmpty)
        #expect(state.hiddenDeviceIds.contains("dev-peer"))

        // If an in-flight sync finishes before delete completes, hiddenDeviceIds keeps peer out!
        #expect(CloudSyncMachine.sortedRemoteDevices([peer], excludingOwnId: "dev-self", hiddenIds: state.hiddenDeviceIds).isEmpty)

        // Delete succeeds -> clears hidden flag
        #expect(CloudSyncMachine.reduce(&state, event: .remoteDeviceRemoved(deviceId: "dev-peer", succeeded: true, errorKind: nil, errorMessage: nil, now: 2101)).isEmpty)
        #expect(state.hiddenDeviceIds.isEmpty)

        // Switch destination to Custom Folder -> persists, stops old watcher, clears remote data, restarts watcher & syncs
        let custom = CloudSyncDestination.customFolder(path: "/Users/demo/SyncFolder")
        let eDest = CloudSyncMachine.reduce(&state, event: .setDestination(custom, now: 2200))
        #expect(state.destination == custom)
        #expect(eDest == [
            .persistConfig(enabled: true, destination: custom),
            .stopWatching,
            .cancelScheduledSync,
            .clearRemoteData,
            .startWatching(destination: custom),
            .performSync(generation: state.syncGeneration, destination: custom, identity: identity, dirtyMonths: [], pushAllLocal: true, pullRemote: true),
        ])

        // Empty custom folder path is rejected as no-op
        #expect(CloudSyncMachine.reduce(&state, event: .setDestination(.customFolder(path: "   "), now: 2201)).isEmpty)
        #expect(state.destination == custom)
    }

    @Test("Disable -> re-enable clears stale identity and blocks sync until identity resolution completes")
    func disableReEnableClearsStaleIdentityAndGuardsResolution() {
        let oldId = SyncIdentityRecord(deviceId: "dev-old", hardwareUUID: "HW-1", deviceName: "Old Mac", createdAt: 1000)
        var state = CloudSyncState(isEnabled: true, destination: .iCloudDrive, identity: oldId, lastSyncedAt: 1500)

        // Disable clears identity
        _ = CloudSyncMachine.reduce(&state, event: .setEnabled(false, now: 2000))
        #expect(state.identity == nil)
        #expect(state.phase == .disabled)

        // Re-enable enters isResolvingIdentity = true
        let eOn = CloudSyncMachine.reduce(&state, event: .setEnabled(true, now: 2001))
        #expect(eOn == [.persistConfig(enabled: true, destination: .iCloudDrive), .resolveIdentity])
        #expect(state.isResolvingIdentity)
        #expect(state.identity == nil)

        // Events while resolving identity MUST NOT start or schedule syncs with any stale identity
        #expect(CloudSyncMachine.reduce(&state, event: .localMonthsDirtied(["2026-12"], now: 2002)).isEmpty)
        #expect(state.dirtyMonths == ["2026-12"])
        #expect(CloudSyncMachine.reduce(&state, event: .remoteChangeDetected(now: 2003)).isEmpty)
        #expect(CloudSyncMachine.reduce(&state, event: .debouncedSyncFired(now: 2004)).isEmpty)
        #expect(CloudSyncMachine.reduce(&state, event: .manualSyncRequested(now: 2005)).isEmpty)
        #expect(CloudSyncMachine.reduce(&state, event: .panelOpened(now: 2050)).isEmpty)
        #expect(CloudSyncMachine.reduce(&state, event: .systemWake(now: 2060)).isEmpty)

        // Destination change while resolving persists & clears remote data WITHOUT starting sync prematurely
        let custom = CloudSyncDestination.customFolder(path: "/Users/demo/Custom")
        let eDest = CloudSyncMachine.reduce(&state, event: .setDestination(custom, now: 2065))
        #expect(eDest == [
            .persistConfig(enabled: true, destination: custom),
            .stopWatching,
            .cancelScheduledSync,
            .clearRemoteData,
        ])
        #expect(state.isResolvingIdentity)
        #expect(state.phase == .idle)

        // When identity resolves, sync starts against the NEW destination with accumulated dirtyMonths!
        let newId = SyncIdentityRecord(deviceId: "dev-new", hardwareUUID: "HW-2", deviceName: "New Mac", createdAt: 2070)
        let eResolved = CloudSyncMachine.reduce(&state, event: .identityResolved(newId, now: 2070))
        #expect(eResolved == [
            .startWatching(destination: custom),
            .performSync(generation: state.syncGeneration, destination: custom, identity: newId, dirtyMonths: ["2026-12"], pushAllLocal: true, pullRemote: true),
        ])
    }

    @Test("Push-only sync does not throttle subsequent panelOpened pull, and debouncedSyncFired re-watches after error")
    func pushOnlyDoesNotThrottlePullAndDebouncedRecoversWatcher() {
        let identity = SyncIdentityRecord(deviceId: "dev-a", hardwareUUID: "HW-A", deviceName: "Mac Studio", createdAt: 1000)
        var state = CloudSyncState(isEnabled: true, destination: .iCloudDrive)
        _ = CloudSyncMachine.reduce(&state, event: .appLaunched(now: 1000))
        _ = CloudSyncMachine.reduce(&state, event: .identityResolved(identity, now: 1001))
        let gen1 = state.syncGeneration
        _ = CloudSyncMachine.reduce(&state, event: .syncSucceeded(generation: gen1, remoteDevices: [], now: 1010))
        #expect(state.lastAutoPullAt == 1010)

        // 25s later (t=1035), a background debounced push runs (pullRemote == false) and succeeds at t=1036
        _ = CloudSyncMachine.reduce(&state, event: .localMonthsDirtied(["2026-12"], now: 1030))
        let ePush = CloudSyncMachine.reduce(&state, event: .debouncedSyncFired(now: 1035))
        let gen2 = state.syncGeneration
        #expect(ePush == [
            .performSync(generation: gen2, destination: .iCloudDrive, identity: identity, dirtyMonths: ["2026-12"], pushAllLocal: false, pullRemote: false),
        ])
        _ = CloudSyncMachine.reduce(&state, event: .syncSucceeded(generation: gen2, remoteDevices: nil, now: 1036))
        // Push-only sync MUST NOT overwrite lastAutoPullAt (stays 1010)!
        #expect(state.lastAutoPullAt == 1010)

        // At t=1041 (31s after last pull at 1010, only 5s after push at 1036), panelOpened MUST pull!
        let ePanel = CloudSyncMachine.reduce(&state, event: .panelOpened(now: 1041))
        let gen3 = state.syncGeneration
        #expect(ePanel == [
            .cancelScheduledSync,
            .performSync(generation: gen3, destination: .iCloudDrive, identity: identity, dirtyMonths: [], pushAllLocal: false, pullRemote: true),
        ])

        // If gen3 fails into .error, a later debouncedSyncFired re-emits .startWatching before syncing!
        _ = CloudSyncMachine.reduce(&state, event: .syncFailed(generation: gen3, kind: .folderUnavailable, message: "Offline", now: 1042))
        #expect(state.phase.errorKind == .folderUnavailable)
        _ = CloudSyncMachine.reduce(&state, event: .localMonthsDirtied(["2026-12"], now: 1050))
        let eRecover = CloudSyncMachine.reduce(&state, event: .debouncedSyncFired(now: 1055))
        let gen4 = state.syncGeneration
        #expect(eRecover == [
            .startWatching(destination: .iCloudDrive),
            .performSync(generation: gen4, destination: .iCloudDrive, identity: identity, dirtyMonths: ["2026-12"], pushAllLocal: false, pullRemote: false),
        ])
    }
}
