@testable import VoidDisplayFoundation
import VoidDisplayTestingSupport
import Foundation
import Testing

@MainActor
struct PersistenceWriteGuardTests {
    private let files = TestPersistence()

    @Test func isolatedWritersRequireAnExplicitSafeIdentity() {
        for role in ["ui-app", "acceptance"] {
            for value in [nil, "", "../outside", "one/two", "..", String(repeating: "a", count: 97)] {
                let context = PersistenceContext.resolve(
                    environment: value.map { [PersistenceContext.testIsolationIDEnvironmentKey: $0] } ?? [:],
                    bundleIdentifier: "com.developerchen.voiddisplay.\(role)",
                    applicationSupportDirectory: files.support
                )
                #expect(context.mode == .testIsolatedWritable)
                #expect(!context.guardWriteAllowed(targetURL: context.virtualDisplayConfigsURL, operation: "save"))
            }
        }
    }

    @Test func onlyTheCurrentRunCanWriteItsOwnSubtree() throws {
        let manager = FileManager.default
        let daily = files.support.appendingPathComponent("com.developerchen.voiddisplay")
        let config = daily.appendingPathComponent("virtual-displays.json")
        let production = PersistenceContext.resolve(environment: [:], applicationSupportDirectory: files.support)
        #expect(production.guardWriteAllowed(targetURL: config, operation: "save"))
        try manager.createDirectory(at: daily, withIntermediateDirectories: true)
        try Data("daily".utf8).write(to: config)
        for role in ["ui-app", "acceptance"] {
            let identity = "com.developerchen.voiddisplay.\(role)"
            let context = files.resolve(bundle: identity)
            let other = files.resolve(bundle: identity, run: "another")
            let root = context.appSupportRootURL
            #expect(context.guardWriteAllowed(targetURL: context.virtualDisplayConfigsURL, operation: "save"))
            #expect(!context.guardWriteAllowed(targetURL: config, operation: "reset"))
            #expect(!context.guardWriteAllowed(targetURL: other.virtualDisplayConfigsURL, operation: "save"))
            #expect(!context.guardWriteAllowed(targetURL: root, operation: "reset"))
            #expect(!context.guardWriteAllowed(targetURL: files.support.appendingPathComponent("unrelated"), operation: "save"))
            try manager.createSymbolicLink(at: root, withDestinationURL: daily)
            #expect(!context.guardWriteAllowed(targetURL: context.displayShareIDMappingsURL, operation: "create"))
            try manager.removeItem(at: root)
            try manager.createDirectory(at: root, withIntermediateDirectories: true)
            for (name, destination) in [("link", daily), ("dangling", other.appSupportRootURL)] {
                let link = root.appendingPathComponent(name)
                try manager.createSymbolicLink(at: link, withDestinationURL: destination)
                #expect(!context.guardWriteAllowed(targetURL: link.appendingPathComponent("child/new.json"), operation: "create"))
            }
        }
    }
}
