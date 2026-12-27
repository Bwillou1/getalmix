import Foundation

func printUsage() {
    TerminalUI.banner()
    print("""

      \(TerminalUI.bold(TerminalUI.cyan("APPLE INTELLIGENCE (DIRECT IN TERMINAL)")))
        \(TerminalUI.green("sve ask"))  "ta question..."              Talk directly to Apple Intelligence (local, free)
        \(TerminalUI.green("sve chat"))                               Interactive chat session with Apple Intelligence

      \(TerminalUI.bold(TerminalUI.cyan("CORE & HARDWARE")))
        \(TerminalUI.green("sve info"))                              Hardware, Metal, VideoToolbox ML & LLM profile
        \(TerminalUI.green("sve bench")) [--dur 3]                   Stress-test 1080p60, 4K60 & MetalFX 4K
        \(TerminalUI.green("sve neon-bench"))                        C++20 (-O3 -mcpu=apple-m4) ARM64 NEON + SPSC Ring Buffer
        \(TerminalUI.green("sve fast-nv12")) --in <a> --out <b>      Zero-Copy Bi-Planar NV12→NV12 Metal 3 (no BGRA!)

      \(TerminalUI.bold(TerminalUI.cyan("VIDEO STUDIO & GPU (100% NATIVE)")))
        \(TerminalUI.green("sve automaster")) --in <a> --out <b>       1-click: ML Denoise → MetalFX 4K + 3D LUT + ACES + CAS
        \(TerminalUI.green("sve shorts"))     --in <a> --out <b>       1-click Viral Reel: Denoise → 9:16 Vision → Subs → LUT → AI Meta
        \(TerminalUI.green("sve enhance"))    --in <a> --out <b>       MetalFX upscale, 3D LUT (.cube), bloom, ACES & CAS
        \(TerminalUI.green("sve turbo"))      --in <a> --out <b>       Parallel multi-engine GOP-chunk transcoder
        \(TerminalUI.green("sve sim"))        --mode <m> --out <b>     nebula | caustics | quantum | raymarch | cymatics
        \(TerminalUI.green("sve burn-subs"))  --in <a> --srt <s> --out <b>  GPU-animated CoreText pill subtitles on Metal 3

      \(TerminalUI.bold(TerminalUI.cyan("EDITING & AUDIO")))
        \(TerminalUI.green("sve cut"))              --in <a> --out <b> --start <s> --end <e>
        \(TerminalUI.green("sve autocut-silence"))  --in <a> --out <b> [--db -35] [--min-silence 0.45]
        \(TerminalUI.green("sve scenes"))           --in <a> [--threshold 0.20]
        \(TerminalUI.green("sve beats"))            --in <a> [--db -12.0]
        \(TerminalUI.green("sve master-audio"))     --in <a> --out <b.m4a>
        \(TerminalUI.green("sve assemble"))         --project <j.json> | --sim <m> --audio <a> --title <t> --out <b>

      \(TerminalUI.bold(TerminalUI.cyan("APPLE ML, AI & LLM (ON-DEVICE)")))
        \(TerminalUI.green("sve interpolate"))  --in <a> --out <b> [--factor 2] [--slowmo]
        \(TerminalUI.green("sve superres"))     --in <a> --out <b> [--scale 2]
        \(TerminalUI.green("sve motionblur"))   --in <a> --out <b> [--strength 55]
        \(TerminalUI.green("sve denoise-ml"))   --in <a> --out <b> [--strength 0.65]
        \(TerminalUI.green("sve smartcrop"))    --in <a> --out <b>     Vision Neural Engine 16:9 → 9:16
        \(TerminalUI.green("sve auto-grade"))   --in <a> [--out <b>]   AI Face/Quality/Exposure analysis (NEON+Vision) → auto LUT & grade
        \(TerminalUI.green("sve bg-remove"))    --in <a> --out <b> [--bg bokeh|green|black|nebula|raymarch]
        \(TerminalUI.green("sve highlights"))   --in <a> --out <dir> [--count 3] [--dur 15]
        \(TerminalUI.green("sve watch"))        --in <dir> --out <dir> [--preset automaster|shorts] [--lut tealorange]
        \(TerminalUI.green("sve captions"))     --in <a> --out <s.srt> [--locale fr-FR]
        \(TerminalUI.green("sve ai"))           --task <summary|chapters|meta|translate|edit> --in <f>
        \(TerminalUI.green("sve ai-auto"))      --in <a> --out <b> --prompt "..." [--yes]

      \(TerminalUI.bold(TerminalUI.cyan("CAPTURE, STREAM & FETCH")))
        \(TerminalUI.green("sve displays"))                          List ScreenCaptureKit displays & windows
        \(TerminalUI.green("sve capture"))   --out <b> [--dur 5] [--fps 60] [--enhance]
        \(TerminalUI.green("sve stream"))    --mode <m> [--port 8787] [--res 720p] [--fps 60]
        \(TerminalUI.green("sve fetch"))     --url <u> --out <b> [--workers 8] [--enhance-4k]
        \(TerminalUI.green("sve find-media")) [--query <q>] [--type video|photo|all] [--source spotlight|photos] [--year 2025]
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

            case "neon-bench":
                NV12ZeroCopyEngine.runLowLevelBenchmark()

            case "fast-nv12":
                guard let input = flags["in"], let out = flags["out"] else {
                    TerminalUI.err("Usage: sve fast-nv12 --in <in.mp4> --out <out.mp4> [--sharpen 0.55] [--contrast 1.08] [--sat 1.12]")
                    return
                }
                let engine = try NV12ZeroCopyEngine()
                TerminalUI.banner()
                TerminalUI.step(1, 1, "Zero-Copy Bi-Planar NV12 → Metal 3 → NV12 (zero BGRA conversion)...")
                let stats = try await engine.transcodeNV12(
                    inputPath: input, outputPath: out,
                    contrast: Float(flags["contrast"] ?? "1.08") ?? 1.08,
                    saturation: Float(flags["sat"] ?? "1.12") ?? 1.12,
                    sharpen: Float(flags["sharpen"] ?? "0.55") ?? 0.55,
                    exposure: Float(flags["exposure"] ?? "0.0") ?? 0.0
                )
                TerminalUI.ok(String(format: "Fast-NV12 Complete: %d frames @ %@ (%.2f ms/f, %.2fs, %@) → %@",
                                     stats.framesRendered,
                                     TerminalUI.green(String(format: "%.1f FPS", stats.averageFPS)),
                                     stats.msPerFrame, stats.elapsedSeconds, formatBytes(stats.outputBytes), out))

            case "ask":
                let q = CommandLine.arguments.dropFirst(2).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !q.isEmpty else {
                    TerminalUI.err("Usage: sve ask \"ta question ici\"")
                    return
                }
                let answer = try await AppleLLMEngine.askDirect(question: q)
                print("  \(TerminalUI.bold(TerminalUI.purple("ai ›"))) \(answer)")

            case "chat":
                try await AppleLLMEngine.runInteractiveChat()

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

            case "find-media":
                let query = flags["query"] ?? ""
                let type = flags["type"] ?? "video"
                let source = (flags["source"] ?? "spotlight").lowercased()
                let limit = Int(flags["limit"] ?? "10") ?? 10
                let year = flags["year"].flatMap(Int.init)
                TerminalUI.banner()
                if source == "photos" {
                    TerminalUI.step(1, 1, "Searching Apple Photos Library (type=\(type)\(year.map { ", year=\($0)" } ?? ""))...")
                    let res = MediaSearchEngine.searchPhotosLibrary(mediaType: type, year: year, limit: limit)
                    if res.items.isEmpty {
                        TerminalUI.warn(res.statusMessage)
                    } else {
                        for item in res.items {
                            TerminalUI.ok("[\(item.mediaType)] \(item.createdAt)  id=\(item.pathOrID)")
                        }
                    }
                } else {
                    TerminalUI.step(1, 1, "Searching Mac Spotlight for '\(query)' (type=\(type))...")
                    let items = MediaSearchEngine.searchLocalSpotlight(query: query, mediaType: type, limit: limit)
                    if items.isEmpty {
                        TerminalUI.warn("No matching media found for '\(query)'.")
                    } else {
                        for item in items {
                            TerminalUI.ok("[\(item.mediaType)] \(item.pathOrID)")
                        }
                    }
                }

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

            case "auto-grade":
                guard let input = flags["in"] else {
                    TerminalUI.err("Usage: sve auto-grade --in <in.mp4> [--out <graded.mp4>] [--samples 12] [--res 4k]")
                    return
                }
                let samples = Int(flags["samples"] ?? "12") ?? 12
                TerminalUI.banner()
                TerminalUI.step(1, flags["out"] != nil ? 2 : 1, "Analyzing frames with Vision Neural Engine + ARM64 NEON luma stats...")
                let report = try await AIVideoAnalyzer.analyze(inputPath: input, maxSamples: samples)
                AIVideoAnalyzer.printReport(report)

                if let out = flags["out"] {
                    TerminalUI.step(2, 2, "Applying AI-recommended grade + 3D LUT (\(report.recommendedLUT)) → \(out)...")
                    let res = parseRes(flags["res"])
                    let metal = try MetalProcessor()
                    try metal.loadLUT(presetOrPath: report.recommendedLUT, intensity: 0.85)
                    let vt = VideoToolboxEngine(metal: metal)
                    var g = GradeConfig()
                    g.exposure = report.recommendedExposure
                    g.contrast = report.recommendedContrast
                    g.saturation = report.recommendedSaturation
                    g.sharpen = report.recommendedSharpen
                    g.filmic = 0.20
                    let stats = try await vt.enhanceVideo(inputPath: input, outputPath: out, targetWidth: res?.0, targetHeight: res?.1, grade: g, codec: .hevc, bitrateMbps: 35.0)
                    TerminalUI.ok(String(format: "Auto-Grade complete: %d frames @ %@ (%.2fs, %@) → %@",
                                         stats.framesRendered, TerminalUI.green(String(format: "%.1f FPS", stats.averageFPS)),
                                         stats.elapsedSeconds, formatBytes(stats.outputBytes), out))
                }

            case "bg-remove":
                guard let input = flags["in"], let out = flags["out"] else {
                    TerminalUI.err("Usage: sve bg-remove --in <in.mp4> --out <out.mp4> [--bg bokeh|green|black|nebula|raymarch] [--blur 28]")
                    return
                }
                let bg = flags["bg"] ?? "bokeh"
                let blur = Float(flags["blur"] ?? "28") ?? 28.0
                TerminalUI.banner()
                TerminalUI.step(1, 1, "Vision Neural Engine Person Segmentation (background=\(bg))...")
                let stats = try await MagicFeaturesEngine.removeOrReplaceBackground(inputPath: input, outputPath: out, mode: bg, blurRadius: blur)
                TerminalUI.ok(String(format: "BG-Remove complete: %d frames @ %.1f FPS (%.2fs, %@) → %@",
                                     stats.framesRendered, stats.averageFPS, stats.elapsedSeconds, formatBytes(stats.outputBytes), out))

            case "highlights":
                guard let input = flags["in"], let outDir = flags["out"] else {
                    TerminalUI.err("Usage: sve highlights --in <long.mp4> --out <dir> [--count 3] [--dur 15]")
                    return
                }
                let count = Int(flags["count"] ?? "3") ?? 3
                let dur = Double(flags["dur"] ?? "15") ?? 15.0
                TerminalUI.banner()
                TerminalUI.step(1, 2, "Scoring audio energy with Accelerate vDSP (top \(count) clips × \(Int(dur))s)...")
                let clips = try await MagicFeaturesEngine.extractHighlights(inputPath: input, outputDir: outDir, clipCount: count, clipDuration: dur)
                TerminalUI.step(2, 2, "Exported \(clips.count) highlight clips → \(outDir)")
                for c in clips {
                    TerminalUI.ok(String(format: "Clip #%d: %.1fs → %.1fs  (score=%.4f)  %@", c.index, c.start, c.end, c.energyScore, c.outputPath))
                }

            case "watch":
                guard let inDir = flags["in"], let outDir = flags["out"] else {
                    TerminalUI.err("Usage: sve watch --in <drop_dir> --out <ready_dir> [--preset automaster|shorts] [--lut tealorange]")
                    return
                }
                let preset = flags["preset"] ?? "automaster"
                let lut = flags["lut"] ?? "tealorange"
                let maxSec = Double(flags["max-seconds"] ?? "0") ?? 0
                try await MagicFeaturesEngine.watchFolder(inputDir: inDir, outputDir: outDir, preset: preset, lut: lut, maxSeconds: maxSec)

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
                    TerminalUI.ok("Saved AI output → \(savePath)")
                }
                print(result)

            case "ai-auto":
                guard let input = flags["in"], let out = flags["out"], let promptText = flags["prompt"] else {
                    TerminalUI.err("Usage: sve ai-auto --in <in.mp4> --out <out.mp4> --prompt \"...\" [--yes]")
                    return
                }
                TerminalUI.banner()
                TerminalUI.step(1, 3, "Planning command with Apple FoundationModels on-device...")
                let plan = try await AppleLLMEngine.planEditCommand(request: promptText, inputPath: input, outputPath: out)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { $0.hasPrefix("sve ") || $0.hasPrefix(".build/release/sve ") }

                guard let firstCmd = plan.first else {
                    TerminalUI.err("Could not generate a valid sve command from prompt.")
                    return
                }
                TerminalUI.box(title: "AI EDIT PLAN", rows: [
                    ("Prompt", promptText),
                    ("Command", firstCmd)
                ])

                let autoYes = flags["yes"] == "true" || flags["y"] == "true"
                var proceed = autoYes
                if !autoYes {
                    print("  Execute this command? [y/N]: ", terminator: "")
                    fflush(stdout)
                    let ans = readLine()?.lowercased() ?? "n"
                    proceed = (ans == "y" || ans == "yes" || ans == "oui")
                }
                guard proceed else {
                    TerminalUI.warn("Cancelled by user.")
                    return
                }

                TerminalUI.step(2, 3, "Executing planned command...")
                let exePath = CommandLine.arguments[0]
                let stripped = firstCmd
                    .replacingOccurrences(of: ".build/release/sve ", with: "")
                    .replacingOccurrences(of: "sve ", with: "")
                let cmdArgs = stripped.split(separator: " ").map(String.init)
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: exePath)
                proc.arguments = cmdArgs
                try proc.run()
                proc.waitUntilExit()
                if proc.terminationStatus == 0 {
                    TerminalUI.step(3, 3, TerminalUI.green("AI-Auto pipeline completed!"))
                } else {
                    TerminalUI.err("Command exited with code \(proc.terminationStatus)")
                }

            case "autocut-silence":
                guard let input = flags["in"], let out = flags["out"] else {
                    TerminalUI.err("Usage: sve autocut-silence --in <in.mp4> --out <out.mp4> [--db -35] [--min-silence 0.45]")
                    return
                }
                let db = Float(flags["db"] ?? "-35.0") ?? -35.0
                let minSil = Double(flags["min-silence"] ?? "0.45") ?? 0.45
                TerminalUI.banner()
                TerminalUI.step(1, 2, "Scanning audio energy with Accelerate vDSP (threshold=\(db) dBFS, minSilence=\(minSil)s)...")
                let res = try await StudioWowEngine.autoCutSilence(inputPath: input, outputPath: out, thresholdDB: db, minSilenceSeconds: minSil)
                TerminalUI.step(2, 2, "Stitched active segments natively via AVMutableComposition")
                TerminalUI.box(title: "AUTOCUT-SILENCE RESULT", rows: [
                    ("Original", String(format: "%.2f s", res.originalDuration)),
                    ("Kept", String(format: "%.2f s (%d segments)", res.keptDuration, res.segmentsKept)),
                    ("Removed", TerminalUI.green(String(format: "%.2f s (%.0f%% tighter)", res.removedDuration, (res.removedDuration / max(res.originalDuration, 0.01)) * 100))),
                    ("Elapsed", String(format: "%.2f s", res.elapsedSeconds)),
                    ("Output", res.outputPath)
                ])

            case "burn-subs":
                guard let input = flags["in"], let srt = flags["srt"], let out = flags["out"] else {
                    TerminalUI.err("Usage: sve burn-subs --in <in.mp4> --srt <subs.srt> --out <out.mp4> [--lut tealorange]")
                    return
                }
                TerminalUI.banner()
                TerminalUI.step(1, 1, "Burning animated CoreText pill subtitles on Metal 3 GPU...")
                let stats = try await StudioWowEngine.burnSubtitles(
                    inputPath: input, srtPath: srt, outputPath: out,
                    lutPresetOrPath: flags["lut"],
                    sharpen: Float(flags["sharpen"] ?? "0.25") ?? 0.25
                )
                TerminalUI.ok(String(format: "Burn-Subs complete: %d frames @ %.1f FPS (%.2fs, %@) → %@",
                                     stats.framesRendered, stats.averageFPS, stats.elapsedSeconds, formatBytes(stats.outputBytes), out))

            case "shorts":
                guard let input = flags["in"], let out = flags["out"] else {
                    TerminalUI.err("Usage: sve shorts --in <landscape.mp4> --out <reel_9_16.mp4> [--srt subs.srt] [--lut tealorange] [--denoise 0.4] [--locale fr-FR] [--meta]")
                    return
                }
                let lut = flags["lut"] ?? "tealorange"
                let dn = Float(flags["denoise"] ?? "0.0") ?? 0.0
                let loc = flags["locale"] ?? "fr-FR"
                let t0 = CFAbsoluteTimeGetCurrent()
                TerminalUI.banner()
                print("  \(TerminalUI.bold(TerminalUI.pink("VIRAL REEL GENERATOR — 1-CLICK 9:16 STUDIO PIPELINE")))\n")

                var currentVideo = input
                let tmpDN = NSTemporaryDirectory() + "sve_sh_dn_\(UUID().uuidString).mp4"
                let tmpCrop = NSTemporaryDirectory() + "sve_sh_crop_\(UUID().uuidString).mp4"
                let tmpSRT = NSTemporaryDirectory() + "sve_sh_\(UUID().uuidString).srt"
                defer {
                    try? FileManager.default.removeItem(atPath: tmpDN)
                    try? FileManager.default.removeItem(atPath: tmpCrop)
                    try? FileManager.default.removeItem(atPath: tmpSRT)
                }

                // 1) Optional ML Temporal Denoise
                if dn > 0.01 {
                    if #available(macOS 26.0, *) {
                        TerminalUI.step(1, 4, "Hardware ML Temporal Denoise (strength=\(dn))...")
                        let s1 = try await AppleNeuralVideoProcessor.denoiseTemporalML(inputPath: currentVideo, outputPath: tmpDN, strength: dn)
                        TerminalUI.ok(String(format: "%d frames @ %.1f FPS", s1.framesRendered, s1.averageFPS))
                        currentVideo = tmpDN
                    }
                } else {
                    TerminalUI.step(1, 4, "ML Denoise skipped (pass --denoise 0.4 to enable)")
                }

                // 2) Vision Neural Engine SmartCrop 16:9 -> 9:16
                TerminalUI.step(2, 4, "Vision Neural Engine SmartCrop 16:9 → 9:16 (1080×1920)...")
                let croppedFrames = try await SmartCropAndSpeech.smartCropVertical(inputPath: currentVideo, outputPath: tmpCrop)
                TerminalUI.ok("Tracked & cropped \(croppedFrames) frames")

                // 3) Transcribe or load SRT subtitles
                var srtToBurn: String? = flags["srt"]
                if srtToBurn == nil {
                    TerminalUI.step(3, 4, "Transcribing speech on-device (\(loc))...")
                    if let count = try? await SmartCropAndSpeech.generateCaptionsSRT(inputPath: input, outputSRTPath: tmpSRT, localeID: loc), count > 0 {
                        srtToBurn = tmpSRT
                        TerminalUI.ok("Generated \(count) subtitle cues")
                    } else {
                        TerminalUI.warn("No speech detected or permission unavailable — continuing without captions")
                    }
                } else {
                    TerminalUI.step(3, 4, "Using provided subtitles: \(srtToBurn!)")
                }

                // 4) Final GPU pass: 3D LUT + Animated Pill Subtitles (or LUT enhance)
                TerminalUI.step(4, 4, "Applying 3D LUT (\(lut)) + GPU Burn-Subs → \(out)...")
                if let srtFile = srtToBurn {
                    let s4 = try await StudioWowEngine.burnSubtitles(inputPath: tmpCrop, srtPath: srtFile, outputPath: out, lutPresetOrPath: lut, sharpen: 0.35)
                    TerminalUI.ok(String(format: "Final reel rendered: %d frames @ %.1f FPS", s4.framesRendered, s4.averageFPS))
                } else {
                    let metal = try MetalProcessor()
                    try metal.loadLUT(presetOrPath: lut, intensity: 0.85)
                    let vt = VideoToolboxEngine(metal: metal)
                    var g = GradeConfig()
                    g.sharpen = 0.35
                    g.filmic = 0.2
                    let s4 = try await vt.enhanceVideo(inputPath: tmpCrop, outputPath: out, grade: g, codec: .hevc)
                    TerminalUI.ok(String(format: "Final reel rendered: %d frames @ %.1f FPS", s4.framesRendered, s4.averageFPS))
                }

                let total = CFAbsoluteTimeGetCurrent() - t0
                TerminalUI.box(title: "SHORTS COMPLETE", rows: [
                    ("Total Time", TerminalUI.green(String(format: "%.2f s", total))),
                    ("Resolution", "1080×1920 (9:16 Vertical)"),
                    ("LUT Look", lut),
                    ("Output", out)
                ])

                if flags["meta"] == "true", let srtFile = srtToBurn,
                   let srtText = try? String(contentsOfFile: srtFile, encoding: .utf8),
                   let meta = try? await AppleLLMEngine.generateMetadata(transcript: srtText, language: "French") {
                    print("\n  \(TerminalUI.bold(TerminalUI.purple("🤖 AI METADATA (Apple FoundationModels)")))\n\(meta)\n")
                }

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
