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
    /// The find bar opened or closed.
    var onSearchActiveChange: (() -> Void)?

    /// Scrollback search: libghostty matches and highlights, the find bar
    /// shows this model.
    let find = FindBarModel()
    /// The find bar while it's open. It lives in the pane container, not in
    /// the terminal view, so `focus()` has to know it's ours.
    weak var findBarView: NSView?

    /// - Parameters:
    ///   - command: run this instead of the login shell (agents).
    ///   - environment: extra variables for the shell and everything it runs.
    init(
        id: PaneID, controller: TerminalController, workingDirectory: String,
        command: String? = nil, environment: [String: String] = [:]
    ) {
        self.id = id
        view = GlassmuxTerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        self.workingDirectory = workingDirectory
        super.init()
        view.delegate = self
        view.controller = controller
        view.configuration = TerminalSurfaceOptions(
            backend: .exec, workingDirectory: workingDirectory,
            envVars: environment, command: command)
        find.onType = { [weak self] needle in
            self?.find.search.typed(needle)
            self?.perform(TerminalSearch.searchAction(needle))
        }
        find.onNavigate = { [weak self] next in self?.findNext(next) }
        find.onClose = { [weak self] in self?.endSearch() }
        // Clicking into this pane's bar makes this the focused pane, so ⌘G
        // searches here.
        find.onFieldFocus = { [weak self] in self?.onFocus?() }
    }

    /// ⌘F: libghostty answers with `terminalDidStartSearch`, which opens
    /// the bar, so a search started from the user's own keybind looks the
    /// same.
    func startSearch() { perform(TerminalSearch.startAction) }

    /// ⌘E: search for the selected text.
    func searchSelection() { perform(TerminalSearch.selectionAction) }

    func findNext(_ next: Bool) {
        guard find.search.isActive, !find.search.needle.isEmpty else { return startSearch() }
        perform(TerminalSearch.navigateAction(next: next))
    }

    func endSearch() {
        perform(TerminalSearch.endAction)
        findBarView = nil
        focus()
    }

    /// The result isn't checked: libghostty answers false for actions it
    /// hands to the app (`start_search`) even though they ran.
    private func perform(_ action: String) {
        view.performBindingAction(action)
    }

    func focus() {
        guard let window = view.window, window.firstResponder !== view else { return }
        // Typing in this pane's find bar: render() calls focus() on every
        // status change, and must not pull the cursor out of the field.
        if let bar = findBarView, let responder = window.firstResponder as? NSView, responder.isDescendant(of: bar) {
            return
        }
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
    TerminalSurfacePwdDelegate, TerminalSurfaceOpenURLHandlingDelegate, TerminalSurfaceFocusDelegate,
    TerminalSurfaceSearchDelegate
{
    func terminalDidStartSearch(needle: String?) {
        let wasActive = find.search.isActive
        find.search.started(needle: needle)
        find.focusRequests += 1
        // Opening brings the last search back, and ⌘E brings a new needle:
        // run it so it's highlighted. ⌘F on an open bar only refocuses it,
        // keeping the current match. Not from inside libghostty's callback.
        let current = find.search.needle
        let newNeedle = !(needle ?? "").isEmpty
        if !current.isEmpty, !wasActive || newNeedle {
            DispatchQueue.main.async { [weak self] in self?.perform(TerminalSearch.searchAction(current)) }
        }
        if !wasActive { onSearchActiveChange?() }
    }

    func terminalDidEndSearch() {
        guard find.search.isActive else { return }
        find.search.ended()
        onSearchActiveChange?()
    }

    func terminalDidUpdateSearchTotal(_ total: Int?) {
        find.search.total = total
    }

    func terminalDidUpdateSearchSelected(_ selected: Int?) {
        find.search.selected = selected
    }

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
