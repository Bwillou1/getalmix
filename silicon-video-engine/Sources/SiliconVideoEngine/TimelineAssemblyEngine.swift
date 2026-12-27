import Foundation
@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import CoreGraphics
import CoreText
import ImageIO
import Metal
import Accelerate

public struct TimelineClipSpec: Codable, Sendable {
    public let type: String          // "video", "image", "sim"
    public let path: String?         // file path for video/image
    public let simMode: String?      // "nebula", "caustics", "quantum", "raymarch", "cymatics"
    public let start: Double         // start time on timeline (seconds)
    public let duration: Double      // clip duration on timeline (seconds)
    public let blendMode: String?    // "normal", "add", "screen", "multiply", "overlay"
    public let opacity: Float?
    public let scale: Float?
    public let offsetX: Float?
    public let offsetY: Float?
    public let fadeIn: Double?
    public let fadeOut: Double?
}

public struct AudioTrackSpec: Codable, Sendable {
    public let path: String
    public let start: Double
    public let duration: Double?
    public let volume: Float?
    public let fadeIn: Double?
    public let fadeOut: Double?
}

public struct TitleOverlaySpec: Codable, Sendable {
    public let text: String
    public let start: Double
    public let duration: Double
    public let fontSize: Float?
    public let yNormalized: Float?   // -0.45 .. 0.45
}

public struct TimelineProjectSpec: Codable, Sendable {
    public let width: Int
    public let height: Int
    public let fps: Int
    public let codec: String?
    public let bitrateMbps: Double?
    public let clips: [TimelineClipSpec]
    public let audioTracks: [AudioTrackSpec]?
    public let titles: [TitleOverlaySpec]?
}

/// 100% Native Apple Multi-Track Video + Image + Metal Sim + Text + Audio Mixing Assembly Engine.
public final class TimelineAssemblyEngine: @unchecked Sendable {
    private let metal: MetalProcessor

    public init(metal: MetalProcessor) {
        self.metal = metal
    }

    /// Loads any PNG/JPEG/HEIC/TIFF image via ImageIO into an IOSurface-backed BGRA CVPixelBuffer.
    public static func loadImageBuffer(path: String, targetWidth: Int, targetHeight: Int) -> CVPixelBuffer? {
        let url = URL(fileURLWithPath: path)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        return renderCGImageToPixelBuffer(cgImg, width: targetWidth, height: targetHeight)
    }

    /// Renders crisp 4K vector typography using CoreText + CoreGraphics into a transparent BGRA CVPixelBuffer.
    public static func renderTitleBuffer(text: String, width: Int, height: Int, fontSize: CGFloat = 72) -> CVPixelBuffer? {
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

        let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, fontSize, nil)
        ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 12, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.85))

        let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        ] as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)

        let x = (CGFloat(width) - bounds.width) * 0.5
        let y = CGFloat(height) * 0.12
        ctx.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, ctx)
        return pb
    }

    private static func renderCGImageToPixelBuffer(_ image: CGImage, width: Int, height: Int) -> CVPixelBuffer? {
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
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pb
    }

    private func makePool(width: Int, height: Int) -> CVPixelBufferPool? {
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

    private func parseBlend(_ s: String?) -> BlendMode {
        switch s?.lowercased() {
        case "add": return .add
        case "screen": return .screen
        case "multiply": return .multiply
        case "overlay": return .overlay
        default: return .normal
        }
    }

    /// Assembles a complete multi-track project (Video + Images + Metal Simulations + Titles + Multi-Track Audio Mix)
    /// into a single hardware-encoded MP4/MOV using AVFoundation + Metal 3 + VideoToolbox.
    public func assemble(project: TimelineProjectSpec, outputPath: String) async throws -> RenderStats {
        let t0 = CFAbsoluteTimeGetCurrent()
        let w = project.width
        let h = project.height
        let fps = project.fps
        let codec = VideoCodecOption(rawValue: project.codec ?? "hevc") ?? .hevc
        let bitrateMbps = project.bitrateMbps ?? 25.0

        let maxVideoEnd = project.clips.map { $0.start + $0.duration }.max() ?? 5.0
        let totalFrames = max(1, Int(ceil(maxVideoEnd * Double(fps))))

        // 1) Pre-load image buffers & title buffers
        var imageCache: [Int: CVPixelBuffer] = [:]
        var videoReaders: [Int: (AVAssetReader, AVAssetReaderTrackOutput)] = [:]

        for (idx, clip) in project.clips.enumerated() {
            if clip.type == "image", let p = clip.path,
               let imgPB = Self.loadImageBuffer(path: p, targetWidth: w, targetHeight: h) {
                imageCache[idx] = imgPB
            } else if clip.type == "video", let p = clip.path {
                let asset = AVURLAsset(url: URL(fileURLWithPath: p))
                if let vTrack = try await asset.loadTracks(withMediaType: .video).first {
                    let reader = try AVAssetReader(asset: asset)
                    let out = AVAssetReaderTrackOutput(track: vTrack, outputSettings: [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                        kCVPixelBufferMetalCompatibilityKey as String: true
                    ])
                    reader.add(out)
                    if reader.startReading() {
                        videoReaders[idx] = (reader, out)
                    }
                }
            }
        }

        var titleBuffers: [(TitleOverlaySpec, CVPixelBuffer)] = []
        for title in project.titles ?? [] {
            if let tb = Self.renderTitleBuffer(text: title.text, width: w, height: h, fontSize: CGFloat(title.fontSize ?? 64)) {
                titleBuffers.append((title, tb))
            }
        }

        // 2) Pre-compute vDSP FFT Audio-Reactive Bass/Treble Envelope if an audio track is present
        var audioEnvelope: [AudioFrameEnergy]? = nil
        if let firstAudio = project.audioTracks?.first {
            audioEnvelope = try? await AudioEnginePro.extractSpectrumEnvelope(
                audioPath: firstAudio.path, fps: fps, totalFrames: totalFrames
            )
        }

        // 3) Setup temporary video-only output (or direct output if no audio)
        let hasAudio = !(project.audioTracks ?? []).isEmpty
        let videoOnlyURL = hasAudio
            ? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("sve_asm_\(UUID().uuidString).mp4")
            : URL(fileURLWithPath: outputPath)
        try? FileManager.default.removeItem(at: videoOnlyURL)

        let writer = try AVAssetWriter(outputURL: videoOnlyURL, fileType: (codec == .prores422) ? .mov : .mp4)
        let vSettings: [String: Any] = [
            AVVideoCodecKey: codec.avCodecType,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(bitrateMbps * 1_000_000),
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoAllowFrameReorderingKey: false
            ]
        ]
        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: vSettings)
        vInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: vInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: w,
                kCVPixelBufferHeightKey as String: h,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
            ]
        )
        writer.add(vInput)
        guard writer.startWriting() else {
            throw writer.error ?? NSError(domain: "TimelineAssembly", code: 1, userInfo: [NSLocalizedDescriptionKey: "Writer failed"])
        }
        writer.startSession(atSourceTime: .zero)

        guard let pool = adaptor.pixelBufferPool ?? makePool(width: w, height: h) else {
            throw NSError(domain: "TimelineAssembly", code: 2, userInfo: [NSLocalizedDescriptionKey: "Pool failed"])
        }

        // Reusable scratch buffers for Metal multi-track compositing
        var bufA: CVPixelBuffer?
        var bufB: CVPixelBuffer?
        var simScratch: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &bufA)
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &bufB)
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &simScratch)
        guard let ping = bufA, let pong = bufB, let simBuf = simScratch else {
            throw NSError(domain: "TimelineAssembly", code: 3, userInfo: [NSLocalizedDescriptionKey: "Scratch buffer failed"])
        }

        // 3) Render every frame on M4 Metal GPU
        for f in 0..<totalFrames {
            let t = Double(f) / Double(fps)
            var currentBase = ping
            var currentOut = pong

            // Clear base to black
            CVPixelBufferLockBaseAddress(currentBase, [])
            if let baseAddr = CVPixelBufferGetBaseAddress(currentBase) {
                memset(baseAddr, 0, CVPixelBufferGetBytesPerRow(currentBase) * h)
            }
            CVPixelBufferUnlockBaseAddress(currentBase, [])

            for (idx, clip) in project.clips.enumerated() {
                guard t >= clip.start && t < clip.start + clip.duration else { continue }
                let localT = t - clip.start

                // Compute fade-in / fade-out opacity
                var alpha = clip.opacity ?? 1.0
                if let fi = clip.fadeIn, fi > 0, localT < fi {
                    alpha *= Float(localT / fi)
                }
                if let fo = clip.fadeOut, fo > 0, (clip.duration - localT) < fo {
                    alpha *= Float(max(0, (clip.duration - localT) / fo))
                }

                var layerPB: CVPixelBuffer?
                if clip.type == "sim" {
                    let mode = SimMode(name: clip.simMode ?? "nebula") ?? .nebula
                    let energy = (audioEnvelope != nil && f < audioEnvelope!.count) ? audioEnvelope![f] : AudioFrameEnergy(bass: 0, treble: 0)
                    metal.renderSimulationFrame(
                        into: simBuf, time: Float(localT), mode: mode,
                        audioBass: energy.bass, audioTreble: energy.treble
                    )
                    layerPB = simBuf
                } else if clip.type == "image" {
                    layerPB = imageCache[idx]
                } else if clip.type == "video", let (_, vOut) = videoReaders[idx] {
                    if let sample = vOut.copyNextSampleBuffer() {
                        layerPB = CMSampleBufferGetImageBuffer(sample)
                    }
                }

                if let srcPB = layerPB {
                    let sc = clip.scale ?? 1.0
                    metal.composite(
                        base: currentBase,
                        overlay: srcPB,
                        output: currentOut,
                        opacity: alpha,
                        scaleX: sc,
                        scaleY: sc,
                        offsetX: clip.offsetX ?? 0.0,
                        offsetY: clip.offsetY ?? 0.0,
                        blendMode: parseBlend(clip.blendMode)
                    )
                    swap(&currentBase, &currentOut)
                }
            }

            // Composite active title overlays
            for (title, tb) in titleBuffers {
                if t >= title.start && t < title.start + title.duration {
                    metal.composite(
                        base: currentBase,
                        overlay: tb,
                        output: currentOut,
                        opacity: 1.0,
                        offsetY: title.yNormalized ?? 0.0,
                        blendMode: .normal
                    )
                    swap(&currentBase, &currentOut)
                }
            }

            while !vInput.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 500_000)
            }
            let pts = CMTime(value: CMTimeValue(f), timescale: CMTimeScale(fps))
            adaptor.append(currentBase, withPresentationTime: pts)
        }

        vInput.markAsFinished()
        await writer.finishWriting()
        if let err = writer.error { throw err }

        // 4) Mix Multi-Track Audio (with Volume Ramps / Fades) via AVMutableComposition + AVAssetExportSession
        if hasAudio, let aTracks = project.audioTracks {
            let comp = AVMutableComposition()
            let vidAsset = AVURLAsset(url: videoOnlyURL)
            if let vTrack = try await vidAsset.loadTracks(withMediaType: .video).first {
                let compV = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
                let vDur = try await vidAsset.load(.duration)
                try compV?.insertTimeRange(CMTimeRange(start: .zero, duration: vDur), of: vTrack, at: .zero)
            }

            var mixParams: [AVMutableAudioMixInputParameters] = []
            for at in aTracks {
                let aAsset = AVURLAsset(url: URL(fileURLWithPath: at.path))
                if let srcATrack = try await aAsset.loadTracks(withMediaType: .audio).first,
                   let compA = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                    let fullDur = try await aAsset.load(.duration).seconds
                    let useDur = min(at.duration ?? maxVideoEnd, fullDur)
                    let startCM = CMTime(seconds: at.start, preferredTimescale: 600)
                    let durCM = CMTime(seconds: useDur, preferredTimescale: 600)
                    try compA.insertTimeRange(CMTimeRange(start: .zero, duration: durCM), of: srcATrack, at: startCM)

                    let params = AVMutableAudioMixInputParameters(track: compA)
                    let vol = at.volume ?? 1.0
                    params.setVolume(vol, at: startCM)
                    if let fi = at.fadeIn, fi > 0 {
                        params.setVolumeRamp(fromStartVolume: 0.0, toEndVolume: vol, timeRange: CMTimeRange(start: startCM, duration: CMTime(seconds: fi, preferredTimescale: 600)))
                    }
                    if let fo = at.fadeOut, fo > 0, useDur > fo {
                        let foStart = CMTime(seconds: at.start + useDur - fo, preferredTimescale: 600)
                        params.setVolumeRamp(fromStartVolume: vol, toEndVolume: 0.0, timeRange: CMTimeRange(start: foStart, duration: CMTime(seconds: fo, preferredTimescale: 600)))
                    }
                    mixParams.append(params)
                }
            }

            let audioMix = AVMutableAudioMix()
            audioMix.inputParameters = mixParams

            let finalURL = URL(fileURLWithPath: outputPath)
            try? FileManager.default.removeItem(at: finalURL)
            guard let exporter = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetHighestQuality) else {
                throw NSError(domain: "TimelineAssembly", code: 4, userInfo: [NSLocalizedDescriptionKey: "Audio mix export failed"])
            }
            exporter.outputURL = finalURL
            exporter.outputFileType = .mp4
            exporter.audioMix = audioMix
            await exporter.export()
            try? FileManager.default.removeItem(at: videoOnlyURL)
            if let err = exporter.error { throw err }
        }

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
}
