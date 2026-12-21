/// A requested logical mode. Identity comes from its dimensions, refresh rate and density.
package struct ResolutionSelection: Hashable, Sendable {
    package var width: Int
    package var height: Int
    package var refreshRate: Double
    package var enableHiDPI: Bool

    package init(width: Int, height: Int, refreshRate: Double = 60.0, enableHiDPI: Bool = true) {
        self.width = width
        self.height = height
        self.refreshRate = refreshRate
        self.enableHiDPI = enableHiDPI
    }
}
