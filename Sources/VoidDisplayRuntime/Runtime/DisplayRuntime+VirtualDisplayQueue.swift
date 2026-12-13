import Foundation

nonisolated struct ActiveVirtualDisplayTransactionKey: Hashable {
    let kind: DisplayRuntimeTransactionKind
    let configID: UUID
    let host: DisplayRuntimeHostIdentity?
}

nonisolated struct ActiveVirtualDisplayCoalescibleTail: Sendable {
    let key: ActiveVirtualDisplayTransactionKey
    let transactionID: DisplayRuntimeTransactionID
    let task: Task<DisplayRuntimeVirtualDisplayRebuildTransactionResult, Error>
}

nonisolated struct ActiveVirtualDisplayTransactionContext: Sendable {
    let transactionID: DisplayRuntimeTransactionID
    let kind: DisplayRuntimeTransactionKind
    let configID: UUID
    let source: DisplayRuntimeTransactionSource
}

@MainActor
extension DisplayRuntime {
    func enqueueVirtualDisplayTransaction(
        kind: DisplayRuntimeTransactionKind,
        configID: UUID,
        source: DisplayRuntimeTransactionSource,
        host: DisplayRuntimeHostIdentity? = nil,
        execute: @escaping @MainActor (ActiveVirtualDisplayTransactionContext) async throws -> DisplayRuntimeVirtualDisplayRebuildTransactionResult
    ) async throws -> DisplayRuntimeVirtualDisplayRebuildTransactionResult {
        let key = ActiveVirtualDisplayTransactionKey(kind: kind, configID: configID, host: host)
        if let coalescibleTail = coalescibleVirtualDisplayTransactionTail,
           coalescibleTail.key == key {
            incrementCoalescedRequestCount(transactionID: coalescibleTail.transactionID)
            await observabilityRecorder?.refreshSnapshot(reason: .displayRuntimeTransactionChanged)
            return try await coalescibleTail.task.value
        }
        let context = ActiveVirtualDisplayTransactionContext(
            transactionID: DisplayRuntimeTransactionID(),
            kind: kind,
            configID: configID,
            source: source
        )
        let task = scheduleVirtualDisplayTransaction(trace: makeInitialTrace(for: context)) {
            defer {
                if self.coalescibleVirtualDisplayTransactionTail?.transactionID == context.transactionID {
                    self.coalescibleVirtualDisplayTransactionTail = nil
                }
            }
            return try await execute(context)
        }
        coalescibleVirtualDisplayTransactionTail = ActiveVirtualDisplayCoalescibleTail(
            key: key,
            transactionID: context.transactionID,
            task: task
        )
        await observabilityRecorder?.refreshSnapshot(reason: .displayRuntimeTransactionChanged)

        return try await task.value
    }

    func enqueueUncoalescedVirtualDisplayEditTransaction(
        context: ActiveVirtualDisplayTransactionContext,
        saveGate: DisplayRuntimeAsyncGate<DisplayRuntimeVirtualDisplayEditRebuildSaveGateResult>,
        execute: @escaping @MainActor () async -> DisplayRuntimeVirtualDisplayRebuildTransactionResult
    ) async -> DisplayRuntimeVirtualDisplayEditRebuildTransactionHandle {
        let task = scheduleVirtualDisplayTransaction(
            trace: makeInitialTrace(for: context),
            onTermination: { saveGate.fail(CancellationError()) },
            execute: execute
        )
        await observabilityRecorder?.refreshSnapshot(reason: .displayRuntimeTransactionChanged)

        return DisplayRuntimeVirtualDisplayEditRebuildTransactionHandle(
            transactionID: context.transactionID,
            saveGate: saveGate,
            terminalTask: task
        )
    }

    func enqueueUncoalescedVirtualDisplayTransaction<Value: Sendable>(
        trace: DisplayRuntimeTransactionTrace,
        execute: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
        let task = scheduleVirtualDisplayTransaction(trace: trace, execute: execute)
        await observabilityRecorder?.refreshSnapshot(reason: .displayRuntimeTransactionChanged)
        return try await task.value
    }

    private func scheduleVirtualDisplayTransaction<Value: Sendable>(
        trace: DisplayRuntimeTransactionTrace,
        onTermination: (@MainActor () -> Void)? = nil,
        execute: @escaping @MainActor () async throws -> Value
    ) -> Task<Value, Error> {
        coalescibleVirtualDisplayTransactionTail = nil
        setActiveTrace(trace)
        let previousTail = virtualDisplayTransactionQueueTail
        let task = Task { @MainActor in
            await previousTail?.value
            if self.isTerminating {
                onTermination?()
                if self.coalescibleVirtualDisplayTransactionTail?.transactionID == trace.id {
                    self.coalescibleVirtualDisplayTransactionTail = nil
                }
                _ = await self.finalizeTransaction(
                    transactionID: trace.id, kind: trace.kind, status: .cancelled, phase: .cancelled,
                    failure: nil, virtualDisplayCommandSucceeded: false, postSnapshot: self.makeSnapshot()
                )
                throw CancellationError()
            }
            return try await execute()
        }
        virtualDisplayTransactionQueueTail = Task { @MainActor in
            _ = await task.result
        }
        return task
    }
}
