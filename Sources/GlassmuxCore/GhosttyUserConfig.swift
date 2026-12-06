import Foundation

/// The user's Ghostty configuration, prepared for the embedded libghostty.
///
/// libghostty-spm loads exactly the config text it's given (it never searches
/// Ghostty's default locations) and rejects the whole config on any
/// diagnostic. It also ships no themes directory, so a `theme = …` line
/// can't resolve there. So we find the user's files ourselves, pull out the
/// `theme` setting for the app to resolve through the package's theme
/// catalog, and hand libghostty the rest. See docs/ARCHITECTURE.md.
public struct GhosttyUserConfig: Equatable, Sendable {
    /// The files that were read, in load order.
    public var files: [URL]
    /// The lines handed to libghostty, each with where it came from.
    public var lines: [Line]
    /// The user's `theme` setting, if any (the last one wins, as in Ghostty).
    public var theme: ThemeSetting?

    public struct Line: Equatable, Sendable {
        public var text: String
        /// File and 1-based line number in the user's config (nil for lines
        /// glassmux added).
        public var file: URL?
        public var number: Int

        public var location: String {
            file.map { "\($0.path):\(number)" } ?? "glassmux built-in settings"
        }
    }

    /// Config text with `theme` lines removed and relative `config-file`
    /// includes made absolute (the text is loaded from a temp file).
    public var contents: String {
        lines.map(\.text).joined(separator: "\n") + "\n"
    }

    public enum ThemeSetting: Equatable, Sendable {
        case single(String)
        case lightDark(light: String, dark: String)

        /// Parse a `theme` value: `Name` or `light:Name,dark:Name`.
        public init?(parsing raw: String) {
            let value = GhosttyUserConfig.unquote(raw)
            guard !value.isEmpty else { return nil }
            var light: String?
            var dark: String?
            for part in value.split(separator: ",") {
                let piece = part.trimmingCharacters(in: .whitespaces)
                if piece.hasPrefix("light:") {
                    light = String(piece.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                } else if piece.hasPrefix("dark:") {
                    dark = String(piece.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                }
            }
            if light != nil || dark != nil {
                // Ghostty requires both; fall back to whichever was given.
                self = .lightDark(light: light ?? dark!, dark: dark ?? light!)
            } else {
                self = .single(value)
            }
        }
    }

    /// Ghostty's config locations, in the order Ghostty loads them (later
    /// files override earlier ones). Both the current `config.ghostty` name
    /// and the legacy `config` are accepted.
    public static func candidateFiles(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        let xdg =
            environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".config")
        let appSupport = home.appendingPathComponent("Library/Application Support/com.mitchellh.ghostty")
        return [xdg.appendingPathComponent("ghostty"), appSupport].flatMap { dir in
            ["config.ghostty", "config"].map { dir.appendingPathComponent($0) }
        }
    }

    /// Read whichever candidate files exist.
    public static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> GhosttyUserConfig {
        let files = candidateFiles(environment: environment, home: home).compactMap { url -> (URL, String)? in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return (url, text)
        }
        return compose(files)
    }

    /// Combine config files (pure; `load` does the I/O).
    public static func compose(_ files: [(url: URL, text: String)]) -> GhosttyUserConfig {
        var theme: ThemeSetting?
        var out: [Line] = []
        for (url, text) in files {
            out.append(Line(text: "# from \(url.path)", file: nil, number: 0))
            for (index, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let line = String(raw)
                var kept = line
                if let (key, value) = keyValue(line) {
                    switch key {
                    case "theme":
                        theme = ThemeSetting(parsing: value)
                        continue
                    case "config-file":
                        kept = "config-file = \(absoluteInclude(value, relativeTo: url))"
                    default:
                        break
                    }
                }
                out.append(Line(text: kept, file: url, number: index + 1))
            }
        }
        out.append(Line(text: "# glassmux: keys the app handles itself", file: nil, number: 0))
        for trigger in reservedKeys {
            out.append(Line(text: "keybind = \(trigger)=unbind", file: nil, number: 0))
        }
        return GhosttyUserConfig(files: files.map(\.url), lines: out, theme: theme)
    }

    /// Shortcuts glassmux owns. Ghostty binds them by default to actions
    /// libghostty-spm doesn't implement (`toggle_fullscreen`, `quit`,
    /// `close_surface` …), and the terminal view swallows any bound key
    /// before the menu bar sees it. Unbinding hands them back to AppKit.
    /// These lines come after the user's, so they win. Every menu shortcut
    /// must be listed here.
    public static let reservedKeys: [String] = {
        let arrows = ["arrow_left", "arrow_right", "arrow_up", "arrow_down"]
        let digits = (1...9).map { "digit_\($0)" }
        return [
            "super+ctrl+f",  // Enter Full Screen
            "super+q",  // Quit
            "super+w",  // Close Pane
            "super+shift+w",  // Close Workspace
            "super+ctrl+w",  // Close Window
            "super+t",  // New Workspace
            "super+shift+a",  // New Agent
            "super+shift+u",  // Jump to Agent Needing You
            "super+b",  // Toggle Sidebar
            "super+alt+i",  // Toggle Trace Inspector
            "super+d",  // Split Right
            "super+shift+d",  // Split Down
            "super+shift+b",  // Open Browser
            "super+l",  // Focus Address Bar
            "super+f",  // Find…
            "super+g",  // Find Next
            "super+shift+g",  // Find Previous
            "super+e",  // Use Selection for Find
            "super+shift+enter",  // Zoom Pane
            "super+ctrl+equal",  // Equalize Panes
            "super+shift+bracket_left",  // Previous Workspace
            "super+shift+bracket_right",  // Next Workspace
            "alt+space",  // Push to Talk (held; a key monitor takes it before the terminal)
        ]
            + digits.map { "super+\($0)" }  // Select Workspace N
            + digits.map { "super+ctrl+\($0)" }  // Focus Pane N
            + arrows.map { "super+alt+\($0)" }  // Focus Pane <dir>
            + arrows.map { "super+alt+shift+\($0)" }  // Swap Pane <dir>
            + arrows.map { "super+ctrl+\($0)" }  // Resize Pane <dir>
    }()

    /// A problem libghostty reported, mapped back to the user's file.
    public struct Diagnostic: Equatable, Sendable {
        /// Index into `lines`, when the diagnostic named one of our lines.
        public var lineIndex: Int?
        public var message: String
    }

    /// Parse libghostty-spm's `lastConfigurationIssue`, which looks like
    /// `ghostty config diagnostics: <path>:<line>:<key>: <msg> | …`, where
    /// `<path>` is the temp file our `contents` were written to.
    public func diagnostics(from issue: String) -> [Diagnostic] {
        let prefix = "ghostty config diagnostics: "
        guard issue.hasPrefix(prefix) else { return [Diagnostic(lineIndex: nil, message: issue)] }
        return issue.dropFirst(prefix.count).components(separatedBy: " | ").map { entry in
            // The temp path has no colons; split off "<path>:<line>:".
            let parts = entry.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, let number = Int(parts[1]), number >= 1, number <= lines.count else {
                return Diagnostic(lineIndex: nil, message: entry)
            }
            let line = lines[number - 1]
            let rest = parts[2].trimmingCharacters(in: .whitespaces)
            return Diagnostic(lineIndex: number - 1, message: "\(line.location): \(rest)")
        }
    }

    /// The same config without the given lines (the ones libghostty rejected).
    public func removingLines(at indices: Set<Int>) -> GhosttyUserConfig {
        var copy = self
        copy.lines = lines.enumerated().filter { !indices.contains($0.offset) }.map(\.element)
        return copy
    }

    /// `key = value` → (key, value); nil for comments, blanks and junk.
    static func keyValue(_ line: String) -> (String, String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), let eq = trimmed.firstIndex(of: "=") else {
            return nil
        }
        let key = trimmed[..<eq].trimmingCharacters(in: .whitespaces)
        let value = trimmed[trimmed.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        return (key, value)
    }

    /// Ghostty resolves a relative include against the including file's
    /// directory; our text is loaded from elsewhere, so pin it. A leading
    /// `?` marks the include optional and is kept.
    static func absoluteInclude(_ raw: String, relativeTo file: URL) -> String {
        // Ghostty writes the optional marker outside the quotes: ?"path".
        var value = raw.trimmingCharacters(in: .whitespaces)
        let optional = value.hasPrefix("?")
        if optional { value.removeFirst() }
        value = unquote(value)
        if value.hasPrefix("~/") {
            value = FileManager.default.homeDirectoryForCurrentUser.path + value.dropFirst(1)
        } else if !value.hasPrefix("/") {
            value = file.deletingLastPathComponent().appendingPathComponent(value).standardizedFileURL.path
        }
        return "\(optional ? "?" : "")\"\(value)\""
    }

    static func unquote(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespaces)
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
            return String(value.dropFirst().dropLast())
        }
        return value
    }
}
