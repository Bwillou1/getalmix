import Foundation
@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import CoreImage
import Vision
import Accelerate

public struct HighlightClip: Sendable {
    public let index: Int
    public let start: Double
    public let end: Double
    public let energyScore: Float
    public let outputPath: String
}

/// 100% Native Apple Silicon Magic Features:
/// 1. `bgRemove`: Vision Neural Engine Person Segmentation (virtual green screen / cinema bokeh / shader background)
/// 2. `highlights`: Accelerate vDSP Auto-Clipper finding & exporting top viral moments
/// 3. `watchFolder`: Live Magic Drop Folder automatically running AutoMaster 4K or Shorts 9:16
public enum MagicFeaturesEngine {

    // MARK: - 1. Détourage magique / Fond vert sans fond vert (Vision Neural Engine)
    public static func removeOrReplaceBackground(
        inputPath: String,
        outputPath: String,
        mode: String = "bokeh",       // "bokeh", "green", "black", "nebula", "raymarch"
        blurRadius: Float = 28.0
    ) async throws -> RenderStats {
        let t0 = CFAbsoluteTimeGetCurrent()
        let inURL = URL(fileURLWithPath: inputPath)
        let outURL = URL(fileURLWithPath: outputPath)
        try? FileManager.default.removeItem(at: outURL)

        let asset = AVURLAsset(url: inURL)
        guard let vTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw NSError(domain: "MagicFeatures", code: 1, userInfo: [NSLocalizedDescriptionKey: "No video track found"])
        }
        let size = try await vTrack.load(.naturalSize)
        let fps = max(1, Int(round(try await vTrack.load(.nominalFrameRate))))
        let dur = try await asset.load(.duration).seconds
        let estFrames = max(1, Int(dur * Double(fps)))
        let w = Int(size.width)
        let h = Int(size.height)

        let reader = try AVAssetReader(asset: asset)
        let vOut = AVAssetReaderTrackOutput(track: vTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ])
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
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: vIn,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: w,
                kCVPixelBufferHeightKey as String: h,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
            ]
        )
        writer.add(vIn)

        guard reader.startReading(), writer.startWriting() else {
            throw reader.error ?? writer.error ?? NSError(domain: "MagicFeatures", code: 2, userInfo: [NSLocalizedDescriptionKey: "Reader/Writer failed"])
        }
        writer.startSession(atSourceTime: .zero)

        let ciContext = CIContext(options: [.useSoftwareRenderer: false])
        let segRequest = VNGeneratePersonSegmentationRequest()
        segRequest.qualityLevel = .balanced
        segRequest.outputPixelFormat = kCVPixelFormatType_OneComponent8

        let metal: MetalProcessor? = (mode == "nebula" || mode == "raymarch" || mode == "caustics") ? try? MetalProcessor() : nil
        var simPBOpt: CVPixelBuffer?
        if metal != nil {
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: w,
                kCVPixelBufferHeightKey as String: h,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
            ]
            CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &simPBOpt)
        }

        guard let pool = adaptor.pixelBufferPool else {
            throw NSError(domain: "MagicFeatures", code: 3, userInfo: [NSLocalizedDescriptionKey: "Pixel buffer pool failed"])
        }

        var frameIdx = 0
        let extent = CGRect(x: 0, y: 0, width: w, height: h)

        while let sample = vOut.copyNextSampleBuffer() {
            guard let inPB = CMSampleBufferGetImageBuffer(sample) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)

            // Run Vision Person Segmentation on M4 Neural Engine
            let handler = VNImageRequestHandler(cvPixelBuffer: inPB, options: [:])
            try? handler.perform([segRequest])
            let origCI = CIImage(cvPixelBuffer: inPB)

            // Build background image
            let bgCI: CIImage
            if mode == "green" {
                bgCI = CIImage(color: CIColor(red: 0.0, green: 0.85, blue: 0.15)).cropped(to: extent)
            } else if mode == "black" {
                bgCI = CIImage(color: CIColor(red: 0.0, green: 0.0, blue: 0.0)).cropped(to: extent)
            } else if let m = metal, let spb = simPBOpt, let sm = SimMode(name: mode) {
                m.renderSimulationFrame(into: spb, time: Float(pts.seconds), mode: sm)
                bgCI = CIImage(cvPixelBuffer: spb).cropped(to: extent)
            } else {
                // Cinema Bokeh Blur
                bgCI = origCI
                    .clampedToExtent()
                    .applyingGaussianBlur(sigma: Double(blurRadius))
                    .cropped(to: extent)
            }

            let finalCI: CIImage
            if let maskPB = segRequest.results?.first?.pixelBuffer {
                var maskCI = CIImage(cvPixelBuffer: maskPB)
                let sx = CGFloat(w) / maskCI.extent.width
                let sy = CGFloat(h) / maskCI.extent.height
                maskCI = maskCI.transformed(by: CGAffineTransform(scaleX: sx, y: sy)).cropped(to: extent)

                let blend = CIFilter(name: "CIBlendWithMask")!
                blend.setValue(origCI, forKey: kCIInputImageKey)
                blend.setValue(bgCI, forKey: kCIInputBackgroundImageKey)
                blend.setValue(maskCI, forKey: kCIInputMaskImageKey)
                finalCI = blend.outputImage?.cropped(to: extent) ?? origCI
            } else {
                finalCI = origCI
            }

            var outPBOpt: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outPBOpt)
            if let dst = outPBOpt {
                ciContext.render(finalCI, to: dst)
                while !vIn.isReadyForMoreMediaData {
                    try await Task.sleep(nanoseconds: 500_000)
                }
                adaptor.append(dst, withPresentationTime: pts)
            }

            frameIdx += 1
            if frameIdx % 5 == 0 || frameIdx == estFrames {
                let dt = max(0.001, CFAbsoluteTimeGetCurrent() - t0)
                TerminalUI.progressBar(current: min(frameIdx, estFrames), total: estFrames, fps: Double(frameIdx) / dt, label: "Vision BG-Remove")
            }
        }
        if frameIdx > 0 {
            TerminalUI.progressBar(current: frameIdx, total: frameIdx, fps: Double(frameIdx) / max(0.001, CFAbsoluteTimeGetCurrent() - t0), label: "Vision BG-Remove")
        }

        vIn.markAsFinished()
        await writer.finishWriting()
        if let err = writer.error { throw err }

        let elapsed = CFAbsoluteTimeGetCurrent() - t0
        let attrs = try? FileManager.default.attributesOfItem(atPath: outputPath)
        let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return RenderStats(
            framesRendered: frameIdx,
            elapsedSeconds: elapsed,
            averageFPS: Double(frameIdx) / max(elapsed, 0.0001),
            msPerFrame: (elapsed * 1000.0) / max(Double(frameIdx), 1.0),
            outputBytes: bytes,
            outputPath: outputPath
        )
    }

    // MARK: - 2. Auto-Clipper de moments viraux (`sve highlights`)
    public static func extractHighlights(
        inputPath: String,
        outputDir: String,
        clipCount: Int = 3,
        clipDuration: Double = 15.0
    ) async throws -> [HighlightClip] {
        let inURL = URL(fileURLWithPath: inputPath)
        try FileManager.default.createDirectory(atPath: outputDir, withIntermediateDirectories: true)

        let asset = AVURLAsset(url: inURL)
        let totalDur = try await asset.load(.duration).seconds
        let effectiveDur = min(clipDuration, max(1.0, totalDur))

        // Score every 1-second window via Accelerate vDSP audio RMS energy (or uniform if silent)
        let numSecs = max(1, Int(ceil(totalDur)))
        var secScores = [Float](repeating: 0, count: numSecs)

        if let aTrack = try await asset.loadTracks(withMediaType: .audio).first {
            let reader = try AVAssetReader(asset: asset)
            let out = AVAssetReaderTrackOutput(track: aTrack, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 16000,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false
            ])
            reader.add(out)
            if reader.startReading() {
                var pcm: [Float] = []
                while let sb = out.copyNextSampleBuffer() {
                    guard let block = CMSampleBufferGetDataBuffer(sb) else { continue }
                    var len = 0
                    var ptr: UnsafeMutablePointer<Int8>?
                    CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr)
                    guard let raw = ptr, len > 0 else { continue }
                    let count = len / MemoryLayout<Float>.stride
                    pcm.append(contentsOf: UnsafeBufferPointer(start: UnsafeRawPointer(raw).assumingMemoryBound(to: Float.self), count: count))
                }
                let win = 16000
                for s in 0..<numSecs {
                    let start = s * win
                    if start >= pcm.count { break }
                    let end = min(pcm.count, start + win)
                    var rms: Float = 0
                    pcm[start..<end].withUnsafeBufferPointer { buf in
                        vDSP_rmsqv(buf.baseAddress!, 1, &rms, vDSP_Length(end - start))
                    }
                    secScores[s] = rms
                }
            }
        }

        // Compute sliding window scores of length `winLen` seconds
        let winLen = max(1, Int(ceil(effectiveDur)))
        var candidates: [(start: Int, score: Float)] = []
        let maxStart = max(0, numSecs - winLen)
        for s in 0...maxStart {
            let end = min(numSecs, s + winLen)
            var sum: Float = 0
            for k in s..<end { sum += secScores[k] }
            candidates.append((s, sum / Float(max(1, end - s))))
        }
        candidates.sort { $0.score > $1.score }

        // Greedy non-overlapping top-K selection
        var picked: [(start: Double, end: Double, score: Float)] = []
        for c in candidates {
            let s = Double(c.start)
            let e = min(totalDur, s + effectiveDur)
            let overlaps = picked.contains { p in !(e <= p.start || s >= p.end) }
            if !overlaps {
                picked.append((s, e, c.score))
                if picked.count >= max(1, clipCount) { break }
            }
        }

        // Export each viral highlight losslessly/fast via AVAssetExportSession
        var outputs: [HighlightClip] = []
        for (i, p) in picked.enumerated() {
            let outPath = (outputDir as NSString).appendingPathComponent(String(format: "highlight_%02d.mp4", i + 1))
            let outURL = URL(fileURLWithPath: outPath)
            try? FileManager.default.removeItem(at: outURL)

            guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
                continue
            }
            exporter.outputURL = outURL
            exporter.outputFileType = .mp4
            exporter.timeRange = CMTimeRange(
                start: CMTime(seconds: p.start, preferredTimescale: 600),
                end: CMTime(seconds: p.end, preferredTimescale: 600)
            )
            await exporter.export()
            outputs.append(HighlightClip(index: i + 1, start: p.start, end: p.end, energyScore: p.score, outputPath: outPath))
        }
        return outputs
    }

    // MARK: - 3. Dossier magique automatique (`sve watch`)
    public static func watchFolder(
        inputDir: String,
        outputDir: String,
        preset: String = "automaster",  // "automaster" | "shorts"
        lut: String = "tealorange",
        maxSeconds: Double = 0          // 0 = run until Ctrl+C
    ) async throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: inputDir, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: outputDir, withIntermediateDirectories: true)

        let exts: Set<String> = ["mp4", "mov", "m4v"]
        var processed = Set<String>()
        let t0 = CFAbsoluteTimeGetCurrent()

        TerminalUI.banner()
        TerminalUI.box(title: "MAGIC WATCH FOLDER ACTIVE", rows: [
            ("Watch Dir", inputDir),
            ("Output Dir", outputDir),
            ("Preset", preset),
            ("3D LUT", lut),
            ("Stop", "Press Ctrl+C to stop")
        ])

        while true {
            if maxSeconds > 0 && (CFAbsoluteTimeGetCurrent() - t0) >= maxSeconds {
                TerminalUI.ok("Watch timeout reached cleanly.")
                break
            }
            let items = (try? fm.contentsOfDirectory(atPath: inputDir)) ?? []
            for file in items where !file.hasPrefix(".") && !processed.contains(file) {
                let ext = (file as NSString).pathExtension.lowercased()
                guard exts.contains(ext) else { continue }
                let inPath = (inputDir as NSString).appendingPathComponent(file)
                let baseName = (file as NSString).deletingPathExtension
                let outPath = (outputDir as NSString).appendingPathComponent("\(baseName)_\(preset).mp4")

                TerminalUI.step(1, 1, "Detected new video: \(TerminalUI.bold(file)) → \(preset)...")
                do {
                    if preset == "shorts" {
                        let tmpCrop = NSTemporaryDirectory() + "sve_w_crop_\(UUID().uuidString).mp4"
                        defer { try? fm.removeItem(atPath: tmpCrop) }
                        _ = try await SmartCropAndSpeech.smartCropVertical(inputPath: inPath, outputPath: tmpCrop)
                        let metal = try MetalProcessor()
                        try metal.loadLUT(presetOrPath: lut, intensity: 0.85)
                        let vt = VideoToolboxEngine(metal: metal)
                        _ = try await vt.enhanceVideo(inputPath: tmpCrop, outputPath: outPath, grade: GradeConfig(), codec: .hevc)
                    } else {
                        let metal = try MetalProcessor()
                        try metal.loadLUT(presetOrPath: lut, intensity: 0.85)
                        let vt = VideoToolboxEngine(metal: metal)
                        var g = GradeConfig()
                        g.sharpen = 0.40
                        g.filmic = 0.25
                        _ = try await vt.enhanceVideo(inputPath: inPath, outputPath: outPath, targetWidth: 3840, targetHeight: 2160, grade: g, codec: .hevc, bitrateMbps: 40.0)
                    }
                    TerminalUI.ok("Processed → \(outPath)")
                    processed.insert(file)
                } catch {
                    TerminalUI.err("Failed on \(file): \(error.localizedDescription)")
                    processed.insert(file)
                }
            }
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }
}
