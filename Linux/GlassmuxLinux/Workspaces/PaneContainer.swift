import CGtk
import Foundation
import GlassmuxCore
import GlassmuxGtkShims

/// What a terminal pane's header shows: an icon, its title and directory.
struct PaneHeaderInfo: Equatable {
    var title: String
    var detail: String
    var focused: Bool
}

/// Shows one workspace's panes, like the macOS `PaneContainerView`: every
/// terminal widget is a direct child of one `glassmux-panes` widget and the
/// split tree only decides where it goes, so splitting or closing never
/// re-parents a terminal. Each pane has a header on top and a dim veil
/// when it isn't focused; dividers sit above everything and can be dragged.
@MainActor
final class PaneContainer {
    /// Space between panes; the container's background shows through as
    /// the divider line.
    static let gap = 1.0
    static let headerHeight = 24.0

    let widget: UnsafeMutablePointer<GtkWidget>
    var onRatioChange: (([Bool], Double) -> Void)?
    var onResetSplit: (([Bool]) -> Void)?
    var onHeaderClick: ((PaneID) -> Void)?

    private struct Pane {
        let terminal: UnsafeMutablePointer<GtkWidget>
        let header: PaneHeader
        let dim: UnsafeMutablePointer<GtkWidget>
    }

    private var panes: [PaneID: Pane] = [:]
    private var dividers: [Divider] = []
    private var workspace: Workspace?

    init() {
        widget = glassmux_pane_container_new(layoutCallback, nil)!.assumingMemoryBound(to: GtkWidget.self)
        g_object_ref_sink(widget.raw)
        // The callback needs the container; set after init.
        glassmux_pane_container_set_userdata(widget.raw, Unmanaged.passUnretained(self).toOpaque())
    }

    /// Size of the area the panes share, in points.
    var size: CGSize {
        CGSize(width: Double(gtk_widget_get_width(widget)), height: Double(gtk_widget_get_height(widget)))
    }

    func addPane(_ id: PaneID, view: UnsafeMutablePointer<GtkWidget>) {
        glassmux_pane_container_add(widget.raw, view.raw)
        let header = PaneHeader()
        header.onClick = { [weak self] in self?.onHeaderClick?(id) }
        glassmux_pane_container_add(widget.raw, header.widget.raw)
        let dim = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
        gtk_widget_add_css_class(dim, "glassmux-dim")
        gtk_widget_set_can_target(dim, 0)  // clicks go to the terminal below
        glassmux_pane_container_add(widget.raw, dim.raw)
        panes[id] = Pane(terminal: view, header: header, dim: dim)
    }

    /// Takes the pane's widgets out. The caller frees the terminal after:
    /// leaving the window sends it focus-leave, which needs its surface.
    func removePane(_ id: PaneID) {
        guard let pane = panes.removeValue(forKey: id) else { return }
        for child in [pane.terminal, pane.header.widget, pane.dim] {
            glassmux_pane_container_remove(child.raw)
        }
    }

    /// Mirrors the model: which widgets show, headers, dims, dividers.
    func apply(_ workspace: Workspace, headers: [PaneID: PaneHeaderInfo]) {
        self.workspace = workspace
        let showDims = workspace.panes.count > 1 && !workspace.zoomed
        for (id, pane) in panes {
            let visible = workspace.isVisible(id)
            gtk_widget_set_visible(pane.terminal, visible ? 1 : 0)
            if let info = headers[id] { pane.header.update(info) }
            gtk_widget_set_visible(pane.header.widget, visible && headers[id] != nil ? 1 : 0)
            gtk_widget_set_visible(pane.dim, visible && showDims && id != workspace.focused ? 1 : 0)
        }
        rebuildDividers(count: workspace.tree.dividers(in: .zero, gap: Self.gap).count)
        for divider in dividers {
            gtk_widget_set_visible(divider.widget, workspace.zoomed ? 0 : 1)
        }
        // Dims over the panes, dividers over everything so they stay grabbable.
        for pane in panes.values { glassmux_pane_container_raise(pane.dim.raw) }
        for divider in dividers { glassmux_pane_container_raise(divider.widget.raw) }
        gtk_widget_queue_allocate(widget)
    }

    /// Refresh header text (titles, directories) without a layout.
    func updateHeaders(_ headers: [PaneID: PaneHeaderInfo]) {
        for (id, info) in headers { panes[id]?.header.update(info) }
    }

    fileprivate func layout(width: Int32, height: Int32) {
        guard let workspace else { return }
        let bounds = CGRect(x: 0, y: 0, width: Double(width), height: Double(height))
        let frames = Dictionary(
            workspace.tree.layout(in: bounds, gap: Self.gap).map { ($0.pane, $0.frame) },
            uniquingKeysWith: { a, _ in a })
        for (id, pane) in panes where workspace.isVisible(id) {
            let frame = workspace.zoomed ? bounds : (frames[id] ?? .zero)
            var terminal = frame
            if gtk_widget_get_visible(pane.header.widget) != 0 {
                let header = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: Self.headerHeight)
                place(pane.header.widget, header)
                terminal = CGRect(
                    x: frame.minX, y: header.maxY, width: frame.width,
                    height: max(frame.height - Self.headerHeight, 0))
            }
            place(pane.terminal, terminal)
            place(pane.dim, frame)
        }
        let entries = workspace.tree.dividers(in: bounds, gap: Self.gap)
        for (divider, entry) in zip(dividers, entries) where !workspace.zoomed {
            divider.configure(path: entry.path, axis: entry.axis, parent: entry.parent)
            let pad = (Divider.grabWidth - Self.gap) / 2
            let grab =
                entry.axis == .right
                ? entry.frame.insetBy(dx: -pad, dy: 0) : entry.frame.insetBy(dx: 0, dy: -pad)
            divider.frame = grab
            place(divider.widget, grab)
        }
    }

    private func place(_ child: UnsafeMutablePointer<GtkWidget>, _ rect: CGRect) {
        glassmux_pane_container_place(
            child.raw, Int32(rect.minX.rounded()), Int32(rect.minY.rounded()),
            Int32(rect.width.rounded()), Int32(rect.height.rounded()))
    }

    private func rebuildDividers(count: Int) {
        while dividers.count > count {
            glassmux_pane_container_remove(dividers.removeLast().widget.raw)
        }
        while dividers.count < count {
            let divider = Divider()
            divider.onDrag = { [weak self] path, ratio in self?.onRatioChange?(path, ratio) }
            divider.onReset = { [weak self] path in self?.onResetSplit?(path) }
            glassmux_pane_container_add(widget.raw, divider.widget.raw)
            dividers.append(divider)
        }
    }
}

private let layoutCallback: glassmux_container_layout_cb = { data, width, height in
    nonisolated(unsafe) let data = data  // GTK allocates on the main thread.
    MainActor.assumeIsolated {
        guard let data else { return }
        Unmanaged<PaneContainer>.fromOpaque(data).takeUnretainedValue().layout(width: width, height: height)
    }
}

/// A terminal pane's header: terminal icon, title, directory. Click to
/// focus the pane.
@MainActor
private final class PaneHeader {
    let widget: UnsafeMutablePointer<GtkWidget>
    var onClick: (() -> Void)?
    private let title: UnsafeMutablePointer<GtkWidget>
    private let detail: UnsafeMutablePointer<GtkWidget>
    private var info: PaneHeaderInfo?

    init() {
        widget = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
        gtk_widget_add_css_class(widget, "glassmux-pane-header")
        let icon = gtk_image_new_from_icon_name("utilities-terminal-symbolic")!
        gtk_widget_add_css_class(icon, "dim-label")
        title = gtk_label_new(nil)!
        gtk_widget_add_css_class(title, "name")
        detail = gtk_label_new(nil)!
        gtk_widget_add_css_class(detail, "dim-label")
        for label in [title, detail] {
            gtk_label_set_ellipsize(label.cast(), PANGO_ELLIPSIZE_START)
            gtk_label_set_single_line_mode(label.cast(), 1)
            gtk_label_set_xalign(label.cast(), 0)
        }
        // The title keeps its room; the directory gives way first.
        gtk_widget_set_hexpand(detail, 1)
        for child in [icon, title, detail] { gtk_box_append(widget.cast(), child) }

        typealias ClickHandler = @convention(c) (OpaquePointer?, gint, gdouble, gdouble, gpointer?) -> Void
        let click = gtk_gesture_click_new()!
        let pressed: ClickHandler = { _, _, _, _, data in
            MainActor.assumeIsolated {
                Unmanaged<PaneHeader>.fromOpaque(data!).takeUnretainedValue().onClick?()
            }
        }
        connectSignal(
            UnsafeMutableRawPointer(click), "pressed", pressed, data: Unmanaged.passUnretained(self).toOpaque())
        gtk_widget_add_controller(widget, click)
    }

    func update(_ info: PaneHeaderInfo) {
        guard info != self.info else { return }
        self.info = info
        gtk_label_set_text(title.cast(), info.title)
        gtk_label_set_text(detail.cast(), info.detail)
        gtk_widget_set_visible(detail, info.detail.isEmpty ? 0 : 1)
        if info.focused {
            gtk_widget_add_css_class(widget, "focused")
        } else {
            gtk_widget_remove_css_class(widget, "focused")
        }
    }
}

/// A split's divider: the line is the gap between panes; this is the wider,
/// invisible grab area over it. Drag to resize, double-click to split evenly.
@MainActor
private final class Divider {
    static let grabWidth = 7.0

    let widget: UnsafeMutablePointer<GtkWidget>
    var onDrag: (([Bool], Double) -> Void)?
    var onReset: (([Bool]) -> Void)?
    /// Where the divider is, in the container, as last laid out.
    var frame: CGRect = .zero
    private var path: [Bool] = []
    private var axis: SplitAxis = .right
    private var parent: CGRect = .zero
    /// The drag's start, in the container.
    private var dragStart: CGPoint = .zero

    init() {
        widget = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
        let data = Unmanaged.passUnretained(self).toOpaque()

        typealias DragHandler = @convention(c) (OpaquePointer?, gdouble, gdouble, gpointer?) -> Void
        let drag = gtk_gesture_drag_new()!
        let began: DragHandler = { _, x, y, data in
            MainActor.assumeIsolated {
                let divider = Unmanaged<Divider>.fromOpaque(data!).takeUnretainedValue()
                divider.dragStart = CGPoint(x: divider.frame.minX + x, y: divider.frame.minY + y)
            }
        }
        let updated: DragHandler = { _, dx, dy, data in
            MainActor.assumeIsolated {
                Unmanaged<Divider>.fromOpaque(data!).takeUnretainedValue().dragged(dx, dy)
            }
        }
        connectSignal(UnsafeMutableRawPointer(drag), "drag-begin", began, data: data)
        connectSignal(UnsafeMutableRawPointer(drag), "drag-update", updated, data: data)
        gtk_widget_add_controller(widget, drag)

        typealias ClickHandler = @convention(c) (OpaquePointer?, gint, gdouble, gdouble, gpointer?) -> Void
        let click = gtk_gesture_click_new()!
        let pressed: ClickHandler = { _, count, _, _, data in
            guard count == 2 else { return }
            MainActor.assumeIsolated {
                let divider = Unmanaged<Divider>.fromOpaque(data!).takeUnretainedValue()
                divider.onReset?(divider.path)
            }
        }
        connectSignal(UnsafeMutableRawPointer(click), "pressed", pressed, data: data)
        gtk_widget_add_controller(widget, click)
    }

    func configure(path: [Bool], axis: SplitAxis, parent: CGRect) {
        self.path = path
        self.parent = parent
        if axis != self.axis || gtk_widget_get_cursor(widget) == nil {
            self.axis = axis
            gtk_widget_set_cursor_from_name(widget, axis == .right ? "col-resize" : "row-resize")
        }
    }

    private func dragged(_ dx: Double, _ dy: Double) {
        let gap = PaneContainer.gap
        let ratio =
            axis == .right
            ? (dragStart.x + dx - parent.minX - gap / 2) / max(parent.width - gap, 1)
            : (dragStart.y + dy - parent.minY - gap / 2) / max(parent.height - gap, 1)
        onDrag?(path, ratio)
    }
}
