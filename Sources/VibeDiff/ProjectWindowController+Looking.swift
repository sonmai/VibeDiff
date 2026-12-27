import AppKit

extension ProjectWindowController {
    /// Says what looking at a chat takes, and tells the chats when the answer may have changed.
    func setUpLooking() {
        rightPane.isShownLookedAt = { [weak self] in
            guard let self else { return false }
            return isAppActive() && isWindowKey() && !finder.isOpen && !searchPanel.isOpen && !split.sideItem.isCollapsed
        }
        for panel in [finder, searchPanel] as [FloatingPanel] {
            panel.onOpenOrClose = { [weak self] in self?.rightPane.lookingMayHaveChanged() }
        }
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            lookingObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.rightPane.lookingMayHaveChanged() }
            })
        }
    }
}
