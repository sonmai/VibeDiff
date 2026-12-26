import Testing
import VibeDiffCore

struct AgentInputTests {
    @Test(arguments: [("a", "a"), ("a\n\tb", "a\n\tb"), ("a\r\nb", "a\nb"), ("a\u{1B}[201~\r1", "a[201~1"),
                      ("a\u{9B}201~\u{7F}\u{03}b", "a201~b"), ("\u{1F468}\u{200D}\u{1F469}", "\u{1F468}\u{200D}\u{1F469}")])
    func aPasteHoldsNothingThatEndsIt(text: String, kept: String) {
        // By scalar: Swift takes "\r\n" for one character.
        #expect(Array(AgentInput.paste(text).unicodeScalars) == Array("\u{1B}[200~\(kept)\u{1B}[201~".unicodeScalars))
    }

    @Test(arguments: [(true, false, true, true), (false, false, true, false), (true, true, true, false), (true, false, false, false)])
    func aProgramIsReadyWhenNothingKeepsItFromAPaste(isRunning: Bool, isBlocked: Bool, takesPastes: Bool, isReady: Bool) {
        #expect(AgentInput.isReady(isRunning: isRunning, isBlocked: isBlocked, takesPastes: takesPastes) == isReady)
    }

    @Test(arguments: [(false, true, true, AgentInput.Send.queue), (true, true, true, .write), (true, false, true, .refuse), (true, true, false, .refuse)])
    func aSendWaitsUntilAProgramIsReadyAndIsRefusedWhenItNoLongerIs(hasBeenReady: Bool, isRunning: Bool, takesPastes: Bool, send: AgentInput.Send) {
        #expect(AgentInput.send(hasBeenReady: hasBeenReady, isRunning: isRunning, takesPastes: takesPastes) == send)
    }
}
