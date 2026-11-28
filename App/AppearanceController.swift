import AppKit
import GlassmuxCore

/// Applies and remembers the app's light/dark choice. Terminals follow the
/// window appearance, so setting `NSApp.appearance` is all it takes.
@MainActor
final class AppearanceController: NSObject {
    static let shared = AppearanceController()
    private static let defaultsKey = "appearance"

    private(set) var mode: AppearanceMode

    override private init() {
        mode = UserDefaults.standard.string(forKey: Self.defaultsKey).flatMap(AppearanceMode.init) ?? .default
        super.init()
    }

    func apply() {
        switch mode {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    func set(_ mode: AppearanceMode) {
        self.mode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.defaultsKey)
        apply()
    }

    var isDark: Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    // MARK: - Actions (menu items and the toolbar button target these)

    @objc func toggleAppearance(_: Any?) {
        set(mode.toggled(currentlyDark: isDark))
    }

    @objc func chooseAppearance(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = AppearanceMode(rawValue: raw) else { return }
        set(mode)
    }
}

extension AppearanceController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(chooseAppearance(_:)) {
            item.state = (item.representedObject as? String) == mode.rawValue ? .on : .off
        }
        return true
    }
}
