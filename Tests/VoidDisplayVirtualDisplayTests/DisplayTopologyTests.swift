@testable import VoidDisplayVirtualDisplay
@testable import VoidDisplayFoundation
import CoreGraphics
import Testing

@MainActor
struct DisplayTopologyTests {
    @Test func displayInfoIsViableRequiresActiveAndPositiveBounds() {
        let viable = DisplayTopologySnapshot.DisplayInfo(
            id: 1,
            serialNumber: 1,
            isManagedVirtualDisplay: true,
            isActive: true,
            isInMirrorSet: false,
            mirrorMasterDisplayID: nil,
            bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080)
        )
        let inactive = DisplayTopologySnapshot.DisplayInfo(
            id: 2,
            serialNumber: 2,
            isManagedVirtualDisplay: true,
            isActive: false,
            isInMirrorSet: false,
            mirrorMasterDisplayID: nil,
            bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080)
        )
        let tiny = DisplayTopologySnapshot.DisplayInfo(
            id: 3,
            serialNumber: 3,
            isManagedVirtualDisplay: true,
            isActive: true,
            isInMirrorSet: false,
            mirrorMasterDisplayID: nil,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1)
        )

        #expect(viable.isViable)
        #expect(!inactive.isViable)
        #expect(!tiny.isViable)
        let unavailable = DisplayTopologySnapshot(mainDisplayID: 1, displays: [viable, inactive])
        #expect(!unavailable.containsRunningDisplays([1, 2]))
    }

    @Test func snapshotDisplayLookupReturnsMatchingDisplay() {
        let first = DisplayTopologySnapshot.DisplayInfo(
            id: 10,
            serialNumber: 10,
            isManagedVirtualDisplay: false,
            isActive: true,
            isInMirrorSet: false,
            mirrorMasterDisplayID: nil,
            bounds: CGRect(x: 0, y: 0, width: 1600, height: 900)
        )
        let second = DisplayTopologySnapshot.DisplayInfo(
            id: 11,
            serialNumber: 11,
            isManagedVirtualDisplay: true,
            isActive: true,
            isInMirrorSet: false,
            mirrorMasterDisplayID: nil,
            bounds: CGRect(x: 1600, y: 0, width: 1600, height: 900)
        )
        let snapshot = DisplayTopologySnapshot(mainDisplayID: 10, displays: [first, second])

        #expect(snapshot.display(for: 11)?.serialNumber == 11)
        #expect(snapshot.display(for: 999) == nil)
    }

    private func panel(
        _ id: UInt32, at x: Int = 0, y: Int = 0, mirrors: UInt32? = nil, managed: Bool = true
    ) -> DisplayTopologySnapshot.DisplayInfo {
        .init(id: id, serialNumber: id, isManagedVirtualDisplay: managed, isActive: true,
              isInMirrorSet: mirrors != nil, mirrorMasterDisplayID: mirrors,
              bounds: CGRect(x: x, y: y, width: 1600, height: 900))
    }

    @Test func repairLeavesThePhysicalMainAndUnrelatedMirrorAndVerticalOriginsAlone() {
        let snapshot = DisplayTopologySnapshot(mainDisplayID: 1, displays: [
            panel(1, managed: false), panel(2, at: -1600), panel(3, at: -1600),
            panel(4, at: -1600, mirrors: 2, managed: false), panel(5, y: -900)
        ])
        let changes = SystemDisplayTopologyRepairer.changes(snapshot: snapshot, managedDisplayIDs: [2, 3, 5], anchor: 3)
        #expect(changes == [.init(id: 3, origin: CGPoint(x: 1600, y: 0))])
        #expect(snapshot.containsRunningDisplays([2, 3, 5]))
        #expect(!snapshot.containsRunningDisplays([2, 3, 5, 6]))
        let duplicated = DisplayTopologySnapshot(mainDisplayID: 1, displays: snapshot.displays + [panel(5)])
        #expect(!duplicated.containsRunningDisplays([2, 3, 5]))
    }

    @Test func collapsedSetReleasesOnlyTheSecondaryAndHealthyVerticalLayoutNeedsNoWrite() {
        let collapsed = DisplayTopologySnapshot(mainDisplayID: 7, displays: [panel(6, mirrors: 7), panel(7)])
        let changes = SystemDisplayTopologyRepairer.changes(snapshot: collapsed, managedDisplayIDs: [6, 7], anchor: 7)
        #expect(changes == [.init(id: 6, origin: CGPoint(x: 1600, y: 0), mirror: kCGNullDirectDisplay)])
        let healthy = DisplayTopologySnapshot(mainDisplayID: 7, displays: [panel(6, y: 900), panel(7)])
        #expect(SystemDisplayTopologyRepairer.changes(snapshot: healthy, managedDisplayIDs: [6, 7], anchor: 7).isEmpty)
    }
}
