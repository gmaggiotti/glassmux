import AppKit
import GhosttyTerminal
import GlassmuxCore

/// One terminal: a libghostty surface running a shell.
@MainActor
final class TerminalPane: NSObject {
    let id: PaneID
    let view: GlassmuxTerminalView
    private(set) var title = ""
    /// Last directory the shell reported (OSC 7), else where it started.
    private(set) var workingDirectory: String

    var onTitleChange: (() -> Void)?
    var onWorkingDirectoryChange: (() -> Void)?
    var onFocus: (() -> Void)?
    var onExit: (() -> Void)?

    /// - Parameters:
    ///   - command: run this instead of the login shell (agents).
    ///   - environment: extra variables for the shell and everything it runs.
    init(id: PaneID, controller: TerminalController, workingDirectory: String,
         command: String? = nil, environment: [String: String] = [:])
    {
        self.id = id
        view = GlassmuxTerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        self.workingDirectory = workingDirectory
        super.init()
        view.delegate = self
        view.controller = controller
        view.configuration = TerminalSurfaceOptions(backend: .exec, workingDirectory: workingDirectory,
                                                    envVars: environment, command: command)
    }

    func focus() {
        guard let window = view.window, window.firstResponder !== view else { return }
        window.makeFirstResponder(view)
    }

    /// End the shell and free the surface. Detaching the controller is the
    /// package's public way to tear a surface down.
    func close() {
        view.delegate = nil
        view.controller = nil
    }
}

extension TerminalPane: TerminalSurfaceTitleDelegate, TerminalSurfaceCloseDelegate,
    TerminalSurfacePwdDelegate, TerminalSurfaceOpenURLHandlingDelegate, TerminalSurfaceFocusDelegate
{
    func terminalDidChangeTitle(_ title: String) {
        self.title = title
        onTitleChange?()
    }

    func terminalDidClose(processAlive _: Bool) {
        onExit?()
    }

    func terminalDidChangeWorkingDirectory(_ path: String) {
        // OSC 7 may report a file:// URL or a plain path.
        workingDirectory = URL(string: path).flatMap { $0.isFileURL ? $0.path : nil } ?? path
        onWorkingDirectoryChange?()
    }

    func terminalDidChangeFocus(_ focused: Bool) {
        if focused { onFocus?() }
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
