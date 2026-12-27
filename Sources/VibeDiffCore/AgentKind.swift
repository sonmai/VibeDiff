import Foundation
import RegexBuilder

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

    public var newChatTitle: String {
        switch self {
        case .claude: "New Claude Chat"
        case .codex: "New Codex Chat"
        }
    }

    /// What a start waits for before it is first checked for being ready.
    public enum ReadySign: Sendable { case firstOutput, rootReport }

    public var readySign: ReadySign {
        switch self {
        case .claude: .firstOutput
        case .codex: .rootReport
        }
    }

    /// What Claude Code titles the terminal before the conversation has a name.
    public func isStartupPlaceholder(_ name: String) -> Bool { self == .claude && name == "Claude Code" }

    private static var actionRequiredMark: Regex<Substring> { /\[ [!.] \] Action Required/ }

    /// Codex reports a question only in its title.
    public func asksQuestion(inTitle title: String) -> Bool {
        self == .codex && title.prefixMatch(of: Self.actionRequiredMark) != nil
    }

    /// nil when the title names no conversation; the tab then keeps the name it shows.
    public func conversationName(inTitle title: String) -> String? {
        let name: String
        switch self {
        case .claude:
            // Claude Code puts a mark before the name of the conversation.
            name = String(title.drop { !$0.isLetter && !$0.isNumber }).trimmingCharacters(in: .whitespaces)
        case .codex:
            // `<spinner or Action Required> <conversation> | <project>`; the project alone before there is a name.
            let mark = Regex {
                Anchor.startOfSubject
                ChoiceOf {
                    Regex { /[\u{2800}-\u{28FF}]/; " " }
                    Regex { Self.actionRequiredMark; " | " }
                }
            }
            let rest = title.replacing(mark, with: "")
            guard let end = rest.range(of: " | ", options: .backwards) else { return nil }
            name = String(rest[..<end.lowerBound])
        }
        return name.isEmpty ? nil : name
    }

    /// `/linear-task` or `$linear-task` when this kind knows a skill of that name.
    public func issueCommand(home: String, root: String?, configFolder: String?) -> String? {
        let name = "linear-task"
        switch self {
        case .claude:
            let folders = [configFolder ?? home + "/.claude", root.map { $0 + "/.claude" }].compactMap(\.self)
            return folders.contains { ClaudeAccount.skills(in: $0).contains(name) } ? "/" + name : nil
        case .codex:
            // Not `ClaudeAccount.skills(in:)`: it also counts commands, which Codex does not read.
            let folders = [home, root].compactMap(\.self)
            return folders.contains { FileManager.default.fileExists(atPath: "\($0)/.agents/skills/\(name)/SKILL.md") } ? "$" + name : nil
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
