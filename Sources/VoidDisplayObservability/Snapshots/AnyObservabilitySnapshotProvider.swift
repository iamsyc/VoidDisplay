import VoidDisplayFoundation
import Foundation
package struct AnyObservabilitySnapshotProvider: Sendable {
    package let key: String
    private let snapshotProducer: @Sendable () async throws -> JSONValue

    package init<P: ObservabilitySnapshotProvider & Sendable>(_ provider: P) {
        self.key = provider.key
        self.snapshotProducer = {
            let snapshot = await provider.makeSnapshot()
            // Only persisted JSON needs sorting and indentation. Keep the codec's date strategy.
            let encoder = ObservabilityCodec.makeEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            let data = try encoder.encode(snapshot)
            return try ObservabilityCodec.decode(JSONValue.self, from: data)
        }
    }

    package func makeSnapshot() async throws -> JSONValue {
        try await snapshotProducer()
    }
}
