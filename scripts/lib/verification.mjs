// Keep only release-critical behavior here. Framework discovery owns ordinary methods.
export const stability = [
    "VoidDisplayCaptureTests.DisplayCaptureStreamActivityTests/stabilityRepeatedDemandChurnLeavesStreamInactive()",
    "VoidDisplaySharingTests.RelaySessionHubTests/stabilityRepeatedClientChurnReleasesDemandAndPublishers()",
    "VoidDisplaySharingTests.ScreenEncoderFrameQueueTests/stabilityRepeatedBackpressureAndRestartDrainsEveryGeneration()",
    "VoidDisplayRuntimeTests.DisplayRuntimeLeaseReclamationTests/successivePreviewAndSharingCyclesKeepRuntimeStorageBounded()"
];

export const removalSuites = ["DisplayRuntimeRemovalTests", "DisplayRuntimeRemovalReadbackTests", "DisplayRuntimeRemovalRecoveryTests"];
export const removalCommand = "scripts/ci/unit.sh " + removalSuites.map(name => `--filter '${name}'`).join(" ");
export const behavior = {
    safeguards: [
        "VoidDisplayAppTests.DisplayWorkspaceMediaTests/suspendedStreamRechecksOwnershipOnEveryStart()",
        "VoidDisplayAppTests.DisplayWorkspaceMediaTests/acceptanceRejectsPhysicalAndReusedOutputsBeforePreviewOrSharing()",
        "DesktopAcceptanceTests.DesktopSessionTests/invalidTopologyCannotStart()",
        "DesktopAcceptanceTests.DesktopSessionTests/reusedIDAndAmbiguousSerialAreNotIdentity()",
        "DesktopAcceptanceTests.DesktopSessionTests/cancellationStillDrainsCleanup()",
        "DesktopAcceptanceTests.DesktopSessionTests/childExitsOnEveryAbnormalPath()",
        "DesktopAcceptanceTests.DesktopSessionTests/fileAbsenceAndFirstFailureSurviveCleanup()",
        "DesktopAcceptanceTests.CandidateIdentityTests/candidateDoesNotInheritReferenceObservations()",
        "DesktopAcceptanceTests.CandidateIdentityTests/rejectsOldActivationReplacedImageAndReusedPID()",
        "DesktopAcceptanceTests.DisplayJourneyTests/onlineOneAndTwoRequireCreateOnlyAndReassignment()",
        "DesktopAcceptanceTests.PlaybackProbeTests/oldQueuedFramesAndFrozenFrameDoNotProveProgress()",
        "VoidDisplayCGVirtualDisplayTests.VirtualDisplayProcessTests/partialReadyLineCannotEscapeTheExchangeDeadline()"
    ],
    configuration: [
        "VoidDisplayFoundationTests.PersistenceWriteGuardTests/onlyTheCurrentRunCanWriteItsOwnSubtree()",
        "VoidDisplayVirtualDisplayTests.VirtualDisplayConfigRepositoryTests/uiAppRejectsDanglingDailyAlias()",
        "VoidDisplayVirtualDisplayTests.VirtualDisplayConfigRepositoryTests/signedAcceptanceRejectsDanglingDailyAlias()",
        "VoidDisplayVirtualDisplayTests.VirtualDisplayConfigRepositoryTests/uiAppRejectsCrossRunSaveAndReset()",
        "VoidDisplayVirtualDisplayTests.VirtualDisplayConfigRepositoryTests/signedAcceptanceRejectsCrossRunSaveAndReset()",
        "VoidDisplayVirtualDisplayTests.VirtualDisplayConfigRepositoryTests/corruptFileRequiresAnExplicitReset()",
        "VoidDisplayVirtualDisplayTests.VirtualDisplayConfigRepositoryTests/unsupportedFileRemainsIntactAndInvalidReferencesCannotReplaceAValidFile()",
        "VoidDisplayVirtualDisplayTests.VirtualDisplayConfigRepositoryTests/interruptedEditPreservesPeerChangesAndReservesTheRecoverySerial()",
        "VoidDisplayVirtualDisplayTests.VirtualDisplayConfigRepositoryTests/recoveryWriteFailureDoesNotPublishOrOverwriteThePendingRecord()"
    ],
    external: [
        "VoidDisplayVirtualDisplayTests.ExternalHiDPICompanionTests/acknowledgedMirrorWithoutReadbackCannotCommit()",
        "VoidDisplayVirtualDisplayTests.ExternalHiDPICompanionTests/ambiguousReconnectAndLateTerminationCannotChangeOtherPanels()",
        "VoidDisplayFoundationTests.PhysicalDisplayConnectionsTests/duplicateAfterInitialConnectionCannotInheritTheOtherPanelsIdentity()",
        "VoidDisplayFoundationTests.PhysicalDisplayConnectionsTests/connectionSurvivesRefreshButNotDisconnectOrReplacement()",
        "VoidDisplayFoundationTests.PhysicalDisplayConnectionsTests/duplicateAndAbsentSerialNumbersDoNotYieldPreferenceKeys()",
        "VoidDisplayVirtualDisplayTests.ExternalHiDPICompanionTests/enableReplaceScaleAndDisableManageOnlyCompanionHosts()",
        "VoidDisplayVirtualDisplayTests.ExternalHiDPICompanionTests/unplugDuringHostCreationDiscardsStaleCompletionEvenWhenIDReused()",
        "VoidDisplayVirtualDisplayTests.ExternalHiDPICompanionTests/rejectedMirrorKeepsWorkingScaleAndProfile()",
        "VoidDisplayVirtualDisplayTests.ExternalHiDPICompanionTests/reconnectUsesFingerprintWithNewDisplayIDAndHonorsOptOut()",
        "VoidDisplayRuntimeTests.DisplayRuntimeEnhancementSessionTests/matchingMirrorNumberCannotTransferOwnershipToReplacementConnection()"
    ],
    removal: [
        "VoidDisplayRuntimeTests.DisplayRuntimeRemovalTests/terminationDismissesPendingConfirmationWithoutDestroyingHost()",
        "VoidDisplayRuntimeTests.DisplayRuntimeRemovalRecoveryTests/rejectedPrimaryRollbackRecordsActualUnrestoredState()",
        "VoidDisplayRuntimeTests.DisplayRuntimeRemovalReadbackTests/removalWaitsForDelayedDisconnectionWithCapturePermission()",
        "VoidDisplayRuntimeTests.DisplayRuntimeRemovalReadbackTests/removalWaitsForDelayedDisconnectionWithoutCapturePermission()"
    ],
    display: [
        "VoidDisplayCGVirtualDisplayTests.VirtualDisplayProcessTests/lateHostExitAfterTeardownTimeoutStillRequiresNativeReadback()",
        "VoidDisplayCGVirtualDisplayTests.VirtualDisplayProcessTests/failedCreationBlocksNextCreateBeforeHostTermination()",
        "VoidDisplayRuntimeTests.DisplayRuntimeQueueTests/disableEnableDisableKeepsAllThreeIntentsInOrder()",
        "VoidDisplayRuntimeTests.DisplayRuntimeSafetyNetTests/headlessLockoutCountsOnlyRunningUserDisplays()",
        "VoidDisplayRuntimeTests.DisplayRuntimePrimaryTests/primarySelectionRunsAfterPendingEnableAndRecordsRollbackReadback()",
        "VoidDisplayRuntimeTests.DisplayRuntimeRebuildTransactionTests/commandFailureCompensatesExistingPreviewLease()"
    ],
    media: [
        "VoidDisplaySharingTests.WebRTCSessionSupportTests/publisherSDROfferRetainsHEVCMainLevel6()",
        "VoidDisplaySharingTests.WebRTCSessionSupportTests/publisherHDROfferRetainsHEVCMainLevel6()",
        "VoidDisplaySharingTests.WebServerSocketIntegrationTests/occupiedCandidateIsSkippedAndReplacementReallyListens()",
        "VoidDisplaySharingTests.WebServerSocketIntegrationTests/revokingOneShareOnLiveListenerLeavesSecondPageUsable()",
        "VoidDisplaySharingTests.RelaySessionHubTests/staleViewerOfferCleansRelayViewerAndDoesNotSendAnswer()",
        "VoidDisplaySharingTests.DisplaySharingCoordinatorTests/shareAccessCapabilityRotatesOnRestartAndStopsAuthorizingImmediately()",
        "VoidDisplaySharingTests.ScreenEncoderFrameQueueTests/stopClearsPendingAndRestartRejectsOldCallbacks()"
    ],
    stability
};
export const core = Object.values(behavior).flat();
export const desktopSafety = [...behavior.safeguards, ...behavior.configuration];
export const integration = [
    "tap/only a fresh frame starts streaming and sampling after a track change on a live peer",
    "tap/source replacement ignores pending reports and retired timer callbacks even on the same peer",
    "tap/deriveBrowserStatsSample computes bitrate and decoded frame rate",
    "go/voiddisplay-relay/cmd/voiddisplay-relay",
    "go/voiddisplay-relay/internal/relay",
    "go/voiddisplay-relay/internal/relay/TestLateViewerOfferCannotCloseReplacement/same_room",
    "go/voiddisplay-relay/internal/relay/TestLateViewerOfferCannotCloseReplacement/recreated_room",
    "go/voiddisplay-relay/internal/relay/TestLateViewerOfferCannotCloseReplacement",
    "tap/runtime retry button reconnects exactly once after a dropped connection",
    "go/voiddisplay-relay/internal/relay/TestFailedOfferRetrySurvivesRetiredPeer",
    "go/voiddisplay-relay/internal/relay/TestRoomConcurrentRemoveAndForwardDoesNotRace",
    "go/voiddisplay-relay/internal/relay/TestRecreatedRoomIgnoresPreviousPublisherDelete"
];
export const hardware = [
    "DisplayQualityBenchmarkTests.ScreenEncoderHardwareTests/canonicalHDRSurvivesScaledMain10RoundTrip()",
    "DisplayQualityBenchmarkTests.ScreenEncoderHardwareTests/failedRestartReleasesScalingScratch()",
    "DisplayQualityBenchmarkTests.ScreenEncoderHardwareTests/callbackCanReadDiagnosticsStopAndRestartWithoutDeadlock()",
    "DisplayQualityBenchmarkTests.ScreenEncoderHardwareTests/scalingScratchTracksHighWaterAndResetsAcrossSessions()",
    "DisplayQualityBenchmarkTests.ScreenEncoderHardwareTests/repeatedReleaseWithPendingWorkClearsEverySession()",
    "DisplayQualityBenchmarkTests.ScreenEncoderHardwareTests/lastInputRecoversWithOneSlot()",
    "DisplayQualityBenchmarkTests.ScreenEncoderHardwareTests/lastInputRecoversWithTwoSlots()",
    "DisplayQualityBenchmarkTests.ScreenEncoderHardwareTests/droppingLastOwnerWithNativeCallbacksInFlightDoesNotDeadlock()"
];
export const desktop = {
    single: ["process_verified", "display_online", "trial_reverted", "trial_confirmed", "restart_restored"],
    dual: ["process_verified", "two_displays", "disabled", "enabled", "menu_target"],
    sharing: ["process_verified", "capture_preflight_granted", "two_displays", "local_preview", "two_live_routes", "preview_updates", "viewer_updates", "viewer_after_preview_close",
        "reopened_preview", "preview_after_disconnect", "second_viewer", "active_before_revoke", "active_viewer_detached", "revoked_404", "other_viewer_updates",
        "safari_canvas_verified", "listener_released"],
    media: ["process_verified", "capture_preflight_granted", "safari_canvas_verified", "media_pairs", "media_thresholds", "media_viewer", "listener_released"]
};

export function scope(paths) {
    const risks = {};
    let shared;
    for (const p of paths ?? ["unverified base"]) {
        if (/^(docs\/|UITests\/|Tests\/|README[^/]*$|LICENSE[^/]*$|AGENTS\.md$)/.test(p)) continue;
        if (/^Tools\/VoidDisplayRelay\/.*_test\.go$/.test(p)) continue;
        if (/^(scripts\/lib\/(release_evidence|release\.sh|release_binaries\.sh|architecture\.sh)|scripts\/ci\/(test_release|release_))/.test(p)) {
            risks.release ??= p;
        } else if (/^(scripts\/(ci|lib)\/|scripts\/dev\/(validate|accept_candidate)\.)/.test(p)) continue;
        else if (/^(scripts\/release\/|\.github\/workflows\/release\.yml|scripts\/ci\/release_)/.test(p)) {
            risks.release ??= p;
        } else if (/^Sources\/VoidDisplay(Capture|Sharing)|^Tools\/VoidDisplayRelay/.test(p)) {
            risks.media ??= p;
        } else if (/^Sources\/VoidDisplay(VirtualDisplay|CGVirtualDisplay|Runtime)/.test(p)) {
            risks.display ??= p;
            if (/Media|Capture|Sharing|Consumer|Lease/.test(p)) risks.media ??= p;
        } else {
            shared ??= p;
        }
    }
    if (shared) for (const group of ["display","media","release"]) risks[group] ??= shared;
    return risks;
}

// Compare reachability, not tag spelling or publication date; merges can have incomparable bases.
export function selectBase(target, releases, ancestor, requested) {
    const eligible = releases.filter(r => r.published_at && !r.prerelease && !r.draft && r.public === true &&
        r.commit && r.commit !== target && ancestor(r.commit, target));
    const latest = eligible.filter(a => !eligible.some(b => a.commit !== b.commit && ancestor(a.commit, b.commit)));
    if (new Set(latest.map(r => r.commit)).size !== 1) {
        return {base:null, reason: latest.length ? "ambiguous_history" : "unverified_base"};
    }
    const match = requested ? eligible.find(r => (r.tag_name === requested || r.commit === requested) &&
        ancestor(r.commit, latest[0].commit)) : latest[0];
    return match ? {base:match.commit, tag:match.tag_name, reason: requested ? "explicit_ancestor" : "nearest_release"}
        : {base:null, reason:"invalid_explicit_base"};
}

export function reconcile(expected, observed, fingerprint) {
    const seen = new Set();
    const errors = [];
    for (const item of observed) {
        if (!item.id || !item.status || (fingerprint && item.fingerprint !== fingerprint)) {
            errors.push({id:item.id, reason:"invalid_input"});
            continue;
        }
        if (seen.has(item.id)) errors.push({id:item.id, reason:"duplicate"});
        seen.add(item.id);
        if (item.status !== "passed") errors.push({id:item.id, reason:item.status});
    }
    for (const id of expected) if (!seen.has(id)) errors.push({id,reason:"missing"});
    return errors;
}

export function attemptVerdict(attempts) {
    const first = attempts.find(item => item?.status !== "passed");
    const unresolved = attempts.find(item => item?.status !== "passed" &&
        !(item?.status === "environment_blocked" && item.entered === false && item.resolved === true));
    return {first, passed: !unresolved && attempts.at(-1)?.status === "passed"};
}
