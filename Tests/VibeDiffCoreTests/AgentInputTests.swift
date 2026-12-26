import Testing
import VibeDiffCore

struct AgentInputTests {
    @Test(arguments: [("a", "a"), ("a\n\tb", "a\n\tb"), ("a\r\nb", "a\nb"), ("a\u{1B}[201~\r1", "a[201~1"),
                      ("a\u{9B}201~\u{7F}\u{03}b", "a201~b"), ("\u{1F468}\u{200D}\u{1F469}", "\u{1F468}\u{200D}\u{1F469}")])
    func aPasteHoldsNothingThatEndsIt(text: String, kept: String) {
        // By scalar: Swift takes "\r\n" for one character.
        #expect(Array(AgentInput.paste(text).unicodeScalars) == Array("\u{1B}[200~\(kept)\u{1B}[201~".unicodeScalars))
    }
}
