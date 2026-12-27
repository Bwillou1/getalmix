import Foundation

/// Sleek ANSI True-Color / 256-Color Terminal UI helpers for Silicon Video Engine (SVE).
public enum TerminalUI {
    public static let isColorEnabled: Bool = {
        if ProcessInfo.processInfo.environment["NO_COLOR"] != nil { return false }
        return isatty(STDOUT_FILENO) != 0
    }()

    private static func wrap(_ code: String, _ text: String) -> String {
        guard isColorEnabled else { return text }
        return "\u{001B}[\(code)m\(text)\u{001B}[0m"
    }

    public static func bold(_ s: String) -> String { wrap("1", s) }
    public static func dim(_ s: String) -> String { wrap("2", s) }
    public static func cyan(_ s: String) -> String { wrap("38;5;51", s) }
    public static func blue(_ s: String) -> String { wrap("38;5;75", s) }
    public static func purple(_ s: String) -> String { wrap("38;5;141", s) }
    public static func pink(_ s: String) -> String { wrap("38;5;212", s) }
    public static func green(_ s: String) -> String { wrap("38;5;84", s) }
    public static func yellow(_ s: String) -> String { wrap("38;5;221", s) }
    public static func red(_ s: String) -> String { wrap("38;5;203", s) }

    public static func banner() {
        let lines = [
            "  ╔══════════════════════════════════════════════════════════════════╗",
            "  ║  ⚡ SILICON VIDEO ENGINE (SVE)   •   Apple Silicon M1–M4 Native  ║",
            "  ║     Metal 3  •  MetalFX  •  VideoToolbox ML  •  FoundationModels ║",
            "  ╚══════════════════════════════════════════════════════════════════╝"
        ]
        if !isColorEnabled {
            lines.forEach { print($0) }
            return
        }
        let palette = ["38;5;51", "38;5;75", "38;5;141", "38;5;212"]
        for (i, line) in lines.enumerated() {
            print("\u{001B}[1;\(palette[i % palette.count])m\(line)\u{001B}[0m")
        }
    }

    public static func step(_ index: Int, _ total: Int, _ message: String) {
        let tag = bold(cyan("[\(index)/\(total)]"))
        print("  \(tag) \(message)")
    }

    public static func ok(_ message: String) {
        print("  \(bold(green("✓"))) \(message)")
    }

    public static func warn(_ message: String) {
        print("  \(bold(yellow("!"))) \(yellow(message))")
    }

    public static func err(_ message: String) {
        print("  \(bold(red("✗"))) \(red(message))")
    }

    public static func box(title: String, rows: [(String, String)]) {
        let width = 66
        let top = "  ╭─ \(bold(cyan(title))) " + String(repeating: "─", count: max(2, width - title.count - 4)) + "╮"
        print(top)
        for (k, v) in rows {
            let keyPad = k.padding(toLength: 16, withPad: " ", startingAt: 0)
            print("  │  \(dim(keyPad)) : \(bold(v))")
        }
        print("  ╰" + String(repeating: "─", count: width) + "╯")
    }

    public static func progressBar(current: Int, total: Int, fps: Double = 0, label: String = "") {
        guard total > 0 else { return }
        let ratio = min(1.0, max(0.0, Double(current) / Double(total)))
        let pct = Int(ratio * 100.0)
        let barLen = 28
        let filled = Int(ratio * Double(barLen))
        let bar = String(repeating: "█", count: filled) + String(repeating: "░", count: barLen - filled)

        if isColorEnabled {
            let coloredBar = current >= total ? green(bar) : cyan(bar)
            let fpsStr = fps > 0 ? " \(purple(String(format: "%5.1f FPS", fps)))" : ""
            let lbl = label.isEmpty ? "" : " \(dim(label))"
            let line = "\r  [\(coloredBar)] \(bold(String(format: "%3d%%", pct))) (\(current)/\(total))\(fpsStr)\(lbl)"
            FileHandle.standardOutput.write(Data(line.utf8))
            if current >= total { print("") }
        } else if current == total || current % max(1, total / 4) == 0 {
            print("  [\(bar)] \(pct)% (\(current)/\(total)) \(label)")
        }
    }
}
