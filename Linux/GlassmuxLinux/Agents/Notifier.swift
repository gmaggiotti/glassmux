import CGtk
import Foundation
import GlassmuxCore

/// Desktop notifications for agents that need you (or finished), over
/// D-Bus to `org.freedesktop.Notifications`, which every Linux desktop
/// serves. Clicking one brings that agent into view.
///
/// Not `GNotification`: on GNOME it goes through `org.gtk.Notifications`,
/// which drops notifications from apps without an installed .desktop file,
/// as in a build from source.
@MainActor
final class Notifier {
    /// Called with the agent (or workspace) name when a notification is
    /// clicked, and the activation token that lets the window come forward.
    var onOpen: ((String, String?) -> Void)?

    private static let service = "org.freedesktop.Notifications"
    private static let path = "/org/freedesktop/Notifications"

    private var bus: OpaquePointer?
    /// Notification ids the server gave us, by target, so a newer one
    /// replaces the older and looking at the agent clears it.
    private var ids: [String: UInt32] = [:]
    private var tokens: [UInt32: String] = [:]
    private var subscriptions: [guint] = []

    init() {
        var error: UnsafeMutablePointer<GError>?
        bus = g_bus_get_sync(G_BUS_TYPE_SESSION, nil, &error)
        if let error {
            log("notifications off: no session bus: \(String(cString: error.pointee.message))")
            g_error_free(error)
            return
        }
        subscribe("ActionInvoked")
        subscribe("ActivationToken")
        subscribe("NotificationClosed")
    }

    func notify(_ notification: AgentNotification) {
        guard let bus else { return }
        let actions = ["default", "Show"]
        let hints = [
            dictEntry("urgency", g_variant_new_byte(notification.urgent ? 2 : 1))
        ]
        let entryType = g_variant_type_new("{sv}")
        defer { g_variant_type_free(entryType) }
        let parameters = tuple([
            g_variant_new_string("glassmux"),
            g_variant_new_uint32(ids[notification.target] ?? 0),
            g_variant_new_string("utilities-terminal"),
            g_variant_new_string(notification.title),
            g_variant_new_string(notification.body),
            withCStrings(actions) { g_variant_new_strv($0, gssize(actions.count)) },
            hints.withUnsafeBufferPointer { g_variant_new_array(entryType, $0.baseAddress, gsize($0.count)) },
            g_variant_new_int32(-1),
        ])
        let replyType = g_variant_type_new("(u)")
        defer { g_variant_type_free(replyType) }
        let done: GAsyncReadyCallback = { source, result, data in
            let target = Box<String>.take(data)
            var error: UnsafeMutablePointer<GError>?
            let reply = g_dbus_connection_call_finish(OpaquePointer(source), result, &error)
            if let error {
                log("notification failed: \(String(cString: error.pointee.message))")
                g_error_free(error)
                return
            }
            guard let reply else { return }
            let id = g_variant_get_uint32(g_variant_get_child_value(reply, 0))
            g_variant_unref(reply)
            MainActor.assumeIsolated { Notifier.shared?.ids[target] = id }
        }
        g_dbus_connection_call(
            bus, Self.service, Self.path, Self.service, "Notify", parameters, replyType,
            GDBusCallFlags(rawValue: 0), -1, nil, done, Box(notification.target).retain())
    }

    /// The user is looking at it now: the notification is stale.
    func clear(_ target: String) {
        guard let bus, let id = ids.removeValue(forKey: target) else { return }
        g_dbus_connection_call(
            bus, Self.service, Self.path, Self.service, "CloseNotification", tuple([g_variant_new_uint32(id)]),
            nil, GDBusCallFlags(rawValue: 0), -1, nil, nil, nil)
    }

    /// The one notifier, for the C callbacks (set by the controller).
    static var shared: Notifier?

    private func subscribe(_ signal: String) {
        let callback: GDBusSignalCallback = { _, _, _, _, signal, parameters, _ in
            guard let signal, let parameters else { return }
            let name = String(cString: signal)
            let id = g_variant_get_uint32(g_variant_get_child_value(parameters, 0))
            var text: String?
            if name != "NotificationClosed" {
                let child = g_variant_get_child_value(parameters, 1)
                text = g_variant_get_string(child, nil).map { String(cString: $0) }
                g_variant_unref(child)
            }
            MainActor.assumeIsolated { Notifier.shared?.received(name, id: id, text: text) }
        }
        subscriptions.append(
            g_dbus_connection_signal_subscribe(
                bus, Self.service, Self.service, signal, Self.path, nil, GDBusSignalFlags(rawValue: 0), callback, nil,
                nil))
    }

    private func received(_ signal: String, id: UInt32, text: String?) {
        guard let target = ids.first(where: { $0.value == id })?.key else { return }
        switch signal {
        case "ActivationToken":
            tokens[id] = text
        case "ActionInvoked":
            onOpen?(target, tokens.removeValue(forKey: id))
        default:  // NotificationClosed
            ids[target] = nil
            tokens[id] = nil
        }
    }

    private func tuple(_ children: [OpaquePointer?]) -> OpaquePointer? {
        children.withUnsafeBufferPointer { g_variant_new_tuple($0.baseAddress, gsize($0.count)) }
    }

    private func dictEntry(_ key: String, _ value: OpaquePointer?) -> OpaquePointer? {
        g_variant_new_dict_entry(g_variant_new_string(key), g_variant_new_variant(value))
    }
}
