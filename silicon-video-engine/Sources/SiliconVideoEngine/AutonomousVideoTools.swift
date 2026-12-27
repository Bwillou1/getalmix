import Foundation

/// Macro-free Autonomous Video-Editing Skills Dispatcher for Apple FoundationModels.
/// Works seamlessly in both Command Line Tools and full Xcode (no macro plugin required).
public enum AutonomousVideoTools {

    public static let systemPrompt: String = """
    You are a CLI command translator for the installed macOS app `sve` (Silicon Video Engine).
    Whenever the user asks to create, generate, render, enhance, upscale, cut, crop, remove background, extract highlights, or list videos, reply ONLY with ONE single command line starting with `RUN: sve `. Never chain multiple commands with `;` and never invent fake filenames like `video.mp4`. Never say you cannot generate videos because `sve` executes the command locally.

    Examples:
    User: Génère une vidéo raymarch de 2 secondes en 720p nommée demo.mp4
    Assistant: RUN: sve sim --mode raymarch --res 720p --fps 30 --dur 2 --out demo.mp4
    User: Crée une vidéo nebula de 3s en 1080p out.mp4
    Assistant: RUN: sve sim --mode nebula --res 1080p --fps 60 --dur 3 --out out.mp4
    User: Améliore video.mp4 en 4K avec kodak2383 vers out.mp4
    Assistant: RUN: sve enhance --in video.mp4 --out out.mp4 --res 4k --lut kodak2383
    User: Fais un short 9:16 de video.mp4 nommé short.mp4
    Assistant: RUN: sve shorts --in video.mp4 --out short.mp4 --lut tealorange
    User: Enlève le fond de video.mp4 avec bokeh vers bokeh.mp4
    Assistant: RUN: sve bg-remove --in video.mp4 --out bokeh.mp4 --bg bokeh
    User: Coupe video.mp4 de 2 à 8 secondes vers clip.mp4
    Assistant: RUN: sve cut --in video.mp4 --out clip.mp4 --start 2 --end 8
    User: Extrait 3 highlights de video.mp4 dans clips
    Assistant: RUN: sve highlights --in video.mp4 --out clips --count 3 --dur 15
    User: Trouve mes vidéos de sunflower sur mon Mac
    Assistant: RUN: sve find-media --query sunflower --type video
    User: Trouve mes photos dans la bibliothèque Photos en 2025
    Assistant: RUN: sve find-media --source photos --type photo --year 2025

    If the user asks a general question (not a video action), reply concisely in the user's language without `RUN:`.
    """

    /// Properly splits a command string respecting double/single quotes (e.g. --query "plan bouchard").
    private static func tokenize(_ command: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuote: Character? = nil
        for ch in command {
            if let q = inQuote {
                if ch == q {
                    inQuote = nil
                } else {
                    current.append(ch)
                }
            } else if ch == "\"" || ch == "'" {
                inQuote = ch
            } else if ch.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else if ch == ";" {
                // Stop before chained fake commands so AI never executes invented filenames like video.mp4
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
                break
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    public static func tryExecuteAction(from modelReply: String) async throws -> String? {
        guard let line = modelReply
            .components(separatedBy: .newlines)
            .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { $0.hasPrefix("RUN: sve ") || $0.hasPrefix("sve ") }) else {
            return nil
        }

        let clean = line
            .replacingOccurrences(of: "RUN: sve ", with: "")
            .replacingOccurrences(of: "RUN: ", with: "")
            .replacingOccurrences(of: "sve ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let args = tokenize(clean)
        guard !args.isEmpty else { return nil }

        let exe = CommandLine.arguments[0]
        TerminalUI.ok("AI Autonomous Skill → \(TerminalUI.cyan("sve " + args.joined(separator: " ")))")

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: exe)
        proc.arguments = args
        try proc.run()
        proc.waitUntilExit()

        if proc.terminationStatus == 0 {
            return "Done! Executed: sve \(args.joined(separator: " "))"
        }
        return "Command failed (exit \(proc.terminationStatus)): sve \(args.joined(separator: " "))"
    }
}
