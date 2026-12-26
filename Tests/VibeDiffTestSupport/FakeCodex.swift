import Foundation

/// A stand-in for Codex's terminal window.
public struct FakeCodex {
    public var opening: [TerminalSignal]
    /// Ends by itself after its opening, with this code.
    public var exitCode: Int32?

    /// Paste on, the project alone as the title, ready, then a named conversation.
    public static let usual: [TerminalSignal] = [.pasteOn, .title("shop"), .report(state: "idle"), .title("Fix the coupon | shop")]

    /// Asks whether to trust the folder; it has made no root report by then.
    public static let untrusted: [TerminalSignal] = [.pasteOn, .report(state: "blocked", kind: "permission", id: "startup/trust")]

    public init(opening: [TerminalSignal] = FakeCodex.usual, exitCode: Int32? = nil) {
        self.opening = opening
        self.exitCode = exitCode
    }

    public func install(in folder: URL) throws -> URL {
        try StandIn.install("codex", in: folder, opening: opening.map(\.bytes).joined(), exitCode: exitCode)
    }
}
