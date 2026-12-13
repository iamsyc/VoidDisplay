import CoreGraphics
import Foundation
import Testing
@testable import VoidDisplayFoundation
@testable import VoidDisplayVirtualDisplay

@MainActor
struct MainDisplayPolicyResolverTests {
    @Test func setPrimaryPreservesRelativeArrangementAndDoesNotRepeatSystemWrite() {
        let session = PrimarySession()
        let target = PrimaryDisplayTarget.independent(session.b)
        let result = session.coordinator.setPrimary(target)
        #expect(result.succeeded && result.actual == target)
        #expect(session.preference == .independent(session.b))
        #expect(session.origins[1] == CGPoint(x: -1512, y: 0))
        #expect(session.origins[20] == CGPoint.zero)
        #expect(session.origins[30] == CGPoint(x: -3432, y: 120))
        #expect(session.coordinator.setPrimary(target).succeeded)
        #expect(session.writes.count == 1)
        #expect(session.writes[0].allSatisfy { $0.mirror == nil })
        #expect(session.coordinator.setPrimary(.independent(UUID())).failure == .unavailable)
        #expect(session.writes.count == 1)
    }

    @Test func restoresOnlyTheRequestedPreferenceWhenItsHostComesBack() {
        let session = PrimarySession()
        session.preference = .independent(session.b)
        session.bOnline = false
        #expect(session.coordinator.restorePreferredPrimary(after: nil) == nil)
        #expect(session.preference == .independent(session.b))
        session.bOnline = true
        #expect(session.coordinator.restorePreferredPrimary(after: session.a) == nil)
        #expect(session.writes.isEmpty)
        #expect(session.coordinator.restorePreferredPrimary(after: session.b)?.actual == .independent(session.b))
        #expect(session.saved.count == 0)
        #expect(session.coordinator.setPrimary(.independent(session.a)).succeeded)
        #expect(session.coordinator.restorePreferredPrimary(after: session.b) == nil)
        #expect(session.preference == .independent(session.a))
    }

    @Test func systemRefusalAndIgnoredWriteLeavePreferenceAlone() {
        for reject in [false, true] {
            let session = PrimarySession()
            session.ignore = true
            session.reject = reject
            let result = session.coordinator.setPrimary(.independent(session.b))
            #expect(result.failure == (reject ? .systemRejected : .readbackMismatch))
            #expect(result.compensation == .notRequired)
            #expect(result.actual == .independent(session.a))
            #expect(session.saved.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func preferenceFailureVerifiesCompensation(failRestore: Bool) {
        let session = PrimarySession()
        let initial = session.origins
        session.failSave = true
        session.failRestore = failRestore
        let result = session.coordinator.setPrimary(.independent(session.b))
        #expect(result.failure == .persistenceFailed)
        #expect(result.persistence == .failed)
        #expect(result.compensation == (failRestore ? .degraded : .completed))
        #expect(result.actual == .independent(failRestore ? session.b : session.a))
        #expect((session.origins == initial) == !failRestore)
        #expect(session.writes.count == 2)
        #expect(session.preference == nil)
    }

    @Test func replacedPanelDoesNotReceiveOldLayoutOrPreference() {
        let session = PrimarySession()
        let old = session.panel
        session.replaceDuringWrite = true
        let result = session.coordinator.setPrimary(.physical(old))
        #expect(result.failure == .readbackMismatch)
        #expect(result.compensation == .degraded)
        #expect(session.writes.count == 2)
        #expect(session.writes.last?.contains { $0.id == 30 } == false)
        #expect(session.saved.isEmpty)
        #expect(session.coordinator.setPrimary(.physical(old)).failure == .unavailable)
    }

    @Test func enhancedPanelUsesSourceButPersistsOnlyReliablePanelIdentity() {
        let session = PrimarySession()
        session.enhanced = true
        let target = PrimaryDisplayTarget.physical(session.panel)
        let result = session.coordinator.setPrimary(target)
        #expect(result.succeeded && result.actual == target)
        #expect(session.origins[90] == CGPoint.zero)
        #expect(session.writes.first?.contains { $0.id == 30 } == false)
        #expect(session.preference == .physical("panel"))
        session.unique = false
        #expect(session.coordinator.setPrimary(target).succeeded)
        #expect(session.preference == nil)
        #expect(session.coordinator.restorePreferredPrimary(after: nil) == nil)
        #expect(session.writes.count == 1)
    }
}

@MainActor
private final class PrimarySession: PhysicalDisplayCatalogProviding {
    let a = UUID()
    let b = UUID()
    var panel = UUID()
    private let source = UUID()
    var preference: PreferredPrimaryDisplay?
    var saved: [PreferredPrimaryDisplay?] = []
    var writes: [[DisplayLayoutEntry]] = []
    var origins: [UInt32: CGPoint] = [1: .zero, 20: .init(x: 1512, y: 0), 30: .init(x: -1920, y: 120)]
    var enhanced = false {
        didSet { origins[90] = enhanced ? origins[30] : nil }
    }
    var unique = true
    var bOnline = true
    var reject = false
    var ignore = false
    var failSave = false
    var failRestore = false
    var replaceDuringWrite = false

    var coordinator: PrimaryDisplayCoordinator {
        var managed = [ManagedVirtualDisplayRuntimeSnapshot(configId: a, serialNum: 1, displayID: 1, isLiveRuntime: true)]
        if bOnline { managed.append(.init(configId: b, serialNum: 20, displayID: 20, isLiveRuntime: true)) }
        return .init(catalog: self, managed: managed, companions: enhanced ? [30: 90] : [:],
                     preferred: preference, apply: apply, save: save)
    }

    func currentPhysicalDisplays() -> [PhysicalDisplaySnapshot] {
        origins.keys.sorted().compactMap { id in
            guard let point = origins[id], id != 20 || bOnline else { return nil }
            let mirrored = id == 30 && enhanced
            return .init(
                displayID: id, displayName: "Screen", vendorNumber: 9, modelNumber: 8, serialNumber: id,
                isBuiltIn: false, isMain: point == .zero && !mirrored,
                hardwareFormFactor: id == 30 ? .externalMonitor : .virtualCanvas, clarityKind: .enhanceableNonRetina,
                logicalWidth: 1920, logicalHeight: 1080, pixelWidth: 1920, pixelHeight: 1080, backingScaleFactor: 1,
                refreshRateMilliHertz: 60_000, physicalDiagonalInches: 27, mirrorsDisplayID: mirrored ? 90 : nil,
                stableFingerprint: id == 30 ? "panel" : "virtual-\(id)",
                connectionID: id == 1 ? a : id == 20 ? b : id == 30 ? panel : source,
                isActive: !mirrored, originX: Int(point.x), originY: Int(point.y), hasUniqueSerial: unique
            )
        }
    }

    private func apply(_ entries: [DisplayLayoutEntry]) -> Bool {
        writes.append(entries)
        if failRestore && writes.count > 1 { return false }
        if !ignore {
            for entry in entries { origins[entry.id] = entry.origin }
        }
        if replaceDuringWrite && writes.count == 1 { panel = UUID() }
        return !reject
    }

    private func save(_ value: PreferredPrimaryDisplay?) throws {
        if failSave { throw CocoaError(.fileWriteNoPermission) }
        saved.append(value)
        preference = value
    }
}
