import Foundation
@preconcurrency import AVFoundation
import CoreVideo
import CoreMedia
import Metal
import VideoToolbox
import SVECoreCPP

/// Direct Zero-Copy Bi-Planar NV12 VideoToolbox -> Metal 3 -> VideoToolbox Engine.
/// Eliminates the YUV <-> BGRA conversion completely (cuts Unified Memory bandwidth by 62.5%!).
public final class NV12ZeroCopyEngine: @unchecked Sendable {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private var texCache: CVMetalTextureCache?
    private let nv12Pipeline: MTLComputePipelineState

    private static let nv12ShaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct NV12Grade {
        float contrast;
        float saturation;
        float sharpen;
        float exposure;
    };

    inline float3 ycbcrToRgb(float y, float2 cbcr) {
        float cb = cbcr.x - 0.5f;
        float cr = cbcr.y - 0.5f;
        float yAdj = (y - 16.0f/255.0f) * (255.0f/219.0f);
        float r = yAdj + 1.5748f * cr;
        float g = yAdj - 0.1873f * cb - 0.4681f * cr;
        float b = yAdj + 1.8556f * cb;
        return clamp(float3(r, g, b), 0.0f, 1.0f);
    }

    inline float3 rgbToYcbcr(float3 rgb) {
        float y  = 0.2126f * rgb.r + 0.7152f * rgb.g + 0.0722f * rgb.b;
        float cb = (rgb.b - y) / 1.8556f + 0.5f;
        float cr = (rgb.r - y) / 1.5748f + 0.5f;
        y = y * (219.0f/255.0f) + (16.0f/255.0f);
        return clamp(float3(y, cb, cr), 0.0f, 1.0f);
    }

    // Fused 2x2 block NV12 -> NV12 Metal kernel (zero BGRA conversion, direct IOSurface planes!)
    kernel void process_nv12_inplace(
        texture2d<float, access::read>  inY   [[texture(0)]],
        texture2d<float, access::read>  inUV  [[texture(1)]],
        texture2d<float, access::write> outY  [[texture(2)]],
        texture2d<float, access::write> outUV [[texture(3)]],
        constant NV12Grade& g                 [[buffer(0)]],
        uint2 uvCoord                         [[thread_position_in_grid]]
    ) {
        if (uvCoord.x >= outUV.get_width() || uvCoord.y >= outUV.get_height()) return;
        float2 uv = inUV.read(uvCoord).rg;
        uint2 base = uvCoord * 2;
        uint maxW = inY.get_width() - 1;
        uint maxH = inY.get_height() - 1;

        float2 uvSum = float2(0.0f);
        float gain = exp2(g.exposure);

        for (uint dy = 0; dy < 2; ++dy) {
            for (uint dx = 0; dx < 2; ++dx) {
                uint2 p = uint2(min(base.x + dx, maxW), min(base.y + dy, maxH));
                float y = inY.read(p).r;

                // Fast luma-only CAS sharpen in Y plane
                if (g.sharpen > 0.001f) {
                    float yn = inY.read(uint2(p.x, p.y > 0 ? p.y - 1 : 0)).r;
                    float ys = inY.read(uint2(p.x, min(p.y + 1, maxH))).r;
                    float ye = inY.read(uint2(min(p.x + 1, maxW), p.y)).r;
                    float yw = inY.read(uint2(p.x > 0 ? p.x - 1 : 0, p.y)).r;
                    float blur = (yn + ys + ye + yw) * 0.25f;
                    y = clamp(y + (y - blur) * g.sharpen, 0.0f, 1.0f);
                }

                float3 rgb = ycbcrToRgb(y, uv) * gain;
                rgb = (rgb - 0.5f) * g.contrast + 0.5f;
                float lum = dot(rgb, float3(0.2126f, 0.7152f, 0.0722f));
                rgb = clamp(mix(float3(lum), rgb, g.saturation), 0.0f, 1.0f);
                float3 ycc = rgbToYcbcr(rgb);
                outY.write(float4(ycc.x, 0, 0, 1), p);
                uvSum += ycc.yz;
            }
        }
        outUV.write(float4(uvSum * 0.25f, 0, 1), uvCoord);
    }
    """

    public init() throws {
        guard let dev = MTLCreateSystemDefaultDevice(), let q = dev.makeCommandQueue() else {
            throw NSError(domain: "NV12Engine", code: 1, userInfo: [NSLocalizedDescriptionKey: "Metal unavailable"])
        }
        self.device = dev
        self.queue = q
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, dev, nil, &texCache)
        let lib = try dev.makeLibrary(source: Self.nv12ShaderSource, options: nil)
        guard let fn = lib.makeFunction(name: "process_nv12_inplace") else {
            throw NSError(domain: "NV12Engine", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing NV12 kernel"])
        }
        self.nv12Pipeline = try dev.makeComputePipelineState(function: fn)
    }

    public func transcodeNV12(
        inputPath: String,
        outputPath: String,
        contrast: Float = 1.08,
        saturation: Float = 1.12,
        sharpen: Float = 0.55,
        exposure: Float = 0.0
    ) async throws -> RenderStats {
        let t0 = CFAbsoluteTimeGetCurrent()
        let inURL = URL(fileURLWithPath: inputPath)
        let outURL = URL(fileURLWithPath: outputPath)
        try? FileManager.default.removeItem(at: outURL)

        let asset = AVURLAsset(url: inURL)
        guard let vTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw NSError(domain: "NV12Engine", code: 3, userInfo: [NSLocalizedDescriptionKey: "No video track"])
        }
        let size = try await vTrack.load(.naturalSize)
        let fps = max(1, Int(round(try await vTrack.load(.nominalFrameRate))))
        let w = Int(size.width)
        let h = Int(size.height)

        let reader = try AVAssetReader(asset: asset)
        let vOut = AVAssetReaderTrackOutput(track: vTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ])
        vOut.alwaysCopiesSampleData = false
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
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey as String: w,
                kCVPixelBufferHeightKey as String: h,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
            ]
        )
        writer.add(vIn)

        guard reader.startReading(), writer.startWriting() else {
            throw reader.error ?? writer.error ?? NSError(domain: "NV12Engine", code: 4, userInfo: [NSLocalizedDescriptionKey: "Reader/Writer failed"])
        }
        writer.startSession(atSourceTime: .zero)

        guard let pool = adaptor.pixelBufferPool, let cache = texCache else {
            throw NSError(domain: "NV12Engine", code: 5, userInfo: [NSLocalizedDescriptionKey: "Pool/Cache failed"])
        }

        struct GradeU { var contrast, saturation, sharpen, exposure: Float }
        var gradeU = GradeU(contrast: contrast, saturation: saturation, sharpen: sharpen, exposure: exposure)
        let uvW = w / 2
        let uvH = h / 2
        let tgW = nv12Pipeline.threadExecutionWidth
        let tgH = max(1, nv12Pipeline.maxTotalThreadsPerThreadgroup / tgW)
        let tg = MTLSize(width: tgW, height: tgH, depth: 1)
        let grid = MTLSize(width: (uvW + tgW - 1) / tgW, height: (uvH + tgH - 1) / tgH, depth: 1)

        // Quad-buffered async GPU -> VideoToolbox pipeline on a dedicated high-priority thread (zero async overhead!)
        let frames: Int = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInteractive).async {
                let inFlightSem = DispatchSemaphore(value: 4)
                let encodeQueue = DispatchQueue(label: "com.sve.nv12.encode.serial", qos: .userInteractive)
                var count = 0

                while let sample = vOut.copyNextSampleBuffer() {
                    guard let inPB = CMSampleBufferGetImageBuffer(sample) else { continue }
                    let pts = CMSampleBufferGetPresentationTimeStamp(sample)

                    inFlightSem.wait()

                    var outPBOpt: CVPixelBuffer?
                    CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outPBOpt)
                    guard let outPB = outPBOpt else {
                        inFlightSem.signal()
                        continue
                    }

                    var inYCV: CVMetalTexture?, inUVCV: CVMetalTexture?, outYCV: CVMetalTexture?, outUVCV: CVMetalTexture?
                    CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, inPB, nil, .r8Unorm, w, h, 0, &inYCV)
                    CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, inPB, nil, .rg8Unorm, uvW, uvH, 1, &inUVCV)
                    CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, outPB, nil, .r8Unorm, w, h, 0, &outYCV)
                    CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, outPB, nil, .rg8Unorm, uvW, uvH, 1, &outUVCV)

                    guard let inY = inYCV.flatMap(CVMetalTextureGetTexture),
                          let inUV = inUVCV.flatMap(CVMetalTextureGetTexture),
                          let outY = outYCV.flatMap(CVMetalTextureGetTexture),
                          let outUV = outUVCV.flatMap(CVMetalTextureGetTexture),
                          let cb = self.queue.makeCommandBuffer(),
                          let enc = cb.makeComputeCommandEncoder() else {
                        inFlightSem.signal()
                        continue
                    }

                    enc.setComputePipelineState(self.nv12Pipeline)
                    enc.setTexture(inY, index: 0)
                    enc.setTexture(inUV, index: 1)
                    enc.setTexture(outY, index: 2)
                    enc.setTexture(outUV, index: 3)
                    enc.setBytes(&gradeU, length: MemoryLayout<GradeU>.stride, index: 0)
                    enc.dispatchThreadgroups(grid, threadsPerThreadgroup: tg)
                    enc.endEncoding()
                    cb.commit()

                    let kInY = inYCV, kInUV = inUVCV, kOutY = outYCV, kOutUV = outUVCV
                    encodeQueue.async {
                        cb.waitUntilCompleted()
                        _ = (kInY, kInUV, kOutY, kOutUV)
                        while !vIn.isReadyForMoreMediaData {
                            Thread.sleep(forTimeInterval: 0.0002)
                        }
                        adaptor.append(outPB, withPresentationTime: pts)
                        inFlightSem.signal()
                    }
                    count += 1
                }

                encodeQueue.sync {}
                CVMetalTextureCacheFlush(cache, 0)
                cont.resume(returning: count)
            }
        }

        vIn.markAsFinished()
        await writer.finishWriting()
        let elapsed = CFAbsoluteTimeGetCurrent() - t0
        let attrs = try? FileManager.default.attributesOfItem(atPath: outputPath)
        let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return RenderStats(
            framesRendered: frames,
            elapsedSeconds: elapsed,
            averageFPS: Double(frames) / max(elapsed, 0.0001),
            msPerFrame: (elapsed * 1000.0) / max(Double(frames), 1.0),
            outputBytes: bytes,
            outputPath: outputPath
        )
    }

    /// Runs the C++20 ARM64 NEON + Lock-Free SPSC Ring Buffer micro-benchmark suite!
    public static func runLowLevelBenchmark() {
        TerminalUI.banner()
        print("  \(TerminalUI.bold(TerminalUI.cyan("C++20 (-O3 -mcpu=apple-m4) + ARM64 NEON + LOCK-FREE SPSC BENCHMARK")))\n")

        // 1) Lock-Free SPSC Ring Buffer (10 million push+pop pairs)
        let iters = 5_000_000
        let opsPerSec = sve_ring_benchmark(iters)
        TerminalUI.ok(String(format: "Lock-Free SPSC Ring Buffer : %@ ops/sec (5M push+pop pairs)",
                             TerminalUI.green(String(format: "%.1f M", opsPerSec / 1_000_000.0))))

        // 2) ARM64 NEON 4K Y-plane (3840x2160 = 8.29 MB) SAD & Luma Stats
        let pixels4K = 3840 * 2160
        let planeA = [UInt8](repeating: 120, count: pixels4K)
        var planeB = [UInt8](repeating: 145, count: pixels4K)
        planeB[100] = 250

        let t0 = CFAbsoluteTimeGetCurrent()
        var lastSAD: Float = 0
        let runs = 200
        planeA.withUnsafeBufferPointer { aBuf in
            planeB.withUnsafeBufferPointer { bBuf in
                for _ in 0..<runs {
                    lastSAD = sve_neon_sad_luma(aBuf.baseAddress, bBuf.baseAddress, pixels4K)
                }
            }
        }
        let dt = CFAbsoluteTimeGetCurrent() - t0
        let fps4K = Double(runs) / max(dt, 1e-6)
        let gbps = (Double(runs * pixels4K * 2) / 1e9) / max(dt, 1e-6)
        TerminalUI.ok(String(format: "ARM64 NEON 4K Y-Plane SAD  : %@ (%.1f GB/s, delta=%.4f)",
                             TerminalUI.green(String(format: "%.0f FPS", fps4K)), gbps, lastSAD))

        var mean: Float = 0
        var minV: UInt8 = 0
        var maxV: UInt8 = 0
        let t1 = CFAbsoluteTimeGetCurrent()
        planeB.withUnsafeBufferPointer { bBuf in
            for _ in 0..<runs {
                sve_neon_luma_stats(bBuf.baseAddress, pixels4K, &mean, &minV, &maxV)
            }
        }
        let dt2 = CFAbsoluteTimeGetCurrent() - t1
        let statsFPS = Double(runs) / max(dt2, 1e-6)
        TerminalUI.ok(String(format: "ARM64 NEON 4K Luma Stats   : %@ (mean=%.1f min=%u max=%u)",
                             TerminalUI.green(String(format: "%.0f FPS", statsFPS)), mean, minV, maxV))
    }
}
