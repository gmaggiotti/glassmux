import Foundation

/// An error whose message tells the user what to do next.
public struct GlassmuxError: LocalizedError, Equatable, CustomStringConvertible, Sendable {
    public let message: String
    /// A stable reason scripts can check (`Response.code`), like `stale_ref`.
    public let code: String?

    public init(_ message: String, code: String? = nil) {
        self.message = message
        self.code = code
    }

    public var errorDescription: String? { message }
    public var description: String { message }
}

/// Where glassmux keeps its state on disk.
///
/// The environment is injectable so tests (and agents verifying changes)
/// never touch the user's real `~/.glassmux`.
public struct Paths: Sendable {
    /// Root directory for glassmux state. Override with `GLASSMUX_HOME`.
    public let home: URL
    public let socket: URL

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        let home: URL
        if let custom = environment["GLASSMUX_HOME"], !custom.isEmpty {
            home = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            home = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".glassmux", isDirectory: true)
        }
        self.home = home
        if let custom = environment["GLASSMUX_SOCKET"], !custom.isEmpty {
            socket = URL(fileURLWithPath: custom)
        } else {
            socket = home.appendingPathComponent("glassmux.sock")
        }
    }

    public var database: URL { home.appendingPathComponent("state.db") }
    public var session: URL { home.appendingPathComponent("session.json") }
    /// Optional price overrides for the trace inspector's cost estimates.
    public var pricing: URL { home.appendingPathComponent("pricing.json") }

    /// Worktrees live under `<home>/worktrees/<repo-name>/<workspace>`.
    public var worktrees: URL { home.appendingPathComponent("worktrees", isDirectory: true) }
}
