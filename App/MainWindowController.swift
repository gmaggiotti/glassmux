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
