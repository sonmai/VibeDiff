import AppKit
import VibeDiffCore

/// The right pane: a tab per chat, with the account at their right, each a CLI in its own terminal window, which starts when the tab is first shown in an open pane.
final class RightPaneViewController: NSViewController {
    /// A Claude chat gets the project's account.
    private let makeChat: (AgentKind) -> ClaudeTab
    private let lastKind: () -> AgentKind
    /// Not told of the chats that the pane makes by itself.
    var onOpenedByUser: (AgentKind) -> Void = { _ in }
    private(set) var chats: [ClaudeTab] = []
    private(set) var current: ClaudeTab
    /// A chat came, went or does something else.
    var onChange: () -> Void = {}
    /// Whether the user looks at the chat that is shown.
    var isShownLookedAt: () -> Bool = { false }
    /// Of the shown chat.
    let accountButton = HeaderButton(icon: .letters, label: "Claude account", fontSize: 13, weight: .medium, inset: 5)
    private(set) lazy var bar = TabBar(addTitle: "New Chat", label: "Chats", trailing: accountButton)
    private let container = NSView()
    /// Set by the first start, so layout during the window's setup starts nothing.
    private var starts = false

    init(lastKind: @escaping () -> AgentKind, makeChat: @escaping (AgentKind) -> ClaudeTab) {
        self.lastKind = lastKind
        self.makeChat = makeChat
        current = makeChat(lastKind())
        super.init(nibName: nil, bundle: nil)
        add(current)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func add(_ chat: ClaudeTab, at index: Int? = nil) {
        chats.insert(chat, at: index ?? chats.count)
        chat.onChange = { [weak self] in self?.showTabs() }
        chat.isLookedAt = { [weak self, weak chat] in
            guard let self, let chat else { return false }
            return chat === current && isShownLookedAt()
        }
    }

    override func loadView() {
        let root = NSView()
        bar.onAdd = { [weak self] in self?.newChat() }
        bar.addButton.menu = MenuAction.menu(AgentKind.allCases.map { kind in
            MenuAction(kind.newChatTitle) { [weak self] in self?.newChat(kind) }
        })
        bar.onChoose = { [weak self] id in
            guard let self, let chat = chats.first(where: { ObjectIdentifier($0) == id }) else { return }
            show(chat)
            focus()
        }
        bar.onClose = { [weak self] id in
            if let self, let chat = chats.first(where: { ObjectIdentifier($0) == id }) { close(chat) }
        }
        bar.onCloseOthers = { [weak self] id in
            guard let self, let chat = chats.first(where: { ObjectIdentifier($0) == id }) else { return }
            for other in chats where other !== chat { close(other) }
            show(chat)
        }
        for view in [bar, container] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            container.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            container.topAnchor.constraint(equalTo: bar.bottomAnchor),
            container.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        showTabs()
        showOnly(current, in: container)
    }

    // MARK: Tabs

    /// A new chat next to the others, with the keyboard; or one that continues the project's last conversation.
    @discardableResult
    func newChat(_ kind: AgentKind? = nil, continuingLast: Bool = false) -> ClaudeTab {
        let kind = kind ?? lastKind()
        onOpenedByUser(kind)
        let chat = makeChat(kind)
        add(chat)
        if continuingLast { chat.continueLast() }
        show(chat)
        focus()
        return chat
    }

    /// Behind a hidden pane: the tab that never started becomes one of this kind.
    func reuseShown(as kind: AgentKind) {
        onOpenedByUser(kind)
        let old = current
        guard old.kind != kind, let index = chats.firstIndex(where: { $0 === old }) else { return }
        discard(old)
        add(makeChat(kind), at: index)
        show(chats[index])
    }

    /// In the shown chat while it has not started, else in a new tab.
    func continueLast() {
        if !current.hasStarted { current.continueLast() } else { newChat(current.kind, continuingLast: true) }
    }

    func show(_ chat: ClaudeTab) {
        current = chat
        if isViewLoaded { showOnly(chat, in: container) }
        showTabs()
        lookingMayHaveChanged()
        if starts { startShown() }
    }

    func step(_ offset: Int) {
        guard chats.count > 1, let index = chats.firstIndex(where: { $0 === current }) else { return }
        show(chats[(index + offset + chats.count) % chats.count])
        focus()
    }

    /// False when there is only one, not started: a new one would take its place.
    func closeShown() -> Bool {
        if chats.count == 1, !current.hasStarted { return false }
        close(current)
        return true
    }

    /// The neighbour takes its place; the last one is replaced by a new chat of its kind. The CLI keeps the conversation for `/resume`.
    private func close(_ chat: ClaudeTab) {
        guard let index = chats.firstIndex(where: { $0 === chat }) else { return }
        let hadFocus = hasFocus
        discard(chat)
        if chats.isEmpty { add(makeChat(chat.kind)) }
        if current === chat { show(chats[min(index, chats.count - 1)]) } else { showTabs() }
        if hadFocus { focus() }
    }

    /// The caller shows another tab if this one was shown.
    private func discard(_ chat: ClaudeTab) {
        chats.removeAll { $0 === chat }
        chat.onChange = nil
        ProcessTeardown.finishLater(chat.shutdown())
        drop(chat)
    }

    /// Claude chats that have not started change to the project's account; a running one keeps its own.
    func updateAccounts(_ all: [ClaudeAccount], project: ClaudeAccount?) {
        for chat in chats {
            if let renamed = all.first(where: { $0.id == chat.account?.id }) { chat.account = renamed }
            if chat.kind == .claude, !chat.hasStarted { chat.account = project }
        }
        showTabs()
    }

    private func title(_ chat: ClaudeTab) -> String {
        let words = chat.conversationTitle.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !words.isEmpty, !chat.kind.isStartupPlaceholder(words) else { return chat.kind.newChatTitle }
        return words.count > 40 ? words.prefix(40) + "\u{2026}" : words
    }

    private func showTabs() {
        guard isViewLoaded else { return }
        onChange()
        bar.show(chats.map { chat in
            .init(id: ObjectIdentifier(chat), title: title(chat), status: chat.activity.status,
                  icon: chat.kind.icon, kind: chat.kind.displayName)
        }, shown: ObjectIdentifier(current))
    }

    func lookingMayHaveChanged() { chats.forEach { $0.lookingMayHaveChanged() } }

    func focus() { current.focus() }
    var hasFocus: Bool { current.hasFocus }

    /// Starts the shown chat once the pane is open.
    func startShown() {
        starts = true
        if isViewLoaded, view.window != nil, !view.isHiddenOrHasHiddenAncestor { current.startIfNeeded() }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // Most of a narrow pane is for the tabs.
        accountButton.widestName = min(150, view.bounds.width * 0.3)
        if starts { startShown() }
    }

    /// Hangs up every chat.
    func shutdown() -> [ProcessTeardown] { chats.flatMap { $0.shutdown() } }
}
