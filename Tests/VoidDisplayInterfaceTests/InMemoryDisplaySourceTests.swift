import Foundation
import SwiftUI
import Testing
@testable import VoidDisplayInterface

@MainActor
struct InMemoryDisplaySourceTests {
    @Test(arguments: InMemoryDisplaySource.Scene.allCases)
    func everyOfflineSceneRendersWithoutWritingOrDispatching(_ scene: InMemoryDisplaySource.Scene) {
        let source = InMemoryDisplaySource(scene)
        let before = source.presentation
        for language in ["zh-Hans", "en"] {
            let view = NSHostingView(rootView: CompactDisplayList(source: source)
                .environment(\.locale, Locale(identifier: language)).frame(width: 300, height: 520))
            view.layoutSubtreeIfNeeded()
            #expect(view.fittingSize.width == 300)
        }
        #expect(source.requests.isEmpty)
        #expect(source.presentation == before)
        let identities = Set(before.items.map(\.reference.target))
        #expect(identities.count == before.items.count)
        for item in before.items {
            #expect(item.pixelWidth >= item.logicalWidth && item.pixelHeight >= item.logicalHeight)
            #expect(item.scales.allSatisfy {
                $0.backingPixelWidth >= $0.logicalWidth && $0.backingPixelHeight >= $0.logicalHeight
            })
            #expect((source.shareAddress(for: item.reference) != nil) == item.hasShareLink)
        }
    }

    @Test func reconnectDoesNotReplaceIndependentProfilesOrLoginChoices() throws {
        let online = InMemoryDisplaySource(.reconnected).presentation
        let virtual = online.items.filter { $0.kind.isVirtual }
        #expect(virtual.map(\.name) == ["R13", "R14A", "R14B", "R27"])
        #expect(virtual.map(\.logicalWidth) == [1440, 1920, 1920, 2560])
        #expect(virtual.map(\.isEnabled) == [true, true, true, false])
        #expect(virtual.map { $0.virtualConfig?.restoreOnLogin } == [true, false, false, true])
        #expect(virtual[1].virtualConfig?.modes == virtual[2].virtualConfig?.modes)
        #expect(virtual[1].reference != virtual[2].reference)
        #expect(virtual[3].generation == nil)
        let panel = try #require(online.items.first { !$0.kind.isVirtual })
        #expect(panel.name == "P27" && panel.rememberOnReconnect)
        #expect(panel.currentMode?.width == panel.preferredScale?.logicalWidth)
        #expect(!online.isHeadlessEnvironment)
    }

    @Test func noScriptedStateChangeMeansTheRecorderDoesNotAssumeAnActionSucceeded() async throws {
        let source = InMemoryDisplaySource(.permissionDenied)
        let retry = try #require(source.presentation.retry)
        let before = source.presentation
        source.nextOutcome = .init(.needsPermission)
        let result = await source.perform(.retry(retry.id), from: .menuBar)
        #expect(result.status == .needsPermission)
        #expect(source.presentation == before)
        #expect(source.requests == [.init(intent: .retry(retry.id), origin: .menuBar)])
        let failure = InMemoryDisplaySource(.recoveryFailed).presentation
        source.nextOutcome = .init(.recoveryFailed, message: failure.failureMessage)
        source.nextPresentation = failure
        let outcome = await source.perform(.retry(retry.id), from: .studio)
        #expect(outcome.status == .recoveryFailed)
        #expect(outcome.message == source.presentation.failureMessage)
        #expect(source.presentation.hasDiagnosticAlert)
        #expect(source.nextPresentation == nil)
    }
}
