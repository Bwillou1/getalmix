import Foundation
import AVFoundation
import Metal
import CoreVideo
import CoreImage

// MARK: - Metal Shaders (Compiled at runtime on Apple M4 GPU)
let metalSource = """
#include <metal_stdlib>
using namespace metal;

// BT.709 Video Range (16-235 Y, 16-240 UV) to RGB [0, 1]
inline float3 yuv709ToRgb(float y_raw, float2 uv_raw) {
    float y = (y_raw - (16.0f / 255.0f)) * (255.0f / 219.0f);
    float u = (uv_raw.x - (128.0f / 255.0f)) * (255.0f / 224.0f);
    float v = (uv_raw.y - (128.0f / 255.0f)) * (255.0f / 224.0f);
    float r = y + 1.5748f * v;
    float g = y - 0.187324f * u - 0.468124f * v;
    float b = y + 1.8556f * u;
    return clamp(float3(r, g, b), 0.0f, 1.0f);
}

inline float rgbToLuma709(float3 rgb) {
    return dot(rgb, float3(0.2126f, 0.7152f, 0.0722f));
}

// Kernel 1: Chroma-smooth YUV->RGB + Edge-Preserving Deblock/Bilateral + Motion-Adaptive Temporal Denoise
kernel void denoiseAndDeblock(
    texture2d<float, access::read>   yTex       [[texture(0)]],
    texture2d<float, access::sample> uvTex      [[texture(1)]],
    texture2d<float, access::read>   prevTex    [[texture(2)]],
    texture2d<float, access::write>  outTex     [[texture(3)]],
    constant uint &frameIndex                   [[buffer(0)]],
    uint2 gid                                   [[thread_position_in_grid]]
) {
    uint w = yTex.get_width();
    uint h = yTex.get_height();
    if (gid.x >= w || gid.y >= h) return;

    constexpr sampler uvSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uvCoord = (float2(gid) + 0.5f) / float2(w, h);

    float yCenter = yTex.read(gid).r;
    float2 uvCenter = uvTex.sample(uvSampler, uvCoord).rg;
    float3 centerRgb = yuv709ToRgb(yCenter, uvCenter);

    // Edge-preserving 3x3 spatial bilateral filter (targets H.264 mosquito noise & macroblocking)
    // Strong enough to smooth flat gradients/blocks, gentle enough to keep text & edges crisp
    float3 sumRgb = centerRgb * 2.0f;
    float sumW = 2.0f;

    const float sigmaColor = 0.045f; // ~11.5 / 255 in RGB
    const float invTwoSigma2 = 1.0f / (2.0f * sigmaColor * sigmaColor);

    int2 offsets[8] = {
        int2(-1, -1), int2(0, -1), int2(1, -1),
        int2(-1,  0),              int2(1,  0),
        int2(-1,  1), int2(0,  1), int2(1,  1)
    };

    for (int i = 0; i < 8; i++) {
        int2 p = clamp(int2(gid) + offsets[i], int2(0), int2(w - 1, h - 1));
        float yN = yTex.read(uint2(p)).r;
        float2 uvN = uvTex.sample(uvSampler, (float2(p) + 0.5f) / float2(w, h)).rg;
        float3 rgbN = yuv709ToRgb(yN, uvN);

        float3 diff = rgbN - centerRgb;
        float dist2 = dot(diff, diff);
        float spatialW = (abs(offsets[i].x) + abs(offsets[i].y) == 1) ? 1.0f : 0.707f;
        float weight = spatialW * exp(-dist2 * invTwoSigma2);
        sumRgb += rgbN * weight;
        sumW += weight;
    }

    float3 spatialClean = sumRgb / sumW;

    // Motion-adaptive temporal denoising (zero ghosting on motion, rock-solid on static map/text)
    float3 finalRgb = spatialClean;
    if (frameIndex > 0) {
        float3 prevRgb = prevTex.read(gid).rgb;
        float3 tDiff = spatialClean - prevRgb;
        float tDist2 = dot(tDiff, tDiff);
        // Tighter threshold: only blend when pixels match closely (static/slow compression flicker)
        const float sigmaTemp = 0.032f;
        float alpha = 0.38f * exp(-tDist2 / (2.0f * sigmaTemp * sigmaTemp));
        finalRgb = mix(spatialClean, prevRgb, alpha);
    }

    outTex.write(float4(finalRgb, 1.0f), gid);
}

// Lanczos-3 weight
inline float lanczos3(float x) {
    if (x == 0.0f) return 1.0f;
    float ax = abs(x);
    if (ax >= 3.0f) return 0.0f;
    float pix = 3.14159265359f * x;
    return (sin(pix) / pix) * (sin(pix / 3.0f) / (pix / 3.0f));
}

// Kernel 2A: Separable Horizontal Lanczos-3 (1280x720 -> 1920x720, 6 taps instead of 36!)
kernel void upscaleLanczos3H(
    texture2d<float, access::read>  inTex   [[texture(0)]],
    texture2d<float, access::write> outTex  [[texture(1)]],
    uint2 gid                               [[thread_position_in_grid]]
) {
    uint outW = outTex.get_width();
    uint outH = outTex.get_height();
    if (gid.x >= outW || gid.y >= outH) return;

    uint inW = inTex.get_width();
    float srcX = ((float(gid.x) + 0.5f) * float(inW) / float(outW)) - 0.5f;
    int baseX = int(floor(srcX));
    float fracX = srcX - float(baseX);

    float3 acc = float3(0.0f);
    float wSum = 0.0f;
    for (int i = -2; i <= 3; i++) {
        float w = lanczos3(float(i) - fracX);
        int sx = clamp(baseX + i, 0, int(inW) - 1);
        acc += inTex.read(uint2(sx, gid.y)).rgb * w;
        wSum += w;
    }
    outTex.write(float4(clamp(acc / max(wSum, 1e-5f), 0.0f, 1.0f), 1.0f), gid);
}

// Kernel 2B: Separable Vertical Lanczos-3 (1920x720 -> 1920x1080, 6 taps)
kernel void upscaleLanczos3V(
    texture2d<float, access::read>  inTex   [[texture(0)]],
    texture2d<float, access::write> outTex  [[texture(1)]],
    uint2 gid                               [[thread_position_in_grid]]
) {
    uint outW = outTex.get_width();
    uint outH = outTex.get_height();
    if (gid.x >= outW || gid.y >= outH) return;

    uint inH = inTex.get_height();
    float srcY = ((float(gid.y) + 0.5f) * float(inH) / float(outH)) - 0.5f;
    int baseY = int(floor(srcY));
    float fracY = srcY - float(baseY);

    float3 acc = float3(0.0f);
    float wSum = 0.0f;
    for (int j = -2; j <= 3; j++) {
        float w = lanczos3(float(j) - fracY);
        int sy = clamp(baseY + j, 0, int(inH) - 1);
        acc += inTex.read(uint2(gid.x, sy)).rgb * w;
        wSum += w;
    }
    outTex.write(float4(clamp(acc / max(wSum, 1e-5f), 0.0f, 1.0f), 1.0f), gid);
}

// Kernel 3: FidelityFX-style Contrast-Adaptive Sharpening (CAS) + Broadcast Color Grade + Ordered Dither
kernel void sharpenAndGrade(
    texture2d<float, access::read>  inTex   [[texture(0)]],
    texture2d<float, access::write> outTex  [[texture(1)]],
    constant float &sharpness               [[buffer(0)]],
    uint2 gid                               [[thread_position_in_grid]]
) {
    uint w = outTex.get_width();
    uint h = outTex.get_height();
    if (gid.x >= w || gid.y >= h) return;

    // Sample 3x3 cross + corners for CAS
    int2 p = int2(gid);
    int2 xm = int2(max(p.x - 1, 0), p.y);
    int2 xp = int2(min(p.x + 1, int(w) - 1), p.y);
    int2 ym = int2(p.x, max(p.y - 1, 0));
    int2 yp = int2(p.x, min(p.y + 1, int(h) - 1));

    float3 c = inTex.read(gid).rgb;
    float3 b = inTex.read(uint2(ym)).rgb;
    float3 d = inTex.read(uint2(xm)).rgb;
    float3 f = inTex.read(uint2(xp)).rgb;
    float3 h_n = inTex.read(uint2(yp)).rgb;

    // Luma-based CAS (prevents chromatic aberration / color fringing)
    float lC = rgbToLuma709(c);
    float lB = rgbToLuma709(b);
    float lD = rgbToLuma709(d);
    float lF = rgbToLuma709(f);
    float lH = rgbToLuma709(h_n);

    float minL = min(lC, min(min(lB, lD), min(lF, lH)));
    float maxL = max(lC, max(max(lB, lD), max(lF, lH)));

    // Soft min/max for natural anti-ringing
    float ampL = clamp(min(minL, 1.0f - maxL) / max(maxL, 1e-4f), 0.0f, 1.0f);
    ampL = sqrt(ampL);

    float peak = -1.0f / mix(8.0f, 5.0f, clamp(sharpness, 0.0f, 1.0f));
    float wCas = ampL * peak;
    float rcpWeight = 1.0f / (1.0f + 4.0f * wCas);

    float lSharp = clamp((lB * wCas + lD * wCas + lF * wCas + lH * wCas + lC) * rcpWeight, 0.0f, 1.0f);
    float deltaL = lSharp - lC;

    // Apply luma delta uniformly to RGB (preserves hue & saturation)
    float3 rgb = clamp(c + deltaL, 0.0f, 1.0f);

    // Subtle broadcast color & micro-contrast polish:
    // 1. Gentle S-curve for studio depth without crushing blacks or clipping whites
    float luma = rgbToLuma709(rgb);
    float sCurve = luma * luma * (3.0f - 2.0f * luma);
    float targetLuma = mix(luma, sCurve, 0.14f);
    rgb = clamp(rgb * (targetLuma / max(luma, 1e-4f)), 0.0f, 1.0f);

    // 2. Subtle vibrance (boosts muted colors more than already-saturated radar/logos)
    float maxC = max(rgb.r, max(rgb.g, rgb.b));
    float minC = min(rgb.r, min(rgb.g, rgb.b));
    float sat = (maxC > 1e-4f) ? (maxC - minC) / maxC : 0.0f;
    float vibAmount = 0.08f * (1.0f - sat);
    float lFinal = rgbToLuma709(rgb);
    rgb = clamp(mix(float3(lFinal), rgb, 1.0f + vibAmount), 0.0f, 1.0f);

    // 3. 4x4 Bayer ordered dithering (+/- 0.5 LSB) to prevent 8-bit gradient banding
    const float bayer[16] = {
         0.0f/16.0f,  8.0f/16.0f,  2.0f/16.0f, 10.0f/16.0f,
        12.0f/16.0f,  4.0f/16.0f, 14.0f/16.0f,  6.0f/16.0f,
         3.0f/16.0f, 11.0f/16.0f,  1.0f/16.0f,  9.0f/16.0f,
        15.0f/16.0f,  7.0f/16.0f, 13.0f/16.0f,  5.0f/16.0f
    };
    float dither = (bayer[(gid.y & 3) * 4 + (gid.x & 3)] - 0.5f) / 255.0f;
    rgb = clamp(rgb + dither, 0.0f, 1.0f);

    outTex.write(float4(rgb, 1.0f), gid);
}
"""

// MARK: - Main Video Processing Engine
func main() throws {
    let args = CommandLine.arguments
    guard args.count >= 3 else {
        fputs("Usage: applemix_metal_bin <input> <output> [width=1920] [height=1080] [codec=h264|hevc|prores] [sharpness=0.65]\n", stderr)
        exit(1)
    }
    let inputURL = URL(fileURLWithPath: args[1])
    let outputURL = URL(fileURLWithPath: args[2])
    let reqW: Int = args.count >= 4 ? (Int(args[3]) ?? 1920) : 1920
    let reqH: Int = args.count >= 5 ? (Int(args[4]) ?? 1080) : 1080
    let codecArg: String = args.count >= 6 ? args[5].lowercased() : "h264"
    let sharpness: Float = args.count >= 7 ? (Float(args[6]) ?? 0.65) : 0.65

    try? FileManager.default.removeItem(at: outputURL)

    guard let device = MTLCreateSystemDefaultDevice(),
          let commandQueue = device.makeCommandQueue() else {
        fatalError("Metal device unavailable")
    }

    let library = try device.makeLibrary(source: metalSource, options: nil)
    guard let denoiseFn = library.makeFunction(name: "denoiseAndDeblock"),
          let upscaleHFn = library.makeFunction(name: "upscaleLanczos3H"),
          let upscaleVFn = library.makeFunction(name: "upscaleLanczos3V"),
          let sharpenFn = library.makeFunction(name: "sharpenAndGrade") else {
        fatalError("Failed to load Metal kernel functions")
    }

    let denoisePSO = try device.makeComputePipelineState(function: denoiseFn)
    let upscaleHPSO = try device.makeComputePipelineState(function: upscaleHFn)
    let upscaleVPSO = try device.makeComputePipelineState(function: upscaleVFn)
    let sharpenPSO = try device.makeComputePipelineState(function: sharpenFn)

    var textureCacheOut: CVMetalTextureCache?
    CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCacheOut)
    guard let textureCache = textureCacheOut else { fatalError("Failed to create CVMetalTextureCache") }

    let asset = AVURLAsset(url: inputURL)
    guard let videoTrack = asset.tracks(withMediaType: .video).first else {
        fatalError("No video track found")
    }

    let inW = Int(videoTrack.naturalSize.width)
    let inH = Int(videoTrack.naturalSize.height)
    // Preserve aspect ratio cleanly (even dimensions for 4:2:0 VideoToolbox)
    let outW: Int
    let outH: Int
    if reqW > 0 && reqH > 0 {
        let scale = min(Double(reqW) / Double(inW), Double(reqH) / Double(inH))
        outW = max(2, (Int(round(Double(inW) * scale)) / 2) * 2)
        outH = max(2, (Int(round(Double(inH) * scale)) / 2) * 2)
    } else {
        outW = (inW / 2) * 2
        outH = (inH / 2) * 2
    }

    // Reader setup
    let reader = try AVAssetReader(asset: asset)
    let readerSettings: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelBufferMetalCompatibilityKey as String: true
    ]
    let readerOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: readerSettings)
    readerOutput.alwaysCopiesSampleData = false
    reader.add(readerOutput)

    // Writer setup (VideoToolbox Hardware H.264 / HEVC / ProRes 422, BT.709)
    let fileType: AVFileType = (codecArg == "prores") ? .mov : .mp4
    let writer = try AVAssetWriter(outputURL: outputURL, fileType: fileType)
    let is4K = (outW >= 3840)
    let videoSettings: [String: Any]
    if codecArg == "hevc" {
        videoSettings = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: outW,
            AVVideoHeightKey: outH,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: is4K ? 18_000_000 : 10_000_000,
                AVVideoMaxKeyFrameIntervalKey: 60,
                AVVideoAllowFrameReorderingKey: true
            ],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        ]
    } else if codecArg == "prores" {
        videoSettings = [
            AVVideoCodecKey: AVVideoCodecType.proRes422,
            AVVideoWidthKey: outW,
            AVVideoHeightKey: outH,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        ]
    } else {
        videoSettings = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: outW,
            AVVideoHeightKey: outH,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: is4K ? 24_000_000 : 12_000_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: 60,
                AVVideoAllowFrameReorderingKey: true
            ],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        ]
    }
    let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
    writerInput.expectsMediaDataInRealTime = false

    let pbAttrs: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: outW,
        kCVPixelBufferHeightKey as String: outH,
        kCVPixelBufferMetalCompatibilityKey as String: true
    ]
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: writerInput, sourcePixelBufferAttributes: pbAttrs)
    writer.add(writerInput)

    // Intermediate GPU textures (16-bit float for zero quantization loss between passes)
    let desc720 = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: inW, height: inH, mipmapped: false)
    desc720.usage = [.shaderRead, .shaderWrite]
    desc720.storageMode = .private

    let descMid = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: outW, height: inH, mipmapped: false)
    descMid.usage = [.shaderRead, .shaderWrite]
    descMid.storageMode = .private

    let desc1080 = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: outW, height: outH, mipmapped: false)
    desc1080.usage = [.shaderRead, .shaderWrite]
    desc1080.storageMode = .private

    var prevCleanTex = device.makeTexture(descriptor: desc720)!
    var currCleanTex = device.makeTexture(descriptor: desc720)!
    let midUpscaledTex = device.makeTexture(descriptor: descMid)!
    let upscaledTex = device.makeTexture(descriptor: desc1080)!

    guard reader.startReading() else {
        fputs("Reader failed to start: \(reader.error?.localizedDescription ?? "unknown")\n", stderr)
        exit(1)
    }
    guard writer.startWriting() else {
        fputs("Writer failed to start: \(writer.error?.localizedDescription ?? "unknown")\n", stderr)
        exit(1)
    }
    writer.startSession(atSourceTime: .zero)

    var frameIndex: UInt32 = 0
    var frameError: String? = nil
    let w720 = MTLSize(width: 16, height: 16, depth: 1)
    let g720 = MTLSize(width: (inW + 15) / 16, height: (inH + 15) / 16, depth: 1)
    let gMid = MTLSize(width: (outW + 15) / 16, height: (inH + 15) / 16, depth: 1)
    let w1080 = MTLSize(width: 16, height: 16, depth: 1)
    let g1080 = MTLSize(width: (outW + 15) / 16, height: (outH + 15) / 16, depth: 1)

    while let sample = readerOutput.copyNextSampleBuffer() {
        autoreleasepool {
            guard let inPB = CMSampleBufferGetImageBuffer(sample) else {
                frameError = "Frame \(frameIndex): missing CVImageBuffer"
                return
            }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)

            var yTexRef: CVMetalTexture?
            var uvTexRef: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, textureCache, inPB, nil, .r8Unorm, inW, inH, 0, &yTexRef)
            CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, textureCache, inPB, nil, .rg8Unorm, inW / 2, inH / 2, 1, &uvTexRef)
            guard let yRef = yTexRef, let uvRef = uvTexRef,
                  let yTex = CVMetalTextureGetTexture(yRef),
                  let uvTex = CVMetalTextureGetTexture(uvRef) else {
                frameError = "Frame \(frameIndex): failed to bind YUV Metal textures"
                return
            }

            var outPB: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool else {
                frameError = "Frame \(frameIndex): pixelBufferPool unavailable"
                return
            }
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outPB)
            guard let dstPB = outPB else {
                frameError = "Frame \(frameIndex): failed to allocate output pixel buffer"
                return
            }

            var outTexRef: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, textureCache, dstPB, nil, .bgra8Unorm, outW, outH, 0, &outTexRef)
            guard let oRef = outTexRef, let dstTex = CVMetalTextureGetTexture(oRef) else {
                frameError = "Frame \(frameIndex): failed to bind output Metal texture"
                return
            }

            guard let cmdBuf = commandQueue.makeCommandBuffer(),
                  let enc = cmdBuf.makeComputeCommandEncoder() else {
                frameError = "Frame \(frameIndex): failed to create Metal command buffer"
                return
            }

            // Pass 1: Deblock + Spatial/Temporal Denoise
            enc.setComputePipelineState(denoisePSO)
            enc.setTexture(yTex, index: 0)
            enc.setTexture(uvTex, index: 1)
            enc.setTexture(prevCleanTex, index: 2)
            enc.setTexture(currCleanTex, index: 3)
            var fi = frameIndex
            enc.setBytes(&fi, length: MemoryLayout<UInt32>.size, index: 0)
            enc.dispatchThreadgroups(g720, threadsPerThreadgroup: w720)

            // Pass 2A & 2B: Separable Lanczos-3 720p -> 1080p
            enc.setComputePipelineState(upscaleHPSO)
            enc.setTexture(currCleanTex, index: 0)
            enc.setTexture(midUpscaledTex, index: 1)
            enc.dispatchThreadgroups(gMid, threadsPerThreadgroup: w1080)

            enc.setComputePipelineState(upscaleVPSO)
            enc.setTexture(midUpscaledTex, index: 0)
            enc.setTexture(upscaledTex, index: 1)
            enc.dispatchThreadgroups(g1080, threadsPerThreadgroup: w1080)

            // Pass 3: Contrast-Adaptive Sharpening + Broadcast Grade + Bayer Dither
            enc.setComputePipelineState(sharpenPSO)
            enc.setTexture(upscaledTex, index: 0)
            enc.setTexture(dstTex, index: 1)
            var sh = sharpness
            enc.setBytes(&sh, length: MemoryLayout<Float>.size, index: 0)
            enc.dispatchThreadgroups(g1080, threadsPerThreadgroup: w1080)

            enc.endEncoding()
            cmdBuf.commit()
            cmdBuf.waitUntilCompleted()
            if cmdBuf.status == .error {
                frameError = "Frame \(frameIndex): Metal command error: \(cmdBuf.error?.localizedDescription ?? "unknown")"
                return
            }

            let waitDeadline = Date().addingTimeInterval(30.0)
            while !writerInput.isReadyForMoreMediaData {
                if writer.status == .failed || Date() > waitDeadline {
                    frameError = "Frame \(frameIndex): writer stalled or failed"
                    return
                }
                Thread.sleep(forTimeInterval: 0.001)
            }
            if !adaptor.append(dstPB, withPresentationTime: pts) {
                frameError = "Frame \(frameIndex): failed to append pixel buffer: \(writer.error?.localizedDescription ?? "unknown")"
                return
            }

            swap(&prevCleanTex, &currCleanTex)
            frameIndex += 1
        }
        if let err = frameError {
            fputs("Pipeline aborted: \(err)\n", stderr)
            writer.cancelWriting()
            exit(1)
        }
    }

    if reader.status == .failed {
        fputs("Reader failed: \(reader.error?.localizedDescription ?? "unknown")\n", stderr)
        writer.cancelWriting()
        exit(1)
    }
    if frameIndex == 0 {
        fputs("No frames decoded from input\n", stderr)
        writer.cancelWriting()
        exit(1)
    }

    writerInput.markAsFinished()
    let sem = DispatchSemaphore(value: 0)
    writer.finishWriting { sem.signal() }
    if sem.wait(timeout: .now() + 120) == .timedOut {
        fputs("Writer finishWriting timed out after 120s\n", stderr)
        writer.cancelWriting()
        exit(1)
    }

    if writer.status != .completed {
        fputs("Writer failed: \(writer.error?.localizedDescription ?? "unknown")\n", stderr)
        exit(1)
    }
    print("Metal video pipeline complete: \(frameIndex) frames -> \(outW)x\(outH)")
}

try main()
