import CGtk

// Small helpers for calling GLib and GTK's C API from Swift. The binding
// covers the application and windows; signals and async calls on anything
// else go through these.

/// Connects a `@convention(c)` handler to a GObject signal. The handler's
/// type must match the signal's C signature, with `data` as its last
/// argument.
@discardableResult
func connectSignal<Handler>(
    _ instance: UnsafeMutableRawPointer, _ signal: String, _ handler: Handler, data: UnsafeMutableRawPointer?
) -> gulong {
    g_signal_connect_data(
        instance, signal, unsafeBitCast(handler, to: GCallback.self), data, nil, GConnectFlags(rawValue: 0))
}

/// Carries a Swift value through a C callback's `gpointer`. `retain()`
/// hands out a +1 pointer; `take(_:)` balances it exactly once.
final class Box<Value> {
    let value: Value
    init(_ value: Value) { self.value = value }

    func retain() -> UnsafeMutableRawPointer { Unmanaged.passRetained(self).toOpaque() }

    static func take(_ pointer: UnsafeMutableRawPointer?) -> Value {
        Unmanaged<Box<Value>>.fromOpaque(pointer!).takeRetainedValue().value
    }
}

extension UnsafeMutablePointer {
    /// The same object as another C type (a GTK subclass pointer as its
    /// parent, a GtkWidget as a GObject …).
    func cast<T>(to type: T.Type = T.self) -> UnsafeMutablePointer<T> {
        UnsafeMutableRawPointer(self).assumingMemoryBound(to: T.self)
    }

    /// The same object as a final GTK class, which Swift imports as an
    /// opaque pointer (GtkLabel, GtkPaned …).
    func cast() -> OpaquePointer { OpaquePointer(self) }

    var raw: UnsafeMutableRawPointer { UnsafeMutableRawPointer(self) }
}

/// Runs `body` once, from the main loop, after the current callback returns.
@MainActor
func onIdle(_ body: @escaping @MainActor () -> Void) {
    g_idle_add(
        { data in
            let body = Box<@MainActor () -> Void>.take(data)
            MainActor.assumeIsolated { body() }
            return 0  // G_SOURCE_REMOVE
        }, Box(body).retain())
}

/// Asks the user to choose, with a GtkAlertDialog. `completion` gets the
/// button's index, or nil if the dialog was dismissed.
@MainActor
func showChoice(
    parent: UnsafeMutablePointer<GtkWindow>?,
    message: String,
    detail: String? = nil,
    buttons: [String],
    cancel: Int,
    default defaultButton: Int,
    completion: @escaping @MainActor (Int?) -> Void
) {
    // gtk_alert_dialog_new is variadic (printf-style), which Swift can't call.
    let dialog = OpaquePointer(g_object_new_with_properties(gtk_alert_dialog_get_type(), 0, nil, nil))
    gtk_alert_dialog_set_message(dialog, message)
    if let detail { gtk_alert_dialog_set_detail(dialog, detail) }
    withCStrings(buttons) { gtk_alert_dialog_set_buttons(dialog, $0) }
    gtk_alert_dialog_set_cancel_button(dialog, gint(cancel))
    gtk_alert_dialog_set_default_button(dialog, gint(defaultButton))
    let callback: GAsyncReadyCallback = { source, result, data in
        let completion = Box<@MainActor (Int?) -> Void>.take(data)
        var error: UnsafeMutablePointer<GError>?
        let index = gtk_alert_dialog_choose_finish(OpaquePointer(source), result, &error)
        if error != nil { g_error_free(error) }
        MainActor.assumeIsolated { completion(index >= 0 ? Int(index) : nil) }
    }
    gtk_alert_dialog_choose(dialog, parent, nil, callback, Box(completion).retain())
    g_object_unref(UnsafeMutableRawPointer(dialog))
}

/// Calls `body` with a NULL-terminated C array of the strings.
func withCStrings<R>(_ strings: [String], _ body: (UnsafePointer<UnsafePointer<CChar>?>) -> R) -> R {
    let copies = strings.map { strdup($0) }
    defer { for copy in copies { free(copy) } }
    let array = copies.map { UnsafePointer($0) } + [nil]
    return array.withUnsafeBufferPointer { body($0.baseAddress!) }
}
