import CGtk
import Foundation
import GlassmuxCore

/// Asks how to close an agent that has a worktree, as on macOS: the
/// wording is `CloseAgentText` (GlassmuxCore). Uncommitted changes are only
/// discarded on an explicit, destructive choice, and the branch is kept
/// unless the user ticks "delete branch". GtkAlertDialog has no checkbox,
/// hence a window of our own.
@MainActor
final class CloseAgentDialog {
    /// Called once with the chosen cleanup, or nil for Cancel.
    private let completion: (AgentWorkspace.CleanupOptions?) -> Void
    private let window: UnsafeMutablePointer<GtkWidget>
    private let check: UnsafeMutablePointer<GtkWidget>?
    private let dirty: Bool
    private var done = false
    /// Alive while showing (the window's callbacks hold unretained pointers).
    private static var showing: [CloseAgentDialog] = []

    /// What the buttons mean, in the order they're shown.
    private enum Choice { case cancel, keep, close, discard }
    private let choices: [Choice]

    static func ask(
        _ text: CloseAgentText, dirty: Bool, parent: UnsafeMutablePointer<GtkWindow>?,
        completion: @escaping (AgentWorkspace.CleanupOptions?) -> Void
    ) {
        let dialog = CloseAgentDialog(text, dirty: dirty, parent: parent, completion: completion)
        showing.append(dialog)
        gtk_window_present(dialog.window.cast())
    }

    private init(
        _ text: CloseAgentText, dirty: Bool, parent: UnsafeMutablePointer<GtkWindow>?,
        completion: @escaping (AgentWorkspace.CleanupOptions?) -> Void
    ) {
        self.completion = completion
        self.dirty = dirty
        window = gtk_window_new()!
        let gtkWindow: UnsafeMutablePointer<GtkWindow> = window.cast()
        gtk_window_set_title(gtkWindow, "Close Agent")
        gtk_window_set_modal(gtkWindow, 1)
        gtk_window_set_transient_for(gtkWindow, parent)
        gtk_window_set_resizable(gtkWindow, 0)
        gtk_window_set_default_size(gtkWindow, 460, -1)

        let content = gtk_box_new(GTK_ORIENTATION_VERTICAL, 12)!
        for set in [gtk_widget_set_margin_start, gtk_widget_set_margin_end, gtk_widget_set_margin_top] {
            set(content, 20)
        }
        gtk_widget_set_margin_bottom(content, 18)
        let title = gtk_label_new(text.title)!
        gtk_widget_add_css_class(title, "title-3")
        let message = gtk_label_new(text.message)!
        for label in [title, message] {
            gtk_label_set_wrap(label.cast(), 1)
            gtk_label_set_max_width_chars(label.cast(), 52)
            gtk_label_set_xalign(label.cast(), 0)
            gtk_box_append(content.cast(), label)
        }
        check = text.deleteBranchLabel.map { gtk_check_button_new_with_label($0)! }
        if let check { gtk_box_append(content.cast(), check) }

        // Dirty: keeping is the default and discarding is marked dangerous.
        choices = dirty ? [.cancel, .discard, .keep] : [.cancel, .keep, .close]
        let buttons = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8)!
        gtk_widget_set_halign(buttons, GTK_ALIGN_END)
        gtk_widget_set_margin_top(buttons, 6)
        gtk_box_append(content.cast(), buttons)
        gtk_window_set_child(gtkWindow, content)

        let data = Unmanaged.passUnretained(self).toOpaque()
        for (index, choice) in choices.enumerated() {
            let label =
                switch choice {
                case .cancel: "Cancel"
                case .keep: "Keep Worktree"
                case .close: "Close"
                case .discard: "Discard Changes"
                }
            let button = gtk_button_new_with_label(label)!
            if choice == .discard { gtk_widget_add_css_class(button, "destructive-action") }
            if choice == (dirty ? .keep : .close) {
                gtk_widget_add_css_class(button, "suggested-action")
                gtk_window_set_default_widget(gtkWindow, button)
            }
            gtk_widget_set_name(button, "\(index)")
            typealias Clicked = @convention(c) (UnsafeMutablePointer<GtkWidget>?, gpointer?) -> Void
            let clicked: Clicked = { button, data in
                let index = Int(String(cString: gtk_widget_get_name(button!))) ?? 0
                MainActor.assumeIsolated {
                    Unmanaged<CloseAgentDialog>.fromOpaque(data!).takeUnretainedValue().finish(index)
                }
            }
            connectSignal(button.raw, "clicked", clicked, data: data)
            gtk_box_append(buttons.cast(), button)
        }

        typealias CloseHandler = @convention(c) (gpointer?, gpointer?) -> gboolean
        let closeRequest: CloseHandler = { _, data in
            MainActor.assumeIsolated { Unmanaged<CloseAgentDialog>.fromOpaque(data!).takeUnretainedValue().finish(0) }
            return 1
        }
        connectSignal(window.raw, "close-request", closeRequest, data: data)
        let keys = gtk_event_controller_key_new()!
        typealias KeyHandler = @convention(c) (OpaquePointer?, guint, guint, GdkModifierType, gpointer?) -> gboolean
        let pressed: KeyHandler = { _, keyval, _, _, data in
            guard keyval == 0xff1b else { return 0 }  // GDK_KEY_Escape
            MainActor.assumeIsolated { Unmanaged<CloseAgentDialog>.fromOpaque(data!).takeUnretainedValue().finish(0) }
            return 1
        }
        connectSignal(UnsafeMutableRawPointer(keys), "key-pressed", pressed, data: data)
        gtk_widget_add_controller(window, keys)
    }

    private func finish(_ index: Int) {
        guard !done else { return }
        done = true
        let deleteBranch = check.map { gtk_check_button_get_active($0.cast()) != 0 } ?? false
        let options: AgentWorkspace.CleanupOptions? =
            switch choices[index] {
            case .cancel: nil
            case .keep: .init(keepWorktree: true)
            case .close: .init(deleteBranch: deleteBranch)
            case .discard: .init(force: true, deleteBranch: deleteBranch)
            }
        gtk_window_destroy(window.cast())
        Self.showing.removeAll { $0 === self }
        completion(options)
    }
}
