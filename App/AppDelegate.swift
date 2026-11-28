import AppKit
import GhosttyTerminal

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowController: MainWindowController?

    func applicationDidFinishLaunching(_: Notification) {
        NSApp.mainMenu = MainMenu.make()
        let runtime = GhosttyRuntime.make()
        let controller = MainWindowController(runtime: runtime)
        controller.showWindow(nil)
        windowController = controller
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
        TerminalFileStaging.removeAllFiles()
    }

    func applicationSupportsSecureRestorableState(_: NSApplication) -> Bool {
        true
    }
}
