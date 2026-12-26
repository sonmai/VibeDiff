import Foundation

/// What a stand-in prints for the terminal to take as the CLI's.
public enum TerminalSignal: Sendable {
    case title(String), pasteOn, pasteOff
    case report(state: String, kind: String? = nil, id: String = "")
    case clear(id: String = "")

    var bytes: String {
        switch self {
        case .title(let title): "\u{1B}]0;\(title)\u{07}"
        case .pasteOn: "\u{1B}[?2004h"
        case .pasteOff: "\u{1B}[?2004l"
        case .report(let state, let kind, let id): Self.status([("state", state), ("kind", kind ?? ""), ("id", id)])
        case .clear(let id): Self.status([("state", "clear"), ("id", id)])
        }
    }

    private static func status(_ parts: [(String, String)]) -> String {
        "\u{1B}]7501;" + parts.filter { !$0.1.isEmpty }.map { "\($0.0)=\($0.1)" }.joined(separator: ":") + "\u{07}"
    }
}

/// As the input holds one paste. Written out here, so that tests do not take the marks from the app.
public func pasted(_ text: String) -> String { "\u{1B}[200~" + text + "\u{1B}[201~" }

/// The shell script behind the stand-ins, and what its folder holds about its runs.
public enum StandIn {
    /// A process the stand-in starts in a session of its own, so closing its terminal does not reach it.
    public enum Child: Sendable {
        case plain, ignoringHangUp

        // At most 1000 seconds, should a run be cut off before it could end the child.
        fileprivate var start: String {
            let program = switch self {
            case .plain:
                #"$SIG{HUP} = sub { open my $mark, ">", "$ARGV[0]/hungup"; close $mark; exit 0 }; $SIG{TERM} = "IGNORE"; POSIX::setsid(); sleep 1 for 1 .. 1000"#
            case .ignoringHangUp:
                #"$SIG{HUP} = $SIG{TERM} = "IGNORE"; POSIX::setsid(); exec "/bin/sleep", "1000""#
            }
            return """
            /usr/bin/perl -MPOSIX -e '\(program)' "$here" >/dev/null 2>&1 &
            echo $! > "$here/child"
            """
        }
    }

    public static func child(in folder: URL) -> pid_t? {
        let text = (try? String(contentsOf: folder.appendingPathComponent("child"), encoding: .utf8)) ?? ""
        return pid_t(text.trimmingCharacters(in: .newlines)).flatMap { $0 > 1 ? $0 : nil }
    }

    public static func wasHungUp(in folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent("hungup").path)
    }

    /// The arguments of every start in this folder, oldest first.
    public static func launches(in folder: URL) -> [[String]] {
        let text = (try? String(contentsOf: folder.appendingPathComponent("launches"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map { line in
            line.split(separator: "\u{1F}", omittingEmptySubsequences: false).dropLast().map(String.init)
        }
    }

    /// Everything typed or pasted, with the bracketed paste marks.
    public static func input(in folder: URL) -> String {
        (try? String(contentsOf: folder.appendingPathComponent("input"), encoding: .utf8)) ?? ""
    }

    /// The running stand-in prints them.
    public static func say(_ signals: [TerminalSignal], in folder: URL) {
        // Appended in place: `tail -f` would not follow a replaced file.
        guard let file = try? FileHandle(forWritingTo: folder.appendingPathComponent("say")) else { return }
        defer { try? file.close() }
        _ = try? file.seekToEnd()
        try? file.write(contentsOf: Data(signals.map(\.bytes).joined().utf8))
    }

    /// And ends with this code.
    public static func end(_ code: Int32, in folder: URL) {
        try? "\(code)".write(to: folder.appendingPathComponent("end"), atomically: true, encoding: .utf8)
    }

    static func install(_ name: String, in folder: URL, opening: String, exitCode: Int32?, atStart: String = "", child: Child? = nil) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try opening.write(to: folder.appendingPathComponent("opening"), atomically: true, encoding: .utf8)
        let script = folder.appendingPathComponent(name)
        let quoted = "'" + folder.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let rest = exitCode.map { "exit \($0)" } ?? """
        exec 3<&0
        cat <&3 >> "$here/input" &
        reader=$!
        tail -n +1 -f "$here/say" &
        printer=$!
        while [ ! -s "$here/end" ]; do sleep 0.05; done
        code=$(cat "$here/end")
        kill "$reader" "$printer" 2>/dev/null
        exit "$code"
        """
        // No echo before the first output: the app may write as soon as it sees it.
        let text = """
        #!/bin/sh
        here=\(quoted)
        stty -icanon -echo 2>/dev/null
        : > "$here/say"
        rm -f "$here/end"
        \(atStart)
        \(child?.start ?? "")
        { for argument in "$@"; do printf '%s\\037' "$argument"; done; printf '\\n'; } >> "$here/launches"
        cat "$here/opening"
        \(rest)
        """
        try text.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }
}
