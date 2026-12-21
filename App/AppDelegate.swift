import AppKit
import GhosttyTerminal
import GlassmuxCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowController: MainWindowController?

    func applicationDidFinishLaunching(_: Notification) {
        // We add our own Enter Full Screen item to the View menu; don't let
        // AppKit insert a second one.
        UserDefaults.standard.set(false, forKey: "NSFullScreenMenuItemEverywhere")
        AppearanceController.shared.apply()
        // Shortcuts first: the terminal's config unbinds the keys they use.
        let (keys, keyProblems) = Keybindings.load()
        let runtime = GhosttyRuntime.make(config: .load(keybindings: keys))
        let controller = MainWindowController(runtime: runtime)
        NSApp.mainMenu = MainMenu.make(workspaces: controller.workspaces, voice: controller.voice, keys: keys)
        controller.showWindow(nil)
        windowController = controller
        // Restore the last session, or start with one shell.
        if !controller.workspaces.restoreSession() {
            controller.workspaces.newWorkspace(nil)
        }
        controller.workspaces.startSocketServer()
        controller.workspaces.refreshAllTraces()
        NSApp.activate()
        var issues: [String] = []
        if !keyProblems.isEmpty {
            issues.append(
                "These glassmux shortcuts kept their defaults:\n"
                    + keyProblems.map { "• \($0.message)" }.joined(separator: "\n"))
        }
        if let issue = runtime.configIssue { issues.append(issue) }
        if !issues.isEmpty {
            let issue = issues.joined(separator: "\n\n")
            NSLog("glassmux: config issue: %@", issue)
            controller.presentConfigIssue(issue)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_: Notification) {
        windowController?.workspaces.saveSession()
        windowController?.workspaces.socketServer?.stop()
        TerminalFileStaging.removeAllFiles()
    }

    func applicationSupportsSecureRestorableState(_: NSApplication) -> Bool {
        true
    }
}
