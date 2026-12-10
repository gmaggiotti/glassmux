import CGtk
import CLibghostty
import GlassmuxCore

/// Light or dark: the desktop's preference (System, the default on Linux),
/// or the user's pick from the menu, saved in `settings.json`. A Ghostty
/// theme like `light:A,dark:B` follows it.
@MainActor
final class Appearance {
    static let shared = Appearance()

    private(set) var colorScheme = GHOSTTY_COLOR_SCHEME_LIGHT
    /// Called when the scheme in effect changes.
    var onChange: ((ghostty_color_scheme_e) -> Void)?
    /// Called when the mode changes (menus show it).
    var onModeChange: ((AppearanceMode) -> Void)?

    private let paths = Paths()
    /// On Linux the desktop has a real light/dark preference, so glassmux
    /// follows it until told otherwise (macOS starts dark).
    private(set) var mode = AppearanceMode.system
    /// What the desktop prefers, whatever the mode.
    private var desktopScheme = GHOSTTY_COLOR_SCHEME_LIGHT

    var isDark: Bool { colorScheme == GHOSTTY_COLOR_SCHEME_DARK }

    func set(_ mode: AppearanceMode) {
        guard mode != self.mode else { return }
        self.mode = mode
        var settings = AppSettings.load(from: paths.settings)
        settings.appearance = mode
        do {
            try settings.save(to: paths.settings)
        } catch {
            log("couldn't save settings: \(error)")
        }
        onModeChange?(mode)
        update()
    }

    /// The header bar's button: flip what's showing now.
    func toggle() {
        set(mode.toggled(currentlyDark: isDark))
    }

    private func update() {
        let scheme: ghostty_color_scheme_e =
            switch mode {
            case .system: desktopScheme
            case .light: GHOSTTY_COLOR_SCHEME_LIGHT
            case .dark: GHOSTTY_COLOR_SCHEME_DARK
            }
        if let settings = gtk_settings_get_default() { Self.applyToTheme(scheme, settings) }
        guard scheme != colorScheme else { return }
        colorScheme = scheme
        log("color scheme: \(isDark ? "dark" : "light")")
        onChange?(scheme)
    }

    /// GTK 4.20 reads the desktop's color-scheme setting into
    /// `gtk-interface-color-scheme`. Older GTK only has the app-level
    /// `gtk-application-prefer-dark-theme`.
    private static let schemeProperty = "gtk-interface-color-scheme"
    private static let preferDarkProperty = "gtk-application-prefer-dark-theme"

    func start() {
        mode = AppSettings.load(from: paths.settings).appearance ?? .system
        guard let settings = gtk_settings_get_default() else { return }
        desktopScheme = Self.read(settings)
        colorScheme =
            desktopScheme == GHOSTTY_COLOR_SCHEME_DARK ? GHOSTTY_COLOR_SCHEME_LIGHT : GHOSTTY_COLOR_SCHEME_DARK
        update()  // sets colorScheme and the theme
        typealias NotifyHandler = @convention(c) (gpointer?, gpointer?, gpointer?) -> Void
        let changed: NotifyHandler = { _, _, _ in
            MainActor.assumeIsolated {
                let appearance = Appearance.shared
                guard let settings = gtk_settings_get_default() else { return }
                appearance.desktopScheme = Appearance.read(settings)
                appearance.update()
            }
        }
        // Before GTK 4.20 the desktop's preference arrives as
        // gtk-application-prefer-dark-theme, which we also write: there a
        // pick of Light or Dark sticks until System is chosen again.
        connectSignal(UnsafeMutableRawPointer(settings), "notify::\(Self.schemeProperty)", changed, data: nil)
        if !Self.hasProperty(settings, Self.schemeProperty) {
            connectSignal(UnsafeMutableRawPointer(settings), "notify::\(Self.preferDarkProperty)", changed, data: nil)
        }
    }

    private static func hasProperty(_ settings: OpaquePointer, _ name: String) -> Bool {
        let object = UnsafeMutablePointer<GObject>(settings)
        let objectClass = UnsafeMutableRawPointer(object.pointee.g_type_instance.g_class!)
            .assumingMemoryBound(to: GObjectClass.self)
        return g_object_class_find_property(objectClass, name) != nil
    }

    /// Plain GTK reports the desktop's scheme but keeps its own theme
    /// light until the app asks for dark (libadwaita apps get this done for
    /// them). Asking also overrides a stale
    /// `gtk-application-prefer-dark-theme` in the user's settings.ini.
    /// On GTK before 4.20 that setting is also what we read, so this
    /// writes back the value just read and changes nothing.
    private static func applyToTheme(_ scheme: ghostty_color_scheme_e, _ settings: OpaquePointer) {
        let object = UnsafeMutablePointer<GObject>(settings)
        var value = GValue()
        g_value_init(&value, GType(5 << 2))  // G_TYPE_BOOLEAN
        defer { g_value_unset(&value) }
        g_value_set_boolean(&value, scheme == GHOSTTY_COLOR_SCHEME_DARK ? 1 : 0)
        g_object_set_property(object, preferDarkProperty, &value)
    }

    private static func read(_ settings: OpaquePointer) -> ghostty_color_scheme_e {
        let object = UnsafeMutablePointer<GObject>(settings)
        if let value = property(object, schemeProperty) {
            // GtkInterfaceColorScheme: unsupported, default, dark, light.
            return value == 2 ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT
        }
        return property(object, preferDarkProperty) == 1 ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT
    }

    /// An enum or boolean property as an integer, or nil if GTK hasn't it.
    private static func property(_ object: UnsafeMutablePointer<GObject>, _ name: String) -> Int? {
        let objectClass = UnsafeMutableRawPointer(object.pointee.g_type_instance.g_class!)
            .assumingMemoryBound(to: GObjectClass.self)
        guard let spec = g_object_class_find_property(objectClass, name) else { return nil }
        var value = GValue()
        g_value_init(&value, spec.pointee.value_type)
        defer { g_value_unset(&value) }
        g_object_get_property(object, name, &value)
        if g_type_check_value_holds(&value, GType(5 << 2)) != 0 {  // G_TYPE_BOOLEAN
            return Int(g_value_get_boolean(&value))
        }
        return Int(g_value_get_enum(&value))
    }
}
