import Testing

@testable import GlassmuxCore

struct TerminalSearchTests {
    @Test func actionsAreGhosttysBindingActions() {
        #expect(TerminalSearch.startAction == "start_search")
        #expect(TerminalSearch.endAction == "end_search")
        #expect(TerminalSearch.selectionAction == "search_selection")
        #expect(TerminalSearch.searchAction("error: build") == "search:error: build")
        #expect(TerminalSearch.navigateAction(next: true) == "navigate_search:next")
        #expect(TerminalSearch.navigateAction(next: false) == "navigate_search:previous")
    }

    @Test func countLabelFollowsWhatLibghosttyReports() {
        var s = TerminalSearch()
        s.started(needle: nil)
        #expect(s.countLabel == "", "nothing typed yet")
        s.typed("error")
        #expect(s.countLabel == "", "not counted yet")
        s.total = 1
        #expect(s.countLabel == "1 match")
        s.total = 12
        #expect(s.countLabel == "12 matches")
        s.selected = 2
        #expect(s.countLabel == "3 of 12", "libghostty counts from 0")
        s.total = 0
        s.selected = nil
        #expect(s.countLabel == "No matches")
    }

    @Test func typingClearsTheOldCount() {
        var s = TerminalSearch()
        s.started(needle: nil)
        s.typed("err")
        s.total = 5
        s.selected = 1
        s.typed("err")
        #expect(s.total == 5, "the same needle keeps its count")
        s.typed("error")
        #expect(s.total == nil && s.selected == nil)
    }

    @Test func reopeningKeepsTheNeedleUnlessASelectionIsSearched() {
        var s = TerminalSearch()
        s.started(needle: nil)
        s.typed("panic")
        s.total = 3
        s.ended()
        #expect(!s.isActive && s.total == nil)
        s.started(needle: nil)
        #expect(s.isActive && s.needle == "panic", "⌘F brings the last search back")
        s.started(needle: "timeout")
        #expect(s.needle == "timeout", "use selection replaces it")
        s.started(needle: "")
        #expect(s.needle == "timeout")
    }

    @Test func findShortcutsAreReservedForTheMenu() {
        for key in ["super+f", "super+g", "super+shift+g", "super+e"] {
            #expect(GhosttyUserConfig.reservedKeys.contains(key), "\(key)")
        }
    }
}
