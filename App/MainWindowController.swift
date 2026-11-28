import AppKit
import GhosttyTerminal

@MainActor
final class MainWindowController: NSWindowController {
    private let runtime: GhosttyRuntime
    private var pane: TerminalPane?

    init(runtime: GhosttyRuntime) {
        self.runtime = runtime
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Glassmux"
        window.contentMinSize = NSSize(width: 400, height: 240)
        window.setFrameAutosaveName("GlassmuxMainWindow")
        super.init(window: window)
        let toolbar = NSToolbar(identifier: "GlassmuxMainToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        if window.frame.width < 400 { window.center() }
        installPane()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("not used")
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        pane?.focus()
    }

    private func installPane() {
        guard let window else { return }
        let pane = TerminalPane(controller: runtime.controller, workingDirectory: NSHomeDirectory())
        pane.onTitleChange = { [weak window] title in
            window?.title = title.isEmpty ? "Glassmux" : title
        }
        pane.onClose = { [weak window] in
            window?.close()
        }
        let container = TerminalContainerView(terminal: pane.view)
        window.contentView = container
        self.pane = pane
    }

    func presentConfigIssue(_ message: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Ghostty configuration"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.beginSheetModal(for: window) { [weak self] _ in self?.pane?.focus() }
    }
}

// MARK: - Toolbar

/// NSApplication implements `startDictation:` (the Edit menu item's action)
/// but AppKit doesn't expose it to Swift; this declares the selector.
@objc private protocol DictationAction {
    func startDictation(_ sender: Any?)
}

extension NSToolbarItem.Identifier {
    static let dictation = NSToolbarItem.Identifier("dictation")
    static let appearance = NSToolbarItem.Identifier("appearance")
}

extension MainWindowController: NSToolbarDelegate {
    func toolbarDefaultItemIdentifiers(_: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, .appearance, .dictation]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _: NSToolbar,
        itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar _: Bool
    ) -> NSToolbarItem? {
        switch identifier {
        case .dictation:
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "Dictation"
            item.toolTip = "Start dictation into the terminal"
            item.image = NSImage(systemSymbolName: "mic", accessibilityDescription: "Start Dictation")
            item.target = self
            item.action = #selector(dictate(_:))
            return item
        case .appearance:
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "Light/Dark"
            item.toolTip = "Switch between light and dark"
            item.image = NSImage(systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: "Toggle Light/Dark")
            item.target = AppearanceController.shared
            item.action = #selector(AppearanceController.toggleAppearance(_:))
            return item
        default:
            return nil
        }
    }

    /// Same as Edit → Start Dictation, which NSApplication handles, but
    /// first make sure the terminal has focus so the text lands there.
    @objc func dictate(_ sender: Any?) {
        pane?.focus()
        NSApp.sendAction(#selector(DictationAction.startDictation(_:)), to: NSApp, from: sender)
    }
}

/// Keeps the terminal view filling the window and sized to whole cells.
final class TerminalContainerView: NSView {
    private let terminal: TerminalView

    init(terminal: TerminalView) {
        self.terminal = terminal
        super.init(frame: .zero)
        terminal.translatesAutoresizingMaskIntoConstraints = false
        addSubview(terminal)
        NSLayoutConstraint.activate([
            terminal.topAnchor.constraint(equalTo: topAnchor),
            terminal.bottomAnchor.constraint(equalTo: bottomAnchor),
            terminal.leadingAnchor.constraint(equalTo: leadingAnchor),
            terminal.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("not used")
    }

    override func layout() {
        super.layout()
        terminal.fitToSize()
    }
}
