// Throwaway M1 test window (docs/LINUX_APP_PLAN.md): one libghostty surface
// in a GTK 4 window, to check input, resize and rendering with vim and htop.
// M2 replaces it with the real app.
import CGtk
import CLibghostty
import Foundation
import GlassmuxGtkShims
import Gtk

/// One app, one surface. libghostty and GTK both call back on the main
/// thread (except wakeup), so this is only touched there.
final class TestTerminal {
    var app: ghostty_app_t?
    var surface: ghostty_surface_t?
    /// Lazy: GTK widgets can't exist before the application starts GTK.
    lazy var view: UnsafeMutablePointer<GtkWidget> =
        glassmux_terminal_view_new()!.assumingMemoryBound(to: GtkWidget.self)
    var window: ApplicationWindow?
    /// The last allocation, if it came before the surface existed.
    var pendingSize: (width: UInt32, height: UInt32, scale: Double)?
}

nonisolated(unsafe) let terminal = TestTerminal()

// MARK: - libghostty runtime callbacks

let wakeup: ghostty_runtime_wakeup_cb = { _ in
    // Any thread: hop to the GTK main loop to tick.
    g_idle_add(
        { _ in
            if let app = terminal.app { ghostty_app_tick(app) }
            return 0  // G_SOURCE_REMOVE
        }, nil)
}

let action: ghostty_runtime_action_cb = { _, target, action in
    switch action.tag {
    case GHOSTTY_ACTION_RENDER:
        guard target.tag == GHOSTTY_TARGET_SURFACE, let surface = target.target.surface else {
            return false
        }
        var frame = ghostty_frame_s()
        while ghostty_surface_take_frame(surface, &frame) {
            if !glassmux_terminal_view_present(terminal.view, &frame) {
                ghostty_surface_report_presentation_health(
                    surface, GHOSTTY_RENDERER_HEALTH_UNHEALTHY)
            }
        }
        return true
    case GHOSTTY_ACTION_SET_TITLE:
        terminal.window?.title = String(cString: action.action.set_title.title)
        return true
    default:
        return false
    }
}

let readClipboard: ghostty_runtime_read_clipboard_cb = { _, _, _, _, _, _ in
    GHOSTTY_CLIPBOARD_READ_UNSUPPORTED  // Clipboard is M2.
}
let confirmReadClipboard: ghostty_runtime_confirm_read_clipboard_cb = { _, _, _, _ in }
let writeClipboard: ghostty_runtime_write_clipboard_cb = { _, _, _, _, _ in }
let closeSurface: ghostty_runtime_close_surface_cb = { _, _ in
    // The shell exited: quit, like a one-tab terminal.
    g_application_quit(g_application_get_default())
}

// MARK: - Input

func ghosttyMods(_ state: GdkModifierType) -> ghostty_input_mods_e {
    var bits: UInt32 = 0
    if state.rawValue & GDK_SHIFT_MASK.rawValue != 0 { bits |= GHOSTTY_MODS_SHIFT.rawValue }
    if state.rawValue & GDK_CONTROL_MASK.rawValue != 0 { bits |= GHOSTTY_MODS_CTRL.rawValue }
    if state.rawValue & GDK_ALT_MASK.rawValue != 0 { bits |= GHOSTTY_MODS_ALT.rawValue }
    if state.rawValue & GDK_SUPER_MASK.rawValue != 0 { bits |= GHOSTTY_MODS_SUPER.rawValue }
    if state.rawValue & GDK_LOCK_MASK.rawValue != 0 { bits |= GHOSTTY_MODS_CAPS.rawValue }
    return ghostty_input_mods_e(rawValue: bits)
}

func sendKey(
    _ keyAction: ghostty_input_action_e,
    controller: OpaquePointer,
    keyval: guint,
    keycode: guint,
    state: GdkModifierType
) -> Bool {
    guard let surface = terminal.surface else { return false }
    var key = ghostty_input_key_s()
    key.action = keyAction
    key.mods = ghosttyMods(state)
    if let event = gtk_event_controller_get_current_event(controller) {
        key.consumed_mods = ghosttyMods(gdk_key_event_get_consumed_modifiers(event))
    }
    // On Linux, libghostty's native keycode is the XKB keycode, which is
    // what GDK reports.
    key.keycode = UInt32(keycode)
    key.unshifted_codepoint = gdk_keyval_to_unicode(gdk_keyval_to_lower(keyval))

    // M1 sends the keyval's character as the text. M2 adds an input method
    // context for compose and IME.
    let codepoint = gdk_keyval_to_unicode(keyval)
    guard keyAction != GHOSTTY_ACTION_RELEASE, codepoint >= 0x20, codepoint != 0x7f,
        let scalar = Unicode.Scalar(codepoint)
    else {
        return ghostty_surface_key(surface, key)
    }
    return String(Character(scalar)).withCString { text in
        key.text = text
        return ghostty_surface_key(surface, key)
    }
}

/// Connects a C signal handler. The handler's type must match the signal.
func connect<Handler>(_ instance: OpaquePointer, _ signal: String, _ handler: Handler) {
    g_signal_connect_data(
        UnsafeMutableRawPointer(instance), signal, unsafeBitCast(handler, to: GCallback.self), nil, nil,
        GConnectFlags(rawValue: 0))
}

func ghosttyButton(_ button: guint) -> ghostty_input_mouse_button_e {
    switch button {
    case 1: GHOSTTY_MOUSE_LEFT
    case 2: GHOSTTY_MOUSE_MIDDLE
    case 3: GHOSTTY_MOUSE_RIGHT
    default: GHOSTTY_MOUSE_UNKNOWN
    }
}

func currentMods(_ controller: OpaquePointer) -> ghostty_input_mods_e {
    ghosttyMods(gtk_event_controller_get_current_event_state(controller))
}

func addInputControllers(to view: UnsafeMutablePointer<GtkWidget>) {
    typealias KeyHandler =
        @convention(c) (OpaquePointer, guint, guint, GdkModifierType, gpointer?) -> gboolean
    let keys = gtk_event_controller_key_new()!
    let pressed: KeyHandler = { controller, keyval, keycode, state, _ in
        sendKey(GHOSTTY_ACTION_PRESS, controller: controller, keyval: keyval, keycode: keycode, state: state)
            ? 1 : 0
    }
    let released: KeyHandler = { controller, keyval, keycode, state, _ in
        _ = sendKey(
            GHOSTTY_ACTION_RELEASE, controller: controller, keyval: keyval, keycode: keycode, state: state)
        return 0
    }
    connect(keys, "key-pressed", pressed)
    connect(keys, "key-released", released)
    gtk_widget_add_controller(view, keys)

    typealias ClickHandler = @convention(c) (OpaquePointer, gint, gdouble, gdouble, gpointer?) -> Void
    let click = gtk_gesture_click_new()!
    gtk_gesture_single_set_button(click, 0)
    func clickHandler(_ state: ghostty_input_mouse_state_e) -> ClickHandler {
        state == GHOSTTY_MOUSE_PRESS
            ? { gesture, _, _, _, _ in
                gtk_widget_grab_focus(terminal.view)
                let button = gtk_gesture_single_get_current_button(gesture)
                if let surface = terminal.surface {
                    _ = ghostty_surface_mouse_button(
                        surface, GHOSTTY_MOUSE_PRESS, ghosttyButton(button), currentMods(gesture))
                }
            }
            : { gesture, _, _, _, _ in
                let button = gtk_gesture_single_get_current_button(gesture)
                if let surface = terminal.surface {
                    _ = ghostty_surface_mouse_button(
                        surface, GHOSTTY_MOUSE_RELEASE, ghosttyButton(button), currentMods(gesture))
                }
            }
    }
    connect(click, "pressed", clickHandler(GHOSTTY_MOUSE_PRESS))
    connect(click, "released", clickHandler(GHOSTTY_MOUSE_RELEASE))
    gtk_widget_add_controller(view, click)

    typealias MotionHandler = @convention(c) (OpaquePointer, gdouble, gdouble, gpointer?) -> Void
    let motion = gtk_event_controller_motion_new()!
    let moved: MotionHandler = { controller, x, y, _ in
        // Points; libghostty scales them by the content scale.
        if let surface = terminal.surface { ghostty_surface_mouse_pos(surface, x, y, currentMods(controller)) }
    }
    connect(motion, "motion", moved)
    gtk_widget_add_controller(view, motion)

    typealias ScrollHandler = @convention(c) (OpaquePointer, gdouble, gdouble, gpointer?) -> gboolean
    let scroll = gtk_event_controller_scroll_new(GTK_EVENT_CONTROLLER_SCROLL_BOTH_AXES)!
    let scrolled: ScrollHandler = { _, dx, dy, _ in
        // GTK's dy is positive downwards; libghostty's is positive upwards.
        if let surface = terminal.surface { ghostty_surface_mouse_scroll(surface, dx, -dy, 0) }
        return 1
    }
    connect(scroll, "scroll", scrolled)
    gtk_widget_add_controller(view, scroll)

    typealias FocusHandler = @convention(c) (OpaquePointer, gpointer?) -> Void
    let focus = gtk_event_controller_focus_new()!
    let entered: FocusHandler = { _, _ in
        if let surface = terminal.surface { ghostty_surface_set_focus(surface, true) }
    }
    let left: FocusHandler = { _, _ in
        if let surface = terminal.surface { ghostty_surface_set_focus(surface, false) }
    }
    connect(focus, "enter", entered)
    connect(focus, "leave", left)
    gtk_widget_add_controller(view, focus)
}

// MARK: - Startup

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("glassmux: \(message)\n".utf8))
    exit(1)
}

func applySize(_ width: UInt32, _ height: UInt32, _ scale: Double) {
    guard let surface = terminal.surface else {
        terminal.pendingSize = (width, height, scale)
        return
    }
    ghostty_surface_set_content_scale(surface, scale, scale)
    ghostty_surface_set_size(surface, width, height)
}

func createSurface() {
    var config = ghostty_surface_config_new()
    config.platform_tag = GHOSTTY_PLATFORM_LINUX
    // GDK's EGL display, so DMA-BUF frames come from the GPU GTK draws with.
    config.platform.egl.egl_display = glassmux_gdk_egl_display()
    config.scale_factor = terminal.pendingSize?.scale ?? 1
    let home = ProcessInfo.processInfo.environment["HOME"] ?? "/"
    home.withCString { cwd in
        config.working_directory = cwd
        terminal.surface = ghostty_surface_new(terminal.app!, &config)
    }
    guard terminal.surface != nil else {
        fail("couldn't create the terminal surface (see libghostty's log above)")
    }
    if let size = terminal.pendingSize { applySize(size.width, size.height, size.scale) }
    gtk_widget_grab_focus(terminal.view)
}

guard ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == 0 else {
    fail("libghostty failed to initialize")
}

guard let ghosttyConfig = ghostty_config_new() else { fail("libghostty couldn't create a config") }
ghostty_config_load_default_files(ghosttyConfig)
ghostty_config_finalize(ghosttyConfig)

var runtime = ghostty_runtime_config_s(
    userdata: nil,
    supports_selection_clipboard: true,
    wakeup_cb: wakeup,
    action_cb: action,
    read_clipboard_cb: readClipboard,
    confirm_read_clipboard_cb: confirmReadClipboard,
    write_clipboard_cb: writeClipboard,
    close_surface_cb: closeSurface
)
terminal.app = ghostty_app_new(&runtime, ghosttyConfig)
guard terminal.app != nil else {
    fail("libghostty couldn't create its app (see its log above)")
}

let gtkApp = Gtk.Application(applicationId: "dev.glassmux.m1-test")
gtkApp.run { window in
    terminal.window = window
    window.title = "glassmux M1 test"
    let windowPointer = UnsafeMutableRawPointer(window.widgetPointer).assumingMemoryBound(to: GtkWindow.self)
    gtk_window_set_default_size(windowPointer, 900, 600)

    glassmux_terminal_view_set_resize_callback(
        terminal.view,
        { _, width, height, scale in applySize(UInt32(width), UInt32(height), scale) },
        nil)
    addInputControllers(to: terminal.view)
    gtk_window_set_child(windowPointer, terminal.view)
    gtk_window_present(windowPointer)
    createSurface()
}
