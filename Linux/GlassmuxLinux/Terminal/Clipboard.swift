import CGtk
import CLibghostty
import Foundation

/// libghostty's clipboard callbacks, served from GDK's clipboards. Text only
/// for now: requests for other MIME types complete with no contents.
@MainActor
enum Clipboard {
    static let textMime = "text/plain"

    static func gdkClipboard(_ kind: ghostty_clipboard_e, for pane: TerminalPane) -> OpaquePointer? {
        let display = gtk_widget_get_display(pane.view)
        // Ghostty's "selection" is X11's PRIMARY (select to copy, middle
        // click to paste), as in Ghostty's GTK app.
        return kind == GHOSTTY_CLIPBOARD_STANDARD
            ? gdk_display_get_clipboard(display) : gdk_display_get_primary_clipboard(display)
    }

    /// Finishes a read with the text (or nothing). `state` belongs to
    /// libghostty until it's completed or denied.
    static func complete(
        _ pane: TerminalPane, state: UnsafeMutableRawPointer, text: String?, list: Bool, confirmed: Bool
    ) {
        guard let surface = pane.surface else { return }
        textMime.withCString { mime in
            var available: [UnsafePointer<CChar>?] = text != nil && list ? [mime] : []
            available.withUnsafeMutableBufferPointer { availableBuffer in
                var complete = ghostty_clipboard_complete_s()
                complete.confirmed = confirmed
                if list, !availableBuffer.isEmpty {
                    complete.available = UnsafePointer(
                        UnsafeRawPointer(availableBuffer.baseAddress!).assumingMemoryBound(
                            to: UnsafePointer<CChar>.self))
                    complete.available_len = availableBuffer.count
                }
                guard let text else {
                    ghostty_surface_complete_clipboard_request(surface, &complete, state)
                    return
                }
                var utf8 = Array(text.utf8)
                utf8.withUnsafeMutableBufferPointer { bytes in
                    bytes.baseAddress!.withMemoryRebound(to: CChar.self, capacity: bytes.count) { data in
                        var content = ghostty_clipboard_content_s(mime: mime, data: data, len: bytes.count)
                        withUnsafePointer(to: &content) { contentPointer in
                            complete.contents = contentPointer
                            complete.contents_len = 1
                            ghostty_surface_complete_clipboard_request(surface, &complete, state)
                        }
                    }
                }
            }
        }
    }

    /// The text representation among some clipboard contents.
    static func text(_ contents: UnsafePointer<ghostty_clipboard_content_s>?, count: Int) -> String? {
        guard let contents else { return nil }
        for index in 0..<count {
            let content = contents[index]
            guard String(cString: content.mime).hasPrefix(textMime) else { continue }
            return String(decoding: UnsafeRawBufferPointer(start: content.data, count: content.len), as: UTF8.self)
        }
        return nil
    }

    /// A read waiting for GDK.
    struct PendingRead {
        let pane: TerminalPane
        let state: UnsafeMutableRawPointer
        let wantsText: Bool
        let list: Bool
    }

    static let readCallback: ghostty_runtime_read_clipboard_cb = { userdata, kind, state, mimes, count, list in
        // C pointers aren't Sendable, but libghostty calls this on the main thread.
        nonisolated(unsafe) let (userdata, state, mimes) = (userdata, state, mimes)
        return MainActor.assumeIsolated {
            guard let pane = TerminalPane.from(userdata), let clipboard = gdkClipboard(kind, for: pane) else {
                return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED
            }
            let wantsText = (0..<count).contains { String(cString: mimes[$0]) == textMime }
            let pending = PendingRead(pane: pane, state: state, wantsText: wantsText, list: list)
            let finished: GAsyncReadyCallback = { source, result, data in
                let pending = Box<PendingRead>.take(data)
                var error: UnsafeMutablePointer<GError>?
                let text = gdk_clipboard_read_text_finish(OpaquePointer(source), result, &error)
                if error != nil { g_error_free(error) }
                defer { g_free(text) }
                MainActor.assumeIsolated {
                    Clipboard.complete(
                        pending.pane, state: pending.state, text: text.map { String(cString: $0) },
                        list: pending.list, confirmed: false)
                }
            }
            gdk_clipboard_read_text_async(clipboard, nil, finished, Box(pending).retain())
            return GHOSTTY_CLIPBOARD_READ_STARTED
        }
    }

    /// libghostty wants the user's OK: a paste that could run commands, or
    /// a program reading or writing the clipboard (OSC 52).
    static let confirmCallback: ghostty_runtime_confirm_read_clipboard_cb = { userdata, confirm, state, request in
        nonisolated(unsafe) let (userdata, confirm, state) = (userdata, confirm, state)
        MainActor.assumeIsolated {
            guard let pane = TerminalPane.from(userdata) else { return }
            // The contents are only borrowed for this call.
            let text = Clipboard.text(confirm.pointee.contents, count: confirm.pointee.contents_len)
            let program = confirm.pointee.name.map { String(cString: $0) } ?? "A program"
            let (message, button): (String, String) =
                switch request {
                case GHOSTTY_CLIPBOARD_REQUEST_PASTE:
                    ("Paste this text? It could run commands.", "Paste")
                case GHOSTTY_CLIPBOARD_REQUEST_OSC_52_WRITE, GHOSTTY_CLIPBOARD_REQUEST_KITTY_WRITE:
                    ("\(program) wants to copy text to your clipboard.", "Allow")
                default:
                    ("\(program) wants to read your clipboard.", "Allow")
                }
            showChoice(
                parent: pane.window, message: message, detail: text.map(Self.preview),
                buttons: ["Cancel", button], cancel: 0, default: 0
            ) { choice in
                guard let surface = pane.surface else { return }
                if choice == 1 {
                    complete(pane, state: state, text: text, list: false, confirmed: true)
                } else {
                    ghostty_surface_deny_clipboard_request(surface, state)
                }
            }
        }
    }

    static let writeCallback: ghostty_runtime_write_clipboard_cb = { userdata, kind, contents, count, confirm in
        nonisolated(unsafe) let (userdata, contents) = (userdata, contents)
        MainActor.assumeIsolated {
            guard let pane = TerminalPane.from(userdata), let clipboard = gdkClipboard(kind, for: pane),
                let text = Clipboard.text(contents, count: count)
            else { return }
            guard confirm else {
                gdk_clipboard_set_text(clipboard, text)
                return
            }
            showChoice(
                parent: pane.window, message: "A program wants to copy text to your clipboard.",
                detail: preview(text), buttons: ["Cancel", "Allow"], cancel: 0, default: 0
            ) { choice in
                if choice == 1 { gdk_clipboard_set_text(clipboard, text) }
            }
        }
    }

    /// The start of the text, enough to judge it by.
    static func preview(_ text: String) -> String {
        let limit = 500
        return text.count > limit ? String(text.prefix(limit)) + "…" : text
    }
}
