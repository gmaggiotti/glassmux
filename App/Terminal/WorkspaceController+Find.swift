import AppKit
import GlassmuxCore

/// Edit → Find: scrollback search in the focused terminal. libghostty
/// matches and highlights; the pane's find bar shows the count.
extension WorkspaceController {
    /// The focused pane's terminal, or nil (a browser, or no pane).
    var focusedTerminal: TerminalPane? { list.focusedPane.flatMap { panes[$0] } }

    @objc func findInTerminal(_: Any?) {
        guard let pane = focusedTerminal else { return NSSound.beep() }
        pane.startSearch()
    }

    @objc func findNextInTerminal(_: Any?) {
        focusedTerminal?.findNext(true)
    }

    @objc func findPreviousInTerminal(_: Any?) {
        focusedTerminal?.findNext(false)
    }

    @objc func useSelectionForFind(_: Any?) {
        focusedTerminal?.searchSelection()
    }
}
