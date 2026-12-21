import AppKit
import QuartzCore

/// A central 16 by 8 grid, with a quiet margin, survives scaling, letterboxing and lossy encoding.
/// The checksum rejects torn frames. No screen content, text or links are retained.
struct FrameMarker: Equatable, Sendable {
    struct Source: Equatable, Sendable {
        let run: UInt32
        let target: UInt8
        let phase: UInt8
    }

    let source: Source
    let sequence: UInt32
    let milliseconds: UInt64

    private static func checksum(_ bytes: [UInt8]) -> UInt8 {
        bytes.reduce(0xa5) { ($0 &* 31) ^ $1 }
    }

    var bits: [UInt8] {
        var bytes = [UInt8]()
        func append(_ number: UInt64, count: Int) {
            for byte in 0..<count { bytes.append(UInt8(truncatingIfNeeded: number >> (8 * byte))) }
        }
        append(0xa7, count: 1)
        append(UInt64(source.run), count: 3)
        append(UInt64(source.target), count: 1)
        append(UInt64(source.phase), count: 1)
        append(UInt64(sequence), count: 3)
        append(milliseconds, count: 6)
        bytes.append(Self.checksum(bytes))
        return bytes.flatMap { byte in (0..<8).map { (byte >> $0) & 1 } }
    }

    static func decode(_ bits: [UInt8]) -> Self? {
        guard bits.count == 128, bits.allSatisfy({ $0 <= 1 }) else { return nil }
        var bytes = [UInt8](repeating: 0, count: 16)
        for (index, bit) in bits.enumerated() { bytes[index / 8] |= bit << (index % 8) }
        guard bytes[0] == 0xa7, bytes.removeLast() == checksum(bytes) else { return nil }
        func number(_ range: Range<Int>) -> UInt64 {
            bytes[range].reversed().reduce(0) { ($0 << 8) | UInt64($1) }
        }
        let source = Source(run: UInt32(number(1..<4)), target: bytes[4], phase: bytes[5])
        return Self(source: source, sequence: UInt32(number(6..<9)), milliseconds: number(9..<15))
    }

    /// Sample the same cell centers as the receiver's canvas.
    static func read(_ image: CGImage) -> Self? {
        var samples = [UInt8](repeating: 0, count: 100 * 50)
        return samples.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: 100, height: 50, bitsPerComponent: 8,
                                          bytesPerRow: 100, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: 100, height: 50))
            var bits: [UInt8] = []
            for y in 1...8 {
                for x in 2...17 {
                    bits.append(buffer[(y * 5 + 2) * 100 + (x * 5 + 2)] > 127 ? 1 : 0)
                }
            }
            return decode(bits)
        }
    }
}

@MainActor
final class MarkerView: NSView {
    let run: UInt32
    let target: UInt8
    private(set) var phase: UInt8 = 1
    private(set) var sequence: UInt32 = 0
    private var refresh: CADisplayLink?

    init(run: UInt32, target: UInt8, size: CGSize) {
        self.run = run
        self.target = target
        super.init(frame: CGRect(origin: .zero, size: size))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isOpaque: Bool { true }
    override var isFlipped: Bool { true }

    var source: FrameMarker.Source { .init(run: run, target: target, phase: phase) }

    func advancePhase() {
        phase += 1
        needsDisplay = true
    }

    func start() {
        refresh = displayLink(target: self, selector: #selector(updateMarker))
        refresh?.add(to: .main, forMode: .common)
    }

    func stop() {
        refresh?.invalidate()
        refresh = nil
    }

    @objc private func updateMarker() { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        sequence += 1
        let marker = FrameMarker(source: source, sequence: sequence,
                                 milliseconds: UInt64(Date.now.timeIntervalSince1970 * 1000))
        let color: NSColor = target == 1 ? .systemBlue : .systemOrange
        color.setFill()
        bounds.fill()
        let width = bounds.width / 20
        let height = bounds.height / 10
        for (index, bit) in marker.bits.enumerated() {
            (bit == 1 ? NSColor.white : NSColor.black).setFill()
            NSRect(x: CGFloat(index % 16 + 2) * width, y: CGFloat(index / 16 + 1) * height,
                   width: width, height: height).integral.fill()
        }
    }
}

// WindowServer draws small square menu-bar corner masks above application
// windows. They can straddle adjacent outputs. Never exempt an application
// window, a different layer, or an overlay that reaches the marker grid.
func systemMenuCorner(_ rect: CGRect, display: CGRect, layer: Int32, signedWindowServer: @autoclosure () -> Bool) -> Bool {
    guard layer == CGWindowLevelForKey(.maximumWindow) - 1,
          rect.width == rect.height, !rect.isEmpty,
          rect.minY >= display.minY, rect.maxY <= display.minY + display.height / 10,
          rect.width <= display.width / 10,
          rect.minX <= display.minX || rect.maxX >= display.maxX else { return false }
    return signedWindowServer()
}

/// A borderless opaque panel occupies only a newly created display. Its bounds,
/// identity and occlusion are checked again before every receiver observation.
@MainActor
final class MarkerPanel {
    let displayID: CGDirectDisplayID
    let view: MarkerView
    private let panel: NSPanel
    private let serial: UInt32

    init(displayID: CGDirectDisplayID, serial: UInt32, run: UInt32, target: UInt8) async throws {
        let screen: NSScreen = try await observe("new_screen") {
            NSScreen.screens.first { ($0.deviceDescription[.init("NSScreenNumber")] as? UInt32) == displayID }
        }
        guard CGDisplayIsMain(displayID) == 0, CGDisplayIsInMirrorSet(displayID) == 0,
              CGDisplaySerialNumber(displayID) == serial else { throw AcceptanceFailure(.failed, "marker_wrong_screen") }
        self.displayID = displayID
        self.serial = serial
        panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        view = MarkerView(run: run, target: target, size: screen.frame.size)
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.isOpaque = true
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.stationary, .ignoresCycle, .canJoinAllSpaces]
        panel.contentView = view
        panel.setFrame(screen.frame, display: true)
        panel.orderFrontRegardless()
        view.start()
    }

    func validate() throws {
        let bounds = CGDisplayBounds(displayID)
        guard panel.isVisible, panel.screen?.frame == panel.frame,
              CGDisplayIsActive(displayID) != 0, CGDisplayIsMain(displayID) == 0,
              CGDisplaySerialNumber(displayID) == serial, CGDisplayIsInMirrorSet(displayID) == 0,
              let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                     kCGNullWindowID) as? [[String: Any]] else {
            throw AcceptanceFailure(.failed, "marker_output_changed")
        }
        for row in rows {
            guard let raw = row[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: raw) else {
                throw AcceptanceFailure(.unknown, "window_bounds_unavailable")
            }
            if row[kCGWindowNumber as String] as? Int == panel.windowNumber {
                guard rect.equalTo(bounds), row[kCGWindowOwnerPID as String] as? pid_t == getpid(),
                      row[kCGWindowAlpha as String] as? Double == 1 else { break }
                return
            }
            if !rect.intersection(bounds).isEmpty, (row[kCGWindowAlpha as String] as? Double) != 0 {
                if let layer = row[kCGWindowLayer as String] as? Int32,
                   let pid = row[kCGWindowOwnerPID as String] as? pid_t,
                   systemMenuCorner(rect, display: bounds, layer: layer,
                                    signedWindowServer: ProcessImage.isAppleService(pid, "com.apple.WindowServer")) {
                    continue
                }
                throw AcceptanceFailure(.blocked, "unknown_window_over_marker")
            }
        }
        throw AcceptanceFailure(.unknown, "marker_not_visible")
    }

    func close() {
        view.stop()
        panel.close()
    }
}
