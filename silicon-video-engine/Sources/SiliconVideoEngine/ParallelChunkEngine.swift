import Foundation
@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo

/// Av1an-style Parallel GOP-Chunk Multi-Engine Transcoder (100% Native Swift + Metal 3 + VideoToolbox).
/// Splits a video into N independent time chunks, processes & hardware-encodes all N chunks IN PARALLEL
/// across Apple Silicon M4 CPU/GPU/Media Engine pipelines, then stitches losslessly with AVAssetExportPresetPassthrough.
public enum ParallelChunkEngine {

    public static func turboEnhance(
        inputPath: String,
        outputPath: String,
        workers: Int = 4,
        targetWidth: Int? = nil,
        targetHeight: Int? = nil,
        grade: GradeConfig = GradeConfig(),
        lutPresetOrPath: String? = nil,
        codec: VideoCodecOption = .hevc,
        bitrateMbps: Double = 30.0
    ) async throws -> RenderStats {
        let t0 = CFAbsoluteTimeGetCurrent()
        let inURL = URL(fileURLWithPath: inputPath)
        let outURL = URL(fileURLWithPath: outputPath)
        try? FileManager.default.removeItem(at: outURL)

        let asset = AVURLAsset(url: inURL)
        let totalDur = try await asset.load(.duration).seconds
        guard let vTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw NSError(domain: "ParallelChunk", code: 1, userInfo: [NSLocalizedDescriptionKey: "No video track"])
        }
        let naturalSize = try await vTrack.load(.naturalSize)
        let nominalFPS = max(1, Int(round(try await vTrack.load(.nominalFrameRate))))
        let outW = targetWidth ?? Int(naturalSize.width)
        let outH = targetHeight ?? Int(naturalSize.height)

        let numWorkers = max(1, min(workers, 8))
        let chunkDur = totalDur / Double(numWorkers)

        let workDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("sve_turbo_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        // Dispatch all N chunks in parallel!
        let chunkResults: [(Int, URL, Int)] = try await withThrowingTaskGroup(of: (Int, URL, Int).self) { group in
            for idx in 0..<numWorkers {
                let startSec = Double(idx) * chunkDur
                let endSec = (idx == numWorkers - 1) ? totalDur : Double(idx + 1) * chunkDur
                let chunkURL = workDir.appendingPathComponent("chunk_\(idx).mp4")

                group.addTask {
                    let metal = try MetalProcessor()
                    if let lutSpec = lutPresetOrPath {
                        try metal.loadLUT(presetOrPath: lutSpec)
                    }
                    let frames = try await processChunk(
                        inputURL: inURL,
                        outputURL: chunkURL,
                        startSec: startSec,
                        endSec: endSec,
                        outW: outW,
                        outH: outH,
                        fps: nominalFPS,
                        grade: grade,
                        codec: codec,
                        bitrateMbps: bitrateMbps,
                        metal: metal
                    )
                    return (idx, chunkURL, frames)
                }
            }

            var collected: [(Int, URL, Int)] = []
            for try await res in group {
                collected.append(res)
            }
            return collected.sorted { $0.0 < $1.0 }
        }

        // Losslessly stitch all chunks + original audio track via AVMutableComposition + Passthrough!
        let comp = AVMutableComposition()
        guard let compV = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw NSError(domain: "ParallelChunk", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create video composition track"])
        }

        var cursor = CMTime.zero
        var totalFrames = 0
        for (_, cURL, fCount) in chunkResults {
            let cAsset = AVURLAsset(url: cURL)
            if let cTrack = try await cAsset.loadTracks(withMediaType: .video).first {
                let cDur = try await cAsset.load(.duration)
                try compV.insertTimeRange(CMTimeRange(start: .zero, duration: cDur), of: cTrack, at: cursor)
                cursor = cursor + cDur
            }
            totalFrames += fCount
        }

        // Preserve original audio losslessly if present
        if let srcAudio = try await asset.loadTracks(withMediaType: .audio).first,
           let compA = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let aDur = min(cursor, try await asset.load(.duration))
            try compA.insertTimeRange(CMTimeRange(start: .zero, duration: aDur), of: srcAudio, at: .zero)
        }

        guard let exporter = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetPassthrough) else {
            throw NSError(domain: "ParallelChunk", code: 3, userInfo: [NSLocalizedDescriptionKey: "Passthrough stitch failed"])
        }
        exporter.outputURL = outURL
        exporter.outputFileType = (codec == .prores422) ? .mov : .mp4
        await exporter.export()
        if let err = exporter.error { throw err }

        let elapsed = CFAbsoluteTimeGetCurrent() - t0
        let attrs = try? FileManager.default.attributesOfItem(atPath: outputPath)
        let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return RenderStats(
            framesRendered: totalFrames,
            elapsedSeconds: elapsed,
            averageFPS: Double(totalFrames) / max(elapsed, 0.0001),
            msPerFrame: (elapsed * 1000.0) / max(Double(totalFrames), 1.0),
            outputBytes: bytes,
            outputPath: outputPath
        )
    }

    private static func processChunk(
        inputURL: URL,
        outputURL: URL,
        startSec: Double,
        endSec: Double,
        outW: Int,
        outH: Int,
        fps: Int,
        grade: GradeConfig,
        codec: VideoCodecOption,
        bitrateMbps: Double,
        metal: MetalProcessor
    ) async throws -> Int {
        let asset = AVURLAsset(url: inputURL)
        guard let vTrack = try await asset.loadTracks(withMediaType: .video).first else { return 0 }

        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: startSec, preferredTimescale: 600),
            end: CMTime(seconds: endSec, preferredTimescale: 600)
        )
        let vOut = AVAssetReaderTrackOutput(track: vTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ])
        vOut.alwaysCopiesSampleData = false
        reader.add(vOut)

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: (codec == .prores422) ? .mov : .mp4)
        var vSettings: [String: Any] = [
            AVVideoCodecKey: codec.avCodecType,
            AVVideoWidthKey: outW,
            AVVideoHeightKey: outH
        ]
        if codec != .prores422 {
            vSettings[AVVideoCompressionPropertiesKey] = [
                AVVideoAverageBitRateKey: Int(bitrateMbps * 1_000_000),
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoAllowFrameReorderingKey: false
            ]
        }
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: vSettings)
        vIn.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: vIn,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: outW,
                kCVPixelBufferHeightKey as String: outH,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
            ]
        )
        writer.add(vIn)

        guard reader.startReading(), writer.startWriting() else {
            throw reader.error ?? writer.error ?? NSError(domain: "ParallelChunk", code: 10, userInfo: [NSLocalizedDescriptionKey: "Chunk reader/writer failed"])
        }
        let startCM = CMTime(seconds: startSec, preferredTimescale: 600)
        writer.startSession(atSourceTime: .zero)

        guard let pool = adaptor.pixelBufferPool else { return 0 }
        var frames = 0
        while let sample = vOut.copyNextSampleBuffer() {
            guard let inPB = CMSampleBufferGetImageBuffer(sample) else { continue }
            let rawPTS = CMSampleBufferGetPresentationTimeStamp(sample)
            let relPTS = max(.zero, rawPTS - startCM)
            while !vIn.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 500_000)
            }
            var outPB: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outPB)
            guard let dst = outPB else { continue }
            metal.processFrame(input: inPB, output: dst, grade: grade)
            adaptor.append(dst, withPresentationTime: relPTS)
            frames += 1
        }

        vIn.markAsFinished()
        await writer.finishWriting()
        return frames
    }
}
