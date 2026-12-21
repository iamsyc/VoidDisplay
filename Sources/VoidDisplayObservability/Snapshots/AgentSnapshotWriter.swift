import VoidDisplayFoundation
import Foundation
package actor AgentSnapshotWriter {
    private let currentStateURL: URL
    private let healthSummaryURL: URL
    private let recentEventsURL: URL?
    private let debounceDuration: Duration

    private var scheduledWriteTask: Task<Void, Never>?

    package init(
        currentStateURL: URL,
        healthSummaryURL: URL,
        recentEventsURL: URL? = nil,
        debounceDuration: Duration = .milliseconds(300)
    ) {
        self.currentStateURL = currentStateURL
        self.healthSummaryURL = healthSummaryURL
        self.recentEventsURL = recentEventsURL
        self.debounceDuration = debounceDuration
    }

    package func scheduleWrite(
        state: ObservabilityStateSnapshot,
        health: ObservabilityHealthSummary,
        events: [ObservabilityEvent]
    ) async {
        // With no debounce the caller must observe completion, including on teardown.
        if debounceDuration == .zero {
            try? writeSnapshot(state: state, health: health, events: events)
            return
        }
        scheduledWriteTask?.cancel()
        scheduledWriteTask = Task {
            do {
                try await Task.sleep(for: debounceDuration)
                try Task.checkCancellation()
                try writeSnapshot(state: state, health: health, events: events)
            } catch {
                return
            }
        }
    }

    package func flush(
        state: ObservabilityStateSnapshot,
        health: ObservabilityHealthSummary,
        events: [ObservabilityEvent]
    ) async throws {
        scheduledWriteTask?.cancel()
        scheduledWriteTask = nil
        try writeSnapshot(state: state, health: health, events: events)
    }

    private func writeSnapshot(
        state: ObservabilityStateSnapshot,
        health: ObservabilityHealthSummary,
        events: [ObservabilityEvent]
    ) throws {
        try Self.write(state, to: currentStateURL)
        try Self.write(health, to: healthSummaryURL)
        if let recentEventsURL {
            try ObservabilityCodec.writeEventLines(events, to: recentEventsURL)
        }
    }

    private static func write<T: Encodable>(
        _ value: T,
        to url: URL
    ) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try ObservabilityCodec.encode(value)
        try data.write(to: url, options: [.atomic])
    }
}
