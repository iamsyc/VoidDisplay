import SwiftUI
import VoidDisplayDesignSystem

enum StudioWindowMode: Equatable {
    case inspect
    case create
    case edit(StudioEditSession)

    func visibleRetry(in snapshot: DisplayPresentation) -> DisplayRetry? {
        guard self == .inspect, let retry = snapshot.retry,
              snapshot.items.contains(where: { $0.id == retry.itemID }) else { return nil }
        return retry
    }
}

// A disappearing form may still read its binding during the last SwiftUI layout pass.
@MainActor
@Observable
final class StudioEditSession: Equatable {
    var draft: StudioEditDraft

    init(config: DisplayConfiguration) {
        draft = StudioEditDraft(config: config)
    }

    nonisolated static func == (lhs: StudioEditSession, rhs: StudioEditSession) -> Bool { lhs === rhs }
}

@MainActor
package struct StudioWindowView: View {
    let source: any DisplayInterfaceSource

    package init(source: any DisplayInterfaceSource) {
        self.source = source
    }

    // Only observed model changes should rebuild the runtime presentation. Selection,
    // editor keystrokes and transient feedback belong to the content below.
    package var body: some View {
        StudioWindowContent(source: source, snapshot: source.presentation)
    }
}

@MainActor
struct StudioWindowContent: View {
    @Environment(\.displayTheme) private var theme
    @Environment(\.displayDraftEvaluator) private var evaluator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @FocusState var stageHasFocus: Bool

    let source: any DisplayInterfaceSource
    let snapshot: DisplayPresentation
    @State var selectedDisplayID: String?
    @State var mode: StudioWindowMode = .inspect
    @State var createDraft = StudioCreateDraft()
    @State var isCreating = false
    @State var isSavingEdit = false
    @State private var showResolutionPopover = false
    @State var focusBeamTrigger = 0
    @State var deleteCandidate: DisplayItem?
    @State var actionAlert: String?
    @State var toastMessage: String?

    var body: some View {
        let tokens = theme.palette(for: colorScheme)
        let items = snapshot.items
        let selectedItem = items.first { $0.id == selectedDisplayID } ?? items.first
        let retry = mode.visibleRetry(in: snapshot)
        let shouldShowPermissionStrip = retry.map { $0.itemID == selectedItem?.id } ?? snapshot.showsPermissionGuide
        let isProtected = snapshot.trial != nil || snapshot.removal != nil

        ZStack(alignment: .top) {
            Group {
                switch mode {
                case .inspect:
                    inspector(
                        item: selectedItem, tokens: tokens, retry: retry,
                        showPermissionStrip: shouldShowPermissionStrip
                    )
                case .create:
                    StudioCreateDeckView(
                        draft: $createDraft, state: evaluator.evaluate(createDraft),
                        isCreating: isCreating, onCancel: dismissEditor, onCreate: create
                    )
                case .edit(let session):
                    @Bindable var editor = session
                    StudioEditDeckView(
                        draft: $editor.draft, state: evaluator.evaluate(session.draft),
                        isRunning: items.contains { $0.kind.virtualConfigID == session.draft.configID && $0.isEnabled },
                        isSaving: isSavingEdit, onCancel: dismissEditor, onSave: save
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(tokens.windowVeil)
            .disabled(isProtected || isCreating || isSavingEdit)

            if let toastMessage, !isProtected {
                Text(toastMessage)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(tokens.inkPrimary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7.5)
                    .studioGlassSurface(
                        in: Capsule(),
                        variant: .regular,
                        tint: nil,
                        interactive: false,
                        fallbackFill: tokens.railThumbFill,
                        strokeColor: tokens.railThumbStroke,
                        specularHighlight: tokens.tileSpecularHighlight
                    )
                    .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
                    .padding(.top, 10)
                    .allowsHitTesting(false)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .task(id: toastMessage) {
                        do { try await Task.sleep(for: .seconds(2.4)) } catch { return }
                        self.toastMessage = nil
                    }
            }
        }
        .frame(minWidth: 560, idealWidth: 640, minHeight: 472)
        .studioWindowGlassBackdrop()
        .focusable()
        .focused($stageHasFocus)
        .focusEffectDisabled()
        .defaultFocus($stageHasFocus, true)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail_home")
        .toolbar {
            brandToolbarItem(tokens: tokens)
            actionToolbarGroup(
                tokens: tokens,
                hasDiagnosticAlert: snapshot.hasDiagnosticAlert,
                disabled: isProtected || isCreating || isSavingEdit
            )
        }
        .onAppear { stageHasFocus = true }
        .onChange(of: items.map(\.id), initial: true) { _, ids in
            if let selectedDisplayID, ids.contains(selectedDisplayID) { return }
            selectedDisplayID = ids.first
        }
        .onChange(of: retry, initial: true) { _, retry in
            if let retry { selectedDisplayID = retry.itemID }
        }
        .onChange(of: snapshot.trial?.id) { _, _ in
            if isSavingEdit, case .edit(let session) = mode,
               snapshot.trial?.target == .independent(session.draft.configID) {
                dismissEditor()
            }
        }
        .overlay {
            if let trial = snapshot.trial {
                StudioSafetyNetOverlayView(
                    state: trial, displayName: snapshot.trialDisplayName,
                    onKeep: { submit(.decideTrial(trial.id, keep: true)) },
                    onRevert: { submit(.decideTrial(trial.id, keep: false)) }
                )
            } else if let request = snapshot.removal {
                StudioRemovalWarning(
                    displayName: items.first { $0.kind.virtualConfigID == request.configID }?.name,
                    isDeletion: request.isDeletion
                ) { allow in
                    submit(.resolveRemoval(request.id, allow: allow))
                }
            }
        }
        .onKeyPress(phases: .down) { press in
            guard mode == .inspect, !isProtected, !showResolutionPopover,
                  deleteCandidate == nil, actionAlert == nil, !isCreating, !isSavingEdit,
                  press.modifiers.intersection([.command, .option, .control, .shift]).isEmpty else {
                return .ignored
            }
            if press.key == .leftArrow || press.key == .rightArrow {
                guard let neighbor = StudioSwitcherRailView.neighbor(
                    of: selectedItem?.id, in: items, forward: press.key == .rightArrow
                ) else { return .ignored }
                select(neighbor)
                return .handled
            }
            return inspectKey(press.characters.lowercased(), items: items, selected: selectedItem)
        }
        .confirmationDialog(
            String(localized: "Delete virtual display"),
            isPresented: Binding(
                get: { deleteCandidate != nil },
                set: { if !$0 { deleteCandidate = nil } }
            ),
            presenting: deleteCandidate
        ) { item in
            Button(String(localized: "Delete"), role: .destructive) {
                submit(.delete(item.reference))
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: { item in
            if let config = item.virtualConfig {
                Text(verbatim: "\(item.name) (SN #\(config.serialNum))")
            }
        }
        .alert(
            String(localized: "Display Change Failed"),
            isPresented: Binding(
                get: { actionAlert != nil },
                set: { if !$0 { actionAlert = nil } }
            )
        ) {
            Button(String(localized: "OK"), role: .cancel) {}
        } message: {
            Text(actionAlert ?? "")
        }
    }

    private func inspector(
        item: DisplayItem?, tokens: DisplayPalette, retry: DisplayRetry?, showPermissionStrip: Bool
    ) -> some View {
        let sharing = item.flatMap { $0.hasShareLink ? source.shareAddress(for: $0.reference) : nil }
        let hasDetails = item?.isSharing == true || showPermissionStrip || item?.needsPhysicalSize == true
            || snapshot.failureMessage != nil || item?.rebuildFailureMessage != nil || item?.unavailableReason != nil
        return GeometryReader { bounds in
            ScrollView {
                VStack(spacing: 0) {
                    VStack(spacing: 12) {
                        StudioHeroStageView(
                            source: source, selectedItem: item,
                            focusBeamTrigger: focusBeamTrigger,
                            compact: hasDetails && bounds.size.height < 535,
                            submit: submit
                        )
                        if item != nil {
                            StudioSwitcherRailView(
                                items: snapshot.items, selectedID: item?.id, onSelect: select,
                                onReorderVirtualDisplays: { submit(.reorder($0)) }
                            )
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        RadialGradient(
                            colors: [tokens.stageSpotCenter, tokens.stageSpotMid, tokens.stageSpotEdge],
                            center: UnitPoint(x: 0.5, y: 0.36),
                            startRadius: 10, endRadius: max(340, bounds.size.width * 0.6)
                        )
                    )
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(tokens.hairline).frame(height: 1)
                    }
                    StudioDeckView(
                        item: item, shareAddress: sharing, failureMessage: snapshot.failureMessage,
                        showPermissionStrip: showPermissionStrip,
                        protectsLastDisplay: snapshot.isHeadlessEnvironment && item?.isEnabled == true
                            && snapshot.items.count(where: { $0.isEnabled }) == 1,
                        actions: deckActions(retry: retry), showResolutionPopover: $showResolutionPopover
                    )
                    .frame(maxWidth: 760)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 18)
                }
                .frame(minHeight: bounds.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    @ToolbarContentBuilder
    private func brandToolbarItem(tokens: DisplayPalette) -> some ToolbarContent {
        let item = ToolbarItem(placement: .principal) {
            HStack(spacing: 6) {
                StudioBrandMark(size: 16)
                Text("VoidDisplay")
                    .font(.system(size: 13, weight: .semibold))
                    .tracking(-0.2)
                    .foregroundStyle(tokens.inkPrimary)
            }
        }
        if #available(macOS 26.0, *) {
            item.sharedBackgroundVisibility(.hidden)
        } else {
            item
        }
    }

    @ToolbarContentBuilder
    private func actionToolbarGroup(
        tokens: DisplayPalette,
        hasDiagnosticAlert: Bool,
        disabled: Bool
    ) -> some ToolbarContent {
        let group = ToolbarItemGroup(placement: .primaryAction) {
            StudioGlassContainer(spacing: 6) {
                HStack(spacing: 6) {
                    StudioCircleIconButton(
                        systemImage: "waveform.path.ecg",
                        tokens: tokens,
                        badgeColor: hasDiagnosticAlert ? tokens.warningAmber : nil,
                        size: 28
                    ) {
                        submit(.diagnostics)
                    }
                    .accessibilityLabel(Text("Runtime Diagnostics & Support"))
                    .help(String(localized: "Runtime Diagnostics & Support"))
                    .accessibilityIdentifier("studio_diagnostics_button")

                    StudioCircleIconButton(
                        systemImage: "gearshape",
                        tokens: tokens,
                        size: 28
                    ) {
                        submit(.settings)
                    }
                    .accessibilityLabel(Text("Global Settings"))
                    .help(String(localized: "Global Settings"))
                    .accessibilityIdentifier("home_sharing_settings_popover_button")

                    StudioCircleIconButton(
                        systemImage: "plus",
                        tokens: tokens,
                        isHighlighted: mode == .create,
                        size: 28
                    ) {
                        beginCreate()
                    }
                    .disabled(mode != .inspect)
                    .accessibilityLabel(Text("New Virtual Display"))
                    .help(String(localized: "New Virtual Display") + " (N)")
                    .accessibilityIdentifier("home_add_virtual_display_button")
                }
                .padding(.trailing, 8)
                .disabled(disabled)
            }
        }
        if #available(macOS 26.0, *) {
            group.sharedBackgroundVisibility(.hidden)
        } else {
            group
        }
    }
}

#Preview("Studio") {
    StudioWindowView(source: InMemoryDisplaySource(.triple))
        .frame(width: 600, height: 640)
}

#Preview("Studio · P27") {
    StudioWindowView(source: InMemoryDisplaySource(.reconnected))
        .frame(width: 580, height: 640)
        .preferredColorScheme(.dark)
}
