import CGtk
import Foundation
import GlassmuxCore

/// The New Agent dialog: the macOS sheet's fields in a modal GTK window.
/// `NewAgentForm` (GlassmuxCore) holds the state and rules; this only
/// shows them and reads the widgets back.
@MainActor
final class NewAgentDialog {
    var onStart: ((NewAgentForm.Request) -> Void)?
    var onClose: (() -> Void)?

    private var form: NewAgentForm
    private let window: UnsafeMutablePointer<GtkWidget>
    private let nameEntry: UnsafeMutablePointer<GtkWidget>
    private let nameProblem: UnsafeMutablePointer<GtkWidget>
    private let kindDropDown: UnsafeMutablePointer<GtkWidget>
    private let commandEntry: UnsafeMutablePointer<GtkWidget>
    private let placementDropDown: UnsafeMutablePointer<GtkWidget>
    private let folderLabel: UnsafeMutablePointer<GtkWidget>
    private let worktreeCheck: UnsafeMutablePointer<GtkWidget>
    private let note: UnsafeMutablePointer<GtkWidget>
    private let prompt: UnsafeMutablePointer<GtkWidget>
    private let error: UnsafeMutablePointer<GtkWidget>
    private let spinner: UnsafeMutablePointer<GtkWidget>
    private let startButton: UnsafeMutablePointer<GtkWidget>
    private var working = false
    private var closed = false

    init(form: NewAgentForm, parent: UnsafeMutablePointer<GtkWindow>?) {
        self.form = form
        window = gtk_window_new()!
        g_object_ref_sink(window.raw)
        let gtkWindow: UnsafeMutablePointer<GtkWindow> = window.cast()
        gtk_window_set_title(gtkWindow, "New Agent")
        gtk_window_set_modal(gtkWindow, 1)
        gtk_window_set_transient_for(gtkWindow, parent)
        gtk_window_set_default_size(gtkWindow, 540, -1)
        gtk_window_set_resizable(gtkWindow, 0)

        let grid = gtk_grid_new()!
        gtk_grid_set_row_spacing(grid.cast(), 8)
        gtk_grid_set_column_spacing(grid.cast(), 12)
        for set in [gtk_widget_set_margin_start, gtk_widget_set_margin_end, gtk_widget_set_margin_top] {
            set(grid, 18)
        }

        nameEntry = gtk_entry_new()!
        gtk_entry_set_placeholder_text(nameEntry.cast(), "fix-login")
        gtk_entry_set_activates_default(nameEntry.cast(), 1)
        gtk_widget_set_hexpand(nameEntry, 1)
        nameProblem = Self.caption(error: true)

        kindDropDown = withCStrings(NewAgentForm.Kind.allCases.map(\.rawValue)) { gtk_drop_down_new_from_strings($0) }!
        commandEntry = gtk_entry_new()!
        gtk_entry_set_placeholder_text(commandEntry.cast(), "aider --model sonnet")
        gtk_entry_set_activates_default(commandEntry.cast(), 1)

        placementDropDown =
            withCStrings(NewAgentForm.Placement.allCases.map(\.rawValue)) { gtk_drop_down_new_from_strings($0) }!
        gtk_widget_set_tooltip_text(
            placementDropDown, "Run several agents side by side in this workspace by opening them in a split")

        folderLabel = gtk_label_new(nil)!
        gtk_label_set_ellipsize(folderLabel.cast(), PANGO_ELLIPSIZE_START)
        gtk_label_set_xalign(folderLabel.cast(), 0)
        gtk_widget_set_hexpand(folderLabel, 1)
        gtk_widget_add_css_class(folderLabel, "dim-label")
        let chooseButton = gtk_button_new_with_label("Choose…")!
        let folderRow = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8)!
        gtk_box_append(folderRow.cast(), folderLabel)
        gtk_box_append(folderRow.cast(), chooseButton)

        worktreeCheck = gtk_check_button_new_with_label("Use a git worktree (own folder and branch)")!
        note = Self.caption(error: false)

        prompt = gtk_text_view_new()!
        gtk_text_view_set_monospace(prompt.cast(), 1)
        gtk_text_view_set_wrap_mode(prompt.cast(), GTK_WRAP_WORD_CHAR)
        gtk_text_view_set_left_margin(prompt.cast(), 6)
        gtk_text_view_set_top_margin(prompt.cast(), 6)
        let promptScroller = gtk_scrolled_window_new()!
        gtk_scrolled_window_set_child(promptScroller.cast(), prompt)
        gtk_scrolled_window_set_min_content_height(promptScroller.cast(), 100)
        gtk_scrolled_window_set_has_frame(promptScroller.cast(), 1)

        error = Self.caption(error: true)
        gtk_widget_remove_css_class(error, "caption")

        var row: gint = 0
        func add(_ label: String?, _ widget: UnsafeMutablePointer<GtkWidget>) {
            if let label {
                let title = gtk_label_new(label)!
                gtk_label_set_xalign(title.cast(), 1)
                gtk_widget_set_valign(title, GTK_ALIGN_BASELINE_CENTER)
                gtk_grid_attach(grid.cast(), title, 0, row, 1, 1)
            }
            gtk_grid_attach(grid.cast(), widget, 1, row, 1, 1)
            row += 1
        }
        add("Name", nameEntry)
        add(nil, nameProblem)
        add("Agent", kindDropDown)
        add("Command", commandEntry)
        add("Open in", placementDropDown)
        add("Folder", folderRow)
        add(nil, worktreeCheck)
        add(nil, note)
        let promptTitle = gtk_label_new("Prompt (optional)")!
        gtk_label_set_xalign(promptTitle.cast(), 0)
        gtk_widget_set_margin_top(promptTitle, 6)
        gtk_grid_attach(grid.cast(), promptTitle, 0, row, 2, 1)
        row += 1
        gtk_grid_attach(grid.cast(), promptScroller, 0, row, 2, 1)
        row += 1
        gtk_grid_attach(grid.cast(), error, 0, row, 2, 1)

        spinner = gtk_spinner_new()!
        let cancelButton = gtk_button_new_with_label("Cancel")!
        startButton = gtk_button_new_with_label("Start Agent")!
        gtk_widget_add_css_class(startButton, "suggested-action")
        let buttons = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8)!
        gtk_widget_set_halign(buttons, GTK_ALIGN_END)
        for child in [spinner, cancelButton, startButton] { gtk_box_append(buttons.cast(), child) }

        let content = gtk_box_new(GTK_ORIENTATION_VERTICAL, 12)!
        gtk_box_append(content.cast(), grid)
        gtk_widget_set_margin_start(buttons, 18)
        gtk_widget_set_margin_end(buttons, 18)
        gtk_widget_set_margin_bottom(buttons, 18)
        gtk_box_append(content.cast(), buttons)
        gtk_window_set_child(gtkWindow, content)
        gtk_window_set_default_widget(gtkWindow, startButton)

        gtk_editable_set_text(nameEntry.cast(), form.name)
        gtk_check_button_set_active(worktreeCheck.cast(), form.useWorktree ? 1 : 0)
        gtk_widget_set_sensitive(placementDropDown, form.canSplit ? 1 : 0)
        connectSignals(chooseButton: chooseButton, cancelButton: cancelButton)
        refresh()
    }

    private static func caption(error: Bool) -> UnsafeMutablePointer<GtkWidget> {
        let label = gtk_label_new(nil)!
        gtk_widget_add_css_class(label, "caption")
        gtk_widget_add_css_class(label, error ? "error" : "dim-label")
        gtk_label_set_xalign(label.cast(), 0)
        gtk_label_set_wrap(label.cast(), 1)
        gtk_label_set_max_width_chars(label.cast(), 50)
        return label
    }

    func present() {
        gtk_window_present(window.cast())
        gtk_widget_grab_focus(nameEntry)
    }

    func close() {
        guard !closed else { return }
        closed = true
        gtk_window_destroy(window.cast())
        g_object_unref(window.raw)
        onClose?()
    }

    func setWorking(_ working: Bool) {
        self.working = working
        if working { gtk_spinner_start(spinner.cast()) } else { gtk_spinner_stop(spinner.cast()) }
        refresh()
    }

    func showError(_ message: String) {
        gtk_label_set_text(error.cast(), message)
        gtk_widget_set_visible(error, 1)
    }

    // MARK: - Reading the widgets

    /// Copies every widget into the form, then shows what follows from it.
    private func changed() {
        form.name = text(nameEntry).trimmingCharacters(in: .whitespaces)
        form.kind = NewAgentForm.Kind.allCases[Int(gtk_drop_down_get_selected(kindDropDown.cast()))]
        form.customCommand = text(commandEntry)
        form.placement = NewAgentForm.Placement.allCases[Int(gtk_drop_down_get_selected(placementDropDown.cast()))]
        form.useWorktree = gtk_check_button_get_active(worktreeCheck.cast()) != 0
        refresh()
    }

    private func refresh() {
        gtk_label_set_text(nameProblem.cast(), form.nameProblem ?? "")
        gtk_widget_set_visible(nameProblem, form.nameProblem == nil ? 0 : 1)
        gtk_widget_set_visible(commandEntry, form.kind == .custom ? 1 : 0)
        if let parent = gtk_widget_get_prev_sibling(commandEntry) {
            gtk_widget_set_visible(parent, form.kind == .custom ? 1 : 0)
        }
        gtk_label_set_text(folderLabel.cast(), form.tilde(form.directory.path))
        gtk_widget_set_sensitive(worktreeCheck, form.repoRoot == nil ? 0 : 1)
        gtk_label_set_text(note.cast(), form.placementNote)
        gtk_widget_set_sensitive(startButton, form.canCreate && !working ? 1 : 0)
        if gtk_label_get_text(error.cast()).map({ String(cString: $0).isEmpty }) ?? true {
            gtk_widget_set_visible(error, 0)
        }
    }

    private func start() {
        guard !working else { return }
        var request = form.request
        let buffer = gtk_text_view_get_buffer(prompt.cast())
        var begin = GtkTextIter()
        var end = GtkTextIter()
        gtk_text_buffer_get_bounds(buffer, &begin, &end)
        if let chars = gtk_text_buffer_get_text(buffer, &begin, &end, 0) {
            form.prompt = String(cString: chars)
            g_free(chars)
            request = form.request
        }
        guard let request else { return }
        gtk_label_set_text(error.cast(), "")
        gtk_widget_set_visible(error, 0)
        onStart?(request)
    }

    private func chooseFolder() {
        let dialog = gtk_file_dialog_new()
        gtk_file_dialog_set_title(dialog, "Choose a Folder")
        let folder = g_file_new_for_path(form.directory.path)
        gtk_file_dialog_set_initial_folder(dialog, folder)
        g_object_unref(folder.map { UnsafeMutableRawPointer($0) })
        let done: GAsyncReadyCallback = { source, result, data in
            var error: UnsafeMutablePointer<GError>?
            let file = gtk_file_dialog_select_folder_finish(OpaquePointer(source), result, &error)
            if let error { g_error_free(error) }  // cancelled
            let path = file.flatMap { g_file_get_path($0) }
            let chosen = path.map { String(cString: $0) }
            g_free(path)
            if let file { g_object_unref(UnsafeMutableRawPointer(file)) }
            g_object_unref(source)
            nonisolated(unsafe) let data = data
            MainActor.assumeIsolated {
                let dialog = Unmanaged<NewAgentDialog>.fromOpaque(data!).takeRetainedValue()
                guard let chosen, !dialog.closed else { return }
                dialog.form.setDirectory(URL(fileURLWithPath: chosen))
                dialog.refresh()
            }
        }
        gtk_file_dialog_select_folder(
            dialog, window.cast(), nil, done, Unmanaged.passRetained(self).toOpaque())
    }

    private func text(_ entry: UnsafeMutablePointer<GtkWidget>) -> String {
        gtk_editable_get_text(entry.cast()).map { String(cString: $0) } ?? ""
    }

    // MARK: - Signals

    private func connectSignals(
        chooseButton: UnsafeMutablePointer<GtkWidget>, cancelButton: UnsafeMutablePointer<GtkWidget>
    ) {
        let data = Unmanaged.passUnretained(self).toOpaque()
        typealias Handler = @convention(c) (gpointer?, gpointer?) -> Void
        typealias NotifyHandler = @convention(c) (gpointer?, gpointer?, gpointer?) -> Void
        func dialog(_ data: gpointer?) -> NewAgentDialog {
            Unmanaged<NewAgentDialog>.fromOpaque(data!).takeUnretainedValue()
        }
        let changed: Handler = { _, data in MainActor.assumeIsolated { dialog(data).changed() } }
        let notified: NotifyHandler = { _, _, data in MainActor.assumeIsolated { dialog(data).changed() } }
        for entry in [nameEntry, commandEntry] { connectSignal(entry.raw, "changed", changed, data: data) }
        for dropDown in [kindDropDown, placementDropDown] {
            connectSignal(dropDown.raw, "notify::selected", notified, data: data)
        }
        connectSignal(worktreeCheck.raw, "toggled", changed, data: data)
        let choose: Handler = { _, data in MainActor.assumeIsolated { dialog(data).chooseFolder() } }
        connectSignal(chooseButton.raw, "clicked", choose, data: data)
        let cancel: Handler = { _, data in MainActor.assumeIsolated { dialog(data).close() } }
        connectSignal(cancelButton.raw, "clicked", cancel, data: data)
        let start: Handler = { _, data in MainActor.assumeIsolated { dialog(data).start() } }
        connectSignal(startButton.raw, "clicked", start, data: data)

        // The title bar's close button.
        typealias CloseHandler = @convention(c) (gpointer?, gpointer?) -> gboolean
        let closeRequest: CloseHandler = { _, data in
            MainActor.assumeIsolated { dialog(data).close() }
            return 1
        }
        connectSignal(window.raw, "close-request", closeRequest, data: data)

        // Escape cancels, as in any dialog.
        let keys = gtk_event_controller_key_new()!
        typealias KeyHandler = @convention(c) (OpaquePointer?, guint, guint, GdkModifierType, gpointer?) -> gboolean
        let pressed: KeyHandler = { _, keyval, _, _, data in
            guard keyval == 0xff1b else { return 0 }  // GDK_KEY_Escape
            MainActor.assumeIsolated { dialog(data).close() }
            return 1
        }
        connectSignal(UnsafeMutableRawPointer(keys), "key-pressed", pressed, data: data)
        gtk_widget_add_controller(window, keys)
    }
}
