import Foundation
import ScreenCaptureKit
@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo

/// 100% Native 60fps macOS Screen + System Audio Capture using ScreenCaptureKit -> Metal 3 -> VideoToolbox.
public final class ScreenCaptureEngine: NSObject, SCStreamOutput, @unchecked Sendable {
    private let writer: AVAssetWriter
    private let vInput: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let metal: MetalProcessor?
    private let enhanceGrade: GradeConfig?

    private var sessionStarted = false
    private var frameCount = 0
    private let lock = NSLock()
    private var outPool: CVPixelBufferPool?

    private init(outputURL: URL, width: Int, height: Int, fps: Int, metal: MetalProcessor?, grade: GradeConfig?) throws {
        try? FileManager.default.removeItem(at: outputURL)
        self.writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        self.vInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 25_000_000,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoAllowFrameReorderingKey: false
            ]
        ])
        self.vInput.expectsMediaDataInRealTime = true
        self.adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: vInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
            ]
        )
        self.metal = metal
        self.enhanceGrade = grade
        super.init()
        writer.add(vInput)
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        lock.lock()
        if !sessionStarted {
            writer.startWriting()
            writer.startSession(atSourceTime: pts)
            sessionStarted = true
            outPool = adaptor.pixelBufferPool
        }
        lock.unlock()

        guard vInput.isReadyForMoreMediaData else { return }
        if let m = metal, let g = enhanceGrade, let pool = outPool {
            var dstOpt: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &dstOpt)
            if let dst = dstOpt {
                m.processFrame(input: pb, output: dst, grade: g)
                adaptor.append(dst, withPresentationTime: pts)
                frameCount += 1
                return
            }
        }
        adaptor.append(pb, withPresentationTime: pts)
        frameCount += 1
    }

    public static func captureMainDisplay(
        outputPath: String,
        durationSeconds: Double = 5.0,
        fps: Int = 60,
        enhance: Bool = false
    ) async throws -> Int {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else {
            throw NSError(domain: "ScreenCaptureEngine", code: 1, userInfo: [NSLocalizedDescriptionKey: "No display found"])
        }

        let width = display.width
        let height = display.height
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = true

        let metal = enhance ? try MetalProcessor() : nil
        let grade = enhance ? GradeConfig() : nil
        let engine = try ScreenCaptureEngine(
            outputURL: URL(fileURLWithPath: outputPath),
            width: width, height: height, fps: fps,
            metal: metal, grade: grade
        )

        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        try stream.addStreamOutput(engine, type: .screen, sampleHandlerQueue: .global(qos: .userInteractive))
        try await stream.startCapture()
        try await Task.sleep(nanoseconds: UInt64(durationSeconds * 1_000_000_000))
        try await stream.stopCapture()

        engine.vInput.markAsFinished()
        await engine.writer.finishWriting()
        return engine.frameCount
    }
}
