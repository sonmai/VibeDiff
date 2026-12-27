import AppKit
import os
import SwiftTerm
import VibeDiffCore

/// One chat: Claude Code or Codex in its own terminal window, run in the project. A Claude chat keeps the account it began with.
/// It starts when the tab is first shown in an open pane.
final class ClaudeTab: NSViewController, LocalProcessTerminalViewDelegate {
    /// What is known of one start of the program. The next start begins with a new one.
    private final class Start {
        var process: ProcessRecord?
        var rawTitle = ""
        var reports: [AgentReport] = []
        var hasRootRecord = false
        var hasBeenReady = false
        var hasNamedConversation = false
        var isFinishedTurnSeen = false
        /// The delay that runs now; one that is no longer this does nothing.
        var seenDelay: UUID?
    }

    let kind: AgentKind
    let id = UUID()
    var account: ClaudeAccount?
    /// The one first asked for.
    private(set) var session: ClaudeLaunch.Session
    private let launcher: ClaudeLaunch.Launcher
    private(set) var terminalView: LocalProcessTerminalView?
    private let clipboardGuard = ClipboardGuard()
    private let host = NSView()
    private let bar = NSStackView()
    private let barLabel = NSTextField(labelWithString: "")
    /// The title, the activity, the run or the account changed.
    var onChange: (() -> Void)?
    /// A text was sent that the program cannot take now.
    var onRefuse: () -> Void = { NSSound.beep() }
    /// Runs the check it is given later.
    var scheduleCheck: (@escaping @MainActor () -> Void) -> Void = { check in
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { MainActor.assumeIsolated(check) }
    }
    /// Whether the user looks at this chat now.
    var isLookedAt: () -> Bool = { false }
    /// Seconds; a shorter glance in passing does not count.
    static let timeToSee = 0.5
    /// Runs what it is given after `timeToSee`.
    var scheduleSeen: (@escaping @MainActor () -> Void) -> Void = { seen in
        DispatchQueue.main.asyncAfter(deadline: .now() + ClaudeTab.timeToSee) { MainActor.assumeIsolated(seen) }
    }

    private var mayStart = false
    private(set) var hasStarted = false
    private var isShutDown = false
    private var start = Start()
    private var anyStartWasReady = false
    /// What was put in before the program could take it.
    private var queue: [String] = []
    /// Not SwiftTerm's `running`, which stays true while it reads the last output of a program that has ended.
    var isRunning: Bool { start.process?.isAlive ?? false }
    private(set) var problem: String?
    /// As its listeners were last told.
    private(set) var activity = AgentActivity.none
    /// What the CLI calls the conversation, in the terminal's title.
    private(set) var conversationTitle = ""
    /// Of the current start, as the program sent it.
    var rawTitle: String { start.rawTitle }

    init(kind: AgentKind, account: ClaudeAccount?, session: ClaudeLaunch.Session = .new, launcher: @escaping ClaudeLaunch.Launcher) {
        self.kind = kind
        self.account = kind == .claude ? account : nil
        self.session = session
        self.launcher = launcher
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let root = TerminalContainerView()
        root.onAppearanceChange = { [weak self] in self?.applyColors() }
        host.wantsLayer = true

        barLabel.lineBreakMode = .byWordWrapping
        barLabel.maximumNumberOfLines = 0
        barLabel.cell?.wraps = true
        barLabel.cell?.isScrollable = false
        barLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        barLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let again = NSButton(title: "Start Again", target: self, action: #selector(startAgain(_:)))
        bar.orientation = .horizontal
        bar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        bar.addArrangedSubview(barLabel)
        bar.addArrangedSubview(again)
        bar.isHidden = true

        let stack = NSStackView(views: [host, bar])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .width
        stack.translatesAutoresizingMaskIntoConstraints = false
        host.setContentHuggingPriority(.defaultLow, for: .vertical)
        host.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(100), for: .vertical)
        host.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(100), for: .horizontal)
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        installTerminalView()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        startIfPossible()
    }

    private func installTerminalView() {
        let terminal = TerminalViewController.makeTerminal(in: host, delegate: clipboardGuard, folder: URL(fileURLWithPath: "/"))
        terminal.processDelegate = self
        terminalView = terminal
        applyColors()
    }

    private func applyColors() {
        guard let terminalView else { return }
        TerminalViewController.applyColors(to: terminalView, host: host, appearance: view.effectiveAppearance)
    }

    var hasFocus: Bool {
        guard isViewLoaded, let terminalView, !terminalView.isHiddenOrHasHiddenAncestor, let responder = view.window?.firstResponder as? NSView else { return false }
        return responder === terminalView || responder.isDescendant(of: terminalView)
    }

    func focus() {
        guard isViewLoaded, let terminalView, !terminalView.isHiddenOrHasHiddenAncestor else { return }
        view.window?.makeFirstResponder(terminalView)
    }

    // MARK: Running

    /// Once the pane is open; the CLI draws for the size it starts with.
    func startIfNeeded() {
        mayStart = true
        startIfPossible()
    }

    /// Before the first start only: a running conversation stays what it is.
    func continueLast() {
        guard !hasStarted else { return }
        session = .continueLast
    }

    private func startIfPossible() {
        guard mayStart, !hasStarted, !isShutDown, isViewLoaded, view.window != nil, view.bounds.width >= 100, terminalView != nil else { return }
        hasStarted = true
        launch(session)
    }

    private func launch(_ session: ClaudeLaunch.Session) {
        let start = Start()
        self.start = start
        problem = nil
        if updateActivity() { onChange?() }
        let kind = kind, account = account
        Task { [weak self, launcher] in
            let result = await launcher(kind, session)
            guard let self, start === self.start, let terminalView else { return }
            switch result {
            case .success(let launch):
                let launch = launch.using(account)
                (terminalView as? ProjectTerminalView)?.folder = launch.folder
                if kind.readySign == .firstOutput {
                    terminalView.setProcessOutputHandler(Self.firstOutputHandler { [weak self] in self?.firstOutputCame(of: start) })
                }
                // The login environment comes without a terminal; the user's own CLAUDE_CODE_* settings stay.
                var environment = launch.environment
                environment["TERM"] = "xterm-256color"
                environment["COLORTERM"] = "truecolor"
                if environment["LANG"] == nil { environment["LANG"] = "en_US.UTF-8" }
                terminalView.startProcess(executable: launch.executable.path, args: launch.arguments,
                                          environment: environment.map { "\($0.key)=\($0.value)" },
                                          execName: kind.executableName, currentDirectory: launch.folder.path)
                start.process = ProcessRecord(terminalView.process.shellPid)
                updateActivity()
            case .failure:
                let other = kind.other
                fail("\(kind.displayName) was not found. Install it, or check that your shell\u{2019}s PATH includes it. For \(other.displayName), choose \(other.newChatTitle) in the File menu.")
            }
            onChange?()
        }
    }

    private nonisolated static func firstOutputHandler(_ onFirst: @escaping @MainActor @Sendable () -> Void) -> @Sendable () -> Void {
        let fired = OSAllocatedUnfairLock(initialState: false)
        return {
            let first = fired.withLock { state -> Bool in
                defer { state = true }
                return !state
            }
            if first { DispatchQueue.main.async { MainActor.assumeIsolated { onFirst() } } }
        }
    }

    @objc private func startAgain(_ sender: Any?) {
        bar.isHidden = true
        terminalView?.removeFromSuperview()
        terminalView = nil
        installTerminalView()
        launch(session.startingAgain(anyStartWasReady: anyStartWasReady))
        focus()
    }

    private func fail(_ message: String) {
        problem = message
        updateActivity()
        barLabel.stringValue = message
        bar.isHidden = false
    }

    /// What `isLookedAt` answers may have changed.
    func lookingMayHaveChanged() {
        if updateActivity() { onChange?() }
    }

    /// Begins, voids or forgets what makes the finished turn seen.
    private func updateSeenDelay() {
        let start = start
        let isFinished = start.reports.last(where: \.id.isEmpty)?.state == .done
        if !isFinished { start.isFinishedTurnSeen = false }
        guard isFinished, !start.isFinishedTurnSeen, isLookedAt() else {
            start.seenDelay = nil
            return
        }
        guard start.seenDelay == nil else { return }
        let delay = UUID()
        start.seenDelay = delay
        scheduleSeen { [weak self] in
            guard let self, self.start.seenDelay == delay else { return }
            self.start.seenDelay = nil
            self.start.isFinishedTurnSeen = self.isLookedAt()
            self.lookingMayHaveChanged()
        }
    }

    private var run: AgentActivity.Run {
        if problem != nil { return .ended }
        guard let process = start.process else { return .notStarted }
        return process.isAlive ? .running : .ended
    }

    /// True when it changed.
    @discardableResult
    private func updateActivity() -> Bool {
        updateSeenDelay()
        let new = AgentActivity(of: kind, run, reports: start.reports, title: start.rawTitle, isFinishedTurnSeen: start.isFinishedTurnSeen || isLookedAt())
        guard new != activity else { return false }
        activity = new
        return true
    }

    /// Releases the terminal; the caller hangs up the CLI with the teardown, and escalates for what survives.
    func shutdown() -> [ProcessTeardown] {
        isShutDown = true
        start = Start()
        queue = []
        guard let terminalView else { return [] }
        var teardowns: [ProcessTeardown] = []
        if let process = terminalView.process, process.running, process.shellPid > 1 {
            var group = process.shellPid
            if case .success(.some(let descriptor)) = process.duplicatePrimaryDescriptor() {
                let foreground = tcgetpgrp(descriptor)
                if foreground > 0 { group = foreground }
                close(descriptor)
            }
            teardowns.append(ProcessTeardown(shell: process.shellPid, group: group == process.shellPid ? nil : group, signal: SIGHUP, patience: 0,
                                             descendants: LiveProcesses.descendants(of: process.shellPid)))
        }
        terminalView.terminate()
        terminalView.processDelegate = nil
        terminalView.setProcessOutputHandler(nil)
        terminalView.removeFromSuperview()
        self.terminalView = nil
        return teardowns
    }

    // MARK: Input

    /// Claude Code draws its input a moment after its first output.
    private func firstOutputCame(of start: Start) {
        guard start === self.start else { return }
        terminalView?.setProcessOutputHandler(nil)
        checkLater(start)
    }

    private func checkLater(_ start: Start) {
        guard isRunning else { return }
        scheduleCheck { [weak self] in self?.checkReadiness(of: start) }
    }

    private func checkReadiness(of start: Start) {
        guard start === self.start, !start.hasBeenReady else { return }
        // Reading the paste mode can wait for the terminal's thread, and a prompt can come or go meanwhile.
        let wasBlocked = isBlocked, takesPastes = takesPastes
        guard AgentInput.isReady(isRunning: isRunning, isBlocked: wasBlocked || isBlocked, takesPastes: takesPastes) else { return checkLater(start) }
        start.hasBeenReady = true
        anyStartWasReady = true
        let texts = queue
        queue = []
        texts.forEach(paste)
    }

    private var isBlocked: Bool { terminalView?.programStatusRecords.contains { $0.state == .blocked } ?? false }
    private var takesPastes: Bool { terminalView?.terminalInputStateSnapshot()?.bracketedPasteMode == true }

    /// Into the input, as a paste: a line break does not send it. Waits for a program that is not ready yet.
    func paste(_ text: String) {
        switch AgentInput.send(hasBeenReady: start.hasBeenReady, isRunning: isRunning, takesPastes: takesPastes) {
        case .write: type(text)
        case .queue: queue.append(text)
        case .refuse: onRefuse()
        }
    }

    private func type(_ text: String) {
        guard let terminalView else { return }
        terminalView.send(txt: AgentInput.paste(text))
    }

    // MARK: LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        guard source === terminalView, isRunning else { return }
        start.rawTitle = title
        var isNews = updateActivity()
        defer { if isNews { onChange?() } }
        guard let name = kind.conversationName(inTitle: title) else { return }
        let isPlaceholder = kind.isStartupPlaceholder(name)
        if !isPlaceholder { start.hasNamedConversation = true }
        guard name != conversationTitle else { return }
        // Until a restart names its conversation, the name the tab has stays; after `/clear` it goes.
        guard !isPlaceholder || start.hasNamedConversation || conversationTitle.isEmpty else { return }
        conversationTitle = name
        isNews = true
    }

    /// `records` are all there are, not only those that changed.
    func programStatusChanged(source: TerminalView, records: [TerminalProgramStatus]) {
        guard source === terminalView, isRunning else { return }
        start.reports = records.map { AgentReport($0) }
        if updateActivity() { onChange?() }
        guard !start.hasRootRecord, records.contains(where: \.id.isEmpty) else { return }
        start.hasRootRecord = true
        if kind.readySign == .rootReport { checkReadiness(of: start) }
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        guard !isShutDown, source === terminalView else { return }
        let name = kind.displayName
        fail(exitCode == 0 ? "\(name) has ended." : exitCode.map { "\(name) ended with code \($0)." } ?? "\(name) was stopped by a signal.")
        onChange?()
    }

    func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        guard !isShutDown, source === terminalView else { return }
        fail("\(kind.displayName) could not start: \(TerminalViewController.reason(error))")
        onChange?()
    }
}

private extension AgentReport {
    init(_ record: TerminalProgramStatus) {
        let state: State = switch record.state {
        case .idle: .idle
        case .working: .working
        case .done: .done
        case .blocked: .blocked
        case .error: .error
        }
        let kind: Kind? = record.kind.map {
            switch $0 {
            case .permission: .permission
            case .question: .question
            case .auth: .auth
            }
        }
        self.init(id: record.id, state: state, kind: kind)
    }
}
