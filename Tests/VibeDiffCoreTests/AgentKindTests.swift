import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

struct AgentKindTests {
    @Test func argumentsOfEachKind() {
        #expect(AgentKind.claude.arguments(for: .new) == [] && AgentKind.claude.arguments(for: .continueLast) == ["--continue"])
        #expect(AgentKind.codex.arguments(for: .new) == ["--no-daemon"])
        #expect(AgentKind.codex.arguments(for: .continueLast) == ["resume", "--last", "--no-daemon"])
    }

    @Test(arguments: [("shop", nil), ("\u{280B} shop", nil), ("", nil), ("\u{280B} Fix the coupon | shop", "Fix the coupon"),
                      ("Fix the coupon | shop", "Fix the coupon"), ("[ ! ] Action Required | Fix the coupon | shop", "Fix the coupon"),
                      ("[ . ] Action Required | Fix the coupon | shop", "Fix the coupon"), ("[ ! ] Action Required | shop", nil),
                      ("Cups | mugs | shop", "Cups | mugs"), ("[WIP] 12 cups | shop", "[WIP] 12 cups"), ("12 cups | shop", "12 cups"),
                      ("Codex | shop", "Codex")] as [(String, String?)])
    func whatCodexCallsTheConversation(title: String, name: String?) { #expect(AgentKind.codex.conversationName(inTitle: title) == name) }

    @Test(arguments: [("\u{2733} Fix the coupon", "Fix the coupon"), ("Claude Code", "Claude Code"), ("", nil)] as [(String, String?)])
    func whatClaudeCodeCallsTheConversation(title: String, name: String?) { #expect(AgentKind.claude.conversationName(inTitle: title) == name) }

    @Test func issueCommandWhereTheSkillIs() throws {
        func commands(with file: String?, under: String = "home", configFolder: String? = nil) throws -> [String?] {
            let home = try TemporaryFolder(), root = try TemporaryFolder()
            if let file { try (under == "home" ? home : root).executable(file) }
            return AgentKind.allCases.map { $0.issueCommand(home: home.url.path, root: root.url.path, configFolder: configFolder.map { home.url.path + "/" + $0 }) }
        }
        #expect(try commands(with: nil) == [nil, nil])
        #expect(try commands(with: ".agents/skills/linear-task/SKILL.md") == [nil, "$linear-task"])
        #expect(try commands(with: ".agents/skills/linear-task/SKILL.md", under: "root") == [nil, "$linear-task"])
        #expect(try commands(with: "work/skills/linear-task/SKILL.md", configFolder: "work") == ["/linear-task", nil])
        #expect(try commands(with: ".claude/skills/linear-task/SKILL.md") == ["/linear-task", nil])
        #expect(try commands(with: ".claude/commands/linear-task.md", under: "root") == ["/linear-task", nil])
        #expect(try commands(with: ".agents/commands/linear-task.md") == [nil, nil])
    }

    @Test func aSelectionReadsAsEachKindTakesIt() {
        func text(_ path: String, _ lines: ClosedRange<Int>, _ kind: AgentKind) -> String { ClaudeMention.selection(path: path, lines: lines, version: nil, text: "x", for: kind) }
        #expect(text("a.ts", 12...18, .claude) == "@a.ts#L12-18 " && text("a.ts", 12...12, .claude) == "@a.ts#L12 ")
        #expect(text("a.ts", 12...18, .codex) == "@a.ts (lines 12-18) " && text("my cart.ts", 12...12, .codex) == "@\"my cart.ts\" (line 12) ")
    }
}
