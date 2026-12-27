import Foundation
@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import VideoToolbox

/// Direct Apple Silicon Hardware ML Frame Processor Engine (`VTFrameProcessor`):
/// - Optical-Flow + ML Frame Rate Conversion (`VTFrameRateConversionConfiguration` — 30->60/120fps up to 8K)
/// - Hardware ML Super-Resolution (`VTLowLatencySuperResolutionScalerConfiguration`)
/// - Optical-Flow Cinema Motion Blur (`VTMotionBlurConfiguration`)
/// - Multi-Frame Temporal Noise Reduction (`VTTemporalNoiseFilterConfiguration`)
public enum AppleNeuralVideoProcessor {

    public struct NeuralCapabilities: Sendable {
        public let frameRateConversion: Bool
        public let motionBlur: Bool
        public let superResolution: Bool
        public let temporalDenoise: Bool
    }

    public static func detectCapabilities() -> NeuralCapabilities {
        var frc = false
        var mb = false
        var sr = false
        var tnr = false

        if #available(macOS 15.4, *) {
            frc = VTFrameRateConversionConfiguration.isSupported
            mb = VTMotionBlurConfiguration.isSupported
        }
        if #available(macOS 26.0, *) {
            sr = VTLowLatencySuperResolutionScalerConfiguration.isSupported
            tnr = VTTemporalNoiseFilterConfiguration.isSupported
        }
        return NeuralCapabilities(frameRateConversion: frc, motionBlur: mb, superResolution: sr, temporalDenoise: tnr)
    }

    private static func makeResolvedPool(width: Int, height: Int, requiredAttrs: [String: Any]) -> CVPixelBufferPool? {
        var base: [String: Any] = [
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        for (k, v) in requiredAttrs {
            base[k] = v
        }
        if base[kCVPixelBufferPixelFormatTypeKey as String] == nil {
            base[kCVPixelBufferPixelFormatTypeKey as String] = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        }
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, base as CFDictionary, &pool)
        return pool
    }

    // MARK: - 1. ML Optical-Flow Frame Rate Conversion (e.g. 2x / 4x FPS or Slow-Motion)
    @available(macOS 15.4, *)
    public static func interpolateFrameRate(
        inputPath: String,
        outputPath: String,
        multiplier: Int = 2,
        slowMotion: Bool = false
    ) async throws -> RenderStats {
        guard VTFrameRateConversionConfiguration.isSupported else {
            throw NSError(domain: "NeuralVideo", code: 1, userInfo: [NSLocalizedDescriptionKey: "VTFrameRateConversion not supported on this Mac"])
        }
        let factor = max(2, min(multiplier, 8))
        let t0 = CFAbsoluteTimeGetCurrent()

        let inURL = URL(fileURLWithPath: inputPath)
        let outURL = URL(fileURLWithPath: outputPath)
        try? FileManager.default.removeItem(at: outURL)

        let asset = AVURLAsset(url: inURL)
        guard let vTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw NSError(domain: "NeuralVideo", code: 2, userInfo: [NSLocalizedDescriptionKey: "No video track"])
        }
        let size = try await vTrack.load(.naturalSize)
        let srcFPS = max(1.0, Double(try await vTrack.load(.nominalFrameRate)))
        let w = Int(size.width)
        let h = Int(size.height)
        let outFPS = slowMotion ? Int(round(srcFPS)) : Int(round(srcFPS * Double(factor)))

        guard let config = VTFrameRateConversionConfiguration(
            frameWidth: w,
            frameHeight: h,
            usePrecomputedFlow: false,
            qualityPrioritization: .quality,
            revision: VTFrameRateConversionConfiguration.defaultRevision
        ) else {
            throw NSError(domain: "NeuralVideo", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to configure VTFrameRateConversion"])
        }

        let processor = VTFrameProcessor()
        try processor.startSession(configuration: config)
        defer { processor.endSession() }

        let srcAttrs = config.sourcePixelBufferAttributes
        let dstAttrs = config.destinationPixelBufferAttributes
        guard let dstPool = makeResolvedPool(width: w, height: h, requiredAttrs: dstAttrs) else {
            throw NSError(domain: "NeuralVideo", code: 4, userInfo: [NSLocalizedDescriptionKey: "Destination pool creation failed"])
        }

        let reader = try AVAssetReader(asset: asset)
        var readSettings: [String: Any] = srcAttrs
        if readSettings[kCVPixelBufferPixelFormatTypeKey as String] == nil {
            readSettings[kCVPixelBufferPixelFormatTypeKey as String] = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        }
        readSettings[kCVPixelBufferIOSurfacePropertiesKey as String] = [:] as [String: Any]
        let vOut = AVAssetReaderTrackOutput(track: vTrack, outputSettings: readSettings)
        reader.add(vOut)

        let writer = try AVAssetWriter(outputURL: outURL, fileType: .mp4)
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 30_000_000,
                AVVideoExpectedSourceFrameRateKey: outFPS,
                AVVideoAllowFrameReorderingKey: false
            ]
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vIn, sourcePixelBufferAttributes: nil)
        writer.add(vIn)

        guard reader.startReading(), writer.startWriting() else {
            throw reader.error ?? writer.error ?? NSError(domain: "NeuralVideo", code: 5, userInfo: [NSLocalizedDescriptionKey: "Reader/Writer failed"])
        }
        writer.startSession(atSourceTime: .zero)

        // Read first frame
        guard let firstSample = vOut.copyNextSampleBuffer(),
              let firstPB = CMSampleBufferGetImageBuffer(firstSample) else {
            throw NSError(domain: "NeuralVideo", code: 6, userInfo: [NSLocalizedDescriptionKey: "Empty input video"])
        }
        var prevPB = firstPB
        var prevPTS = CMSampleBufferGetPresentationTimeStamp(firstSample)
        var outFrameIdx: Int64 = 0

        let phases: [Float] = (1..<factor).map { Float($0) / Float(factor) }
        var isFirstPair = true

        while let nextSample = vOut.copyNextSampleBuffer() {
            guard let nextPB = CMSampleBufferGetImageBuffer(nextSample) else { continue }
            let nextPTS = CMSampleBufferGetPresentationTimeStamp(nextSample)

            // Append original source frame
            while !vIn.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 500_000) }
            adaptor.append(prevPB, withPresentationTime: CMTime(value: outFrameIdx, timescale: CMTimeScale(outFPS)))
            outFrameIdx += 1

            // Allocate destination buffers for interpolated frames
            var dstFrames: [VTFrameProcessorFrame] = []
            for p in phases {
                var outPB: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, dstPool, &outPB)
                if let pb = outPB {
                    let interpPTS = CMTime(seconds: prevPTS.seconds + (nextPTS.seconds - prevPTS.seconds) * Double(p), preferredTimescale: 600)
                    if let f = VTFrameProcessorFrame(buffer: pb, presentationTimeStamp: interpPTS) {
                        dstFrames.append(f)
                    }
                }
            }

            if let srcF = VTFrameProcessorFrame(buffer: prevPB, presentationTimeStamp: prevPTS),
               let nxtF = VTFrameProcessorFrame(buffer: nextPB, presentationTimeStamp: nextPTS),
               dstFrames.count == phases.count,
               let params = VTFrameRateConversionParameters(
                   sourceFrame: srcF,
                   nextFrame: nxtF,
                   opticalFlow: nil,
                   interpolationPhase: phases,
                   submissionMode: isFirstPair ? .random : .sequential,
                   destinationFrames: dstFrames
               ) {
                try await processor.process(parameters: params)
                for df in dstFrames {
                    while !vIn.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 500_000) }
                    adaptor.append(df.buffer, withPresentationTime: CMTime(value: outFrameIdx, timescale: CMTimeScale(outFPS)))
                    outFrameIdx += 1
                }
                isFirstPair = false
            }

            prevPB = nextPB
            prevPTS = nextPTS
        }

        // Write final source frame
        while !vIn.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 500_000) }
        adaptor.append(prevPB, withPresentationTime: CMTime(value: outFrameIdx, timescale: CMTimeScale(outFPS)))
        outFrameIdx += 1

        vIn.markAsFinished()
        await writer.finishWriting()
        if let err = writer.error { throw err }

        let elapsed = CFAbsoluteTimeGetCurrent() - t0
        let attrs = try? FileManager.default.attributesOfItem(atPath: outputPath)
        let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return RenderStats(
            framesRendered: Int(outFrameIdx),
            elapsedSeconds: elapsed,
            averageFPS: Double(outFrameIdx) / max(elapsed, 0.0001),
            msPerFrame: (elapsed * 1000.0) / max(Double(outFrameIdx), 1.0),
            outputBytes: bytes,
            outputPath: outputPath
        )
    }

    // MARK: - 2. Hardware ML Super-Resolution (VTLowLatencySuperResolutionScaler, macOS 26+)
    @available(macOS 26.0, *)
    public static func superResolve(
        inputPath: String,
        outputPath: String,
        scaleFactor: Float = 2.0
    ) async throws -> RenderStats {
        guard VTLowLatencySuperResolutionScalerConfiguration.isSupported else {
            throw NSError(domain: "NeuralVideo", code: 10, userInfo: [NSLocalizedDescriptionKey: "VTLowLatencySuperResolutionScaler not supported"])
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        let inURL = URL(fileURLWithPath: inputPath)
        let outURL = URL(fileURLWithPath: outputPath)
        try? FileManager.default.removeItem(at: outURL)

        let asset = AVURLAsset(url: inURL)
        guard let vTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw NSError(domain: "NeuralVideo", code: 11, userInfo: [NSLocalizedDescriptionKey: "No video track"])
        }
        let size = try await vTrack.load(.naturalSize)
        let fps = max(1, Int(round(try await vTrack.load(.nominalFrameRate))))
        let inW = Int(size.width)
        let inH = Int(size.height)

        let supportedScales = VTLowLatencySuperResolutionScalerConfiguration.supportedScaleFactors(frameWidth: inW, frameHeight: inH)
        let chosenScale = supportedScales.contains(scaleFactor) ? scaleFactor : (supportedScales.first ?? scaleFactor)
        let outW = Int(round(Float(inW) * chosenScale))
        let outH = Int(round(Float(inH) * chosenScale))

        let config = VTLowLatencySuperResolutionScalerConfiguration(
            frameWidth: inW, frameHeight: inH, scaleFactor: chosenScale
        )
        let processor = VTFrameProcessor()
        try processor.startSession(configuration: config)
        defer { processor.endSession() }

        guard let dstPool = makeResolvedPool(width: outW, height: outH, requiredAttrs: config.destinationPixelBufferAttributes) else {
            throw NSError(domain: "NeuralVideo", code: 12, userInfo: [NSLocalizedDescriptionKey: "Pool failed"])
        }

        let reader = try AVAssetReader(asset: asset)
        var readSettings: [String: Any] = config.sourcePixelBufferAttributes
        readSettings[kCVPixelBufferIOSurfacePropertiesKey as String] = [:] as [String: Any]
        let vOut = AVAssetReaderTrackOutput(track: vTrack, outputSettings: readSettings)
        reader.add(vOut)

        let writer = try AVAssetWriter(outputURL: outURL, fileType: .mp4)
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: outW,
            AVVideoHeightKey: outH,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 35_000_000,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoAllowFrameReorderingKey: false
            ]
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vIn, sourcePixelBufferAttributes: nil)
        writer.add(vIn)

        guard reader.startReading(), writer.startWriting() else {
            throw reader.error ?? writer.error ?? NSError(domain: "NeuralVideo", code: 13, userInfo: [NSLocalizedDescriptionKey: "Reader/Writer failed"])
        }
        writer.startSession(atSourceTime: .zero)

        var count = 0
        while let sample = vOut.copyNextSampleBuffer() {
            guard let inPB = CMSampleBufferGetImageBuffer(sample) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)

            var outPB: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, dstPool, &outPB)
            guard let dst = outPB,
                  let srcF = VTFrameProcessorFrame(buffer: inPB, presentationTimeStamp: pts),
                  let dstF = VTFrameProcessorFrame(buffer: dst, presentationTimeStamp: pts) else { continue }

            let params = VTLowLatencySuperResolutionScalerParameters(sourceFrame: srcF, destinationFrame: dstF)
            try await processor.process(parameters: params)

            while !vIn.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 500_000) }
            adaptor.append(dst, withPresentationTime: pts)
            count += 1
        }

        vIn.markAsFinished()
        await writer.finishWriting()
        if let err = writer.error { throw err }

        let elapsed = CFAbsoluteTimeGetCurrent() - t0
        let attrs = try? FileManager.default.attributesOfItem(atPath: outputPath)
        let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return RenderStats(
            framesRendered: count,
            elapsedSeconds: elapsed,
            averageFPS: Double(count) / max(elapsed, 0.0001),
            msPerFrame: (elapsed * 1000.0) / max(Double(count), 1.0),
            outputBytes: bytes,
            outputPath: outputPath
        )
    }

    // MARK: - 3. Hardware Optical-Flow Cinema Motion Blur (VTMotionBlurConfiguration)
    @available(macOS 15.4, *)
    public static func applyMotionBlur(
        inputPath: String,
        outputPath: String,
        strength: Int = 55
    ) async throws -> RenderStats {
        guard VTMotionBlurConfiguration.isSupported else {
            throw NSError(domain: "NeuralVideo", code: 20, userInfo: [NSLocalizedDescriptionKey: "VTMotionBlur not supported"])
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        let inURL = URL(fileURLWithPath: inputPath)
        let outURL = URL(fileURLWithPath: outputPath)
        try? FileManager.default.removeItem(at: outURL)

        let asset = AVURLAsset(url: inURL)
        guard let vTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw NSError(domain: "NeuralVideo", code: 21, userInfo: [NSLocalizedDescriptionKey: "No video track"])
        }
        let size = try await vTrack.load(.naturalSize)
        let fps = max(1, Int(round(try await vTrack.load(.nominalFrameRate))))
        let w = Int(size.width)
        let h = Int(size.height)

        guard let config = VTMotionBlurConfiguration(
            frameWidth: w, frameHeight: h,
            usePrecomputedFlow: false,
            qualityPrioritization: .quality,
            revision: VTMotionBlurConfiguration.defaultRevision
        ) else {
            throw NSError(domain: "NeuralVideo", code: 22, userInfo: [NSLocalizedDescriptionKey: "Failed to configure VTMotionBlur"])
        }

        let processor = VTFrameProcessor()
        try processor.startSession(configuration: config)
        defer { processor.endSession() }

        guard let dstPool = makeResolvedPool(width: w, height: h, requiredAttrs: config.destinationPixelBufferAttributes) else {
            throw NSError(domain: "NeuralVideo", code: 23, userInfo: [NSLocalizedDescriptionKey: "Pool failed"])
        }

        let reader = try AVAssetReader(asset: asset)
        var readSettings: [String: Any] = config.sourcePixelBufferAttributes
        readSettings[kCVPixelBufferIOSurfacePropertiesKey as String] = [:] as [String: Any]
        let vOut = AVAssetReaderTrackOutput(track: vTrack, outputSettings: readSettings)
        reader.add(vOut)

        let writer = try AVAssetWriter(outputURL: outURL, fileType: .mp4)
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 25_000_000,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoAllowFrameReorderingKey: false
            ]
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vIn, sourcePixelBufferAttributes: nil)
        writer.add(vIn)

        guard reader.startReading(), writer.startWriting() else {
            throw reader.error ?? writer.error ?? NSError(domain: "NeuralVideo", code: 24, userInfo: [NSLocalizedDescriptionKey: "Reader/Writer failed"])
        }
        writer.startSession(atSourceTime: .zero)

        // Sliding 3-frame window: prev, curr, next
        var frames: [(CVPixelBuffer, CMTime)] = []
        while let sample = vOut.copyNextSampleBuffer() {
            if let pb = CMSampleBufferGetImageBuffer(sample) {
                frames.append((pb, CMSampleBufferGetPresentationTimeStamp(sample)))
            }
        }

        let clampedStrength = max(1, min(strength, 100))
        for i in 0..<frames.count {
            let curr = frames[i]
            let prev = (i > 0) ? frames[i - 1] : nil
            let next = (i + 1 < frames.count) ? frames[i + 1] : nil

            var outPB: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, dstPool, &outPB)
            guard let dst = outPB,
                  let srcF = VTFrameProcessorFrame(buffer: curr.0, presentationTimeStamp: curr.1),
                  let dstF = VTFrameProcessorFrame(buffer: dst, presentationTimeStamp: curr.1) else { continue }

            let prevF = prev.flatMap { VTFrameProcessorFrame(buffer: $0.0, presentationTimeStamp: $0.1) }
            let nextF = next.flatMap { VTFrameProcessorFrame(buffer: $0.0, presentationTimeStamp: $0.1) }

            if let params = VTMotionBlurParameters(
                sourceFrame: srcF,
                nextFrame: nextF,
                previousFrame: prevF,
                nextOpticalFlow: nil,
                previousOpticalFlow: nil,
                motionBlurStrength: clampedStrength,
                submissionMode: (i == 0) ? .random : .sequential,
                destinationFrame: dstF
            ) {
                try await processor.process(parameters: params)
                while !vIn.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 500_000) }
                adaptor.append(dst, withPresentationTime: curr.1)
            }
        }

        vIn.markAsFinished()
        await writer.finishWriting()
        if let err = writer.error { throw err }

        let elapsed = CFAbsoluteTimeGetCurrent() - t0
        let attrs = try? FileManager.default.attributesOfItem(atPath: outputPath)
        let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return RenderStats(
            framesRendered: frames.count,
            elapsedSeconds: elapsed,
            averageFPS: Double(frames.count) / max(elapsed, 0.0001),
            msPerFrame: (elapsed * 1000.0) / max(Double(frames.count), 1.0),
            outputBytes: bytes,
            outputPath: outputPath
        )
    }

    // MARK: - 4. Hardware Multi-Frame Temporal Noise Filter (VTTemporalNoiseFilterConfiguration, macOS 26+)
    @available(macOS 26.0, *)
    public static func denoiseTemporalML(
        inputPath: String,
        outputPath: String,
        strength: Float = 0.65
    ) async throws -> RenderStats {
        guard VTTemporalNoiseFilterConfiguration.isSupported else {
            throw NSError(domain: "NeuralVideo", code: 30, userInfo: [NSLocalizedDescriptionKey: "VTTemporalNoiseFilter not supported"])
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        let inURL = URL(fileURLWithPath: inputPath)
        let outURL = URL(fileURLWithPath: outputPath)
        try? FileManager.default.removeItem(at: outURL)

        let asset = AVURLAsset(url: inURL)
        guard let vTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw NSError(domain: "NeuralVideo", code: 31, userInfo: [NSLocalizedDescriptionKey: "No video track"])
        }
        let size = try await vTrack.load(.naturalSize)
        let fps = max(1, Int(round(try await vTrack.load(.nominalFrameRate))))
        let w = Int(size.width)
        let h = Int(size.height)

        let pixFmt = VTTemporalNoiseFilterConfiguration.supportedSourcePixelFormats.first ?? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        guard let config = VTTemporalNoiseFilterConfiguration(frameWidth: w, frameHeight: h, sourcePixelFormat: pixFmt) else {
            throw NSError(domain: "NeuralVideo", code: 32, userInfo: [NSLocalizedDescriptionKey: "Failed to configure VTTemporalNoiseFilter"])
        }

        let processor = VTFrameProcessor()
        try processor.startSession(configuration: config)
        defer { processor.endSession() }

        guard let dstPool = makeResolvedPool(width: w, height: h, requiredAttrs: config.destinationPixelBufferAttributes) else {
            throw NSError(domain: "NeuralVideo", code: 33, userInfo: [NSLocalizedDescriptionKey: "Pool failed"])
        }

        let reader = try AVAssetReader(asset: asset)
        var readSettings: [String: Any] = config.sourcePixelBufferAttributes
        readSettings[kCVPixelBufferPixelFormatTypeKey as String] = pixFmt
        readSettings[kCVPixelBufferIOSurfacePropertiesKey as String] = [:] as [String: Any]
        let vOut = AVAssetReaderTrackOutput(track: vTrack, outputSettings: readSettings)
        reader.add(vOut)

        let writer = try AVAssetWriter(outputURL: outURL, fileType: .mp4)
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 25_000_000,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoAllowFrameReorderingKey: false
            ]
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vIn, sourcePixelBufferAttributes: nil)
        writer.add(vIn)

        guard reader.startReading(), writer.startWriting() else {
            throw reader.error ?? writer.error ?? NSError(domain: "NeuralVideo", code: 34, userInfo: [NSLocalizedDescriptionKey: "Reader/Writer failed"])
        }
        writer.startSession(atSourceTime: .zero)

        var frames: [(CVPixelBuffer, CMTime)] = []
        while let sample = vOut.copyNextSampleBuffer() {
            if let pb = CMSampleBufferGetImageBuffer(sample) {
                frames.append((pb, CMSampleBufferGetPresentationTimeStamp(sample)))
            }
        }

        let maxPrev = max(0, config.previousFrameCount ?? 0)
        let maxNext = max(0, config.nextFrameCount ?? 0)
        let clampedStrength = max(0.0, min(strength, 1.0))

        for i in 0..<frames.count {
            let curr = frames[i]
            var prevFrames: [VTFrameProcessorFrame] = []
            if maxPrev > 0 && i > 0 {
                let startP = max(0, i - maxPrev)
                for pIdx in startP..<i {
                    if let f = VTFrameProcessorFrame(buffer: frames[pIdx].0, presentationTimeStamp: frames[pIdx].1) {
                        prevFrames.append(f)
                    }
                }
            }
            var nextFrames: [VTFrameProcessorFrame] = []
            if maxNext > 0 && i + 1 < frames.count {
                let endN = min(frames.count, i + 1 + maxNext)
                for nIdx in (i + 1)..<endN {
                    if let f = VTFrameProcessorFrame(buffer: frames[nIdx].0, presentationTimeStamp: frames[nIdx].1) {
                        nextFrames.append(f)
                    }
                }
            }

            if prevFrames.isEmpty && nextFrames.isEmpty {
                while !vIn.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 500_000) }
                adaptor.append(curr.0, withPresentationTime: curr.1)
                continue
            }

            var outPB: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, dstPool, &outPB)
            guard let dst = outPB,
                  let srcF = VTFrameProcessorFrame(buffer: curr.0, presentationTimeStamp: curr.1),
                  let dstF = VTFrameProcessorFrame(buffer: dst, presentationTimeStamp: curr.1) else { continue }

            if let params = VTTemporalNoiseFilterParameters(
                sourceFrame: srcF,
                nextFrames: nextFrames,
                previousFrames: prevFrames,
                destinationFrame: dstF,
                filterStrength: clampedStrength,
                hasDiscontinuity: (i == 0)
            ) {
                try await processor.process(parameters: params)
                while !vIn.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 500_000) }
                adaptor.append(dst, withPresentationTime: curr.1)
            }
        }

        vIn.markAsFinished()
        await writer.finishWriting()
        if let err = writer.error { throw err }

        let elapsed = CFAbsoluteTimeGetCurrent() - t0
        let attrs = try? FileManager.default.attributesOfItem(atPath: outputPath)
        let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return RenderStats(
            framesRendered: frames.count,
            elapsedSeconds: elapsed,
            averageFPS: Double(frames.count) / max(elapsed, 0.0001),
            msPerFrame: (elapsed * 1000.0) / max(Double(frames.count), 1.0),
            outputBytes: bytes,
            outputPath: outputPath
        )
    }
}
