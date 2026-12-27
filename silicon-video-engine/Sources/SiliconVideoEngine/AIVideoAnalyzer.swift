import Foundation
@preconcurrency import AVFoundation
import CoreVideo
import CoreMedia
import Vision
import SVECoreCPP

public struct FrameAIReport: Sendable {
    public let framesSampled: Int
    public let averageLuma: Float        // 0..255 (from ARM64 NEON)
    public let minLuma: UInt8
    public let maxLuma: UInt8
    public let dynamicRange: Float
    public let facesDetectedTotal: Int
    public let averageFaceQuality: Float // 0..1 (from Vision VNDetectFaceCaptureQualityRequest)
    public let recommendedExposure: Float
    public let recommendedContrast: Float
    public let recommendedSaturation: Float
    public let recommendedSharpen: Float
    public let recommendedLUT: String
}

/// AI Video Quality, Face & Exposure Analyzer using Vision Neural Engine + ARM64 NEON Luma Stats.
/// Automatically computes optimal color grading parameters (`auto-grade`) from sampled frames.
public enum AIVideoAnalyzer {

    public static func analyze(inputPath: String, maxSamples: Int = 12) async throws -> FrameAIReport {
        let asset = AVURLAsset(url: URL(fileURLWithPath: inputPath))
        let dur = try await asset.load(.duration).seconds
        guard let vTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw NSError(domain: "AIVideoAnalyzer", code: 1, userInfo: [NSLocalizedDescriptionKey: "No video track found"])
        }

        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)

        let sampleCount = max(1, min(maxSamples, Int(max(1, dur))))
        let faceReq = VNDetectFaceRectanglesRequest()
        let qualityReq = VNDetectFaceCaptureQualityRequest()

        var sumLuma: Float = 0
        var globalMin: UInt8 = 255
        var globalMax: UInt8 = 0
        var totalFaces = 0
        var faceQualSum: Float = 0
        var faceQualCount = 0
        var sampled = 0

        for i in 0..<sampleCount {
            let t = dur * (Double(i) + 0.5) / Double(sampleCount)
            let cm = CMTime(seconds: t, preferredTimescale: 600)
            guard let (cgImg, _) = try? await gen.image(at: cm) else { continue }

            // 1) Vision Neural Engine: face count & face capture quality
            let handler = VNImageRequestHandler(cgImage: cgImg, options: [:])
            try? handler.perform([faceReq, qualityReq])
            let faces = faceReq.results?.count ?? 0
            totalFaces += faces
            if let qResults = qualityReq.results {
                for r in qResults {
                    if let q = r.faceCaptureQuality {
                        faceQualSum += q
                        faceQualCount += 1
                    }
                }
            }

            // 2) Fast ARM64 NEON luma stats on sampled frame
            let w = cgImg.width
            let h = cgImg.height
            let cs = CGColorSpaceCreateDeviceGray()
            var gray = [UInt8](repeating: 0, count: w * h)
            let rendered = gray.withUnsafeMutableBytes { raw -> Bool in
                guard let ctx = CGContext(
                    data: raw.baseAddress, width: w, height: h,
                    bitsPerComponent: 8, bytesPerRow: w, space: cs,
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                ) else { return false }
                ctx.draw(cgImg, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            if rendered {
                var mean: Float = 0
                var mn: UInt8 = 0
                var mx: UInt8 = 0
                gray.withUnsafeBufferPointer { buf in
                    sve_neon_luma_stats(buf.baseAddress, w * h, &mean, &mn, &mx)
                }
                sumLuma += mean
                if mn < globalMin { globalMin = mn }
                if mx > globalMax { globalMax = mx }
            }
            sampled += 1
        }

        let avgLuma = sampled > 0 ? (sumLuma / Float(sampled)) : 128.0
        let dynRange = Float(globalMax >= globalMin ? (globalMax - globalMin) : 0)
        let avgFQ = faceQualCount > 0 ? (faceQualSum / Float(faceQualCount)) : 0.0

        // Compute adaptive studio color-grade recommendations
        let targetLuma: Float = 118.0
        let exposure = max(-0.8, min(0.8, (targetLuma - avgLuma) / 140.0))
        let contrast: Float = dynRange < 150 ? 1.20 : (dynRange < 200 ? 1.10 : 1.04)
        let saturation: Float = totalFaces > 0 ? 1.06 : 1.14
        let sharpen: Float = (faceQualCount > 0 && avgFQ < 0.45) ? 0.60 : 0.35
        let lut: String = totalFaces > 0 ? "kodak2383" : (avgLuma < 85 ? "cyberneon" : "tealorange")

        return FrameAIReport(
            framesSampled: sampled,
            averageLuma: avgLuma,
            minLuma: globalMin,
            maxLuma: globalMax,
            dynamicRange: dynRange,
            facesDetectedTotal: totalFaces,
            averageFaceQuality: avgFQ,
            recommendedExposure: exposure,
            recommendedContrast: contrast,
            recommendedSaturation: saturation,
            recommendedSharpen: sharpen,
            recommendedLUT: lut
        )
    }

    public static func printReport(_ r: FrameAIReport) {
        TerminalUI.box(title: "AI VIDEO QUALITY & FACE ANALYSIS", rows: [
            ("Frames Sampled", "\(r.framesSampled)"),
            ("Avg Luma (NEON)", String(format: "%.1f / 255  (min=%u max=%u)", r.averageLuma, r.minLuma, r.maxLuma)),
            ("Dynamic Range", String(format: "%.0f / 255", r.dynamicRange)),
            ("Faces Detected", "\(r.facesDetectedTotal)"),
            ("Face Quality", r.averageFaceQuality > 0 ? String(format: "%.2f / 1.00", r.averageFaceQuality) : "N/A"),
            ("Auto Exposure", String(format: "%+.2f EV", r.recommendedExposure)),
            ("Auto Contrast", String(format: "%.2f×", r.recommendedContrast)),
            ("Auto Saturation", String(format: "%.2f×", r.recommendedSaturation)),
            ("Auto Sharpen", String(format: "%.2f", r.recommendedSharpen)),
            ("Auto 3D LUT", TerminalUI.cyan(r.recommendedLUT))
        ])
    }
}
