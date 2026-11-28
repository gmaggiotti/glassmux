import AppKit
import Darwin
import GlassmuxCore

// Launched from inside a Claude Code session? Drop its session markers
// before any terminal starts, so agents are independent sessions (with
// transcripts, hence resumable). See InheritedEnvironment.
for name in InheritedEnvironment.namesToRemove(from: ProcessInfo.processInfo.environment) {
    unsetenv(name)
}

MainActor.assumeIsolated {
    let delegate = AppDelegate()
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.delegate = delegate
    app.run()
}
