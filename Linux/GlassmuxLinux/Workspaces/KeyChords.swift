import CGtk
import Foundation
import GlassmuxCore

/// The app's shortcuts: the Linux defaults plus the `keybind` lines in
/// `~/.config/glassmux/config`, read once at launch.
@MainActor
enum Shortcuts {
    static private(set) var table = Keybindings.defaults(for: .linux)
    /// The config's bad lines, to show the user once.
    static private(set) var problems: [GlassmuxError] = []

    static func load() {
        (table, problems) = Keybindings.load(paths: Paths(), platform: .linux)
        for problem in problems { log("config: \(problem.message)") }
    }

    /// A Ghostty config file that drops Ghostty's own bindings for the
    /// defaults the user freed, so those keys reach the terminal. Loaded
    /// before the user's Ghostty files, whose bindings still win.
    static func freedKeysConfig() -> URL? {
        let freed = table.ghosttyTriggersFreed
        guard !freed.isEmpty else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("glassmux-freed-keys-\(getpid()).ghostty")
        let text = freed.map { "keybind = \($0)=unbind" }.joined(separator: "\n") + "\n"
        guard (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil else { return nil }
        return url
    }
}

/// The ways a GDK key press can read as a `KeyChord`, for
/// `Keybindings.command(for:)`.
///
/// Characters come from the key's unshifted level in the active layout (so
/// Ctrl+Shift+1 is `1`, not `!`), then from its shifted level if that's a
/// digit (layouts like AZERTY put digits there), then from the first layout
/// that gives the key a Latin character (so Ctrl+Shift+T works on a Russian
/// layout too).
@MainActor
func keyChords(event: OpaquePointer, display: OpaquePointer?) -> [KeyChord] {
    let state = gdk_event_get_modifier_state(event).rawValue
    var modifiers: KeyChord.Modifiers = []
    if state & GDK_CONTROL_MASK.rawValue != 0 { modifiers.insert(.ctrl) }
    if state & GDK_SHIFT_MASK.rawValue != 0 { modifiers.insert(.shift) }
    if state & GDK_ALT_MASK.rawValue != 0 { modifiers.insert(.alt) }
    if state & GDK_SUPER_MASK.rawValue != 0 { modifiers.insert(.super) }
    // Every shortcut holds Ctrl, Alt or Super (the parser insists): skip
    // the lookup for ordinary typing.
    guard !modifiers.subtracting(.shift).isEmpty else { return [] }

    let keyval = gdk_key_event_get_keyval(event)
    switch keyval {
    case 0xff0d, 0xff8d: return [KeyChord(.enter, modifiers)]  // Return, KP_Enter
    case 0xff51: return [KeyChord(.arrow(.left), modifiers)]
    case 0xff52: return [KeyChord(.arrow(.up), modifiers)]
    case 0xff53: return [KeyChord(.arrow(.right), modifiers)]
    case 0xff54: return [KeyChord(.arrow(.down), modifiers)]
    default: break
    }

    var keys: UnsafeMutablePointer<GdkKeymapKey>?
    var keyvals: UnsafeMutablePointer<guint>?
    var count: gint = 0
    let keycode = gdk_key_event_get_keycode(event)
    guard let display, gdk_display_map_keycode(display, keycode, &keys, &keyvals, &count) != 0,
        let keys, let keyvals
    else { return [] }
    defer {
        g_free(keys)
        g_free(keyvals)
    }
    let layout = gint(gdk_key_event_get_layout(event))
    func character(group: gint, level: gint) -> Character? {
        for index in 0..<Int(count) where keys[index].group == group && keys[index].level == level {
            let code = gdk_keyval_to_unicode(keyvals[index])
            guard code != 0, let scalar = Unicode.Scalar(code) else { return nil }
            return Character(String(scalar).lowercased())
        }
        return nil
    }
    var characters: [Character] = []
    if let unshifted = character(group: layout, level: 0) { characters.append(unshifted) }
    if let shifted = character(group: layout, level: 1), shifted.isNumber { characters.append(shifted) }
    if !(characters.first?.isASCII ?? false) {
        let groups = Set((0..<Int(count)).map { keys[$0].group }).sorted()
        if let latin = groups.lazy.compactMap({ character(group: $0, level: 0) }).first(where: \.isASCII) {
            characters.append(latin)
        }
    }
    return characters.map { KeyChord(.character($0), modifiers) }
}
