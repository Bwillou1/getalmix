import Foundation
@preconcurrency import AVFoundation
import Accelerate

public struct AudioFrameEnergy: Sendable {
    public let bass: Float     // 0.0 .. 1.0 (20-250 Hz)
    public let treble: Float   // 0.0 .. 1.0 (2000-16000 Hz)
}

/// 100% Native Apple Accelerate (vDSP FFT) Audio-Reactive Spectrum Analyzer
/// + AVAudioEngine Offline Studio Audio Mastering (3-Band Parametric EQ).
public enum AudioEnginePro {

    /// Computes per-frame normalized Bass & Treble energy using Accelerate vDSP_fft_zrip.
    public static func extractSpectrumEnvelope(
        audioPath: String,
        fps: Int,
        totalFrames: Int
    ) async throws -> [AudioFrameEnergy] {
        let asset = AVURLAsset(url: URL(fileURLWithPath: audioPath))
        guard let aTrack = try await asset.loadTracks(withMediaType: .audio).first else {
            return Array(repeating: AudioFrameEnergy(bass: 0, treble: 0), count: totalFrames)
        }

        let sampleRate: Double = 48000
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: aTrack, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false
        ])
        reader.add(out)
        guard reader.startReading() else {
            return Array(repeating: AudioFrameEnergy(bass: 0, treble: 0), count: totalFrames)
        }

        var pcm: [Float] = []
        while let sample = out.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            var len = 0
            var ptr: UnsafeMutablePointer<Int8>?
            CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr)
            guard let raw = ptr, len > 0 else { continue }
            let count = len / MemoryLayout<Float>.stride
            let fPtr = UnsafeRawPointer(raw).assumingMemoryBound(to: Float.self)
            pcm.append(contentsOf: UnsafeBufferPointer(start: fPtr, count: count))
        }

        let fftSize = 1024
        let log2n = vDSP_Length(log2(Float(fftSize)))
        guard let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return Array(repeating: AudioFrameEnergy(bass: 0, treble: 0), count: totalFrames)
        }
        defer { vDSP_destroy_fftsetup(fftSetup) }

        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))

        let samplesPerFrame = Int(sampleRate / Double(max(fps, 1)))
        var rawBass: [Float] = []
        var rawTreble: [Float] = []
        rawBass.reserveCapacity(totalFrames)
        rawTreble.reserveCapacity(totalFrames)

        // Bin frequency = k * (48000 / 1024) = k * 46.875 Hz
        // Bass: bins 1..6 (~47..280 Hz), Treble: bins 42..340 (~2000..16000 Hz)
        for f in 0..<totalFrames {
            let startIdx = f * samplesPerFrame
            if startIdx + fftSize > pcm.count {
                rawBass.append(0)
                rawTreble.append(0)
                continue
            }

            var windowed = [Float](repeating: 0, count: fftSize)
            vDSP_vmul(Array(pcm[startIdx..<(startIdx + fftSize)]), 1, window, 1, &windowed, 1, vDSP_Length(fftSize))

            var realp = [Float](repeating: 0, count: fftSize / 2)
            var imagp = [Float](repeating: 0, count: fftSize / 2)
            var mags = [Float](repeating: 0, count: fftSize / 2)

            realp.withUnsafeMutableBufferPointer { rBuf in
                imagp.withUnsafeMutableBufferPointer { iBuf in
                    var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                    windowed.withUnsafeBytes { rawBytes in
                        let complexPtr = rawBytes.bindMemory(to: DSPComplex.self).baseAddress!
                        vDSP_ctoz(complexPtr, 2, &split, 1, vDSP_Length(fftSize / 2))
                    }
                    vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &mags, 1, vDSP_Length(fftSize / 2))
                }
            }

            var bMean: Float = 0
            var tMean: Float = 0
            mags[1...6].withUnsafeBufferPointer { ptr in
                vDSP_meanv(ptr.baseAddress!, 1, &bMean, vDSP_Length(ptr.count))
            }
            mags[42...340].withUnsafeBufferPointer { ptr in
                vDSP_meanv(ptr.baseAddress!, 1, &tMean, vDSP_Length(ptr.count))
            }
            rawBass.append(sqrt(max(bMean, 0)))
            rawTreble.append(sqrt(max(tMean, 0)))
        }

        let maxBass = max(rawBass.max() ?? 1.0, 1e-5)
        let maxTreble = max(rawTreble.max() ?? 1.0, 1e-5)

        var result: [AudioFrameEnergy] = []
        result.reserveCapacity(totalFrames)
        for i in 0..<totalFrames {
            result.append(AudioFrameEnergy(
                bass: min(1.0, rawBass[i] / maxBass),
                treble: min(1.0, rawTreble[i] / maxTreble)
            ))
        }
        return result
    }

    /// Offline Broadcast Audio Mastering using AVAudioEngine + AVAudioUnitEQ (3-band EQ).
    public static func masterAudio(
        inputPath: String,
        outputPath: String,
        bassBoostDB: Float = 3.5,
        presenceDB: Float = 2.5,
        airDB: Float = 2.0
    ) throws -> Double {
        let inURL = URL(fileURLWithPath: inputPath)
        let outURL = URL(fileURLWithPath: outputPath)
        try? FileManager.default.removeItem(at: outURL)

        let sourceFile = try AVAudioFile(forReading: inURL)
        let format = sourceFile.processingFormat

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let eq = AVAudioUnitEQ(numberOfBands: 3)

        // Band 0: Low Shelf (Warm Sub-Bass @ 85 Hz)
        eq.bands[0].filterType = .lowShelf
        eq.bands[0].frequency = 85
        eq.bands[0].gain = bassBoostDB
        eq.bands[0].bypass = false

        // Band 1: Parametric Presence (Vocal Clarity @ 3.2 kHz)
        eq.bands[1].filterType = .parametric
        eq.bands[1].frequency = 3200
        eq.bands[1].bandwidth = 1.2
        eq.bands[1].gain = presenceDB
        eq.bands[1].bypass = false

        // Band 2: High Shelf (Studio Air @ 11 kHz)
        eq.bands[2].filterType = .highShelf
        eq.bands[2].frequency = 11000
        eq.bands[2].gain = airDB
        eq.bands[2].bypass = false

        engine.attach(player)
        engine.attach(eq)
        engine.connect(player, to: eq, format: format)
        engine.connect(eq, to: engine.mainMixerNode, format: format)

        let maxFrames: AVAudioFrameCount = 4096
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: maxFrames)
        try engine.start()

        player.scheduleFile(sourceFile, at: nil)
        player.play()

        var outSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount
        ]
        if format.sampleRate >= 44100 {
            outSettings[AVEncoderBitRateKey] = 256_000
        }
        let outputFile = try AVAudioFile(forWriting: outURL, settings: outSettings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: engine.manualRenderingMaximumFrameCount) else {
            throw NSError(domain: "AudioEnginePro", code: 1, userInfo: [NSLocalizedDescriptionKey: "Buffer allocation failed"])
        }

        let t0 = CFAbsoluteTimeGetCurrent()
        while engine.manualRenderingSampleTime < sourceFile.length {
            let framesToRender = min(buffer.frameCapacity, AVAudioFrameCount(sourceFile.length - engine.manualRenderingSampleTime))
            let status = try engine.renderOffline(framesToRender, to: buffer)
            switch status {
            case .success:
                try outputFile.write(from: buffer)
            case .insufficientDataFromInputNode:
                break
            case .cannotDoInCurrentContext:
                break
            case .error:
                throw NSError(domain: "AudioEnginePro", code: 2, userInfo: [NSLocalizedDescriptionKey: "Offline audio render error"])
            @unknown default:
                break
            }
        }

        player.stop()
        engine.stop()
        return CFAbsoluteTimeGetCurrent() - t0
    }
}
