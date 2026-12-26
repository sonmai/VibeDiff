import AppKit
import Foundation
import Testing
@testable import VibeDiffCore
import VibeDiffTestSupport
@testable import VibeDiff

/// Installs both stand-ins, Claude's in `folder` and Codex's in `folder/codex`, and starts the one of the kind asked for.
func standInLauncher(_ claude: FakeClaude, _ codex: FakeCodex, in folder: URL, root: URL) throws -> ClaudeLaunch.Launcher {
    let claudePath = try claude.install(in: folder), codexPath = try codex.install(in: folder.appendingPathComponent("codex"))
    return { kind, session in
        ClaudeLaunch.prepare(kind, folder: root, session: session, environment: ["PATH": "/usr/bin:/bin", "HOME": root.path],
                             executablePath: (kind == .claude ? claudePath : codexPath).path)
    }
}

/// A project window whose chats run stand-ins for the terminal windows of Claude Code and Codex.
@MainActor
final class ClaudeProbe {
    let fixture = WindowFixture()
    let fakeFolder: TemporaryFolder
    private(set) var controller: ProjectWindowController!
    private(set) var keyboard: Keyboard!

    init(_ fake: FakeClaude = FakeClaude(), codex: FakeCodex = FakeCodex(), monitor: AccountMonitor = AccountMonitor(), hidesPane: Bool = false,
         changing changes: [String: [Int]] = [:]) throws {
        if !changes.isEmpty { fixture.makeRepo(lines: 40, changing: changes) }
        if hidesPane { WindowLayoutStore(storage: fixture.storage).sideCollapsed = true }
        fakeFolder = try TemporaryFolder()
        let launcher = try standInLauncher(fake, codex, in: fakeFolder.url, root: fixture.folder)
        controller = fixture.open(command: nil, chat: launcher, monitor: monitor)
        keyboard = Keyboard(controller)
    }

    func tearDown() { fixture.tearDown() }

    var chat: ClaudeTab { controller.chat }
    func folder(of kind: AgentKind) -> URL { kind == .claude ? fakeFolder.url : fakeFolder.url.appendingPathComponent("codex") }
    var launches: [[String]] { StandIn.launches(in: folder(of: chat.kind)) }
    var arguments: [String]? { launches.last }
    var input: String { StandIn.input(in: folder(of: chat.kind)) }
    var configFolder: String? { FakeClaude.configFolder(in: fakeFolder.url) }

    /// Opens the pane, which starts the shown chat, and waits until the stand-in has run that often.
    func launched(_ count: Int = 1) async -> Bool {
        controller.showSidePane(nil)
        return await waitUntil { self.launches.count >= count }
    }

    /// For the first start of a stand-in that names a conversation.
    func started() async -> Bool {
        guard await launched() else { return false }
        return await waitUntil { self.chat.isRunning && !self.chat.conversationTitle.isEmpty }
    }

    func startAgain() throws {
        click(try #require(find(NSButton.self, in: chat.view) { $0.title == "Start Again" }))
    }

    func say(_ signals: [TerminalSignal]) { StandIn.say(signals, in: folder(of: chat.kind)) }
    func end(_ code: Int32) { StandIn.end(code, in: folder(of: chat.kind)) }

    /// Returns once what was waiting on the main queue has run.
    func mainQueueDrained() async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }
}

@Suite(.serialized) @MainActor
struct ClaudeTabTests {
    @Test func aChatIsClaudeCodeInItsTerminal() async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        #expect(probe.arguments == nil)
        #expect(await probe.started())
        #expect(probe.arguments == [] && probe.configFolder == "")
        #expect(probe.chat.conversationTitle == "Fix the coupon" && probe.controller.rightPane.bar.tabs.first?.item.title == "Fix the coupon")
        #expect(probe.chat.hasFocus)
    }

    @Test func aCodexChatRunsCodex() async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        probe.controller.rightPane.newChat(.codex)
        #expect(await probe.started())
        #expect(probe.launches == [["--no-daemon"]] && probe.chat.kind == .codex)
        let tabs = probe.controller.rightPane.bar.tabs
        let claude = try #require(tabs.first), codex = try #require(tabs.last)
        #expect(codex.item.title == "Fix the coupon" && codex.item.icon != nil && codex.item.kind == "Codex")
        #expect(codex.toolTip?.contains("Codex") == true && codex.accessibilityLabel() == "Fix the coupon, Codex")
        #expect(probe.controller.rightPane.chats.first?.kind == .claude && claude.item.icon != nil && claude.item.icon !== codex.item.icon)
    }

    @Test func aChatKeepsItsKindAndItsNameWhenItStartsAgain() async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        probe.controller.rightPane.newChat(.codex)
        #expect(await probe.started())
        func title() -> String? { probe.controller.rightPane.bar.tabs.last?.item.title }
        func pasteMode() -> Bool? { probe.chat.terminalView?.terminalInputStateSnapshot()?.bracketedPasteMode }
        // As both CLIs do when they end.
        probe.say([.title(""), .pasteOff])
        #expect(await waitUntil { pasteMode() == false })
        probe.end(3)
        #expect(await waitUntil { probe.chat.problem == "Codex ended with code 3." })
        #expect(title() == "Fix the coupon")
        _ = try FakeCodex(opening: [.title("shop"), .pasteOn, .report(state: "idle")]).install(in: probe.folder(of: .codex))
        try probe.startAgain()
        #expect(await probe.launched(2))
        #expect(probe.launches == [["--no-daemon"], ["resume", "--last", "--no-daemon"]] && probe.chat.kind == .codex)
        #expect(await waitUntil { pasteMode() == true })
        await probe.mainQueueDrained()
        #expect(title() == "Fix the coupon")
        probe.say([.title("Count cups | shop")])
        #expect(await waitUntil { title() == "Count cups" })
        probe.say([.title("Codex | shop")])
        #expect(await waitUntil { title() == "Codex" })
    }

    @Test func continueLastConversationContinuesIt() async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        #expect(await probe.started())
        #expect(probe.arguments == [])
        // A running one stays what it is: this goes into a new tab.
        probe.controller.continueLastConversation(nil)
        #expect(await waitUntil { probe.arguments == ["--continue"] })
        #expect(probe.controller.rightPane.chats.count == 2)
    }

    @Test func aChatThatHasNotStartedContinuesTheLastConversation() async throws {
        let probe = try ClaudeProbe(hidesPane: true)
        defer { probe.tearDown() }
        await pump(0.5)
        #expect(probe.arguments == nil)
        probe.controller.continueLastConversation(nil)
        #expect(await waitUntil { probe.arguments == ["--continue"] })
        #expect(probe.controller.rightPane.chats.count == 1)
    }

    @Test(arguments: [(AgentKind.claude, "@a.ts#L3-5 "), (.codex, "@a.ts (lines 3-5) ")])
    func codeAndFilesArePutInItsInput(kind: AgentKind, mention: String) async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        if kind == .codex { probe.controller.rightPane.newChat(.codex) }
        #expect(await probe.started())
        probe.controller.addToClaude("src/my cart.ts")
        probe.chat.paste(ClaudeMention.selection(path: "a.ts", lines: 3...5, version: nil, text: "x", for: kind))
        probe.chat.paste(ClaudeMention.selection(path: "a.ts", lines: 2...2, version: "commit abc1234", text: "let a = 1", for: kind))
        let input = pasted("@\"src/my cart.ts\" ") + pasted(mention) + pasted("line 2 of a.ts, in commit abc1234:\n```\nlet a = 1\n```\n")
        #expect(await waitUntil { probe.input == input })
        #expect(probe.input == input)
    }

    @Test(arguments: [AgentKind.claude, .codex])
    func nothingSentEndsThePasteEarly(kind: AgentKind) async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        if kind == .codex { probe.controller.rightPane.newChat(.codex) }
        #expect(await probe.started())
        probe.controller.addToClaude("a\u{1B}[201~.ts")
        probe.chat.paste(ClaudeMention.selection(path: "a.ts", lines: 2...2, version: "commit abc1234", text: "x\u{1B}[201~\r1", for: kind))
        let input = pasted("@a[201~.ts ") + pasted("line 2 of a.ts, in commit abc1234:\n```\nx[201~1\n```\n")
        #expect(await waitUntil { probe.input == input })
        #expect(probe.input == input)
        #expect(probe.input.unicodeScalars.filter { $0 == "\u{1B}" }.count == 4)
    }

    @Test func theSelectionIsSentElseTheFile() async throws {
        let probe = try ClaudeProbe(changing: ["a.ts": [30]])
        defer { probe.tearDown() }
        #expect(await probe.started())
        #expect(await waitUntil { probe.controller.code.codeView.isEditable && !probe.controller.code.isPreparing })
        let view = probe.controller.code.codeView
        probe.controller.code.mode = .full
        probe.controller.window?.makeFirstResponder(view)
        view.setSelection(from: TextPosition(row: 1, utf16Offset: 0), to: TextPosition(row: 3, utf16Offset: 2))
        probe.controller.addFileToClaude(nil)
        #expect(await waitUntil { probe.input == pasted("@a.ts#L2-4 ") })
        view.putCaret(on: .init(side: .new, line: 2), utf16Offset: 0)
        probe.controller.addFileToClaude(nil)
        #expect(await waitUntil { probe.input == pasted("@a.ts#L2-4 ") + pasted("@a.ts ") })
    }

    @Test func whatComesBeforeItIsReadyWaits() async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        probe.chat.paste("@a.ts ")
        #expect(await probe.started())
        #expect(await waitUntil { probe.input == pasted("@a.ts ") })
    }

    @Test func anEndedChatStartsAgainWithItsConversation() async throws {
        let probe = try ClaudeProbe(FakeClaude(exitCode: 3))
        defer { probe.tearDown() }
        probe.controller.showSidePane(nil)
        #expect(await waitUntil { probe.chat.problem == "Claude Code ended with code 3." })
        #expect(probe.controller.rightPane.bar.tabs.first?.item.status == .failed)
        try probe.startAgain()
        #expect(await waitUntil { probe.arguments == ["--continue"] })
    }

    @Test func withoutClaudeCodeTheTabSaysSo() async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: nil)
        controller.showSidePane(nil)
        #expect(await waitUntil { controller.chat.problem?.hasPrefix("Claude Code was not found.") == true })
    }

    @Test func closingAChatHangsUpItsClaudeCode() async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        #expect(await probe.started())
        let pid = try #require(probe.chat.terminalView?.process?.shellPid)
        let teardowns = probe.controller.rightPane.shutdown()
        #expect(teardowns.map(\.shell) == [pid])
        ProcessTeardown.finishLater(teardowns)
        #expect(await waitUntil { kill(pid, 0) != 0 })
    }

    @Test func closingAChatEndsWhatItsProgramStarted() async throws {
        let probe = try ClaudeProbe(FakeClaude(child: .plain))
        defer { probe.tearDown() }
        #expect(await probe.started())
        let folder = probe.folder(of: .claude)
        let child = try #require(StandIn.child(in: folder))
        defer { kill(child, SIGKILL) }
        #expect(await waitUntil { getsid(child) == child })
        // The chat that takes its place starts none.
        _ = try FakeClaude().install(in: folder)
        click(try #require(probe.controller.rightPane.bar.tabs.first).closeButton)
        #expect(await waitUntil { ProcessRecord(child) == nil })
        #expect(StandIn.wasHungUp(in: folder))
    }

    @Test func quittingEndsWhatIgnoresTheHangUp() async throws {
        let probe = try ClaudeProbe(FakeClaude(child: .ignoringHangUp))
        defer { probe.tearDown() }
        #expect(await probe.started())
        let child = try #require(StandIn.child(in: probe.folder(of: .claude)))
        defer { kill(child, SIGKILL) }
        #expect(await waitUntil { getsid(child) == child })
        let taken = ContinuousClock().measure { ProcessTeardown.finish(probe.controller.shutdown()) }
        #expect(taken >= .seconds(ProcessTeardown.gracePeriod))
        #expect(await waitUntil(1) { liveProcesses(pid: child) == 0 })
    }
}

/// The first view of that type below `view` that `matches`.
@MainActor
func find<View: NSView>(_ type: View.Type, in view: NSView, _ matches: (View) -> Bool = { _ in true }) -> View? {
    if let found = view as? View, matches(found) { return found }
    for child in view.subviews { if let found = find(type, in: child, matches) { return found } }
    return nil
}
