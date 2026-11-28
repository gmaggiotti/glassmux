import AppKit
import GhosttyTerminal

/// One terminal: a libghostty surface running a shell.
@MainActor
final class TerminalPane: NSObject {
    let view: TerminalView
    var onTitleChange: ((String) -> Void)?
    var onClose: (() -> Void)?
    private(set) var workingDirectory: String?

    init(controller: TerminalController, workingDirectory: String) {
        view = GlassmuxTerminalView(frame: .zero)
        self.workingDirectory = workingDirectory
        super.init()
        view.delegate = self
        view.controller = controller
        view.configuration = TerminalSurfaceOptions(backend: .exec, workingDirectory: workingDirectory)
    }

    func focus() {
        view.window?.makeFirstResponder(view)
    }
}

extension TerminalPane: TerminalSurfaceTitleDelegate, TerminalSurfaceCloseDelegate,
    TerminalSurfacePwdDelegate, TerminalSurfaceOpenURLHandlingDelegate
{
    func terminalDidChangeTitle(_ title: String) {
        onTitleChange?(title)
    }

    func terminalDidClose(processAlive _: Bool) {
        onClose?()
    }

    func terminalDidChangeWorkingDirectory(_ path: String) {
        workingDirectory = path
    }

    /// Ghostty's own opener refuses links found in terminal text on macOS,
    /// so web links are opened here; anything else is left alone.
    func terminalShouldHandleOpenURL(_ url: String, kind _: TerminalOpenURLKind) -> Bool {
        guard let url = URL(string: url),
              ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "")
        else { return false }
        NSWorkspace.shared.open(url)
        return true
    }
}
