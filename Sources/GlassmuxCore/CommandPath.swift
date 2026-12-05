import Foundation

/// How `glassmux` is found from inside a pane.
///
/// libghostty appends the running binary's directory (the app's
/// `Contents/MacOS`) to every shell's PATH. That directory holds the app's
/// own executable, `Glassmux`, and macOS volumes are case-insensitive by
/// default, so typing `glassmux` there would launch a second copy of the
/// app instead of the CLI. The app therefore ships a `glassmux` link to its
/// CLI in a directory of its own and puts that first on the panes' PATH.
public enum CommandPath {
    /// Where the bundle keeps the `glassmux` link, relative to the bundle.
    public static let bundleBinDir = "Contents/Resources/bin"

    /// `path` with `dir` moved to the front (any other copy of it removed).
    public static func prepending(_ dir: String, to path: String?) -> String {
        let rest = (path ?? "").split(separator: ":", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { $0 != dir }
        return ([dir] + rest).joined(separator: ":")
    }
}
