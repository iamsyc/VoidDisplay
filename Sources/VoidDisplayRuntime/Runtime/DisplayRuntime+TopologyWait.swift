import Foundation

@MainActor
extension DisplayRuntime {
    @discardableResult
    func refreshCatalogTopologyForTransaction() async -> DisplayRuntimeCatalogRefreshOutcome {
        guard let catalogCommander else {
            return DisplayRuntimeCatalogRefreshOutcome(
                settlementID: nil,
                result: .failed,
                catalog: makeSnapshot().catalog
            )
        }
        let outcome = await catalogCommander.submitRefresh(intent: .topologyChanged)
        if outcome.result == .clearedSnapshot {
            await handleRefreshOutcomeForConvergence(outcome)
        }
        await observabilityRecorder?.refreshSnapshot(reason: .screenCatalogStateChanged)
        return outcome
    }

    func waitForPostCommandTopology(
        kind: DisplayRuntimeTransactionKind,
        affectedSurfaces: [DisplayRuntimeAffectedSurface]
    ) async -> DisplayRuntimeTopologyStabilityResult {
        var samples: [DisplayRuntimeTopologyStabilitySample] = []
        var previousStableSample: DisplayRuntimeTopologyStabilitySample?
        var stableSampleCount = 0
        let isRemoval = kind == .virtualDisplayDisable || kind == .virtualDisplayDelete

        for index in 0..<topologyWaitPolicy.maximumSampleCount {
            if index > 0 && topologyWaitPolicy.sampleIntervalNanoseconds > 0 {
                try? await Task.sleep(for: .nanoseconds(topologyWaitPolicy.sampleIntervalNanoseconds))
            }

            let refreshOutcome = await refreshCatalogTopologyForTransaction()
            if refreshOutcome.result == .superseded {
                previousStableSample = nil
                stableSampleCount = 0
                continue
            }
            let snapshot = makeSnapshot(catalog: refreshOutcome.catalog)
            let sample = DisplayRuntimeTopologyStabilitySample(snapshot: snapshot)
            samples.append(sample)

            // ScreenCaptureKit visibility is necessary to resume a lease. A confirmed host and
            // a matching CoreGraphics output suffice when the operation has no media consumers.
            let resolved: Bool
            if isRemoval {
                resolved = removedOutputIsOffline(affectedSurfaces, snapshot: snapshot)
            } else if catalogPermissionUnavailable(snapshot.catalog) {
                guard verifiedOutputs(affectedSurfaces, snapshot: snapshot) else {
                    return topologyResult(
                        status: .unprovableDueToPermission,
                        samples: samples,
                        failureReason: "screen_capture_permission_unavailable"
                    )
                }
                resolved = true
            } else {
                resolved = affectedSurfacesResolveToVisibleDisplayIDs(affectedSurfaces, snapshot: snapshot)
            }
            if refreshOutcome.result == .failed {
                return topologyResult(
                    status: .failed,
                    samples: samples,
                    failureReason: "catalog_refresh_failed"
                )
            }

            if resolved {
                if previousStableSample == sample {
                    stableSampleCount += 1
                } else {
                    previousStableSample = sample
                    stableSampleCount = 1
                }
                if stableSampleCount >= topologyWaitPolicy.requiredStableSampleCount {
                    await handleRefreshOutcomeForConvergence(refreshOutcome)
                    await observabilityRecorder?.refreshSnapshot(reason: .screenCatalogStateChanged)
                    return topologyResult(status: .stable, samples: samples, failureReason: nil)
                }
            } else {
                previousStableSample = nil
                stableSampleCount = 0
            }
        }

        return topologyResult(
            status: .timedOut,
            samples: samples,
            failureReason: "topology_stability_timed_out"
        )
    }

    private func topologyResult(
        status: DisplayRuntimeTopologyStabilityStatus,
        samples: [DisplayRuntimeTopologyStabilitySample],
        failureReason: String?
    ) -> DisplayRuntimeTopologyStabilityResult {
        DisplayRuntimeTopologyStabilityResult(
            status: status,
            sampleCount: samples.count,
            failureReason: failureReason,
            lastSample: samples.last
        )
    }

    private func catalogPermissionUnavailable(_ catalog: DisplayRuntimeCatalogSnapshot) -> Bool {
        catalog.hasScreenCapturePermission == false || catalog.lastPreflightPermission == false
    }

    // Removing a host releases its consumers. Neither an empty capture list nor an inactive
    // mirror proves the output has left the online topology. A reused number can have a new owner.
    private func removedOutputIsOffline(
        _ affected: [DisplayRuntimeAffectedSurface], snapshot: DisplayRuntimeSnapshot
    ) -> Bool {
        guard let target = affected.first(where: { $0.reason == .requestedConfig }),
              let id = target.configID, let oldID = target.preDisplayID,
              !snapshot.virtualDisplay.runningConfigIDs.contains(id),
              snapshot.virtualDisplay.liveHost(id) == nil else { return false }
        if snapshot.virtualDisplay.managedDisplays.contains(where: {
            $0.displayID == oldID && $0.configID != id && $0.isLiveRuntime && $0.serialNumber != target.serialNumber
        }) { return true }
        guard let output = snapshot.catalog.topologySignature.first(where: { $0.displayID == oldID }) else {
            return !snapshot.catalog.loadedDisplays.contains { $0.displayID == oldID }
        }
        guard let form = output.hardwareFormFactor else { return false }
        return form != .virtualCanvas && output.connectionID != nil
    }

    private func verifiedOutputs(
        _ affected: [DisplayRuntimeAffectedSurface],
        snapshot: DisplayRuntimeSnapshot
    ) -> Bool {
        guard !affected.isEmpty else { return false }
        return affected.allSatisfy { surface in
            guard let id = surface.configID,
                  !snapshot.consumerLeases.contains(where: { $0.surfaceIdentity == surface.identity }) else { return false }
            guard let host = snapshot.virtualDisplay.liveHost(id), let mode = host.currentMode,
                  host.generation != nil else { return false }
            return snapshot.catalog.topologySignature.contains {
                $0.displayID == host.displayID && $0.hardwareFormFactor == .virtualCanvas && $0.isActive
                    && $0.logicalWidth == mode.width && $0.logicalHeight == mode.height
            }
        }
    }

    private func affectedSurfacesResolveToVisibleDisplayIDs(
        _ affectedSurfaces: [DisplayRuntimeAffectedSurface],
        snapshot: DisplayRuntimeSnapshot
    ) -> Bool {
        guard !affectedSurfaces.isEmpty else { return false }
        let visibleDisplayIDs = Set(snapshot.catalog.loadedDisplays.map(\.displayID))
        return affectedSurfaces.allSatisfy { affectedSurface in
            guard let surface = snapshot.surfaces.first(where: { $0.identity == affectedSurface.identity }),
                  let displayID = surface.currentDisplayID,
                  surface.managedVirtualDisplay?.isRunning != false
            else {
                return false
            }
            return visibleDisplayIDs.contains(displayID)
        }
    }
}
