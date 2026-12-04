import Foundation

/// Ghostty's runtime resources (themes, shell integration, terminfo) for the
/// libghostty the Linux app ships.
///
/// Scripts/build-libghostty.sh installs them next to the library:
/// `lib/libghostty.so`, `share/ghostty/` and `share/terminfo/`. libghostty
/// finds them through `GHOSTTY_RESOURCES_DIR`, so the app sets that from the
/// library it actually loaded. That way it never picks up a different
/// Ghostty version's resources from the environment it was started in.
public enum GhosttyResources {
    /// `<prefix>/share/ghostty` for a library at `<prefix>/lib/<name>`, if
    /// Ghostty's compiled terminfo is beside it (Ghostty's own check).
    public static func directory(
        forLibraryAt libraryPath: String,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> String? {
        let lib = URL(fileURLWithPath: libraryPath).standardizedFileURL
        let share = lib.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("share")
        let resources = share.appendingPathComponent("ghostty").path
        let terminfo = share.appendingPathComponent("terminfo/x/xterm-ghostty").path
        return fileExists(resources) && fileExists(terminfo) ? resources : nil
    }
}
