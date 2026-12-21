@testable import VoidDisplayVirtualDisplay
import Testing

@MainActor
struct UITestVirtualDisplayFacadeTests {
    @Test
    func runningFixtureUsesReservedDisplayIdentity() throws {
        let facade = UITestVirtualDisplayFacade()

        let managedDisplay = try #require(facade.snapshot.managedDisplays.first)

        #expect(managedDisplay.displayID == 0xF000_0001)
    }

    @Test
    func reorderingDoesNotChooseThePrimaryAndStoppingItPreservesThePreference() async throws {
        let facade = UITestVirtualDisplayFacade()
        let first = try #require(facade.snapshot.configs.first?.id)
        let second = try #require(facade.snapshot.configs.last?.id)
        let original = try #require(facade.mainDisplayID)
        let next = try await facade.enableRuntimeDisplay(second)
        _ = facade.setPrimary(.independent(second))
        #expect(facade.mainDisplayID == next.postDisplayID)
        #expect(try facade.reorderConfigs(orderedIDs: [second, first]))
        #expect(try facade.reorderConfigs(orderedIDs: [first, second]))
        #expect(facade.mainDisplayID == next.postDisplayID)
        _ = try facade.disableRuntimeDisplayByConfig(second)
        #expect(facade.mainDisplayID == original)
        #expect(facade.snapshot.preferredPrimary == .independent(second))
        _ = try await facade.enableRuntimeDisplay(second)
        #expect(facade.mainDisplayID == original)
        _ = facade.restorePreferredPrimary(after: second)
        #expect(facade.mainDisplayID == next.postDisplayID)
    }

    @Test
    func restoredFixturesUseEveryReservedDisplayIdentity() async throws {
        let facade = UITestVirtualDisplayFacade()
        let configs = facade.snapshot.configs
        let runID = try #require(configs.first?.id)

        for config in configs {
            let result = await facade.restoreVirtualDisplayForStartupCommand(
                VirtualDisplayStartupRestoreCommandRequest(
                    transactionID: config.id,
                    runID: runID,
                    configID: config.id
                )
            )
            #expect(result.restoreOutcome == .succeeded)
        }

        #expect(
            facade.snapshot.managedDisplays.map(\.displayID)
                == [0xF000_0001, 0xF000_0002]
        )
    }
}
