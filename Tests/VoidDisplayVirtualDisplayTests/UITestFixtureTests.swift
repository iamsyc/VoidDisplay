import Testing
import VoidDisplayFoundation
@testable import VoidDisplayVirtualDisplay

struct UITestFixtureTests {
    @MainActor @Test
    func reorderDoesNotReassignHostIDsOrSelectPrimaryByListPosition() async throws {
        let fixture = UITestVirtualDisplayFacade()
        let ids = fixture.snapshot.configs.map(\.id)
        _ = try await fixture.enableRuntimeDisplay(ids[1])
        let original = fixture.snapshot
        #expect(fixture.setPrimary(.independent(ids[0])).succeeded)
        #expect(try fixture.reorderConfigs(orderedIDs: [ids[1], ids[0]]))
        #expect(fixture.snapshot.configs.map(\.id) == [ids[1], ids[0]])
        #expect(fixture.snapshot.runtimeDisplayIDByConfigId == original.runtimeDisplayIDByConfigId)
        #expect(fixture.snapshot.preferredPrimary == .independent(ids[0]))
        _ = try fixture.disableRuntimeDisplayByConfig(ids[0])
        #expect(fixture.restorePreferredPrimary(after: ids[0]) == nil)
        #expect(fixture.snapshot.preferredPrimary == .independent(ids[0]))
        #expect(fixture.setPrimary(.independent(ids[1])).succeeded)
        _ = try await fixture.enableRuntimeDisplay(ids[0])
        #expect(fixture.restorePreferredPrimary(after: ids[0]) == nil)
        #expect(fixture.restorePreferredPrimary(after: nil)?.actual == .independent(ids[1]))
        _ = try fixture.deleteDisplayCommand(ids[1])
        #expect(fixture.snapshot.preferredPrimary == nil)
    }

    @Test(arguments: [UITestScenario.baseline, .displayCatalogLoadingWithMissingManagedDisplay])
    func fixtureIdentitiesMatchScenarioAndRescanHasScrollableContent(scenario: UITestScenario) {
        let configs = UITestFixture.virtualDisplayConfigs(for: scenario)
        #expect(configs.count == UITestRuntime.managedVirtualDisplayIDs(for: scenario).count)
        #expect(Set(configs.map(\.serialNum)).count == configs.count)
        #expect(configs.filter(\.restoreOnLogin).count == 2)
        if scenario == .displayCatalogLoadingWithMissingManagedDisplay {
            #expect(configs.count == 3)
            #expect(configs.last?.restoreOnLogin == false)
        } else {
            #expect(configs.count == 2)
        }
    }
}
