import CoreVideo
import Foundation
import Synchronization
import Testing
import VoidDisplaySharing
@testable import DisplayQualityBenchmark
@preconcurrency import WebRTC

/// Explicit local hardware gate; ordinary CI/unit runs never start a codec.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["VOIDDISPLAY_ENCODER_HARDWARE_TESTS"] == "1"))
struct ScreenEncoderHardwareTests {
    @Test func canonicalHDRSurvivesScaledMain10RoundTrip() throws {
        var result: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 1280, 720, kCVPixelFormatType_444YpCbCr10BiPlanarFullRange,
                                         [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &result)
        try #require(status == kCVReturnSuccess)
        let source = try #require(result)
        CVBufferSetAttachment(source, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_P3_D65, .shouldPropagate)
        CVBufferSetAttachment(source, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
        CVBufferSetAttachment(source, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        try #require(CVPixelBufferLockBaseAddress(source, []) == kCVReturnSuccess)
        for plane in 0...1 {
            let base = try #require(CVPixelBufferGetBaseAddressOfPlane(source, plane))
            let stride = CVPixelBufferGetBytesPerRowOfPlane(source, plane)
            // A full-range 10-bit neutral ramp with interleaved Cb and Cr.
            let row = base.assumingMemoryBound(to: UInt16.self)
            for x in 0..<(1280 * (plane + 1)) { row[x] = UInt16(plane == 0 ? x * 1023 / 1279 : 512) << 6 }
            for y in 1..<720 { memcpy(base.advanced(by: y * stride), base, stride) }
        }
        CVPixelBufferUnlockBaseAddress(source, [])

        let encoder = ScreenVideoEncoder(isHDR: true)
        let decoder = HEVCQualityDecoder(pixelFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
        encoder.setCallback { image, _ in decoder.decode(image) }
        defer { _ = encoder.release(); encoder.setCallback(nil) }
        try #require(encoder.startEncode(with: settings(width: 640, height: 360), numberOfCores: 1) == 0)
        try #require(encoder.encode(frame(source, id: 1), codecSpecificInfo: nil, frameTypes: []) == 0)
        let decoded = try decoder.takeFrame(expectedID: 1)
        #expect(CVPixelBufferGetWidth(decoded) == 640)
        #expect(CVPixelBufferGetPixelFormatType(decoded) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
        #expect(CVBufferCopyAttachment(decoded, kCVImageBufferColorPrimariesKey, nil) as? String == kCVImageBufferColorPrimaries_ITU_R_2020 as String)
        #expect(CVBufferCopyAttachment(decoded, kCVImageBufferTransferFunctionKey, nil) as? String == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
        #expect(CVBufferCopyAttachment(decoded, kCVImageBufferYCbCrMatrixKey, nil) as? String == kCVImageBufferYCbCrMatrix_ITU_R_2020 as String)
        try #require(CVPixelBufferLockBaseAddress(decoded, .readOnly) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(decoded, .readOnly) }
        let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(decoded, 0)).assumingMemoryBound(to: UInt16.self)
        #expect(Set((0..<640).map { luma[$0] >> 6 }).count > 256)
    }

    @Test func lastInputRecoversWithOneSlot() throws {
        try checkBackpressure(slots: 1)
    }

    @Test func lastInputRecoversWithTwoSlots() throws {
        try checkBackpressure(slots: 2)
    }

    private func checkBackpressure(slots: Int) throws {
        let encoder = ScreenVideoEncoder(maximumInFlightFrames: slots)
        let output = Mutex<[UInt32]>([])
        let injected = Mutex(false)
        let buffer = try makeBuffer(width: 5120, height: 2880)
        let expected = UInt32(slots + 2)
        encoder.setCallback { [weak encoder] image, _ in
            output.withLock { $0.append(image.timeStamp) }
            if image.timeStamp == 0, let encoder {
                // Completion processing cannot interleave this reentrant burst
                // on the encoder executor: fill the slots, defer, then replace.
                for id in UInt32(1)...expected {
                    #expect(encoder.encode(frame(buffer, id: id), codecSpecificInfo: nil, frameTypes: []) == 0)
                }
                #expect(encoder.diagnostics.capacityDrops > 0)
                injected.withLock { $0 = true }
            }
            return true
        }
        defer { _ = encoder.release(); encoder.setCallback(nil) }
        #expect(encoder.startEncode(with: settings(width: 5120, height: 2880), numberOfCores: 1) == 0)
        #expect(encoder.encode(frame(buffer, id: 0), codecSpecificInfo: nil, frameTypes: []) == 0)
        #expect(waitUntil { injected.withLock { $0 } })
        // The oracle is the input identity, not the count: a replacement drop
        // and an incoming drop must not be mistaken for the same frame.
        #expect(encoder.diagnostics.capacityDrops > 0)
        let delivered = waitUntil { output.withLock { $0.contains(expected) } }
        #expect(delivered, "Last input must be encoded after the producer stops")
        let ids = output.withLock { $0 }
        #expect(ids == ids.sorted())
        #expect(Set(ids).count == ids.count)
        #expect(encoder.diagnostics.peakInFlightFrames <= slots)
    }
}

func settings(width: Int, height: Int) -> RTCVideoEncoderSettings {
    let value = RTCVideoEncoderSettings()
    value.name = "H265"
    value.width = UInt16(width)
    value.height = UInt16(height)
    value.maxFramerate = 60
    value.startBitrate = 30_000
    value.maxBitrate = 30_000
    value.mode = .screensharing
    return value
}

func makeBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
    var result: CVPixelBuffer?
    let status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                    [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &result)
    #expect(status == kCVReturnSuccess)
    let buffer = try #require(result)
    #expect(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
    for plane in 0..<CVPixelBufferGetPlaneCount(buffer) {
        let address = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, plane))
        memset(address, 128, CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane))
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    return buffer
}

func frame(_ buffer: CVPixelBuffer, id: UInt32) -> RTCVideoFrame {
    let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: buffer), rotation: ._0, timeStampNs: Int64(id) * 16_666_667)
    frame.timeStamp = Int32(bitPattern: id)
    return frame
}

func waitUntil(_ predicate: () -> Bool) -> Bool {
    let deadline = ProcessInfo.processInfo.systemUptime + 5
    repeat {
        if predicate() { return true }
        Thread.sleep(forTimeInterval: 0.005)
    } while ProcessInfo.processInfo.systemUptime < deadline
    return predicate()
}
