/// What the app writes into a chat's input.
public enum AgentInput {
    /// One bracketed paste without control characters but line feed and tab, so nothing in it ends the paste or acts as a key.
    public static func paste(_ text: String) -> String {
        let kept = text.unicodeScalars.filter { $0.properties.generalCategory != .control || $0 == "\n" || $0 == "\t" }
        return "\u{1B}[200~" + String(String.UnicodeScalarView(kept)) + "\u{1B}[201~"
    }
}
