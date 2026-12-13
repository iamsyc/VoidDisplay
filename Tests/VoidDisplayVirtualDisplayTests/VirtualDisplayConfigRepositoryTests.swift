@testable import VoidDisplayVirtualDisplay
@testable import VoidDisplayFoundation
import Foundation
import Testing

@MainActor
struct VirtualDisplayConfigRepositoryTests {
    @Test func unsupportedFileRemainsIntactAndInvalidReferencesCannotReplaceAValidFile() throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".ai-tmp/display-state-tests/\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("displays.json")
        let store = VirtualDisplayStore(storeURL: file, mode: .testIsolatedWritable)
        let manager = VirtualDisplayConfigManager(configRepository: .init(store: store))
        #expect(try store.load() == .init())
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let unsupported = Data(#"{"schemaVersion":3,"configs":[{"old":true}]}"#.utf8)
        try unsupported.write(to: file)
        let config = makeConfig(serial: 101, displayName: "Remote")
        #expect(throws: VirtualDisplayConfigStoreError.self) { try manager.appendConfig(config) }
        #expect(manager.configStorePresentation.hasLoadFailure)
        #expect(try Data(contentsOf: file) == unsupported)

        try manager.resetAll()
        try manager.appendConfig(config)
        try manager.setPreferredPrimary(.physical("hardware-A"))
        let bytes = try Data(contentsOf: file)
        #expect(throws: VirtualDisplayConfigStoreError.self) { try manager.setPreferredPrimary(.independent(UUID())) }
        #expect(throws: VirtualDisplayConfigStoreError.self) { try manager.setPreferredPrimary(.physical("  ")) }
        #expect(manager.preferredPrimary == .physical("hardware-A"))
        #expect(try Data(contentsOf: file) == bytes)
        var duplicate = config
        duplicate.serialNum += 1
        #expect(throws: VirtualDisplayConfigStoreError.self) { try manager.appendConfig(duplicate) }
        #expect(try store.load() == .init(configs: [config], preferredPrimary: .physical("hardware-A")))
    }

    @Test
    func loadSuccessSetsReadyState() {
        let store = FakeVirtualDisplayStore()
        let config = makeConfig(serial: 1, displayName: "Persisted A")
        store.nextLoadConfigs = [config]
        let sut = VirtualDisplayConfigRepository(store: store)

        let loadResult = sut.load()

        switch loadResult {
        case .success(let settings):
            let configs = settings.configs
            #expect(configs.count == 1)
            #expect(configs.first?.displayName == "Persisted A")
        case .failure(let error):
            Issue.record("Expected load success, got \(error)")
        }
        switch sut.state {
        case .ready(let diagnostics):
            #expect(diagnostics.primaryStoreURL.path == store.diagnosticsValue.primaryStoreURL.path)
        case .loadFailed:
            Issue.record("Expected ready state after successful load")
        }
    }

    @Test
    func loadFailureSetsLoadFailedStateWithDiagnostics() {
        let store = FakeVirtualDisplayStore()
        store.loadError = VirtualDisplayConfigStoreError.unsupportedSchemaVersion(expected: 4, actual: 2)
        var failures: [(String, Error)] = []
        let sut = VirtualDisplayConfigRepository(store: store) { operation, error in
            failures.append((operation, error))
        }

        let loadResult = sut.load()

        switch loadResult {
        case .success:
            Issue.record("Expected load failure")
        case .failure(let error):
            if case .unsupportedSchemaVersion(let expected, let actual) = error {
                #expect(expected == 4)
                #expect(actual == 2)
            } else {
                Issue.record("Expected unsupportedSchemaVersion")
            }
        }
        #expect(failures.count == 1)
        #expect(failures.first?.0 == "Load virtual display configs")
        switch sut.state {
        case .ready:
            Issue.record("Expected loadFailed state")
        case .loadFailed(let error, let diagnostics):
            if case .unsupportedSchemaVersion = error {
            } else {
                Issue.record("Expected unsupportedSchemaVersion in state")
            }
            #expect(diagnostics.primaryStoreURL.path == store.diagnosticsValue.primaryStoreURL.path)
        }
        #expect(sut.loadFailureMessage != nil)
        #expect(sut.diagnosticsSummary.contains("primary="))
    }

    @Test
    func saveIsBlockedWhenStateIsLoadFailed() {
        let store = FakeVirtualDisplayStore()
        store.loadError = VirtualDisplayConfigStoreError.unsupportedSchemaVersion(expected: 4, actual: 2)
        let sut = VirtualDisplayConfigRepository(store: store, reportFailure: nil)
        _ = sut.load()

        #expect(throws: Error.self) {
            try sut.save(.init(configs: [makeConfig(serial: 1, displayName: "Blocked")]))
        }
        #expect(store.saveCallCount == 0)
    }

    @Test
    func savePersistsEditedDisplayName() throws {
        let store = FakeVirtualDisplayStore()
        let config = makeConfig(serial: 3, displayName: "Before")
        store.nextLoadConfigs = [config]
        let sut = VirtualDisplayConfigRepository(store: store, reportFailure: nil)
        _ = sut.load()

        var renamed = config
        renamed.displayName = "After"

        try sut.save(.init(configs: [renamed]))
        #expect(store.saveCallCount == 1)
        #expect(store.savedConfigs.last?.first?.displayName == "After")
    }

    @Test
    func resetClearsLoadFailedState() throws {
        let store = FakeVirtualDisplayStore()
        store.loadError = VirtualDisplayConfigStoreError.unsupportedSchemaVersion(expected: 4, actual: 2)
        let sut = VirtualDisplayConfigRepository(store: store, reportFailure: nil)
        _ = sut.load()

        try sut.reset()
        #expect(store.resetCallCount == 1)
        switch sut.state {
        case .ready(let diagnostics):
            #expect(diagnostics.primaryStoreURL.path == store.diagnosticsValue.primaryStoreURL.path)
        case .loadFailed:
            Issue.record("Expected ready state after reset")
        }

        let config = makeConfig(serial: 4, displayName: "Fresh")
        try sut.save(.init(configs: [config]))
        #expect(store.saveCallCount == 1)
    }

    @Test
    func resetFailureDoesNotFallbackToSavingEmptyConfigs() {
        let store = FakeVirtualDisplayStore()
        store.resetError = NSError(domain: "test", code: 22)
        var failures: [(String, Int)] = []
        let sut = VirtualDisplayConfigRepository(store: store) { operation, error in
            failures.append((operation, (error as NSError).code))
        }

        #expect(throws: Error.self) {
            try sut.reset()
        }
        #expect(store.resetCallCount == 1)
        #expect(store.saveCallCount == 0)
        #expect(failures.map(\.0) == ["Reset virtual display configs"])
        #expect(failures.map(\.1) == [22])
    }

    @Test func interruptedEditPreservesPeerChangesAndReservesTheRecoverySerial() throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".ai-tmp/display-state-tests/\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = VirtualDisplayStore(storeURL: root.appendingPathComponent("displays.json"), mode: .testIsolatedWritable)
        let manager = VirtualDisplayConfigManager(configRepository: .init(store: store))
        let original = makeConfig(serial: 1, displayName: "Original")
        var peer = makeConfig(serial: 2, displayName: "Peer")
        try manager.appendConfig(original)
        try manager.appendConfig(peer)
        try manager.setPreferredPrimary(.independent(original.id))
        var edited = original
        edited.serialNum = 3
        edited.restoreOnLogin = false
        let id = UUID()
        try manager.updateConfig(edited, expectedConfigFingerprint: original.editRebuildFingerprint, write: .stage(id))
        #expect(manager.nextAvailableSerialNumber() == 4)
        #expect(throws: VirtualDisplayConfigStoreError.self) {
            try manager.appendConfig(makeConfig(serial: 1, displayName: "Conflicting serial"))
        }
        #expect(throws: VirtualDisplayEditRebuildPersistenceError.editRequestStale) {
            try manager.confirmEdit(transactionID: UUID())
        }
        #expect(throws: VirtualDisplayEditRebuildPersistenceError.editRequestStale) {
            try manager.setRestoreOnLogin(original.id, enabled: true)
        }
        try manager.reorderConfigs(orderedIDs: [peer.id, original.id])
        try manager.setRestoreOnLogin(peer.id, enabled: false)
        peer.restoreOnLogin = false
        #expect(try store.load().pendingEdit?.transactionID == id)
        let restarted = VirtualDisplayConfigManager(configRepository: .init(store: store))
        #expect(restarted.loadPersistedConfigs().configs == [peer, original])
        #expect(try store.load() == .init(configs: [peer, original], preferredPrimary: .independent(original.id)))
    }

    @Test func recoveryWriteFailureDoesNotPublishOrOverwriteThePendingRecord() throws {
        let store = FakeVirtualDisplayStore()
        let manager = VirtualDisplayConfigManager(configRepository: .init(store: store))
        let original = makeConfig(serial: 1, displayName: "Original")
        try manager.appendConfig(original)
        var next = original
        next.modes[0].refreshRate = 30
        let id = UUID()
        try manager.updateConfig(next, expectedConfigFingerprint: original.editRebuildFingerprint, write: .stage(id))
        let pending = store.savedSettings
        store.saveError = CocoaError(.fileWriteNoPermission)
        #expect(throws: CocoaError.self) { try manager.confirmEdit(transactionID: id) }
        let restarted = VirtualDisplayConfigManager(configRepository: .init(store: store))
        #expect(restarted.loadPersistedConfigs().status == .failed)
        #expect(restarted.allConfigs().isEmpty)
        #expect(restarted.configStorePresentation.hasLoadFailure)
        #expect(store.savedSettings == pending)
        store.saveError = nil
        #expect(throws: VirtualDisplayConfigStoreError.self) { try restarted.appendConfig(next) }
        #expect(restarted.loadPersistedConfigs().configs == [original])
        #expect(store.savedSettings.last == .init(configs: [original]))
    }

    @Test func explicitLaterSaveDisownsOldTrialEvenWhenTheCandidateHasTheSameFingerprint() throws {
        let store = FakeVirtualDisplayStore()
        let manager = VirtualDisplayConfigManager(configRepository: .init(store: store))
        let original = makeConfig(serial: 1, displayName: "Original")
        try manager.appendConfig(original)
        var edited = original
        edited.displayName = "New"
        let id = UUID()
        try manager.updateConfig(edited, expectedConfigFingerprint: original.editRebuildFingerprint, write: .stage(id))
        try manager.updateConfig(edited, expectedConfigFingerprint: edited.editRebuildFingerprint)
        #expect(throws: VirtualDisplayEditRebuildPersistenceError.editRequestStale) {
            try manager.updateConfig(original, expectedConfigFingerprint: edited.editRebuildFingerprint, write: .rollback(id))
        }
        #expect(throws: VirtualDisplayEditRebuildPersistenceError.editRequestStale) {
            try manager.confirmEdit(transactionID: id)
        }
        #expect(manager.loadPersistedConfigs().configs == [edited])
        #expect(store.savedSettings.last?.pendingEdit == nil)
    }

    private func makeConfig(serial: UInt32, displayName: String) -> VirtualDisplayConfig {
        VirtualDisplayConfig(
            displayName: displayName,
            serialNum: serial,
            physicalWidth: 300,
            physicalHeight: 200,
            modes: [.init(width: 1920, height: 1080, refreshRate: 60, enableHiDPI: false)],
            restoreOnLogin: true
        )
    }
}
