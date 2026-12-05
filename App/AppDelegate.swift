import AppKit
import GhosttyTerminal

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowController: MainWindowController?

    func applicationDidFinishLaunching(_: Notification) {
        // We add our own Enter Full Screen item to the View menu; don't let
        // AppKit insert a second one.
        UserDefaults.standard.set(false, forKey: "NSFullScreenMenuItemEverywhere")
        AppearanceController.shared.apply()
        let runtime = GhosttyRuntime.make()
        let controller = MainWindowController(runtime: runtime)
        NSApp.mainMenu = MainMenu.make(workspaces: controller.workspaces, voice: controller.voice)
        controller.showWindow(nil)
        windowController = controller
        // Restore the last session, or start with one shell.
        if !controller.workspaces.restoreSession() {
            controller.workspaces.newWorkspace(nil)
        }
        controller.workspaces.startSocketServer()
        controller.workspaces.refreshAllTraces()
        NSApp.activate()
        if let issue = runtime.configIssue {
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
