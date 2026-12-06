import AppKit
import GhosttyTerminal
import GlassmuxCore
import SwiftUI

/// Contents of a pane's header bar: an agent's, or a plain shell's.
struct PaneHeaderInfo: Equatable {
    enum Kind: Equatable { case agent, shell }
    var name: String
    var status: AgentStatus
    var label: String
    var attention: Attention?
    var detail: String
    var age: String
    var branch: String?
    /// Where the agent works, and the checkout it was branched from.
    var worktree: String
    var checkout: String?
    var focused: Bool
    /// Claude Code agents resume their conversation; others restart.
    var resumes: Bool
    /// A shell's header shows just its icon, title and directory.
    var kind: Kind = .agent
}

/// Shows one workspace's panes. Every terminal view is a direct subview, and
/// the split tree only decides frames, so structural changes never
/// re-parent a terminal. Agent panes get a header bar on top; dividers are
/// thin views above everything that can be dragged.
final class PaneContainerView: NSView {
    /// Space between panes; the divider line is drawn in it.
    static let gap: CGFloat = 1
    static let headerHeight: CGFloat = 24

    var onRatioChange: (([Bool], Double) -> Void)?
    var onResetSplit: (([Bool]) -> Void)?
    var onHeaderClick: ((PaneID) -> Void)?
    var onHeaderAction: ((PaneID, SidebarModel.AgentAction) -> Void)?

    private var terminals: [PaneID: NSView] = [:]
    private var dims: [PaneID: DimView] = [:]
    /// One long-lived header per agent pane. Updates change its model only:
    /// replacing the SwiftUI view would also replace an open ⋯ menu, and
    /// the click on a menu item would then go nowhere.
    private var headerViews: [PaneID: NSHostingView<PaneHeaderBar>] = [:]
    private var headerModels: [PaneID: PaneHeaderModel] = [:]
    private var rings: [PaneID: AttentionRingView] = [:]
    /// Open find bars, over the top-right of their terminal.
    private var findBars: [PaneID: NSView] = [:]
    private var dividers: [DividerView] = []
    private var headers: [PaneID: PaneHeaderInfo] = [:]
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
        headerViews.removeValue(forKey: id)?.removeFromSuperview()
        headerModels.removeValue(forKey: id)
        rings.removeValue(forKey: id)?.removeFromSuperview()
        findBars.removeValue(forKey: id)?.removeFromSuperview()
    }

    /// Show a pane's find bar, or take it away (nil). Added once and never
    /// re-stacked: moving it in the view tree would take its text field's
    /// focus. The rings and dims added later let clicks through.
    func setFindBar(_ bar: NSView?, for id: PaneID) {
        if let old = findBars[id], old !== bar { old.removeFromSuperview() }
        findBars[id] = bar
        if let bar, bar.superview !== self { addSubview(bar, positioned: .above, relativeTo: nil) }
        needsLayout = true
    }

    /// Show or hide the whole workspace. Hidden terminals stop rendering but
    /// keep their shell and scrollback.
    func setShown(_ shown: Bool) {
        isShown = shown
        isHidden = !shown
        relayout()
    }

    /// - Parameter headers: header contents for the workspace's agent panes.
    func apply(_ workspace: Workspace, dimColor: NSColor, headers: [PaneID: PaneHeaderInfo]) {
        self.workspace = workspace
        self.dimColor = dimColor
        self.headers = headers
        rebuildDividers()
        relayout()
    }

    /// Refresh header text (ages tick) without a full layout.
    func updateHeaders(_ headers: [PaneID: PaneHeaderInfo]) {
        guard headers != self.headers else { return }
        self.headers = headers
        for (id, model) in headerModels {
            if let info = headers[id], model.info != info { model.info = info }
        }
    }

    override func layout() {
        super.layout()
        relayout()
    }

    private func makeHeader(_ id: PaneID, _ info: PaneHeaderInfo) -> NSHostingView<PaneHeaderBar> {
        let model = PaneHeaderModel(info: info)
        model.onClick = { [weak self] in self?.onHeaderClick?(id) }
        model.onAction = { [weak self] action in self?.onHeaderAction?(id, action) }
        headerModels[id] = model
        return NSHostingView(rootView: PaneHeaderBar(model: model))
    }

    private func relayout() {
        guard let workspace else { return }
        let frames = Dictionary(
            workspace.tree.layout(in: bounds, gap: Self.gap).map { ($0.pane, $0.frame) },
            uniquingKeysWith: { a, _ in a }
        )
        let showDims = workspace.panes.count > 1 && !workspace.zoomed
        for (id, view) in terminals {
            let visible = workspace.isVisible(id)
            let paneFrame = workspace.zoomed ? bounds : (frames[id] ?? .zero)
            var terminalFrame = paneFrame

            // Terminal panes (agents and shells): a header bar on top, the
            // terminal below it.
            if let info = headers[id] {
                let header =
                    headerViews[id]
                    ?? {
                        let v = makeHeader(id, info)
                        headerViews[id] = v
                        addSubview(v, positioned: .above, relativeTo: dims[id])
                        return v
                    }()
                if let model = headerModels[id], model.info != info { model.info = info }
                let (top, rest) = paneFrame.divided(atDistance: Self.headerHeight, from: .minYEdge)
                header.frame = top
                header.isHidden = !visible
                terminalFrame = rest
            } else {
                headerViews.removeValue(forKey: id)?.removeFromSuperview()
                headerModels.removeValue(forKey: id)
            }

            view.isHidden = !visible
            if view.frame != terminalFrame {
                view.frame = terminalFrame
                (view as? TerminalView)?.fitToSize()
            }
            (view as? TerminalView)?.setSurfaceVisible(isShown && visible)
            if let bar = findBars[id] {
                let width = max(0, min(max(bar.fittingSize.width, 320), terminalFrame.width - 16))
                let height = bar.fittingSize.height
                bar.frame = CGRect(
                    x: terminalFrame.maxX - width - 8, y: terminalFrame.minY + 8, width: width, height: height)
                bar.isHidden = !visible
            }
            if let dim = dims[id] {
                dim.frame = paneFrame
                dim.isHidden = !visible || !showDims || id == workspace.focused
                dim.layer?.backgroundColor = dimColor.cgColor
            }

            // A pulsing ring around every visible agent pane that's waiting.
            if visible, headers[id]?.status == .waiting {
                let ring =
                    rings[id]
                    ?? {
                        let r = AttentionRingView()
                        rings[id] = r
                        return r
                    }()
                addSubview(ring, positioned: .above, relativeTo: nil)
                ring.frame = paneFrame
                ring.isHidden = false
                ring.startPulsing()
            } else if let ring = rings.removeValue(forKey: id) {
                ring.removeFromSuperview()
            }
        }
        let entries = workspace.tree.dividers(in: bounds, gap: Self.gap)
        for (divider, entry) in zip(dividers, entries) {
            divider.isHidden = workspace.zoomed
            divider.configure(path: entry.path, axis: entry.axis, line: entry.frame, parent: entry.parent)
            addSubview(divider, positioned: .above, relativeTo: nil)  // dividers stay grabbable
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
            addSubview(divider)
        }
    }
}

/// What a header shows, plus where its clicks go. Lives as long as the pane.
@MainActor
@Observable
final class PaneHeaderModel {
    var info: PaneHeaderInfo
    @ObservationIgnored var onClick: () -> Void = {}
    @ObservationIgnored var onAction: (SidebarModel.AgentAction) -> Void = { _ in }

    init(info: PaneHeaderInfo) { self.info = info }
}

/// The bar on top of a terminal pane. An agent's shows who it is, what it's
/// doing and its branch; right-click (or the ⋯ menu) for worktree actions.
/// A shell's shows a terminal icon, its title and directory. Click to focus.
struct PaneHeaderBar: View {
    let model: PaneHeaderModel
    private var info: PaneHeaderInfo { model.info }
    private func onClick() { model.onClick() }
    private func onAction(_ action: SidebarModel.AgentAction) { model.onAction(action) }

    var body: some View {
        HStack(spacing: 6) {
            if info.kind == .shell {
                shellContent
            } else {
                agentContent
            }
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(info.focused ? AnyShapeStyle(.bar) : AnyShapeStyle(.background.secondary))
        .overlay(alignment: .bottom) { Divider() }
        .contentShape(Rectangle())
        .onTapGesture { onClick() }
        .contextMenu {
            if info.kind == .agent { actions }
        }
    }

    /// A plain shell: terminal icon, its title, and its directory.
    @ViewBuilder private var shellContent: some View {
        StatusIcon(status: nil, isAgent: false)
        Text(info.name).fontWeight(.semibold).lineLimit(1).truncationMode(.head)
        if !info.detail.isEmpty {
            Text(info.detail)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
                .layoutPriority(-1)
        }
        Spacer(minLength: 8)
    }

    @ViewBuilder private var agentContent: some View {
        StatusIcon(status: info.status, isAgent: true, attention: info.attention)
        Text(info.name).fontWeight(.semibold)
        Text("\(info.label) · \(info.age)")
            .foregroundStyle(StatusIcon.labelStyle(info.status, attention: info.attention))
        if !info.detail.isEmpty {
            Text(info.detail)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(-1)
        }
        Spacer(minLength: 8)
        if let branch = info.branch {
            Label(branch, systemImage: "arrow.triangle.branch")
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .help(workingCopyHelp)
        }
        Menu {
            actions
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Agent actions")
    }

    private var workingCopyHelp: String {
        let separate = info.checkout.map { ", separate from your checkout \($0)" } ?? ""
        return "Worktree \(info.worktree)\(separate)"
    }

    @ViewBuilder private var actions: some View {
        Text(workingCopyHelp)
        Button("Reveal Worktree in Finder", systemImage: "folder") { onAction(.reveal) }
        if let branch = info.branch {
            Button("Copy Branch Name (\(branch))", systemImage: "doc.on.doc") { onAction(.copyBranch) }
        }
        Divider()
        Button(info.resumes ? "Resume Agent" : "Restart Agent", systemImage: "arrow.clockwise") { onAction(.restart) }
        Button("Close Agent…", systemImage: "xmark.square") { onAction(.close) }
    }
}

/// An orange ring around a pane whose agent is waiting for you. It gently
/// pulses so it catches the eye without being noisy. Never takes clicks.
private final class AttentionRingView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.borderWidth = 3
        layer?.borderColor = NSColor.systemOrange.cgColor
        layer?.cornerRadius = 4
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("not used") }

    override func hitTest(_: NSPoint) -> NSView? { nil }

    func startPulsing() {
        guard layer?.animation(forKey: "pulse") == nil else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = 0.35
        pulse.duration = 0.9
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        layer?.add(pulse, forKey: "pulse")
    }

    func stopPulsing() {
        layer?.removeAnimation(forKey: "pulse")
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
        frame =
            axis == .right
            ? line.insetBy(dx: -pad, dy: 0)
            : line.insetBy(dx: 0, dy: -padV)
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    override func draw(_: NSRect) {
        NSColor.separatorColor.setFill()
        let line =
            axis == .right
            ? CGRect(
                x: (bounds.width - PaneContainerView.gap) / 2, y: 0, width: PaneContainerView.gap, height: bounds.height
            )
            : CGRect(
                x: 0, y: (bounds.height - PaneContainerView.gap) / 2, width: bounds.width, height: PaneContainerView.gap
            )
        line.fill()
    }

    private var cursor: NSCursor { axis == .right ? .resizeLeftRight : .resizeUpDown }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }

    /// Cursor rects alone lose to a browser pane next to the divider: WebKit
    /// sets the cursor on every mouse move inside its tracking area, which
    /// overlaps the grab area. Set it on moves here too (the web view skips
    /// moves that land on the divider; see `GlassmuxWebView.mouseMoved`).
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func cursorUpdate(with _: NSEvent) { cursor.set() }
    override func mouseMoved(with _: NSEvent) { cursor.set() }

    /// Drag a divider in a background window without clicking it twice.
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        cursor.set()
        if event.clickCount == 2 {
            onReset?(path)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        cursor.set()
        guard let container = superview else { return }
        let point = container.convert(event.locationInWindow, from: nil)
        let gap = PaneContainerView.gap
        let ratio =
            axis == .right
            ? (point.x - parent.minX - gap / 2) / max(parent.width - gap, 1)
            : (point.y - parent.minY - gap / 2) / max(parent.height - gap, 1)
        onDrag?(path, Double(ratio))
    }
}
