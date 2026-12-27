import AppKit
import Foundation
import SwiftTerm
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

    /// Shows a chat of that kind. A new window shows a Claude chat.
    func show(_ kind: AgentKind) {
        if chat.kind != kind { controller.rightPane.newChat(kind) }
    }

    var takesPastes: Bool? { chat.terminalView?.terminalInputStateSnapshot()?.bracketedPasteMode }
    var reports: [TerminalProgramStatus] { chat.terminalView?.programStatusRecords ?? [] }
    var pid: pid_t? { (chat.terminalView?.process?.shellPid).flatMap { $0 > 1 ? $0 : nil } }

    func status(of chat: ClaudeTab) throws -> TabBar.Status {
        try #require(controller.rightPane.bar.tabs.first { $0.item.id == ObjectIdentifier(chat) }).item.status
    }

    /// Runs `body` and returns how often the chat refused a text meanwhile.
    func refusals(_ body: () async -> Void) async -> Int {
        let before = chat.onRefuse
        defer { chat.onRefuse = before }
        var count = 0
        chat.onRefuse = { count += 1 }
        await body()
        return count
    }

    /// Turns pastes off in the stand-in, sends `text` and turns them on again, waiting for the view's paste mode each time.
    /// True when `onRefuse` did not run: a chat that is ready refuses then, one that is not ready queues.
    func queues(_ text: String) async -> Bool {
        var modesArrived = false
        let refused = await refusals {
            say([.pasteOff])
            let isOff = await waitUntil { self.takesPastes == false }
            chat.paste(text)
            say([.pasteOn])
            let isOn = await waitUntil { self.takesPastes == true }
            modesArrived = isOff && isOn
        }
        return modesArrived && refused == 0
    }

    /// Ready, shown by a word that has arrived.
    func isReady() async -> Bool {
        guard await launched() else { return false }
        chat.paste("ready")
        return await waitUntil { self.input == pasted("ready") }
    }

    func say(_ signals: [TerminalSignal]) { StandIn.say(signals, in: folder(of: chat.kind)) }
    func end(_ code: Int32) { StandIn.end(code, in: folder(of: chat.kind)) }

    /// Returns once what was waiting on the main queue has run.
    func mainQueueDrained() async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }
}

/// Collects a tab's readiness checks, or its delays until a finished turn is seen, instead of letting time run them.
@MainActor
final class HeldChecks {
    private(set) var waiting: [@MainActor () -> Void] = []

    init(_ chat: ClaudeTab) {
        chat.scheduleCheck = { [weak self] in self?.waiting.append($0) }
    }

    init(seenOf chat: ClaudeTab) {
        chat.scheduleSeen = { [weak self] in self?.waiting.append($0) }
    }

    func take() -> [@MainActor () -> Void] {
        defer { waiting = [] }
        return waiting
    }

    /// A check that fails asks for a new one, which waits again.
    func run() {
        for check in take() { check() }
    }
}

/// Says whether the app is active and the window key, and tells the window as AppKit would. It begins with neither.
@MainActor
final class Attention {
    private weak var controller: ProjectWindowController?
    private var isAppActive = false, isWindowKey = false

    init(_ controller: ProjectWindowController) {
        self.controller = controller
        controller.isAppActive = { self.isAppActive }
        controller.isWindowKey = { self.isWindowKey }
    }

    func app(isActive: Bool) {
        isAppActive = isActive
        NotificationCenter.default.post(name: isActive ? NSApplication.didBecomeActiveNotification : NSApplication.didResignActiveNotification, object: nil)
    }

    func window(isKey: Bool) {
        isWindowKey = isKey
        let name = isKey ? NSWindow.didBecomeKeyNotification : NSWindow.didResignKeyNotification
        let notification = Notification(name: name, object: controller?.window)
        if isKey { controller?.windowDidBecomeKey(notification) } else { controller?.windowDidResignKey(notification) }
    }
}

/// Polls without giving up the main thread, so nothing reaches the tab meanwhile; false on timeout.
@MainActor
func holdMainThread(_ seconds: Double = 20, until condition: () -> Bool) -> Bool {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while ContinuousClock.now < deadline {
        if condition() { return true }
        usleep(10_000)
    }
    return condition()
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

    @Test(arguments: [AgentKind.claude, .codex])
    func aChatKeepsItsKindAndItsNameWhenItStartsAgain(kind: AgentKind) async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        probe.show(kind)
        #expect(await probe.started())
        // Only a chat that was ready goes on with its conversation when it starts again.
        #expect(await probe.isReady())
        func title() -> String? { probe.controller.rightPane.bar.tabs.last?.item.title }
        // As both CLIs do when they end.
        probe.say([.title(""), .pasteOff])
        #expect(await waitUntil { probe.takesPastes == false })
        probe.end(3)
        #expect(await waitUntil { probe.chat.problem == "\(kind.displayName) ended with code 3." })
        #expect(title() == "Fix the coupon")
        // What each shows before the resumed conversation has a name.
        let unnamed = kind == .claude ? "\u{2733} Claude Code" : "shop"
        switch kind {
        case .claude: _ = try FakeClaude(title: unnamed).install(in: probe.folder(of: kind))
        case .codex: _ = try FakeCodex(opening: [.title(unnamed), .pasteOn, .report(state: "idle")]).install(in: probe.folder(of: kind))
        }
        try probe.startAgain()
        #expect(await probe.launched(2))
        let launches = kind == .claude ? [[], ["--continue"]] : [["--no-daemon"], ["resume", "--last", "--no-daemon"]]
        #expect(probe.launches == launches && probe.chat.kind == kind)
        #expect(await waitUntil { probe.takesPastes == true && probe.chat.rawTitle == unnamed })
        await probe.mainQueueDrained()
        #expect(title() == "Fix the coupon")
        if kind == .claude {
            // As after `/clear`: the resumed conversation has said its name, which the tab shows already.
            probe.say([.title("\u{2733} Fix the coupon"), .title(unnamed)])
            #expect(await waitUntil { title() == kind.newChatTitle })
        }
        probe.say([.title(kind == .claude ? "\u{2733} Count cups" : "Count cups | shop")])
        #expect(await waitUntil { title() == "Count cups" })
        if kind == .claude {
            probe.say([.title(unnamed)])
            #expect(await waitUntil { title() == kind.newChatTitle })
        }
        if kind == .codex {
            // A conversation of Codex may be named after the program.
            probe.say([.title("Codex | shop")])
            #expect(await waitUntil { title() == "Codex" })
        }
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
        probe.show(kind)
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
        probe.show(kind)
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

    /// The one test of the real schedule: the others run the checks by hand.
    @Test(arguments: [AgentKind.claude, .codex])
    func whatComesBeforeItIsReadyWaits(kind: AgentKind) async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        probe.show(kind)
        probe.chat.paste("@a.ts ")
        #expect(await probe.started())
        #expect(await waitUntil { probe.input == pasted("@a.ts ") })
    }

    @Test func textWaitsForAPromptAtTheStart() async throws {
        let probe = try ClaudeProbe(FakeClaude(reports: [.report(state: "blocked", kind: "permission")]))
        defer { probe.tearDown() }
        let checks = HeldChecks(probe.chat)
        probe.chat.paste("first")
        try #require(await probe.launched())
        try #require(await waitUntil { probe.reports.map(\.state) == [.blocked] && checks.waiting.count == 1 })
        await probe.mainQueueDrained()
        checks.run()
        #expect(checks.waiting.count == 1)
        #expect(await probe.queues("second"))
        probe.say([.clear(), .report(state: "idle")])
        try #require(await waitUntil { probe.reports.map(\.state) == [.idle] })
        await probe.mainQueueDrained()
        checks.run()
        #expect(checks.waiting.isEmpty)
        #expect(await waitUntil { probe.input == pasted("first") + pasted("second") })
        // A prompt after readiness holds nothing back while pastes are taken.
        probe.say([.report(state: "blocked", kind: "permission")])
        try #require(await waitUntil { probe.reports.map(\.state) == [.blocked] })
        await probe.mainQueueDrained()
        #expect(await probe.refusals { probe.chat.paste("third") } == 0)
        #expect(await waitUntil { probe.input == ["first", "second", "third"].map(pasted).joined() })
        #expect(probe.reports.map(\.state) == [.blocked])
    }

    @Test func aPromptTheTabHasNotHeardOfHoldsTheText() async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        let checks = HeldChecks(probe.chat)
        probe.chat.paste("first")
        try #require(await probe.launched())
        try #require(await waitUntil { probe.takesPastes == true && checks.waiting.count == 1 })
        // Without an await, so that the check runs before the report reaches the tab.
        probe.say([.report(state: "blocked", kind: "permission")])
        try #require(holdMainThread { probe.reports.map(\.state) == [.blocked] })
        #expect(probe.takesPastes == true)
        checks.run()
        #expect(checks.waiting.count == 1)
        probe.end(1)
        try #require(await waitUntil { probe.chat.problem != nil })
        #expect(probe.input.isEmpty)
        checks.run()
        try probe.startAgain()
        try #require(await probe.launched(2))
        #expect(probe.launches == [[], []])
        try #require(await waitUntil { probe.takesPastes == true && checks.waiting.count == 1 })
        checks.run()
        #expect(await waitUntil { probe.input == pasted("first") })
    }

    @Test func anyBlockedRecordHoldsTheText() async throws {
        let probe = try ClaudeProbe(FakeClaude(reports: [.report(state: "blocked", kind: "permission", id: "tool"), .report(state: "idle")]))
        defer { probe.tearDown() }
        let checks = HeldChecks(probe.chat)
        probe.chat.paste("first")
        try #require(await probe.launched())
        try #require(await waitUntil { probe.reports.map(\.id) == ["tool", ""] && checks.waiting.count == 1 })
        await probe.mainQueueDrained()
        checks.run()
        #expect(checks.waiting.count == 1)
        #expect(await probe.queues("second"))
        probe.say([.clear(id: "tool")])
        try #require(await waitUntil { probe.reports.map(\.id) == [""] })
        await probe.mainQueueDrained()
        checks.run()
        #expect(checks.waiting.isEmpty)
        #expect(await waitUntil { probe.input == pasted("first") + pasted("second") })
    }

    @Test func textWaitsUntilCodexIsTrusted() async throws {
        let probe = try ClaudeProbe(codex: FakeCodex(opening: FakeCodex.untrusted))
        defer { probe.tearDown() }
        probe.show(.codex)
        let checks = HeldChecks(probe.chat)
        probe.chat.paste("first")
        try #require(await probe.launched())
        try #require(await waitUntil { probe.reports.map(\.id) == ["startup/trust"] })
        await probe.mainQueueDrained()
        #expect(checks.waiting.isEmpty)
        // Between the answer and the first root report nothing is blocked, and Codex is not ready yet.
        probe.say([.clear(id: "startup/trust")])
        try #require(await waitUntil { probe.reports.isEmpty })
        await probe.mainQueueDrained()
        #expect(checks.waiting.isEmpty)
        #expect(await probe.queues("second"))
        probe.say([.report(state: "idle")])
        #expect(await waitUntil { probe.input == pasted("first") + pasted("second") })
        #expect(checks.waiting.isEmpty)
    }

    @Test(arguments: [AgentKind.claude, .codex])
    func textWaitsUntilPastesAreTaken(kind: AgentKind) async throws {
        let probe = try ClaudeProbe(FakeClaude(turnsOnPaste: false), codex: FakeCodex(opening: [.pasteOff, .report(state: "idle")]))
        defer { probe.tearDown() }
        probe.show(kind)
        let checks = HeldChecks(probe.chat)
        probe.chat.paste("first")
        try #require(await probe.launched())
        try #require(await waitUntil { checks.waiting.count == 1 })
        checks.run()
        #expect(checks.waiting.count == 1)
        #expect(await probe.refusals { probe.chat.paste("second") } == 0)
        probe.say([.pasteOn])
        try #require(await waitUntil { probe.takesPastes == true })
        checks.run()
        #expect(checks.waiting.isEmpty)
        #expect(await waitUntil { probe.input == pasted("first") + pasted("second") })
    }

    @Test func whatWasSentFirstArrivesFirst() async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        let checks = HeldChecks(probe.chat)
        for text in ["1", "2", "3"] { probe.chat.paste(text) }
        try #require(await probe.launched())
        try #require(await waitUntil { probe.takesPastes == true && checks.waiting.count == 1 })
        checks.run()
        probe.chat.paste("4")
        #expect(await waitUntil { probe.input == ["1", "2", "3", "4"].map(pasted).joined() })
    }

    @Test func nothingAsksOnceAChatIsReadyOrEnded() async throws {
        let ready = try ClaudeProbe(), ended = try ClaudeProbe(FakeClaude(turnsOnPaste: false))
        defer { ready.tearDown(); ended.tearDown() }
        let checks = HeldChecks(ready.chat), checksOfEnded = HeldChecks(ended.chat)

        try #require(await ready.launched())
        try #require(await waitUntil { ready.takesPastes == true && checks.waiting.count == 1 })
        checks.run()
        #expect(checks.waiting.isEmpty)
        ready.say([.title("\u{2733} Count cups"), .report(state: "working"), .report(state: "idle")])
        #expect(await waitUntil { ready.chat.conversationTitle == "Count cups" && ready.reports.map(\.state) == [.idle] })
        await ready.mainQueueDrained()
        #expect(checks.waiting.isEmpty)

        try #require(await ended.launched())
        try #require(await waitUntil { checksOfEnded.waiting.count == 1 })
        ended.end(0)
        try #require(await waitUntil { ended.chat.problem != nil })
        checksOfEnded.run()
        #expect(checksOfEnded.waiting.isEmpty)
    }

    @Test func theCheckOfAnEndedStartDoesNotCount() async throws {
        let probe = try ClaudeProbe(codex: FakeCodex(opening: [.pasteOff, .report(state: "idle")]))
        defer { probe.tearDown() }
        probe.show(.codex)
        let checks = HeldChecks(probe.chat)
        probe.chat.paste("first")
        try #require(await probe.launched())
        try #require(await waitUntil { checks.waiting.count == 1 })
        let old = checks.take()
        probe.end(0)
        try #require(await waitUntil { probe.chat.problem != nil })
        _ = try FakeCodex(opening: [.pasteOn]).install(in: probe.folder(of: .codex))
        try probe.startAgain()
        try #require(await probe.launched(2))
        try #require(await waitUntil { probe.takesPastes == true })
        for check in old { check() }
        #expect(checks.waiting.isEmpty)
        #expect(await probe.queues("second"))
        probe.say([.report(state: "idle")])
        #expect(await waitUntil { probe.input == pasted("first") + pasted("second") })
    }

    @Test func aReadyChatThatTakesNoPasteRefuses() async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        try #require(await probe.isReady())
        probe.say([.pasteOff])
        try #require(await waitUntil { probe.takesPastes == false })
        #expect(await probe.refusals { probe.chat.paste("lost") } == 1)
        probe.say([.pasteOn])
        try #require(await waitUntil { probe.takesPastes == true })
        probe.chat.paste("kept")
        #expect(await waitUntil { probe.input == pasted("ready") + pasted("kept") })
    }

    @Test func aProgramThatIsGoneIsNotReady() async throws {
        let probe = try ClaudeProbe(codex: FakeCodex(opening: [.pasteOff]))
        defer { probe.tearDown() }
        probe.show(.codex)
        probe.chat.paste("first")
        try #require(await probe.launched())
        let pid = try #require(probe.pid)
        // Without an await, so that the report reaches the tab only after the end.
        probe.say([.pasteOn, .report(state: "idle")])
        try #require(holdMainThread { probe.reports.map(\.id) == [""] && probe.takesPastes == true })
        probe.end(0)
        try #require(holdMainThread { ProcessRecord(pid) == nil })
        try #require(await waitUntil { probe.chat.problem != nil })
        _ = try FakeCodex().install(in: probe.folder(of: .codex))
        try probe.startAgain()
        try #require(await probe.launched(2))
        #expect(probe.launches == [["--no-daemon"], ["--no-daemon"]])
        #expect(await waitUntil { probe.input == pasted("first") })
    }

    @Test func aFinishedTurnIsSeenOnceItWasLookedAtForAWhile() async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        let chat = probe.chat, delays = HeldChecks(seenOf: chat)
        var isLooking = false
        chat.isLookedAt = { isLooking }
        func look(_ now: Bool) {
            isLooking = now
            chat.lookingMayHaveChanged()
        }
        // One report at a time: two that arrive together are merged.
        func finishATurn() async throws {
            probe.say([.report(state: "working")])
            try #require(await waitUntil { chat.activity == .working })
            probe.say([.report(state: "done")])
            try #require(await waitUntil { chat.activity != .working })
        }
        try #require(await probe.launched())
        try await finishATurn()
        #expect(chat.activity == .waiting(.finished) && delays.waiting.isEmpty)

        // A glance: no dot meanwhile, and the turn waits again afterwards.
        look(true)
        chat.lookingMayHaveChanged()
        #expect(chat.activity == .idle && delays.waiting.count == 1)
        #expect(try probe.status(of: chat) == .none)
        look(false)
        #expect(chat.activity == .waiting(.finished))
        #expect(try probe.status(of: chat) == .waiting)

        // The delay of a glance runs out while the user is away.
        delays.run()
        chat.lookingMayHaveChanged()
        #expect(chat.activity == .waiting(.finished))

        // That of another glance runs out, for the first time, during the next look.
        look(true)
        let ofTheGlance = delays.take()
        #expect(ofTheGlance.count == 1)
        look(false)
        look(true)
        let ofTheNextLook = delays.take()
        #expect(ofTheNextLook.count == 1)
        ofTheGlance.forEach { $0() }
        look(false)
        #expect(chat.activity == .waiting(.finished))

        look(true)
        ofTheNextLook.forEach { $0() }
        delays.run()
        look(false)
        #expect(chat.activity == .idle)
        probe.say([.report(state: "done"), .title("\u{2733} Count cups")])
        try #require(await waitUntil { chat.conversationTitle == "Count cups" })
        await probe.mainQueueDrained()
        #expect(chat.activity == .idle)

        // Two turns in a row before the user's eyes: the delay of the first says nothing about the second.
        look(true)
        try await finishATurn()
        let ofTheFirst = delays.take()
        #expect(ofTheFirst.count == 1)
        try await finishATurn()
        #expect(chat.activity == .idle && delays.waiting.count == 1)
        ofTheFirst.forEach { $0() }
        look(false)
        #expect(chat.activity == .waiting(.finished))
    }

    @Test func aProgramThatIsGoneIsNotWrittenTo() async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        try #require(await probe.isReady())
        let pid = try #require(probe.pid)
        var refused = 0
        probe.chat.onRefuse = { refused += 1 }
        probe.say([.report(state: "done")])
        try #require(await waitUntil { probe.chat.activity == .waiting(.finished) })
        // Without an await, so that the tab has not been told of the end.
        probe.end(0)
        try #require(holdMainThread { ProcessRecord(pid) == nil })
        probe.chat.paste("lost")
        #expect(refused == 1 && probe.chat.problem == nil)
        probe.chat.lookingMayHaveChanged()
        #expect(probe.chat.activity == .failed && probe.chat.problem == nil)
        #expect(await waitUntil { probe.chat.problem != nil })
        #expect(probe.input == pasted("ready"))
    }

    @Test func anEndedChatRefusesUntilItStartsAgain() async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        try #require(await probe.isReady())
        probe.end(0)
        try #require(await waitUntil { probe.chat.problem != nil })
        #expect(await probe.refusals { probe.chat.paste("lost") } == 1)
        try probe.startAgain()
        probe.chat.paste("kept")
        #expect(await waitUntil { probe.input == pasted("ready") + pasted("kept") })
    }

    @Test func anEndedChatStartsAgainWithItsConversation() async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        try #require(await probe.isReady())
        probe.say([.report(state: "working")])
        try #require(await waitUntil { probe.chat.activity == .working })
        probe.end(3)
        #expect(await waitUntil { probe.chat.problem == "Claude Code ended with code 3." })
        // The terminal drops the record of work by itself.
        try #require(await waitUntil { probe.reports.isEmpty })
        await probe.mainQueueDrained()
        #expect(probe.chat.activity == .failed)
        #expect(try probe.status(of: probe.chat) == .failed)
        try probe.startAgain()
        #expect(probe.chat.activity == .none)
        #expect(try probe.status(of: probe.chat) == .none)
        #expect(await waitUntil { probe.arguments == ["--continue"] })
    }

    @Test(arguments: [(AgentKind.claude, []), (.codex, ["--no-daemon"])])
    func aStartThatWasNeverReadyIsAskedForAgain(kind: AgentKind, arguments: [String]) async throws {
        let probe = try ClaudeProbe(FakeClaude(exitCode: 1), codex: FakeCodex(opening: [.pasteOn], exitCode: 1))
        defer { probe.tearDown() }
        probe.show(kind)
        let checks = HeldChecks(probe.chat)
        probe.chat.paste("first")
        try #require(await probe.launched())
        try #require(await waitUntil { probe.chat.problem != nil })
        checks.run()
        #expect(checks.waiting.isEmpty)
        #expect(await probe.refusals { probe.chat.paste("second") } == 0)
        _ = try kind == .claude ? FakeClaude().install(in: probe.folder(of: kind)) : FakeCodex().install(in: probe.folder(of: kind))
        try probe.startAgain()
        try #require(await probe.launched(2))
        #expect(probe.launches == [arguments, arguments])
        if kind == .claude {
            try #require(await waitUntil { probe.takesPastes == true && checks.waiting.count == 1 })
            checks.run()
        }
        #expect(await waitUntil { probe.input == pasted("first") + pasted("second") })
    }

    @Test func aProgramThatCannotRunIsAskedForAgain() async throws {
        let probe = try ClaudeProbe(hidesPane: true)
        defer { probe.tearDown() }
        let program = probe.folder(of: .claude).appendingPathComponent("claude")
        try "#!/no/such/interpreter\n".write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        probe.chat.paste("first")
        probe.controller.continueLastConversation(nil)
        try #require(await waitUntil { probe.chat.problem == "Claude Code ended with code 127." })
        #expect(probe.chat.activity == .failed)
        #expect(try probe.status(of: probe.chat) == .failed)
        _ = try FakeClaude().install(in: probe.folder(of: .claude))
        try probe.startAgain()
        try #require(await probe.launched())
        #expect(probe.launches == [["--continue"]])
        #expect(await waitUntil { probe.input == pasted("first") })
    }

    @Test func aMissingProgramGetsItsTextLater() async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        try FileManager.default.removeItem(at: probe.folder(of: .claude).appendingPathComponent("claude"))
        probe.chat.paste("first")
        probe.controller.showSidePane(nil)
        try #require(await waitUntil { probe.chat.problem?.hasPrefix("Claude Code was not found.") == true })
        #expect(probe.chat.activity == .failed)
        #expect(try probe.status(of: probe.chat) == .failed)
        _ = try FakeClaude().install(in: probe.folder(of: .claude))
        try probe.startAgain()
        try #require(await probe.launched())
        #expect(probe.launches == [[]])
        #expect(await waitUntil { probe.input == pasted("first") })
    }

    @Test func aFailedRestartStillContinuesLater() async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        try #require(await probe.isReady())
        probe.end(0)
        try #require(await waitUntil { probe.chat.problem == "Claude Code has ended." })
        try FileManager.default.removeItem(at: probe.folder(of: .claude).appendingPathComponent("claude"))
        try probe.startAgain()
        try #require(await waitUntil { probe.chat.problem?.hasPrefix("Claude Code was not found.") == true })
        _ = try FakeClaude().install(in: probe.folder(of: .claude))
        try probe.startAgain()
        try #require(await probe.launched(2))
        #expect(probe.launches == [[], ["--continue"]])
    }

    @Test func everyTitleIsKeptAndOnlyANewNameOrActivityIsTold() async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        probe.show(.codex)
        try #require(await probe.started())
        try #require(await waitUntil { probe.chat.activity == .idle })
        let tellPane = probe.chat.onChange
        var told = 0
        probe.chat.onChange = { told += 1; tellPane?() }
        func arrives(_ title: String) async -> Bool {
            probe.say([.title(title)])
            return await waitUntil { probe.chat.rawTitle == title }
        }
        try #require(await arrives("\u{280B} Fix the coupon | shop"))
        #expect(told == 0)
        try #require(await arrives("[ ! ] Action Required | Fix the coupon | shop"))
        #expect(told == 1)
        try #require(await arrives("[ . ] Action Required | Fix the coupon | shop"))
        #expect(told == 1)
        // Another reason to wait is told although the dot stays.
        probe.say([.report(state: "blocked", kind: "permission")])
        try #require(await waitUntil { probe.chat.activity == .waiting(.approval) })
        #expect(told == 2)
        #expect(probe.chat.conversationTitle == "Fix the coupon")
    }

    @Test func theDotFollowsWhatTheProgramReports() async throws {
        let probe = try ClaudeProbe(codex: FakeCodex(opening: FakeCodex.untrusted))
        defer { probe.tearDown() }
        probe.show(.codex)
        let chat = probe.chat
        #expect(chat.activity == .none)
        try #require(await probe.launched())
        try #require(await waitUntil { chat.activity == .waiting(.approval) })
        #expect(try probe.status(of: chat) == .waiting)
        let steps: [([TerminalSignal], AgentActivity, TabBar.Status)] = [
            ([.clear(id: "startup/trust")], .none, .none),
            ([.report(state: "idle")], .idle, .none),
            ([.report(state: "working")], .working, .active),
            // Codex reports nothing when it asks; only its title changes.
            ([.title("[ ! ] Action Required | Fix the coupon | shop")], .waiting(.question), .waiting),
            // A part's done does not end the chat's turn.
            ([.report(state: "done", id: "tool"), .title("\u{280B} Fix the coupon | shop")], .working, .active),
            ([.report(state: "done")], .waiting(.finished), .waiting),
            ([.report(state: "error")], .failed, .failed),
            ([.report(state: "blocked", kind: "question")], .waiting(.question), .waiting),
        ]
        for (signals, activity, status) in steps {
            probe.say(signals)
            try #require(await waitUntil { chat.activity == activity }, "\(activity)")
            #expect(try probe.status(of: chat) == status, "\(activity)")
        }
    }

    @Test func aQuestionEndsWithItsProgram() async throws {
        let probe = try ClaudeProbe()
        defer { probe.tearDown() }
        probe.show(.codex)
        try #require(await probe.started())
        probe.say([.title("[ ! ] Action Required | Fix the coupon | shop")])
        try #require(await waitUntil { probe.chat.activity == .waiting(.question) })
        probe.end(0)
        try #require(await waitUntil { probe.chat.activity == .failed })
        _ = try FakeCodex(opening: [.pasteOn]).install(in: probe.folder(of: .codex))
        try probe.startAgain()
        try #require(await probe.launched(2))
        try #require(await waitUntil { probe.takesPastes == true })
        await probe.mainQueueDrained()
        #expect(probe.chat.activity == .none)
    }

    @Test(arguments: [(AgentKind.claude, "New Codex Chat"), (.codex, "New Claude Chat")])
    func withoutClaudeCodeTheTabSaysSo(kind: AgentKind, alternative: String) async throws {
        let fixture = WindowFixture()
        defer { fixture.tearDown() }
        let controller = fixture.open(command: nil)
        controller.showSidePane(nil)
        if kind == .codex { controller.rightPane.newChat(.codex) }
        #expect(await waitUntil { controller.chat.problem?.hasPrefix("\(kind.displayName) was not found.") == true })
        let message = try #require(controller.chat.problem)
        #expect(message.contains(alternative))

        // Readable as a whole in a pane of the usual width.
        controller.window?.layoutIfNeeded()
        #expect(abs(controller.rightPane.view.frame.width - MainSplitViewController.defaultSideWidth) < 2)
        let label = try #require(find(NSTextField.self, in: controller.chat.view) { $0.stringValue == message })
        let whole = NSTextField(wrappingLabelWithString: message)
        whole.font = label.font
        func isWhole() throws -> Bool {
            let needed = try #require(whole.cell).cellSize(forBounds: NSRect(x: 0, y: 0, width: label.frame.width, height: 10_000)).height
            return label.frame.height >= needed
        }
        #expect(try isWhole())

        // And in the narrowest one.
        controller.split.splitView.setPosition(controller.split.splitView.bounds.width - 280, ofDividerAt: 0)
        controller.window?.layoutIfNeeded()
        #expect(abs(controller.rightPane.view.frame.width - 280) < 2)
        #expect(try isWhole())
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

    @Test func aPidThatWentToAnotherProcessIsNotKilled() async throws {
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["30"]
        try sleeper.run()
        defer {
            sleeper.terminate()
            sleeper.waitUntilExit()
        }
        let now = try #require(ProcessRecord(sleeper.processIdentifier))
        let gone = ProcessRecord(pid: now.pid, startSeconds: now.startSeconds - 1, startMicroseconds: now.startMicroseconds)
        ProcessTeardown(shell: 0, group: nil, descendants: [gone]).forceKill()
        #expect(await waitUntil(1) { ProcessRecord(now.pid) != now } == false)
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
