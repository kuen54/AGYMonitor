import Foundation
import Testing
@testable import AGYCore

@Suite("Core_CloudSync")
struct CloudSyncTests {

    @Test("Disabled sources never enter exports or reappear from a same-device cloud shard")
    func authorizedMonthExport() throws {
        var selection = DataSourceSelectionState(enabledSources: [.antigravity])
        var local = UsageArchiveData()
        let month = "2026-12"
        func record(_ source: AgentSource, _ model: String, _ name: String) {
            let daily = DailyUsage(dateString: "2026-12-05", day: 5, cost: 2, totalTokens: 20,
                models: [ModelUsage(id: model, name: model, cost: 2, messages: 1, inputTokens: 20, outputTokens: 0)],
                workspaces: [WorkspaceUsage(name: name, cost: 2, tokens: 20, sessions: 1)])
            UsageArchiveLogic.mergeDay(daily, into: &local, for: source)
            UsageArchiveLogic.mergeTime(TimeData(gapMinutes: 10, days: [
                "2026-12-05": DayTimeUsage(intervals: [.init(startSec: 100, endSec: 200, model: model)], totalSeconds: 100)
            ]), into: &local, for: source)
        }
        for src in [AgentSource.codex, .claudeCode] {
            _ = DataSourceSelectionMachine.reduce(&selection, event: .setSourceEnabled(src, true))
        }
        record(.codex, "gpt_terra", "private-cdx")
        record(.claudeCode, "claude_opus", "private-cc")
        let before = SyncExportPolicy(enabledSources: selection.enabledSources).shard(local, month: month)
        #expect(before.sources.count == 2)
        for src in [AgentSource.codex, .claudeCode] {
            _ = DataSourceSelectionMachine.reduce(&selection, event: .setSourceEnabled(src, false))
        }
        let policy = SyncExportPolicy(enabledSources: selection.enabledSources)
        #expect(policy.shard(local, month: month).isEmpty)
        record(.antigravity, "neon", "allowed")
        let exported = policy.shard(local, month: month)
        #expect(exported.sources == [.antigravity: local.days])
        #expect(policy.shard(local, month: "2026-11").isEmpty)
        #expect(policy.shard(local, month: "bad-key").isEmpty)
        let merged = policy.mergeSameDeviceMonth(existing: before, incoming: local, month: month)
        #expect(merged == exported)
        let wire = String(decoding: try JSONEncoder().encode(merged), as: UTF8.self)
        #expect(wire.contains("allowed"))
        for forbidden in ["private-", "codex", "claudeCode", "gpt_terra", "claude_opus"] {
            #expect(!wire.contains(forbidden))
        }
        #expect(local.sources.count == 3)
        _ = DataSourceSelectionMachine.reduce(&selection, event: .setSourceEnabled(.codex, true))
        let resumed = SyncExportPolicy(enabledSources: selection.enabledSources).shard(local, month: month)
        #expect(resumed.sources[.codex] == before.sources[.codex])
        #expect(resumed.sources[.claudeCode] == nil)
    }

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

    @Test("Stage 3 sync exclusion change bumps archiveRemoteRev, invalidates cached year projection, rejects stale callbacks & preserves attribution conservation")
    func syncExclusionChangeInvalidatesYearCacheAndReconcilesAttribution() {
        var devLocal = UsageArchiveData()
        UsageArchiveLogic.mergeDaily([
            DailyUsage(
                dateString: "2026-12-10", day: 10, cost: 4.0, totalTokens: 40_000,
                models: [ModelUsage(id: "carbon", name: "Carbon", cost: 4.0, messages: 2, inputTokens: 40_000, outputTokens: 0)]
            )
        ], into: &devLocal, for: .antigravity)
        let localAgyTime: [String: DayTimeUsage] = [
            "2026-12-10": DayTimeUsage(intervals: [ActiveInterval(startSec: 36_000, endSec: 37_800, model: "carbon")], totalSeconds: 1800)
        ]

        var devPeerB = UsageArchiveData()
        UsageArchiveLogic.mergeDaily([
            DailyUsage(
                dateString: "2026-12-10", day: 10, cost: 6.0, totalTokens: 60_000,
                models: [ModelUsage(id: "gpt_astra", name: "GPT Astra", cost: 6.0, messages: 3, inputTokens: 60_000, outputTokens: 0)]
            )
        ], into: &devPeerB, for: .codex)
        UsageArchiveLogic.mergeTime(TimeData(gapMinutes: 10, days: [
            "2026-12-10": DayTimeUsage(intervals: [ActiveInterval(startSec: 36_900, endSec: 38_700, model: "gpt_astra")], totalSeconds: 1800)
        ]), into: &devPeerB, for: .codex)

        let remotes = ["dev-b": devPeerB]

        // Rev 1: dev-b included -> Year cache stores remote peer intervals; ALL time = 2700s (45m union)
        var cache = YearTimeIntervalCache(maxYears: 6)
        var gate = YearTimeProjectionGate()
        let keyRev1 = YearTimeCacheKey(year: 2026, enabledSourcesMask: 3, timeZoneId: "UTC|0|0", archiveRemoteRev: 1)
        let idRev1 = YearTimeProjectionIdentity(year: 2026, effectiveSourcesMask: 3, timeZoneId: "UTC|0|0", archiveRemoteRev: 1, consumer: .foreground)
        let gen1 = gate.beginLoad(identity: idRev1, cacheKey: keyRev1, force: false, hasCachedValue: false)
        #expect(gen1 == 1)

        let entryRev1 = YearTimeCachedYear(
            key: keyRev1,
            perSourceDays: [.antigravity: localAgyTime, .codex: [:]],
            sourceAvailability: [.antigravity: .available, .codex: .available],
            remoteDaysBySource: [
                .codex: [UsageArchiveLogic.timeDays(devPeerB, yearMonth: "2026-12", sources: [.codex])]
            ]
        )
        cache.store(entryRev1)
        let projRev1 = YearTimeIntervalCache.project(entry: entryRev1, effectiveSources: [.antigravity, .codex], consumer: .foreground)
        #expect(projRev1.days["2026-12-10"] == 2700)
        #expect(projRev1.hasRemoteData == true)

        // User removes/hides remote device "dev-b" -> excluded set changes -> archiveRemoteRev bumps to 2!
        let keyRev2 = YearTimeCacheKey(year: 2026, enabledSourcesMask: 3, timeZoneId: "UTC|0|0", archiveRemoteRev: 2)
        // Old rev-1 cache entry MUST miss rev-2 key, and stale rev-1 completion MUST be rejected by gate!
        #expect(cache.entry(for: keyRev2) == nil)
        #expect(!gate.isCurrent(generation: 1, cacheKey: keyRev1, currentCacheKey: keyRev2))

        // Re-project with excludedDeviceIds = ["dev-b"] -> remote peer excluded from both attribution and time!
        let remoteCdxExcluded = MultiDeviceArchiveLogic.remoteDailyBreakdown(
            remoteDevices: remotes,
            yearMonth: "2026-12",
            sources: [.codex],
            excludingDeviceIds: ["dev-b"]
        )
        #expect(remoteCdxExcluded.isEmpty)
        let localAgyPeriod = ExternalParsersLogic.periodUsageFromDailyPreservingWorkspaces(
            UsageArchiveLogic.dailyBreakdown(devLocal, yearMonth: "2026-12", sources: [.antigravity])
        )
        let (heroAfterExclude, bdAfterExclude) = ExternalParsersLogic.combineAttributedPeriodUsages([
            .init(source: .antigravity, period: localAgyPeriod, isAvailable: true, hasRemoteData: false),
            .init(source: .codex, period: PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0), isAvailable: true, hasRemoteData: false),
        ])
        #expect(bdAfterExclude.isConserved(against: heroAfterExclude))
        #expect(bdAfterExclude.hasRemoteData == false)
        #expect(abs(bdAfterExclude.totalCostUSD - 4.0) <= 1e-9)

        let entryRev2 = YearTimeCachedYear(
            key: keyRev2,
            perSourceDays: [.antigravity: localAgyTime, .codex: [:]],
            sourceAvailability: [.antigravity: .available, .codex: .available],
            remoteDaysBySource: [:]
        )
        cache.store(entryRev2)
        let projRev2 = YearTimeIntervalCache.project(entry: entryRev2, effectiveSources: [.antigravity, .codex], consumer: .foreground)
        #expect(projRev2.days["2026-12-10"] == 1800) // Back to local 30m!
        #expect(projRev2.hasRemoteData == false)
        #expect(projRev2.hasMergedOverlaps == false)
    }

    @Test("Stage 3 P1-09 & P0-07: scoped contributing remote device counts ignore unrelated year/source & remoteWorkspaceCoverage detects legacy unattributed / top-5 truncation")
    func scopedContributingRemoteDeviceCountsAndRemoteWorkspaceCoverage() {
        // Remote device A only has 2025 Codex data -> MUST NOT appear as synced in 2026 AGY!
        var devUnrelated = UsageArchiveData()
        UsageArchiveLogic.mergeDaily([
            DailyUsage(
                dateString: "2025-11-10", day: 10, cost: 8.0, totalTokens: 80_000,
                models: [ModelUsage(id: "gpt_astra", name: "GPT Astra", cost: 8.0, messages: 4, inputTokens: 80_000, outputTokens: 0)]
            )
        ], into: &devUnrelated, for: .codex)
        UsageArchiveLogic.mergeYearSeconds(["2025-11-10": 3600], into: &devUnrelated, for: .codex)

        // Remote device B has 2026-12 AGY data with legacy v4 nil workspaces (unattributed cost!)
        var devLegacy = UsageArchiveData()
        UsageArchiveLogic.mergeDaily([
            DailyUsage(
                dateString: "2026-12-05", day: 5, cost: 5.0, totalTokens: 50_000,
                models: [ModelUsage(id: "carbon", name: "Carbon", cost: 5.0, messages: 2, inputTokens: 50_000, outputTokens: 0)],
                workspaces: [] // nil in archive -> unattributed cost
            )
        ], into: &devLegacy, for: .antigravity)

        // Remote device C has 2026-12 AGY data with 5 workspaces (hits top-5 truncation!) + time
        var devTop5 = UsageArchiveData()
        UsageArchiveLogic.mergeDaily([
            DailyUsage(
                dateString: "2026-12-06", day: 6, cost: 10.0, totalTokens: 100_000,
                models: [ModelUsage(id: "carbon", name: "Carbon", cost: 10.0, messages: 5, inputTokens: 100_000, outputTokens: 0)],
                workspaces: [
                    WorkspaceUsage(name: "W1", cost: 2.0, tokens: 20_000, sessions: 1),
                    WorkspaceUsage(name: "W2", cost: 2.0, tokens: 20_000, sessions: 1),
                    WorkspaceUsage(name: "W3", cost: 2.0, tokens: 20_000, sessions: 1),
                    WorkspaceUsage(name: "W4", cost: 2.0, tokens: 20_000, sessions: 1),
                    WorkspaceUsage(name: "W5", cost: 2.0, tokens: 20_000, sessions: 1),
                ]
            )
        ], into: &devTop5, for: .antigravity)
        UsageArchiveLogic.mergeTime(TimeData(gapMinutes: 10, days: [
            "2026-12-06": DayTimeUsage(intervals: [ActiveInterval(startSec: 36_000, endSec: 39_600)], totalSeconds: 3600)
        ]), into: &devTop5, for: .antigravity)

        let remotes = [
            "dev-unrelated": devUnrelated,
            "dev-legacy": devLegacy,
            "dev-top5": devTop5,
        ]

        // 1. 2026-12 Codex -> ZERO contributing devices (dev-unrelated is 2025, others are AGY!)
        #expect(MultiDeviceArchiveLogic.contributingRemoteDeviceIdsForMonth(remoteDevices: remotes, yearMonth: "2026-12", sources: [.codex]).isEmpty)
        #expect(MultiDeviceArchiveLogic.contributingRemoteDeviceIdsForYearTime(remoteDevices: remotes, year: 2026, sources: [.codex]).isEmpty)

        // 2. 2026-12 AGY -> exactly {dev-legacy, dev-top5} (and excluding dev-legacy yields {dev-top5})
        #expect(MultiDeviceArchiveLogic.contributingRemoteDeviceIdsForMonth(remoteDevices: remotes, yearMonth: "2026-12", sources: [.antigravity]) == ["dev-legacy", "dev-top5"])
        #expect(MultiDeviceArchiveLogic.contributingRemoteDeviceIdsForMonth(remoteDevices: remotes, yearMonth: "2026-12", sources: [.antigravity], excludingDeviceIds: ["dev-legacy"]) == ["dev-top5"])

        // 3. 2026 Year Time AGY -> only dev-top5 actually has 2026 AGY time!
        #expect(MultiDeviceArchiveLogic.contributingRemoteDeviceIdsForYearTime(remoteDevices: remotes, year: 2026, sources: [.antigravity]) == ["dev-top5"])

        // 4. Remote workspace coverage detects BOTH legacy unattributed cost AND top-5 truncation
        let cov = MultiDeviceArchiveLogic.remoteWorkspaceCoverage(
            remoteDevices: remotes,
            source: .antigravity,
            dayFilter: { $0.hasPrefix("2026-12-") }
        )
        #expect(cov.deviceIds == ["dev-legacy", "dev-top5"])
        #expect(cov.hasUnattributedCost == true)
        #expect(cov.hasTruncatedWorkspaces == true)
    }

    @Test("Stage 3 R2 M6: remoteWorkspaceCoverage detects partially attributed positive daily cost (dayCost > wsSum > 0)")
    func remoteWorkspaceCoverageDetectsPartialPositiveUnattributedCost() {
        // Day has $10.00 total cost, only 1 workspace ($4.00) -> $6.00 unattributed!
        var devPartialWS = UsageArchiveData()
        UsageArchiveLogic.mergeDaily([
            DailyUsage(
                dateString: "2026-12-07", day: 7, cost: 10.0, totalTokens: 100_000,
                models: [ModelUsage(id: "carbon", name: "Carbon", cost: 10.0, messages: 5, inputTokens: 100_000, outputTokens: 0)],
                workspaces: [WorkspaceUsage(name: "Alpha", cost: 4.0, tokens: 40_000, sessions: 2)]
            )
        ], into: &devPartialWS, for: .antigravity)

        let covPartial = MultiDeviceArchiveLogic.remoteWorkspaceCoverage(
            remoteDevices: ["dev-partial": devPartialWS],
            source: .antigravity,
            dayFilter: { $0.hasPrefix("2026-12-") }
        )
        #expect(covPartial.deviceIds == ["dev-partial"])
        #expect(covPartial.hasUnattributedCost == true)
        #expect(covPartial.hasTruncatedWorkspaces == false)

        // Day within quantization tolerance ($9.999 vs $10.00, diff = 0.001 <= 0.002) is NOT flagged unattributed!
        var devQuantized = UsageArchiveData()
        UsageArchiveLogic.mergeDaily([
            DailyUsage(
                dateString: "2026-12-08", day: 8, cost: 10.0, totalTokens: 100_000,
                models: [ModelUsage(id: "carbon", name: "Carbon", cost: 10.0, messages: 5, inputTokens: 100_000, outputTokens: 0)],
                workspaces: [
                    WorkspaceUsage(name: "Alpha", cost: 4.0, tokens: 40_000, sessions: 2),
                    WorkspaceUsage(name: "Beta", cost: 5.999, tokens: 60_000, sessions: 3),
                ]
            )
        ], into: &devQuantized, for: .antigravity)

        let covExact = MultiDeviceArchiveLogic.remoteWorkspaceCoverage(
            remoteDevices: ["dev-exact": devQuantized],
            source: .antigravity,
            dayFilter: { $0.hasPrefix("2026-12-") }
        )
        #expect(covExact.deviceIds == ["dev-exact"])
        #expect(covExact.hasUnattributedCost == false)
        #expect(covExact.hasTruncatedWorkspaces == false)
    }

    @Test("Stage 3 R3 P0-02: Same-device cloud merge preserves v7 timeZoneId/re-buckets across TZ switch & simultaneous remote devices union on UTC timeline")
    func stage3R3CloudSyncSameDeviceTimezoneSwitchAndSimultaneousRemoteDevices() {
        let utcId = "UTC|0|0"
        let shanghaiId = "Asia/Shanghai|28800|0"

        // 1. Same-device second push after UTC -> Shanghai switch (same-day 10:00–10:30 UTC == 18:00–18:30 Shanghai):
        var existingCloud = UsageArchiveData()
        UsageArchiveLogic.mergeTime(
            TimeData(gapMinutes: 10, days: [
                "2026-12-10": DayTimeUsage(intervals: [ActiveInterval(startSec: 10 * 3600, endSec: 10 * 3600 + 1800, model: "carbon")], totalSeconds: 1800),
            ]),
            into: &existingCloud,
            for: .antigravity,
            timeZoneId: utcId
        )
        var localShanghai = UsageArchiveData()
        UsageArchiveLogic.mergeTime(
            TimeData(gapMinutes: 10, days: [
                "2026-12-10": DayTimeUsage(intervals: [ActiveInterval(startSec: 18 * 3600, endSec: 18 * 3600 + 1800, model: "carbon")], totalSeconds: 1800),
            ]),
            into: &localShanghai,
            for: .antigravity,
            timeZoneId: shanghaiId
        )
        let mergedSameDev = SyncExportPolicy(enabledSources: [.antigravity]).mergeSameDeviceMonth(existing: existingCloud, incoming: localShanghai, month: "2026-12")
        let mergedDay = mergedSameDev.sources[.antigravity]?["2026-12-10"]
        #expect(mergedDay?.timeSeconds == 1800) // NEVER 3600s!
        #expect(mergedDay?.timeZoneId == shanghaiId)
        #expect(mergedDay?.timeIntervals == [ActiveInterval(startSec: 18 * 3600, endSec: 18 * 3600 + 1800, model: "carbon")])

        // 2. Simultaneous remote devices: Device A in UTC (10:00–10:30) + Device B in Shanghai (18:00–18:30) -> 1800s union (NOT 3600s)!
        let remoteAEntries: [String: ArchivedDayTimeEntry] = [
            "2026-12-10": ArchivedDayTimeEntry(
                usage: DayTimeUsage(intervals: [ActiveInterval(startSec: 10 * 3600, endSec: 10 * 3600 + 1800, model: "carbon")], totalSeconds: 1800),
                timeZoneId: utcId,
                isEstimated: false
            ),
            "2026-12-12": ArchivedDayTimeEntry(
                usage: DayTimeUsage(intervals: [ActiveInterval(startSec: 10 * 3600, endSec: 10 * 3600 + 1800, model: "carbon")], totalSeconds: 1800),
                timeZoneId: shanghaiId,
                isEstimated: true // Explicit v7 estimation flag MUST survive re-bucketing!
            ),
        ]
        let remoteBEntries: [String: ArchivedDayTimeEntry] = [
            "2026-12-10": ArchivedDayTimeEntry(
                usage: DayTimeUsage(intervals: [ActiveInterval(startSec: 18 * 3600, endSec: 18 * 3600 + 1800, model: "carbon")], totalSeconds: 1800),
                timeZoneId: shanghaiId,
                isEstimated: false
            ),
        ]
        let rebA = ExternalParsersLogic.rebucketTimeEntries(remoteAEntries, intoTimeZoneId: shanghaiId, dayFilter: { $0.hasPrefix("2026-12-") })
        let rebB = ExternalParsersLogic.rebucketTimeEntries(remoteBEntries, intoTimeZoneId: shanghaiId, dayFilter: { $0.hasPrefix("2026-12-") })
        let combined = ExternalParsersLogic.combineAttributedTimeDays([rebA.days, rebB.days])
        #expect(combined.days["2026-12-10"]?.totalSeconds == 1800)
        #expect(combined.overlappedDayKeys.contains("2026-12-10"))
        #expect(rebA.estimatedDayKeys.contains("2026-12-12"))
    }

    @Test("Stage 3 R4 M3: Cloud Sync same-device month merge retains cross-month UTC spillover intact & protects v6 unknown-TZ in both directions")
    func stage3R4CloudSyncCrossMonthSpilloverAndUnknownTZProtection() {
        let utcId = "UTC|0|0"
        let shanghaiId = "Asia/Shanghai|28800|0"
        let policy = SyncExportPolicy(enabledSources: [.antigravity])

        // 1. Existing cloud 2026-12 shard has 2026-12-31 20:00–20:30 UTC (1800s -> 2027-01-01 04:00–04:30 Shanghai).
        // Local device switches to Shanghai and pushes ONLY 2026-12-15 (600s) for 2026-12!
        var cloudDec = UsageArchiveData()
        UsageArchiveLogic.mergeTime(
            TimeData(gapMinutes: 10, days: [
                "2026-12-31": DayTimeUsage(intervals: [ActiveInterval(startSec: 20 * 3600, endSec: 20 * 3600 + 1800, model: "carbon")], totalSeconds: 1800),
            ]),
            into: &cloudDec,
            for: .antigravity,
            timeZoneId: utcId
        )
        var localDecPush = UsageArchiveData()
        UsageArchiveLogic.mergeTime(
            TimeData(gapMinutes: 10, days: [
                "2026-12-15": DayTimeUsage(intervals: [ActiveInterval(startSec: 10 * 3600, endSec: 10 * 3600 + 600, model: "carbon")], totalSeconds: 600),
            ]),
            into: &localDecPush,
            for: .antigravity,
            timeZoneId: shanghaiId
        )
        let merged1 = policy.mergeSameDeviceMonth(existing: cloudDec, incoming: localDecPush, month: "2026-12")
        // 2026-12-31 UTC MUST be retained intact in the 2026-12 shard (NEVER dropped because 2027-01-01 is outside 2026-12)!
        #expect(merged1.sources[.antigravity]?["2026-12-31"]?.timeSeconds == 1800)
        #expect(merged1.sources[.antigravity]?["2026-12-31"]?.timeZoneId == utcId)
        #expect(merged1.sources[.antigravity]?["2026-12-15"]?.timeSeconds == 600)
        #expect(merged1.sources[.antigravity]?["2026-12-15"]?.timeZoneId == shanghaiId)

        // Pulling merged1 into Shanghai 2027 re-buckets 2026-12-31 UTC -> 2027-01-01 04:00–04:30 Shanghai (1800s)!
        let pulledEntries: [String: ArchivedDayTimeEntry] = (merged1.sources[.antigravity] ?? [:]).compactMapValues { d in
            guard d.timeSeconds > 0 else { return nil }
            return ArchivedDayTimeEntry(
                usage: DayTimeUsage(intervals: d.timeIntervals ?? [], totalSeconds: d.timeSeconds),
                timeZoneId: d.timeZoneId,
                isEstimated: d.timeIsEstimated == true
            )
        }
        let pulled2027 = ExternalParsersLogic.rebucketTimeEntries(pulledEntries, intoTimeZoneId: shanghaiId, dayFilter: { $0.hasPrefix("2027-") })
        #expect(pulled2027.days["2027-01-01"]?.totalSeconds == 1800)

        // Second idempotent push preserves exact 1800s with zero loss or doubling!
        let merged2 = policy.mergeSameDeviceMonth(existing: merged1, incoming: localDecPush, month: "2026-12")
        #expect(merged2.sources[.antigravity]?["2026-12-31"]?.timeSeconds == 1800)
        #expect(merged2.sources[.antigravity]?["2026-12-31"]?.timeZoneId == utcId)
        #expect(merged2.sources[.antigravity]?["2026-12-15"]?.timeSeconds == 600)

        // 2. Conservative unknown-TZ (v6) cloud merge in BOTH directions (never shrinks and never sums two different wall-clock frames!):
        var v6Cloud = UsageArchiveData()
        v6Cloud.sources[.antigravity] = [
            "2026-12-10": ArchivedDay(models: [:], timeSeconds: 3600, timeIntervals: [ActiveInterval(startSec: 32400, endSec: 36000, model: "carbon")], timeZoneId: nil),
        ]
        var incomingKnown600 = UsageArchiveData()
        incomingKnown600.sources[.antigravity] = [
            "2026-12-10": ArchivedDay(models: [:], timeSeconds: 600, timeIntervals: [ActiveInterval(startSec: 40000, endSec: 40600, model: "carbon")], timeZoneId: shanghaiId),
        ]
        let mergedV6Existing = policy.mergeSameDeviceMonth(existing: v6Cloud, incoming: incomingKnown600, month: "2026-12")
        #expect(mergedV6Existing.sources[.antigravity]?["2026-12-10"]?.timeSeconds == 3600)
        #expect(mergedV6Existing.sources[.antigravity]?["2026-12-10"]?.timeZoneId == nil)
        #expect(mergedV6Existing.sources[.antigravity]?["2026-12-10"]?.timeIsEstimated == true)

        let mergedV6Incoming = policy.mergeSameDeviceMonth(existing: incomingKnown600, incoming: v6Cloud, month: "2026-12")
        #expect(mergedV6Incoming.sources[.antigravity]?["2026-12-10"]?.timeSeconds == 3600)
        #expect(mergedV6Incoming.sources[.antigravity]?["2026-12-10"]?.timeZoneId == nil)
        #expect(mergedV6Incoming.sources[.antigravity]?["2026-12-10"]?.timeIsEstimated == true)
    }

    @Test("Stage 3 R5 P0-03 & P1-01: Same-day cross-month collision, multi-month relocation, double-import fix & unknown-vs-unknown conservative merge")
    func stage3R5CloudSyncCrossMonthSameDayCollisionAndUnknownVsUnknown() {
        let utcId = "UTC|0|0"
        let shanghaiId = "Asia/Shanghai|28800|0"
        let policy = SyncExportPolicy(enabledSources: [.antigravity])

        var cloudDec = UsageArchiveData()
        UsageArchiveLogic.mergeTime(
            TimeData(gapMinutes: 10, days: [
                "2026-12-31": DayTimeUsage(intervals: [ActiveInterval(startSec: 20 * 3600, endSec: 20 * 3600 + 1800, model: "carbon")], totalSeconds: 1800),
            ]),
            into: &cloudDec, for: .antigravity, timeZoneId: utcId
        )

        // Row 2: Shanghai Dec 31 10:00–10:30 (1800s) onto Cloud Dec 31 20:00–20:30 UTC (1800s -> Jan 1 04:00 Shanghai)
        var localDec31_1800 = UsageArchiveData()
        UsageArchiveLogic.mergeTime(
            TimeData(gapMinutes: 10, days: [
                "2026-12-31": DayTimeUsage(intervals: [ActiveInterval(startSec: 10 * 3600, endSec: 10 * 3600 + 1800, model: "carbon")], totalSeconds: 1800),
            ]),
            into: &localDec31_1800, for: .antigravity, timeZoneId: shanghaiId
        )
        let mergedRow2 = policy.mergeSameDeviceMonth(existing: cloudDec, incoming: localDec31_1800, month: "2026-12")
        let projRow2 = ExternalParsersLogic.rebucketTimeEntries(UsageArchiveLogic.archivedDayTimeEntries(mergedRow2, source: .antigravity), intoTimeZoneId: shanghaiId)
        #expect(projRow2.days["2026-12-31"]?.totalSeconds == 1800)
        #expect(projRow2.days["2027-01-01"]?.totalSeconds == 1800)
        #expect(policy.mergeSameDeviceMonth(existing: mergedRow2, incoming: localDec31_1800, month: "2026-12") == mergedRow2)

        // Row 3: Shanghai Dec 31 10:00–10:10 (600s) onto Cloud Dec 31 20:00–20:30 UTC (1800s)
        var localDec31_600 = UsageArchiveData()
        UsageArchiveLogic.mergeTime(
            TimeData(gapMinutes: 10, days: [
                "2026-12-31": DayTimeUsage(intervals: [ActiveInterval(startSec: 10 * 3600, endSec: 10 * 3600 + 600, model: "carbon")], totalSeconds: 600),
            ]),
            into: &localDec31_600, for: .antigravity, timeZoneId: shanghaiId
        )
        let mergedRow3 = policy.mergeSameDeviceMonth(existing: cloudDec, incoming: localDec31_600, month: "2026-12")
        let projRow3 = ExternalParsersLogic.rebucketTimeEntries(UsageArchiveLogic.archivedDayTimeEntries(mergedRow3, source: .antigravity), intoTimeZoneId: shanghaiId)
        #expect(projRow3.days["2026-12-31"]?.totalSeconds == 600)
        #expect(projRow3.days["2027-01-01"]?.totalSeconds == 1800)
        #expect(policy.mergeSameDeviceMonth(existing: mergedRow3, incoming: localDec31_600, month: "2026-12") == mergedRow3)

        // Row 4: Partial cross-midnight UTC (15:45–16:15 UTC = 900s on Dec 31 + 900s on Jan 1 Shanghai) + Shanghai Dec 31 10:00–10:10 (600s)
        var cloudPartialCross = UsageArchiveData()
        UsageArchiveLogic.mergeTime(
            TimeData(gapMinutes: 10, days: [
                "2026-12-31": DayTimeUsage(intervals: [ActiveInterval(startSec: 15 * 3600 + 2700, endSec: 16 * 3600 + 900, model: "carbon")], totalSeconds: 1800),
            ]),
            into: &cloudPartialCross, for: .antigravity, timeZoneId: utcId
        )
        let mergedPartial = policy.mergeSameDeviceMonth(existing: cloudPartialCross, incoming: localDec31_600, month: "2026-12")
        let projPartial = ExternalParsersLogic.rebucketTimeEntries(UsageArchiveLogic.archivedDayTimeEntries(mergedPartial, source: .antigravity), intoTimeZoneId: shanghaiId)
        #expect(projPartial.days["2026-12-31"]?.totalSeconds == 1500)
        #expect(projPartial.days["2027-01-01"]?.totalSeconds == 900)

        // Multi-month `mergeSameDeviceMonths`: migrates 2026-12-31 20:00 UTC cleanly into 2027-01 shard!
        let multiMerged = policy.mergeSameDeviceMonths(
            existingByMonth: ["2026-12": cloudDec],
            incomingByMonth: ["2026-12": localDec31_600]
        )
        #expect(multiMerged["2026-12"]?.sources[.antigravity]?["2026-12-31"]?.timeSeconds == 600)
        #expect(multiMerged["2026-12"]?.sources[.antigravity]?["2026-12-31"]?.timeZoneId == shanghaiId)
        #expect(multiMerged["2026-12"]?.sources[.antigravity]?["2026-12-31"]?.extraTimeLayers == nil)
        #expect(multiMerged["2027-01"]?.sources[.antigravity]?["2027-01-01"]?.timeSeconds == 1800)
        #expect(multiMerged["2027-01"]?.sources[.antigravity]?["2027-01-01"]?.timeZoneId == shanghaiId)
        #expect(policy.mergeSameDeviceMonths(existingByMonth: multiMerged, incomingByMonth: ["2026-12": localDec31_600]) == multiMerged)

        // Double-import & R6 S1 idempotency fix: merging mixed-TZ input (2 days) 1x, 2x, 3x produces 2, 2, 2 days & byte-equal shards!
        var twoTZIncoming = UsageArchiveData()
        twoTZIncoming.sources[.antigravity] = [
            "2026-12-10": ArchivedDay(models: [:], timeSeconds: 1800, timeIntervals: [ActiveInterval(startSec: 20 * 3600, endSec: 20 * 3600 + 1800, model: "carbon")], timeZoneId: utcId),
            "2026-12-31": ArchivedDay(models: [:], timeSeconds: 1800, timeIntervals: [ActiveInterval(startSec: 9 * 3600, endSec: 9 * 3600 + 1800, model: "carbon")], timeZoneId: shanghaiId),
        ]
        let mergedIntoEmpty1 = policy.mergeSameDeviceMonth(existing: UsageArchiveData(), incoming: twoTZIncoming, month: "2026-12")
        let mergedIntoEmpty2 = policy.mergeSameDeviceMonth(existing: mergedIntoEmpty1, incoming: twoTZIncoming, month: "2026-12")
        let mergedIntoEmpty3 = policy.mergeSameDeviceMonth(existing: mergedIntoEmpty2, incoming: twoTZIncoming, month: "2026-12")
        #expect((mergedIntoEmpty1.sources[.antigravity]?.count ?? 0) == 2)
        #expect((mergedIntoEmpty2.sources[.antigravity]?.count ?? 0) == 2)
        #expect((mergedIntoEmpty3.sources[.antigravity]?.count ?? 0) == 2)
        #expect(mergedIntoEmpty1 == mergedIntoEmpty2)
        #expect(mergedIntoEmpty2 == mergedIntoEmpty3)

        // P1-01: Unknown-TZ vs Unknown-TZ differing wall-clock intervals (10:00–10:30 vs 18:00–18:30, both 1800s) -> conservative 1800s est, idempotent!
        var unknownA = UsageArchiveData()
        unknownA.sources[.antigravity] = [
            "2026-12-10": ArchivedDay(models: [:], timeSeconds: 1800, timeIntervals: [ActiveInterval(startSec: 10 * 3600, endSec: 10 * 3600 + 1800, model: "carbon")], timeZoneId: nil),
        ]
        var unknownB = UsageArchiveData()
        unknownB.sources[.antigravity] = [
            "2026-12-10": ArchivedDay(models: [:], timeSeconds: 1800, timeIntervals: [ActiveInterval(startSec: 18 * 3600, endSec: 18 * 3600 + 1800, model: "carbon")], timeZoneId: nil),
        ]
        let mergedUnknown1 = policy.mergeSameDeviceMonth(existing: unknownA, incoming: unknownB, month: "2026-12")
        #expect(mergedUnknown1.sources[.antigravity]?["2026-12-10"]?.timeSeconds == 1800)
        #expect(mergedUnknown1.sources[.antigravity]?["2026-12-10"]?.timeIntervals == [ActiveInterval(startSec: 10 * 3600, endSec: 10 * 3600 + 1800, model: "carbon")])
        #expect(mergedUnknown1.sources[.antigravity]?["2026-12-10"]?.timeZoneId == nil)
        #expect(mergedUnknown1.sources[.antigravity]?["2026-12-10"]?.timeIsEstimated == true)
        let mergedUnknown2 = policy.mergeSameDeviceMonth(existing: mergedUnknown1, incoming: unknownB, month: "2026-12")
        #expect(mergedUnknown2 == mergedUnknown1)
    }

    @Test("Stage 3 R6 M4, M5 & S1: Non-cascading multi-month sync, two-phase crash-safe write plan & mixed-TZ idempotency")
    func stage3R6NonCascadingMultiMonthTwoPhasePlanAndMixedTZIdempotency() {
        let policy = SyncExportPolicy(enabledSources: [.antigravity])
        let utcId = "UTC|0|0"
        let shanghaiId = "Asia/Shanghai|28800|0"

        // --- M4 (Forward): Pushing ONLY 2026-12 Shanghai when 2027-01 has 2027-01-31 20:00 UTC MUST NOT cascade into unread 2027-02! ---
        let cloudJanForward = UsageArchiveData(sources: [.antigravity: [
            "2027-01-31": ArchivedDay(
                models: ["carbon": ArchivedModel(inputTokens: 100, outputTokens: 20, cacheRead: 0, cacheWrite: 0, messages: 1, cost: 1.5)],
                timeSeconds: 1800,
                timeIntervals: [ActiveInterval(startSec: 20 * 3600, endSec: 20 * 3600 + 1800, model: "carbon")],
                timeZoneId: utcId
            ),
        ]])
        let localDec = UsageArchiveData(sources: [.antigravity: [
            "2026-12-15": ArchivedDay(
                models: [:],
                timeSeconds: 600,
                timeIntervals: [ActiveInterval(startSec: 10 * 3600, endSec: 10 * 3600 + 600, model: "carbon")],
                timeZoneId: shanghaiId
            ),
        ]])
        let fwdMerged = policy.mergeSameDeviceMonths(
            existingByMonth: ["2027-01": cloudJanForward],
            incomingByMonth: ["2026-12": localDec],
            allowedTargetMonths: ["2026-11", "2026-12", "2027-01"]
        )
        #expect(fwdMerged["2027-02"] == nil)
        #expect(fwdMerged["2027-01"] == cloudJanForward)
        #expect(fwdMerged["2026-12"]?.sources[.antigravity]?["2026-12-15"]?.timeSeconds == 600)

        // --- M4 (Backward): Pushing ONLY 2027-02 UTC when 2027-01 has 2027-01-01 02:00 Shanghai MUST NOT cascade into unread 2026-12! ---
        let cloudJanBackward = UsageArchiveData(sources: [.antigravity: [
            "2027-01-01": ArchivedDay(
                models: ["carbon": ArchivedModel(inputTokens: 80, outputTokens: 10, cacheRead: 0, cacheWrite: 0, messages: 1, cost: 2.0)],
                timeSeconds: 1800,
                timeIntervals: [ActiveInterval(startSec: 2 * 3600, endSec: 2 * 3600 + 1800, model: "carbon")],
                timeZoneId: shanghaiId
            ),
        ]])
        let localFeb = UsageArchiveData(sources: [.antigravity: [
            "2027-02-10": ArchivedDay(
                models: [:],
                timeSeconds: 600,
                timeIntervals: [ActiveInterval(startSec: 10 * 3600, endSec: 10 * 3600 + 600, model: "carbon")],
                timeZoneId: utcId
            ),
        ]])
        let bwdMerged = policy.mergeSameDeviceMonths(
            existingByMonth: ["2027-01": cloudJanBackward],
            incomingByMonth: ["2027-02": localFeb],
            allowedTargetMonths: ["2027-01", "2027-02", "2027-03"]
        )
        #expect(bwdMerged["2026-12"] == nil)
        #expect(bwdMerged["2027-01"] == cloudJanBackward)
        #expect(bwdMerged["2027-02"]?.sources[.antigravity]?["2027-02-10"]?.timeSeconds == 600)

        // --- M5 (1): Unidirectional two-phase write plan writes receiver 2027-01 in Phase 1, trimmed source 2026-12 ONLY in Phase 2! ---
        let cloudDecUTC = UsageArchiveData(sources: [.antigravity: [
            "2026-12-31": ArchivedDay(
                models: [:], timeSeconds: 1800,
                timeIntervals: [ActiveInterval(startSec: 20 * 3600, endSec: 20 * 3600 + 1800, model: "carbon")],
                timeZoneId: utcId
            ),
        ]])
        let localDec10SH = UsageArchiveData(sources: [.antigravity: [
            "2026-12-10": ArchivedDay(
                models: [:], timeSeconds: 600,
                timeIntervals: [ActiveInterval(startSec: 10 * 3600, endSec: 10 * 3600 + 600, model: "carbon")],
                timeZoneId: shanghaiId
            ),
        ]])
        let uniMerged = policy.mergeSameDeviceMonths(
            existingByMonth: ["2026-12": cloudDecUTC],
            incomingByMonth: ["2026-12": localDec10SH],
            allowedTargetMonths: ["2026-11", "2026-12", "2027-01"]
        )
        let uniPlan = policy.planTwoPhaseWrites(
            existingByMonth: ["2026-12": cloudDecUTC],
            existingSchemaByMonth: ["2026-12": UsageArchiveData.currentSchema],
            mergedByMonth: uniMerged
        )
        #expect(Set(uniPlan.phase1Shards.keys) == ["2027-01"])
        #expect(Set(uniPlan.phase2Shards.keys) == ["2026-12"])
        #expect(uniPlan.phase1Shards["2027-01"]?.sources[.antigravity]?["2027-01-01"]?.timeSeconds == 1800)
        #expect(uniPlan.phase2Shards["2026-12"]?.sources[.antigravity]?["2026-12-31"] == nil)

        // --- M5 (2): Bidirectional two-phase write plan (2026-12 <-> 2027-01 both trimmed) uses additive staging in Phase 1! ---
        let biExisting: [String: UsageArchiveData] = [
            "2026-12": cloudDecUTC, // 12-31 20:00 UTC -> moves to 2027-01-01 04:00 Shanghai
            "2027-01": cloudJanBackward, // 01-01 02:00 Shanghai -> moves to 2026-12-31 18:00 UTC
        ]
        let biIncoming: [String: UsageArchiveData] = [
            "2026-12": localDec10SH,
            "2027-01": UsageArchiveData(sources: [.antigravity: [
                "2027-01-15": ArchivedDay(models: [:], timeSeconds: 600, timeIntervals: [ActiveInterval(startSec: 12 * 3600, endSec: 12 * 3600 + 600, model: "carbon")], timeZoneId: utcId),
            ]]),
        ]
        // Construct a genuine bidirectional cross-month scenario where 2026-12 moves to 2027-01 and 2027-01 moves to 2026-12
        let biFinal: [String: UsageArchiveData] = [
            "2026-12": UsageArchiveData(sources: [.antigravity: [
                "2026-12-10": localDec10SH.sources[.antigravity]!["2026-12-10"]!,
                "2026-12-31": ArchivedDay(models: [:], timeSeconds: 1800, timeIntervals: [ActiveInterval(startSec: 18 * 3600, endSec: 18 * 3600 + 1800, model: "carbon")], timeZoneId: utcId),
            ]]),
            "2027-01": UsageArchiveData(sources: [.antigravity: [
                "2027-01-01": ArchivedDay(models: [:], timeSeconds: 1800, timeIntervals: [ActiveInterval(startSec: 4 * 3600, endSec: 4 * 3600 + 1800, model: "carbon")], timeZoneId: shanghaiId),
                "2027-01-15": biIncoming["2027-01"]!.sources[.antigravity]!["2027-01-15"]!,
            ]]),
        ]
        let biPlan = policy.planTwoPhaseWrites(
            existingByMonth: biExisting,
            existingSchemaByMonth: ["2026-12": UsageArchiveData.currentSchema, "2027-01": UsageArchiveData.currentSchema],
            mergedByMonth: biFinal
        )
        #expect(Set(biPlan.phase1Shards.keys) == ["2026-12", "2027-01"])
        #expect(Set(biPlan.phase2Shards.keys) == ["2026-12", "2027-01"])
        // After Phase 1 ONLY, BOTH old days AND both migrated days exist on disk with zero data loss and exact UTC union (no double-counting)!
        let phase1Combined = UsageArchiveData(sources: [.antigravity:
            (biPlan.phase1Shards["2026-12"]!.sources[.antigravity] ?? [:]).merging(
                biPlan.phase1Shards["2027-01"]!.sources[.antigravity] ?? [:]
            ) { a, _ in a }
        ])
        let projP1 = ExternalParsersLogic.rebucketTimeEntries(
            UsageArchiveLogic.archivedDayTimeEntries(phase1Combined, source: .antigravity),
            intoTimeZoneId: utcId
        )
        #expect(projP1.days["2026-12-31"]?.totalSeconds == 3600) // 18:00–18:30 UTC + 20:00–20:30 UTC (deduped, zero double-count!)
        #expect(projP1.days["2026-12-10"]?.totalSeconds == 600)
        #expect(projP1.days["2027-01-15"]?.totalSeconds == 600)
    }
}
