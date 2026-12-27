import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// 100% On-Device Apple FoundationModels LLM Engine for Silicon Video Engine (macOS 26+).
/// Zero API keys, zero cloud servers, zero external Python/Ollama dependencies.
public enum AppleLLMEngine {

    public static func availabilityStatus() -> (available: Bool, message: String) {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return (true, "YES (Apple FoundationModels On-Device)")
            case .unavailable(let reason):
                return (false, "UNAVAILABLE (\(reason))")
            @unknown default:
                return (false, "UNKNOWN")
            }
        }
        #endif
        return (false, "Requires macOS 26.0+ with Apple Intelligence")
    }

    private static func askLocalModel(instructions: String, prompt: String) async throws -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let model = SystemLanguageModel.default
            guard case .available = model.availability else {
                throw NSError(
                    domain: "AppleLLMEngine",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Apple FoundationModels is unavailable: \(model.availability). Enable Apple Intelligence in System Settings."]
                )
            }
            let session = LanguageModelSession(instructions: instructions)
            let response = try await session.respond(to: prompt)
            return response.content
        }
        #endif
        throw NSError(
            domain: "AppleLLMEngine",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "Apple FoundationModels requires macOS 26.0+ on Apple Silicon."]
        )
    }

    /// Reads either an `.srt` / `.txt` file directly or transcribes a video first via Apple Speech (`sve captions`).
    public static func loadOrTranscribeText(inputPath: String, localeID: String = "fr-FR") async throws -> String {
        let lower = inputPath.lowercased()
        if lower.hasSuffix(".srt") || lower.hasSuffix(".txt") || lower.hasSuffix(".vtt") {
            return try String(contentsOfFile: inputPath, encoding: .utf8)
        }
        let tmpSRT = NSTemporaryDirectory() + "sve_ai_\(UUID().uuidString).srt"
        defer { try? FileManager.default.removeItem(atPath: tmpSRT) }
        _ = try await SmartCropAndSpeech.generateCaptionsSRT(inputPath: inputPath, outputSRTPath: tmpSRT, localeID: localeID)
        return try String(contentsOfFile: tmpSRT, encoding: .utf8)
    }

    /// Chunk long transcripts cleanly so we never exceed on-device context window limits.
    private static func chunkText(_ text: String, maxChars: Int = 6000) -> [String] {
        guard text.count > maxChars else { return [text] }
        var chunks: [String] = []
        var current = ""
        for line in text.components(separatedBy: .newlines) {
            if current.count + line.count + 1 > maxChars && !current.isEmpty {
                chunks.append(current)
                current = ""
            }
            current += line + "\n"
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    public static func summarize(transcript: String, language: String = "French") async throws -> String {
        let chunks = chunkText(transcript)
        let instructions = "You are a concise video editor assistant. Reply in \(language). Be accurate and only summarize what is explicitly in the transcript."
        if chunks.count == 1 {
            return try await askLocalModel(
                instructions: instructions,
                prompt: "Summarize this video transcript with a short overview and 3-5 key bullet points:\n\n\(chunks[0])"
            )
        }
        var partials: [String] = []
        for (idx, ch) in chunks.enumerated() {
            let p = try await askLocalModel(
                instructions: instructions,
                prompt: "Summarize part \(idx + 1)/\(chunks.count) in 2-3 bullet points:\n\n\(ch)"
            )
            partials.append(p)
        }
        return try await askLocalModel(
            instructions: instructions,
            prompt: "Combine these partial summaries into one clean overview and 5 key bullet points:\n\n\(partials.joined(separator: "\n\n"))"
        )
    }

    public static func generateChapters(srtText: String, language: String = "French") async throws -> String {
        let trimmed = chunkText(srtText, maxChars: 7000).first ?? srtText
        let instructions = "You create YouTube chapter timestamps strictly from the provided SRT timestamps. Output one chapter per line in the format 'MM:SS Title'. Reply in \(language)."
        return try await askLocalModel(
            instructions: instructions,
            prompt: "Create 4 to 8 chapters from this SRT transcript:\n\n\(trimmed)"
        )
    }

    public static func generateMetadata(transcript: String, language: String = "French") async throws -> String {
        let trimmed = chunkText(transcript, maxChars: 7000).first ?? transcript
        let instructions = "You are a YouTube & Shorts producer. Reply in \(language). Output exactly: Title, Description (2 sentences), and 5 relevant hashtags."
        return try await askLocalModel(
            instructions: instructions,
            prompt: "Generate publishing metadata for this video transcript:\n\n\(trimmed)"
        )
    }

    public static func translateSRT(srtText: String, targetLanguage: String) async throws -> String {
        let chunks = chunkText(srtText, maxChars: 4000)
        var outParts: [String] = []
        let instructions = "You translate SRT subtitle files into \(targetLanguage). Preserve all subtitle numbers and exact timestamps (00:00:00,000 --> 00:00:00,000) verbatim. Only translate the spoken text."
        for ch in chunks {
            let translated = try await askLocalModel(
                instructions: instructions,
                prompt: "Translate this SRT block into \(targetLanguage):\n\n\(ch)"
            )
            outParts.append(translated)
        }
        return outParts.joined(separator: "\n\n")
    }

    public static func askDirect(question: String, systemPrompt: String = AutonomousVideoTools.systemPrompt) async throws -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let model = SystemLanguageModel.default
            guard case .available = model.availability else {
                throw NSError(
                    domain: "AppleLLMEngine",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Apple FoundationModels is unavailable: \(model.availability). Enable Apple Intelligence in System Settings."]
                )
            }
            let session = LanguageModelSession(instructions: systemPrompt)
            let response = try await session.respond(to: question)
            if let toolResult = try await AutonomousVideoTools.tryExecuteAction(from: response.content) {
                return toolResult
            }
            return response.content
        }
        #endif
        return try await askLocalModel(instructions: systemPrompt, prompt: question)
    }

    public static func runInteractiveChat() async throws {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let model = SystemLanguageModel.default
            guard case .available = model.availability else {
                TerminalUI.err("Apple Intelligence unavailable: \(model.availability). Enable it in System Settings.")
                return
            }
            TerminalUI.banner()
            print("  \(TerminalUI.bold(TerminalUI.cyan("Apple Intelligence Autonomous Video Chat"))) \(TerminalUI.dim("(7 live skills active • type 'exit' to quit)"))\n")
            let session = LanguageModelSession(instructions: AutonomousVideoTools.systemPrompt)
            while true {
                print("  \(TerminalUI.bold(TerminalUI.green("you ›"))) ", terminator: "")
                fflush(stdout)
                guard let line = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines) else { break }
                if line.isEmpty { continue }
                if line.lowercased() == "exit" || line.lowercased() == "quit" || line.lowercased() == "q" {
                    TerminalUI.ok("Bye!")
                    break
                }
                do {
                    let resp = try await session.respond(to: line)
                    if let toolResult = try await AutonomousVideoTools.tryExecuteAction(from: resp.content) {
                        print("  \(TerminalUI.bold(TerminalUI.purple("ai  ›"))) \(toolResult)\n")
                    } else {
                        print("  \(TerminalUI.bold(TerminalUI.purple("ai  ›"))) \(resp.content)\n")
                    }
                } catch {
                    TerminalUI.err("Error: \(error.localizedDescription)")
                }
            }
            return
        }
        #endif
        TerminalUI.err("Apple FoundationModels requires macOS 26.0+ on Apple Silicon.")
    }

    public static func planEditCommand(request: String, inputPath: String, outputPath: String) async throws -> String {
        let instructions = """
        You convert natural-language video editing requests into exact CLI commands for `sve` (Silicon Video Engine).
        Available commands:
        - sve automaster --in <in> --out <out> [--lut kodak2383|tealorange|cyberneon|noir] [--denoise 0.5] [--res 4k|1080p]
        - sve enhance --in <in> --out <out> [--res 4k|1080p] [--lut kodak2383|tealorange|cyberneon|noir] [--sharpen 0.45] [--bloom 0.2] [--filmic 0.3]
        - sve turbo --in <in> --out <out> --workers 4 [--res 4k|1080p] [--lut kodak2383|tealorange|cyberneon|noir]
        - sve cut --in <in> --out <out> --start <seconds> --end <seconds>
        - sve interpolate --in <in> --out <out> --factor 2 [--slowmo]
        - sve superres --in <in> --out <out> --scale 2
        - sve motionblur --in <in> --out <out> --strength 55
        - sve denoise-ml --in <in> --out <out> --strength 0.65
        - sve smartcrop --in <in> --out <out>
        - sve captions --in <in> --out <out.srt> --locale fr-FR
        - sve master-audio --in <in> --out <out.m4a> --bass 3.5 --presence 2.5 --air 2.0
        Output ONLY the exact command(s), one per line, with no extra explanation.
        """
        return try await askLocalModel(
            instructions: instructions,
            prompt: "Input file: \(inputPath)\nOutput file: \(outputPath)\nUser request: \(request)"
        )
    }
}
