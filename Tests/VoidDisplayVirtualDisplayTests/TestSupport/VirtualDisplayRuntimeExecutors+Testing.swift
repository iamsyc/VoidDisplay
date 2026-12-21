@testable import VoidDisplayVirtualDisplay
import Foundation

private struct UnimplementedVirtualDisplayRuntimeExecutor: Error {}

@MainActor
func testVirtualDisplayRuntimeExecutors(
    facade: any VirtualDisplayFacade,
    rebuild: VirtualDisplayRebuildExecutor? = nil,
    setRunning: VirtualDisplayRunningExecutor? = nil,
    editAndRebuild: VirtualDisplayEditRebuildExecutor? = nil,
    create: VirtualDisplayCreateExecutor? = nil,
    delete: VirtualDisplayDeleteExecutor? = nil
) -> VirtualDisplayRuntimeExecutors {
    VirtualDisplayRuntimeExecutors(
        rebuild: rebuild ?? { configID, _ in
            try await facade.rebuildVirtualDisplay(configId: configID)
        },
        setRunning: setRunning ?? { configID, enabled, _ in
            if enabled {
                _ = try await facade.enableRuntimeDisplay(configID)
            } else {
                _ = try await facade.disableRuntimeDisplayByConfig(configID)
            }
        },
        editAndRebuild: editAndRebuild ?? { _, _, _ in
            throw UnimplementedVirtualDisplayRuntimeExecutor()
        },
        create: create ?? { _ in
            throw UnimplementedVirtualDisplayRuntimeExecutor()
        },
        delete: delete ?? { configID in
            _ = try await facade.deleteDisplayCommand(configID)
        }
    )
}
