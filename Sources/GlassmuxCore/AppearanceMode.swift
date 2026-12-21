import Foundation

/// The app's light/dark setting. The terminal follows it: libghostty picks
/// the light or dark half of the user's theme from the window appearance.
public enum AppearanceMode: String, CaseIterable, Codable, Sendable {
    case system
    case light
    case dark

    /// Used until the user picks something: glassmux starts dark.
    public static let `default`: AppearanceMode = .dark

    /// The one-click toggle: flip whatever is showing now. From `system`
    /// that means pinning the opposite of what the system shows.
    public func toggled(currentlyDark: Bool) -> AppearanceMode {
        currentlyDark ? .light : .dark
    }

    public var title: String {
        switch self {
        case .system: "Use System Setting"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    /// SF Symbol shown next to the mode in menus.
    public var symbolName: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }
}

/// The Linux app's saved settings, as JSON in `Paths.settings`. Every
/// field is optional, so a file from an older or newer version still loads.
public struct AppSettings: Codable, Equatable, Sendable {
    public var appearance: AppearanceMode?

    public init(appearance: AppearanceMode? = nil) {
        self.appearance = appearance
    }

    /// The saved settings; defaults when there's no file or it can't be
    /// read (a broken settings file mustn't stop the app).
    public static func load(from url: URL) -> AppSettings {
        guard let data = try? Data(contentsOf: url) else { return AppSettings() }
        return (try? JSONDecoder().decode(AppSettings.self, from: data)) ?? AppSettings()
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}
