import Testing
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

    @Test func aSelectionReadsAsEachKindTakesIt() {
        func text(_ path: String, _ lines: ClosedRange<Int>, _ kind: AgentKind) -> String { ClaudeMention.selection(path: path, lines: lines, version: nil, text: "x", for: kind) }
        #expect(text("a.ts", 12...18, .claude) == "@a.ts#L12-18 " && text("a.ts", 12...12, .claude) == "@a.ts#L12 ")
        #expect(text("a.ts", 12...18, .codex) == "@a.ts (lines 12-18) " && text("my cart.ts", 12...12, .codex) == "@\"my cart.ts\" (line 12) ")
    }
}
