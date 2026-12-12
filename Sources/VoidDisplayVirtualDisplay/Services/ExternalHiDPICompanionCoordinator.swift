import VoidDisplayCapabilities
import CoreGraphics
import Foundation
import Observation
import VoidDisplayFoundation
import VoidDisplayObservability

@MainActor
@Observable
package final class ExternalHiDPICompanionCoordinator {
    package struct CompanionSession {
        package let id: UUID
        package let fingerprint: String
        package let physicalDisplayID: CGDirectDisplayID
        package let displayID: CGDirectDisplayID
        package let serialNumber: UInt32
        package let scale: ExternalHiDPILogicalScale
        package let previousMirrorMaster: CGDirectDisplayID?

        package init(
            id: UUID,
            fingerprint: String,
            physicalDisplayID: CGDirectDisplayID,
            displayID: CGDirectDisplayID,
            serialNumber: UInt32,
            scale: ExternalHiDPILogicalScale,
            previousMirrorMaster: CGDirectDisplayID? = nil
        ) {
            self.id = id
            self.fingerprint = fingerprint
            self.physicalDisplayID = physicalDisplayID
            self.displayID = displayID
            self.serialNumber = serialNumber
            self.scale = scale
            self.previousMirrorMaster = previousMirrorMaster
        }
    }

    private struct Running {
        let session: CompanionSession
        let handle: any VirtualDisplayRuntimeHandling
    }

    private struct Creation {
        let id = UUID()
        let fingerprint: String
    }

    enum EnhancementError: Error {
        case unsupportedDisplay, invalidScale, mirrorConfigurationFailed, serialRangeExhausted
    }

    static let reservedSerials: ClosedRange<UInt32> = 900_000 ... 999_999
    private let runtimeDriver: any VirtualDisplayRuntimeDriving
    private let mirrorConfigurator: any DisplayMirrorConfiguring
    package let repository: ExternalDisplayEnhancementRepository
    private let userSerials: () -> Set<UInt32>
    private var running: [CGDirectDisplayID: Running] = [:]
    @ObservationIgnored private var pending: [CGDirectDisplayID: Creation] = [:]
    @ObservationIgnored private var connected: [CGDirectDisplayID: String] = [:]
    @ObservationIgnored private var nextSerial = reservedSerials.lowerBound

    package init(
        runtimeDriver: any VirtualDisplayRuntimeDriving,
        mirrorConfigurator: any DisplayMirrorConfiguring = SystemDisplayMirrorConfigurator(),
        repository: ExternalDisplayEnhancementRepository,
        userSerials: @escaping () -> Set<UInt32> = { [] }
    ) {
        self.runtimeDriver = runtimeDriver
        self.mirrorConfigurator = mirrorConfigurator
        self.repository = repository
        self.userSerials = userSerials
    }

    package var activeCompanionDisplayIDs: Set<CGDirectDisplayID> {
        Set(running.values.map { $0.session.displayID })
    }

    package var activeCompanionByPhysicalDisplayID: [CGDirectDisplayID: CompanionSession] {
        running.mapValues(\.session)
    }

    package func enableEnhancement(for physical: PhysicalDisplaySnapshot, scale: ExternalHiDPILogicalScale) async throws {
        let displayID = physical.displayID
        let fingerprint = physical.stableFingerprint
        let existing = running[displayID]?.session
        guard physical.hardwareFormFactor == .externalMonitor,
              existing != nil || physical.clarityKind == .enhanceableNonRetina
        else { throw EnhancementError.unsupportedDisplay }
        let maximum = Int(UInt32.max / 2)
        guard (1 ... maximum).contains(scale.logicalWidth), (1 ... maximum).contains(scale.logicalHeight)
        else { throw EnhancementError.invalidScale }

        let creation = Creation(fingerprint: fingerprint)
        pending[displayID] = creation
        defer { if pending[displayID]?.id == creation.id { pending[displayID] = nil } }
        if existing?.scale == scale { return }

        let excluded = userSerials().union(Set(running.values.map { $0.session.serialNumber }))
        while Self.reservedSerials.contains(nextSerial), excluded.contains(nextSerial) { nextSerial += 1 }
        guard Self.reservedSerials.contains(nextSerial) else { throw EnhancementError.serialRangeExhausted }
        let serial = nextSerial
        nextSerial += 1

        let aspect = Double(max(1, physical.pixelWidth)) / Double(max(1, physical.pixelHeight))
        let height = (physical.physicalDiagonalInches ?? 24) * 25.4 / hypot(aspect, 1)
        let descriptor = VirtualDisplayRuntimeDescriptor(
            name: physical.displayName,
            serialNumber: serial,
            physicalSize: CGSize(width: height * aspect, height: height),
            maximumPixelDimensions: .init(width: UInt32(scale.backingPixelWidth), height: UInt32(scale.backingPixelHeight)),
            modes: [
                .init(
                    width: scale.logicalWidth,
                    height: scale.logicalHeight,
                    refreshRate: Double(physical.refreshRateMilliHertz ?? 60_000) / 1000,
                    isHiDPI: true
                )
            ]
        )
        let handle = try await runtimeDriver.createRuntimeDisplay(descriptor: descriptor) { [weak self] in
            guard let self else { return }
            if pending[displayID]?.id == creation.id { pending[displayID] = nil }
            if running[displayID]?.session.id == creation.id { running[displayID] = nil }
        }
        try Task.checkCancellation()
        guard pending[displayID]?.id == creation.id else { throw CancellationError() }
        guard mirrorConfigurator.configureMirror(physicalDisplayID: displayID, targetMasterDisplayID: handle.displayID)
        else { throw EnhancementError.mirrorConfigurationFailed }

        let preservedPreviousMaster = existing?.previousMirrorMaster ?? physical.mirrorsDisplayID
        do {
            try repository.upsert(
                .init(
                    fingerprint: fingerprint,
                    isEnabled: true,
                    preferredScale: scale,
                    rememberOnReconnect: repository.profile(for: fingerprint)?.rememberOnReconnect ?? true
                )
            )
        } catch {
            let fallbackMaster = existing?.displayID ?? physical.mirrorsDisplayID ?? kCGNullDirectDisplay
            if !mirrorConfigurator.configureMirror(physicalDisplayID: displayID, targetMasterDisplayID: fallbackMaster) {
                AppLog.virtualDisplay.error("Failed to restore previous display mirror after profile save failed.")
            }
            throw error
        }
        running[displayID] = Running(
            session: .init(
                id: creation.id,
                fingerprint: fingerprint,
                physicalDisplayID: displayID,
                displayID: handle.displayID,
                serialNumber: serial,
                scale: scale,
                previousMirrorMaster: preservedPreviousMaster
            ),
            handle: handle
        )
    }

    package func switchLogicalScale(for physical: PhysicalDisplaySnapshot, scale: ExternalHiDPILogicalScale) async throws {
        guard running[physical.displayID] != nil else {
            throw EnhancementError.unsupportedDisplay
        }
        try await enableEnhancement(for: physical, scale: scale)
    }

    package func disableEnhancement(
        for physicalDisplayID: CGDirectDisplayID,
        fingerprint: String,
        restorePreviousMirror: Bool = false
    ) async {
        pending[physicalDisplayID] = nil
        let session = running[physicalDisplayID]?.session
        guard var profile = repository.profile(for: fingerprint) else { return }
        profile.isEnabled = false
        do { try repository.upsert(profile) }
        catch {
            AppErrorMapper.logFailure("Disable external display enhancement", error: error, logger: AppLog.persistence)
            return
        }
        if let session {
            if restorePreviousMirror,
               let previousMaster = session.previousMirrorMaster,
               previousMaster != kCGNullDirectDisplay,
               previousMaster != session.displayID {
                if !mirrorConfigurator.configureMirror(
                    physicalDisplayID: physicalDisplayID,
                    targetMasterDisplayID: previousMaster
                ) {
                    _ = mirrorConfigurator.clearMirror(displayID: physicalDisplayID)
                }
            } else if !mirrorConfigurator.clearMirror(displayID: physicalDisplayID) {
                AppLog.virtualDisplay.error("Could not clear mirror for display \(physicalDisplayID) before releasing its companion.")
            }
            running[physicalDisplayID] = nil
        }
    }

    package func setRememberOnReconnect(_ remember: Bool, for fingerprint: String) {
        var profile = repository.profile(for: fingerprint) ?? .init(
            fingerprint: fingerprint,
            isEnabled: false,
            preferredScale: ExternalHiDPILogicalScale.recommendedScales[0],
            rememberOnReconnect: remember
        )
        profile.rememberOnReconnect = remember
        do { try repository.upsert(profile) }
        catch { AppErrorMapper.logFailure("Save external display enhancement", error: error, logger: AppLog.persistence) }
    }

    package func reconcileConnectedPhysicalDisplays(_ displays: [PhysicalDisplaySnapshot]) async {
        let previous = connected
        let external = displays.filter { $0.hardwareFormFactor == .externalMonitor }
        connected = Dictionary(uniqueKeysWithValues: external.map { ($0.displayID, $0.stableFingerprint) })
        let fingerprintCounts = Dictionary(grouping: external, by: \.stableFingerprint).mapValues(\.count)
        pending = pending.filter { connected[$0.key] == $0.value.fingerprint }
        running = running.filter { connected[$0.key] == $0.value.session.fingerprint }

        for display in external {
            let fingerprint = display.stableFingerprint
            guard previous[display.displayID] != fingerprint,
                  connected[display.displayID] == fingerprint,
                  fingerprintCounts[fingerprint] == 1,
                  running[display.displayID] == nil,
                  pending[display.displayID] == nil,
                  let profile = repository.profile(for: fingerprint),
                  profile.isEnabled,
                  profile.rememberOnReconnect
            else { continue }
            do {
                try await enableEnhancement(for: display, scale: profile.preferredScale)
            } catch is CancellationError {
                continue
            } catch {
                AppErrorMapper.logFailure("Restore external display enhancement", error: error, logger: AppLog.virtualDisplay)
            }
        }
    }
}
