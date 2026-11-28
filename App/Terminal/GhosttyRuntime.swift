import Foundation
import GhosttyTerminal
import GhosttyTheme
import GlassmuxCore

/// The one libghostty app instance, configured from the user's Ghostty config.
@MainActor
struct GhosttyRuntime {
    let controller: TerminalController
    /// Why the user's config (or theme) couldn't be applied, if it couldn't.
    let configIssue: String?

    static func make(config: GhosttyUserConfig = .load()) -> GhosttyRuntime {
        var issues: [String] = []
        let theme = resolveTheme(config.theme, issues: &issues)
        // An empty TerminalTheme matters: the package's default theme would
        // otherwise be layered over the user's colors.
        let controller = TerminalController(configSource: .generated(config.contents), theme: theme)
        if let issue = controller.lastConfigurationIssue {
            // libghostty rejects the whole config on any diagnostic, where
            // Ghostty itself would skip just the bad lines (often keys from a
            // newer Ghostty than the pinned library). Do what Ghostty does.
            let diagnostics = config.diagnostics(from: issue)
            let bad = Set(diagnostics.compactMap(\.lineIndex))
            let messages = diagnostics.map { "• \($0.message)" }.joined(separator: "\n")
            if !bad.isEmpty, controller.updateConfigSource(.generated(config.removingLines(at: bad).contents)) {
                issues.append("These Ghostty config lines were skipped:\n\(messages)")
            } else {
                issues.append("Your Ghostty config was not applied:\n\(messages)")
            }
        }
        let files = config.files.map(\.path).joined(separator: ", ")
        NSLog("glassmux: ghostty config files: [%@], theme: %@", files, String(describing: config.theme))
        return GhosttyRuntime(
            controller: controller, configIssue: issues.isEmpty ? nil : issues.joined(separator: "\n\n"))
    }

    /// Light half used when the user's config sets no theme.
    static let defaultLightTheme = "GitHub Light Default"

    /// Ghostty themes come from the same iTerm2-Color-Schemes set as the
    /// package's catalog, so names resolve there.
    static func resolveTheme(_ setting: GhosttyUserConfig.ThemeSetting?, issues: inout [String]) -> TerminalTheme {
        func lookup(_ name: String) -> TerminalConfiguration? {
            guard let theme = GhosttyThemeCatalog.theme(named: name) else {
                issues.append("Ghostty theme \"\(name)\" isn't in glassmux's theme catalog; using default colors.")
                return nil
            }
            return theme.toTerminalConfiguration()
        }
        switch setting {
        case nil:
            // No theme configured: Ghostty's default colors are dark-only, so
            // the terminal would ignore light mode. Keep them for dark and
            // supply a light theme, so the terminal follows the window.
            return TerminalTheme(
                light: lookup(defaultLightTheme) ?? TerminalConfiguration(),
                dark: TerminalConfiguration())
        case let .single(name):
            let config = lookup(name) ?? TerminalConfiguration()
            return TerminalTheme(light: config, dark: config)
        case let .lightDark(light, dark):
            return TerminalTheme(
                light: lookup(light) ?? TerminalConfiguration(),
                dark: lookup(dark) ?? TerminalConfiguration())
        }
    }
}
