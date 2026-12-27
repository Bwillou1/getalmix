import Foundation
@preconcurrency import AVFoundation
import CoreMedia
import VideoToolbox
import Accelerate

public struct SmartCutResult: Sendable {
    public let outputPath: String
    public let mode: String
    public let durationSeconds: Double
    public let elapsedSeconds: Double
    public let keyframesUsed: Int
    public let reencodedBoundarySeconds: Double
}

public struct SceneCut: Sendable {
    public let frame: Int
    public let timestamp: Double
    public let deltaScore: Float
}

/// 100% Native Apple AVFoundation + CoreMedia + VideoToolbox + Accelerate Smart Cut Engine.
/// Zero external ffmpeg/ffprobe dependencies.
public enum SmartCutEngine {

    public static func smartCut(
        inputPath: String,
        outputPath: String,
        start: Double,
        end: Double
    ) async throws -> SmartCutResult {
        let t0 = CFAbsoluteTimeGetCurrent()
        guard end > start else {
            throw NSError(domain: "SmartCut", code: 1, userInfo: [NSLocalizedDescriptionKey: "End time must be greater than start time"])
        }

        let inURL = URL(fileURLWithPath: inputPath)
        let outURL = URL(fileURLWithPath: outputPath)
        try? FileManager.default.removeItem(at: outURL)

        let asset = AVURLAsset(url: inURL)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let vTrack = videoTracks.first else {
            throw NSError(domain: "SmartCut", code: 2, userInfo: [NSLocalizedDescriptionKey: "No video track found"])
        }

        // 1) Native CoreMedia Keyframe (Sync Sample) Inspection via compressed AVAssetReader
        let kfReader = try AVAssetReader(asset: asset)
        let kfOutput = AVAssetReaderTrackOutput(track: vTrack, outputSettings: nil)
        kfReader.add(kfOutput)
        guard kfReader.startReading() else {
            throw kfReader.error ?? NSError(domain: "SmartCut", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to read compressed samples"])
        }

        var keyframes: [Double] = []
        while let sample = kfOutput.copyNextSampleBuffer() {
            let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
            let isNotSync = (attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
            if !isNotSync {
                keyframes.append(pts)
            }
        }
        kfReader.cancelReading()

        let nextKF = keyframes.first { $0 >= start - 0.001 }

        // Case 1: Start is already aligned on a Keyframe -> 100% Native Lossless Passthrough!
        if let kf = nextKF, abs(kf - start) <= 0.005 {
            try await exportPassthrough(asset: asset, start: start, end: end, outputURL: outURL)
            return SmartCutResult(
                outputPath: outputPath,
                mode: "100% Native Lossless Passthrough (AVFoundation)",
                durationSeconds: end - start,
                elapsedSeconds: CFAbsoluteTimeGetCurrent() - t0,
                keyframesUsed: keyframes.count,
                reencodedBoundarySeconds: 0.0
            )
        }

        // Case 2: Native Smart Cut (VideoToolbox re-encode [start, nextKF) + Lossless Passthrough [nextKF, end])
        if let kf = nextKF, kf < end - 0.05 {
            let workDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("sve_native_cut_\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: workDir) }

            let headURL = workDir.appendingPathComponent("head.mp4")
            let bodyURL = workDir.appendingPathComponent("body.mp4")

            try await encodeSegmentVideoToolbox(asset: asset, start: start, end: kf, outputURL: headURL)
            try await exportPassthrough(asset: asset, start: kf, end: end, outputURL: bodyURL)

            // Stitch losslessly using AVMutableComposition + AVAssetExportPresetPassthrough
            let comp = AVMutableComposition()
            let headAsset = AVURLAsset(url: headURL)
            let bodyAsset = AVURLAsset(url: bodyURL)

            let headDur = try await headAsset.load(.duration)
            let bodyDur = try await bodyAsset.load(.duration)

            try await comp.insertTimeRange(CMTimeRange(start: .zero, duration: headDur), of: headAsset, at: .zero)
            try await comp.insertTimeRange(CMTimeRange(start: .zero, duration: bodyDur), of: bodyAsset, at: headDur)

            guard let exporter = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetPassthrough) else {
                throw NSError(domain: "SmartCut", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to create AVAssetExportSession"])
            }
            exporter.outputURL = outURL
            exporter.outputFileType = .mp4
            await exporter.export()
            if let err = exporter.error { throw err }

            return SmartCutResult(
                outputPath: outputPath,
                mode: "100% Native Smart Cut (VideoToolbox Boundary + Lossless Passthrough)",
                durationSeconds: end - start,
                elapsedSeconds: CFAbsoluteTimeGetCurrent() - t0,
                keyframesUsed: keyframes.count,
                reencodedBoundarySeconds: kf - start
            )
        }

        // Case 3: Entire cut inside a single GOP -> Native VideoToolbox encode
        try await encodeSegmentVideoToolbox(asset: asset, start: start, end: end, outputURL: outURL)
        return SmartCutResult(
            outputPath: outputPath,
            mode: "100% Native Frame-Exact VideoToolbox Cut (Single GOP)",
            durationSeconds: end - start,
            elapsedSeconds: CFAbsoluteTimeGetCurrent() - t0,
            keyframesUsed: keyframes.count,
            reencodedBoundarySeconds: end - start
        )
    }

    private static func exportPassthrough(asset: AVURLAsset, start: Double, end: Double, outputURL: URL) async throws {
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw NSError(domain: "SmartCut", code: 10, userInfo: [NSLocalizedDescriptionKey: "Passthrough export unavailable"])
        }
        exporter.outputURL = outputURL
        exporter.outputFileType = .mp4
        exporter.timeRange = CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 600),
            end: CMTime(seconds: end, preferredTimescale: 600)
        )
        await exporter.export()
        if let err = exporter.error { throw err }
    }

    private static func encodeSegmentVideoToolbox(asset: AVURLAsset, start: Double, end: Double, outputURL: URL) async throws {
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let vTrack = videoTracks.first else { return }
        let size = try await vTrack.load(.naturalSize)
        let fps = try await vTrack.load(.nominalFrameRate)
        let dataRate = try await vTrack.load(.estimatedDataRate)

        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 600),
            end: CMTime(seconds: end, preferredTimescale: 600)
        )
        let vOut = AVAssetReaderTrackOutput(track: vTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        reader.add(vOut)

        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        var aOut: AVAssetReaderTrackOutput?
        if let aTrack = audioTracks.first {
            let ao = AVAssetReaderTrackOutput(track: aTrack, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsNonInterleaved: false
            ])
            reader.add(ao)
            aOut = ao
        }

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: max(Int(dataRate), 10_000_000),
                AVVideoExpectedSourceFrameRateKey: max(Int(round(fps)), 30),
                AVVideoAllowFrameReorderingKey: false
            ]
        ])
        writer.add(vIn)

        var aIn: AVAssetWriterInput?
        if aOut != nil {
            let ai = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 256_000
            ])
            writer.add(ai)
            aIn = ai
        }

        guard reader.startReading(), writer.startWriting() else {
            throw reader.error ?? writer.error ?? NSError(domain: "SmartCut", code: 11, userInfo: [NSLocalizedDescriptionKey: "Reader/Writer failed"])
        }
        let startCM = CMTime(seconds: start, preferredTimescale: 600)
        writer.startSession(atSourceTime: startCM)

        while let sample = vOut.copyNextSampleBuffer() {
            while !vIn.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 500_000)
            }
            vIn.append(sample)
        }
        vIn.markAsFinished()

        if let ao = aOut, let ai = aIn {
            while let aSample = ao.copyNextSampleBuffer() {
                while !ai.isReadyForMoreMediaData {
                    try await Task.sleep(nanoseconds: 500_000)
                }
                ai.append(aSample)
            }
            ai.markAsFinished()
        }

        await writer.finishWriting()
        if let err = writer.error { throw err }
    }

    /// 100% Native Accelerate (vDSP) vectorized scene-change detection on M4 CPU/NEON
    public static func detectScenes(inputPath: String, threshold: Float = 0.20) async throws -> [SceneCut] {
        let asset = AVURLAsset(url: URL(fileURLWithPath: inputPath))
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let vTrack = videoTracks.first else { return [] }

        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: vTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        reader.add(out)
        guard reader.startReading() else { return [] }

        var cuts: [SceneCut] = []
        var prevSample: [Float]?
        var frameIdx = 0

        // Subsample 64x36 grid per frame for ultra-fast vDSP vectorized MAD comparison
        let gridW = 64
        let gridH = 36
        let count = gridW * gridH

        while let sample = out.copyNextSampleBuffer() {
            let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard let pb = CMSampleBufferGetImageBuffer(sample) else { continue }
            CVPixelBufferLockBaseAddress(pb, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }

            let w = CVPixelBufferGetWidth(pb)
            let h = CVPixelBufferGetHeight(pb)
            let bpr = CVPixelBufferGetBytesPerRow(pb)
            guard let base = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self) else { continue }

            var current = [Float](repeating: 0, count: count)
            for gy in 0..<gridH {
                let py = (gy * h) / gridH
                let row = base + py * bpr
                for gx in 0..<gridW {
                    let px = (gx * w) / gridW
                    let offset = px * 4
                    // Fast luma approximation
                    let b = Float(row[offset])
                    let g = Float(row[offset + 1])
                    let r = Float(row[offset + 2])
                    current[gy * gridW + gx] = (0.299 * r + 0.587 * g + 0.114 * b) / 255.0
                }
            }

            if let prev = prevSample {
                var diff = [Float](repeating: 0, count: count)
                vDSP_vsub(prev, 1, current, 1, &diff, 1, vDSP_Length(count))
                var absMean: Float = 0
                vDSP_meamgv(diff, 1, &absMean, vDSP_Length(count))
                if absMean >= threshold {
                    cuts.append(SceneCut(frame: frameIdx, timestamp: pts, deltaScore: absMean))
                }
            }

            prevSample = current
            frameIdx += 1
        }
        return cuts
    }
}
