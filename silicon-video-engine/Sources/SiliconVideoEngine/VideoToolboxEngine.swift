import Foundation
import AVFoundation
import CoreVideo
import CoreMedia
import VideoToolbox

public enum VideoCodecOption: String, Sendable {
    case h264
    case hevc
    case hevc10
    case prores422

    public var avCodecType: AVVideoCodecType {
        switch self {
        case .h264: return .h264
        case .hevc, .hevc10: return .hevc
        case .prores422: return .proRes422
        }
    }

    public var fileExtension: String {
        switch self {
        case .prores422: return "mov"
        default: return "mp4"
        }
    }
}

public struct RenderStats: Sendable {
    public let framesRendered: Int
    public let elapsedSeconds: Double
    public let averageFPS: Double
    public let msPerFrame: Double
    public let outputBytes: Int64
    public let outputPath: String
}

public final class VideoToolboxEngine: @unchecked Sendable {
    private let metal: MetalProcessor

    public init(metal: MetalProcessor) {
        self.metal = metal
    }

    private func makePixelBufferPool(width: Int, height: Int) -> CVPixelBufferPool? {
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ]
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pool)
        return pool
    }

    private func makeVideoSettings(
        codec: VideoCodecOption,
        width: Int,
        height: Int,
        fps: Int,
        bitrateMbps: Double
    ) -> [String: Any] {
        var settings: [String: Any] = [
            AVVideoCodecKey: codec.avCodecType,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]

        if codec != .prores422 {
            var compProps: [String: Any] = [
                AVVideoAverageBitRateKey: Int(bitrateMbps * 1_000_000),
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps * 2,
                AVVideoAllowFrameReorderingKey: false
            ]
            if codec == .h264 {
                compProps[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
            } else if codec == .hevc10 {
                compProps[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
            } else if codec == .hevc {
                compProps[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main_AutoLevel as String
            }
            settings[AVVideoCompressionPropertiesKey] = compProps
        }
        return settings
    }

    public func runSimulation(
        outputPath: String,
        width: Int = 1920,
        height: Int = 1080,
        fps: Int = 60,
        durationSeconds: Double = 5.0,
        mode: SimMode = .nebula,
        speed: Float = 1.0,
        intensity: Float = 1.2,
        codec: VideoCodecOption = .hevc,
        bitrateMbps: Double = 25.0
    ) throws -> RenderStats {
        let outURL = URL(fileURLWithPath: outputPath)
        try? FileManager.default.removeItem(at: outURL)

        let fileType: AVFileType = (codec == .prores422) ? .mov : .mp4
        let writer = try AVAssetWriter(outputURL: outURL, fileType: fileType)
        let videoSettings = makeVideoSettings(codec: codec, width: width, height: height, fps: fps, bitrateMbps: bitrateMbps)
        let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        writerInput.expectsMediaDataInRealTime = false

        let sourceAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: writerInput,
            sourcePixelBufferAttributes: sourceAttrs
        )

        guard writer.canAdd(writerInput) else {
            throw NSError(domain: "VideoToolboxEngine", code: 10, userInfo: [NSLocalizedDescriptionKey: "Cannot add AVAssetWriterInput"])
        }
        writer.add(writerInput)

        guard writer.startWriting() else {
            throw writer.error ?? NSError(domain: "VideoToolboxEngine", code: 11, userInfo: [NSLocalizedDescriptionKey: "Writer failed to start"])
        }
        writer.startSession(atSourceTime: .zero)

        let totalFrames = max(1, Int(durationSeconds * Double(fps)))
        let startTime = CFAbsoluteTimeGetCurrent()

        guard let pool = adaptor.pixelBufferPool ?? makePixelBufferPool(width: width, height: height) else {
            throw NSError(domain: "VideoToolboxEngine", code: 12, userInfo: [NSLocalizedDescriptionKey: "Failed to create CVPixelBufferPool"])
        }

        // Quad-buffered async GPU -> VideoToolbox pipeline for M4
        let inFlightSem = DispatchSemaphore(value: 4)
        let encodeQueue = DispatchQueue(label: "com.sve.encode.serial")

        for frameIdx in 0..<totalFrames {
            inFlightSem.wait()

            var pixelBuffer: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer)
            guard status == kCVReturnSuccess, let pb = pixelBuffer else {
                inFlightSem.signal()
                throw NSError(domain: "VideoToolboxEngine", code: 13, userInfo: [NSLocalizedDescriptionKey: "CVPixelBuffer allocation failed"])
            }

            let t = Float(frameIdx) / Float(fps)
            let cmdBuf = metal.enqueueSimulationFrame(into: pb, time: t, speed: speed, intensity: intensity, mode: mode)
            let pts = CMTime(value: CMTimeValue(frameIdx), timescale: CMTimeScale(fps))

            encodeQueue.async {
                cmdBuf?.waitUntilCompleted()
                while !writerInput.isReadyForMoreMediaData {
                    Thread.sleep(forTimeInterval: 0.0005)
                }
                adaptor.append(pb, withPresentationTime: pts)
                inFlightSem.signal()
            }
        }

        encodeQueue.sync {}

        writerInput.markAsFinished()
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting {
            sem.signal()
        }
        sem.wait()

        if let err = writer.error {
            throw err
        }

        let elapsed = CFAbsoluteTimeGetCurrent() - startTime
        let attrs = try? FileManager.default.attributesOfItem(atPath: outputPath)
        let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

        return RenderStats(
            framesRendered: totalFrames,
            elapsedSeconds: elapsed,
            averageFPS: Double(totalFrames) / max(elapsed, 0.0001),
            msPerFrame: (elapsed * 1000.0) / Double(totalFrames),
            outputBytes: bytes,
            outputPath: outputPath
        )
    }

    public func enhanceVideo(
        inputPath: String,
        outputPath: String,
        targetWidth: Int? = nil,
        targetHeight: Int? = nil,
        grade: GradeConfig = GradeConfig(),
        codec: VideoCodecOption = .hevc,
        bitrateMbps: Double = 25.0
    ) async throws -> RenderStats {
        let inURL = URL(fileURLWithPath: inputPath)
        let outURL = URL(fileURLWithPath: outputPath)
        try? FileManager.default.removeItem(at: outURL)

        let asset = AVURLAsset(url: inURL)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let vTrack = videoTracks.first else {
            throw NSError(domain: "VideoToolboxEngine", code: 20, userInfo: [NSLocalizedDescriptionKey: "No video track found in \(inputPath)"])
        }

        let naturalSize = try await vTrack.load(.naturalSize)
        let nominalFPS = try await vTrack.load(.nominalFrameRate)
        let outW = targetWidth ?? Int(naturalSize.width)
        let outH = targetHeight ?? Int(naturalSize.height)
        let fps = max(1, Int(round(nominalFPS)))

        let reader = try AVAssetReader(asset: asset)
        let readerOutputSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ]
        let vReaderOutput = AVAssetReaderTrackOutput(track: vTrack, outputSettings: readerOutputSettings)
        vReaderOutput.alwaysCopiesSampleData = false
        reader.add(vReaderOutput)

        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        var aReaderOutput: AVAssetReaderTrackOutput?
        if let aTrack = audioTracks.first {
            let aOut = AVAssetReaderTrackOutput(track: aTrack, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsNonInterleaved: false
            ])
            reader.add(aOut)
            aReaderOutput = aOut
        }

        let fileType: AVFileType = (codec == .prores422) ? .mov : .mp4
        let writer = try AVAssetWriter(outputURL: outURL, fileType: fileType)
        let vSettings = makeVideoSettings(codec: codec, width: outW, height: outH, fps: fps, bitrateMbps: bitrateMbps)
        let vWriterInput = AVAssetWriterInput(mediaType: .video, outputSettings: vSettings)
        vWriterInput.expectsMediaDataInRealTime = false

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: vWriterInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: outW,
                kCVPixelBufferHeightKey as String: outH,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
            ]
        )
        writer.add(vWriterInput)

        var aWriterInput: AVAssetWriterInput?
        if aReaderOutput != nil {
            let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 256_000
            ])
            aIn.expectsMediaDataInRealTime = false
            writer.add(aIn)
            aWriterInput = aIn
        }

        guard reader.startReading(), writer.startWriting() else {
            throw reader.error ?? writer.error ?? NSError(domain: "VideoToolboxEngine", code: 21, userInfo: [NSLocalizedDescriptionKey: "Failed to start reader/writer"])
        }
        writer.startSession(atSourceTime: .zero)

        guard let pool = adaptor.pixelBufferPool ?? makePixelBufferPool(width: outW, height: outH) else {
            throw NSError(domain: "VideoToolboxEngine", code: 22, userInfo: [NSLocalizedDescriptionKey: "Failed to create output pixel buffer pool"])
        }

        let startTime = CFAbsoluteTimeGetCurrent()
        var frameCount = 0

        // Pump audio concurrently on a background queue so AVAssetWriter interleaves A/V without stalling
        let audioDone = DispatchGroup()
        if let aOut = aReaderOutput, let aIn = aWriterInput {
            audioDone.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                while let aSample = aOut.copyNextSampleBuffer() {
                    while !aIn.isReadyForMoreMediaData {
                        Thread.sleep(forTimeInterval: 0.001)
                    }
                    aIn.append(aSample)
                }
                aIn.markAsFinished()
                audioDone.leave()
            }
        }

        // Process video frames on Metal GPU
        while let sample = vReaderOutput.copyNextSampleBuffer() {
            guard let inPB = CMSampleBufferGetImageBuffer(sample) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)

            while !vWriterInput.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 500_000)
            }

            var outPB: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outPB)
            guard let dst = outPB else { continue }

            metal.processFrame(input: inPB, output: dst, grade: grade)
            adaptor.append(dst, withPresentationTime: pts)
            frameCount += 1
        }
        vWriterInput.markAsFinished()

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            audioDone.notify(queue: .global()) { cont.resume() }
        }

        await writer.finishWriting()

        if let err = writer.error { throw err }

        let elapsed = CFAbsoluteTimeGetCurrent() - startTime
        let attrs = try? FileManager.default.attributesOfItem(atPath: outputPath)
        let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

        return RenderStats(
            framesRendered: frameCount,
            elapsedSeconds: elapsed,
            averageFPS: Double(frameCount) / max(elapsed, 0.0001),
            msPerFrame: (elapsed * 1000.0) / max(Double(frameCount), 1.0),
            outputBytes: bytes,
            outputPath: outputPath
        )
    }
}
