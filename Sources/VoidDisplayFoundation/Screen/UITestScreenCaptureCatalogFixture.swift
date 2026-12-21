import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

@MainActor
package enum UITestScreenCaptureCatalogFixture {
    private final class MockSCDisplayBox: NSObject {
        @objc let displayID: CGDirectDisplayID
        @objc let width: Int
        @objc let height: Int
        @objc let frame: CGRect

        init(displayID: CGDirectDisplayID, width: Int, height: Int) {
            self.displayID = displayID
            self.width = width
            self.height = height
            self.frame = CGRect(x: 0, y: 0, width: width, height: height)
            super.init()
        }
    }

    private static let fallbackDisplayID = CGDirectDisplayID(9_001)

    /// Scenario exclusions stay in effect for the reserved IDs. Screens created during
    /// the test are visible for exactly the lifetime reported by the mock runtime.
    private static func visibleManagedIDs(
        for scenario: UITestScenario, running: Set<CGDirectDisplayID>?
    ) -> Set<CGDirectDisplayID> {
        let configured = Set(UITestRuntime.catalogManagedVirtualDisplayIDs(for: scenario))
        guard let running else { return configured }
        let hidden = Set(UITestRuntime.managedVirtualDisplayIDs(for: scenario)).subtracting(configured)
        return running.subtracting(hidden)
    }

    package static func makeShareableDisplays(
        for scenario: UITestScenario, runningManagedIDs: Set<CGDirectDisplayID>? = nil
    ) -> [SCDisplay] {
        var displays = NSScreen.screens.compactMap(makeDisplay(for:))
        if displays.isEmpty {
            displays.append(makeFallbackDisplay())
        }
        let managedVirtualDisplayIDs = visibleManagedIDs(for: scenario, running: runningManagedIDs)
        let managedDisplayIDs = Set(UITestRuntime.managedVirtualDisplayIDs(for: scenario)).union(managedVirtualDisplayIDs)
        displays.removeAll { managedDisplayIDs.contains($0.displayID) }
        displays.append(contentsOf: managedVirtualDisplayIDs.sorted().map { displayID in
            let previewTarget = scenario == .previewRecovery && displayID == UITestRuntime.managedVirtualDisplayIDs[0]
            return makeDisplay(
                displayID: displayID,
                width: previewTarget ? 2048 : 1920,
                height: previewTarget ? 1152 : 1080
            )
        })
        return displays
    }

    package static func activeDisplayIDs(
        for scenario: UITestScenario, runningManagedIDs: Set<CGDirectDisplayID>? = nil
    ) -> Set<CGDirectDisplayID> {
        var ids = Set(NSScreen.screens.compactMap(\.cgDirectDisplayID))
        if ids.isEmpty {
            ids.insert(fallbackDisplayID)
        }
        ids.subtract(UITestRuntime.managedVirtualDisplayIDs(for: scenario))
        ids.formUnion(visibleManagedIDs(for: scenario, running: runningManagedIDs))
        return ids
    }

    /// Keep scenario visibility separate from the live identities supplied by the simulated hosts.
    package static func topology(
        displayIDs: Set<CGDirectDisplayID>, mainDisplayID: CGDirectDisplayID?,
        managed: [(displayID: CGDirectDisplayID, configID: UUID, serial: UInt32)]
    ) -> ScreenCaptureDisplayTopologySignature {
        displayIDs.sorted().map { id in
            guard let host = managed.first(where: { $0.displayID == id }) else {
                return .init(displayID: id, isMain: id == mainDisplayID)
            }
            let output = PhysicalDisplaySnapshot(
                displayID: id, displayName: "Virtual display", vendorNumber: 0, modelNumber: 0, serialNumber: host.serial,
                isBuiltIn: false, isMain: id == mainDisplayID, hardwareFormFactor: .virtualCanvas,
                clarityKind: .enhanceableNonRetina, logicalWidth: 1920, logicalHeight: 1080,
                pixelWidth: 1920, pixelHeight: 1080, backingScaleFactor: 1, refreshRateMilliHertz: 60_000,
                physicalDiagonalInches: nil, mirrorsDisplayID: nil, stableFingerprint: host.configID.uuidString,
                connectionID: host.configID
            )
            return .init(output, isActiveForCapture: true)
        }
    }

    package nonisolated static func makeLoader(
        for scenario: UITestScenario,
        runningManagedIDs: ScreenCaptureCatalogService.ActiveDisplayIDsProvider? = nil,
        clock: some Clock<Duration> = ContinuousClock()
    ) -> ScreenCaptureCatalogService.LoadShareableDisplays {
        return { @MainActor in
            if scenario == .displayCatalogLoading || scenario == .displayCatalogLoadingWithMissingManagedDisplay {
                try await clock.sleep(for: .seconds(3))
            }
            return makeShareableDisplays(for: scenario, runningManagedIDs: runningManagedIDs?())
        }
    }

    private static func makeDisplay(for screen: NSScreen) -> SCDisplay? {
        guard let displayID = screen.cgDirectDisplayID else { return nil }
        let scale = max(screen.backingScaleFactor, 1)
        let width = max(Int(screen.frame.width * scale), 1)
        let height = max(Int(screen.frame.height * scale), 1)
        return makeDisplay(displayID: displayID, width: width, height: height)
    }

    private static func makeFallbackDisplay() -> SCDisplay {
        makeDisplay(displayID: fallbackDisplayID, width: 1728, height: 1117)
    }

    private static func makeDisplay(
        displayID: CGDirectDisplayID,
        width: Int,
        height: Int
    ) -> SCDisplay {
        let box = MockSCDisplayBox(displayID: displayID, width: width, height: height)
        return unsafeBitCast(box, to: SCDisplay.self)
    }
}
package enum ScreenCaptureShareableDisplayLoaderFactory {
    package static func makeDefault(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ScreenCaptureCatalogService.LoadShareableDisplays {
        if environment[UITestRuntime.modeEnvironmentKey] == "1" {
            let scenario = UITestScenario(rawValue: environment[UITestRuntime.scenarioEnvironmentKey] ?? "") ?? .baseline
            return UITestScreenCaptureCatalogFixture.makeLoader(for: scenario)
        }

        if environment[PersistenceContext.xCTestConfigurationEnvironmentKey] != nil {
            return { [] }
        }

        return {
            let content = try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: false
            )
            return content.displays
        }
    }
}
package enum ScreenCaptureActiveDisplayIDsProviderFactory {
    package static func makeDefault(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ScreenCaptureCatalogService.ActiveDisplayIDsProvider {
        if environment[UITestRuntime.modeEnvironmentKey] == "1" {
            let scenario = UITestScenario(rawValue: environment[UITestRuntime.scenarioEnvironmentKey] ?? "") ?? .baseline
            return {
                UITestScreenCaptureCatalogFixture.activeDisplayIDs(for: scenario)
            }
        }

        return {
            Set(NSScreen.screens.compactMap(\.cgDirectDisplayID))
        }
    }
}
