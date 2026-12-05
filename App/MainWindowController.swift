import AppKit
import GhosttyTerminal
import SwiftUI

@MainActor
final class MainWindowController: NSWindowController {
    let workspaces: WorkspaceController
    /// Push-to-talk (hold ⌥Space).
    private(set) lazy var voice = VoiceController(workspaces: workspaces, window: window!)
    private let splitController = NSSplitViewController()

    init(runtime: GhosttyRuntime) {
        workspaces = WorkspaceController(runtime: runtime)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Glassmux"
        window.contentMinSize = NSSize(width: 480, height: 280)
        super.init(window: window)

        // Native sidebar: resizable, collapsible (Cmd-B), translucent.
        let sidebarHost = NSHostingController(rootView: SidebarView(model: workspaces.sidebar))
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarHost)
        sidebarItem.minimumThickness = 170
        sidebarItem.maximumThickness = 420
        sidebarItem.canCollapse = true
        let contentItem = NSSplitViewItem(viewController: ContentViewController(child: workspaces))
        // Trace inspector (⌥⌘I): the focused agent's prompts, tool calls,
        // tokens and cost. Starts hidden.
        let inspectorHost = NSHostingController(rootView: TraceInspectorView(model: workspaces.inspector))
        let inspectorItem = NSSplitViewItem(inspectorWithViewController: inspectorHost)
        inspectorItem.minimumThickness = 280
        inspectorItem.maximumThickness = 560
        inspectorItem.canCollapse = true
        inspectorItem.isCollapsed = true
        splitController.addSplitViewItem(sidebarItem)
        splitController.addSplitViewItem(contentItem)
        splitController.addSplitViewItem(inspectorItem)
        splitController.splitView.autosaveName = "GlassmuxSidebar"
        window.contentViewController = splitController
        window.setContentSize(NSSize(width: 1200, height: 760))
        window.setFrameAutosaveName("GlassmuxMainWindow")

        let toolbar = NSToolbar(identifier: "GlassmuxMainToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified

        workspaces.onEmpty = { [weak window] in window?.close() }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("not used")
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        workspaces.render()
    }

    func presentConfigIssue(_ message: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Ghostty configuration"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.beginSheetModal(for: window) { [weak self] _ in self?.workspaces.render() }
    }

}

/// Holds the workspace view below the toolbar (the window uses a full-size
/// content view so the sidebar can run under the title bar).
private final class ContentViewController: NSViewController {
    private let child: NSViewController

    init(child: NSViewController) {
        self.child = child
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("not used") }

    override func loadView() {
        view = NSView()
        addChild(child)
        let inner = child.view
        inner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            inner.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            inner.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            inner.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }
}

// MARK: - Toolbar

extension NSToolbarItem.Identifier {
    static let dictation = NSToolbarItem.Identifier("dictation")
    static let appearance = NSToolbarItem.Identifier("appearance")
    static let newWorkspace = NSToolbarItem.Identifier("newWorkspace")
    static let splitRight = NSToolbarItem.Identifier("splitRight")
    static let splitDown = NSToolbarItem.Identifier("splitDown")
    static let zoomPane = NSToolbarItem.Identifier("zoomPane")
    static let openBrowser = NSToolbarItem.Identifier("openBrowser")
    static let traceInspector = NSToolbarItem.Identifier("traceInspector")
}

extension MainWindowController: NSToolbarDelegate {
    func toolbarDefaultItemIdentifiers(_: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            .toggleSidebar, .sidebarTrackingSeparator,
            .flexibleSpace, .newWorkspace, .splitRight, .splitDown, .zoomPane, .openBrowser, .space, .appearance,
            .dictation,
            .traceInspector,
        ]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _: NSToolbar,
        itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar _: Bool
    ) -> NSToolbarItem? {
        func item(_ label: String, _ tip: String, _ symbol: String, _ target: AnyObject, _ action: Selector)
            -> NSToolbarItem
        {
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = label
            item.toolTip = tip
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            item.target = target
            item.action = action
            return item
        }
        switch identifier {
        case .newWorkspace:
            return item(
                "New Workspace", "New workspace (⌘T)", "plus.square.on.square",
                workspaces, #selector(WorkspaceController.newWorkspace(_:)))
        case .splitRight:
            return item(
                "Split Right", "Split right (⌘D)", "rectangle.split.2x1",
                workspaces, #selector(WorkspaceController.splitRight(_:)))
        case .splitDown:
            return item(
                "Split Down", "Split down (⇧⌘D)", "rectangle.split.1x2",
                workspaces, #selector(WorkspaceController.splitDown(_:)))
        case .zoomPane:
            return item(
                "Zoom Pane", "Zoom the focused pane (⇧⌘↩)", "arrow.up.left.and.arrow.down.right.square",
                workspaces, #selector(WorkspaceController.toggleZoom(_:)))
        case .openBrowser:
            return item(
                "Browser", "Open a browser pane (⇧⌘B)", "globe",
                workspaces, #selector(WorkspaceController.openBrowser(_:)))
        case .appearance:
            return item(
                "Light/Dark", "Switch between light and dark", "circle.lefthalf.filled",
                AppearanceController.shared, #selector(AppearanceController.toggleAppearance(_:)))
        case .traceInspector:
            return item(
                "Trace", "Show the agent's prompts, tool calls, tokens and cost (⌥⌘I)", "chart.bar.doc.horizontal",
                workspaces, #selector(WorkspaceController.toggleTraceInspector(_:)))
        case .dictation:
            // Glassmux's own transcriber (macOS dictation stays in Edit). A
            // button of our own, because this toolbar doesn't redraw an
            // item's image when it changes, and the mic shows when it listens.
            let mic = NSToolbarItem(itemIdentifier: identifier)
            mic.label = "Talk"
            mic.toolTip = "Talk to the focused pane: click, speak, click again to send (or hold ⌥Space)"
            let button = NSButton(
                image: NSImage(systemSymbolName: "mic", accessibilityDescription: "Talk")!,
                target: voice, action: #selector(VoiceController.toggleListening(_:)))
            button.bezelStyle = .toolbar
            mic.view = button
            voice.onListeningChange = { [weak button] listening in
                guard listening else {
                    button?.image = NSImage(systemSymbolName: "mic", accessibilityDescription: "Talk")
                    return
                }
                // A colored image, not a tint: it stays red in an inactive window.
                let live = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "Listening")?
                    .withSymbolConfiguration(.init(paletteColors: [.systemRed]))
                live?.isTemplate = false
                button?.image = live
            }
            return mic
        default:
            return nil
        }
    }
}
