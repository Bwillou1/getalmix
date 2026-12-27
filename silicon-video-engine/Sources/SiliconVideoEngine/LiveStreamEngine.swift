import Foundation
import CoreVideo
import CoreMedia
import VideoToolbox
import Network

private final class StreamState: @unchecked Sendable {
    private let lock = NSLock()
    var clients: [NWConnection] = []
    var packetCount = 0
    var totalBytesSent: Int64 = 0

    func addClient(_ conn: NWConnection) {
        lock.lock()
        clients.append(conn)
        lock.unlock()
    }

    func broadcast(_ payload: Data) {
        lock.lock()
        packetCount += 1
        totalBytesSent += Int64(payload.count)
        let active = clients
        lock.unlock()
        for c in active {
            c.send(content: payload, completion: .contentProcessed { _ in })
        }
    }

    func snapshot() -> (packets: Int, bytes: Int64) {
        lock.lock()
        defer { lock.unlock() }
        return (packetCount, totalBytesSent)
    }
}

/// 100% Native Apple VideoToolbox (`VTCompressionSession`) + `Network.framework` (`NWListener` / `NWConnection`)
/// Real-time hardware H.264/HEVC Live Streaming Engine — ZERO external ffmpeg/ffprobe binaries.
public final class LiveStreamEngine: @unchecked Sendable {
    private let metal: MetalProcessor

    public init(metal: MetalProcessor) {
        self.metal = metal
    }

    /// Streams real-time Metal GPU frames directly through M4 `VTCompressionSession` (hardware H.264 Annex-B)
    /// over Apple's `Network.framework` (`NWListener` TCP).
    public func streamSimulation(
        mode: SimMode,
        port: UInt16 = 8787,
        width: Int = 1280,
        height: Int = 720,
        fps: Int = 60,
        bitrateKbps: Int = 8000,
        durationSeconds: Double = 15.0
    ) throws {
        // 1) Start native Network.framework TCP server
        let listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!)
        let state = StreamState()

        listener.newConnectionHandler = { conn in
            conn.start(queue: .global(qos: .userInteractive))
            state.addClient(conn)
        }
        listener.start(queue: .global(qos: .userInteractive))
        defer { listener.cancel() }

        // 2) Create low-latency real-time VideoToolbox VTCompressionSession
        var sessionOpt: VTCompressionSession?
        let encoderSpec: [String: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: true
        ]
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: encoderSpec as CFDictionary,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &sessionOpt
        )
        guard status == noErr, let session = sessionOpt else {
            throw NSError(domain: "LiveStreamEngine", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "VTCompressionSessionCreate failed"])
        }
        defer { VTCompressionSessionInvalidate(session) }

        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: fps as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: fps as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: (bitrateKbps * 1000) as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_High_AutoLevel)
        VTCompressionSessionPrepareToEncodeFrames(session)

        // 3) IOSurface-backed CVPixelBuffer for zero-copy Metal -> VideoToolbox
        let pbAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ]
        var pbOpt: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, pbAttrs as CFDictionary, &pbOpt)
        guard let pb = pbOpt else {
            throw NSError(domain: "LiveStreamEngine", code: 2, userInfo: [NSLocalizedDescriptionKey: "CVPixelBuffer allocation failed"])
        }

        print("📡 Native NWListener H.264 Hardware Stream active on tcp://127.0.0.1:\(port) (\(width)x\(height) @ \(fps)fps)")

        let totalFrames = Int(durationSeconds * Double(fps))
        let frameInterval = 1.0 / Double(fps)
        let streamStart = CFAbsoluteTimeGetCurrent()

        for i in 0..<totalFrames {
            let t = Float(i) / Float(fps)
            metal.renderSimulationFrame(into: pb, time: t, speed: 1.0, intensity: 1.25, mode: mode)

            let pts = CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps))
            let dur = CMTime(value: 1, timescale: CMTimeScale(fps))

            VTCompressionSessionEncodeFrame(
                session,
                imageBuffer: pb,
                presentationTimeStamp: pts,
                duration: dur,
                frameProperties: nil,
                infoFlagsOut: nil
            ) { status, _, sampleBuffer in
                guard status == noErr, let sb = sampleBuffer,
                      let dataBuf = CMSampleBufferGetDataBuffer(sb) else { return }

                var totalLen = 0
                var ptr: UnsafeMutablePointer<Int8>?
                CMBlockBufferGetDataPointer(dataBuf, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &totalLen, dataPointerOut: &ptr)
                guard let rawPtr = ptr, totalLen > 0 else { return }

                let payload = Data(bytes: rawPtr, count: totalLen)
                state.broadcast(payload)
            }

            let targetElapsed = Double(i + 1) * frameInterval
            let actualElapsed = CFAbsoluteTimeGetCurrent() - streamStart
            if targetElapsed > actualElapsed {
                Thread.sleep(forTimeInterval: targetElapsed - actualElapsed)
            }
        }

        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        let elapsed = CFAbsoluteTimeGetCurrent() - streamStart
        let snap = state.snapshot()
        print(String(format: "✅ Native Live Stream complete: %d hardware H.264 packets (%.2f MB) in %.2f s (%.1f FPS)",
                     snap.packets, Double(snap.bytes) / (1024.0 * 1024.0), elapsed, Double(snap.packets) / max(elapsed, 0.001)))
    }
}
