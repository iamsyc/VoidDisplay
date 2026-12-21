import Foundation

@MainActor
package protocol DisplayRuntimeCatalogProviding {
    func makeCatalogSnapshot() -> DisplayRuntimeCatalogSnapshot
}

@MainActor
package protocol DisplayRuntimeCaptureProviding {
    func makeCaptureSnapshot() -> DisplayRuntimeCaptureSnapshot
}

@MainActor
package protocol DisplayRuntimeSharingProviding {
    func makeSharingSnapshot() -> DisplayRuntimeSharingSnapshot
}

@MainActor
package protocol DisplayRuntimeVirtualDisplayProviding {
    func makeVirtualDisplaySnapshot() -> DisplayRuntimeVirtualDisplaySnapshot
}

@MainActor
package protocol DisplayRuntimeVirtualDisplayCommanding {
    func applyDisplayChange(_ change: DisplayRuntimeChange, transactionID: UUID) async -> DisplayRuntimeChangeResult
    func finishDisplayChange(transactionID: UUID, keep: Bool) async -> DisplayRuntimeChangeResult
    func setPrimary(_ target: DisplayRuntimePrimaryTarget) -> DisplayRuntimePrimaryResult
    func restorePreferredPrimary(after configID: UUID?) -> DisplayRuntimePrimaryResult?
    func activeConfig(_ configID: UUID) -> DisplayRuntimeVirtualDisplayConfigEditDTO?
    func preflightUpdate(_ request: DisplayRuntimeVirtualDisplayEditRebuildRequest) -> DisplayRuntimeVirtualDisplayUpdatePlan
    func applyVirtualDisplayEdit(
        configID: UUID, plan: DisplayRuntimeVirtualDisplayUpdatePlan, expectedConfigFingerprint: String
    ) async throws
    func restoreVirtualDisplayRuntime(
        _ config: DisplayRuntimeVirtualDisplayConfigEditDTO, mode: DisplayRuntimeVirtualDisplayMode?
    ) async throws
    func rebuildVirtualDisplay(configID: UUID) async throws -> DisplayRuntimeVirtualDisplayRebuildCommandResult
    func saveConfigForRebuild(
        request: DisplayRuntimeVirtualDisplayEditRebuildRequest, plan: DisplayRuntimeVirtualDisplayUpdatePlan
    ) async throws -> DisplayRuntimeVirtualDisplayEditRebuildSaveCommandResult
    func confirmConfigEdit(transactionID: DisplayRuntimeTransactionID) throws
    func restoreConfigAfterFailedEdit(
        request: DisplayRuntimeVirtualDisplayEditRebuildRestoreCommandRequest
    ) async throws -> DisplayRuntimeVirtualDisplayPersistenceCommandResult
    func enableVirtualDisplay(
        request: DisplayRuntimeVirtualDisplayLifecycleCommandRequest
    ) async throws -> DisplayRuntimeVirtualDisplayLifecycleCommandResult
    func disableVirtualDisplay(
        request: DisplayRuntimeVirtualDisplayLifecycleCommandRequest
    ) async throws -> DisplayRuntimeVirtualDisplayLifecycleCommandResult
    func createVirtualDisplay(
        request: DisplayRuntimeVirtualDisplayCreateRequest
    ) async throws -> DisplayRuntimeVirtualDisplayCreateCommandResult
    func deleteVirtualDisplay(
        request: DisplayRuntimeVirtualDisplayDeleteCommandRequest
    ) async throws -> DisplayRuntimeVirtualDisplayDeleteCommandResult
}

@MainActor
package protocol DisplayRuntimeStartupRestoreCommanding {
    func loadPersistedVirtualDisplayConfigsForStartupRestore()
        async -> DisplayRuntimeStartupRestoreConfigLoadResult
    func restoreVirtualDisplayForStartup(
        request: DisplayRuntimeStartupRestoreCommandRequest
    ) async throws -> DisplayRuntimeStartupRestoreCommandResult
}

@MainActor
package protocol DisplayRuntimeCatalogCommanding {
    func requestPermission() -> Bool
    func refreshPermission() -> Bool
    func submitRefresh(intent: DisplayRuntimeCatalogRefreshIntent) async -> DisplayRuntimeCatalogRefreshOutcome
    func clearSnapshotForDeniedPermission(
        loadErrorMessage: String?
    ) async -> DisplayRuntimeCatalogRefreshOutcome
}

@MainActor
package protocol DisplayRuntimeSharingCommanding {
    func registerShareableDisplays(_ displays: [DisplayRuntimeShareableDisplayRegistration])
}

@MainActor
package protocol DisplayRuntimeCaptureIntentCommanding {
    func applyPreviewCaptureIntent(_ intent: DisplayRuntimeCaptureIntent) async -> DisplayRuntimeCaptureIntentApplyResult
    func applyLANWebViewCaptureIntent(_ intent: DisplayRuntimeCaptureIntent) async -> DisplayRuntimeCaptureIntentApplyResult
}

@MainActor
package protocol DisplayRuntimeObservabilityRecording {
    func record(_ event: DisplayRuntimeObservabilityEvent) async
    func refreshSnapshot(reason: DisplayRuntimeObservabilityRefreshReason) async
}
