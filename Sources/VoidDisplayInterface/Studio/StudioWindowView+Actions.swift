import SwiftUI

extension StudioWindowView {
    func deckActions(retry: DisplayRetry?) -> StudioDeckActions {
        StudioDeckActions(
            submit: submit,
            onOpenFullEdit: { item in
                guard let config = item.virtualConfig else { return }
                mode = .edit(StudioEditSession(config: config))
            },
            onRequestDelete: { deleteCandidate = $0 },
            onOpenCreate: beginCreate,
            onRecheckPermission: {
                submit(retry.map { .retry($0.id) } ?? .recheckPermission)
            }
        )
    }

    func select(_ id: String) {
        if let retry = source.presentation.retry, retry.itemID != id {
            submit(.cancelRetry(retry.id))
        }
        selectedDisplayID = id
    }

    func inspectKey(_ key: String, items: [DisplayItem], selected: DisplayItem?) -> KeyPress.Result {
        if let digit = Int(key), (1 ... 5).contains(digit), items.indices.contains(digit - 1) {
            select(items[digit - 1].id)
            return .handled
        }
        if key == "n" {
            beginCreate()
            return .handled
        }
        guard let selected, !selected.isTransitionBusy else { return .ignored }
        switch key {
        case " ":
            guard let action = selected.powerIntent else { return .ignored }
            submit(action)
        case "p" where selected.kind.isVirtual && !selected.isPreviewStarting:
            submit(.preview(selected.reference, enabled: !selected.isPreviewing))
        case "s":
            guard let action = selected.shareIntent else { return .ignored }
            submit(action)
        default:
            return .ignored
        }
        return .handled
    }

    func beginCreate() {
        if let retry = source.presentation.retry { submit(.cancelRetry(retry.id)) }
        createDraft = StudioCreateDraft()
        mode = .create
    }

    func dismissEditor() {
        mode = .inspect
    }

    func create(enableImmediately: Bool) {
        guard !isCreating else { return }
        isCreating = true
        let draft = createDraft
        Task {
            defer { isCreating = false }
            let result = await source.perform(.create(draft, enableImmediately: enableImmediately), from: .studio)
            if result.saved || result.status == .saved || result.status == .applied {
                dismissEditor()
                if let id = result.configID {
                    selectedDisplayID = source.presentation.items.first { $0.kind.virtualConfigID == id }?.id
                }
            }
            present(result)
        }
    }

    func save(applyImmediately: Bool) {
        guard case .edit(let session) = mode, !isSavingEdit else { return }
        let draft = session.draft
        isSavingEdit = true
        Task {
            defer { isSavingEdit = false }
            let result = await source.perform(.edit(draft, applyImmediately: applyImmediately), from: .studio)
            if result.saved || [.applied, .saved, .restored].contains(result.status) {
                dismissEditor()
            }
            present(result)
        }
    }

    func submit(_ intent: DisplayIntent) {
        Task {
            let result = await source.perform(intent, from: .studio)
            present(result)
        }
    }

    private func present(_ result: DisplayOutcome) {
        switch result.status {
        case .applied, .saved, .restored:
            if result.status == .applied, result.configID != nil { focusBeamTrigger += 1 }
            if let message = result.message { toastMessage = message }
        case .failed, .recoveryFailed:
            actionAlert = result.message ?? String(localized: "Display Change Failed")
        case .needsPermission, .awaitingConfirmation, .cancelled:
            break
        }
    }
}
