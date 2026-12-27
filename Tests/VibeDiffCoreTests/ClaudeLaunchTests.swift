import Foundation
import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

struct ClaudeLaunchTests {
    private func launch(_ session: ClaudeLaunch.Session = .new, environment: [String: String] = [:]) throws -> ClaudeLaunch {
        try ClaudeLaunch.prepare(.claude, folder: URL(fileURLWithPath: "/tmp"), session: session, environment: environment, executablePath: "/bin/sh").get()
    }

    // The login environment has no nesting variables; the user's own CLAUDE_CODE_* settings must arrive.
    @Test func passesTheEnvironmentUnchanged() throws {
        let given = ["CLAUDE_CODE_USE_BEDROCK": "1", "ANTHROPIC_BASE_URL": "http://localhost:1", "CLAUDE_CONFIG_DIR": "/c", "PATH": "/usr/bin"]
        #expect(try launch(environment: given).environment == given)
    }

    @Test func notFoundWithoutClaude() throws {
        let folder = try TemporaryFolder()
        let result = ClaudeLaunch.prepare(.claude, folder: folder.url, session: .continueLast, environment: ["PATH": folder.url.path])
        #expect(result == .failure(.notFound))
    }

    @Test func findsEachProgramOnThePath() throws {
        let folder = try TemporaryFolder()
        let claude = try folder.executable("claude")
        let codex = try folder.executable("codex")
        for (kind, program) in [(AgentKind.claude, claude), (.codex, codex)] {
            let launch = try ClaudeLaunch.prepare(kind, folder: folder.url, session: .continueLast, environment: ["PATH": folder.url.path]).get()
            #expect(launch.executable.path == program.path)
            #expect(launch.kind == kind && launch.folder == folder.url)
        }
    }

    @Test func theOverrideOfEachProgramWins() throws {
        let folder = try TemporaryFolder()
        let claude = try folder.executable("chosen/claude"), codex = try folder.executable("chosen/codex")
        let onPath = try folder.executable("path/claude")
        _ = try folder.executable("path/codex")
        let environment = ["PATH": onPath.deletingLastPathComponent().path]

        let overrides = ["ClaudePath": claude.path, "CodexPath": codex.path]
        for (kind, program) in [(AgentKind.claude, claude), (.codex, codex)] {
            let chosen = ClaudeLaunch.prepare(kind, folder: folder.url, session: .continueLast, environment: environment, executablePath: overrides[kind.pathOverrideKey])
            #expect(try chosen.get().executable.path == program.path)
        }

        let plain = folder.url.appendingPathComponent("plain")
        try "text".write(to: plain, atomically: true, encoding: .utf8)
        #expect(ClaudeLaunch.prepare(.claude, folder: folder.url, session: .continueLast, environment: environment, executablePath: plain.path) == .failure(.notFound))
    }

    @Test func claudePathExpandsATilde() throws {
        let folder = try TemporaryFolder()
        let claude = try folder.executable("tools/claude")
        let launch = ClaudeLaunch.prepare(.claude, folder: folder.url, session: .continueLast, environment: ["HOME": folder.url.path],
                                          executablePath: "~/tools/claude")
        #expect(try launch.get().executable.path == claude.path)
    }

    @Test func configDirectory() throws {
        #expect(try launch(environment: ["CLAUDE_CONFIG_DIR": "/c", "HOME": "/h"]).configDirectory.path == "/c")
        #expect(try launch(environment: ["HOME": "/h"]).configDirectory.path == "/h/.claude")
    }
}
