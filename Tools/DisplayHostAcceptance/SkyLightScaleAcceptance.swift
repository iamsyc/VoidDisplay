import AppKit
import SkyLightPrivate
import VoidDisplayCapabilities
import VoidDisplayVirtualDisplay

extension DisplayHostAcceptance {
    private static let scaleSerial: UInt32 = 4_020_197

    struct ScaleReading: Codable {
        let observerPID: Int32
        let displays: [Display]
        let displayID: CGDirectDisplayID
        let screenScale: CGFloat
        let windowScale: CGFloat
        let layerScale: CGFloat?
        let backing: CGSize
        let bitmap: CGSize
    }

    private struct ScaleEvidence: Encodable {
        let system = ProcessInfo.processInfo.operatingSystemVersionString
        let baseline: [Display]
        var readings: [ScaleReading] = []
        var final: [Display] = []
        var failure: String?
        var status = "failed"
    }

    // A plain, empty NSView can keep the main screen's layer scale without drawing.
    private final class ProbeView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            NSColor.gray.setFill()
            dirtyRect.fill()
        }
    }

    /// This child observes only its own test window on the temporary, non-mirrored display.
    static func readScale(_ id: CGDirectDisplayID) throws -> ScaleReading {
        guard CGDisplaySerialNumber(id) == scaleSerial, CGDisplayModelNumber(id) == 0x1349,
              CGDisplayIsMain(id) == 0, CGDisplayIsInMirrorSet(id) == 0,
              let screen = NSScreen.screens.first(where: {
                  ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
              }) else { throw Failure("Missing or unsafe scale probe display \(id)") }

        let rect = NSRect(x: 24, y: 64, width: 200, height: 100)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false, screen: screen)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.setFrameOrigin(CGPoint(x: screen.frame.minX + rect.minX, y: screen.frame.minY + rect.minY))
        guard window.screen == screen else { throw Failure("Probe window is on the wrong screen") }
        let view = ProbeView(frame: NSRect(origin: .zero, size: rect.size))
        window.contentView = view
        window.orderFrontRegardless()
        window.displayIfNeeded()
        let deadline = ContinuousClock.now + .seconds(3)
        while !window.isVisible || view.layer?.contentsScale != screen.backingScaleFactor {
            guard ContinuousClock.now < deadline else { throw Failure("Window backing did not settle") }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        guard window.isVisible, window.screen == screen, view.bounds.size == rect.size,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw Failure("Cannot measure the probe window on \(id)")
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return ScaleReading(
            observerPID: getpid(), displays: inspect(), displayID: id,
            screenScale: screen.backingScaleFactor, windowScale: window.backingScaleFactor,
            layerScale: view.layer?.contentsScale, backing: window.convertToBacking(view.bounds).size,
            bitmap: CGSize(width: bitmap.pixelsWide, height: bitmap.pixelsHigh)
        )
    }

    private static func exerciseScales(_ evidence: inout ScaleEvidence) async throws {
        try requireFreeSerial(scaleSerial)
        guard !evidence.baseline.isEmpty else {
            throw Failure("No baseline display or scale probe serial already in use")
        }
        let configuration = SkyLightDisplayConfiguration(
            name: "VoidDisplay Scale Probe", vendorID: 0x3456, productID: 0x1349, serialNumber: UInt(scaleSerial),
            sizeInMillimeters: .init(width: 310, height: 174), maximumSizeInPixels: .init(width: 3840, height: 2160),
            chromaticities: .displayP3
        )
        // Exact integer sizes cover both fixed desktop size and fixed 1080p backing.
        func mode(_ points: UInt32, _ pixels: UInt32) throws -> SkyLightDisplayMode {
            try .init(sizeInPixels: .init(width: pixels, height: pixels / 16 * 9),
                      sizeInPoints: .init(width: points, height: points / 16 * 9), refreshRate: 60)
        }
        let first = try mode(1920, 2880)
        let steps = try [
            first, mode(1920, 2400), mode(1920, 3360), mode(1920, 3840), mode(1920, 1920),
            mode(1600, 1920), mode(1536, 1920), mode(1440, 1920), mode(1280, 1920),
            mode(1280, 2880), mode(1280, 3200), mode(1280, 3840), first
        ]
        let display = try SkyLightVirtualDisplay(configuration: configuration, preferred: first)
        defer { display.destroy() }
        let id = display.displayID
        for (index, target) in steps.enumerated() {
            if index > 0 { try display.apply(preferred: target) }
            let pixels = target.sizeInPixels
            let points = target.sizeInPoints
            func matches(_ displays: [Display]) -> Bool {
                guard let probe = displays.first(where: { $0.id == id }), let mode = probe.mode else { return false }
                return !probe.isMain && probe.serial == scaleSerial &&
                    displays.filter { $0.id != id } == evidence.baseline &&
                    mode.width == points.width && mode.height == points.height &&
                    mode.pixelWidth == pixels.width && mode.pixelHeight == pixels.height && mode.refreshRate == 60
            }
            try await waitUntil { matches(inspect()) }
            let reading: ScaleReading = try independentReading(id, command: "--inspect-scale")
            evidence.readings.append(reading)
            let scale = CGFloat(Float(pixels.width) / Float(points.width))
            let backing = CGSize(width: 200 * scale, height: 100 * scale)
            let bitmap = CGSize(width: backing.width.rounded(.up), height: backing.height.rounded(.up))
            guard matches(reading.displays), reading.displayID == id, reading.observerPID != getpid(),
                  reading.screenScale == scale, reading.windowScale == scale, reading.layerScale == scale,
                  reading.backing == backing, reading.bitmap == bitmap else {
                throw Failure("Independent scale verification failed at step \(index + 1) for \(target): \(reading)")
            }
        }
    }

    static func runScaleAcceptance() async {
        var evidence = ScaleEvidence(baseline: inspect())
        do { try await exerciseScales(&evidence) }
        catch { evidence.failure = String(describing: error) }
        do { try await waitUntil { inspect() == evidence.baseline } }
        catch { evidence.failure = [evidence.failure, "Cleanup failed: \(error)"].compactMap { $0 }.joined(separator: "\n") }
        evidence.final = inspect()
        if evidence.failure == nil { evidence.status = "passed" }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(evidence).write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
        } catch { print(error); exit(1) }
        print("SkyLight scale acceptance \(evidence.status), \(evidence.readings.count) observations. \(evidence.failure ?? "")")
        exit(evidence.status == "passed" ? 0 : 1)
    }
}
