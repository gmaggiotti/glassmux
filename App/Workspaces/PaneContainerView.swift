import AppKit
import GhosttyTerminal
import GlassmuxCore

/// Shows one workspace's panes. Every terminal view is a direct subview, and
/// the split tree only decides frames, so structural changes never
/// re-parent a terminal. Dividers are thin views on top that can be dragged.
final class PaneContainerView: NSView {
    /// Space between panes; the divider line is drawn in it.
    static let gap: CGFloat = 1

    var onRatioChange: (([Bool], Double) -> Void)?
    var onResetSplit: (([Bool]) -> Void)?

    private var terminals: [PaneID: NSView] = [:]
    private var dims: [PaneID: DimView] = [:]
    private var dividers: [DividerView] = []
    private var workspace: Workspace?
    private var dimColor: NSColor = .clear
    private var isShown = true

    override var isFlipped: Bool { true }

    func addPane(_ id: PaneID, view: NSView) {
        terminals[id] = view
        addSubview(view, positioned: .below, relativeTo: dividers.first)
        let dim = DimView()
        dims[id] = dim
        addSubview(dim, positioned: .above, relativeTo: view)
    }

    func removePane(_ id: PaneID) {
        terminals.removeValue(forKey: id)?.removeFromSuperview()
        dims.removeValue(forKey: id)?.removeFromSuperview()
    }

    /// Show or hide the whole workspace. Hidden terminals stop rendering but
    /// keep their shell and scrollback.
    func setShown(_ shown: Bool) {
        isShown = shown
        isHidden = !shown
        relayout()
    }

    func apply(_ workspace: Workspace, dimColor: NSColor) {
        self.workspace = workspace
        self.dimColor = dimColor
        rebuildDividers()
        relayout()
    }

    override func layout() {
        super.layout()
        relayout()
    }

    private func relayout() {
        guard let workspace else { return }
        let frames = Dictionary(
            workspace.tree.layout(in: bounds, gap: Self.gap).map { ($0.pane, $0.frame) },
            uniquingKeysWith: { a, _ in a }
        )
        let showDims = workspace.panes.count > 1 && !workspace.zoomed
        for (id, view) in terminals {
            let visible = !workspace.zoomed || id == workspace.focused
            let frame = workspace.zoomed ? bounds : (frames[id] ?? .zero)
            view.isHidden = !visible
            if view.frame != frame {
                view.frame = frame
                (view as? TerminalView)?.fitToSize()
            }
            (view as? TerminalView)?.setSurfaceVisible(isShown && visible)
            if let dim = dims[id] {
                dim.frame = frame
                dim.isHidden = !visible || !showDims || id == workspace.focused
                dim.layer?.backgroundColor = dimColor.cgColor
            }
        }
        let entries = workspace.tree.dividers(in: bounds, gap: Self.gap)
        for (divider, entry) in zip(dividers, entries) {
            divider.isHidden = workspace.zoomed
            divider.configure(path: entry.path, axis: entry.axis, line: entry.frame, parent: entry.parent)
        }
    }

    private func rebuildDividers() {
        let count = workspace.map { $0.tree.dividers(in: bounds, gap: Self.gap).count } ?? 0
        while dividers.count > count {
            dividers.removeLast().removeFromSuperview()
        }
        while dividers.count < count {
            let divider = DividerView()
            divider.onDrag = { [weak self] path, ratio in self?.onRatioChange?(path, ratio) }
            divider.onReset = { [weak self] path in self?.onResetSplit?(path) }
            dividers.append(divider)
            addSubview(divider) // above every terminal and dim view
        }
    }
}

/// Darkens an unfocused pane so the focused one stands out. Never takes clicks.
private final class DimView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("not used") }

    override func hitTest(_: NSPoint) -> NSView? { nil }
}

/// A split's divider: a 1-point line with a wider invisible grab area.
/// Drag to resize, double-click to split evenly.
private final class DividerView: NSView {
    static let grabWidth: CGFloat = 7

    var onDrag: (([Bool], Double) -> Void)?
    var onReset: (([Bool]) -> Void)?
    private var path: [Bool] = []
    private var axis: SplitAxis = .right
    private var parent: CGRect = .zero

    override var isFlipped: Bool { true }

    func configure(path: [Bool], axis: SplitAxis, line: CGRect, parent: CGRect) {
        self.path = path
        self.axis = axis
        self.parent = parent
        let pad = (Self.grabWidth - line.width) / 2
        let padV = (Self.grabWidth - line.height) / 2
        frame = axis == .right
            ? line.insetBy(dx: -pad, dy: 0)
            : line.insetBy(dx: 0, dy: -padV)
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    override func draw(_: NSRect) {
        NSColor.separatorColor.setFill()
        let line = axis == .right
            ? CGRect(x: (bounds.width - PaneContainerView.gap) / 2, y: 0, width: PaneContainerView.gap, height: bounds.height)
            : CGRect(x: 0, y: (bounds.height - PaneContainerView.gap) / 2, width: bounds.width, height: PaneContainerView.gap)
        line.fill()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: axis == .right ? .resizeLeftRight : .resizeUpDown)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onReset?(path)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let container = superview else { return }
        let point = container.convert(event.locationInWindow, from: nil)
        let gap = PaneContainerView.gap
        let ratio = axis == .right
            ? (point.x - parent.minX - gap / 2) / max(parent.width - gap, 1)
            : (point.y - parent.minY - gap / 2) / max(parent.height - gap, 1)
        onDrag?(path, Double(ratio))
    }
}
