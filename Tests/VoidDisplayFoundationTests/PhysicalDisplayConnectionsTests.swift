import Foundation
import Testing
@testable import VoidDisplayFoundation

struct PhysicalDisplayConnectionsTests {
    @MainActor @Test func missingManagedModeCanUseAnIndependentObservationOfTheSameOutput() throws {
        let catalog = SystemPhysicalDisplayCatalogProvider(managedMode: { id, _ in
            guard id == 122 else { return nil }
            return (4, 11, 3840, 2160, 60, CGSize(width: 310, height: 174))
        })
        let peer = try #require(catalog.peerMode(id: 122, serial: 4, isManaged: true, hasLocalMode: false))
        #expect(peer.pixelWidth == 3840 && peer.pixelHeight == 2160 && peer.refreshRate == 60)
        #expect(catalog.peerMode(id: 122, serial: 0, isManaged: true, hasLocalMode: false)?.serialNumber == 4)
        #expect(catalog.peerMode(id: 122, serial: 2, isManaged: true, hasLocalMode: false) == nil)
        #expect(catalog.peerMode(id: 122, serial: 4, isManaged: true, hasLocalMode: true) == nil)
        #expect(catalog.peerMode(id: 122, serial: 0, isManaged: false, hasLocalMode: false) == nil)
        #expect(catalog.peerMode(id: 123, serial: 4, isManaged: true, hasLocalMode: false) == nil)
    }

    private func panel(_ id: UInt32, serial: UInt32 = 3) -> PhysicalDisplaySnapshot {
        .init(
            displayID: id, displayName: "Panel", vendorNumber: 1, modelNumber: 2, serialNumber: serial,
            isBuiltIn: false, isMain: false, hardwareFormFactor: .externalMonitor, clarityKind: .enhanceableNonRetina,
            logicalWidth: 1920, logicalHeight: 1080, pixelWidth: 1920, pixelHeight: 1080, backingScaleFactor: 1,
            refreshRateMilliHertz: 60_000, physicalDiagonalInches: 14, mirrorsDisplayID: nil,
            stableFingerprint: "1-2-serial-\(serial)"
        )
    }

    @Test func connectionSurvivesRefreshButNotDisconnectOrReplacement() throws {
        var registry = PhysicalDisplayConnections()
        let original = try #require(registry.update([panel(42)]).first)
        var moved = panel(42)
        moved.originY = -1080
        #expect(registry.update([moved]).first?.connectionID == original.connectionID)
        registry.disconnect(42)
        let reconnected = try #require(registry.update([panel(42)]).first)
        #expect(reconnected.connectionID != original.connectionID)
        #expect(reconnected.preferenceKey == original.preferenceKey)
        let replaced = try #require(registry.update([panel(42, serial: 4)]).first)
        #expect(replaced.connectionID != reconnected.connectionID)
        #expect(replaced.preferenceKey != original.preferenceKey)
        #expect(registry.update([]).isEmpty)
        #expect(registry.update([panel(42, serial: 4)]).first?.connectionID != replaced.connectionID)
    }

    @Test func nativePanelPixelsFollowTheConnectionAndRotationInsteadOfTheFramebuffer() throws {
        var registry = PhysicalDisplayConnections()
        let first = try #require(registry.update([panel(42)], nativeSize: { _ in (3840, 2160) }).first)
        #expect(first.panelPixelWidth == 3840 && first.pixelWidth == 1920)
        var portrait = panel(42)
        let cached = try #require(registry.update([portrait]).first)
        #expect(cached.panelPixelWidth == 3840)
        portrait.rotationDegrees = 90
        let rotated = try #require(registry.update([portrait], nativeSize: { _ in (2160, 3840) }).first)
        #expect(rotated.connectionID == first.connectionID)
        #expect(rotated.panelPixelHeight == 3840 && rotated.panelPixelWidth == 2160)
        registry.disconnect(42)
        let unknown = try #require(registry.update([portrait]).first)
        #expect(unknown.panelPixelWidth == nil && unknown.panelPixelHeight == nil)
    }

    @Test func duplicateAfterInitialConnectionCannotInheritTheOtherPanelsIdentity() throws {
        var registry = PhysicalDisplayConnections()
        let first = try #require(registry.update([panel(40)]).first)
        #expect(first.preferenceKey != nil)
        let both = registry.update([panel(40), panel(41)])
        #expect(both.map(\.connectionID).first == first.connectionID)
        let twin = try #require(both.last)
        #expect(twin.connectionID != first.connectionID)
        #expect(both.compactMap(\.preferenceKey).isEmpty)
        registry.disconnect(40)
        let remaining = try #require(registry.update([panel(41)]).first)
        #expect(remaining.preferenceKey == nil)
        #expect(remaining.connectionID == twin.connectionID)
        let replaced = registry.update([panel(41), panel(40, serial: 4)])
        #expect(replaced.first?.connectionID == twin.connectionID)
        #expect(replaced.first?.preferenceKey == nil)
        #expect(replaced.last?.connectionID != first.connectionID)
        #expect(replaced.last?.preferenceKey == "1-2-serial-4")
    }

    @Test func duplicateAndAbsentSerialNumbersDoNotYieldPreferenceKeys() throws {
        var registry = PhysicalDisplayConnections()
        let displays = registry.update([panel(1), panel(2), panel(3, serial: 0)])
        #expect(Set(displays.map(\.connectionID)).count == 3)
        #expect(displays.compactMap(\.preferenceKey).isEmpty)
        #expect(try #require(registry.update([panel(2)]).first).preferenceKey == nil)
    }
}
