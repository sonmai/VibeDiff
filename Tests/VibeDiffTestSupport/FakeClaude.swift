import Foundation

/// A stand-in for Claude Code's terminal window: it names the conversation in the terminal's title, turns on bracketed
/// paste as Claude Code does, and keeps its arguments, its config folder and what it was given in its folder.
public struct FakeClaude {
    public var title: String
    public var greeting: String
    /// Ends by itself after its greeting, with this code.
    public var exitCode: Int32?
    public var child: StandIn.Child?
    /// Printed before its greeting.
    public var reports: [TerminalSignal]
    public var turnsOnPaste: Bool

    public init(title: String = "\u{2733} Fix the coupon", greeting: String = "Claude Code (stand-in)", exitCode: Int32? = nil,
                child: StandIn.Child? = nil, reports: [TerminalSignal] = [], turnsOnPaste: Bool = true) {
        self.title = title
        self.greeting = greeting
        self.exitCode = exitCode
        self.child = child
        self.reports = reports
        self.turnsOnPaste = turnsOnPaste
    }

    public func install(in folder: URL) throws -> URL {
        let signals = [.title(title)] + (turnsOnPaste ? [.pasteOn] : []) + reports
        return try StandIn.install("claude", in: folder, opening: signals.map(\.bytes).joined() + greeting + "\r\n",
                            exitCode: exitCode, atStart: #"printf '%s\n' "$CLAUDE_CONFIG_DIR" > "$here/config""#, child: child)
    }

    /// `CLAUDE_CONFIG_DIR` as it started; empty when it was not set.
    public static func configFolder(in folder: URL) -> String? {
        (try? String(contentsOf: folder.appendingPathComponent("config"), encoding: .utf8))?.trimmingCharacters(in: .newlines)
    }
}
