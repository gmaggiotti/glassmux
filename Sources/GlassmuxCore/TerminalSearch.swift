import Foundation

/// Finding text in a terminal's scrollback. libghostty does the matching and
/// highlighting; glassmux drives it with Ghostty binding actions and shows
/// what it reports (`TerminalSurfaceSearchDelegate`) in a find bar.
public struct TerminalSearch: Equatable, Sendable {
    /// Whether the find bar is showing.
    public var isActive = false
    public var needle = ""
    /// Matches in the scrollback; nil until libghostty has counted.
    public var total: Int?
    /// The highlighted match, counted from 0 as libghostty reports it.
    public var selected: Int?

    public init() {}

    // Ghostty binding actions (checked against the bundled libghostty).
    public static let startAction = "start_search"
    public static let endAction = "end_search"
    /// Start a search for the current selection.
    public static let selectionAction = "search_selection"

    /// Search for `needle`. Everything after the first colon is the needle,
    /// so colons in it are fine.
    public static func searchAction(_ needle: String) -> String { "search:" + needle }

    public static func navigateAction(next: Bool) -> String {
        "navigate_search:" + (next ? "next" : "previous")
    }

    /// Shown next to the field: "3 of 12", "No matches", or nothing while
    /// the field is empty or the count isn't in yet.
    public var countLabel: String {
        guard !needle.isEmpty, let total else { return "" }
        guard total > 0 else { return "No matches" }
        guard let selected, selected >= 0, selected < total else { return total == 1 ? "1 match" : "\(total) matches" }
        return "\(selected + 1) of \(total)"
    }

    /// libghostty started a search, from our menu or the user's own keybind.
    /// A needle comes with "use selection"; a plain start keeps what was
    /// typed, so ⌘F reopens the last search.
    public mutating func started(needle: String?) {
        isActive = true
        if let needle, !needle.isEmpty { self.needle = needle }
    }

    /// The user typed. Old counts belong to the old needle.
    public mutating func typed(_ needle: String) {
        guard needle != self.needle else { return }
        self.needle = needle
        total = nil
        selected = nil
    }

    public mutating func ended() {
        isActive = false
        total = nil
        selected = nil
    }
}
