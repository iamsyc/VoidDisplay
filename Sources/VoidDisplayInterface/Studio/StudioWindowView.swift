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
    @Environment(\.displayTheme) private var theme
    @Environment(\.displayDraftEvaluator) private var evaluator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var stageHasFocus: Bool

    let source: any DisplayInterfaceSource
    @State var selectedDisplayID: String?
    @State var mode: StudioWindowMode = .inspect
    @State var createDraft = StudioCreateDraft()
    @State var isCreating = false
    @State var isSavingEdit = false
    @State var focusBeamTrigger = 0
    @State var deleteCandidate: DisplayItem?
    @State var actionAlert: String?
    @State var toastMessage: String?

    package init(source: any DisplayInterfaceSource) {
        self.source = source
    }

    private var draftPreview: StudioDraftPreview? {
        switch mode {
        case .inspect: return nil
        case .create:
            return StudioDraftPreview(
                name: createDraft.name, inches: createDraft.inches,
                target: createDraft.rendering.targetPixels, evaluation: evaluator.evaluate(createDraft)
            )
        case .edit(let session):
            let draft = session.draft
            return StudioDraftPreview(
                name: draft.name, inches: draft.inches,
                target: draft.rendering.targetPixels, evaluation: evaluator.evaluate(draft)
            )
        }
    }

    package var body: some View {
        let preview = draftPreview
        let tokens = theme.palette(for: colorScheme)
        let snapshot = source.presentation
        let items = snapshot.items
        let selectedItem = items.first { $0.id == selectedDisplayID } ?? items.first
        let retry = mode.visibleRetry(in: snapshot)
        let shouldShowPermissionStrip = retry.map { $0.itemID == selectedItem?.id } ?? snapshot.showsPermissionGuide
        let isProtected = snapshot.trial != nil || snapshot.removal != nil

        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                // Upper Living Stage Well
                ZStack {
                    VStack(spacing: 14) {
                        StudioHeroStageView(
                            preview: preview,
                            selectedItem: selectedItem,
                            isHeadless: snapshot.isHeadlessEnvironment,
                            focusBeamTrigger: focusBeamTrigger
                        )

                        if mode == .inspect && !items.isEmpty {
                            StudioSwitcherRailView(
                                items: items,
                                selectedID: selectedItem?.id,
                                onSelect: select,
                                onReorderVirtualDisplays: { submit(.reorder($0)) }
                            )
                        }
                    }
                    .disabled(isProtected)
                    .padding(.horizontal, 24)
                    .padding(.top, 14)
                    .padding(.bottom, 18)

                    if let safetyNet = snapshot.trial {
                        StudioSafetyNetOverlayView(
                            state: safetyNet,
                            displayName: snapshot.trialDisplayName,
                            onKeep: { submit(.decideTrial(safetyNet.id, keep: true)) },
                            onRevert: { submit(.decideTrial(safetyNet.id, keep: false)) }
                        )
                    }
                }
                .background(
                    RadialGradient(
                        stops: [
                            .init(color: tokens.stageSpotCenter, location: 0.0),
                            .init(color: tokens.stageSpotMid, location: 0.64),
                            .init(color: tokens.stageSpotEdge, location: 1.0)
                        ],
                        center: UnitPoint(x: 0.5, y: 0.30),
                        startRadius: 10,
                        endRadius: 340
                    )
                )
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(tokens.hairline)
                        .frame(height: 1)
                }

                // Lower Sculptural Bento Deck / Inline Create / Inline Full Edit
                let lowerDeckContent = Group {
                    if let preview {
                        if case .edit(let session) = mode {
                            @Bindable var editor = session
                            let isRunning = items.contains { $0.kind.virtualConfigID == editor.draft.configID && $0.isEnabled }
                            StudioEditDeckView(
                                draft: $editor.draft,
                                state: preview.evaluation,
                                isRunning: isRunning,
                                isSaving: isSavingEdit,
                                onCancel: dismissEditor,
                                onSave: save
                            )
                        } else {
                            StudioCreateDeckView(
                                draft: $createDraft,
                                state: preview.evaluation,
                                isCreating: isCreating,
                                onCancel: { mode = .inspect },
                                onCreate: create
                            )
                        }
                    } else {
                        StudioDeckView(
                            item: selectedItem,
                            shareAddress: selectedItem.flatMap { $0.hasShareLink ? source.shareAddress(for: $0.reference) : nil },
                            failureMessage: snapshot.failureMessage,
                            showPermissionStrip: shouldShowPermissionStrip,
                            actions: deckActions(retry: retry)
                        )
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 18)
                .padding(.bottom, 20)

                ViewThatFits(in: .vertical) {
                    lowerDeckContent
                    ScrollView(.vertical, showsIndicators: false) {
                        lowerDeckContent
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .disabled(isProtected || isSavingEdit || isCreating)
            }
            .background(tokens.windowVeil)
            .disabled(snapshot.removal != nil && snapshot.trial == nil)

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
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .task(id: toastMessage) {
                        do { try await Task.sleep(for: .seconds(2.4)) } catch { return }
                        self.toastMessage = nil
                    }
            }
        }
        .frame(minWidth: 560, idealWidth: 600, minHeight: 472)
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
            if let request = snapshot.removal, snapshot.trial == nil {
                StudioRemovalWarning(
                    displayName: items.first { $0.kind.virtualConfigID == request.configID }?.name,
                    isDeletion: request.isDeletion
                ) { allow in
                    submit(.resolveRemoval(request.id, allow: allow))
                }
            }
        }
        .onKeyPress(.escape) {
            guard !isProtected, mode != .inspect, !isCreating, !isSavingEdit else { return .ignored }
            dismissEditor()
            return .handled
        }
        .onKeyPress { press in
            guard !isProtected, !isCreating, !isSavingEdit, mode == .inspect, press.modifiers.isEmpty else {
                return .ignored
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
                Text("\(item.name) (SN #\(config.serialNum))")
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
                    .help(String(localized: "Runtime Diagnostics & Support"))
                    .accessibilityIdentifier("studio_diagnostics_button")

                    StudioCircleIconButton(
                        systemImage: "gearshape",
                        tokens: tokens,
                        size: 28
                    ) {
                        submit(.settings)
                    }
                    .help(String(localized: "Global Settings"))
                    .accessibilityIdentifier("home_sharing_settings_popover_button")

                    StudioCircleIconButton(
                        systemImage: "plus",
                        tokens: tokens,
                        isHighlighted: mode == .create,
                        size: 28
                    ) {
                        if mode == .create {
                            mode = .inspect
                        } else {
                            beginCreate()
                        }
                    }
                    .help(String(localized: "New Virtual Display"))
                    .accessibilityIdentifier("home_add_virtual_display_button")
                }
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
