import Foundation
import Testing

@testable import GlassmuxCore

struct GhosttyUserConfigTests {
    @Test func candidatesFollowGhosttyOrder() {
        let home = URL(fileURLWithPath: "/Users/u")
        let c = GhosttyUserConfig.candidateFiles(environment: [:], home: home).map(\.path)
        #expect(
            c == [
                "/Users/u/.config/ghostty/config.ghostty",
                "/Users/u/.config/ghostty/config",
                "/Users/u/Library/Application Support/com.mitchellh.ghostty/config.ghostty",
                "/Users/u/Library/Application Support/com.mitchellh.ghostty/config",
            ])
        let x = GhosttyUserConfig.candidateFiles(environment: ["XDG_CONFIG_HOME": "/x"], home: home)
        #expect(x[0].path == "/x/ghostty/config.ghostty")
    }

    @Test func extractsThemeAndKeepsTheRest() {
        let cfg = GhosttyUserConfig.compose([
            (URL(fileURLWithPath: "/a/config"), "font-size = 14\ntheme = Dracula\n# theme = Nope"),
            (URL(fileURLWithPath: "/b/config"), "theme = \"Catppuccin Mocha\""),
        ])
        #expect(cfg.theme == .single("Catppuccin Mocha"))
        #expect(cfg.contents.contains("font-size = 14"))
        #expect(cfg.contents.contains("# theme = Nope"))
        #expect(!cfg.contents.contains("theme = Dracula"))
    }

    @Test func parsesLightDarkThemes() {
        #expect(
            GhosttyUserConfig.ThemeSetting(parsing: "light:Alabaster, dark:Afterglow")
                == .lightDark(light: "Alabaster", dark: "Afterglow"))
        #expect(
            GhosttyUserConfig.ThemeSetting(parsing: "dark:Afterglow")
                == .lightDark(light: "Afterglow", dark: "Afterglow"))
        #expect(GhosttyUserConfig.ThemeSetting(parsing: "") == nil)
    }

    @Test func pinsRelativeIncludes() {
        let cfg = GhosttyUserConfig.compose([
            (
                URL(fileURLWithPath: "/home/.config/ghostty/config"),
                "config-file = keys.conf\nconfig-file = ?\"../shared/x\"\nconfig-file = /abs"
            )
        ])
        #expect(cfg.contents.contains(#"config-file = "/home/.config/ghostty/keys.conf""#))
        #expect(cfg.contents.contains(#"config-file = ?"/home/.config/shared/x""#))
        #expect(cfg.contents.contains(#"config-file = "/abs""#))
    }

    @Test func loadsOnlyExistingFiles() throws {
        let tmp = try TempDir()
        let dir = try tmp.sub("Library/Application Support/com.mitchellh.ghostty")
        try "theme = Dracula\n".write(
            to: dir.appendingPathComponent("config.ghostty"), atomically: true, encoding: .utf8)
        let cfg = GhosttyUserConfig.load(environment: [:], home: tmp.url)
        #expect(cfg.files.count == 1)
        #expect(cfg.theme == .single("Dracula"))
    }
}

struct GhosttyDiagnosticsTests {
    @Test func mapsDiagnosticsBackToUserFilesAndDropsThem() throws {
        let file = URL(fileURLWithPath: "/u/.config/ghostty/config")
        let cfg = GhosttyUserConfig.compose([(file, "theme = Dracula\nfont-size = 14\nbogus-key = 1")])
        // Generated text: 1 "# from", 2 font-size, 3 bogus-key (theme removed).
        let issue = "ghostty config diagnostics: /var/T/x.conf:3:bogus-key: unknown field | weird"
        let d = cfg.diagnostics(from: issue)
        #expect(
            d == [
                .init(lineIndex: 2, message: "/u/.config/ghostty/config:3: bogus-key: unknown field"),
                .init(lineIndex: nil, message: "weird"),
            ])
        let fixed = cfg.removingLines(at: [2])
        #expect(fixed.contents.contains("font-size = 14"))
        #expect(!fixed.contents.contains("bogus-key"))
    }

    @Test func nonDiagnosticIssuesPassThrough() {
        let cfg = GhosttyUserConfig.compose([])
        #expect(cfg.diagnostics(from: "boom") == [.init(lineIndex: nil, message: "boom")])
    }
}

struct ReservedKeysAndAppearanceTests {
    @Test func reservedKeysAreUnboundAfterUserConfig() throws {
        let cfg = GhosttyUserConfig.compose([(URL(fileURLWithPath: "/c"), "keybind = super+ctrl+f=toggle_fullscreen")])
        let text = cfg.contents
        let user = try #require(text.range(of: "keybind = super+ctrl+f=toggle_fullscreen"))
        let ours = try #require(text.range(of: "keybind = super+ctrl+f=unbind"))
        #expect(user.lowerBound < ours.lowerBound, "glassmux's unbind must come last to win")
        for key in GhosttyUserConfig.reservedKeys {
            #expect(text.contains("keybind = \(key)=unbind"))
        }
    }

    @Test func appearanceToggleFlipsWhatIsShowing() {
        #expect(AppearanceMode.system.toggled(currentlyDark: true) == .light)
        #expect(AppearanceMode.system.toggled(currentlyDark: false) == .dark)
        #expect(AppearanceMode.dark.toggled(currentlyDark: true) == .light)
        #expect(AppearanceMode(rawValue: "dark") == .dark)
    }
}
