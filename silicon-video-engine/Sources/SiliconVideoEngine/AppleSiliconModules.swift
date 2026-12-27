import Foundation
import Metal
import MetalFX
import Vision
import AVFoundation
import Accelerate
import ScreenCaptureKit
import CoreVideo

public enum AppleSiliconModules {

    // MARK: - 1. MetalFX Hardware Spatial Upscaler (M1-M4)
    public static func makeMetalFXSpatialScaler(
        device: MTLDevice,
        inputWidth: Int,
        inputHeight: Int,
        outputWidth: Int,
        outputHeight: Int,
        pixelFormat: MTLPixelFormat = .bgra8Unorm
    ) -> MTLFXSpatialScaler? {
        guard MTLFXSpatialScalerDescriptor.supportsDevice(device) else { return nil }
        let desc = MTLFXSpatialScalerDescriptor()
        desc.inputWidth = inputWidth
        desc.inputHeight = inputHeight
        desc.outputWidth = outputWidth
        desc.outputHeight = outputHeight
        desc.colorTextureFormat = pixelFormat
        desc.outputTextureFormat = pixelFormat
        desc.colorProcessingMode = .perceptual
        return desc.makeSpatialScaler(device: device)
    }

    // MARK: - 2. Vision Neural Engine: Saliency & Face Detection
    public struct VisionFrameReport: Sendable {
        public let facesDetected: Int
        public let salientRegion: CGRect?
    }

    public static func analyzeFrameWithVision(pixelBuffer: CVPixelBuffer) throws -> VisionFrameReport {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, options: [:])
        let faceReq = VNDetectFaceRectanglesRequest()
        let saliencyReq = VNGenerateAttentionBasedSaliencyImageRequest()
        try handler.perform([faceReq, saliencyReq])

        let faces = faceReq.results?.count ?? 0
        let salientBox = saliencyReq.results?.first?.salientObjects?.first?.boundingBox
        return VisionFrameReport(facesDetected: faces, salientRegion: salientBox)
    }

    // MARK: - 3. Accelerate (vDSP) Audio Beat & Energy Peak Detector
    public struct AudioPeak: Sendable {
        public let timestamp: Double
        public let energyDB: Float
    }

    public static func detectAudioPeaks(inputPath: String, thresholdDB: Float = -12.0) async throws -> [AudioPeak] {
        let asset = AVURLAsset(url: URL(fileURLWithPath: inputPath))
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let aTrack = audioTracks.first else { return [] }

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: aTrack, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false
        ])
        reader.add(output)
        guard reader.startReading() else { return [] }

        var peaks: [AudioPeak] = []
        let chunkDuration = 0.05 // 50ms windows
        var lastPeakTime = -1.0

        while let sample = output.copyNextSampleBuffer() {
            let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            var length = 0
            var dataPtr: UnsafeMutablePointer<Int8>?
            CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &dataPtr)
            guard let ptr = dataPtr else { continue }

            let floatCount = length / MemoryLayout<Float>.stride
            guard floatCount > 0 else { continue }

            let floatPtr = UnsafeRawPointer(ptr).assumingMemoryBound(to: Float.self)
            var rms: Float = 0
            vDSP_rmsqv(floatPtr, 1, &rms, vDSP_Length(floatCount))
            let db = 20.0 * log10(max(rms, 1e-6))

            if db >= thresholdDB && (pts - lastPeakTime) >= chunkDuration * 4 {
                peaks.append(AudioPeak(timestamp: pts, energyDB: db))
                lastPeakTime = pts
            }
        }
        return peaks
    }

    // MARK: - 4. ScreenCaptureKit: Enumerate Displays & Windows for Live Capture
    public static func listCaptureTargets() async throws -> (displays: [String], windows: [String]) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let displays = content.displays.map { "Display \($0.displayID): \($0.width)x\($0.height)" }
        let windows = content.windows.prefix(10).compactMap { w -> String? in
            guard let title = w.title, !title.isEmpty else { return nil }
            let app = w.owningApplication?.applicationName ?? "App"
            return "[\(app)] \(title) (\(Int(w.frame.width))x\(Int(w.frame.height)))"
        }
        return (displays, windows)
    }
}
