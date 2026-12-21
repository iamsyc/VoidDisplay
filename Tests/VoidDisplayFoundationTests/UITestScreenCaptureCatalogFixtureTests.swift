@testable import VoidDisplayFoundation
@testable import VoidDisplayTestingSupport
import CoreGraphics
import Foundation
import Testing

@MainActor
struct UITestScreenCaptureCatalogFixtureTests {
    @Test func topologyMarksOnlyVisibleRunningHostsAsVirtualOutputs() throws {
        let visible = UUID()
        let signature = UITestScreenCaptureCatalogFixture.topology(
            displayIDs: [9, 10], mainDisplayID: 10, managed: [(10, visible, 210), (11, UUID(), 211)]
        )
        #expect(signature.map(\.displayID) == [9, 10])
        #expect(signature.first?.physicalDisplay == nil)
        let output = try #require(signature.last?.physicalDisplay)
        #expect(output.hardwareFormFactor == .virtualCanvas)
        #expect(output.isActive && output.isMain)
        #expect(output.mirrorsDisplayID == nil)
        #expect(output.connectionID == visible)
        #expect(output.serialNumber == 210)
    }

    @Test(arguments: [UITestScenario.baseline, .displayCatalogLoadingWithMissingManagedDisplay])
    func dynamicCatalogTracksLiveIDsAndKeepsOtherOutputs(scenario: UITestScenario) async throws {
        let reserved = UITestRuntime.managedVirtualDisplayIDs(for: scenario)
        let first = try #require(reserved.first)
        let created = try #require(reserved.last) + 1
        let baseline = UITestScreenCaptureCatalogFixture.activeDisplayIDs(for: scenario).subtracting(reserved)
        let visible = Set(UITestRuntime.catalogManagedVirtualDisplayIDs(for: scenario))
        let clock = ManualTestClock()
        let cases: [Set<CGDirectDisplayID>] = [Set(reserved), [first, created], [created], []]
        for running in cases {
            let expected = baseline.union(running.intersection(visible.union([created])))
            let active = UITestScreenCaptureCatalogFixture.activeDisplayIDs(for: scenario, runningManagedIDs: running)
            let load = UITestScreenCaptureCatalogFixture.makeLoader(
                for: scenario, runningManagedIDs: { running }, clock: clock
            )
            let loading = Task { try await load().map(\.displayID) }
            defer { loading.cancel() }
            if scenario == .displayCatalogLoadingWithMissingManagedDisplay {
                try #require(await waitUntil { clock.pendingSleepCount == 1 })
                clock.advance(by: .seconds(3))
            }
            let ids = try await loading.value
            #expect(active == expected)
            #expect(Set(ids) == expected)
            #expect(ids.count == expected.count)
        }
    }

    @Test(arguments: [
        UITestScenario.baseline,
        .displayCatalogLoading,
        .displayCatalogLoadingWithMissingManagedDisplay
    ])
    func catalogAndActiveIDsUseTheSameScenario(scenario: UITestScenario) {
        let reservedIDs = Set(UITestRuntime.managedVirtualDisplayIDs(for: scenario))
        let managedDisplayIDs = Set(UITestRuntime.catalogManagedVirtualDisplayIDs(for: scenario))
        let activeDisplayIDs = ScreenCaptureActiveDisplayIDsProviderFactory.makeDefault(
            environment: [
                UITestRuntime.modeEnvironmentKey: "1",
                UITestRuntime.scenarioEnvironmentKey: scenario.rawValue
            ]
        )()
        let shareableDisplayIDs = Set(
            UITestScreenCaptureCatalogFixture.makeShareableDisplays(for: scenario).map(\.displayID)
        )

        #expect(activeDisplayIDs.intersection(reservedIDs) == managedDisplayIDs)
        #expect(shareableDisplayIDs.intersection(reservedIDs) == managedDisplayIDs)
        #expect(activeDisplayIDs == shareableDisplayIDs)
    }

    @Test
    func missingManagedDisplayScenarioIsExplicitlyScoped() {
        #expect(
            UITestRuntime.catalogManagedVirtualDisplayIDs(for: .baseline)
                == UITestRuntime.managedVirtualDisplayIDs
        )
        #expect(
            UITestRuntime.catalogManagedVirtualDisplayIDs(
                for: .displayCatalogLoadingWithMissingManagedDisplay
            ) == [UITestRuntime.managedVirtualDisplayIDBase]
        )
    }

    @Test(arguments: [
        UITestScenario.displayCatalogLoading,
        .displayCatalogLoadingWithMissingManagedDisplay
    ])
    func loadingScenariosWaitForThreeSeconds(scenario: UITestScenario) async throws {
        let clock = ManualTestClock()
        let loader = UITestScreenCaptureCatalogFixture.makeLoader(for: scenario, clock: clock)
        let loading = Task { try await loader().map(\.displayID) }
        defer { loading.cancel() }
        try #require(await waitUntil { clock.pendingSleepCount == 1 })

        clock.advance(by: .seconds(2))
        #expect(clock.pendingSleepCount == 1)
        clock.advance(by: .seconds(1))
        try #require(clock.pendingSleepCount == 0)

        let displayIDs = try await loading.value
        let reservedIDs = Set(UITestRuntime.managedVirtualDisplayIDs(for: scenario))
        #expect(
            Set(displayIDs).intersection(reservedIDs)
                == Set(UITestRuntime.catalogManagedVirtualDisplayIDs(for: scenario))
        )
    }

    @Test(arguments: [
        UITestScenario.displayCatalogLoading,
        .displayCatalogLoadingWithMissingManagedDisplay
    ])
    func cancellingFixtureLoadRemovesItsSleep(scenario: UITestScenario) async throws {
        let clock = ManualTestClock()
        let loader = UITestScreenCaptureCatalogFixture.makeLoader(for: scenario, clock: clock)
        let loading = Task { try await loader().map(\.displayID) }
        defer { loading.cancel() }
        try #require(await waitUntil { clock.pendingSleepCount == 1 })

        loading.cancel()

        await #expect(throws: CancellationError.self) { try await loading.value }
        #expect(clock.pendingSleepCount == 0)
    }

    @Test(arguments: [UITestScenario.baseline, .permissionDenied, .menuBarQuickActions])
    func ordinaryScenariosDoNotWait(scenario: UITestScenario) async throws {
        let clock = ManualTestClock()
        let loader = UITestScreenCaptureCatalogFixture.makeLoader(for: scenario, clock: clock)
        var completed = false
        let loading = Task {
            defer { completed = true }
            return try await loader().map(\.displayID)
        }
        defer { loading.cancel() }
        try #require(await waitUntil { completed || clock.pendingSleepCount > 0 })
        try #require(clock.pendingSleepCount == 0)

        let displayIDs = try await loading.value
        #expect(!displayIDs.isEmpty)
    }
}
