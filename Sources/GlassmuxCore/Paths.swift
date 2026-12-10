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

/// Where glassmux keeps its files on disk.
///
/// On macOS everything lives in `~/.glassmux`. On Linux the files follow the
/// XDG Base Directory spec. `GLASSMUX_HOME` puts everything in one directory
/// on either platform, and `GLASSMUX_SOCKET` moves the socket.
///
/// The environment is injectable so tests (and agents verifying changes)
/// never touch the user's real files.
public struct Paths: Sendable {
    public enum Layout: Sendable {
        /// Everything in one directory: `~/.glassmux`.
        case singleDirectory
        /// State, config and data in their XDG directories (Linux).
        case xdg

        public static var current: Layout {
            #if os(Linux)
                .xdg
            #else
                .singleDirectory
            #endif
        }
    }

    /// Holds `state.db` and `session.json`.
    public let stateDirectory: URL
    public let socket: URL
    public let database: URL
    public let session: URL
    /// Optional price overrides for the trace inspector's cost estimates.
    public let pricing: URL
    /// glassmux's own config: `keybind` lines (Keybindings).
    public let config: URL
    /// The Linux app's settings (the macOS app uses UserDefaults).
    public let settings: URL
    /// Worktrees live under `<worktrees>/<repo-name>/<workspace>`.
    public let worktrees: URL

    public init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        layout: Layout = .current
    ) {
        func value(_ name: String) -> String? {
            environment[name].flatMap { $0.isEmpty ? nil : $0 }
        }
        // The spec says relative paths in XDG variables are invalid and must
        // be ignored.
        func xdg(_ name: String, default relative: String) -> URL {
            let base =
                value(name).flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
                ?? homeDirectory.appendingPathComponent(relative, isDirectory: true)
            return base.appendingPathComponent("glassmux", isDirectory: true)
        }

        let state: URL
        let config: URL
        let data: URL
        var runtime: URL?
        if let custom = value("GLASSMUX_HOME") {
            state = URL(fileURLWithPath: custom, isDirectory: true)
            (config, data) = (state, state)
        } else {
            switch layout {
            case .singleDirectory:
                state = homeDirectory.appendingPathComponent(".glassmux", isDirectory: true)
                (config, data) = (state, state)
            case .xdg:
                state = xdg("XDG_STATE_HOME", default: ".local/state")
                config = xdg("XDG_CONFIG_HOME", default: ".config")
                data = xdg("XDG_DATA_HOME", default: ".local/share")
                runtime = value("XDG_RUNTIME_DIR").flatMap {
                    $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil
                }
            }
        }

        stateDirectory = state
        database = state.appendingPathComponent("state.db")
        session = state.appendingPathComponent("session.json")
        pricing = config.appendingPathComponent("pricing.json")
        settings = config.appendingPathComponent("settings.json")
        self.config = config.appendingPathComponent("config")
        worktrees = data.appendingPathComponent("worktrees", isDirectory: true)
        if let custom = value("GLASSMUX_SOCKET") {
            socket = URL(fileURLWithPath: custom)
        } else {
            socket = (runtime ?? state).appendingPathComponent("glassmux.sock")
        }
    }
}
