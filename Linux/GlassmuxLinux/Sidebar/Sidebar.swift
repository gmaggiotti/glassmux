import CGtk
import Foundation
import GlassmuxCore

/// What one sidebar row shows. `WorkspaceController` builds these from the
/// model; the sidebar only draws them and reports clicks.
struct SidebarRow: Equatable {
    let id: WorkspaceID
    var name: String
    /// The focused pane's directory, abbreviated with ~.
    var detail: String
    var paneCount: Int
    var position: Int
    /// Workspace-level report detail, if any.
    var statusDetail: String
    var attention: Attention?
    var agents: [SidebarAgentRow]

    /// A workspace that is just one agent of the same name: show the agent
    /// inline instead of as a child row (as on macOS).
    var soloAgent: SidebarAgentRow? {
        agents.count == 1 && agents[0].name == name ? agents[0] : nil
    }
}

struct SidebarAgentRow: Equatable {
    let pane: PaneID
    var name: String
    var status: AgentStatus
    var detail: String
    var age: String
    /// "blocked", "done", "idle" …
    var label: String
    var attention: Attention?
    var branch: String?
    var focused: Bool
    /// Restart Agent resumes its conversation.
    var resumes: Bool
}

/// The workspace list: a `GtkListBox` of workspaces with their agents as
/// child rows, and a New Workspace button. Right-click a workspace to
/// rename or close it.
@MainActor
final class Sidebar {
    enum Item: Hashable {
        case workspace(WorkspaceID)
        case agent(WorkspaceID, PaneID)
    }

    let widget: UnsafeMutablePointer<GtkWidget>
    var onSelect: ((WorkspaceID) -> Void)?
    var onFocusAgent: ((WorkspaceID, PaneID) -> Void)?
    /// Returns why the name was refused, or nil if it was taken.
    var onRename: ((WorkspaceID, String) -> String?)?
    var onClose: ((WorkspaceID) -> Void)?
    var onNew: (() -> Void)?
    var onAgentAction: ((PaneID, AgentAction) -> Void)?

    private let list: UnsafeMutablePointer<GtkWidget>
    private var items: [Item] = []
    private var rows: [Item: SidebarRowView] = [:]
    /// Set while we change the selection ourselves.
    private var updating = false

    init() {
        widget = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        g_object_ref_sink(widget.raw)
        list = gtk_list_box_new()!
        gtk_widget_add_css_class(list, "navigation-sidebar")
        gtk_list_box_set_selection_mode(list.cast(), GTK_SELECTION_SINGLE)
        let scroller = gtk_scrolled_window_new()!
        gtk_scrolled_window_set_policy(scroller.cast(), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_scrolled_window_set_child(scroller.cast(), list)
        gtk_widget_set_vexpand(scroller, 1)
        gtk_box_append(widget.cast(), scroller)

        let footer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
        gtk_widget_set_margin_start(footer, 6)
        gtk_widget_set_margin_end(footer, 6)
        gtk_widget_set_margin_top(footer, 6)
        gtk_widget_set_margin_bottom(footer, 6)
        let newButton = gtk_button_new()!
        let content = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
        gtk_box_append(content.cast(), gtk_image_new_from_icon_name("list-add-symbolic"))
        gtk_box_append(content.cast(), gtk_label_new("New Workspace"))
        gtk_button_set_child(newButton.cast(), content)
        gtk_widget_add_css_class(newButton, "flat")
        if let chord = Shortcuts.table.chord(for: .newWorkspace) {
            gtk_widget_set_tooltip_text(newButton, "New Workspace (\(chord.label))")
        }
        gtk_box_append(footer.cast(), newButton)
        gtk_box_append(widget.cast(), footer)

        let data = Unmanaged.passUnretained(self).toOpaque()
        typealias Clicked = @convention(c) (gpointer?, gpointer?) -> Void
        let clicked: Clicked = { _, data in
            MainActor.assumeIsolated { Unmanaged<Sidebar>.fromOpaque(data!).takeUnretainedValue().onNew?() }
        }
        connectSignal(newButton.raw, "clicked", clicked, data: data)

        typealias RowHandler = @convention(c) (gpointer?, UnsafeMutablePointer<GtkListBoxRow>?, gpointer?) -> Void
        let activated: RowHandler = { _, row, data in
            MainActor.assumeIsolated {
                Unmanaged<Sidebar>.fromOpaque(data!).takeUnretainedValue().activated(row)
            }
        }
        connectSignal(list.raw, "row-activated", activated, data: data)
    }

    /// Shows `rows`, highlighting `selected`.
    func update(_ newRows: [SidebarRow], selected: Item?) {
        var newItems: [Item] = []
        for row in newRows {
            newItems.append(.workspace(row.id))
            if row.soloAgent == nil {
                newItems += row.agents.map { .agent(row.id, $0.pane) }
            }
        }
        if newItems != items { rebuild(newItems) }
        for row in newRows {
            rows[.workspace(row.id)]?.showWorkspace(row)
            guard row.soloAgent == nil else { continue }
            for agent in row.agents { rows[.agent(row.id, agent.pane)]?.showAgent(agent, title: nil) }
        }
        updating = true
        if let selected, let row = rows[selected] {
            gtk_list_box_select_row(list.cast(), row.row.cast())
        } else {
            gtk_list_box_unselect_all(list.cast())
        }
        updating = false
    }

    /// Opens the rename field on a workspace's row.
    func startRename(_ id: WorkspaceID) {
        guard let row = rows[.workspace(id)] else { return }
        row.startRename()
    }

    private func rebuild(_ newItems: [Item]) {
        for row in rows.values {
            row.releasePopover()
            gtk_list_box_remove(list.cast(), row.row)
        }
        rows = [:]
        for item in newItems {
            let row = SidebarRowView(item: item)
            row.onRename = { [weak self] name in
                guard case let .workspace(id) = item else { return nil }
                return self?.onRename?(id, name)
            }
            row.onClose = { [weak self] in
                if case let .workspace(id) = item { self?.onClose?(id) }
            }
            row.onAgentAction = { [weak self] pane, action in self?.onAgentAction?(pane, action) }
            rows[item] = row
            gtk_list_box_append(list.cast(), row.row)
        }
        items = newItems
    }

    private func activated(_ row: UnsafeMutablePointer<GtkListBoxRow>?) {
        guard !updating, let row else { return }
        let index = Int(gtk_list_box_row_get_index(row))
        guard items.indices.contains(index) else { return }
        switch items[index] {
        case let .workspace(id): onSelect?(id)
        case let .agent(ws, pane): onFocusAgent?(ws, pane)
        }
    }
}

/// One row: a workspace (terminal icon, name, shortcut, directory) or an
/// agent (robot tinted by status, name, "status · age", what it's doing,
/// branch). Right-click for the workspace's or agent's actions.
@MainActor
private final class SidebarRowView {
    let row: UnsafeMutablePointer<GtkWidget>
    var onRename: ((String) -> String?)?
    var onClose: (() -> Void)?
    var onAgentAction: ((PaneID, AgentAction) -> Void)?

    private let item: Sidebar.Item
    private let icon: UnsafeMutablePointer<GtkWidget>
    private let name: UnsafeMutablePointer<GtkWidget>
    private let dot: UnsafeMutablePointer<GtkWidget>
    private let trailing: UnsafeMutablePointer<GtkWidget>
    private let detail: UnsafeMutablePointer<GtkWidget>
    private let footnote: UnsafeMutablePointer<GtkWidget>
    private var shown: SidebarRow?
    private var shownAgent: SidebarAgentRow?
    private var robotColor: String?
    private var popover: UnsafeMutablePointer<GtkWidget>?

    init(item: Sidebar.Item) {
        self.item = item
        row = gtk_list_box_row_new()!
        let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 2)!
        gtk_widget_add_css_class(box, "glassmux-sidebar-row")
        if case .agent = item { gtk_widget_add_css_class(box, "agent") }

        let top = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
        icon = gtk_image_new()!
        gtk_image_set_pixel_size(icon.cast(), 14)
        gtk_widget_set_size_request(icon, 16, -1)
        name = gtk_label_new(nil)!
        gtk_widget_add_css_class(name, "name")
        dot = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
        gtk_widget_add_css_class(dot, "glassmux-attention")
        gtk_widget_set_valign(dot, GTK_ALIGN_CENTER)
        trailing = gtk_label_new(nil)!
        gtk_widget_add_css_class(trailing, "caption")
        gtk_widget_set_hexpand(trailing, 1)
        gtk_label_set_xalign(trailing.cast(), 1)
        for child in [icon, name, dot, trailing] { gtk_box_append(top.cast(), child) }

        detail = gtk_label_new(nil)!
        footnote = gtk_label_new(nil)!
        for label in [detail, footnote] {
            gtk_widget_add_css_class(label, "caption")
            gtk_widget_add_css_class(label, "dim-label")
            gtk_widget_set_margin_start(label, 22)
        }
        for label in [name, detail, footnote] {
            gtk_label_set_xalign(label.cast(), 0)
            gtk_label_set_ellipsize(label.cast(), PANGO_ELLIPSIZE_END)
        }
        gtk_label_set_ellipsize(detail.cast(), PANGO_ELLIPSIZE_START)
        for child in [top, detail, footnote] { gtk_box_append(box.cast(), child) }
        gtk_list_box_row_set_child(row.cast(), box)

        addContextMenu()
    }

    func showWorkspace(_ workspace: SidebarRow) {
        if let solo = workspace.soloAgent {
            showAgent(solo, title: workspace.name, position: workspace.position, paneCount: workspace.paneCount)
            return
        }
        guard workspace != shown else { return }
        shown = workspace
        shownAgent = nil
        robotColor = nil
        gtk_image_set_from_icon_name(icon.cast(), "utilities-terminal-symbolic")
        setStatusClass(icon, nil)
        gtk_label_set_text(name.cast(), workspace.name)
        showAttention(workspace.attention)
        setTrailing(shortcut(workspace.position), statusClass: nil, dim: true)
        var parts = [workspace.statusDetail.isEmpty ? workspace.detail : workspace.statusDetail]
        if !workspace.agents.isEmpty {
            parts.append("\(workspace.agents.count) agent\(workspace.agents.count == 1 ? "" : "s")")
        } else if workspace.paneCount > 1 {
            parts.append("\(workspace.paneCount) panes")
        }
        gtk_label_set_text(detail.cast(), parts.joined(separator: " · "))
        gtk_widget_set_visible(footnote, 0)
    }

    func showAgent(_ agent: SidebarAgentRow, title: String?, position: Int? = nil, paneCount: Int = 1) {
        let color = Styles.statusColor(agent.status, attention: agent.attention)
        if color != robotColor {
            robotColor = color
            if let texture = Styles.robot(color: color) {
                gtk_image_set_from_paintable(icon.cast(), texture)
            } else {
                gtk_image_set_from_icon_name(icon.cast(), "applications-system-symbolic")
            }
        }
        shown = nil
        guard agent != shownAgent || title != nil else { return }
        shownAgent = agent
        gtk_label_set_text(name.cast(), title ?? agent.name)
        showAttention(agent.attention)
        setTrailing(
            "\(agent.label) · \(agent.age)", statusClass: Styles.statusClass(agent.status, attention: agent.attention),
            dim: false)
        gtk_label_set_text(detail.cast(), agent.detail)
        gtk_widget_set_visible(detail, agent.detail.isEmpty ? 0 : 1)
        var notes: [String] = []
        if let branch = agent.branch { notes.append("⎇ \(branch)") }
        if paneCount > 1 { notes.append("\(paneCount) panes") }
        if let position, position < 9 { notes.append(shortcut(position)) }
        gtk_label_set_text(footnote.cast(), notes.joined(separator: " · "))
        gtk_widget_set_visible(footnote, notes.isEmpty ? 0 : 1)
    }

    private func shortcut(_ position: Int) -> String {
        position < 9 ? (Shortcuts.table.chord(for: .selectWorkspace(position))?.label ?? "") : ""
    }

    private func showAttention(_ attention: Attention?) {
        gtk_widget_set_visible(dot, attention == nil ? 0 : 1)
        gtk_widget_remove_css_class(dot, "blocked")
        gtk_widget_remove_css_class(dot, "done")
        if let attention { gtk_widget_add_css_class(dot, attention == .blocked ? "blocked" : "done") }
        gtk_widget_set_tooltip_text(
            dot, attention == .blocked ? "Blocked: needs you" : "Done: you haven't looked yet")
    }

    private func setTrailing(_ text: String, statusClass: String?, dim: Bool) {
        gtk_label_set_text(trailing.cast(), text)
        setStatusClass(trailing, statusClass)
        if dim && statusClass == nil {
            gtk_widget_add_css_class(trailing, "dim-label")
        } else {
            gtk_widget_remove_css_class(trailing, "dim-label")
        }
    }

    private func setStatusClass(_ widget: UnsafeMutablePointer<GtkWidget>, _ name: String?) {
        for status in ["status-working", "status-waiting", "status-done"] {
            gtk_widget_remove_css_class(widget, status)
        }
        if let name { gtk_widget_add_css_class(widget, name) }
    }

    // MARK: - Context menu and rename

    private func addContextMenu() {
        typealias ClickHandler = @convention(c) (OpaquePointer?, gint, gdouble, gdouble, gpointer?) -> Void
        let click = gtk_gesture_click_new()!
        gtk_gesture_single_set_button(click, 3)  // right button
        let pressed: ClickHandler = { _, _, x, y, data in
            MainActor.assumeIsolated {
                Unmanaged<SidebarRowView>.fromOpaque(data!).takeUnretainedValue().showMenu(x: x, y: y)
            }
        }
        connectSignal(
            UnsafeMutableRawPointer(click), "pressed", pressed, data: Unmanaged.passUnretained(self).toOpaque())
        gtk_widget_add_controller(row, click)
    }

    private func showMenu(x: Double, y: Double) {
        let menu = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        let popover = makePopover(menu)
        var rect = GdkRectangle(x: gint(x), y: gint(y), width: 1, height: 1)
        gtk_popover_set_pointing_to(popover.cast(), &rect)
        // The agent this row shows: its own row's, or a one-agent
        // workspace's.
        let agent = shownAgent
        if case .workspace = item {
            addMenuButton(menu, "Rename…") { [weak self] in self?.startRename() }
        }
        if let agent {
            let act = { [weak self] (action: AgentAction) in self?.onAgentAction?(agent.pane, action) }
            addMenuButton(menu, "Open Folder") { act(.openFolder) }
            if agent.branch != nil { addMenuButton(menu, "Copy Branch Name") { act(.copyBranch) } }
            addMenuButton(menu, agent.resumes ? "Resume Agent…" : "Restart Agent…") { act(.restart) }
            addMenuButton(menu, "Close Agent") { act(.close) }
        }
        if case .workspace = item {
            addMenuButton(menu, "Close Workspace") { [weak self] in self?.onClose?() }
        }
        gtk_popover_popup(popover.cast())
    }

    private func addMenuButton(
        _ menu: UnsafeMutablePointer<GtkWidget>, _ title: String, _ action: @escaping @MainActor () -> Void
    ) {
        let button = gtk_button_new_with_label(title)!
        gtk_widget_add_css_class(button, "flat")
        if let label = gtk_button_get_child(button.cast()) { gtk_label_set_xalign(label.cast(), 0) }
        typealias Clicked = @convention(c) (gpointer?, gpointer?) -> Void
        let clicked: Clicked = { _, data in
            MainActor.assumeIsolated {
                let pair = Unmanaged<Box<(SidebarRowView, @MainActor () -> Void)>>.fromOpaque(data!)
                    .takeUnretainedValue().value
                pair.0.dismissPopover()
                // Not from inside the popover's own signal: the action may
                // replace the popover.
                onIdle(pair.1)
            }
        }
        // The popover owns the button; the box lives as long as the row.
        let box = Box((self, action))
        boxes.append(box)
        connectSignal(button.raw, "clicked", clicked, data: Unmanaged.passUnretained(box).toOpaque())
        gtk_box_append(menu.cast(), button)
    }

    private var boxes: [AnyObject] = []

    /// A rename field on the row. Enter renames; a refused name shows why
    /// and keeps the field open; Escape or clicking away cancels.
    func startRename() {
        let content = gtk_box_new(GTK_ORIENTATION_VERTICAL, 6)!
        let entry = gtk_entry_new()!
        gtk_editable_set_text(entry.cast(), gtk_label_get_text(name.cast()).map { String(cString: $0) } ?? "")
        gtk_widget_set_size_request(entry, 220, -1)
        let hint = gtk_label_new("Letters, digits, '-' and '_'. Agents in it keep their own names.")!
        gtk_widget_add_css_class(hint, "caption")
        gtk_widget_add_css_class(hint, "dim-label")
        gtk_label_set_wrap(hint.cast(), 1)
        gtk_label_set_max_width_chars(hint.cast(), 30)
        gtk_label_set_xalign(hint.cast(), 0)
        gtk_box_append(content.cast(), entry)
        gtk_box_append(content.cast(), hint)
        let popover = makePopover(content)
        renameEntry = entry
        renameHint = hint

        typealias Activated = @convention(c) (gpointer?, gpointer?) -> Void
        let activated: Activated = { _, data in
            MainActor.assumeIsolated {
                Unmanaged<SidebarRowView>.fromOpaque(data!).takeUnretainedValue().commitRename()
            }
        }
        connectSignal(entry.raw, "activate", activated, data: Unmanaged.passUnretained(self).toOpaque())
        gtk_popover_popup(popover.cast())
        gtk_widget_grab_focus(entry)
    }

    private var renameEntry: UnsafeMutablePointer<GtkWidget>?
    private var renameHint: UnsafeMutablePointer<GtkWidget>?

    private func commitRename() {
        guard let entry = renameEntry, let text = gtk_editable_get_text(entry.cast()) else { return }
        let newName = String(cString: text).trimmingCharacters(in: .whitespaces)
        if let problem = onRename?(newName), let hint = renameHint {
            gtk_label_set_text(hint.cast(), problem)
            gtk_widget_remove_css_class(hint, "dim-label")
            gtk_widget_add_css_class(hint, "error")
            return
        }
        dismissPopover()
    }

    /// A popover on the row. We hold a reference until it's released:
    /// after it closes, or before the row goes.
    private func makePopover(_ child: UnsafeMutablePointer<GtkWidget>) -> UnsafeMutablePointer<GtkWidget> {
        releasePopover()
        let popover = gtk_popover_new()!
        g_object_ref_sink(popover.raw)
        gtk_popover_set_child(popover.cast(), child)
        gtk_widget_set_parent(popover, row)
        typealias Closed = @convention(c) (gpointer?, gpointer?) -> Void
        let closed: Closed = { popover, data in
            nonisolated(unsafe) let popover = popover
            MainActor.assumeIsolated {
                let view = Unmanaged<SidebarRowView>.fromOpaque(data!).takeUnretainedValue()
                // After GTK finishes closing it; compared, never dereferenced,
                // in case it was released meanwhile.
                onIdle { [weak view] in
                    if let view, view.popover.map(UnsafeMutableRawPointer.init) == popover {
                        view.releasePopover()
                    }
                }
            }
        }
        connectSignal(popover.raw, "closed", closed, data: Unmanaged.passUnretained(self).toOpaque())
        self.popover = popover
        return popover
    }

    func dismissPopover() {
        if let popover { gtk_popover_popdown(popover.cast()) }
    }

    func releasePopover() {
        guard let popover else { return }
        self.popover = nil
        renameEntry = nil
        renameHint = nil
        boxes = []
        if gtk_widget_get_parent(popover) != nil { gtk_widget_unparent(popover) }
        g_object_unref(popover.raw)
    }
}
