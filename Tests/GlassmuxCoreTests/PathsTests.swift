import Foundation
import Testing

@testable import GlassmuxCore

struct PathsTests {
    let home = URL(fileURLWithPath: "/home/u", isDirectory: true)

    func paths(_ env: [String: String] = [:], _ layout: Paths.Layout) -> Paths {
        Paths(environment: env, homeDirectory: home, layout: layout)
    }

    @Test func singleDirectoryKeepsEverythingInDotGlassmux() {
        let p = paths([:], .singleDirectory)
        #expect(p.database.path == "/home/u/.glassmux/state.db")
        #expect(p.session.path == "/home/u/.glassmux/session.json")
        #expect(p.pricing.path == "/home/u/.glassmux/pricing.json")
        #expect(p.worktrees.path == "/home/u/.glassmux/worktrees")
        #expect(p.socket.path == "/home/u/.glassmux/glassmux.sock")
    }

    @Test func singleDirectoryIgnoresXDGVariables() {
        let p = paths(["XDG_STATE_HOME": "/s", "XDG_RUNTIME_DIR": "/run/user/1"], .singleDirectory)
        #expect(p.database.path == "/home/u/.glassmux/state.db")
        #expect(p.socket.path == "/home/u/.glassmux/glassmux.sock")
    }

    @Test func xdgDefaultsWhenNothingIsSet() {
        let p = paths([:], .xdg)
        #expect(p.database.path == "/home/u/.local/state/glassmux/state.db")
        #expect(p.session.path == "/home/u/.local/state/glassmux/session.json")
        #expect(p.pricing.path == "/home/u/.config/glassmux/pricing.json")
        #expect(p.settings.path == "/home/u/.config/glassmux/settings.json")
        #expect(p.worktrees.path == "/home/u/.local/share/glassmux/worktrees")
        // No runtime directory: the socket falls back to the state directory.
        #expect(p.socket.path == "/home/u/.local/state/glassmux/glassmux.sock")
    }

    @Test func xdgUsesTheVariablesWhenSet() {
        let p = paths(
            [
                "XDG_STATE_HOME": "/x/state", "XDG_CONFIG_HOME": "/x/config",
                "XDG_DATA_HOME": "/x/data", "XDG_RUNTIME_DIR": "/run/user/1000",
            ], .xdg)
        #expect(p.stateDirectory.path == "/x/state/glassmux")
        #expect(p.database.path == "/x/state/glassmux/state.db")
        #expect(p.pricing.path == "/x/config/glassmux/pricing.json")
        #expect(p.worktrees.path == "/x/data/glassmux/worktrees")
        #expect(p.socket.path == "/run/user/1000/glassmux.sock")
    }

    @Test func xdgIgnoresEmptyAndRelativeVariables() {
        let p = paths(
            [
                "XDG_STATE_HOME": "", "XDG_CONFIG_HOME": "relative/config",
                "XDG_DATA_HOME": "", "XDG_RUNTIME_DIR": "run",
            ], .xdg)
        #expect(p.database.path == "/home/u/.local/state/glassmux/state.db")
        #expect(p.pricing.path == "/home/u/.config/glassmux/pricing.json")
        #expect(p.worktrees.path == "/home/u/.local/share/glassmux/worktrees")
        #expect(p.socket.path == "/home/u/.local/state/glassmux/glassmux.sock")
    }

    @Test(arguments: [Paths.Layout.singleDirectory, .xdg])
    func glassmuxHomePutsEverythingInOneDirectory(layout: Paths.Layout) {
        let p = paths(["GLASSMUX_HOME": "/tmp/gh", "XDG_RUNTIME_DIR": "/run/user/1000"], layout)
        #expect(p.database.path == "/tmp/gh/state.db")
        #expect(p.pricing.path == "/tmp/gh/pricing.json")
        #expect(p.worktrees.path == "/tmp/gh/worktrees")
        #expect(p.socket.path == "/tmp/gh/glassmux.sock")
    }

    @Test(arguments: [Paths.Layout.singleDirectory, .xdg])
    func glassmuxSocketOverridesTheSocketOnly(layout: Paths.Layout) {
        let p = paths(["GLASSMUX_SOCKET": "/tmp/s.sock", "XDG_RUNTIME_DIR": "/run/user/1000"], layout)
        #expect(p.socket.path == "/tmp/s.sock")
        #expect(p.database.path.hasPrefix("/home/u/"))
    }

    @Test func currentLayoutMatchesThePlatform() {
        #if os(Linux)
            #expect(Paths.Layout.current == .xdg)
        #else
            #expect(Paths.Layout.current == .singleDirectory)
        #endif
    }
}
