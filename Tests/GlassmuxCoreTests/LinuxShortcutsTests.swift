import Testing

@testable import GlassmuxCore

struct LinuxShortcutsTests {
    @Test func everyChordIsUnique() {
        let chords = LinuxShortcuts.all.map(\.chord)
        #expect(Set(chords).count == chords.count)
    }

    @Test func everyCommandHasOneChord() {
        let commands = LinuxShortcuts.all.map(\.command)
        #expect(Set(commands).count == commands.count)
    }

    @Test func everyChordHoldsCtrlAndNeverSuper() {
        // Ctrl or Alt alone belongs to the shell, Super to the desktop.
        for shortcut in LinuxShortcuts.all {
            #expect(shortcut.chord.modifiers.contains(.ctrl), "\(shortcut.chord.label)")
            #expect(
                shortcut.chord.modifiers.contains(.shift) || shortcut.chord.modifiers.contains(.alt),
                "\(shortcut.chord.label)")
            #expect(!shortcut.chord.modifiers.contains(.super), "\(shortcut.chord.label)")
        }
    }

    @Test func splitsFollowGhostty() {
        #expect(LinuxShortcuts.chord(for: .split(.right))?.label == "Ctrl+Shift+O")
        #expect(LinuxShortcuts.chord(for: .split(.down))?.label == "Ctrl+Shift+E")
        #expect(LinuxShortcuts.chord(for: .toggleZoom)?.label == "Ctrl+Shift+Enter")
    }

    @Test func looksUpByChord() {
        let ctrlShift: KeyChord.Modifiers = [.ctrl, .shift]
        #expect(LinuxShortcuts.command(for: [KeyChord(.character("t"), ctrlShift)]) == .newWorkspace)
        #expect(LinuxShortcuts.command(for: [KeyChord(.character("3"), ctrlShift)]) == .selectWorkspace(2))
        #expect(LinuxShortcuts.command(for: [KeyChord(.character("3"), [.ctrl, .alt])]) == .focusPane(2))
        #expect(LinuxShortcuts.command(for: [KeyChord(.arrow(.left), [.ctrl, .alt])]) == .focus(.left))
        #expect(
            LinuxShortcuts.command(for: [KeyChord(.arrow(.up), [.ctrl, .alt, .shift])]) == .resize(.up))
        #expect(LinuxShortcuts.command(for: [KeyChord(.character("n"), [.ctrl, .alt, .shift])]) == .swap(.down))
        #expect(LinuxShortcuts.command(for: [KeyChord(.character("h"), [.ctrl, .alt, .shift])]) == .swap(.left))
    }

    @Test func agentKeysAddAltToTheMacOSLetters() {
        #expect(LinuxShortcuts.chord(for: .newAgent)?.label == "Ctrl+Alt+Shift+A")
        #expect(LinuxShortcuts.chord(for: .jumpToWaitingAgent)?.label == "Ctrl+Alt+Shift+U")
        // Ctrl+Shift+U is the input method's Unicode entry.
        #expect(LinuxShortcuts.command(for: [KeyChord(.character("u"), [.ctrl, .shift])]) == nil)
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
            #expect(LinuxShortcuts.command(for: [chord]) == nil, "\(chord.label) is Ghostty's")
        }
    }

    @Test func plainCtrlKeysStayWithTheShell() {
        #expect(LinuxShortcuts.command(for: [KeyChord(.character("t"), .ctrl)]) == nil)
        #expect(LinuxShortcuts.command(for: [KeyChord(.character("w"), .ctrl)]) == nil)
        // Ctrl+Shift+C/V are Ghostty's copy and paste.
        #expect(LinuxShortcuts.command(for: [KeyChord(.character("c"), [.ctrl, .shift])]) == nil)
        #expect(LinuxShortcuts.command(for: [KeyChord(.character("v"), [.ctrl, .shift])]) == nil)
    }

    @Test func triesEachReadingOfTheKey() {
        // A key on a non-Latin layout also reads as its Latin character.
        let chords = [KeyChord(.character("е"), [.ctrl, .shift]), KeyChord(.character("t"), [.ctrl, .shift])]
        #expect(LinuxShortcuts.command(for: chords) == .newWorkspace)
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
