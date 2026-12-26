import Darwin

/// A process known by its start time, so a process that later gets the same id is never taken for it.
public struct ProcessRecord: Equatable, Sendable {
    public let pid: pid_t
    let startSeconds: UInt64, startMicroseconds: UInt64

    public var isAlive: Bool {
        ProcessRecord(pid) == self
    }
}

extension ProcessRecord {
    /// nil when the process has ended.
    public init?(_ pid: pid_t) {
        guard let info = LiveProcesses.info(pid) else { return nil }
        self.init(pid: pid, info)
    }

    fileprivate init(pid: pid_t, _ info: proc_bsdinfo) {
        self.init(pid: pid, startSeconds: info.pbi_start_tvsec, startMicroseconds: info.pbi_start_tvusec)
    }
}

extension LiveProcesses {
    /// By parent links, at any depth; not `pid` itself. None for pid 1 or lower.
    public static func descendants(of pid: pid_t) -> [ProcessRecord] {
        var seen: Set<pid_t> = [pid]
        var parents = [pid]
        var found: [ProcessRecord] = []
        while let parent = parents.popLast() {
            for child in children(of: parent) where seen.insert(child).inserted {
                // Its pid can have gone to another process since it was listed.
                guard let info = info(child), info.pbi_ppid == parent else { continue }
                parents.append(child)
                found.append(ProcessRecord(pid: child, info))
            }
        }
        return found
    }

    private static func children(of pid: pid_t) -> [pid_t] {
        guard pid > 1 else { return [] }
        var pids = [pid_t](repeating: 0, count: 64)
        while true {
            // A count of pids, not bytes.
            let count = Int(proc_listchildpids(pid, &pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
            if count < pids.count { return Array(pids.prefix(max(0, count))) }
            pids = [pid_t](repeating: 0, count: pids.count * 2)
        }
    }
}
