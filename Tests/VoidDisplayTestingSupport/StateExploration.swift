import Foundation

/// The full matrix is opt-in. Both modes use the same drivers and assertions.
package enum StateExploration {
    package static let exhaustive = ProcessInfo.processInfo.environment["VOIDDISPLAY_EXHAUSTIVE_STATES"] == "1"
}
