import Foundation

func printUsage() {
    print("""
    Silicon Video Engine (SVE) — Native Apple Silicon (M1–M4) Metal + VideoToolbox Engine

    USAGE:
      sve info
          Show M1–M4 SoC, Metal GPU, Unified Memory, and VideoToolbox hardware capabilities.

      sve sim --mode <nebula|caustics|quantum|raymarch|cymatics> --out <file.mp4> [--res 1080p|4k] [--fps 60] [--dur 5] [--codec hevc|hevc10|h264|prores422]
          Run real-time Metal 3 GPU procedural simulation (including 3D SDF Raymarching & Cymatics) on M4.

      sve enhance --in <input.mp4> --out <output.mp4> [--res 4k|1080p] [--lut kodak2383|tealorange|cyberneon|noir|file.cube] [--sharpen 0.4] [--denoise 0.0] [--bloom 0.0] [--filmic 0.3] [--codec hevc|hevc10|h264|prores422]
          GPU-accelerated MetalFX upscale, 3D LUT (.cube), bilateral denoise, bloom, ACES filmic, and CAS sharpening.

      sve turbo --in <input.mp4> --out <output.mp4> [--workers 4] [--res 4k|1080p] [--lut kodak2383|file.cube] [--bloom 0.2] [--sharpen 0.4]
          Av1an-style Parallel Multi-Engine GOP-Chunk Transcoder (saturates M4 CPU + GPU + VideoToolbox concurrently).

      sve interpolate --in <input.mp4> --out <smooth.mp4> [--factor 2] [--slowmo]
          Apple Silicon Hardware ML Optical-Flow Frame Interpolation (VTFrameRateConversion: 30->60/120fps up to 8K).

      sve superres --in <lowres.mp4> --out <ml_hd.mp4> [--scale 2]
          Apple Silicon Hardware Neural Engine ML Super-Resolution (VTLowLatencySuperResolutionScaler).

      sve motionblur --in <input.mp4> --out <cinema.mp4> [--strength 55]
          Apple Silicon Hardware Optical-Flow Cinema Motion Blur (VTMotionBlur).

      sve denoise-ml --in <noisy.mp4> --out <clean.mp4> [--strength 0.65]
          Apple Silicon Hardware Multi-Frame Temporal Noise Filter (VTTemporalNoiseFilter).

      sve automaster --in <raw.mp4> --out <cinema_4k.mp4> [--lut kodak2383] [--denoise 0.5] [--res 4k]
          1-command Hollywood Studio AI Pipeline: Hardware Temporal ML Denoise -> MetalFX 4K + 3D LUT + ACES + CAS.

      sve cut --in <input.mp4> --out <output.mp4> --start <sec> --end <sec>
          Frame-accurate Smart Cut (0ms drift: VideoToolbox boundary + lossless interior stream copy).

      sve scenes --in <input.mp4> [--threshold 0.30]
          Automatic scene-change detection with frame numbers and timestamps.

      sve beats --in <input.mp4> [--db -12.0]
          Accelerate (vDSP) vectorized audio beat/energy peak detection for beat-synced cutting.

      sve displays
          Enumerate displays & windows available for zero-copy ScreenCaptureKit 60fps capture.

      sve capture --out <screen.mp4> [--dur 5] [--fps 60] [--enhance]
          60fps ScreenCaptureKit Retina display capture -> optional Metal 3 enhancement -> HEVC VideoToolbox.

      sve smartcrop --in <landscape.mp4> --out <vertical.mp4>
          Vision Neural Engine subject tracking to convert 16:9 landscape into 9:16 vertical (1080x1920).

      sve captions --in <video.mp4> --out <subs.srt> [--locale fr-FR]
          On-device Apple Speech transcription into timed .srt subtitles.

      sve ai --task <summary|chapters|meta|translate|edit> --in <file.srt|video.mp4> [--out <file>] [--lang French] [--prompt "..."] [--locale fr-FR]
          On-device Apple FoundationModels LLM assistant (summarize, chapters, title/tags, translate SRT, or prompt-to-edit).

      sve assemble --project <timeline.json> --out <master.mp4>
      sve assemble --sim <mode> [--video <clip.mp4>] [--image <overlay.png>] [--audio <music.m4a>] [--title "Text"] --out <master.mp4>
          Multi-track GPU Video + Image + Audio-Reactive Metal Sim (vDSP FFT) + Vector Title + Audio Mix assembly.

      sve master-audio --in <audio.m4a> --out <mastered.m4a> [--bass 3.5] [--presence 2.5] [--air 2.0]
          AVAudioEngine offline studio audio mastering (3-band broadcast EQ).

      sve fetch --url <https://...> --out <file.mp4> [--workers 8] [--enhance-4k]
          100% Native URLSession HTTP/3 multi-connection & parallel HLS (.m3u8) fetcher.

      sve stream --mode <nebula|caustics|quantum> [--port 8787] [--res 720p|1080p] [--fps 60] [--bitrate 8000] [--dur 10]
          100% Native Metal GPU -> VideoToolbox VTCompressionSession -> Network.framework live stream.

      sve bench [--dur 3]
          Run M4 GPU + VideoToolbox stress-test simulations (1080p60 & 4K60) and report FPS, ms/frame, and throughput.
    """)
}

func parseArgs() -> (cmd: String, flags: [String: String]) {
    let args = Array(CommandLine.arguments.dropFirst())
    guard let cmd = args.first else { return ("help", [:]) }
    var flags: [String: String] = [:]
    var i = 1
    while i < args.count {
        let a = args[i]
        if a.hasPrefix("--") {
            let key = String(a.dropFirst(2))
            if i + 1 < args.count && !args[i + 1].hasPrefix("--") {
                flags[key] = args[i + 1]
                i += 2
            } else {
                flags[key] = "true"
                i += 1
            }
        } else {
            i += 1
        }
    }
    return (cmd, flags)
}

func parseRes(_ s: String?) -> (Int, Int)? {
    guard let s = s?.lowercased() else { return nil }
    switch s {
    case "4k", "2160p", "uhd": return (3840, 2160)
    case "1440p", "2k": return (2560, 1440)
    case "1080p", "fhd": return (1920, 1080)
    case "720p", "hd": return (1280, 720)
    default:
        let parts = s.split(separator: "x")
        if parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]) {
            return (w, h)
        }
        return nil
    }
}

func formatBytes(_ b: Int64) -> String {
    let mb = Double(b) / (1024.0 * 1024.0)
    return String(format: "%.2f MB", mb)
}

@main
struct SVEEntry {
    static func main() async {
        let (cmd, flags) = parseArgs()

        do {
            switch cmd {
            case "info":
                HardwareProfile.detect().printReport()

            case "sim":
                let mode = SimMode(name: flags["mode"] ?? "nebula") ?? .nebula
                let (w, h) = parseRes(flags["res"]) ?? (1920, 1080)
                let fps = Int(flags["fps"] ?? "60") ?? 60
                let dur = Double(flags["dur"] ?? "5") ?? 5.0
                let codec = VideoCodecOption(rawValue: flags["codec"] ?? "hevc") ?? .hevc
                let out = flags["out"] ?? "sim_\(mode)_\(w)x\(h).\(codec.fileExtension)"

                let metal = try MetalProcessor()
                if let lutSpec = flags["lut"] {
                    try metal.loadLUT(presetOrPath: lutSpec, intensity: Float(flags["lut-strength"] ?? "0.85") ?? 0.85)
                    print("🎞️  Loaded 3D LUT on M4 GPU (MTLTexture3D): \(lutSpec)")
                }
                let vt = VideoToolboxEngine(metal: metal)
                print("🚀 Running Metal GPU Simulation [\(mode)] \(w)x\(h) @ \(fps)fps (\(dur)s, codec=\(codec.rawValue))...")
                let stats = try vt.runSimulation(
                    outputPath: out, width: w, height: h, fps: fps,
                    durationSeconds: dur, mode: mode, codec: codec
                )
                print("""
                ✅ Simulation Complete:
                   Frames     : \(stats.framesRendered)
                   Time       : \(String(format: "%.2f", stats.elapsedSeconds)) s
                   Speed      : \(String(format: "%.1f", stats.averageFPS)) FPS (\(String(format: "%.2f", stats.msPerFrame)) ms/frame)
                   Size       : \(formatBytes(stats.outputBytes))
                   Output     : \(stats.outputPath)
                """)

            case "enhance":
                guard let input = flags["in"], let out = flags["out"] else {
                    print("❌ Missing --in or --out")
                    return
                }
                let res = parseRes(flags["res"])
                var grade = GradeConfig()
                grade.exposure = Float(flags["exposure"] ?? "0") ?? 0
                grade.contrast = Float(flags["contrast"] ?? "1.08") ?? 1.08
                grade.saturation = Float(flags["sat"] ?? "1.10") ?? 1.10
                grade.vibrance = Float(flags["vibrance"] ?? "0.15") ?? 0.15
                grade.temperature = Float(flags["temp"] ?? "0") ?? 0
                grade.sharpen = Float(flags["sharpen"] ?? "0.45") ?? 0.45
                grade.denoise = Float(flags["denoise"] ?? "0.0") ?? 0.0
                grade.bloomIntensity = Float(flags["bloom"] ?? "0.0") ?? 0.0
                grade.filmic = Float(flags["filmic"] ?? "0.25") ?? 0.25
                let codec = VideoCodecOption(rawValue: flags["codec"] ?? "hevc") ?? .hevc

                let metal = try MetalProcessor()
                if let lutSpec = flags["lut"] {
                    try metal.loadLUT(presetOrPath: lutSpec, intensity: Float(flags["lut-strength"] ?? "0.85") ?? 0.85)
                    print("🎞️  Loaded 3D LUT on M4 GPU (MTLTexture3D): \(lutSpec)")
                }
                let vt = VideoToolboxEngine(metal: metal)
                print("✨ Enhancing \(input) on M4 Metal GPU -> \(out)...")
                let stats = try await vt.enhanceVideo(
                    inputPath: input, outputPath: out,
                    targetWidth: res?.0, targetHeight: res?.1,
                    grade: grade, codec: codec
                )
                print("""
                ✅ Enhancement Complete:
                   Frames     : \(stats.framesRendered)
                   Time       : \(String(format: "%.2f", stats.elapsedSeconds)) s
                   Speed      : \(String(format: "%.1f", stats.averageFPS)) FPS (\(String(format: "%.2f", stats.msPerFrame)) ms/frame)
                   Size       : \(formatBytes(stats.outputBytes))
                   Output     : \(stats.outputPath)
                """)

            case "cut":
                guard let input = flags["in"], let out = flags["out"],
                      let sStr = flags["start"], let eStr = flags["end"],
                      let start = Double(sStr), let end = Double(eStr) else {
                    print("❌ Usage: sve cut --in <in.mp4> --out <out.mp4> --start <sec> --end <sec>")
                    return
                }
                let res = try await SmartCutEngine.smartCut(inputPath: input, outputPath: out, start: start, end: end)
                print("""
                ✂️  Smart Cut Complete:
                   Mode       : \(res.mode)
                   Clip Dur   : \(String(format: "%.3f", res.durationSeconds)) s
                   Time       : \(String(format: "%.3f", res.elapsedSeconds)) s
                   Keyframes  : \(res.keyframesUsed) analyzed
                   Re-encoded : \(String(format: "%.3f", res.reencodedBoundarySeconds)) s (boundary only)
                   Output     : \(res.outputPath)
                """)

            case "scenes":
                guard let input = flags["in"] else {
                    print("❌ Missing --in")
                    return
                }
                let thresh = Float(flags["threshold"] ?? "0.20") ?? 0.20
                let scenes = try await SmartCutEngine.detectScenes(inputPath: input, threshold: thresh)
                print("🎬 Accelerate vDSP detected \(scenes.count) scene changes (threshold=\(thresh)):")
                for s in scenes {
                    print(String(format: "   - Frame %6d @ %8.3f s (delta=%.3f)", s.frame, s.timestamp, s.deltaScore))
                }

            case "beats":
                guard let input = flags["in"] else {
                    print("❌ Missing --in")
                    return
                }
                let thresh = Float(flags["db"] ?? "-12.0") ?? -12.0
                let peaks = try await AppleSiliconModules.detectAudioPeaks(inputPath: input, thresholdDB: thresh)
                print("🎵 Accelerate vDSP detected \(peaks.count) audio peaks (>= \(thresh) dB):")
                for p in peaks.prefix(30) {
                    print(String(format: "   - %8.3f s  (%5.1f dBFS)", p.timestamp, p.energyDB))
                }

            case "displays":
                let targets = try await AppleSiliconModules.listCaptureTargets()
                print("🖥️  ScreenCaptureKit Displays:")
                for d in targets.displays { print("   - \(d)") }
                print("🪟 ScreenCaptureKit Top Windows:")
                for w in targets.windows { print("   - \(w)") }

            case "capture":
                let out = flags["out"] ?? "screen_capture.mp4"
                let dur = Double(flags["dur"] ?? "5") ?? 5.0
                let fps = Int(flags["fps"] ?? "60") ?? 60
                let enhance = flags["enhance"] == "true"
                print("🎥 ScreenCaptureKit capturing main display (\(dur)s @ \(fps)fps, enhance=\(enhance)) -> \(out)...")
                let frames = try await ScreenCaptureEngine.captureMainDisplay(outputPath: out, durationSeconds: dur, fps: fps, enhance: enhance)
                print("✅ Captured \(frames) frames to \(out)")

            case "smartcrop":
                guard let input = flags["in"], let out = flags["out"] else {
                    print("❌ Missing --in or --out")
                    return
                }
                print("🧠 Vision Neural Engine SmartCrop 16:9 -> 9:16 (1080x1920)...")
                let frames = try await SmartCropAndSpeech.smartCropVertical(inputPath: input, outputPath: out)
                print("✅ SmartCrop complete: \(frames) frames written to \(out)")

            case "captions":
                guard let input = flags["in"], let out = flags["out"] else {
                    print("❌ Missing --in or --out")
                    return
                }
                let loc = flags["locale"] ?? "fr-FR"
                print("🗣️  Apple Speech on-device transcription (\(loc)) -> \(out)...")
                let count = try await SmartCropAndSpeech.generateCaptionsSRT(inputPath: input, outputSRTPath: out, localeID: loc)
                print("✅ Generated \(count) subtitle blocks in \(out)")

            case "ai":
                guard let task = flags["task"]?.lowercased(), let input = flags["in"] else {
                    print("❌ Usage: sve ai --task <summary|chapters|meta|translate|edit> --in <file.srt|video.mp4> [--out <file>] [--lang French] [--prompt \"...\"]")
                    return
                }
                let lang = flags["lang"] ?? "French"
                let loc = flags["locale"] ?? "fr-FR"
                let outPath = flags["out"] ?? "output_ai.mp4"

                let result: String
                switch task {
                case "summary", "summarize":
                    let text = try await AppleLLMEngine.loadOrTranscribeText(inputPath: input, localeID: loc)
                    print("🤖 Apple FoundationModels summarizing on-device...")
                    result = try await AppleLLMEngine.summarize(transcript: text, language: lang)
                case "chapters":
                    let text = try await AppleLLMEngine.loadOrTranscribeText(inputPath: input, localeID: loc)
                    print("🤖 Apple FoundationModels generating chapters on-device...")
                    result = try await AppleLLMEngine.generateChapters(srtText: text, language: lang)
                case "meta", "metadata":
                    let text = try await AppleLLMEngine.loadOrTranscribeText(inputPath: input, localeID: loc)
                    print("🤖 Apple FoundationModels generating title/description/hashtags...")
                    result = try await AppleLLMEngine.generateMetadata(transcript: text, language: lang)
                case "translate":
                    let text = try await AppleLLMEngine.loadOrTranscribeText(inputPath: input, localeID: loc)
                    print("🤖 Apple FoundationModels translating SRT into \(lang)...")
                    result = try await AppleLLMEngine.translateSRT(srtText: text, targetLanguage: lang)
                case "edit", "prompt":
                    guard let promptText = flags["prompt"] else {
                        print("❌ Missing --prompt for --task edit")
                        return
                    }
                    print("🤖 Apple FoundationModels planning `sve` edit command...")
                    result = try await AppleLLMEngine.planEditCommand(request: promptText, inputPath: input, outputPath: outPath)
                default:
                    print("❌ Unknown --task '\(task)'. Use: summary | chapters | meta | translate | edit")
                    return
                }

                if let savePath = flags["out"], task != "edit" && task != "prompt" {
                    try result.write(toFile: savePath, atomically: true, encoding: .utf8)
                    print("✅ Saved AI output -> \(savePath)\n")
                }
                print(result)

            case "assemble":
                guard let out = flags["out"] else {
                    print("❌ Missing --out")
                    return
                }
                let metal = try MetalProcessor()
                let assembler = TimelineAssemblyEngine(metal: metal)
                let project: TimelineProjectSpec

                if let projPath = flags["project"] {
                    let data = try Data(contentsOf: URL(fileURLWithPath: projPath))
                    project = try JSONDecoder().decode(TimelineProjectSpec.self, from: data)
                } else {
                    let (w, h) = parseRes(flags["res"]) ?? (1920, 1080)
                    let fps = Int(flags["fps"] ?? "60") ?? 60
                    let dur = Double(flags["dur"] ?? "3") ?? 3.0
                    var clips: [TimelineClipSpec] = []

                    if let vid = flags["video"] {
                        clips.append(TimelineClipSpec(type: "video", path: vid, simMode: nil, start: 0, duration: dur, blendMode: "normal", opacity: 1.0, scale: 1.0, offsetX: 0, offsetY: 0, fadeIn: 0.3, fadeOut: 0.3))
                    } else {
                        let mode = flags["sim"] ?? "raymarch"
                        clips.append(TimelineClipSpec(type: "sim", path: nil, simMode: mode, start: 0, duration: dur, blendMode: "normal", opacity: 1.0, scale: 1.0, offsetX: 0, offsetY: 0, fadeIn: 0.3, fadeOut: 0.3))
                    }
                    if let img = flags["image"] {
                        clips.append(TimelineClipSpec(type: "image", path: img, simMode: nil, start: 0, duration: dur, blendMode: "screen", opacity: 0.85, scale: 1.0, offsetX: 0, offsetY: 0, fadeIn: 0.3, fadeOut: 0.3))
                    }
                    var audioTracks: [AudioTrackSpec] = []
                    if let aud = flags["audio"] {
                        audioTracks.append(AudioTrackSpec(path: aud, start: 0, duration: dur, volume: 0.9, fadeIn: 0.4, fadeOut: 0.5))
                    }
                    var titles: [TitleOverlaySpec] = []
                    if let titleText = flags["title"] {
                        titles.append(TitleOverlaySpec(text: titleText, start: 0.2, duration: max(0.5, dur - 0.4), fontSize: 68, yNormalized: 0.0))
                    }
                    project = TimelineProjectSpec(
                        width: w, height: h, fps: fps,
                        codec: flags["codec"] ?? "hevc", bitrateMbps: 25.0,
                        clips: clips, audioTracks: audioTracks, titles: titles
                    )
                }

                print("🎬 Assembling Multi-Track Project (\(project.width)x\(project.height) @ \(project.fps)fps) -> \(out)...")
                let stats = try await assembler.assemble(project: project, outputPath: out)
                print("""
                ✅ Assembly Complete:
                   Frames     : \(stats.framesRendered)
                   Time       : \(String(format: "%.2f", stats.elapsedSeconds)) s
                   Speed      : \(String(format: "%.1f", stats.averageFPS)) FPS (\(String(format: "%.2f", stats.msPerFrame)) ms/frame)
                   Size       : \(formatBytes(stats.outputBytes))
                   Output     : \(stats.outputPath)
                """)

            case "master-audio":
                guard let input = flags["in"], let out = flags["out"] else {
                    print("❌ Missing --in or --out")
                    return
                }
                let bass = Float(flags["bass"] ?? "3.5") ?? 3.5
                let pres = Float(flags["presence"] ?? "2.5") ?? 2.5
                let air = Float(flags["air"] ?? "2.0") ?? 2.0
                print("🎚️  AVAudioEngine Offline Studio Mastering (Bass +\(bass)dB, Presence +\(pres)dB, Air +\(air)dB)...")
                let dt = try AudioEnginePro.masterAudio(inputPath: input, outputPath: out, bassBoostDB: bass, presenceDB: pres, airDB: air)
                print(String(format: "✅ Audio Mastered in %.3f s -> %@", dt, out))

            case "fetch":
                guard let url = flags["url"], let out = flags["out"] else {
                    print("❌ Missing --url or --out")
                    return
                }
                let workers = Int(flags["workers"] ?? "8") ?? 8
                print("⚡ Native HTTP/3 & Parallel HLS Fetch (\(workers) workers) -> \(out)...")
                let res = try await NativeMediaFetchEngine.fetch(urlString: url, outputPath: out, concurrency: workers)
                print("""
                ✅ Fetch Complete:
                   Mode       : \(res.mode)
                   Size       : \(formatBytes(res.bytesDownloaded))
                   Time       : \(String(format: "%.2f", res.elapsedSeconds)) s (\(String(format: "%.2f", res.speedMBps)) MB/s)
                   Output     : \(res.outputPath)
                """)
                if flags["enhance-4k"] == "true" {
                    let enhOut = out + ".4k.mp4"
                    let metal = try MetalProcessor()
                    let vt = VideoToolboxEngine(metal: metal)
                    print("✨ Auto-Enhancing fetched video to 4K via MetalFX + CAS + ACES -> \(enhOut)...")
                    let stats = try await vt.enhanceVideo(inputPath: out, outputPath: enhOut, targetWidth: 3840, targetHeight: 2160, grade: GradeConfig(), codec: .hevc)
                    print("   -> 4K Done: \(stats.framesRendered) frames @ \(String(format: "%.1f", stats.averageFPS)) FPS -> \(enhOut)")
                }

            case "turbo":
                guard let input = flags["in"], let out = flags["out"] else {
                    print("❌ Missing --in or --out")
                    return
                }
                let workers = Int(flags["workers"] ?? "4") ?? 4
                let res = parseRes(flags["res"])
                var grade = GradeConfig()
                grade.sharpen = Float(flags["sharpen"] ?? "0.45") ?? 0.45
                grade.bloomIntensity = Float(flags["bloom"] ?? "0.0") ?? 0.0
                grade.filmic = Float(flags["filmic"] ?? "0.25") ?? 0.25
                let codec = VideoCodecOption(rawValue: flags["codec"] ?? "hevc") ?? .hevc
                print("⚡ Turbo Parallel Multi-Engine Transcode (\(workers) parallel workers) -> \(out)...")
                let stats = try await ParallelChunkEngine.turboEnhance(
                    inputPath: input, outputPath: out, workers: workers,
                    targetWidth: res?.0, targetHeight: res?.1,
                    grade: grade, lutPresetOrPath: flags["lut"], codec: codec
                )
                print("""
                ✅ Turbo Parallel Transcode Complete:
                   Frames     : \(stats.framesRendered)
                   Time       : \(String(format: "%.2f", stats.elapsedSeconds)) s
                   Speed      : \(String(format: "%.1f", stats.averageFPS)) FPS (\(String(format: "%.2f", stats.msPerFrame)) ms/frame)
                   Size       : \(formatBytes(stats.outputBytes))
                   Output     : \(stats.outputPath)
                """)

            case "interpolate":
                guard let input = flags["in"], let out = flags["out"] else {
                    print("❌ Missing --in or --out")
                    return
                }
                let factor = Int(flags["factor"] ?? "2") ?? 2
                let slowmo = flags["slowmo"] == "true"
                if #available(macOS 15.4, *) {
                    print("🧠 Apple Hardware ML Optical-Flow Interpolation (\(factor)x, slowmo=\(slowmo)) -> \(out)...")
                    let stats = try await AppleNeuralVideoProcessor.interpolateFrameRate(inputPath: input, outputPath: out, multiplier: factor, slowMotion: slowmo)
                    print("✅ ML Frame Interpolation Complete: \(stats.framesRendered) frames @ \(String(format: "%.1f", stats.averageFPS)) FPS (\(String(format: "%.2f", stats.elapsedSeconds))s) -> \(out)")
                } else {
                    print("❌ Requires macOS 15.4+")
                }

            case "superres":
                guard let input = flags["in"], let out = flags["out"] else {
                    print("❌ Missing --in or --out")
                    return
                }
                let scale = Float(flags["scale"] ?? "2.0") ?? 2.0
                if #available(macOS 26.0, *) {
                    print("🧠 Apple Hardware ML Super-Resolution (\(scale)x) -> \(out)...")
                    let stats = try await AppleNeuralVideoProcessor.superResolve(inputPath: input, outputPath: out, scaleFactor: scale)
                    print("✅ ML Super-Resolution Complete: \(stats.framesRendered) frames @ \(String(format: "%.1f", stats.averageFPS)) FPS (\(String(format: "%.2f", stats.elapsedSeconds))s) -> \(out)")
                } else {
                    print("❌ Requires macOS 26.0+")
                }

            case "motionblur":
                guard let input = flags["in"], let out = flags["out"] else {
                    print("❌ Missing --in or --out")
                    return
                }
                let strength = Int(flags["strength"] ?? "55") ?? 55
                if #available(macOS 15.4, *) {
                    print("🎬 Apple Hardware Optical-Flow Cinema Motion Blur (strength=\(strength)) -> \(out)...")
                    let stats = try await AppleNeuralVideoProcessor.applyMotionBlur(inputPath: input, outputPath: out, strength: strength)
                    print("✅ ML Motion Blur Complete: \(stats.framesRendered) frames @ \(String(format: "%.1f", stats.averageFPS)) FPS (\(String(format: "%.2f", stats.elapsedSeconds))s) -> \(out)")
                } else {
                    print("❌ Requires macOS 15.4+")
                }

            case "denoise-ml":
                guard let input = flags["in"], let out = flags["out"] else {
                    print("❌ Missing --in or --out")
                    return
                }
                let strength = Float(flags["strength"] ?? "0.65") ?? 0.65
                if #available(macOS 26.0, *) {
                    print("🧹 Apple Hardware Multi-Frame Temporal ML Denoise (strength=\(strength)) -> \(out)...")
                    let stats = try await AppleNeuralVideoProcessor.denoiseTemporalML(inputPath: input, outputPath: out, strength: strength)
                    print("✅ ML Temporal Denoise Complete: \(stats.framesRendered) frames @ \(String(format: "%.1f", stats.averageFPS)) FPS (\(String(format: "%.2f", stats.elapsedSeconds))s) -> \(out)")
                } else {
                    print("❌ Requires macOS 26.0+")
                }

            case "automaster":
                guard let input = flags["in"], let out = flags["out"] else {
                    print("❌ Missing --in or --out")
                    return
                }
                let lut = flags["lut"] ?? "kodak2383"
                let dn = Float(flags["denoise"] ?? "0.50") ?? 0.50
                let (w, h) = parseRes(flags["res"]) ?? (3840, 2160)
                let t0 = CFAbsoluteTimeGetCurrent()
                print("🏆 [AutoMaster Studio Pipeline] Starting 2-Stage M4 Hardware Pipeline...")

                var stage1Input = input
                let tmpDenoised = NSTemporaryDirectory() + "sve_am_dn_\(UUID().uuidString).mp4"
                defer { try? FileManager.default.removeItem(atPath: tmpDenoised) }

                if dn > 0.01 {
                    if #available(macOS 26.0, *) {
                        print("   [1/2] Hardware Multi-Frame Temporal ML Denoise (VTTemporalNoiseFilter, strength=\(dn))...")
                        let s1 = try await AppleNeuralVideoProcessor.denoiseTemporalML(inputPath: input, outputPath: tmpDenoised, strength: dn)
                        print(String(format: "         -> %d frames @ %.1f FPS (%.2fs)", s1.framesRendered, s1.averageFPS, s1.elapsedSeconds))
                        stage1Input = tmpDenoised
                    }
                }

                print("   [2/2] MetalFX \(w)x\(h) Upscale + 3D LUT (\(lut)) + ACES Filmic + CAS Sharpen...")
                let metal = try MetalProcessor()
                try metal.loadLUT(presetOrPath: lut, intensity: 0.85)
                let vt = VideoToolboxEngine(metal: metal)
                var g = GradeConfig()
                g.sharpen = 0.40
                g.filmic = 0.25
                g.bloomIntensity = 0.15
                let s2 = try await vt.enhanceVideo(inputPath: stage1Input, outputPath: out, targetWidth: w, targetHeight: h, grade: g, codec: .hevc, bitrateMbps: 40.0)
                let total = CFAbsoluteTimeGetCurrent() - t0
                print(String(format: "🏆 AutoMaster Complete in %.2f s (%d frames @ %.1f FPS final stage, %@) -> %@",
                             total, s2.framesRendered, s2.averageFPS, formatBytes(s2.outputBytes), out))

            case "stream":
                let mode = SimMode(name: flags["mode"] ?? "nebula") ?? .nebula
                let port = UInt16(flags["port"] ?? "8787") ?? 8787
                let (w, h) = parseRes(flags["res"]) ?? (1280, 720)
                let fps = Int(flags["fps"] ?? "60") ?? 60
                let bitrate = Int(flags["bitrate"] ?? "8000") ?? 8000
                let dur = Double(flags["dur"] ?? "5") ?? 5.0

                let metal = try MetalProcessor()
                let streamer = LiveStreamEngine(metal: metal)
                try streamer.streamSimulation(
                    mode: mode, port: port,
                    width: w, height: h, fps: fps,
                    bitrateKbps: bitrate, durationSeconds: dur
                )

            case "bench":
                let dur = Double(flags["dur"] ?? "3") ?? 3.0
                HardwareProfile.detect().printReport()
                let metal = try MetalProcessor()
                if let lutSpec = flags["lut"] {
                    try metal.loadLUT(presetOrPath: lutSpec, intensity: Float(flags["lut-strength"] ?? "0.85") ?? 0.85)
                    print("🎞️  Loaded 3D LUT on M4 GPU (MTLTexture3D): \(lutSpec)")
                }
                let vt = VideoToolboxEngine(metal: metal)

                let tmp1080 = NSTemporaryDirectory() + "sve_bench_1080p.mp4"
                let tmp4k = NSTemporaryDirectory() + "sve_bench_4k.mp4"
                let tmpEnh = NSTemporaryDirectory() + "sve_bench_1080_to_4k.mp4"

                print("🔥 [1/3] 1080p60 Metal Sim + HEVC Hardware Encode (\(dur)s)...")
                let s1 = try vt.runSimulation(outputPath: tmp1080, width: 1920, height: 1080, fps: 60, durationSeconds: dur, mode: .nebula, codec: .hevc)
                print("   -> \(String(format: "%.1f", s1.averageFPS)) FPS | \(String(format: "%.2f", s1.msPerFrame)) ms/frame | \(String(format: "%.2f", s1.elapsedSeconds))s")

                print("🔥 [2/3] 4K60 (3840x2160) Metal Sim + HEVC Hardware Encode (\(dur)s)...")
                let s2 = try vt.runSimulation(outputPath: tmp4k, width: 3840, height: 2160, fps: 60, durationSeconds: dur, mode: .caustics, codec: .hevc, bitrateMbps: 45.0)
                print("   -> \(String(format: "%.1f", s2.averageFPS)) FPS | \(String(format: "%.2f", s2.msPerFrame)) ms/frame | \(String(format: "%.2f", s2.elapsedSeconds))s")

                print("🔥 [3/3] 1080p -> 4K GPU Upscale + Bloom + ACES + CAS Sharpen...")
                var g = GradeConfig()
                g.bloomIntensity = 0.35
                g.sharpen = 0.5
                g.filmic = 0.3
                let s3 = try await vt.enhanceVideo(inputPath: tmp1080, outputPath: tmpEnh, targetWidth: 3840, targetHeight: 2160, grade: g, codec: .hevc, bitrateMbps: 45.0)
                print("   -> \(String(format: "%.1f", s3.averageFPS)) FPS | \(String(format: "%.2f", s3.msPerFrame)) ms/frame | \(String(format: "%.2f", s3.elapsedSeconds))s")

                try? FileManager.default.removeItem(atPath: tmp1080)
                try? FileManager.default.removeItem(atPath: tmp4k)
                try? FileManager.default.removeItem(atPath: tmpEnh)
                print("🏆 Benchmark complete!")

            default:
                printUsage()
            }
        } catch {
            print("❌ Error: \(error.localizedDescription)")
            exit(1)
        }
    }
}
