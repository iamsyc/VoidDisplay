// swift-tools-version: 6.4
import PackageDescription
let package = Package(name: "Identity", platforms: [.macOS("15.6")],
                      targets: [.testTarget(name: "FilterTests"), .testTarget(name: "SecondaryTests")])
