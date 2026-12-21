@testable import VoidDisplaySharing
@testable import VoidDisplayFoundation
@testable import VoidDisplayTestingSupport
import Foundation
import Testing

struct DisplayShareIDStoreTests {
    private let files = TestPersistence()

    @MainActor @Test func assigningAnIDCannotReplaceTheDailyMappingOrAnotherRun() throws {
        let daily = files.support.appendingPathComponent("com.developerchen.voiddisplay/display-share-id-mappings.json")
        let original = Data(#"{"schemaVersion":1,"mappings":{"physical:daily":7}}"#.utf8)
        try FileManager.default.createDirectory(at: daily.deletingLastPathComponent(), withIntermediateDirectories: true)
        try original.write(to: daily)
        for role in ["ui-app", "acceptance"] {
            let context = files.resolve(bundle: "com.developerchen.voiddisplay.\(role)")
            let other = files.context.displayShareIDMappingsURL
            for target in [daily, other] {
                let wrong = DisplayShareIDStore(persistenceContext: context, storeURL: target)
                _ = wrong.assignID(for: "virtual:2", excluding: [])
                #expect(try Data(contentsOf: daily) == original)
                #expect(!FileManager.default.fileExists(atPath: other.path))
            }
            let valid = DisplayShareIDStore(persistenceContext: context)
            _ = valid.assignID(for: "virtual:2", excluding: [])
            #expect(FileManager.default.fileExists(atPath: context.displayShareIDMappingsURL.path))
        }
    }

    @MainActor @Test func idsRemainStableAcrossStoreRecreation() throws {
        let firstStore = DisplayShareIDStore(persistenceContext: files.context)
        let mainID = firstStore.assignID(for: "physical:main", excluding: [])
        let virtualID = firstStore.assignID(for: "virtual:42", excluding: [])

        let secondStore = DisplayShareIDStore(persistenceContext: files.context)
        let mainIDReloaded = secondStore.assignID(for: "physical:main", excluding: [])
        let virtualIDReloaded = secondStore.assignID(for: "virtual:42", excluding: [])
        let newDisplayID = secondStore.assignID(for: "physical:new", excluding: [])

        #expect(mainIDReloaded == mainID)
        #expect(virtualIDReloaded == virtualID)
        #expect(newDisplayID != mainID)
        #expect(newDisplayID != virtualID)
        #expect(newDisplayID == max(mainID, virtualID) + 1)

        let reassignedMainID = secondStore.assignID(for: "physical:main", excluding: [mainID])
        #expect(reassignedMainID == newDisplayID + 1)
        let thirdStore = DisplayShareIDStore(persistenceContext: files.context)
        #expect(thirdStore.assignID(for: "physical:main", excluding: [mainID]) == reassignedMainID)
    }
}
