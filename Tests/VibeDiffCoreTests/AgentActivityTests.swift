import Testing
@testable import VibeDiffCore

struct AgentActivityTests {
    private func activity(_ reports: [AgentReport], title: String = "", of kind: AgentKind = .claude, seen: Bool = false) -> AgentActivity {
        AgentActivity(of: kind, .running, reports: reports, title: title, isFinishedTurnSeen: seen)
    }

    @Test func onlyARunningProgramIsJudgedByItsReports() {
        let reports = [AgentReport(state: .working)]
        #expect(AgentActivity(of: .claude, .notStarted, reports: reports, title: "", isFinishedTurnSeen: false) == .none)
        #expect(AgentActivity(of: .claude, .ended, reports: reports, title: "", isFinishedTurnSeen: false) == .failed)
    }

    @Test(arguments: [(.permission, .approval), (.question, .question), (.auth, .signIn), (nil, .approval)] as [(AgentReport.Kind?, AgentActivity.Wait)])
    func aBlockedProgramWaitsForWhatItNames(kind: AgentReport.Kind?, wait: AgentActivity.Wait) {
        #expect(activity([.init(state: .blocked, kind: kind)]) == .waiting(wait))
    }

    @Test func anyBlockedPartCountsAndTheNewestGivesTheReason() {
        #expect(activity([.init(id: "startup/trust", state: .blocked, kind: .permission)]) == .waiting(.approval))
        #expect(activity([.init(id: "a", state: .blocked, kind: .permission), .init(id: "b", state: .blocked, kind: .question), .init(state: .working)]) == .waiting(.question))
        #expect(activity([.init(state: .done), .init(id: "a", state: .blocked)], seen: true) == .waiting(.approval))
    }

    @Test(arguments: [("[ ! ] Action Required | Fix the coupon | shop", true), ("[ . ] Action Required | shop", true),
                      ("\u{280B} Fix the coupon | shop", false), ("Explain [ ! ] Action Required | shop", false)])
    func codexAsksInItsTitle(title: String, asks: Bool) {
        let working = [AgentReport(state: .working)]
        #expect(activity(working, title: title, of: .codex) == (asks ? .waiting(.question) : .working))
        #expect(activity(working, title: title, of: .claude) == .working)
    }

    @Test func aReportOfAPromptWinsOverTheTitleAndTheTitleNeedsNoReport() {
        let title = "[ ! ] Action Required | shop"
        #expect(activity([.init(state: .blocked, kind: .permission)], title: title, of: .codex) == .waiting(.approval))
        #expect(activity([], title: title, of: .codex) == .waiting(.question))
    }

    @Test func otherwiseTheProgramItselfDecides() {
        #expect(activity([.init(state: .working)]) == .working)
        #expect(activity([.init(state: .idle)]) == .idle)
        #expect(activity([.init(state: .error)]) == .failed)
        #expect(activity([.init(state: .done)]) == .waiting(.finished))
        #expect(activity([.init(state: .done)], seen: true) == .idle)
        #expect(activity([.init(state: .idle), .init(id: "agent", state: .working)]) == .idle)
        #expect(activity([.init(id: "agent", state: .done)]) == .none)
        #expect(activity([]) == .none)
    }
}
