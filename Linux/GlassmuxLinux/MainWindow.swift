import CGtk
import CLibghostty
import Foundation
import Gtk

/// The window: for now (M2), one terminal running the user's shell in $HOME.
@MainActor
final class MainWindow {
    /// Every window, kept alive while the app runs (C callbacks point at them).
    static var all: [MainWindow] = []

    let window: ApplicationWindow
    let pane = TerminalPane()
    /// Set once the user agreed to close with a program still running.
    private var closeConfirmed = false

    var gtkWindow: UnsafeMutablePointer<GtkWindow> {
        UnsafeMutablePointer(OpaquePointer(window.gobjectPointer))
    }

    init(window: ApplicationWindow) {
        self.window = window
        window.title = "glassmux"
        gtk_window_set_default_size(gtkWindow, 960, 640)
        gtk_window_set_child(gtkWindow, pane.view)
        pane.window = gtkWindow
        pane.onTitleChange = { [weak self] title in
            self?.window.title = title
        }
        pane.onClose = { [weak self] in
            guard let self else { return }
            self.closeConfirmed = true
            self.closeRequested()
        }
        window.notifyIsActive = { active in
            if let app = GhosttyRuntime.shared.app { ghostty_app_set_focus(app, active) }
        }
        Appearance.shared.onChange = { [weak self] scheme in
            self?.pane.setColorScheme(scheme)
        }

        // We always handle close-request and destroy the window ourselves:
        // swift-cross-ui connects a handler to it that returns void, so the
        // signal's gboolean result is garbage and often reads as "handled".
        typealias CloseHandler = @convention(c) (gpointer?, gpointer?) -> gboolean
        let closeRequest: CloseHandler = { _, data in
            MainActor.assumeIsolated {
                Unmanaged<MainWindow>.fromOpaque(data!).takeUnretainedValue().closeRequested()
            }
            return 1
        }
        connectSignal(
            gtkWindow.raw, "close-request", closeRequest, data: Unmanaged.passUnretained(self).toOpaque())
    }

    func show() {
        gtk_window_present(gtkWindow)
        pane.start(workingDirectory: FileManager.default.homeDirectoryForCurrentUser.path)
        pane.focus()
        showConfigIssues()
    }

    /// Closes the window, after asking if a program other than the idle
    /// shell is running, as Ghostty does.
    private func closeRequested() {
        guard closeConfirmed || !pane.needsConfirmClose else {
            showChoice(
                parent: gtkWindow, message: "Close this window?",
                detail: "A program is still running in the terminal. Closing ends it.",
                buttons: ["Cancel", "Close"], cancel: 0, default: 0
            ) { [weak self] choice in
                guard let self, choice == 1 else { return }
                self.closeConfirmed = true
                self.closeRequested()
            }
            return
        }
        // Destroying the window sends the pane focus-leave, so the pane
        // (its surface and input method) must still be there.
        gtk_window_destroy(gtkWindow)
        pane.close()
        MainWindow.all.removeAll { $0 === self }
    }

    private func showConfigIssues() {
        let issues = GhosttyRuntime.shared.configIssues
        guard !issues.isEmpty else { return }
        showChoice(
            parent: gtkWindow, message: "Some Ghostty config lines were skipped",
            detail: issues.map { "• \($0)" }.joined(separator: "\n"), buttons: ["OK"], cancel: 0, default: 0
        ) { _ in }
    }
}
