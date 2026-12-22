import AppKit
import SwiftUI
import Testing
import VoidDisplayTestingSupport
import VoidDisplayDesignSystem
@testable import VoidDisplayInterface

@MainActor
struct StudioReplacementTests {
    @Test func railNavigationStopsAtTheEndsAndIgnoresStaleSelections() throws {
        let items = InMemoryDisplaySource(.triple).presentation.items
        let first = try #require(items.first)
        let last = try #require(items.last)
        #expect(StudioSwitcherRailView.neighbor(of: first.id, in: items, forward: true) == items[1].id)
        #expect(StudioSwitcherRailView.neighbor(of: last.id, in: items, forward: false) == items[1].id)
        #expect(StudioSwitcherRailView.neighbor(of: first.id, in: items, forward: false) == nil)
        #expect(StudioSwitcherRailView.neighbor(of: last.id, in: items, forward: true) == nil)
        #expect(StudioSwitcherRailView.neighbor(of: "removed", in: items, forward: true) == nil)
    }

    @Test func summaryOnlyRevealsTheHostAndPort() {
        let location = StudioDeckView.shareLocation("http://192.0.2.1:8089/display/301/private-link?key=example")
        #expect(location == "192.0.2.1:8089/…")
        #expect(StudioDeckView.shareLocation("https://display.invalid/display/301/example") == "display.invalid/…")
        #expect(StudioDeckView.shareLocation("private-link") == String(localized: "Web Sharing"))
    }

    @Test func presetTracksTheViewingPanelAcrossRotationAndManualWorkspaceEdits() {
        var draft = StudioCreateDraft()
        let presetID = draft.presetID
        draft.transpose()
        #expect(draft.selectedPresetID == presetID)
        draft.width = 750
        draft.height = 1200
        #expect(draft.selectedPresetID == presetID)
        draft.rendering.targetPixels?.width = 1080
        #expect(draft.selectedPresetID == "custom")
        draft.applyPreset(StudioDevicePreset.all[1])
        #expect(draft.selectedPresetID == StudioDevicePreset.all[1].id)
        #expect(draft.width < draft.height)
        draft.inches = 18
        #expect(draft.selectedPresetID == "custom")
    }

    @Test func keyboardAndCompactPowerActionsRequestTheSameOperationBeforeAnyDecision() async throws {
        let source = InMemoryDisplaySource(.single)
        let row = try #require(source.presentation.items.first)
        let requested = DisplayIntent.setRunning(row.reference, enabled: false)
        let warning = InMemoryDisplaySource(.removal).presentation
        let removal = try #require(warning.removal)
        #expect(row.kind.virtualConfigID == removal.configID)

        source.nextOutcome = .init(.awaitingConfirmation)
        source.nextPresentation = warning
        let studio = StudioWindowContent(source: source, snapshot: source.presentation)
        let result = studio.inspectKey(" ", items: source.presentation.items, selected: row)
        #expect(result == .handled)
        await waitForRequests(1, source: source)
        #expect(source.requests == [.init(intent: requested, origin: .studio)])
        #expect(source.presentation.removal == removal)
        #expect(source.presentation.items.first?.isEnabled == true)

        let compact = CompactDisplayList(source: source)
        source.nextOutcome = .init(.cancelled)
        source.nextPresentation = InMemoryDisplaySource(.single).presentation
        compact.submit(.resolveRemoval(removal.id, allow: false))
        await waitForRequests(2, source: source)
        #expect(source.presentation.removal == nil)
        #expect(source.presentation.items.first?.isEnabled == true)

        source.nextOutcome = .init(.awaitingConfirmation)
        source.nextPresentation = warning
        compact.submit(try #require(row.powerIntent))
        await waitForRequests(3, source: source)
        #expect(source.requests.last == .init(intent: requested, origin: .compact))
        #expect(source.presentation.removal == removal)
        source.nextOutcome = .init(.cancelled)
        source.nextPresentation = InMemoryDisplaySource(.single).presentation
        studio.submit(.resolveRemoval(removal.id, allow: false))
        await waitForRequests(4, source: source)
        #expect(source.requests.map(\.intent) == [
            requested, .resolveRemoval(removal.id, allow: false),
            requested, .resolveRemoval(removal.id, allow: false)
        ])
        #expect(source.presentation.items.first?.isEnabled == true)
        #expect(source.presentation.removal == nil)
    }

    @Test func switchingLayoutsAndThemesPreservesTrialSharingAndPreviewWithoutReplayingActions() async throws {
        let source = InMemoryDisplaySource(.sharing)
        let row = try #require(source.presentation.items.first)
        #expect(row.isSharing && row.isPreviewing)
        #expect(source.shareAddress(for: row.reference) != nil)
        let trial = DisplayTrial(
            id: UUID(), target: row.reference.target, phase: .awaitingTrial, remainingSeconds: 12, totalSeconds: 15
        )
        source.presentation.trial = trial
        let before = source.presentation
        let host = NSHostingView(rootView: AnyView(StudioWindowView(source: source)))
        host.setFrameSize(NSSize(width: 580, height: 640))
        host.layoutSubtreeIfNeeded()
        var theme = DisplayTheme()
        theme.light.accent = .indigo
        host.rootView = AnyView(CompactDisplayList(source: source).environment(\.displayTheme, theme))
        host.layoutSubtreeIfNeeded()
        host.rootView = AnyView(StudioWindowView(source: source).environment(\.displayTheme, theme))
        host.layoutSubtreeIfNeeded()
        #expect(source.requests.isEmpty)
        #expect(source.presentation == before)

        var terminal = before
        terminal.trial = nil
        source.nextPresentation = terminal
        source.nextOutcome = .init(.restored)
        CompactDisplayList(source: source).submit(.decideTrial(trial.id, keep: false))
        await waitForRequests(1, source: source)
        #expect(source.requests == [.init(intent: .decideTrial(trial.id, keep: false), origin: .compact)])
        #expect(source.presentation == terminal)
        #expect(source.presentation.items.first?.isSharing == true)
        #expect(source.presentation.items.first?.isPreviewing == true)
    }

    @Test func sameSizeDisplayShortcutsAddressTheirOwnReferenceAndExplicitStartOrStop() async throws {
        let source = InMemoryDisplaySource(.triple)
        let items = source.presentation.items
        let a = try #require(items.first { $0.name == "R14A" })
        let b = try #require(items.first { $0.name == "R14B" })
        #expect(a.logicalResolutionText == b.logicalResolutionText)
        #expect(a.reference != b.reference)
        #expect(b.virtualConfig?.restoreOnLogin == false)
        #expect(b.powerIntent == .setRunning(b.reference, enabled: false))
        let studio = StudioWindowContent(source: source, snapshot: source.presentation)
        #expect(studio.inspectKey("p", items: items, selected: b) == .handled)
        await waitForRequests(1, source: source)
        #expect(studio.inspectKey("s", items: items, selected: a) == .handled)
        await waitForRequests(2, source: source)
        #expect(source.requests.map(\.intent) == [
            .preview(b.reference, enabled: true), .share(a.reference, enabled: true)
        ])

        source.presentation = InMemoryDisplaySource(.sharing).presentation
        let sharing = try #require(source.presentation.items.first)
        #expect(studio.inspectKey("s", items: source.presentation.items, selected: sharing) == .handled)
        await waitForRequests(3, source: source)
        #expect(source.requests.last?.intent == .share(sharing.reference, enabled: false))
    }

    @Test func permissionRetryReceivedWhileEditingIsRoutedWhenTheDraftCloses() async throws {
        let source = InMemoryDisplaySource(.triple)
        let first = try #require(source.presentation.items.first?.virtualConfig)
        let second = try #require(source.presentation.items.first { $0.name == "R14A" })
        let editor = StudioWindowMode.edit(StudioEditSession(config: first))
        let pending = DisplayRetry(id: UUID(), itemID: second.id)
        var denied = source.presentation
        denied.retry = pending
        source.nextPresentation = denied
        source.nextOutcome = .init(.needsPermission)
        let preview = DisplayIntent.preview(second.reference, enabled: true)
        await source.perform(preview, from: .menuBar)
        #expect(editor.visibleRetry(in: source.presentation) == nil)
        #expect(StudioWindowMode.create.visibleRetry(in: source.presentation) == nil)
        let retry = try #require(StudioWindowMode.inspect.visibleRetry(in: source.presentation))
        #expect(retry == pending)
        #expect(source.requests == [.init(intent: preview, origin: .menuBar)])
        StudioWindowContent(source: source, snapshot: source.presentation).deckActions(retry: retry).onRecheckPermission()
        await waitForRequests(2, source: source)
        #expect(source.requests.last == .init(intent: .retry(pending.id), origin: .studio))
        source.presentation.items.removeAll { $0.id == second.id }
        #expect(StudioWindowMode.inspect.visibleRetry(in: source.presentation) == nil)
    }

    @Test func inactivePhysicalOutputCannotStartSharingButCanStillRevokeAnExistingShare() async throws {
        let source = InMemoryDisplaySource(.reconnected)
        let studio = StudioWindowContent(source: source, snapshot: source.presentation)
        let panel = try #require(source.presentation.items.first { $0.name == "P27" })
        let offlineVirtual = try #require(source.presentation.items.first { $0.name == "R27" })
        #expect(!offlineVirtual.isEnabled)
        #expect(offlineVirtual.shareIntent == .share(offlineVirtual.reference, enabled: true))
        #expect(panel.hasCompanion)
        #expect(panel.shareIntent == .share(panel.reference, enabled: true))

        let target = DisplayTarget.physical(UUID())
        func inactivePanel(sharing: Bool) -> DisplayItem {
            DisplayItem(
                id: "built-in", kind: .builtInRetina, hardwareFormFactor: .macBookBuiltIn,
                name: "Built-in", logicalWidth: 1440, logicalHeight: 900, pixelWidth: 2880, pixelHeight: 1800,
                refreshRateHz: nil, isEnabled: false, primary: .init(target: target),
                isSharing: sharing, viewerCount: 0
            )
        }
        let inactive = inactivePanel(sharing: false)
        #expect(inactive.shareIntent == nil)
        #expect(studio.inspectKey("s", items: [inactive], selected: inactive) == .ignored)
        #expect(source.requests.isEmpty)
        let sharing = inactivePanel(sharing: true)
        #expect(studio.inspectKey("s", items: [sharing], selected: sharing) == .handled)
        await waitForRequests(1, source: source)
        #expect(source.requests == [.init(intent: .share(sharing.reference, enabled: false), origin: .studio)])
    }

    @Test func externalPanelInfoKeepsWorkspaceRenderingAndPanelPixelsSeparate() throws {
        let source = InMemoryDisplaySource(.reconnected)
        let panel = try #require(source.presentation.items.first { $0.kind == .externalEnhanceable })
        #expect(panel.powerIntent == .disableEnhancement(panel.reference))
        #expect(panel.measurementDescription.contains("1920 × 1080"))
        #expect(panel.measurementDescription.contains("3840 × 2160"))
        #expect(panel.measurementDescription.contains("2560 × 1440"))
        #expect(source.requests.isEmpty)
    }

    @Test func trialNamesTheAffectedDisplayRegardlessOfListOrder() throws {
        let source = InMemoryDisplaySource(.trial)
        let trial = try #require(source.presentation.trial)
        #expect(source.presentation.items.first?.reference.target != trial.target)
        #expect(source.presentation.trialDisplayName == "R14B")
        source.presentation.items.reverse()
        #expect(source.presentation.trialDisplayName == "R14B")
        source.presentation.items.removeAll { $0.reference.target == trial.target }
        #expect(source.presentation.trialDisplayName == nil)
        #expect(source.requests.isEmpty)
    }

    @Test func correctingUnknownSizeOnlyRequestsAChangeForTheSelectedConnection() async throws {
        let source = InMemoryDisplaySource(.empty)
        let id = UUID()
        let panel = DisplayItem(
            id: "P", kind: .externalEnhanceable, hardwareFormFactor: .externalMonitor,
            name: "P", logicalWidth: 1920, logicalHeight: 1080, pixelWidth: 1920, pixelHeight: 1080,
            refreshRateHz: 60, isEnabled: true, primary: .init(target: .physical(id)), viewerCount: 0,
            unavailableReason: "Unknown", canCorrectPhysicalSize: true
        )
        source.presentation.items = [panel]
        let studio = StudioWindowContent(source: source, snapshot: source.presentation)
        let locale = Locale(identifier: "zh-Hans-CN")
        #expect(panel.inchesText == "—")
        #expect(panel.needsPhysicalSize)
        #expect(panel.panelResolutionText == "—")
        #expect(panel.logicalResolutionText == "1920 × 1080")
        #expect(panel.renderedResolutionText == "1920 × 1080")
        #expect(panel.powerIntent == nil)
        #expect(studio.inspectKey(" ", items: [panel], selected: panel) == .ignored)
        #expect(panel.sizeCorrectionIntent("", locale: locale) == nil)
        #expect(panel.sizeCorrectionIntent("abc", locale: locale) == nil)
        #expect(source.requests.isEmpty)
        studio.submit(try #require(panel.sizeCorrectionIntent("13.3", locale: locale)))
        await waitForRequests(1, source: source)
        let expected = DisplayIntent.setPhysicalSize(.init(target: .physical(id), generation: nil), diagonalInches: 13.3)
        #expect(source.requests == [.init(intent: expected, origin: .studio)])
        #expect(source.presentation.items.first?.diagonalInches == nil)
    }

    @Test func currentScaleRequiresAReadbackEvenWhenWorkspaceMatchesAPreference() throws {
        let source = InMemoryDisplaySource(.reconnected)
        let active = try #require(source.presentation.items.first { $0.kind == .externalEnhanceable })
        let preferred = try #require(active.preferredScale)
        #expect(active.isCurrentScale(preferred))
        #expect(!active.needsPhysicalSize)
        #expect(active.sizeCorrectionIntent("13", locale: .current) == nil)
        let unknown = DisplayItem(
            id: "P", kind: .externalEnhanceable, hardwareFormFactor: .externalMonitor,
            name: "P", logicalWidth: preferred.logicalWidth, logicalHeight: preferred.logicalHeight,
            pixelWidth: preferred.backingPixelWidth, pixelHeight: preferred.backingPixelHeight,
            refreshRateHz: nil, isEnabled: true,
            primary: .init(target: .physical(UUID())), viewerCount: 0, hasCompanion: true
        )
        #expect(unknown.specSummaryText.hasSuffix("—"))
        #expect(!unknown.isCurrentScale(preferred))
        #expect(!unknown.isEnhancementVerified)
        #expect(unknown.enhancementStatus == String(localized: "Unverified"))
        #expect(unknown.powerIntent == .disableEnhancement(unknown.reference))

        let native = DisplayItem(
            id: "N", kind: .externalEnhanceable, hardwareFormFactor: .externalMonitor,
            name: "N", logicalWidth: preferred.logicalWidth, logicalHeight: preferred.logicalHeight,
            pixelWidth: preferred.backingPixelWidth, pixelHeight: preferred.backingPixelHeight,
            refreshRateHz: 59.94, isHiDPI: true, isEnabled: true,
            primary: .init(target: .physical(UUID())), viewerCount: 0, scales: [preferred],
            currentMode: active.currentMode, preferredScale: preferred
        )
        #expect(native.specSummaryText.contains(59.94.formatted()))
        #expect(native.enhancementStatus == String(localized: "Off"))
        #expect(!native.isCurrentScale(preferred))
        #expect(native.powerIntent == .enhance(native.reference, preferred))
        #expect(source.requests.isEmpty)
    }

    @Test func runningDisplayWithNoModeReadbackKeepsRegisteredOptionsButCannotSwitch() throws {
        let row = try #require(InMemoryDisplaySource(.single).presentation.items.first)
        let current = try #require(row.currentMode)
        let alternate = DisplayMode(width: 1200, height: 750, refreshRate: 60, enableHiDPI: true)
        let item = DisplayItem(
            id: row.id, kind: row.kind, hardwareFormFactor: row.hardwareFormFactor, name: row.name,
            logicalWidth: current.width, logicalHeight: current.height,
            pixelWidth: row.pixelWidth, pixelHeight: row.pixelHeight, refreshRateHz: nil,
            isEnabled: true, primary: row.primary, viewerCount: 0,
            generation: row.generation, currentMode: nil, registeredModes: [current, alternate]
        )
        #expect(!row.isModeUnverified)
        #expect(item.isModeUnverified)
        #expect(item.specSummaryText == String(localized: "Unverified"))
        #expect(item.hasMultipleRegisteredModes)
        #expect(item.modeChange(for: current) == nil)
        #expect(item.modeChange(for: alternate) == nil)
        #expect(item.powerIntent == .setRunning(item.reference, enabled: false))
    }

    private func waitForRequests(_ count: Int, source: InMemoryDisplaySource) async {
        #expect(await waitUntil { source.requests.count >= count })
        #expect(source.requests.count == count)
    }
}
