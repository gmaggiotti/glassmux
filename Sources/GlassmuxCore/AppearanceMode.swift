/// The app's light/dark setting. The terminal follows it: libghostty picks
/// the light or dark half of the user's theme from the window appearance.
public enum AppearanceMode: String, CaseIterable, Sendable {
    case system
    case light
    case dark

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
