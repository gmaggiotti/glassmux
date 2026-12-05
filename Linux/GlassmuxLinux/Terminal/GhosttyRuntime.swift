import CGtk
import CLibghostty
import Foundation
import GlassmuxCore
import GlassmuxGtkShims

/// The one libghostty app: the user's Ghostty config, the runtime callbacks,
/// and the tick that drives every surface.
///
/// Unlike the macOS package, the full libghostty loads Ghostty's config
/// files and themes itself, and skips bad lines the way Ghostty does, so we
/// hand config loading to it (see ARCHITECTURE.md → libghostty on Linux).
@MainActor
final class GhosttyRuntime {
    static let shared = GhosttyRuntime()

    private(set) var app: ghostty_app_t?
    private(set) var config: ghostty_config_t?
    /// Config problems, one line each, to show the user once.
    private(set) var configIssues: [String] = []

    /// Starts libghostty. Call once, before GTK creates any surface.
    func start() -> Bool {
        pointAtOurResources()
        guard ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == 0 else {
            log("ghostty_init failed")
            return false
        }
        guard let config = ghostty_config_new() else { return false }
        ghostty_config_load_default_files(config)
        ghostty_config_finalize(config)
        for index in 0..<ghostty_config_diagnostics_count(config) {
            let diagnostic = ghostty_config_get_diagnostic(config, index)
            configIssues.append(String(cString: diagnostic.message))
        }
        if !configIssues.isEmpty {
            log("ghostty config issues: \(configIssues.joined(separator: "; "))")
        }

        var runtime = ghostty_runtime_config_s(
            userdata: nil,
            supports_selection_clipboard: true,
            wakeup_cb: wakeupCallback,
            action_cb: actionCallback,
            read_clipboard_cb: Clipboard.readCallback,
            confirm_read_clipboard_cb: Clipboard.confirmCallback,
            write_clipboard_cb: Clipboard.writeCallback,
            close_surface_cb: closeSurfaceCallback)
        guard let app = ghostty_app_new(&runtime, config) else {
            log("ghostty_app_new failed")
            return false
        }
        self.config = config
        self.app = app
        return true
    }

    func tick() {
        if let app { ghostty_app_tick(app) }
    }

    /// Sets `GHOSTTY_RESOURCES_DIR` to the resources installed next to the
    /// libghostty we loaded. Without it, libghostty uses whatever the
    /// environment says, often another Ghostty's (glassmux launched from a
    /// Ghostty window), or nothing (no themes, no terminfo).
    private func pointAtOurResources() {
        guard let path = glassmux_libghostty_path() else {
            log("couldn't locate libghostty; using GHOSTTY_RESOURCES_DIR as is")
            return
        }
        let library = String(cString: path)
        if let resources = GhosttyResources.directory(forLibraryAt: library) {
            setenv("GHOSTTY_RESOURCES_DIR", resources, 1)
            log("ghostty resources: \(resources)")
        } else {
            log("no Ghostty resources next to \(library); themes and terminfo may be missing")
        }
    }
}

/// glassmux's log lines all start with "glassmux:", for grep.
func log(_ message: String) {
    FileHandle.standardError.write(Data("glassmux: \(message)\n".utf8))
}

// MARK: - Runtime callbacks (C function pointers, so no captures)

/// Any thread: only schedules a tick on the GTK main loop.
private let wakeupCallback: ghostty_runtime_wakeup_cb = { _ in
    g_idle_add(
        { _ in
            MainActor.assumeIsolated { GhosttyRuntime.shared.tick() }
            return 0  // G_SOURCE_REMOVE
        }, nil)
}

/// Called during a tick, on the main thread.
private let actionCallback: ghostty_runtime_action_cb = { app, target, action in
    MainActor.assumeIsolated {
        switch action.tag {
        case GHOSTTY_ACTION_QUIT:
            g_application_quit(g_application_get_default())
            return true
        case GHOSTTY_ACTION_COLOR_CHANGE, GHOSTTY_ACTION_CONFIG_CHANGE:
            return true
        default:
            guard target.tag == GHOSTTY_TARGET_SURFACE, let surface = target.target.surface,
                let pane = TerminalPane.from(ghostty_surface_userdata(surface))
            else { return false }
            return pane.perform(action)
        }
    }
}

private let closeSurfaceCallback: ghostty_runtime_close_surface_cb = { userdata, processAlive in
    // Raw pointers aren't Sendable; this runs on the main thread anyway.
    nonisolated(unsafe) let userdata = userdata
    MainActor.assumeIsolated {
        TerminalPane.from(userdata)?.surfaceClosed(processAlive: processAlive)
    }
}
