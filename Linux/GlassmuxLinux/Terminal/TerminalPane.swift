import CGtk
import CLibghostty
import Foundation
import GlassmuxCore
import GlassmuxGtkShims

/// One terminal: a libghostty surface, the widget that shows its frames,
/// and the input handling (keys through the input method, mouse, focus).
@MainActor
final class TerminalPane {
    let id: PaneID
    /// The GlassmuxTerminalView, as a GtkWidget. We hold a reference.
    let view: UnsafeMutablePointer<GtkWidget>
    private(set) var surface: ghostty_surface_t?
    /// The window, for dialogs and window actions.
    var window: UnsafeMutablePointer<GtkWindow>?
    /// The shell's working directory: where it started, then OSC 7's.
    private(set) var workingDirectory: String
    /// What the shell or program set as its title (OSC 0/2), if anything.
    private(set) var title = ""

    var onTitleChange: (() -> Void)?
    var onWorkingDirectoryChange: (() -> Void)?
    /// The terminal got keyboard focus (a click, or the app focused it).
    var onFocus: (() -> Void)?
    /// The surface closed (the shell exited, or a close binding ran).
    var onClose: (() -> Void)?

    private let inputMethod: UnsafeMutablePointer<GtkIMContext>
    private var inputMethodState = InputMethodState()
    /// What runs instead of the user's shell (an agent), as a C string
    /// kept for the pane's life: libghostty holds on to it, uncopied.
    private let command: UnsafeMutablePointer<CChar>?
    /// Extra environment for the shell or command.
    private let environment: [String: String]
    /// An allocation that came before the surface existed.
    private var pendingSize: (width: UInt32, height: UInt32, scale: Double)?

    init(id: PaneID, workingDirectory: String, command: String? = nil, environment: [String: String] = [:]) {
        self.id = id
        self.workingDirectory = workingDirectory
        self.command = command.map { strdup($0) }
        self.environment = environment
        view = glassmux_terminal_view_new()!.assumingMemoryBound(to: GtkWidget.self)
        g_object_ref_sink(view.raw)
        inputMethod = gtk_im_multicontext_new()
        gtk_im_context_set_client_widget(inputMethod, view)
        glassmux_terminal_view_set_resize_callback(view.raw, resizeCallback, userdata)
        addInputControllers()
    }

    /// Pointer for C callbacks. The pane outlives its surface and widget
    /// handlers: it frees the surface before it goes.
    var userdata: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

    static func from(_ pointer: UnsafeMutableRawPointer?) -> TerminalPane? {
        pointer.map { Unmanaged<TerminalPane>.fromOpaque($0).takeUnretainedValue() }
    }

    /// Starts the shell in `workingDirectory`. Call once the widget is in a
    /// window.
    func start() {
        guard surface == nil, let app = GhosttyRuntime.shared.app else { return }
        var config = ghostty_surface_config_new()
        config.platform_tag = GHOSTTY_PLATFORM_LINUX
        config.platform.egl.egl_display = glassmux_gdk_egl_display()
        config.userdata = userdata
        config.scale_factor = scale
        // libghostty copies the environment; the strings only need to last
        // through ghostty_surface_new.
        let names = environment.keys.sorted()
        let copies = names.flatMap { [strdup($0), strdup(environment[$0]!)] }
        defer { for copy in copies { free(copy) } }
        var variables = names.indices.map { i in
            ghostty_env_var_s(key: copies[2 * i]!, value: copies[2 * i + 1]!)
        }
        config.command = UnsafePointer(command)
        let created = workingDirectory.withCString { cwd in
            config.working_directory = cwd
            return variables.withUnsafeMutableBufferPointer { buffer in
                config.env_vars = buffer.baseAddress
                config.env_var_count = buffer.count
                return ghostty_surface_new(app, &config)
            }
        }
        guard let created else {
            log("couldn't create a terminal surface")
            return
        }
        surface = created
        if let pendingSize {
            applySize(width: pendingSize.width, height: pendingSize.height, scale: pendingSize.scale)
        }
        ghostty_surface_set_color_scheme(created, Appearance.shared.colorScheme)
        ghostty_surface_set_focus(created, gtk_widget_has_focus(view) != 0)
        if !isVisible { ghostty_surface_set_occlusion(created, false) }
    }

    /// Frees the surface (ending the shell) and drops the widget.
    func close() {
        // Nothing GTK delivers later (a focus change while the widget is
        // torn down, a late resize) may reach this pane once it's gone:
        // its handlers hold an unretained pointer to it.
        for controller in controllers { gtk_widget_remove_controller(view, controller) }
        controllers = []
        g_signal_handlers_disconnect_matched(
            inputMethod.raw, GSignalMatchType(rawValue: 16), 0, 0, nil, nil, userdata)  // G_SIGNAL_MATCH_DATA
        glassmux_terminal_view_set_resize_callback(view.raw, nil, nil)
        if let surface {
            self.surface = nil
            ghostty_surface_free(surface)
        }
        gtk_im_context_set_client_widget(inputMethod, nil)
        g_object_unref(inputMethod.raw)
        g_object_unref(view.raw)
        free(command)
    }

    /// Types text into the terminal as a bracketed paste (`glassmux send`):
    /// newlines stay text and no control keys slip through. Returns false
    /// before the shell has started.
    func paste(_ text: String) -> Bool {
        guard let surface else { return false }
        text.withCString { ghostty_surface_text(surface, $0, UInt(strlen($0))) }
        return true
    }

    /// Presses and releases Enter, to submit what was pasted.
    func pressEnter() {
        guard let surface else { return }
        var key = ghostty_input_key_s()
        key.keycode = 36  // XKB keycode of Return (evdev 28 + 8)
        key.unshifted_codepoint = 0x0D
        for action in [GHOSTTY_ACTION_PRESS, GHOSTTY_ACTION_RELEASE] {
            key.action = action
            _ = ghostty_surface_key(surface, key)
        }
    }

    var needsConfirmClose: Bool {
        surface.map { ghostty_surface_needs_confirm_quit($0) } ?? false
    }

    /// A pane nobody can see (another workspace, or behind a zoom) stops
    /// rendering; its shell and scrollback live on.
    func setVisible(_ visible: Bool) {
        guard visible != isVisible else { return }
        isVisible = visible
        if let surface { ghostty_surface_set_occlusion(surface, visible) }
    }

    private var isVisible = true

    func setColorScheme(_ scheme: ghostty_color_scheme_e) {
        if let surface { ghostty_surface_set_color_scheme(surface, scheme) }
    }

    func focus() {
        gtk_widget_grab_focus(view)
    }

    private var scale: Double {
        guard let native = gtk_widget_get_native(view), let surface = gtk_native_get_surface(native) else {
            return Double(gtk_widget_get_scale_factor(view))
        }
        return gdk_surface_get_scale(surface)
    }

    fileprivate func applySize(width: UInt32, height: UInt32, scale: Double) {
        guard let surface else {
            pendingSize = (width, height, scale)
            return
        }
        pendingSize = nil
        ghostty_surface_set_content_scale(surface, scale, scale)
        ghostty_surface_set_size(surface, width, height)
    }

    // MARK: - Actions from libghostty

    func perform(_ action: ghostty_action_s) -> Bool {
        switch action.tag {
        case GHOSTTY_ACTION_RENDER:
            guard let surface else { return true }
            var frame = ghostty_frame_s()
            while ghostty_surface_take_frame(surface, &frame) {
                if !glassmux_terminal_view_present(view.raw, &frame) {
                    // GTK couldn't import the DMA-BUF: ask for CPU frames.
                    ghostty_surface_report_presentation_health(surface, GHOSTTY_RENDERER_HEALTH_UNHEALTHY)
                }
            }
            return true
        case GHOSTTY_ACTION_SET_TITLE:
            let title = String(cString: action.action.set_title.title)
            guard title != self.title else { return true }
            self.title = title
            onTitleChange?()
            return true
        case GHOSTTY_ACTION_PWD:
            let pwd = String(cString: action.action.pwd.pwd)
            guard pwd != workingDirectory else { return true }
            log("pwd: \(pwd)")
            workingDirectory = pwd
            onWorkingDirectoryChange?()
            return true
        case GHOSTTY_ACTION_MOUSE_SHAPE:
            let index = Int(action.action.mouse_shape.rawValue)
            let name = Self.cursorNames.indices.contains(index) ? Self.cursorNames[index] : "default"
            gtk_widget_set_cursor_from_name(view, name)
            return true
        case GHOSTTY_ACTION_MOUSE_VISIBILITY:
            let hidden = action.action.mouse_visibility == GHOSTTY_MOUSE_HIDDEN
            gtk_widget_set_cursor_from_name(view, hidden ? "none" : "text")
            return true
        case GHOSTTY_ACTION_RING_BELL:
            gtk_widget_error_bell(view)
            return true
        case GHOSTTY_ACTION_OPEN_URL:
            let url = action.action.open_url
            let text = String(
                decoding: UnsafeRawBufferPointer(start: url.url, count: Int(url.len)), as: UTF8.self)
            openURL(text)
            return true
        case GHOSTTY_ACTION_TOGGLE_FULLSCREEN:
            guard let window else { return false }
            if gtk_window_is_fullscreen(window) != 0 {
                gtk_window_unfullscreen(window)
            } else {
                gtk_window_fullscreen(window)
            }
            return true
        case GHOSTTY_ACTION_TOGGLE_MAXIMIZE:
            guard let window else { return false }
            if gtk_window_is_maximized(window) != 0 {
                gtk_window_unmaximize(window)
            } else {
                gtk_window_maximize(window)
            }
            return true
        case GHOSTTY_ACTION_RENDERER_HEALTH:
            log(
                "renderer health: \(action.action.renderer_health == GHOSTTY_RENDERER_HEALTH_HEALTHY ? "ok" : "unhealthy")"
            )
            return true
        default:
            return false
        }
    }

    func surfaceClosed(processAlive: Bool) {
        log("surface closed (process \(processAlive ? "running" : "exited"))")
        // libghostty is still inside this surface's code: free it later.
        onIdle { [weak self] in self?.onClose?() }
    }

    /// CSS cursor names, indexed by ghostty_action_mouse_shape_e (same order).
    static let cursorNames = [
        "default", "context-menu", "help", "pointer", "progress", "wait", "cell", "crosshair", "text",
        "vertical-text", "alias", "copy", "move", "no-drop", "not-allowed", "grab", "grabbing", "all-scroll",
        "col-resize", "row-resize", "n-resize", "e-resize", "s-resize", "w-resize", "ne-resize", "nw-resize",
        "se-resize", "sw-resize", "ew-resize", "ns-resize", "nesw-resize", "nwse-resize", "zoom-in", "zoom-out",
    ]

    private func openURL(_ text: String) {
        // Links can be bare paths; the launcher needs a URI.
        let uri = text.contains("://") || text.hasPrefix("mailto:") ? text : "file://\(text)"
        let launcher = gtk_uri_launcher_new(uri)
        gtk_uri_launcher_launch(launcher, window, nil, nil, nil)
        g_object_unref(launcher.map { UnsafeMutableRawPointer($0) })
    }

    // MARK: - Input

    private var controllers: [OpaquePointer] = []

    private func addController(_ controller: OpaquePointer) {
        gtk_widget_add_controller(view, controller)
        controllers.append(controller)
    }

    private func addInputControllers() {
        let data = userdata

        typealias KeyHandler = @convention(c) (OpaquePointer?, guint, guint, GdkModifierType, gpointer?) -> gboolean
        let keys = gtk_event_controller_key_new()!
        let pressed: KeyHandler = { controller, keyval, keycode, state, data in
            MainActor.assumeIsolated {
                TerminalPane.from(data)!.key(GHOSTTY_ACTION_PRESS, controller!, keyval, keycode, state) ? 1 : 0
            }
        }
        let released: KeyHandler = { controller, keyval, keycode, state, data in
            MainActor.assumeIsolated {
                _ = TerminalPane.from(data)!.key(GHOSTTY_ACTION_RELEASE, controller!, keyval, keycode, state)
            }
            return 0
        }
        connectSignal(UnsafeMutableRawPointer(keys), "key-pressed", pressed, data: data)
        connectSignal(UnsafeMutableRawPointer(keys), "key-released", released, data: data)
        addController(keys)

        typealias ClickHandler = @convention(c) (OpaquePointer?, gint, gdouble, gdouble, gpointer?) -> Void
        let click = gtk_gesture_click_new()!
        gtk_gesture_single_set_button(click, 0)  // every button
        let clickPressed: ClickHandler = { gesture, _, x, y, data in
            MainActor.assumeIsolated {
                TerminalPane.from(data)!.mouseButton(GHOSTTY_MOUSE_PRESS, gesture!, x, y)
            }
        }
        let clickReleased: ClickHandler = { gesture, _, x, y, data in
            MainActor.assumeIsolated {
                TerminalPane.from(data)!.mouseButton(GHOSTTY_MOUSE_RELEASE, gesture!, x, y)
            }
        }
        connectSignal(UnsafeMutableRawPointer(click), "pressed", clickPressed, data: data)
        connectSignal(UnsafeMutableRawPointer(click), "released", clickReleased, data: data)
        addController(click)

        typealias MotionHandler = @convention(c) (OpaquePointer?, gdouble, gdouble, gpointer?) -> Void
        let motion = gtk_event_controller_motion_new()!
        let moved: MotionHandler = { controller, x, y, data in
            MainActor.assumeIsolated {
                let pane = TerminalPane.from(data)!
                guard let surface = pane.surface else { return }
                ghostty_surface_mouse_pos(surface, x, y, currentMods(controller!))
            }
        }
        connectSignal(UnsafeMutableRawPointer(motion), "motion", moved, data: data)
        connectSignal(UnsafeMutableRawPointer(motion), "enter", moved, data: data)
        typealias LeaveHandler = @convention(c) (OpaquePointer?, gpointer?) -> Void
        let leftView: LeaveHandler = { controller, data in
            MainActor.assumeIsolated {
                // An impossible position tells libghostty the mouse left (link
                // hover ends, for one).
                guard let surface = TerminalPane.from(data)!.surface else { return }
                ghostty_surface_mouse_pos(surface, -1, -1, currentMods(controller!))
            }
        }
        connectSignal(UnsafeMutableRawPointer(motion), "leave", leftView, data: data)
        addController(motion)

        typealias ScrollHandler = @convention(c) (OpaquePointer?, gdouble, gdouble, gpointer?) -> gboolean
        let scroll = gtk_event_controller_scroll_new(GTK_EVENT_CONTROLLER_SCROLL_BOTH_AXES)!
        let scrolled: ScrollHandler = { controller, dx, dy, data in
            MainActor.assumeIsolated {
                TerminalPane.from(data)!.scroll(controller!, dx, dy)
            }
            return 1
        }
        connectSignal(UnsafeMutableRawPointer(scroll), "scroll", scrolled, data: data)
        addController(scroll)

        typealias FocusHandler = @convention(c) (OpaquePointer?, gpointer?) -> Void
        let focus = gtk_event_controller_focus_new()!
        let entered: FocusHandler = { _, data in
            MainActor.assumeIsolated { TerminalPane.from(data)!.focusChanged(true) }
        }
        let left: FocusHandler = { _, data in
            MainActor.assumeIsolated { TerminalPane.from(data)!.focusChanged(false) }
        }
        connectSignal(UnsafeMutableRawPointer(focus), "enter", entered, data: data)
        connectSignal(UnsafeMutableRawPointer(focus), "leave", left, data: data)
        addController(focus)

        typealias IMHandler = @convention(c) (UnsafeMutablePointer<GtkIMContext>?, gpointer?) -> Void
        typealias CommitHandler =
            @convention(c) (UnsafeMutablePointer<GtkIMContext>?, UnsafePointer<CChar>?, gpointer?) -> Void
        let preeditStart: IMHandler = { _, data in
            MainActor.assumeIsolated {
                let pane = TerminalPane.from(data)!
                pane.inputMethodState.preeditStarted()
                pane.updateInputMethodPosition()
            }
        }
        let preeditChanged: IMHandler = { context, data in
            MainActor.assumeIsolated { TerminalPane.from(data)!.preeditChanged(context!) }
        }
        let preeditEnd: IMHandler = { _, data in
            MainActor.assumeIsolated {
                let pane = TerminalPane.from(data)!
                pane.inputMethodState.preeditEnded()
                if let surface = pane.surface { ghostty_surface_preedit(surface, nil, 0) }
            }
        }
        let commit: CommitHandler = { _, text, data in
            MainActor.assumeIsolated { TerminalPane.from(data)!.commit(String(cString: text!)) }
        }
        connectSignal(inputMethod.raw, "preedit-start", preeditStart, data: data)
        connectSignal(inputMethod.raw, "preedit-changed", preeditChanged, data: data)
        connectSignal(inputMethod.raw, "preedit-end", preeditEnd, data: data)
        connectSignal(inputMethod.raw, "commit", commit, data: data)
    }

    /// A key press or release, through the input method first. Returns
    /// true if the key was used (by the input method or the terminal).
    private func key(
        _ action: ghostty_input_action_e, _ controller: OpaquePointer, _ keyval: guint, _ keycode: guint,
        _ state: GdkModifierType
    ) -> Bool {
        guard let surface, let event = gtk_event_controller_get_current_event(controller) else { return false }
        updateInputMethodPosition()
        inputMethodState.keyBegan(isRelease: action == GHOSTTY_ACTION_RELEASE)
        defer { inputMethodState.keyEnded() }

        let handled = gtk_im_context_filter_keypress(inputMethod, event) != 0
        if inputMethodState.swallowsKey(inputMethodHandled: handled) { return true }

        var key = ghostty_input_key_s()
        key.action = action
        // Linux native keycodes are XKB keycodes, which is what GDK reports.
        key.keycode = UInt32(keycode)
        key.mods = keyMods(event: event, keyval: keyval, state: state, action: action)
        // ghosttyMods keeps only the modifier bits (GDK_MODIFIER_MASK is a
        // macro Swift doesn't import).
        key.consumed_mods = ghosttyMods(gdk_key_event_get_consumed_modifiers(event))
        key.composing = inputMethodState.composing
        key.unshifted_codepoint = unshiftedCodepoint(event: event, keycode: keycode)

        let text = inputMethodState.text(keyvalCodepoint: gdk_keyval_to_unicode(keyval))
        let used: Bool
        if let text {
            used = text.withCString { pointer in
                key.text = pointer
                return ghostty_surface_key(surface, key)
            }
        } else {
            used = ghostty_surface_key(surface, key)
        }
        if used, action != GHOSTTY_ACTION_RELEASE, inputMethodState.composing {
            // The terminal used a key mid-composition (a binding): drop it.
            gtk_im_context_reset(inputMethod)
            ghostty_surface_preedit(surface, nil, 0)
        }
        return used
    }

    /// The character the key gives without modifiers, in the active layout
    /// (Ghostty matches bindings like `ctrl+shift+c` with it).
    private func unshiftedCodepoint(event: OpaquePointer, keycode: guint) -> UInt32 {
        var keys: UnsafeMutablePointer<GdkKeymapKey>?
        var keyvals: UnsafeMutablePointer<guint>?
        var count: gint = 0
        guard gdk_display_map_keycode(gtk_widget_get_display(view), keycode, &keys, &keyvals, &count) != 0,
            let keys, let keyvals
        else { return 0 }
        defer {
            g_free(keys)
            g_free(keyvals)
        }
        let layout = gint(gdk_key_event_get_layout(event))
        for index in 0..<Int(count) where keys[index].group == layout && keys[index].level == 0 {
            return gdk_keyval_to_unicode(keyvals[index])
        }
        return 0
    }

    /// GTK leaves a modifier out of the state while its own key is the one
    /// pressed, and never says which side; Ghostty wants both.
    private func keyMods(
        event: OpaquePointer, keyval: guint, state: GdkModifierType, action: ghostty_input_action_e
    ) -> ghostty_input_mods_e {
        var bits = ghosttyMods(state).rawValue
        if let device = gdk_event_get_device(event), gdk_device_get_num_lock_state(device) != 0 {
            bits |= GHOSTTY_MODS_NUM.rawValue
        }
        let modifierKeys: [guint: (mod: ghostty_input_mods_e, right: ghostty_input_mods_e?)] = [
            0xffe1: (GHOSTTY_MODS_SHIFT, nil), 0xffe2: (GHOSTTY_MODS_SHIFT, GHOSTTY_MODS_SHIFT_RIGHT),
            0xffe3: (GHOSTTY_MODS_CTRL, nil), 0xffe4: (GHOSTTY_MODS_CTRL, GHOSTTY_MODS_CTRL_RIGHT),
            0xffe9: (GHOSTTY_MODS_ALT, nil), 0xffea: (GHOSTTY_MODS_ALT, GHOSTTY_MODS_ALT_RIGHT),
            0xffeb: (GHOSTTY_MODS_SUPER, nil), 0xffec: (GHOSTTY_MODS_SUPER, GHOSTTY_MODS_SUPER_RIGHT),
        ]  // GDK_KEY_Shift_L … GDK_KEY_Super_R
        if let modifier = modifierKeys[keyval] {
            if action == GHOSTTY_ACTION_RELEASE {
                bits &= ~modifier.mod.rawValue
            } else {
                bits |= modifier.mod.rawValue
            }
            if let right = modifier.right { bits |= right.rawValue }
        }
        return ghostty_input_mods_e(rawValue: bits)
    }

    private func preeditChanged(_ context: UnsafeMutablePointer<GtkIMContext>) {
        inputMethodState.preeditChanged()
        guard let surface else { return }
        var text: UnsafeMutablePointer<CChar>?
        gtk_im_context_get_preedit_string(context, &text, nil, nil)
        defer { g_free(text) }
        if let text { ghostty_surface_preedit(surface, text, UInt(strlen(text))) }
        updateInputMethodPosition()
    }

    private func commit(_ text: String) {
        guard let standalone = inputMethodState.commit(text), let surface else { return }
        // Text not tied to a key (a finished composition, an on-screen
        // keyboard): send it as a key event with no key.
        ghostty_surface_preedit(surface, nil, 0)
        var key = ghostty_input_key_s()
        key.action = GHOSTTY_ACTION_PRESS
        standalone.withCString { pointer in
            key.text = pointer
            _ = ghostty_surface_key(surface, key)
        }
    }

    /// Tells the input method where the cursor is, for its candidate window.
    private func updateInputMethodPosition() {
        guard let surface else { return }
        var x = 0.0
        var y = 0.0
        var width = 0.0
        var height = 0.0
        ghostty_surface_ime_point(surface, &x, &y, &width, &height)
        var rect = GdkRectangle(
            x: gint(x.rounded(.down)), y: gint((y - height).rounded(.down)), width: 1,
            height: gint(max(1, height.rounded(.up))))
        gtk_im_context_set_cursor_location(inputMethod, &rect)
    }

    private func mouseButton(_ state: ghostty_input_mouse_state_e, _ gesture: OpaquePointer, _ x: Double, _ y: Double) {
        if state == GHOSTTY_MOUSE_PRESS { focus() }
        guard let surface else { return }
        let mods = currentMods(gesture)
        ghostty_surface_mouse_pos(surface, x, y, mods)
        let button: ghostty_input_mouse_button_e =
            switch gtk_gesture_single_get_current_button(gesture) {
            case 1: GHOSTTY_MOUSE_LEFT
            case 2: GHOSTTY_MOUSE_MIDDLE
            case 3: GHOSTTY_MOUSE_RIGHT
            default: GHOSTTY_MOUSE_UNKNOWN
            }
        _ = ghostty_surface_mouse_button(surface, state, button, mods)
    }

    private func scroll(_ controller: OpaquePointer, _ dx: Double, _ dy: Double) {
        guard let surface else { return }
        // Touchpads scroll in pixels; Ghostty's GTK app speeds them up 10×
        // and marks them precise. Both axes are inverted, as in Ghostty.
        let precise = gtk_event_controller_scroll_get_unit(controller) == GDK_SCROLL_UNIT_SURFACE
        let factor = scale * (precise ? 10 : 1)
        let mods: ghostty_input_scroll_mods_t = precise ? 1 : 0
        ghostty_surface_mouse_scroll(surface, -dx * factor, -dy * factor, mods)
    }

    private func focusChanged(_ focused: Bool) {
        if focused {
            updateInputMethodPosition()
            gtk_im_context_focus_in(inputMethod)
        } else {
            gtk_im_context_focus_out(inputMethod)
        }
        if let surface { ghostty_surface_set_focus(surface, focused) }
        if focused { onFocus?() }
    }
}

private let resizeCallback: glassmux_terminal_resize_cb = { data, width, height, scale in
    nonisolated(unsafe) let data = data  // GTK calls this on the main thread.
    MainActor.assumeIsolated {
        TerminalPane.from(data)?.applySize(width: UInt32(width), height: UInt32(height), scale: scale)
    }
}

/// The modifier state of the event a controller is handling.
@MainActor
private func currentMods(_ controller: OpaquePointer) -> ghostty_input_mods_e {
    ghosttyMods(gtk_event_controller_get_current_event_state(controller))
}

func ghosttyMods(_ state: GdkModifierType) -> ghostty_input_mods_e {
    let pairs: [(GdkModifierType, ghostty_input_mods_e)] = [
        (GDK_SHIFT_MASK, GHOSTTY_MODS_SHIFT), (GDK_CONTROL_MASK, GHOSTTY_MODS_CTRL),
        (GDK_ALT_MASK, GHOSTTY_MODS_ALT), (GDK_SUPER_MASK, GHOSTTY_MODS_SUPER),
        (GDK_LOCK_MASK, GHOSTTY_MODS_CAPS),
    ]
    var bits: UInt32 = 0
    for (gdk, ghostty) in pairs where state.rawValue & gdk.rawValue != 0 { bits |= ghostty.rawValue }
    return ghostty_input_mods_e(rawValue: bits)
}
