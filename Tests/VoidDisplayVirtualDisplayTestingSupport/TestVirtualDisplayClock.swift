import VoidDisplayVirtualDisplay
import VoidDisplayTestingSupport
import Foundation

@MainActor
package final class TestVirtualDisplayClock: VirtualDisplayClocking {
    private var currentTime: TimeInterval
    private let manual: ManualTestClock?
    private let origin: ContinuousClock.Instant?

    package init(startTime: TimeInterval = 0, manual: ManualTestClock? = nil) {
        self.currentTime = startTime
        self.manual = manual
        self.origin = manual?.now
    }

    package func now() -> TimeInterval {
        guard let manual, let origin else { return currentTime }
        return currentTime + seconds(manual.now - origin)
    }

    package func sleep(for duration: Duration) async {
        if let manual {
            try? await manual.sleep(for: duration)
        } else {
            currentTime += max(0, seconds(duration))
        }
    }

    private func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}
