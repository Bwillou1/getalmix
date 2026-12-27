import Foundation
@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import CoreImage
import Vision
import Speech

/// On-device AI SmartCrop (Vision Neural Engine) & Auto-Captions SRT (Apple Speech).
public enum SmartCropAndSpeech {

    /// Converts a 16:9 landscape video into 9:16 vertical (1080x1920) by tracking faces & salient subjects
    /// on the M4 Neural Engine via Apple's Vision framework + smooth EMA camera panning.
    public static func smartCropVertical(
        inputPath: String,
        outputPath: String,
        outWidth: Int = 1080,
        outHeight: Int = 1920
    ) async throws -> Int {
        let inURL = URL(fileURLWithPath: inputPath)
        let outURL = URL(fileURLWithPath: outputPath)
        try? FileManager.default.removeItem(at: outURL)

        let asset = AVURLAsset(url: inURL)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let vTrack = videoTracks.first else {
            throw NSError(domain: "SmartCrop", code: 1, userInfo: [NSLocalizedDescriptionKey: "No video track found"])
        }
        let fps = try await vTrack.load(.nominalFrameRate)

        let reader = try AVAssetReader(asset: asset)
        let vOut = AVAssetReaderTrackOutput(track: vTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        reader.add(vOut)

        let writer = try AVAssetWriter(outputURL: outURL, fileType: .mp4)
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: outWidth,
            AVVideoHeightKey: outHeight,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 15_000_000,
                AVVideoExpectedSourceFrameRateKey: max(Int(round(fps)), 30)
            ]
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: vIn,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: outWidth,
                kCVPixelBufferHeightKey as String: outHeight,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
            ]
        )
        writer.add(vIn)

        guard reader.startReading(), writer.startWriting() else {
            throw reader.error ?? writer.error ?? NSError(domain: "SmartCrop", code: 2, userInfo: [NSLocalizedDescriptionKey: "Reader/Writer failed"])
        }
        writer.startSession(atSourceTime: .zero)

        let ciContext = CIContext(options: [.useSoftwareRenderer: false])
        var smoothCenterX: CGFloat = 0.5
        var frameIdx = 0

        while let sample = vOut.copyNextSampleBuffer() {
            guard let pb = CMSampleBufferGetImageBuffer(sample) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)

            // Run Vision Neural Engine saliency/face every 6 frames for smooth tracking
            if frameIdx % 6 == 0 {
                if let report = try? AppleSiliconModules.analyzeFrameWithVision(pixelBuffer: pb),
                   let box = report.salientRegion {
                    let targetX = box.midX
                    smoothCenterX = smoothCenterX * 0.80 + targetX * 0.20
                }
            }

            let inW = CGFloat(CVPixelBufferGetWidth(pb))
            let inH = CGFloat(CVPixelBufferGetHeight(pb))
            let targetAspect = CGFloat(outWidth) / CGFloat(outHeight)
            let cropW = min(inW, inH * targetAspect)
            let cropX = max(0, min(inW - cropW, smoothCenterX * inW - cropW * 0.5))

            let ciImage = CIImage(cvPixelBuffer: pb)
                .cropped(to: CGRect(x: cropX, y: 0, width: cropW, height: inH))
                .transformed(by: CGAffineTransform(translationX: -cropX, y: 0))
                .transformed(by: CGAffineTransform(scaleX: CGFloat(outWidth) / cropW, y: CGFloat(outHeight) / inH))

            if let pool = adaptor.pixelBufferPool {
                var outPB: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outPB)
                if let dst = outPB {
                    ciContext.render(ciImage, to: dst)
                    while !vIn.isReadyForMoreMediaData {
                        try await Task.sleep(nanoseconds: 500_000)
                    }
                    adaptor.append(dst, withPresentationTime: pts)
                }
            }
            frameIdx += 1
        }

        vIn.markAsFinished()
        await writer.finishWriting()
        return frameIdx
    }

    /// Transcribes a video/audio file into an .srt subtitle file using Apple's on-device Speech framework.
    public static func generateCaptionsSRT(inputPath: String, outputSRTPath: String, localeID: String = "fr-FR") async throws -> Int {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID)) ?? SFSpeechRecognizer() else {
            throw NSError(domain: "SpeechCaptions", code: 1, userInfo: [NSLocalizedDescriptionKey: "Speech recognizer unavailable"])
        }
        let req = SFSpeechURLRecognitionRequest(url: URL(fileURLWithPath: inputPath))
        req.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        req.shouldReportPartialResults = false

        let segments: [(Double, Double, String)] = try await withCheckedThrowingContinuation { cont in
            recognizer.recognitionTask(with: req) { res, err in
                if let err = err {
                    cont.resume(throwing: err)
                    return
                }
                if let res = res, res.isFinal {
                    let extracted = res.bestTranscription.segments.map { ($0.timestamp, $0.duration, $0.substring) }
                    cont.resume(returning: extracted)
                }
            }
        }

        var srt = ""
        var idx = 1
        var groupWords: [(Double, Double, String)] = []
        for seg in segments {
            groupWords.append(seg)
            if groupWords.count >= 6 || seg.2.hasSuffix(".") || seg.2.hasSuffix("!") || seg.2.hasSuffix("?") {
                if let first = groupWords.first, let last = groupWords.last {
                    let start = formatSRTTime(first.0)
                    let end = formatSRTTime(last.0 + max(last.1, 0.35))
                    let text = groupWords.map(\.2).joined(separator: " ")
                    srt += "\(idx)\n\(start) --> \(end)\n\(text)\n\n"
                    idx += 1
                    groupWords.removeAll()
                }
            }
        }
        if let first = groupWords.first, let last = groupWords.last {
            let start = formatSRTTime(first.0)
            let end = formatSRTTime(last.0 + max(last.1, 0.35))
            let text = groupWords.map(\.2).joined(separator: " ")
            srt += "\(idx)\n\(start) --> \(end)\n\(text)\n\n"
        }

        try srt.write(toFile: outputSRTPath, atomically: true, encoding: .utf8)
        return idx
    }

    private static func formatSRTTime(_ sec: TimeInterval) -> String {
        let ms = Int((sec.truncatingRemainder(dividingBy: 1.0)) * 1000.0)
        let totalSec = Int(sec)
        let s = totalSec % 60
        let m = (totalSec / 60) % 60
        let h = totalSec / 3600
        return String(format: "%02d:%02d:%02d,%03d", h, m, s, ms)
    }
}
