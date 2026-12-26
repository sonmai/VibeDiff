import AppKit
import VibeDiffCore

extension AgentKind {
    /// One image for each kind: `TabBar.Item` compares images by identity.
    var icon: NSImage? { Self.icons[self] }

    private static let icons = Dictionary(uniqueKeysWithValues: allCases.compactMap { kind in
        NSImage(systemSymbolName: kind.symbolName, accessibilityDescription: nil).map { (kind, $0) }
    })

    private var symbolName: String {
        switch self {
        case .claude: "asterisk"
        case .codex: "chevron.left.forwardslash.chevron.right"
        }
    }
}
