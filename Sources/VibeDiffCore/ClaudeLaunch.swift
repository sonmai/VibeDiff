import Foundation

public enum ClaudeLaunchError: Error, Equatable, Sendable { case notFound }

/// Everything needed to start a chat's program in its own terminal window, in one folder.
public struct ClaudeLaunch: Equatable, Sendable {
    public enum Session: Equatable, Sendable {
        case new, continueLast

        /// Without a ready start there is no conversation of this chat yet, and the last one in the folder is another.
        public func startingAgain(anyStartWasReady: Bool) -> Session {
            anyStartWasReady ? .continueLast : self
        }
    }
    public typealias Launcher = @MainActor (AgentKind, ClaudeLaunch.Session) async -> Result<ClaudeLaunch, ClaudeLaunchError>

    public let kind: AgentKind
    public let executable: URL, folder: URL, environment: [String: String]
    public var session: Session

    public var arguments: [String] { kind.arguments(for: session) }

    /// Login environment (cached per app run, loaded again after a .notFound), repository root from GitClient, else folder,
    /// and the user default under the kind's pathOverrideKey.
    public static func live(folder: URL) -> Launcher {
        { kind, session in
            let root = (try? await GitClient.open(folder))?.layout.root ?? folder
            let environment = await LoginEnvironmentCache.environment()
            let result = ClaudeLaunch.prepare(kind, folder: root, session: session, environment: environment,
                                              executablePath: UserDefaults.standard.string(forKey: kind.pathOverrideKey))
            if case .failure(.notFound) = result { LoginEnvironmentCache.forget() }
            return result
        }
    }

    public var configDirectory: URL {
        if let directory = environment["CLAUDE_CONFIG_DIR"], !directory.isEmpty {
            return URL(fileURLWithPath: directory, isDirectory: true)
        }
        let home = environment["HOME"] ?? NSHomeDirectory()
        return URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent(".claude", isDirectory: true)
    }

    /// environment: the login environment, passed on unchanged.
    /// executablePath: the user default under the kind's pathOverrideKey; when set it is used instead of a PATH lookup, and must be executable.
    public static func prepare(_ kind: AgentKind, folder: URL, session: Session, environment: [String: String],
                               executablePath: String? = nil) -> Result<ClaudeLaunch, ClaudeLaunchError> {
        let executable: URL?
        if var executablePath, !executablePath.isEmpty {
            if executablePath == "~" || executablePath.hasPrefix("~/") {
                executablePath = (environment["HOME"] ?? NSHomeDirectory()) + executablePath.dropFirst()
            }
            executable = LoginEnvironment.isExecutableFile(executablePath) ? URL(fileURLWithPath: executablePath) : nil
        } else {
            executable = LoginEnvironment.executable(named: kind.executableName, path: environment["PATH"])
        }
        guard let executable else { return .failure(.notFound) }
        return .success(ClaudeLaunch(kind: kind, executable: executable, folder: folder, environment: environment, session: session))
    }
}
