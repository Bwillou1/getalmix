import Foundation
@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import CoreGraphics
import CoreText
import Accelerate
import Metal

public struct SRTCue: Sendable {
    public let index: Int
    public let start: Double
    public let end: Double
    public let text: String
}

public struct AutoCutSilenceResult: Sendable {
    public let outputPath: String
    public let originalDuration: Double
    public let keptDuration: Double
    public let removedDuration: Double
    public let segmentsKept: Int
    public let elapsedSeconds: Double
}

public enum StudioWowEngine {

    // MARK: - 1. Parse SRT Subtitles
    public static func parseSRT(path: String) throws -> [SRTCue] {
        let content = try String(contentsOfFile: path, encoding: .utf8)
            .replacingOccurrences(of: "\r\n", with: "\n")
        let blocks = content.components(separatedBy: "\n\n")
        var cues: [SRTCue] = []

        for block in blocks {
            let lines = block.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard lines.count >= 2 else { continue }
            var timeLineIdx = 0
            var idx = cues.count + 1
            if let parsedIdx = Int(lines[0]) {
                idx = parsedIdx
                timeLineIdx = 1
            }
            guard timeLineIdx < lines.count else { continue }
            let timeLine = lines[timeLineIdx]
            let parts = timeLine.components(separatedBy: "-->")
            guard parts.count == 2 else { continue }
            let startSec = parseSRTTime(parts[0].trimmingCharacters(in: .whitespaces))
            let endSec = parseSRTTime(parts[1].trimmingCharacters(in: .whitespaces))
            let textLines = lines.dropFirst(timeLineIdx + 1)
            let text = textLines.joined(separator: " ")
            if endSec > startSec && !text.isEmpty {
                cues.append(SRTCue(index: idx, start: startSec, end: endSec, text: text))
            }
        }
        return cues
    }

    private static func parseSRTTime(_ str: String) -> Double {
        let clean = str.replacingOccurrences(of: ",", with: ".")
        let parts = clean.split(separator: ":")
        guard parts.count == 3,
              let h = Double(parts[0]),
              let m = Double(parts[1]),
              let s = Double(parts[2]) else { return 0 }
        return h * 3600.0 + m * 60.0 + s
    }

    // MARK: - 2. Render Crisp 4K Pill Subtitle Overlay via CoreText + CoreGraphics
    public static func renderSubtitleOverlay(text: String, width: Int, height: Int, fontSize: CGFloat? = nil) -> CVPixelBuffer? {
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ]
        var pbOpt: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pbOpt)
        guard let pb = pbOpt else { return nil }

        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }

        let bpr = CVPixelBufferGetBytesPerRow(pb)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: base, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: bpr, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }

        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))

        let size = fontSize ?? max(34.0, CGFloat(min(width, height)) * 0.048)
        let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, size, nil)
        let upper = text.trimmingCharacters(in: .whitespacesAndNewlines)

        let attrDict: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: CGColor(red: 1.0, green: 0.96, blue: 0.25, alpha: 1.0) // Viral yellow highlight
        ]
        let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, upper as CFString, attrDict as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)

        let padX: CGFloat = size * 0.55
        let padY: CGFloat = size * 0.28
        let maxTextW = CGFloat(width) * 0.86
        let drawW = min(bounds.width, maxTextW)
        let boxW = drawW + padX * 2
        let boxH = bounds.height + padY * 2
        let boxX = (CGFloat(width) - boxW) * 0.5
        let boxY = CGFloat(height) * 0.14

        // Rounded translucent dark pill behind caption
        let pillRect = CGRect(x: boxX, y: boxY, width: boxW, height: boxH)
        let pillPath = CGPath(roundedRect: pillRect, cornerWidth: size * 0.35, cornerHeight: size * 0.35, transform: nil)
        ctx.setFillColor(CGColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 0.78))
        ctx.addPath(pillPath)
        ctx.fillPath()

        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 8, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.9))
        let scale = bounds.width > maxTextW ? (maxTextW / bounds.width) : 1.0
        ctx.saveGState()
        let textX = (CGFloat(width) - bounds.width * scale) * 0.5
        let textY = boxY + padY - bounds.origin.y
        ctx.translateBy(x: textX, y: textY)
        ctx.scaleBy(x: scale, y: scale)
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.restoreGState()
        return pb
    }

    // MARK: - 3. GPU-Accelerated Animated Subtitle Burning (`sve burn-subs`)
    public static func burnSubtitles(
        inputPath: String,
        srtPath: String,
        outputPath: String,
        lutPresetOrPath: String? = nil,
        sharpen: Float = 0.25
    ) async throws -> RenderStats {
        let t0 = CFAbsoluteTimeGetCurrent()
        let cues = try parseSRT(path: srtPath)
        let inURL = URL(fileURLWithPath: inputPath)
        let outURL = URL(fileURLWithPath: outputPath)
        try? FileManager.default.removeItem(at: outURL)

        let asset = AVURLAsset(url: inURL)
        guard let vTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw NSError(domain: "StudioWow", code: 1, userInfo: [NSLocalizedDescriptionKey: "No video track found"])
        }
        let size = try await vTrack.load(.naturalSize)
        let fps = max(1, Int(round(try await vTrack.load(.nominalFrameRate))))
        let dur = try await asset.load(.duration).seconds
        let estFrames = max(1, Int(dur * Double(fps)))
        let w = Int(size.width)
        let h = Int(size.height)

        let metal = try MetalProcessor()
        if let lut = lutPresetOrPath {
            try metal.loadLUT(presetOrPath: lut, intensity: 0.85)
        }

        // Pre-render all subtitle pill textures once (blazingly fast!)
        var cueBuffers: [(SRTCue, CVPixelBuffer)] = []
        for cue in cues {
            if let pb = renderSubtitleOverlay(text: cue.text, width: w, height: h) {
                cueBuffers.append((cue, pb))
            }
        }

        let reader = try AVAssetReader(asset: asset)
        let vOut = AVAssetReaderTrackOutput(track: vTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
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

        let writer = try AVAssetWriter(outputURL: outURL, fileType: .mp4)
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 22_000_000,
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
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
            ]
        )
        writer.add(vIn)

        var aIn: AVAssetWriterInput?
        if aOut != nil {
            let ai = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 2
            ])
            writer.add(ai)
            aIn = ai
        }

        guard reader.startReading(), writer.startWriting() else {
            throw reader.error ?? writer.error ?? NSError(domain: "StudioWow", code: 2, userInfo: [NSLocalizedDescriptionKey: "Reader/Writer failed"])
        }
        writer.startSession(atSourceTime: .zero)

        let audioDone = DispatchGroup()
        if let ao = aOut, let ai = aIn {
            audioDone.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                while let s = ao.copyNextSampleBuffer() {
                    while !ai.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.001) }
                    ai.append(s)
                }
                ai.markAsFinished()
                audioDone.leave()
            }
        }

        guard let pool = adaptor.pixelBufferPool else {
            throw NSError(domain: "StudioWow", code: 3, userInfo: [NSLocalizedDescriptionKey: "Pixel buffer pool failed"])
        }
        var gradedOpt: CVPixelBuffer?
        var outOpt: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &gradedOpt)
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outOpt)
        guard let gradedPB = gradedOpt, let outPB = outOpt else {
            throw NSError(domain: "StudioWow", code: 4, userInfo: [NSLocalizedDescriptionKey: "Scratch buffer failed"])
        }

        var grade = GradeConfig()
        grade.sharpen = sharpen
        grade.filmic = (lutPresetOrPath != nil) ? 0.15 : 0.0
        var frameIdx = 0

        while let sample = vOut.copyNextSampleBuffer() {
            guard let inPB = CMSampleBufferGetImageBuffer(sample) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            let t = pts.seconds

            metal.processFrame(input: inPB, output: gradedPB, grade: grade)

            var finalPB = gradedPB
            if let (cue, overlayPB) = cueBuffers.first(where: { t >= $0.0.start && t <= $0.0.end }) {
                let localT = t - cue.start
                let remain = cue.end - t
                // Animated fade + pop-in scale (1.06 -> 1.0 over 0.12s)
                let fade = min(1.0, min(localT / 0.10, remain / 0.10))
                let pop: Float = localT < 0.12 ? (1.06 - Float(localT / 0.12) * 0.06) : 1.0
                metal.composite(
                    base: gradedPB,
                    overlay: overlayPB,
                    output: outPB,
                    opacity: Float(max(0.0, fade)),
                    scaleX: pop,
                    scaleY: pop,
                    blendMode: .normal
                )
                finalPB = outPB
            }

            while !vIn.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 500_000)
            }
            adaptor.append(finalPB, withPresentationTime: pts)
            frameIdx += 1
            if frameIdx % 5 == 0 || frameIdx == estFrames {
                let dt = max(0.001, CFAbsoluteTimeGetCurrent() - t0)
                TerminalUI.progressBar(current: min(frameIdx, estFrames), total: estFrames, fps: Double(frameIdx) / dt, label: "GPU Burn-Subs")
            }
        }
        if frameIdx > 0 { TerminalUI.progressBar(current: frameIdx, total: frameIdx, fps: Double(frameIdx) / max(0.001, CFAbsoluteTimeGetCurrent() - t0), label: "GPU Burn-Subs") }

        vIn.markAsFinished()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            audioDone.notify(queue: .global()) { cont.resume() }
        }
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

    // MARK: - 4. Automatic Silence Removal (`sve autocut-silence`) via Accelerate vDSP
    public static func autoCutSilence(
        inputPath: String,
        outputPath: String,
        thresholdDB: Float = -35.0,
        minSilenceSeconds: Double = 0.45,
        paddingSeconds: Double = 0.08
    ) async throws -> AutoCutSilenceResult {
        let t0 = CFAbsoluteTimeGetCurrent()
        let inURL = URL(fileURLWithPath: inputPath)
        let outURL = URL(fileURLWithPath: outputPath)
        try? FileManager.default.removeItem(at: outURL)

        let asset = AVURLAsset(url: inURL)
        let totalDur = try await asset.load(.duration).seconds
        guard let aTrack = try await asset.loadTracks(withMediaType: .audio).first else {
            throw NSError(domain: "StudioWow", code: 10, userInfo: [NSLocalizedDescriptionKey: "No audio track found for silence detection"])
        }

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
        guard reader.startReading() else {
            throw reader.error ?? NSError(domain: "StudioWow", code: 11, userInfo: [NSLocalizedDescriptionKey: "Audio read failed"])
        }

        // Analyze 50ms windows with Accelerate vDSP_rmsqv
        var samples: [Float] = []
        while let sb = out.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sb) else { continue }
            var len = 0
            var ptr: UnsafeMutablePointer<Int8>?
            CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr)
            guard let raw = ptr, len > 0 else { continue }
            let count = len / MemoryLayout<Float>.stride
            samples.append(contentsOf: UnsafeBufferPointer(start: UnsafeRawPointer(raw).assumingMemoryBound(to: Float.self), count: count))
        }

        let winSize = 800 // 50ms @ 16kHz
        let winDur = 0.05
        var isActive: [Bool] = []
        var offset = 0
        while offset + winSize <= samples.count {
            var rms: Float = 0
            samples[offset..<(offset + winSize)].withUnsafeBufferPointer { buf in
                vDSP_rmsqv(buf.baseAddress!, 1, &rms, vDSP_Length(winSize))
            }
            let db = 20.0 * log10(max(rms, 1e-6))
            isActive.append(db >= thresholdDB)
            offset += winSize
        }

        // Build active speech intervals
        var rawRanges: [(Double, Double)] = []
        var segStart: Double?
        for (i, active) in isActive.enumerated() {
            let t = Double(i) * winDur
            if active && segStart == nil {
                segStart = max(0, t - paddingSeconds)
            } else if !active, let s = segStart {
                let e = min(totalDur, t + paddingSeconds)
                rawRanges.append((s, e))
                segStart = nil
            }
        }
        if let s = segStart {
            rawRanges.append((s, totalDur))
        }

        // Merge intervals separated by less than minSilenceSeconds
        var merged: [(Double, Double)] = []
        for r in rawRanges {
            if let last = merged.last, r.0 - last.1 < minSilenceSeconds {
                merged[merged.count - 1].1 = max(last.1, r.1)
            } else {
                merged.append(r)
            }
        }
        if merged.isEmpty {
            merged = [(0, totalDur)]
        }

        // Assemble kept ranges natively with AVMutableComposition + Passthrough export
        let comp = AVMutableComposition()
        let vTrack = try await asset.loadTracks(withMediaType: .video).first
        let compV = vTrack != nil ? comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) : nil
        let compA = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)

        var cursor = CMTime.zero
        var keptDur = 0.0
        for (s, e) in merged where e > s + 0.05 {
            let range = CMTimeRange(start: CMTime(seconds: s, preferredTimescale: 600), end: CMTime(seconds: e, preferredTimescale: 600))
            if let cv = compV, let vt = vTrack {
                try cv.insertTimeRange(range, of: vt, at: cursor)
            }
            try compA?.insertTimeRange(range, of: aTrack, at: cursor)
            cursor = cursor + range.duration
            keptDur += (e - s)
        }

        guard let exporter = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetHighestQuality) else {
            throw NSError(domain: "StudioWow", code: 12, userInfo: [NSLocalizedDescriptionKey: "Export session failed"])
        }
        exporter.outputURL = outURL
        exporter.outputFileType = .mp4
        await exporter.export()
        if let err = exporter.error { throw err }

        return AutoCutSilenceResult(
            outputPath: outputPath,
            originalDuration: totalDur,
            keptDuration: keptDur,
            removedDuration: max(0, totalDur - keptDur),
            segmentsKept: merged.count,
            elapsedSeconds: CFAbsoluteTimeGetCurrent() - t0
        )
    }
}
