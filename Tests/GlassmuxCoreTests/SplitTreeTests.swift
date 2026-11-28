import Foundation
import Testing

@testable import GlassmuxCore

/// Ported from the Rust layout.rs tests, plus focus-after-close rules.
struct SplitTreeTests {
    let area = CGRect(x: 0, y: 0, width: 801, height: 600)

    @Test func splitsRightWithGap() {
        var n = SplitNode.leaf(1)
        let didSplit = n.split(1, axis: .right, new: 2)
        #expect(didSplit)
        let l = n.layout(in: area, gap: 1)
        #expect(l[0].pane == 1 && l[0].frame == CGRect(x: 0, y: 0, width: 400, height: 600))
        #expect(l[1].pane == 2 && l[1].frame == CGRect(x: 401, y: 0, width: 400, height: 600))
    }

    @Test func splitsDownAndNests() {
        var n = SplitNode.leaf(1)
        n.split(1, axis: .right, new: 2)
        n.split(2, axis: .down, new: 3)
        #expect(n.panes == [1, 2, 3])
        let l = n.layout(in: area, gap: 1)
        #expect(l[1].frame == CGRect(x: 401, y: 0, width: 400, height: 300))
        #expect(
            l[2].frame == CGRect(x: 401, y: 300, width: 400, height: 299)
                || l[2].frame == CGRect(x: 401, y: 301, width: 400, height: 299))
        let missing = n.split(99, axis: .down, new: 4)
        #expect(!missing)
    }

    @Test func removeCollapsesParent() {
        var n = SplitNode.leaf(1)
        n.split(1, axis: .right, new: 2)
        n.split(2, axis: .down, new: 3)
        var r = n.removing(2)
        #expect(r.tree?.panes == [1, 3])
        r = r.tree!.removing(1)
        #expect(r.tree == .leaf(3))
        #expect(r.tree!.removing(3).tree == nil)
    }

    @Test func focusAfterCloseGoesToTheAdjacentPane() {
        // [1 | [2 / 3]]: closing 1 (left) focuses 2, the top-left of its sibling.
        var n = SplitNode.leaf(1)
        n.split(1, axis: .right, new: 2)
        n.split(2, axis: .down, new: 3)
        #expect(n.removing(1).focus == 2)
        // Closing 3 (bottom) focuses 2 above it.
        #expect(n.removing(3).focus == 2)
        // [[1 / 2] | 3]: closing 3 (right) focuses 2, the nearest side's last leaf.
        var m = SplitNode.leaf(1)
        m.split(1, axis: .right, new: 3)
        m.split(1, axis: .down, new: 2)
        #expect(m.removing(3).focus == 2)
    }

    @Test func findsNeighbors() {
        var n = SplitNode.leaf(1)
        n.split(1, axis: .right, new: 2)
        n.split(2, axis: .down, new: 3)
        let l = n.layout(in: area)
        #expect(neighbor(of: 1, .right, in: l) == 2)
        #expect(neighbor(of: 3, .left, in: l) == 1)
        #expect(neighbor(of: 2, .down, in: l) == 3)
        #expect(neighbor(of: 3, .up, in: l) == 2)
        #expect(neighbor(of: 1, .left, in: l) == nil)
    }

    @Test func ratiosAreClampedAndAddressedByPath() {
        var n = SplitNode.leaf(1)
        n.split(1, axis: .right, new: 2)
        n.split(2, axis: .down, new: 3)
        n.setRatio(0.25, at: [])
        n.setRatio(5, at: [true])
        guard case let .split(_, r0, _, second) = n, case let .split(_, r1, _, _) = second else {
            Issue.record("shape changed")
            return
        }
        #expect(r0 == 0.25)
        #expect(r1 == SplitNode.maxRatio)
        let d = n.dividers(in: area, gap: 1)
        #expect(d.map(\.path) == [[], [true]])
        #expect(d[0].frame == CGRect(x: 200, y: 0, width: 1, height: 600))
    }

    @Test func codableRoundTrip() throws {
        var n = SplitNode.leaf(1)
        n.split(1, axis: .down, new: 2)
        let data = try JSONEncoder().encode(n)
        #expect(try JSONDecoder().decode(SplitNode.self, from: data) == n)
    }
}

struct WorkspaceListTests {
    @Test func addSelectsAndNamesUniquely() {
        var list = WorkspaceList()
        let a = list.add()
        let b = list.add()
        #expect(list.workspaces.map(\.name) == ["shell", "shell-2"])
        #expect(list.selectedID == b.workspace)
        #expect(list.focusedPane == b.pane)
        #expect(a.pane != b.pane)
    }

    @Test func selectByIndexAndWrap() {
        var list = WorkspaceList()
        list.add()
        list.add()
        list.add()
        let ok = list.select(index: 0)
        let outOfRange = list.select(index: 8)
        #expect(ok && !outOfRange)
        list.selectPrevious()
        #expect(list.selectedIndex == 2)
        list.selectNext()
        #expect(list.selectedIndex == 0)
    }

    @Test func splitFocusesNewPaneAndClearsZoom() {
        var list = WorkspaceList()
        let (_, first) = list.add()
        let second = list.splitFocused(.right)!
        #expect(list.focusedPane == second)
        list.toggleZoom()
        #expect(list.selected!.zoomed)
        let third = list.splitFocused(.down)!
        #expect(!list.selected!.zoomed)
        #expect(list.selected!.panes == [first, second, third])
    }

    @Test func singlePaneCannotZoom() {
        var list = WorkspaceList()
        list.add()
        list.toggleZoom()
        #expect(!list.selected!.zoomed)
    }

    @Test func moveFocusUsesGeometry() {
        var list = WorkspaceList()
        let (_, p1) = list.add()
        let p2 = list.splitFocused(.right)!
        let left = list.moveFocus(.left)
        let further = list.moveFocus(.left)
        let right = list.moveFocus(.right)
        #expect(left == p1)
        #expect(further == nil, "nothing further left")
        #expect(right == p2)
    }

    @Test func closingPanesKeepsFocusSensible() {
        var list = WorkspaceList()
        let (ws, p1) = list.add()
        let p2 = list.splitFocused(.right)!
        let p3 = list.splitFocused(.down)!
        // Closing an unfocused pane keeps focus where it was.
        list.focus(pane: p1)
        let r1 = list.close(pane: p3)
        #expect(r1 == .paneClosed(workspace: ws, focus: p1))
        // Closing the focused pane moves focus to the adjacent one.
        let r2 = list.close(pane: p1)
        #expect(r2 == .paneClosed(workspace: ws, focus: p2))
        let r3 = list.close(pane: p1)
        #expect(r3 == .notFound)
    }

    @Test func closingLastPaneClosesWorkspaceAndSelectsNeighbor() {
        var list = WorkspaceList()
        let a = list.add()
        let b = list.add()
        let c = list.add()
        list.select(id: b.workspace)
        let rb = list.close(pane: b.pane)
        #expect(rb == .workspaceClosed(b.workspace))
        #expect(list.selectedID == c.workspace, "the next one slides into place")
        let rc = list.close(pane: c.pane)
        #expect(rc == .workspaceClosed(c.workspace))
        #expect(list.selectedID == a.workspace, "no next one: previous")
        _ = list.close(pane: a.pane)
        #expect(list.selectedID == nil)
        #expect(list.workspaces.isEmpty)
    }

    @Test func closingZoomedPaneUnzooms() {
        var list = WorkspaceList()
        list.add()
        list.splitFocused(.right)
        let p3 = list.splitFocused(.right)!
        list.toggleZoom()
        _ = list.close(pane: p3)
        #expect(!list.selected!.zoomed)
    }
}

struct SplitOperationsTests {
    let rect = CGRect(x: 0, y: 0, width: 1001, height: 600)

    func threeColumns() -> SplitNode {
        var n = SplitNode.leaf(1)
        n.split(1, axis: .right, new: 2)
        n.split(2, axis: .right, new: 3)
        return n
    }

    @Test func equalizeGivesEqualSharesAlongARun() {
        let e = threeColumns().equalized()
        let widths = e.layout(in: CGRect(x: 0, y: 0, width: 900, height: 100)).map(\.frame.width)
        #expect(widths == [300, 300, 300])
    }

    @Test func nudgeMovesTheNearestMatchingDivider() {
        var n = SplitNode.leaf(1)
        n.split(1, axis: .right, new: 2)
        n.split(2, axis: .down, new: 3)
        // Pane 3 is bottom-right: "left" moves the vertical divider left.
        let moved = n.nudgeDivider(near: 3, .left, by: 100, in: rect, gap: 1)
        #expect(moved)
        #expect(n.layout(in: rect, gap: 1)[0].frame.width == 400)
        // "up" moves the horizontal divider between 2 and 3.
        n.nudgeDivider(near: 3, .up, by: 100, in: rect, gap: 1)
        #expect(n.layout(in: rect, gap: 1)[1].frame.height < 300)
        // A lone pane has nothing to resize.
        var lone = SplitNode.leaf(9)
        let none = lone.nudgeDivider(near: 9, .left, by: 10, in: rect)
        #expect(!none)
    }

    @Test func swapExchangesPositions() {
        #expect(threeColumns().swapping(1, 3).panes == [3, 2, 1])
    }

    @Test func workspaceSwapAndFocusByIndex() {
        var list = WorkspaceList()
        let (_, p1) = list.add()
        let p2 = list.splitFocused(.right)!
        list.focus(pane: p1)
        let swapped = list.swapFocused(.right)
        #expect(swapped)
        #expect(list.selected!.panes == [p2, p1])
        #expect(list.focusedPane == p1, "focus follows the moved pane")
        let first = list.focusPane(at: 0)
        #expect(first == p2)
        let none = list.focusPane(at: 5)
        #expect(none == nil)
    }

    @Test func appearanceDefaultsToDark() {
        #expect(AppearanceMode.default == .dark)
    }
}
