import AppKit
import GhosttyTerminal

/// libghostty-spm's terminal view with fixes for text that doesn't come
/// from a key press.
final class GlassmuxTerminalView: AppTerminalView {
    /// Dictation (and other services) insert text outside any key event.
    /// The package drops such text (`guard NSApp.currentEvent != nil`), so
    /// send it ourselves on the text path, as the package does for typed text.
    override func insertText(_ string: Any, replacementRange: NSRange) {
        guard NSApp.currentEvent == nil else {
            super.insertText(string, replacementRange: replacementRange)
            return
        }
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        guard !text.isEmpty else { return }
        unmarkText()
        _ = paste(text: text)
    }

    /// With no composition, the package reports `NSNotFound`, which tells
    /// the system there's no insertion point and keeps dictation from
    /// starting. Ghostty's own app reports an empty range instead.
    override func selectedRange() -> NSRange {
        let range = super.selectedRange()
        return range.location == NSNotFound ? NSRange(location: 0, length: 0) : range
    }
}
