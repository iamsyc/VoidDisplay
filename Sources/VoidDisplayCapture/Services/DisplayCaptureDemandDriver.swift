import VoidDisplayFoundation
import Foundation

package actor DisplayCaptureDemandDriver {
    typealias ImmediateDemandApplier = @Sendable (DisplayCaptureDemandSnapshot) async throws -> Bool
    typealias ConfigurationApplier = @Sendable (DisplayCaptureConfiguration) async throws -> Bool
    typealias ConfigurationAppliedHandler = @Sendable (DisplayCaptureConfiguration) -> Void
    typealias ConfigurationFailureHandler = @Sendable (any Error) -> Void

    private let minimumDwellNanoseconds: UInt64
    private let clock: any Clock<Duration>
    private let currentTimeNanoseconds: @Sendable () -> UInt64
    private let applyImmediateDemandClosure: ImmediateDemandApplier
    private let applyConfigurationClosure: ConfigurationApplier
    private let onConfigurationApplied: ConfigurationAppliedHandler
    private let onConfigurationFailure: ConfigurationFailureHandler?
    private var configurationCoordinator: DisplayCaptureConfigurationCoordinatorState
    private var pendingConfigurationTask: Task<Void, Never>?
    private var activeApplyTask: Task<Void, Never>?
    private var isStopped = false

    #if DEBUG
    var hasConfigurationWork: Bool { pendingConfigurationTask != nil || activeApplyTask != nil }
    #endif

    init(
        initialConfiguration: DisplayCaptureConfiguration,
        initialDemand: DisplayCaptureDemandSnapshot,
        captureSizeContext: DisplayCaptureSizeContext = .defaultShared,
        minimumDwellNanoseconds: UInt64,
        clock: any Clock<Duration> = ContinuousClock(),
        currentTimeNanoseconds: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds },
        applyImmediateDemand: @escaping ImmediateDemandApplier,
        applyConfiguration: @escaping ConfigurationApplier,
        onConfigurationApplied: @escaping ConfigurationAppliedHandler = { _ in },
        onConfigurationFailure: ConfigurationFailureHandler? = nil
    ) {
        self.minimumDwellNanoseconds = minimumDwellNanoseconds
        self.clock = clock
        self.currentTimeNanoseconds = currentTimeNanoseconds
        self.applyImmediateDemandClosure = applyImmediateDemand
        self.applyConfigurationClosure = applyConfiguration
        self.onConfigurationApplied = onConfigurationApplied
        self.onConfigurationFailure = onConfigurationFailure
        self.configurationCoordinator = DisplayCaptureConfigurationCoordinatorState(
            committedConfiguration: initialConfiguration,
            demand: initialDemand,
            captureSizeContext: captureSizeContext
        )
    }

    func setDemand(_ demand: DisplayCaptureDemandSnapshot) async throws {
        guard !isStopped else { throw CancellationError() }
        _ = try await applyImmediateDemandClosure(demand)
        guard !isStopped else { throw CancellationError() }
        schedule(configurationCoordinator.updateDemand(
            demand,
            nowNs: currentTimeNanoseconds(),
            minimumDwellNanoseconds: minimumDwellNanoseconds
        ))
    }

    func stop() {
        isStopped = true
        pendingConfigurationTask?.cancel()
        pendingConfigurationTask = nil
        activeApplyTask?.cancel()
        activeApplyTask = nil
    }

    private func schedule(_ decision: DisplayCaptureConfigurationDecision) {
        pendingConfigurationTask?.cancel()
        pendingConfigurationTask = nil
        switch decision {
        case .noChange:
            break
        case .applyNow(let configuration):
            activeApplyTask = Task { await self.apply(configuration) }
        case .applyAfter(_, let delayNanoseconds):
            pendingConfigurationTask = Task {
                do {
                    try await clock.sleep(for: .nanoseconds(delayNanoseconds))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                pendingConfigurationTask = nil
                schedule(configurationCoordinator.resumeScheduledTransition(
                    nowNs: currentTimeNanoseconds(),
                    minimumDwellNanoseconds: minimumDwellNanoseconds
                ))
            }
        }
    }

    private func apply(_ configuration: DisplayCaptureConfiguration) async {
        guard !isStopped else { return }
        do {
            let changed = try await applyConfigurationClosure(configuration)
            guard !isStopped else { return }
            activeApplyTask = nil
            guard changed else {
                configurationCoordinator.failAppliedTransition()
                return
            }
            onConfigurationApplied(configuration)
            schedule(configurationCoordinator.finishAppliedTransition(
                at: currentTimeNanoseconds(),
                minimumDwellNanoseconds: minimumDwellNanoseconds
            ))
        } catch {
            guard !isStopped else { return }
            activeApplyTask = nil
            configurationCoordinator.failAppliedTransition()
            if !(error is CancellationError) { onConfigurationFailure?(error) }
        }
    }
}
