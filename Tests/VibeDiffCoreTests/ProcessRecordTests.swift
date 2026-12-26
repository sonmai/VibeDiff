import Foundation
import Testing
@testable import VibeDiffCore

struct ProcessRecordTests {
    private func start(_ path: String, _ arguments: [String]) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        try process.run()
        return process
    }

    @Test func descendantsAreFoundAtEveryDepth() async throws {
        let shell = try start("/bin/sh", ["-c", "/bin/sh -c '/bin/sleep 30 & wait' & wait"])
        let pid = shell.processIdentifier
        var found: [ProcessRecord] = []
        defer {
            for record in found { kill(record.pid, SIGKILL) }
            kill(pid, SIGKILL)
        }
        _ = await eventually {
            found = LiveProcesses.descendants(of: pid)
            return found.count == 2
        }
        try #require(found.count == 2)
        #expect(!found.contains { $0.pid == pid })

        func parent(_ child: pid_t) -> pid_t? { LiveProcesses.info(child).map { pid_t($0.pbi_ppid) } }
        let inner = found.filter { parent($0.pid) == pid }
        try #require(inner.count == 1)
        let sleep = try #require(found.first { $0.pid != inner[0].pid })
        #expect(parent(sleep.pid) == inner[0].pid)
    }

    @Test func aReusedPidIsNotTheSameProcess() throws {
        let me = try #require(ProcessRecord(getpid()))
        #expect(me.isAlive)
        let earlier = ProcessRecord(pid: me.pid, startSeconds: me.startSeconds - 1, startMicroseconds: me.startMicroseconds)
        #expect(!earlier.isAlive)
    }

    @Test func anEndedProcessIsNotAlive() async throws {
        let sleep = try start("/bin/sleep", ["30"])
        defer { kill(sleep.processIdentifier, SIGKILL) }
        let record = try #require(ProcessRecord(sleep.processIdentifier))
        kill(record.pid, SIGKILL)
        #expect(await eventually { !record.isAlive })
    }
}
