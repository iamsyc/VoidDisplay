import CFNetwork
import CoreGraphics
import JavaScriptCore
import Foundation
import Testing
@testable import DesktopAcceptance

struct PlaybackProbeTests {
    private let source = FrameMarker.Source(run: 0xa033ce, target: 1, phase: 2)
    private func marker(_ source: FrameMarker.Source, _ number: UInt32) -> FrameMarker {
        FrameMarker(source: source, sequence: number, milliseconds: 1_723_565_230_519)
    }

    @Test func onlyAnExplicitDirectRouteCanReceiveTheLink() throws {
        let target = try #require(URL(string: "http://192.0.2.4:49001"))
        #expect(!hasDirectRoute(to: target, settings: nil))
        #expect(hasDirectRoute(to: target, settings: [:] as CFDictionary))
        let http = [kCFNetworkProxiesHTTPEnable as String: 1, kCFNetworkProxiesHTTPPort as String: 80,
                    kCFNetworkProxiesHTTPProxy as String: "proxy.invalid"] as CFDictionary
        #expect(!hasDirectRoute(to: target, settings: http))
    }

    @Test @MainActor func missingBrowserCapabilitiesCannotSelectAnotherViewer() throws {
        let probe = try BrowserSession.receiverProbe()
        let context = try #require(JSContext())
        func evaluate(_ receiver: String) throws -> JSValue {
            let result = context.evaluateScript("globalThis.RTCRtpReceiver = \(receiver); (function(){\n\(probe)\n})()")
            #expect(context.exception == nil)
            return try #require(result)
        }
        for receiver in ["undefined", "{}", "{getCapabilities:()=>null}", "{getCapabilities:()=>({codecs:[]})}"] {
            #expect(try evaluate(receiver).isNull)
        }
        let format = "{mimeType:'video/H265'}"
        let main = "{mimeType:'video/H265',sdpFmtpLine:'level-id=180;profile-id=1;tier-flag=0;tx-mode=SRST'}"
        for (codec, expected) in [(format, false), (main, true)] {
            let result = try evaluate("{getCapabilities:()=>({codecs:[\(codec)]})}")
            #expect(result.isBoolean && result.toBool() == expected)
        }
    }

    @Test func onlyAuthenticatedSystemCornersOutsideMarkerAreAllowed() {
        let screen = CGRect(x: 1440, y: 0, width: 1440, height: 900)
        let layer = CGWindowLevelForKey(.maximumWindow) - 1
        let corner = CGRect(x: 1416, y: 1, width: 28, height: 28)
        #expect(systemMenuCorner(corner, display: screen, layer: layer, signedWindowServer: true))
        #expect(!systemMenuCorner(corner, display: screen, layer: layer, signedWindowServer: false))
        #expect(!systemMenuCorner(corner, display: screen, layer: 1000, signedWindowServer: true))
        for overlay in [corner.offsetBy(dx: 200, dy: 0), corner.offsetBy(dx: 0, dy: 80), screen] {
            #expect(!systemMenuCorner(overlay, display: screen, layer: layer, signedWindowServer: true))
        }
    }

    @Test func roundTripAndPixelReaderRejectDamagedSamples() throws {
        let sample = marker(source, 123_456)
        #expect(FrameMarker.decode(sample.bits) == sample)
        var damaged = sample.bits
        damaged[42] ^= 1
        #expect(FrameMarker.decode(damaged) == nil)
        #expect(FrameMarker.decode(Array(sample.bits.dropLast())) == nil)
        let width = 400, height = 200
        let buffer = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                            bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                            bitmapInfo: CGImageAlphaInfo.none.rawValue))
        for (i, bit) in sample.bits.enumerated() {
            buffer.setFillColor(gray: bit == 1 ? 0.9 : 0.1, alpha: 1)
            buffer.fill(CGRect(x: (i % 16 + 2) * 20, y: (8 - i / 16) * 20, width: 20, height: 20))
        }
        let image = try #require(buffer.makeImage())
        #expect(FrameMarker.read(image) == sample)
    }

    @Test func oldQueuedFramesAndFrozenFrameDoNotProveProgress() throws {
        var probe = PlaybackProbe(source: source)
        let old = FrameMarker.Source(run: source.run, target: 1, phase: 1)
        #expect(try !probe.accept(marker(old, 1)))
        #expect(try !probe.accept(marker(old, 3)))
        #expect(probe.stale == 2 && probe.first == nil)
        #expect(try !probe.accept(marker(source, 5)))
        #expect(try !probe.accept(marker(source, 5)))
        #expect(probe.missingFrame(explicitDenial: false).status == .unknown)
        #expect(probe.missingFrame(explicitDenial: true).status == .blocked)
        #expect(try probe.accept(marker(source, 18)))
        #expect(throws: AcceptanceFailure.self) { try probe.accept(marker(source, 9)) }
    }

    @Test func neitherPeerMayStandInForTheOther() throws {
        let second = FrameMarker.Source(run: source.run, target: 2, phase: 2)
        var preview = PlaybackProbe(source: source)
        var viewer = PlaybackProbe(source: second)
        #expect(throws: AcceptanceFailure.self) { try preview.accept(marker(second, 1)) }
        #expect(throws: AcceptanceFailure.self) { try viewer.accept(marker(source, 2)) }
        #expect(try !preview.accept(marker(source, 3)))
        #expect(try !viewer.accept(marker(second, 3)))
        #expect(try preview.accept(marker(source, 8)))
        #expect(viewer.first == viewer.last)
        #expect(try viewer.accept(marker(second, 15)))
    }

    @Test func deliveryRequiresARequestedLocalRouteAndListener() throws {
        let host = "192.0.2.4"
        let address = "http://\(host):49001/display/2/" + String(repeating: "a", count: 64)
        func check(_ kind: String = "share", _ number: Int = 1, display: UInt32 = 4,
                   port: UInt16 = 49001, link: String? = nil, local: Bool = true) throws {
            let event = LaunchEvent(nonce: "r", kind: kind, pid: 50, permission: nil,
                                    displayID: display, url: link ?? address, request: number)
            _ = try ViewerLink(event: event, request: 1, display: 4, port: port, localAddresses: local ? [host] : [])
        }
        try check()
        #expect(throws: AcceptanceFailure(.blocked, "lan_address_unavailable")) { try check("noAddress") }
        #expect(throws: AcceptanceFailure.self) { try check("unavailable") }
        #expect(throws: AcceptanceFailure.self) { try check("share", 2) }
        #expect(throws: AcceptanceFailure.self) { try check(display: 7) }
        #expect(throws: AcceptanceFailure.self) { try check(port: 49002) }
        #expect(throws: AcceptanceFailure.self) { try check(link: address + "?query") }
        #expect(throws: AcceptanceFailure.self) { try check(local: false) }
        let secret = NSError(domain: "test", code: 17, userInfo: [NSLocalizedDescriptionKey: address])
        #expect(AcceptanceFailure(secret).reason == "unexpected_17")
    }
}
