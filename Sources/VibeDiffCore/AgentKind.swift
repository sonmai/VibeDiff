/// The command line program that a chat runs.
public enum AgentKind: String, CaseIterable, Sendable {
    case claude, codex

    public var other: AgentKind { self == .claude ? .codex : .claude }

    public var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        }
    }

    public var executableName: String { rawValue }

    /// The user default that names the program to run instead of the one on the PATH.
    public var pathOverrideKey: String {
        switch self {
        case .claude: "ClaudePath"
        case .codex: "CodexPath"
        }
    }

    public func arguments(for session: ClaudeLaunch.Session) -> [String] {
        switch (self, session) {
        case (.claude, .new): []
        case (.claude, .continueLast): ["--continue"]
        case (.codex, .new): ["--no-daemon"]
        case (.codex, .continueLast): ["resume", "--last", "--no-daemon"]
        }
    }
}
