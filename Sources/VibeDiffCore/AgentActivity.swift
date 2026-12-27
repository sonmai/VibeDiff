/// What a program says of itself, or of a part of it, through OSC 7501, without its words.
public struct AgentReport: Equatable, Sendable {
    public enum State: Sendable { case idle, working, done, blocked, error }
    public enum Kind: Sendable { case permission, question, auth }
    /// Empty for the program itself, its root record.
    public let id: String
    public let state: State
    public let kind: Kind?

    public init(id: String = "", state: State, kind: Kind? = nil) {
        self.id = id
        self.state = state
        self.kind = kind
    }
}

public enum AgentActivity: Equatable, Sendable {
    public enum Wait: Equatable, Sendable { case approval, question, signIn, finished }
    public enum Run: Sendable { case notStarted, running, ended }
    case none, idle, working, waiting(Wait), failed

    /// `reports`: all there are, the newest last. `title`: as the program sent it.
    public init(of kind: AgentKind, _ run: Run, reports: [AgentReport], title: String, isFinishedTurnSeen: Bool) {
        switch run {
        case .notStarted: self = .none
        case .ended: self = .failed
        case .running:
            if let prompt = reports.last(where: { $0.state == .blocked }) {
                self = switch prompt.kind {
                case .permission, nil: .waiting(.approval)
                case .question: .waiting(.question)
                case .auth: .waiting(.signIn)
                }
            } else if kind.asksQuestion(inTitle: title) {
                self = .waiting(.question)
            } else {
                self = switch reports.last(where: { $0.id.isEmpty })?.state {
                case .idle: .idle
                case .working: .working
                case .done: isFinishedTurnSeen ? .idle : .waiting(.finished)
                case .error: .failed
                // A blocked report was taken above.
                case .blocked, nil: .none
                }
            }
        }
    }
}
