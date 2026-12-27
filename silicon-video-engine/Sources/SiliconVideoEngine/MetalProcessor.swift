import Foundation
import Metal
import MetalFX
import CoreVideo

public struct GradeConfig: Sendable {
    public var exposure: Float = 0.0
    public var contrast: Float = 1.0
    public var saturation: Float = 1.0
    public var vibrance: Float = 0.0
    public var temperature: Float = 0.0
    public var sharpen: Float = 0.35
    public var vignette: Float = 0.15
    public var filmic: Float = 0.25
    public var denoise: Float = 0.0
    public var bloomIntensity: Float = 0.0
    public var bloomThreshold: Float = 0.72

    public init() {}
}

public enum SimMode: Int32, Sendable {
    case nebula = 0
    case caustics = 1
    case quantum = 2
    case raymarch = 3
    case cymatics = 4

    public init?(name: String) {
        switch name.lowercased() {
        case "nebula", "plasma": self = .nebula
        case "caustics", "cyber", "grid": self = .caustics
        case "quantum", "particles", "vortex": self = .quantum
        case "raymarch", "3d", "gyroid": self = .raymarch
        case "cymatics", "audio", "wave": self = .cymatics
        default: return nil
        }
    }
}

public enum BlendMode: Int32, Sendable {
    case normal = 0
    case add = 1
    case screen = 2
    case multiply = 3
    case overlay = 4
}

private struct GradeParamsGPU {
    var exposure: Float
    var contrast: Float
    var saturation: Float
    var vibrance: Float
    var temperature: Float
    var sharpen: Float
    var vignette: Float
    var filmic: Float
}

private struct SimParamsGPU {
    var time: Float
    var speed: Float
    var intensity: Float
    var mode: Int32
    var width: UInt32
    var height: UInt32
    var audioBass: Float
    var audioTreble: Float
}

private struct CompositeParamsGPU {
    var opacity: Float
    var scaleX: Float
    var scaleY: Float
    var offsetX: Float
    var offsetY: Float
    var rotation: Float
    var blendMode: Int32
}

public enum TransitionStyle: Int32, Sendable {
    case crossfade = 0
    case zoomBlur = 1
    case softWipe = 2
    case rgbGlitch = 3
}

private struct TransitionParamsGPU {
    var progress: Float
    var style: Int32
}

public final class MetalProcessor: @unchecked Sendable {
    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    private var textureCache: CVMetalTextureCache?

    private let simPipeline: MTLComputePipelineState
    private let gradePipeline: MTLComputePipelineState
    private let upscalePipeline: MTLComputePipelineState
    private let denoisePipeline: MTLComputePipelineState
    private let bloomBrightPipeline: MTLComputePipelineState
    private let bloomAddPipeline: MTLComputePipelineState
    private let compositePipeline: MTLComputePipelineState
    private let transitionPipeline: MTLComputePipelineState
    private let lut3dPipeline: MTLComputePipelineState

    // Cached MetalFX scaler, 3D LUT texture, & reusable intermediate textures to avoid per-frame allocations
    private var cachedScalerKey: String = ""
    private var cachedScaler: MTLFXSpatialScaler?
    private var cachedTextures: [String: MTLTexture] = [:]
    private var activeLUTTexture: MTLTexture?
    public var lutIntensity: Float = 0.85
    private let cacheLock = NSLock()

    public init() throws {
        guard let dev = MTLCreateSystemDefaultDevice() else {
            throw NSError(domain: "MetalProcessor", code: 1, userInfo: [NSLocalizedDescriptionKey: "No Metal GPU device available"])
        }
        guard let queue = dev.makeCommandQueue() else {
            throw NSError(domain: "MetalProcessor", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create MTLCommandQueue"])
        }
        self.device = dev
        self.commandQueue = queue

        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, dev, nil, &cache)
        self.textureCache = cache

        let opts = MTLCompileOptions()
        if #available(macOS 15.0, *) {
            opts.mathMode = .fast
        }
        let library = try dev.makeLibrary(source: MetalShaders.source, options: opts)

        func makePipe(_ name: String) throws -> MTLComputePipelineState {
            guard let fn = library.makeFunction(name: name) else {
                throw NSError(domain: "MetalProcessor", code: 3, userInfo: [NSLocalizedDescriptionKey: "Missing Metal kernel: \(name)"])
            }
            return try dev.makeComputePipelineState(function: fn)
        }

        self.simPipeline = try makePipe("sim_generator")
        self.gradePipeline = try makePipe("grade_and_sharpen")
        self.upscalePipeline = try makePipe("gpu_upscale")
        self.denoisePipeline = try makePipe("bilateral_denoise")
        self.bloomBrightPipeline = try makePipe("bloom_bright")
        self.bloomAddPipeline = try makePipe("bloom_blur_and_add")
        self.compositePipeline = try makePipe("composite_layer")
        self.transitionPipeline = try makePipe("gpu_transition")
        self.lut3dPipeline = try makePipe("apply_lut_3d")
    }

    public func loadLUT(presetOrPath: String, intensity: Float = 0.85) throws {
        let tex: MTLTexture
        if FileManager.default.fileExists(atPath: presetOrPath) {
            tex = try LUT3DEngine.loadCubeLUT(device: device, path: presetOrPath)
        } else {
            tex = try LUT3DEngine.makeBuiltInLUT(device: device, preset: presetOrPath)
        }
        cacheLock.lock()
        self.activeLUTTexture = tex
        self.lutIntensity = intensity
        cacheLock.unlock()
    }

    public func makeTexture(from pixelBuffer: CVPixelBuffer, usage: MTLTextureUsage = [.shaderRead, .shaderWrite]) -> (CVMetalTexture, MTLTexture)? {
        guard let cache = textureCache else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        var cvTex: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, pixelBuffer, nil,
            .bgra8Unorm, width, height, 0, &cvTex
        )
        guard status == kCVReturnSuccess, let cvT = cvTex, let mtlTex = CVMetalTextureGetTexture(cvT) else {
            return nil
        }
        _ = usage
        return (cvT, mtlTex)
    }

    public func makeIntermediateTexture(width: Int, height: Int, pixelFormat: MTLPixelFormat = .rgba16Float, slot: String = "default") -> MTLTexture? {
        let key = "\(slot)_\(width)x\(height)_\(pixelFormat.rawValue)"
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let existing = cachedTextures[key] {
            return existing
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private
        if let tex = device.makeTexture(descriptor: desc) {
            cachedTextures[key] = tex
            return tex
        }
        return nil
    }

    private func getCachedMetalFXScaler(inW: Int, inH: Int, outW: Int, outH: Int) -> MTLFXSpatialScaler? {
        let key = "\(inW)x\(inH)->\(outW)x\(outH)"
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if cachedScalerKey == key, let sc = cachedScaler {
            return sc
        }
        if let sc = AppleSiliconModules.makeMetalFXSpatialScaler(
            device: device, inputWidth: inW, inputHeight: inH,
            outputWidth: outW, outputHeight: outH, pixelFormat: .bgra8Unorm
        ) {
            cachedScalerKey = key
            cachedScaler = sc
            return sc
        }
        return nil
    }

    private func dispatch(_ encoder: MTLComputeCommandEncoder, pipeline: MTLComputePipelineState, width: Int, height: Int) {
        let w = pipeline.threadExecutionWidth
        let h = max(1, pipeline.maxTotalThreadsPerThreadgroup / w)
        let tgSize = MTLSize(width: w, height: h, depth: 1)
        let gridSize = MTLSize(width: (width + w - 1) / w, height: (height + h - 1) / h, depth: 1)
        encoder.dispatchThreadgroups(gridSize, threadsPerThreadgroup: tgSize)
    }

    @discardableResult
    public func enqueueSimulationFrame(
        into outputBuffer: CVPixelBuffer,
        time: Float,
        speed: Float = 1.0,
        intensity: Float = 1.2,
        mode: SimMode = .nebula,
        audioBass: Float = 0.0,
        audioTreble: Float = 0.0
    ) -> MTLCommandBuffer? {
        guard let (_, outTex) = makeTexture(from: outputBuffer),
              let cmdBuf = commandQueue.makeCommandBuffer(),
              let enc = cmdBuf.makeComputeCommandEncoder() else { return nil }

        let w = outTex.width
        let h = outTex.height
        var params = SimParamsGPU(
            time: time, speed: speed, intensity: intensity,
            mode: mode.rawValue, width: UInt32(w), height: UInt32(h),
            audioBass: audioBass, audioTreble: audioTreble
        )

        enc.setComputePipelineState(simPipeline)
        enc.setTexture(outTex, index: 0)
        enc.setBytes(&params, length: MemoryLayout<SimParamsGPU>.stride, index: 0)
        dispatch(enc, pipeline: simPipeline, width: w, height: h)
        enc.endEncoding()

        cmdBuf.commit()
        return cmdBuf
    }

    public func renderSimulationFrame(
        into outputBuffer: CVPixelBuffer,
        time: Float,
        speed: Float = 1.0,
        intensity: Float = 1.2,
        mode: SimMode = .nebula,
        audioBass: Float = 0.0,
        audioTreble: Float = 0.0
    ) {
        enqueueSimulationFrame(
            into: outputBuffer, time: time, speed: speed, intensity: intensity,
            mode: mode, audioBass: audioBass, audioTreble: audioTreble
        )?.waitUntilCompleted()
    }

    @discardableResult
    public func enqueueProcessFrame(
        input inputBuffer: CVPixelBuffer,
        output outputBuffer: CVPixelBuffer,
        grade: GradeConfig
    ) -> MTLCommandBuffer? {
        guard let (_, inTex) = makeTexture(from: inputBuffer),
              let (_, outTex) = makeTexture(from: outputBuffer),
              let cmdBuf = commandQueue.makeCommandBuffer() else { return nil }

        let outW = outTex.width
        let outH = outTex.height
        var currentTex: MTLTexture = inTex

        // 1) Optional Upscale: cached Apple MetalFX hardware Spatial Scaler when upscaling, fallback to Metal shader
        if inTex.width != outW || inTex.height != outH {
            if outW > inTex.width,
               let upTex = makeIntermediateTexture(width: outW, height: outH, pixelFormat: .bgra8Unorm, slot: "upscale"),
               let scaler = getCachedMetalFXScaler(inW: inTex.width, inH: inTex.height, outW: outW, outH: outH) {
                scaler.colorTexture = currentTex
                scaler.outputTexture = upTex
                scaler.encode(commandBuffer: cmdBuf)
                currentTex = upTex
            } else if let upTex = makeIntermediateTexture(width: outW, height: outH, slot: "upscale"),
                      let enc = cmdBuf.makeComputeCommandEncoder() {
                enc.setComputePipelineState(upscalePipeline)
                enc.setTexture(currentTex, index: 0)
                enc.setTexture(upTex, index: 1)
                dispatch(enc, pipeline: upscalePipeline, width: outW, height: outH)
                enc.endEncoding()
                currentTex = upTex
            }
        }

        // 2) Optional Bilateral Denoise
        if grade.denoise > 0.01 {
            if let dnTex = makeIntermediateTexture(width: outW, height: outH, slot: "denoise"),
               let enc = cmdBuf.makeComputeCommandEncoder() {
                var strength = grade.denoise
                enc.setComputePipelineState(denoisePipeline)
                enc.setTexture(currentTex, index: 0)
                enc.setTexture(dnTex, index: 1)
                enc.setBytes(&strength, length: MemoryLayout<Float>.stride, index: 0)
                dispatch(enc, pipeline: denoisePipeline, width: outW, height: outH)
                enc.endEncoding()
                currentTex = dnTex
            }
        }

        // 3) Optional Bloom
        if grade.bloomIntensity > 0.01 {
            if let brightTex = makeIntermediateTexture(width: outW, height: outH, slot: "bloomBright"),
               let bloomOutTex = makeIntermediateTexture(width: outW, height: outH, slot: "bloomOut") {
                if let enc = cmdBuf.makeComputeCommandEncoder() {
                    var thresh = grade.bloomThreshold
                    enc.setComputePipelineState(bloomBrightPipeline)
                    enc.setTexture(currentTex, index: 0)
                    enc.setTexture(brightTex, index: 1)
                    enc.setBytes(&thresh, length: MemoryLayout<Float>.stride, index: 0)
                    dispatch(enc, pipeline: bloomBrightPipeline, width: outW, height: outH)
                    enc.endEncoding()
                }
                if let enc = cmdBuf.makeComputeCommandEncoder() {
                    var bInt = grade.bloomIntensity
                    enc.setComputePipelineState(bloomAddPipeline)
                    enc.setTexture(currentTex, index: 0)
                    enc.setTexture(brightTex, index: 1)
                    enc.setTexture(bloomOutTex, index: 2)
                    enc.setBytes(&bInt, length: MemoryLayout<Float>.stride, index: 0)
                    dispatch(enc, pipeline: bloomAddPipeline, width: outW, height: outH)
                    enc.endEncoding()
                    currentTex = bloomOutTex
                }
            }
        }

        // 4) Optional Hardware 3D LUT (.cube / Film Preset) Pass
        cacheLock.lock()
        let lutTex = activeLUTTexture
        let lutStr = lutIntensity
        cacheLock.unlock()
        if let lt = lutTex,
           let lutOut = makeIntermediateTexture(width: outW, height: outH, slot: "lut3d"),
           let enc = cmdBuf.makeComputeCommandEncoder() {
            var strength = lutStr
            enc.setComputePipelineState(lut3dPipeline)
            enc.setTexture(currentTex, index: 0)
            enc.setTexture(lt, index: 1)
            enc.setTexture(lutOut, index: 2)
            enc.setBytes(&strength, length: MemoryLayout<Float>.stride, index: 0)
            dispatch(enc, pipeline: lut3dPipeline, width: outW, height: outH)
            enc.endEncoding()
            currentTex = lutOut
        }

        // 5) Final Grade + ACES Filmic + CAS Sharpening -> Output CVPixelBuffer
        if let enc = cmdBuf.makeComputeCommandEncoder() {
            var gp = GradeParamsGPU(
                exposure: grade.exposure,
                contrast: grade.contrast,
                saturation: grade.saturation,
                vibrance: grade.vibrance,
                temperature: grade.temperature,
                sharpen: grade.sharpen,
                vignette: grade.vignette,
                filmic: grade.filmic
            )
            enc.setComputePipelineState(gradePipeline)
            enc.setTexture(currentTex, index: 0)
            enc.setTexture(outTex, index: 1)
            enc.setBytes(&gp, length: MemoryLayout<GradeParamsGPU>.stride, index: 0)
            dispatch(enc, pipeline: gradePipeline, width: outW, height: outH)
            enc.endEncoding()
        }

        cmdBuf.commit()
        return cmdBuf
    }

    public func processFrame(
        input inputBuffer: CVPixelBuffer,
        output outputBuffer: CVPixelBuffer,
        grade: GradeConfig
    ) {
        enqueueProcessFrame(input: inputBuffer, output: outputBuffer, grade: grade)?.waitUntilCompleted()
    }

    public func composite(
        base baseBuffer: CVPixelBuffer,
        overlay topBuffer: CVPixelBuffer,
        output outBuffer: CVPixelBuffer,
        opacity: Float = 1.0,
        scaleX: Float = 1.0,
        scaleY: Float = 1.0,
        offsetX: Float = 0.0,
        offsetY: Float = 0.0,
        rotation: Float = 0.0,
        blendMode: BlendMode = .normal
    ) {
        guard let (_, baseTex) = makeTexture(from: baseBuffer),
              let (_, topTex) = makeTexture(from: topBuffer),
              let (_, outTex) = makeTexture(from: outBuffer),
              let cmdBuf = commandQueue.makeCommandBuffer(),
              let enc = cmdBuf.makeComputeCommandEncoder() else { return }

        var cp = CompositeParamsGPU(
            opacity: opacity,
            scaleX: scaleX,
            scaleY: scaleY,
            offsetX: offsetX,
            offsetY: offsetY,
            rotation: rotation,
            blendMode: blendMode.rawValue
        )
        enc.setComputePipelineState(compositePipeline)
        enc.setTexture(baseTex, index: 0)
        enc.setTexture(topTex, index: 1)
        enc.setTexture(outTex, index: 2)
        enc.setBytes(&cp, length: MemoryLayout<CompositeParamsGPU>.stride, index: 0)
        dispatch(enc, pipeline: compositePipeline, width: outTex.width, height: outTex.height)
        enc.endEncoding()

        cmdBuf.commit()
        cmdBuf.waitUntilCompleted()
    }

    public func transition(
        from fromBuffer: CVPixelBuffer,
        to toBuffer: CVPixelBuffer,
        output outBuffer: CVPixelBuffer,
        progress: Float,
        style: TransitionStyle = .zoomBlur
    ) {
        guard let (_, fromTex) = makeTexture(from: fromBuffer),
              let (_, toTex) = makeTexture(from: toBuffer),
              let (_, outTex) = makeTexture(from: outBuffer),
              let cmdBuf = commandQueue.makeCommandBuffer(),
              let enc = cmdBuf.makeComputeCommandEncoder() else { return }

        var tp = TransitionParamsGPU(progress: progress, style: style.rawValue)
        enc.setComputePipelineState(transitionPipeline)
        enc.setTexture(fromTex, index: 0)
        enc.setTexture(toTex, index: 1)
        enc.setTexture(outTex, index: 2)
        enc.setBytes(&tp, length: MemoryLayout<TransitionParamsGPU>.stride, index: 0)
        dispatch(enc, pipeline: transitionPipeline, width: outTex.width, height: outTex.height)
        enc.endEncoding()

        cmdBuf.commit()
        cmdBuf.waitUntilCompleted()
    }
}
