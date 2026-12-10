// glassmux for Linux (docs/LINUX_APP_PLAN.md): a GTK 4 app whose terminals
// are libghostty surfaces.
import CGtk
import CLibghostty
import Foundation
import Gtk

@MainActor
func runApp() -> Int32 {
    Shortcuts.load()  // first: freed shortcuts change libghostty's config
    guard GhosttyRuntime.shared.start() else {
        log("couldn't start libghostty")
        return 1
    }
    let app = Application(applicationId: "dev.glassmux.app")
    // A second launch activates this instance again. swift-cross-ui only
    // handles the first activation; bring the window forward on the others.
    typealias ActivateHandler = @convention(c) (gpointer?, gpointer?) -> Void
    let activated: ActivateHandler = { _, _ in
        MainActor.assumeIsolated {
            if let window = MainWindow.all.first { gtk_window_present(window.gtkWindow) }
        }
    }
    connectSignal(UnsafeMutableRawPointer(app.gobjectPointer), "activate", activated, data: nil)
    app.run { window in
        MainActor.assumeIsolated {
            Appearance.shared.start()
            if let ghosttyApp = GhosttyRuntime.shared.app {
                ghostty_app_set_color_scheme(ghosttyApp, Appearance.shared.colorScheme)
            }
            if let config = GhosttyRuntime.shared.config {
                Styles.install(dim: GhosttyRuntime.dimStyle(config))
            }
            let main = MainWindow(window: window)
            MainWindow.all.append(main)
            main.show()
        }
    }
    return 0
}

exit(MainActor.assumeIsolated { runApp() })
