import Foundation
import Testing

@testable import GlassmuxCore

struct GhosttyResourcesTests {
    let lib = "/opt/glassmux/lib/libghostty.so"

    @Test func findsShareNextToTheLibrary() {
        let present: Set = ["/opt/glassmux/share/ghostty", "/opt/glassmux/share/terminfo/x/xterm-ghostty"]
        #expect(
            GhosttyResources.directory(forLibraryAt: lib, fileExists: present.contains)
                == "/opt/glassmux/share/ghostty")
    }

    @Test func needsGhosttysTerminfo() {
        let present: Set = ["/opt/glassmux/share/ghostty"]
        #expect(GhosttyResources.directory(forLibraryAt: lib, fileExists: present.contains) == nil)
    }

    @Test func resolvesDotDot() {
        let present: Set = ["/a/share/ghostty", "/a/share/terminfo/x/xterm-ghostty"]
        #expect(
            GhosttyResources.directory(forLibraryAt: "/a/b/../lib/libghostty.so", fileExists: present.contains)
                == "/a/share/ghostty")
    }

    @Test func findsTheBuiltVendorCopy() throws {
        // Real files, as Scripts/build-libghostty.sh lays them out.
        let tmp = try TempDir()
        let root = tmp.url
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("lib"), withIntermediateDirectories: true)
        try fm.createDirectory(
            at: root.appendingPathComponent("share/terminfo/x"), withIntermediateDirectories: true)
        try fm.createDirectory(
            at: root.appendingPathComponent("share/ghostty/themes"), withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("share/terminfo/x/xterm-ghostty"))
        let found = GhosttyResources.directory(forLibraryAt: root.appendingPathComponent("lib/libghostty.so").path)
        #expect(found == root.appendingPathComponent("share/ghostty").standardizedFileURL.path)
    }
}

struct InputMethodStateTests {
    /// Runs one key press the way the app does and returns what the terminal
    /// gets: nil if the key was swallowed, else the text sent with it.
    func press(
        _ state: inout InputMethodState, codepoint: UInt32 = 0, handled: Bool,
        inputMethod: (inout InputMethodState) -> Void = { _ in }
    ) -> String?? {
        state.keyBegan(isRelease: false)
        defer { state.keyEnded() }
        inputMethod(&state)
        if state.swallowsKey(inputMethodHandled: handled) { return nil }
        return .some(state.text(keyvalCodepoint: codepoint))
    }

    @Test func plainTypingSendsTheCommitWithTheKey() {
        var s = InputMethodState()
        let result = press(&s, codepoint: 0x61, handled: true) { s in
            #expect(s.commit("a") == nil)
        }
        #expect(result == .some("a"))
        #expect(s.keyText == nil && s.phase == .idle)
    }

    @Test func unhandledKeyUsesItsKeyval() {
        var s = InputMethodState()
        #expect(press(&s, codepoint: 0x21, handled: false) == .some("!"))
    }

    @Test func controlCharactersAreLeftToTheEncoder() {
        var s = InputMethodState()
        #expect(press(&s, codepoint: 0x0d, handled: false) == .some(nil))
    }

    @Test func deadKeyThenLetterComposes() {
        var s = InputMethodState()
        // ' on US-international starts a preedit and is swallowed.
        #expect(press(&s, codepoint: 0x27, handled: true) { $0.preeditStarted() } == nil)
        #expect(s.composing)

        // e finishes it: the simple input method ends the preedit, then commits.
        var standalone: String?
        #expect(
            press(&s, codepoint: 0x65, handled: true) { s in
                s.preeditEnded()
                standalone = s.commit("é")
            } == nil)
        #expect(standalone == "é")
        #expect(!s.composing)
    }

    @Test func ibusCommitsBeforeEndingThePreedit() {
        var s = InputMethodState()
        s.preeditStarted()
        s.preeditChanged()
        var standalone: String?
        #expect(
            press(&s, handled: true) { s in
                standalone = s.commit("こん")
                s.preeditEnded()
            } == nil)
        #expect(standalone == "こん")
    }

    @Test func switchingInputMethodWhileComposingCommitsWithoutHandling() {
        var s = InputMethodState()
        s.preeditStarted()
        var standalone: String?
        // Not marked handled, but the press began mid-composition.
        #expect(press(&s, handled: false) { s in standalone = s.commit("x") } == .some(nil))
        #expect(standalone == "x")
    }

    @Test func handledWithoutTextIsSwallowed() {
        var s = InputMethodState()
        #expect(press(&s, codepoint: 0x2e, handled: true) == nil)
    }

    @Test func commitOutsideAKeyIsSentOnItsOwn() {
        var s = InputMethodState()
        #expect(s.commit("hello") == "hello")
    }

    @Test func commitOnReleaseIsSentOnItsOwn() {
        var s = InputMethodState()
        s.keyBegan(isRelease: true)
        #expect(s.commit("abc") == "abc")
        s.keyEnded()
    }

    @Test func preeditChangeAfterCommitKeepsComposing() {
        var s = InputMethodState()
        s.preeditStarted()
        _ = s.commit("안")
        #expect(!s.composing)
        s.preeditChanged()
        #expect(s.composing)
    }
}
