import Foundation
import Testing

@testable import GlassmuxCore

struct LinuxDefaultKeybindingsTests {
    let linux = Keybindings.defaults(for: .linux)

    @Test func everyChordIsUnique() {
        let chords = linux.shortcuts.map(\.chord)
        #expect(Set(chords).count == chords.count)
    }

    @Test func everyCommandHasOneChord() {
        let commands = linux.shortcuts.map(\.command)
        #expect(Set(commands).count == commands.count)
    }

    @Test func everyChordHoldsCtrlAndNeverSuper() {
        // Ctrl or Alt alone belongs to the shell, Super to the desktop.
        for shortcut in linux.shortcuts {
            #expect(shortcut.chord.modifiers.contains(.ctrl), "\(shortcut.chord.label)")
            #expect(
                shortcut.chord.modifiers.contains(.shift) || shortcut.chord.modifiers.contains(.alt),
                "\(shortcut.chord.label)")
            #expect(!shortcut.chord.modifiers.contains(.super), "\(shortcut.chord.label)")
        }
    }

    @Test func splitsFollowGhostty() {
        #expect(linux.chord(for: .split(.right))?.label == "Ctrl+Shift+O")
        #expect(linux.chord(for: .split(.down))?.label == "Ctrl+Shift+E")
        #expect(linux.chord(for: .toggleZoom)?.label == "Ctrl+Shift+Enter")
    }

    @Test func looksUpByChord() {
        let ctrlShift: KeyChord.Modifiers = [.ctrl, .shift]
        #expect(linux.command(for: [KeyChord(.character("t"), ctrlShift)]) == .newWorkspace)
        #expect(linux.command(for: [KeyChord(.character("3"), ctrlShift)]) == .selectWorkspace(2))
        #expect(linux.command(for: [KeyChord(.character("3"), [.ctrl, .alt])]) == .focusPane(2))
        #expect(linux.command(for: [KeyChord(.arrow(.left), [.ctrl, .alt])]) == .focus(.left))
        #expect(
            linux.command(for: [KeyChord(.arrow(.up), [.ctrl, .alt, .shift])]) == .resize(.up))
        #expect(linux.command(for: [KeyChord(.character("n"), [.ctrl, .alt, .shift])]) == .swap(.down))
        #expect(linux.command(for: [KeyChord(.character("h"), [.ctrl, .alt, .shift])]) == .swap(.left))
    }

    @Test func agentKeysAddAltToTheMacOSLetters() {
        #expect(linux.chord(for: .newAgent)?.label == "Ctrl+Alt+Shift+A")
        #expect(linux.chord(for: .jumpToWaitingAgent)?.label == "Ctrl+Alt+Shift+U")
        // Ctrl+Shift+U is the input method's Unicode entry.
        #expect(linux.command(for: [KeyChord(.character("u"), [.ctrl, .shift])]) == nil)
    }

    /// Ghostty's default Linux bindings (src/config/Config.zig at the pinned
    /// commit) that do something glassmux doesn't. None may be taken.
    @Test func leavesGhosttysOwnBindingsAlone() {
        let ctrlShift: KeyChord.Modifiers = [.ctrl, .shift]
        var ghostty: [KeyChord] = FocusDirection.allCases.map { KeyChord(.arrow($0), ctrlShift) }  // prompts, tabs
        ghostty += ["a", "c", "v", "f", "i", "j", "n", "p", ","].map { KeyChord(.character($0), ctrlShift) }
        ghostty += [
            KeyChord(.character("j"), [.ctrl, .alt, .shift]),  // write screen to file, open
            KeyChord(.enter, .ctrl),  // fullscreen
            KeyChord(.character("="), .ctrl), KeyChord(.character("-"), .ctrl), KeyChord(.character("0"), .ctrl),
        ]
        for chord in ghostty {
            #expect(linux.command(for: [chord]) == nil, "\(chord.label) is Ghostty's")
        }
    }

    @Test func plainCtrlKeysStayWithTheShell() {
        #expect(linux.command(for: [KeyChord(.character("t"), .ctrl)]) == nil)
        #expect(linux.command(for: [KeyChord(.character("w"), .ctrl)]) == nil)
        // Ctrl+Shift+C/V are Ghostty's copy and paste.
        #expect(linux.command(for: [KeyChord(.character("c"), [.ctrl, .shift])]) == nil)
        #expect(linux.command(for: [KeyChord(.character("v"), [.ctrl, .shift])]) == nil)
    }

    @Test func triesEachReadingOfTheKey() {
        // A key on a non-Latin layout also reads as its Latin character.
        let chords = [KeyChord(.character("е"), [.ctrl, .shift]), KeyChord(.character("t"), [.ctrl, .shift])]
        #expect(linux.command(for: chords) == .newWorkspace)
    }

    @Test func labels() {
        #expect(KeyChord(.character("w"), [.ctrl, .alt, .shift]).label == "Ctrl+Alt+Shift+W")
        #expect(KeyChord(.arrow(.right), [.ctrl, .alt]).label == "Ctrl+Alt+Right")
        #expect(KeyChord(.character("]"), [.ctrl, .shift]).label == "Ctrl+Shift+]")
    }

    @Test func titles() {
        #expect(WorkspaceCommand.selectWorkspace(0).title == "Workspace 1")
        #expect(WorkspaceCommand.resize(.up).title == "Move Divider Up")
    }
}

struct KeybindingParserTests {
    func parse(_ text: String, _ platform: Platform = .linux) -> (Keybindings, [GlassmuxError]) {
        Keybindings.parse(text, file: "/c", platform: platform)
    }

    @Test func readsGhosttyTriggers() throws {
        #expect(try KeyChord(trigger: "ctrl+shift+o") == KeyChord(.character("o"), [.ctrl, .shift]))
        #expect(try KeyChord(trigger: "cmd+d") == KeyChord(.character("d"), .super))
        #expect(try KeyChord(trigger: "Ctrl+Alt+arrow_left") == KeyChord(.arrow(.left), [.ctrl, .alt]))
        #expect(try KeyChord(trigger: "super+shift+bracket_right") == KeyChord(.character("]"), [.super, .shift]))
        #expect(try KeyChord(trigger: "ctrl+alt+=") == KeyChord(.character("="), [.ctrl, .alt]))
        #expect(try KeyChord(trigger: "ctrl+shift+digit_3") == KeyChord(.character("3"), [.ctrl, .shift]))
        #expect(try KeyChord(trigger: "ctrl+shift+enter") == KeyChord(.enter, [.ctrl, .shift]))
        #expect(throws: GlassmuxError.self) { try KeyChord(trigger: "hyper+x") }
        #expect(throws: GlassmuxError.self) { try KeyChord(trigger: "ctrl+a>ctrl+b") }
        #expect(throws: GlassmuxError.self) { try KeyChord(trigger: "global:ctrl+x") }
        #expect(throws: GlassmuxError.self) { try KeyChord(trigger: "ctrl+page_up") }
    }

    @Test func triggersRoundTrip() throws {
        for platform in [Platform.linux, .macOS] {
            for shortcut in Keybindings.defaults(for: platform).shortcuts {
                #expect(try KeyChord(trigger: shortcut.chord.ghosttyTrigger) == shortcut.chord)
            }
        }
    }

    @Test func unbindsAKeyByPositionAndCharacter() throws {
        #expect(try KeyChord(trigger: "super+1").ghosttyTriggers == ["super+digit_1", "super+1"])
        #expect(
            try KeyChord(trigger: "super+shift+[").ghosttyTriggers == ["super+shift+bracket_left", "super+shift+["])
        #expect(try KeyChord(trigger: "ctrl+alt+=").ghosttyTriggers == ["ctrl+alt+equal", "ctrl+alt+="])
        // One name covers these.
        for trigger in ["super+d", "super+shift+enter", "ctrl+alt+arrow_left", "alt+space"] {
            #expect(try KeyChord(trigger: trigger).ghosttyTriggers == [trigger])
        }
        // Freed keys too, or Ghostty's own binding would keep them.
        let (table, _) = parse("keybind = super+1=unbind", .macOS)
        #expect(table.ghosttyTriggersFreed == ["super+digit_1", "super+1"])
    }

    @Test func actionNamesRoundTrip() {
        for command in WorkspaceCommand.all {
            #expect(WorkspaceCommand(name: command.name) == command)
        }
        #expect(Set(WorkspaceCommand.all.map(\.name)).count == WorkspaceCommand.all.count)
        #expect(WorkspaceCommand(name: "split-right") == .split(.right))
        #expect(WorkspaceCommand(name: "focus-workspace:3") == .selectWorkspace(2))
        #expect(WorkspaceCommand(name: "focus-pane:left") == .focus(.left))
    }

    @Test func rebindingMovesTheAction() {
        let (table, problems) = parse("# mine\n\nkeybind = ctrl+shift+x=split-right\n")
        #expect(problems.isEmpty)
        #expect(table.chord(for: .split(.right))?.label == "Ctrl+Shift+X")
        #expect(table.command(for: [KeyChord(.character("o"), [.ctrl, .shift])]) == nil, "the old key is free")
        #expect(table.ghosttyTriggersFreed == ["ctrl+shift+o"])
        #expect(table.ghosttyTriggersInUse.contains("ctrl+shift+x"))
    }

    @Test func severalKeysForOneAction() {
        let (table, _) = parse("keybind = ctrl+shift+x=split-right\nkeybind = ctrl+shift+y=split-right")
        #expect(table.command(for: [KeyChord(.character("x"), [.ctrl, .shift])]) == .split(.right))
        #expect(table.command(for: [KeyChord(.character("y"), [.ctrl, .shift])]) == .split(.right))
    }

    @Test func listsEveryKeyOfAnAction() {
        let (table, _) = parse("keybind = ctrl+shift+x=split-right\nkeybind = ctrl+shift+y=split-right")
        #expect(table.chords(for: .split(.right)).map(\.label) == ["Ctrl+Shift+X", "Ctrl+Shift+Y"])
        #expect(table.chords(for: .split(.down)).map(\.label) == ["Ctrl+Shift+E"])
        #expect(table.chords(for: .renameWorkspace).isEmpty)
    }

    @Test func readsTheReadmesExample() {
        let text = """
            keybind = super+shift+x=split-right   # Split Right is now ⇧⌘X; ⌘D goes to the terminal
            keybind = ctrl+alt+h=focus-pane:left  # on Linux, instead of Ctrl+Alt+←
            keybind = super+e=unbind              # ⌘E does nothing in glassmux
            """
        let (table, problems) = parse(text, .macOS)
        #expect(problems.isEmpty)
        #expect(table.chord(for: .split(.right))?.ghosttyTrigger == "super+shift+x")
        #expect(table.chord(for: .focus(.left))?.ghosttyTrigger == "ctrl+alt+h")
        #expect(table.chord(for: .useSelectionForFind) == nil)
    }

    @Test func aHashCanStillBeAKey() {
        let (table, problems) = parse("  # a comment\nkeybind = ctrl+#=split-right # mine")
        #expect(problems.isEmpty)
        #expect(table.chord(for: .split(.right)) == KeyChord(.character("#"), .ctrl))
    }

    @Test func takingAnotherActionsKeyUnbindsIt() {
        let (table, problems) = parse("keybind = ctrl+shift+t=split-right")
        #expect(problems.isEmpty)
        #expect(table.command(for: [KeyChord(.character("t"), [.ctrl, .shift])]) == .split(.right))
        #expect(table.chord(for: .newWorkspace) == nil)
    }

    @Test func unbindFreesAKey() {
        let (table, problems) = parse("keybind = ctrl+shift+o=unbind")
        #expect(problems.isEmpty)
        #expect(table.chord(for: .split(.right)) == nil)
        #expect(table.ghosttyTriggersFreed == ["ctrl+shift+o"])
    }

    @Test func badLinesKeepTheDefaultAndSayWhy() {
        let text = """
            keybind = ctrl+shift+x=split-sideways
            keybind = hyper+o=split-right
            keybind ctrl+shift+o
            font-size = 12
            keybind = ctrl+shift+l=find
            keybind = shift+x=split-right
            """
        let (table, problems) = parse(text)
        #expect(table == Keybindings.defaults(for: .linux))
        #expect(problems.count == 6)
        #expect(problems[0].message.hasPrefix("/c:1: unknown action “split-sideways”"))
        #expect(problems[1].message.hasPrefix("/c:2: can't read the keys “hyper+o”"))
        #expect(problems[2].message.contains("/c:3:"))
        #expect(problems[3].message.contains("unknown setting “font-size”"))
        #expect(problems[4].message.contains("find isn't in the Linux app yet"))
        #expect(problems[5].message.contains("would take the key from typing"))
        #expect(problems.allSatisfy { $0.code == "bad_config" })
    }

    @Test func aKeyBoundTwiceKeepsTheFirst() {
        let (table, problems) = parse("keybind = ctrl+shift+x=split-right\nkeybind = ctrl+shift+x=split-down")
        #expect(problems.count == 1)
        #expect(problems[0].message.contains("/c:2: ctrl+shift+x is already bound to split-right on line 1"))
        #expect(table.command(for: [KeyChord(.character("x"), [.ctrl, .shift])]) == .split(.right))
        #expect(table.chord(for: .split(.down))?.label == "Ctrl+Shift+E", "keeps its default")
    }

    @Test func loadsFromTheConfigFile() throws {
        let dir = try TempDir()
        let paths = Paths(environment: ["GLASSMUX_HOME": dir.url.path])
        #expect(Keybindings.load(paths: paths, platform: .macOS).0 == Keybindings.defaults(for: .macOS))
        try "keybind = super+shift+x=split-right\n".write(to: paths.config, atomically: true, encoding: .utf8)
        let (table, problems) = Keybindings.load(paths: paths, platform: .macOS)
        #expect(problems.isEmpty)
        #expect(table.chord(for: .split(.right))?.ghosttyTrigger == "super+shift+x")
    }
}

struct MacKeybindingTests {
    @Test func reservedKeysMatchTheMenu() {
        // The list the menu used before M8 kept by hand.
        let arrows = ["arrow_left", "arrow_right", "arrow_up", "arrow_down"]
        let digits = (1...9).map { "digit_\($0)" }
        var before: [String] = [
            "super+ctrl+f", "super+q", "super+w", "super+shift+w", "super+ctrl+w", "super+t", "super+shift+a",
            "super+shift+u", "super+b", "super+alt+i", "super+d", "super+shift+d", "super+shift+b", "super+l",
            "super+f", "super+g", "super+shift+g", "super+e", "super+shift+enter", "super+ctrl+equal",
            "super+shift+bracket_left", "super+shift+bracket_right", "alt+space",
        ]
        // One step at a time: Swift on Linux gives up on one long expression.
        before += digits.map { "super+\($0)" }
        before += digits.map { "super+ctrl+\($0)" }
        before += arrows.map { "super+alt+\($0)" }
        before += arrows.map { "super+alt+shift+\($0)" }
        before += arrows.map { "super+ctrl+\($0)" }
        // The same keys by character: Ghostty's defaults for ⌘1–9, ⇧⌘[,
        // ⇧⌘] and ⌃⌘= are bound that way, and position names miss them.
        before += (1...9).map { "super+\($0)" }
        before += (1...9).map { "super+ctrl+\($0)" }
        before += ["super+shift+[", "super+shift+]", "super+ctrl+="]
        #expect(Set(GhosttyUserConfig.reservedKeys) == Set(before))
        #expect(GhosttyUserConfig.reservedKeys.count == before.count)
    }

    @Test func freedKeysGoBeforeTheUsersLinesAndTakenOnesAfter() throws {
        let (table, _) = Keybindings.parse("keybind = super+shift+x=split-right", file: "/c", platform: .macOS)
        let config = GhosttyUserConfig.compose(
            [(URL(fileURLWithPath: "/g"), "keybind = super+d=text:hi")], keybindings: table)
        let text = config.contents
        let freed = try #require(text.range(of: "keybind = super+d=unbind"))
        let user = try #require(text.range(of: "keybind = super+d=text:hi"))
        let taken = try #require(text.range(of: "keybind = super+shift+x=unbind"))
        #expect(freed.lowerBound < user.lowerBound && user.lowerBound < taken.lowerBound)
    }

    @Test func menuKeyEquivalents() throws {
        func mac(_ trigger: String) throws -> (String, KeyChord.Modifiers) {
            let e = try KeyChord(trigger: trigger).macKeyEquivalent
            return (e.key, e.modifiers)
        }
        #expect(try mac("super+shift+bracket_right") == ("}", .super))
        #expect(try mac("super+shift+d") == ("d", [.super, .shift]))
        #expect(try mac("super+ctrl+equal") == ("=", [.super, .ctrl]))
        #expect(try mac("super+shift+enter") == ("\r", [.super, .shift]))
        #expect(try mac("super+alt+arrow_left") == ("\u{F702}", [.super, .alt]))
    }
}
