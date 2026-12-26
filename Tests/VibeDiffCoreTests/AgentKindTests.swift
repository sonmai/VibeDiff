import Testing
@testable import VibeDiffCore

struct AgentKindTests {
    @Test func argumentsOfEachKind() {
        #expect(AgentKind.claude.arguments(for: .new) == [] && AgentKind.claude.arguments(for: .continueLast) == ["--continue"])
        #expect(AgentKind.codex.arguments(for: .new) == ["--no-daemon"])
        #expect(AgentKind.codex.arguments(for: .continueLast) == ["resume", "--last", "--no-daemon"])
    }
}
