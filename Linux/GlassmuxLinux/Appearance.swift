import CGtk
import CLibghostty

/// Follows the desktop's light or dark preference, so a Ghostty theme like
/// `light:A,dark:B` picks the right half.
@MainActor
final class Appearance {
    static let shared = Appearance()

    private(set) var colorScheme = GHOSTTY_COLOR_SCHEME_LIGHT
    var onChange: ((ghostty_color_scheme_e) -> Void)?

    /// GTK 4.20 reads the desktop's color-scheme setting into
    /// `gtk-interface-color-scheme`. Older GTK only has the app-level
    /// `gtk-application-prefer-dark-theme`.
    private static let schemeProperty = "gtk-interface-color-scheme"
    private static let preferDarkProperty = "gtk-application-prefer-dark-theme"

    func start() {
        guard let settings = gtk_settings_get_default() else { return }
        colorScheme = Self.read(settings)
        typealias NotifyHandler = @convention(c) (gpointer?, gpointer?, gpointer?) -> Void
        let changed: NotifyHandler = { _, _, _ in
            MainActor.assumeIsolated {
                let appearance = Appearance.shared
                guard let settings = gtk_settings_get_default() else { return }
                let scheme = Appearance.read(settings)
                guard scheme != appearance.colorScheme else { return }
                appearance.colorScheme = scheme
                log("color scheme: \(scheme == GHOSTTY_COLOR_SCHEME_DARK ? "dark" : "light")")
                appearance.onChange?(scheme)
            }
        }
        for property in [Self.schemeProperty, Self.preferDarkProperty] {
            connectSignal(UnsafeMutableRawPointer(settings), "notify::\(property)", changed, data: nil)
        }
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
        if g_type_check_value_holds(&value, GType(20 << 2)) != 0 {  // G_TYPE_BOOLEAN
            return Int(g_value_get_boolean(&value))
        }
        return Int(g_value_get_enum(&value))
    }
}
