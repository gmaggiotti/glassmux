import CGtk
import CLibghostty
import Foundation
import GlassmuxCore

/// The app's CSS, and the colors and icons for agent status.
@MainActor
enum Styles {
    /// The status colors, the same in light and dark (as on macOS: blue
    /// working, orange blocked, green done, gray quiet).
    static let working = "#3584e4"
    static let waiting = "#e66100"
    static let done = "#2ec27e"
    static let quiet = "#8a8a8a"

    private static var provider: UnsafeMutablePointer<GtkCssProvider>?

    /// Installs the stylesheet, with unfocused panes veiled in `dim`.
    static func install(dim: (color: ghostty_config_color_s, alpha: Double)) {
        let css = """
            glassmux-panes { background-color: alpha(currentColor, 0.18); }
            .glassmux-dim {
              background-color: rgba(\(dim.color.r), \(dim.color.g), \(dim.color.b), \(dim.alpha));
            }
            .glassmux-pane-header {
              padding: 0 8px;
              font-size: smaller;
              background-color: alpha(currentColor, 0.05);
              box-shadow: inset 0 -1px alpha(currentColor, 0.15);
            }
            .glassmux-pane-header.focused { background-color: alpha(currentColor, 0.11); }
            .glassmux-pane-header .name { font-weight: bold; }
            .glassmux-header-menu { min-height: 0; min-width: 0; padding: 0 4px; margin: 1px 0; }
            .glassmux-ring {
              border: 2px solid \(waiting);
              border-radius: 3px;
              animation: glassmux-pulse 1.2s ease-in-out infinite alternate;
            }
            @keyframes glassmux-pulse {
              from { border-color: alpha(\(waiting), 1); }
              to { border-color: alpha(\(waiting), 0.3); }
            }
            .glassmux-sidebar-row { padding: 4px 2px; }
            .glassmux-sidebar-row .name { font-weight: 500; }
            .glassmux-sidebar-row .caption { font-size: smaller; }
            .glassmux-sidebar-row.agent { padding-left: 20px; }
            .glassmux-attention { min-width: 7px; min-height: 7px; border-radius: 4px; }
            .glassmux-attention.blocked { background-color: \(waiting); }
            .glassmux-attention.done { background-color: \(done); }
            .status-working { color: \(working); }
            .status-waiting { color: \(waiting); }
            .status-done { color: \(done); }
            """
        guard let display = gdk_display_get_default() else { return }
        if provider == nil {
            provider = gtk_css_provider_new()
            gtk_style_context_add_provider_for_display(
                display, OpaquePointer(provider), guint(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION))
        }
        gtk_css_provider_load_from_string(provider, css)
    }

    /// The CSS class for a status label's color, if it has one.
    static func statusClass(_ status: AgentStatus?, attention: Attention?) -> String? {
        if status == .waiting { return "status-waiting" }
        if attention == .done { return "status-done" }
        if status == .working { return "status-working" }
        return nil
    }

    /// The icon's tint, as on macOS: idle is green only while the finished
    /// work is unseen.
    static func statusColor(_ status: AgentStatus?, attention: Attention?) -> String {
        switch status {
        case .working: working
        case .waiting: waiting
        case .idle where attention == .done: done
        default: quiet
        }
    }

    // MARK: - The robot icon

    private static var robots: [String: OpaquePointer] = [:]

    /// The agent icon in `color`. GTK recolors symbolic icons by filling
    /// them, which would turn this outline into a blob, so we render one
    /// texture per color instead.
    static func robot(color: String) -> OpaquePointer? {
        if let texture = robots[color] { return texture }
        let svg = robotSVG.replacingOccurrences(of: "#000000", with: color)
        let bytes = Array(svg.utf8).withUnsafeBytes { g_bytes_new($0.baseAddress, gsize($0.count)) }
        defer { g_bytes_unref(bytes) }
        var error: UnsafeMutablePointer<GError>?
        guard let texture = gdk_texture_new_from_bytes(bytes, &error) else {
            if let error {
                log("couldn't draw the robot icon: \(String(cString: error.pointee.message))")
                g_error_free(error)
            }
            return nil
        }
        robots[color] = texture
        return texture
    }

    /// Tabler Icons' "robot" (MIT), the same as the macOS asset, at 48 px
    /// so it stays sharp on 2× displays.
    private static let robotSVG = """
        <svg xmlns="http://www.w3.org/2000/svg" width="48" height="48" viewBox="0 0 24 24" fill="none" \
        stroke="#000000" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
        <path d="M8 4h8a2 2 0 0 1 2 2v4a2 2 0 0 1 -2 2h-8a2 2 0 0 1 -2 -2v-4a2 2 0 0 1 2 -2z"/>
        <path d="M12 2v2"/><path d="M9 12v9"/><path d="M15 12v9"/><path d="M5 16l4 -2"/>
        <path d="M15 14l4 2"/><path d="M9 18h6"/><path d="M10 8v.01"/><path d="M14 8v.01"/>
        </svg>
        """
}
