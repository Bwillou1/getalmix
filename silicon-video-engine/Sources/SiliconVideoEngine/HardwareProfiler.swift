import Foundation
import Metal
import VideoToolbox

public enum AppleSiliconGen: String, Sendable {
    case m1 = "Apple M1"
    case m2 = "Apple M2"
    case m3 = "Apple M3"
    case m4 = "Apple M4"
    case unknown = "Apple Silicon"

    public var optimalInFlightFrames: Int {
        switch self {
        case .m4: return 4
        case .m3: return 3
        case .m2, .m1: return 3
        case .unknown: return 2
        }
    }

    public var supportsDynamicCaching: Bool {
        switch self {
        case .m3, .m4: return true
        default: return false
        }
    }

    public var supportsAV1HardwareDecode: Bool {
        switch self {
        case .m3, .m4: return true
        default: return false
        }
    }
}

public struct HardwareProfile: Sendable {
    public let cpuBrand: String
    public let generation: AppleSiliconGen
    public let logicalCores: Int
    public let unifiedMemoryGB: Double
    public let gpuName: String
    public let maxWorkingSetGB: Double
    public let hasUnifiedMemory: Bool
    public let supportsHEVCHardwareEncode: Bool
    public let supportsProResHardwareEncode: Bool

    public static func detect() -> HardwareProfile {
        let cpuBrand = sysctlString("machdep.cpu.brand_string") ?? "Apple Silicon"
        let cores = ProcessInfo.processInfo.processorCount
        let memBytes = ProcessInfo.processInfo.physicalMemory
        let memGB = Double(memBytes) / (1024.0 * 1024.0 * 1024.0)

        let gen: AppleSiliconGen
        if cpuBrand.contains("M4") { gen = .m4 }
        else if cpuBrand.contains("M3") { gen = .m3 }
        else if cpuBrand.contains("M2") { gen = .m2 }
        else if cpuBrand.contains("M1") { gen = .m1 }
        else { gen = .unknown }

        let device = MTLCreateSystemDefaultDevice()
        let gpuName = device?.name ?? "Unknown Metal GPU"
        let maxWS = Double(device?.recommendedMaxWorkingSetSize ?? 0) / (1024.0 * 1024.0 * 1024.0)
        let unified = device?.hasUnifiedMemory ?? true

        let hevcHW = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        let proresHW = VTIsHardwareDecodeSupported(kCMVideoCodecType_AppleProRes422)

        return HardwareProfile(
            cpuBrand: cpuBrand,
            generation: gen,
            logicalCores: cores,
            unifiedMemoryGB: memGB,
            gpuName: gpuName,
            maxWorkingSetGB: maxWS,
            hasUnifiedMemory: unified,
            supportsHEVCHardwareEncode: hevcHW,
            supportsProResHardwareEncode: proresHW
        )
    }

    private static func sysctlString(_ name: String) -> String? {
        var size: size_t = 0
        sysctlbyname(name, nil, &size, nil, 0)
        guard size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname(name, &buffer, &size, nil, 0)
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    public func printReport() {
        let neural = AppleNeuralVideoProcessor.detectCapabilities()
        let llm = AppleLLMEngine.availabilityStatus()
        TerminalUI.banner()
        TerminalUI.box(title: "HARDWARE PROFILE", rows: [
            ("CPU / SoC", "\(cpuBrand) (\(generation.rawValue))"),
            ("Logical Cores", "\(logicalCores)"),
            ("Unified Memory", "\(String(format: "%.1f", unifiedMemoryGB)) GB (Zero-Copy: \(hasUnifiedMemory ? TerminalUI.green("YES") : TerminalUI.red("NO")))"),
            ("Metal GPU", gpuName),
            ("GPU Working Set", "\(String(format: "%.2f", maxWorkingSetGB)) GB"),
            ("Dynamic Caching", generation.supportsDynamicCaching ? TerminalUI.green("YES (M3/M4)") : "NO"),
            ("AV1 HW Decode", generation.supportsAV1HardwareDecode ? TerminalUI.green("YES (M3/M4)") : "NO"),
            ("HEVC HW Engine", supportsHEVCHardwareEncode ? TerminalUI.green("YES (VideoToolbox)") : "NO"),
            ("ProRes HW Engine", supportsProResHardwareEncode ? TerminalUI.green("YES (Media Engine)") : "NO"),
            ("ML Frame Interp", neural.frameRateConversion ? TerminalUI.green("YES (VTFrameRateConversion 8K)") : "NO"),
            ("ML Super-Res", neural.superResolution ? TerminalUI.green("YES (VT SuperResolution Scaler)") : "NO"),
            ("ML Motion Blur", neural.motionBlur ? TerminalUI.green("YES (VT Optical-Flow MotionBlur)") : "NO"),
            ("ML Temp Denoise", neural.temporalDenoise ? TerminalUI.green("YES (VT TemporalNoiseFilter)") : "NO"),
            ("On-Device LLM", llm.available ? TerminalUI.green(llm.message) : TerminalUI.yellow(llm.message)),
            ("In-Flight Frames", "\(generation.optimalInFlightFrames) (async quad buffering)")
        ])
    }
}
