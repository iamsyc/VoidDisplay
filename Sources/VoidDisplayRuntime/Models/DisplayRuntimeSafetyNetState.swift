import Foundation

package nonisolated struct DisplayRuntimeSafetyNetState: Equatable, Sendable {
    package let id: UUID
    package let title: String
    package var remainingSeconds: Int
    package let totalSeconds: Int
}
