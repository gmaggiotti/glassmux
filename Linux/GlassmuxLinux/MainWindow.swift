import CGtk
import CLibghostty
import Foundation
import GlassmuxCore
import Gtk

/// The window: a header bar, the workspace sidebar, and the selected
/// workspace's panes.
///
/// Shortcuts (`LinuxShortcuts`) are checked in the capture phase, before
/// the focused terminal sees the key, so they work from the sidebar too and
/// win over the user's Ghostty keybinds. The menu shows them.
@MainActor
final class MainWindow {
    /// Every window, kept alive while the app runs (C callbacks point at them).
    static var all: [MainWindow] = []

    let window: ApplicationWindow
    let workspaces = WorkspaceController()
    private let paned: UnsafeMutablePointer<GtkWidget>
    private let titleLabel: UnsafeMutablePointer<GtkWidget>
    private let subtitleLabel: UnsafeMutablePointer<GtkWidget>
    /// Set once the user agreed to close with programs still running.
    private var closeConfirmed = false

    var gtkWindow: UnsafeMutablePointer<GtkWindow> {
        UnsafeMutablePointer(OpaquePointer(window.gobjectPointer))
    }

    init(window: ApplicationWindow) {
        self.window = window
        paned = gtk_paned_new(GTK_ORIENTATION_HORIZONTAL)!
        titleLabel = gtk_label_new("glassmux")!
        subtitleLabel = gtk_label_new(nil)!
        window.title = "glassmux"
        gtk_window_set_default_size(gtkWindow, 1200, 760)

        workspaces.window = gtkWindow
        gtk_paned_set_start_child(paned.cast(), workspaces.sidebar.widget)
        gtk_paned_set_end_child(paned.cast(), workspaces.widget)
        gtk_paned_set_resize_start_child(paned.cast(), 0)
        gtk_paned_set_shrink_start_child(paned.cast(), 0)
        gtk_paned_set_shrink_end_child(paned.cast(), 0)
        gtk_paned_set_position(paned.cast(), 240)
        gtk_widget_set_size_request(workspaces.sidebar.widget, 170, -1)
        gtk_window_set_child(gtkWindow, paned)
        gtk_window_set_titlebar(gtkWindow, makeHeaderBar())

        workspaces.onTitleChange = { [weak self] title, subtitle in self?.setTitle(title, subtitle) }
        workspaces.onToggleSidebar = { [weak self] in self?.toggleSidebar() }
        workspaces.onRevealSidebar = { [weak self] in
            guard let self else { return }
            gtk_widget_set_visible(self.workspaces.sidebar.widget, 1)
        }
        workspaces.onEmpty = { [weak self] in
            guard let self else { return }
            self.closeConfirmed = true
            self.closeRequested()
        }
        window.notifyIsActive = { active in
            if let app = GhosttyRuntime.shared.app { ghostty_app_set_focus(app, active) }
        }
        Appearance.shared.onChange = { [weak self] scheme in
            self?.workspaces.setColorScheme(scheme)
        }
        addActions()
        addShortcutController()

        // We always handle close-request and destroy the window ourselves:
        // swift-cross-ui connects a handler to it that returns void, so the
        // signal's gboolean result is garbage and often reads as "handled".
        typealias CloseHandler = @convention(c) (gpointer?, gpointer?) -> gboolean
        let closeRequest: CloseHandler = { _, data in
            MainActor.assumeIsolated {
                Unmanaged<MainWindow>.fromOpaque(data!).takeUnretainedValue().closeRequested()
            }
            return 1
        }
        connectSignal(
            gtkWindow.raw, "close-request", closeRequest, data: Unmanaged.passUnretained(self).toOpaque())
    }

    func show() {
        gtk_window_present(gtkWindow)
        workspaces.startSocketServer()
        if !workspaces.restoreSession() { workspaces.newWorkspace() }
        showConfigIssues()
    }

    private func setTitle(_ title: String, _ subtitle: String) {
        window.title = subtitle.isEmpty ? title : "\(title) — \(subtitle)"
        gtk_label_set_text(titleLabel.cast(), title)
        gtk_label_set_text(subtitleLabel.cast(), subtitle)
        gtk_widget_set_visible(subtitleLabel, subtitle.isEmpty ? 0 : 1)
    }

    private func toggleSidebar() {
        let sidebar = workspaces.sidebar.widget
        let hiding = gtk_widget_get_visible(sidebar) != 0
        gtk_widget_set_visible(sidebar, hiding ? 0 : 1)
        if hiding { workspaces.render() }  // focus may have been in the sidebar
    }

    /// Closes the window, after asking if any terminal is running a program
    /// other than its idle shell, as Ghostty does.
    private func closeRequested() {
        let busy = workspaces.busyPanes(workspaces.allPanes)
        guard closeConfirmed || busy.isEmpty else {
            let (message, button) = WorkspaceController.confirmation(.window)
            showChoice(
                parent: gtkWindow, message: message,
                detail: busy.count == 1
                    ? "A program is still running in a terminal. Quitting ends it."
                    : "Programs are still running in \(busy.count) terminals. Quitting ends them.",
                buttons: ["Cancel", button], cancel: 0, default: 0
            ) { [weak self] choice in
                guard let self, choice == 1 else { return }
                self.closeConfirmed = true
                self.closeRequested()
            }
            return
        }
        // Destroying the window sends the focused terminal focus-leave, so
        // the panes (their surfaces and input methods) must still be there.
        gtk_window_destroy(gtkWindow)
        workspaces.closeAll()
        MainWindow.all.removeAll { $0 === self }
    }

    private func showConfigIssues() {
        let issues = GhosttyRuntime.shared.configIssues
        guard !issues.isEmpty else { return }
        showChoice(
            parent: gtkWindow, message: "Some Ghostty config lines were skipped",
            detail: issues.map { "• \($0)" }.joined(separator: "\n"), buttons: ["OK"], cancel: 0, default: 0
        ) { _ in }
    }

    // MARK: - Header bar and menu

    private func makeHeaderBar() -> UnsafeMutablePointer<GtkWidget> {
        let bar = gtk_header_bar_new()!
        let titles = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        gtk_widget_set_valign(titles, GTK_ALIGN_CENTER)
        gtk_widget_add_css_class(titleLabel, "title")
        gtk_widget_add_css_class(subtitleLabel, "glassmux-subtitle")
        gtk_widget_add_css_class(subtitleLabel, "dim-label")
        for label in [titleLabel, subtitleLabel] {
            gtk_label_set_ellipsize(label.cast(), PANGO_ELLIPSIZE_END)
            gtk_label_set_single_line_mode(label.cast(), 1)
            gtk_label_set_max_width_chars(label.cast(), 60)
            gtk_box_append(titles.cast(), label)
        }
        gtk_widget_set_visible(subtitleLabel, 0)
        gtk_header_bar_set_title_widget(bar.cast(), titles)

        gtk_header_bar_pack_start(
            bar.cast(), button("sidebar-show-symbolic", .toggleSidebar, action: "toggle-sidebar"))
        gtk_header_bar_pack_start(
            bar.cast(), button("tab-new-symbolic", .newWorkspace, action: "new-workspace"))
        let newAgent = button(nil, .newAgent, action: "new-agent")
        gtk_button_set_child(newAgent.cast(), gtk_image_new_from_paintable(Styles.robot(color: Styles.quiet)))
        gtk_header_bar_pack_start(bar.cast(), newAgent)

        let menuButton = gtk_menu_button_new()!
        gtk_menu_button_set_icon_name(menuButton.cast(), "open-menu-symbolic")
        gtk_menu_button_set_menu_model(menuButton.cast(), makeMenu())
        gtk_widget_set_tooltip_text(menuButton, "Main Menu")
        gtk_header_bar_pack_end(bar.cast(), menuButton)
        gtk_header_bar_pack_end(bar.cast(), button("view-fullscreen-symbolic", .toggleZoom, action: "zoom-pane"))
        return bar
    }

    private func button(_ icon: String?, _ command: WorkspaceCommand, action: String)
        -> UnsafeMutablePointer<GtkWidget>
    {
        let button = icon.map { gtk_button_new_from_icon_name($0)! } ?? gtk_button_new()!
        let shortcut = LinuxShortcuts.chord(for: command).map { " (\($0.label))" } ?? ""
        gtk_widget_set_tooltip_text(button, command.title.replacingOccurrences(of: "…", with: "") + shortcut)
        gtk_actionable_set_action_name(OpaquePointer(button), "glassmux.\(action)")
        return button
    }

    /// The menu's commands, by section, with the action names they use.
    private static let menuSections: [[(action: String, command: WorkspaceCommand)]] = [
        [
            ("new-workspace", .newWorkspace), ("rename-workspace", .renameWorkspace),
            ("close-pane", .closePane), ("close-workspace", .closeWorkspace),
        ],
        [
            ("split-right", .split(.right)), ("split-down", .split(.down)), ("zoom-pane", .toggleZoom),
            ("equalize-panes", .equalize),
        ],
        [
            ("next-workspace", .nextWorkspace), ("previous-workspace", .previousWorkspace),
            ("toggle-sidebar", .toggleSidebar),
        ],
        [("new-agent", .newAgent), ("jump-to-waiting-agent", .jumpToWaitingAgent)],
        [("quit", .quit)],
    ]

    private func makeMenu() -> UnsafeMutablePointer<GMenuModel> {
        let menu = g_menu_new()!
        for section in Self.menuSections {
            let part = g_menu_new()!
            for (action, command) in section {
                let item = g_menu_item_new(command.title, "glassmux.\(action)")!
                if let accel = LinuxShortcuts.chord(for: command).flatMap(gtkAccelerator) {
                    g_menu_item_set_attribute_value(item, "accel", g_variant_new_string(accel))
                }
                g_menu_append_item(part, item)
                g_object_unref(UnsafeMutableRawPointer(item))
            }
            g_menu_append_section(menu, nil, UnsafeMutablePointer<GMenuModel>(part))
            g_object_unref(UnsafeMutableRawPointer(part))
        }
        return UnsafeMutablePointer(menu)
    }

    /// One `GSimpleAction` per menu command, in the window's "glassmux" group.
    private func addActions() {
        let group = g_simple_action_group_new()!
        for (action, command) in Self.menuSections.joined() {
            let simple = g_simple_action_new(action, nil)!
            typealias Activate = @convention(c) (gpointer?, gpointer?, gpointer?) -> Void
            let activated: Activate = { _, _, data in
                MainActor.assumeIsolated {
                    let (window, command) = Unmanaged<Box<(MainWindow, WorkspaceCommand)>>.fromOpaque(data!)
                        .takeUnretainedValue().value
                    window.workspaces.perform(command)
                }
            }
            // Lives as long as the app: one small box per action.
            let box = Unmanaged.passRetained(Box((self, command))).toOpaque()
            connectSignal(UnsafeMutableRawPointer(simple), "activate", activated, data: box)
            g_action_map_add_action(OpaquePointer(group), simple)
            g_object_unref(UnsafeMutableRawPointer(simple))
        }
        gtk_widget_insert_action_group(gtkWindow.cast(), "glassmux", OpaquePointer(group))
        g_object_unref(UnsafeMutableRawPointer(group))
    }

    // MARK: - Shortcuts

    private func addShortcutController() {
        let keys = gtk_event_controller_key_new()!
        gtk_event_controller_set_propagation_phase(keys, GTK_PHASE_CAPTURE)
        typealias KeyHandler = @convention(c) (OpaquePointer?, guint, guint, GdkModifierType, gpointer?) -> gboolean
        let pressed: KeyHandler = { controller, _, _, _, data in
            MainActor.assumeIsolated {
                let main = Unmanaged<MainWindow>.fromOpaque(data!).takeUnretainedValue()
                guard let event = gtk_event_controller_get_current_event(controller),
                    let command = LinuxShortcuts.command(
                        for: keyChords(event: event, display: gtk_widget_get_display(main.gtkWindow.cast())))
                else { return 0 }
                main.workspaces.perform(command)
                return 1
            }
        }
        connectSignal(
            UnsafeMutableRawPointer(keys), "key-pressed", pressed, data: Unmanaged.passUnretained(self).toOpaque())
        gtk_widget_add_controller(gtkWindow.cast(), keys)
    }
}

/// A chord in GTK's accelerator syntax ("<Control><Shift>o"), for menus.
func gtkAccelerator(_ chord: KeyChord) -> String? {
    var out = ""
    if chord.modifiers.contains(.ctrl) { out += "<Control>" }
    if chord.modifiers.contains(.alt) { out += "<Alt>" }
    if chord.modifiers.contains(.shift) { out += "<Shift>" }
    if chord.modifiers.contains(.super) { out += "<Super>" }
    switch chord.key {
    case .enter: out += "Return"
    case let .arrow(direction): out += direction.name
    case let .character(character):
        let names: [Character: String] = ["=": "equal", "[": "bracketleft", "]": "bracketright"]
        out += names[character] ?? String(character)
    }
    return out
}
