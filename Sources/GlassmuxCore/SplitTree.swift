// Foundation on Linux defines CGRect and CGFloat itself.
#if canImport(CoreGraphics)
    import CoreGraphics
#else
    import Foundation
#endif

public typealias PaneID = Int

/// How a split arranges its two children.
public enum SplitAxis: String, Codable, Sendable {
    /// Side by side; the new pane goes on the right.
    case right
    /// Stacked; the new pane goes below.
    case down
}

public enum FocusDirection: Sendable, CaseIterable {
    case left, right, up, down
}

/// A workspace's panes as a binary split tree. Pure value type: the app
/// renders it, and every structural rule lives (and is tested) here.
public indirect enum SplitNode: Equatable, Codable, Sendable {
    case leaf(PaneID)
    /// `ratio` is the first child's share of the space, kept in 0.1…0.9.
    case split(SplitAxis, ratio: Double, first: SplitNode, second: SplitNode)

    public static let minRatio = 0.1
    public static let maxRatio = 0.9

    /// Pane ids in reading order (left to right, top to bottom).
    public var panes: [PaneID] {
        switch self {
        case let .leaf(id): [id]
        case let .split(_, _, first, second): first.panes + second.panes
        }
    }

    public func contains(_ pane: PaneID) -> Bool {
        panes.contains(pane)
    }

    /// Split the leaf `target`, putting `new` after it (right or below).
    /// Returns false if `target` isn't in the tree.
    @discardableResult
    public mutating func split(_ target: PaneID, axis: SplitAxis, new: PaneID) -> Bool {
        switch self {
        case let .leaf(id) where id == target:
            self = .split(axis, ratio: 0.5, first: .leaf(target), second: .leaf(new))
            return true
        case .leaf:
            return false
        case .split(let axis2, let ratio, var first, var second):
            if first.split(target, axis: axis, new: new) {
                self = .split(axis2, ratio: ratio, first: first, second: second)
                return true
            }
            if second.split(target, axis: axis, new: new) {
                self = .split(axis2, ratio: ratio, first: first, second: second)
                return true
            }
            return false
        }
    }

    /// Remove a leaf; its sibling takes the parent's place. Returns the new
    /// tree (nil when the removed leaf was the whole tree) and the pane that
    /// should get focus: the sibling's leaf nearest to where the removed
    /// pane was.
    public func removing(_ target: PaneID) -> (tree: SplitNode?, focus: PaneID?) {
        switch self {
        case let .leaf(id):
            return id == target ? (nil, nil) : (self, nil)
        case let .split(axis, ratio, first, second):
            if case let .leaf(id) = first, id == target {
                // The removed pane was left/above: its edge touched the
                // sibling's first (left/top) leaf.
                return (second, second.panes.first)
            }
            if case let .leaf(id) = second, id == target {
                return (first, first.panes.last)
            }
            if first.contains(target) {
                let (tree, focus) = first.removing(target)
                return (tree.map { .split(axis, ratio: ratio, first: $0, second: second) } ?? second, focus)
            }
            if second.contains(target) {
                let (tree, focus) = second.removing(target)
                return (tree.map { .split(axis, ratio: ratio, first: first, second: $0) } ?? first, focus)
            }
            return (self, nil)
        }
    }

    /// Frame of every pane within `rect`, leaving `gap` points between the
    /// two sides of each split (where the divider goes).
    public func layout(in rect: CGRect, gap: CGFloat = 0) -> [(pane: PaneID, frame: CGRect)] {
        var out: [(PaneID, CGRect)] = []
        visit(rect, gap: gap) { node, frame in
            if case let .leaf(id) = node { out.append((id, frame)) }
        }
        return out
    }

    /// Divider frames (one per split), with the path to that split so a drag
    /// can update its ratio.
    public func dividers(in rect: CGRect, gap: CGFloat) -> [(
        path: [Bool], axis: SplitAxis, frame: CGRect, parent: CGRect
    )] {
        var out: [([Bool], SplitAxis, CGRect, CGRect)] = []
        func walk(_ node: SplitNode, _ rect: CGRect, _ path: [Bool]) {
            guard case let .split(axis, ratio, first, second) = node else { return }
            let (a, divider, b) = Self.divide(rect, axis: axis, ratio: ratio, gap: gap)
            out.append((path, axis, divider, rect))
            walk(first, a, path + [false])
            walk(second, b, path + [true])
        }
        walk(self, rect, [])
        return out
    }

    /// Set the ratio of the split at `path` (false = first child, true =
    /// second), clamped to keep both sides usable.
    public mutating func setRatio(_ newRatio: Double, at path: [Bool]) {
        guard case .split(let axis, let ratio, var first, var second) = self else { return }
        guard let step = path.first else {
            self = .split(axis, ratio: min(max(newRatio, Self.minRatio), Self.maxRatio), first: first, second: second)
            return
        }
        if step {
            second.setRatio(newRatio, at: Array(path.dropFirst()))
        } else {
            first.setRatio(newRatio, at: Array(path.dropFirst()))
        }
        self = .split(axis, ratio: ratio, first: first, second: second)
    }

    /// Path (false = first, true = second) to the leaf `pane`, if present.
    public func path(to pane: PaneID) -> [Bool]? {
        switch self {
        case let .leaf(id):
            return id == pane ? [] : nil
        case let .split(_, _, first, second):
            if let p = first.path(to: pane) { return [false] + p }
            if let p = second.path(to: pane) { return [true] + p }
            return nil
        }
    }

    /// The subtree at `path`.
    public func node(at path: [Bool]) -> SplitNode? {
        guard let step = path.first else { return self }
        guard case let .split(_, _, first, second) = self else { return nil }
        return (step ? second : first).node(at: Array(path.dropFirst()))
    }

    /// Move the divider nearest to `pane` that runs across `direction` by
    /// `points`, in that direction (like dragging it). Uses the deepest
    /// enclosing split with the matching axis. Returns false if there is none.
    @discardableResult
    public mutating func nudgeDivider(
        near pane: PaneID, _ direction: FocusDirection, by points: CGFloat, in rect: CGRect, gap: CGFloat = 0
    ) -> Bool {
        guard let leafPath = path(to: pane) else { return false }
        let axis: SplitAxis = direction == .left || direction == .right ? .right : .down
        let sign: CGFloat = direction == .right || direction == .down ? 1 : -1
        let splits = dividers(in: rect, gap: gap)
        for depth in stride(from: leafPath.count - 1, through: 0, by: -1) {
            let ancestor = Array(leafPath.prefix(depth))
            guard let entry = splits.first(where: { $0.path == ancestor }), entry.axis == axis,
                case let .split(_, ratio, _, _)? = node(at: ancestor)
            else { continue }
            let usable = max((axis == .right ? entry.parent.width : entry.parent.height) - gap, 1)
            setRatio(ratio + Double(sign * points / usable), at: ancestor)
            return true
        }
        return false
    }

    /// Give every pane in a run of same-direction splits an equal share
    /// (so [a | [b | c]] becomes thirds, not half and two quarters).
    public func equalized() -> SplitNode {
        guard case let .split(axis, _, first, second) = self else { return self }
        let a = first.weight(along: axis)
        let b = second.weight(along: axis)
        return .split(axis, ratio: Double(a) / Double(a + b), first: first.equalized(), second: second.equalized())
    }

    private func weight(along axis: SplitAxis) -> Int {
        guard case let .split(own, _, first, second) = self, own == axis else { return 1 }
        return first.weight(along: axis) + second.weight(along: axis)
    }

    /// Exchange two panes' positions.
    public func swapping(_ a: PaneID, _ b: PaneID) -> SplitNode {
        switch self {
        case let .leaf(id):
            return .leaf(id == a ? b : id == b ? a : id)
        case let .split(axis, ratio, first, second):
            return .split(axis, ratio: ratio, first: first.swapping(a, b), second: second.swapping(a, b))
        }
    }

    private func visit(_ rect: CGRect, gap: CGFloat, _ body: (SplitNode, CGRect) -> Void) {
        body(self, rect)
        if case let .split(axis, ratio, first, second) = self {
            let (a, _, b) = Self.divide(rect, axis: axis, ratio: ratio, gap: gap)
            first.visit(a, gap: gap, body)
            second.visit(b, gap: gap, body)
        }
    }

    /// Whole points, so terminal views don't straddle pixels.
    static func divide(_ rect: CGRect, axis: SplitAxis, ratio: Double, gap: CGFloat)
        -> (CGRect, CGRect, CGRect)
    {
        switch axis {
        case .right:
            let usable = max(rect.width - gap, 0)
            let w1 = (usable * ratio).rounded()
            let a = CGRect(x: rect.minX, y: rect.minY, width: w1, height: rect.height)
            let d = CGRect(x: rect.minX + w1, y: rect.minY, width: gap, height: rect.height)
            let b = CGRect(x: d.maxX, y: rect.minY, width: usable - w1, height: rect.height)
            return (a, d, b)
        case .down:
            // Top-left origin: the first child is on top.
            let usable = max(rect.height - gap, 0)
            let h1 = (usable * ratio).rounded()
            let a = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: h1)
            let d = CGRect(x: rect.minX, y: rect.minY + h1, width: rect.width, height: gap)
            let b = CGRect(x: rect.minX, y: d.maxY, width: rect.width, height: usable - h1)
            return (a, d, b)
        }
    }
}

/// The pane to move focus to from `from` in `direction`: among panes on that
/// side that overlap it, the nearest one; ties go to the one most aligned
/// with `from`. Frames use a top-left origin.
public func neighbor(
    of from: PaneID,
    _ direction: FocusDirection,
    in frames: [(pane: PaneID, frame: CGRect)]
) -> PaneID? {
    guard let a = frames.first(where: { $0.pane == from })?.frame else { return nil }
    func overlaps(_ lo1: CGFloat, _ hi1: CGFloat, _ lo2: CGFloat, _ hi2: CGFloat) -> Bool {
        lo1 < hi2 && lo2 < hi1
    }
    let candidates: [(gap: CGFloat, misalign: CGFloat, pane: PaneID)] = frames.compactMap { pane, b in
        guard pane != from else { return nil }
        let gap: CGFloat
        switch direction {
        case .right where b.minX >= a.maxX && overlaps(a.minY, a.maxY, b.minY, b.maxY):
            gap = b.minX - a.maxX
        case .left where b.maxX <= a.minX && overlaps(a.minY, a.maxY, b.minY, b.maxY):
            gap = a.minX - b.maxX
        case .down where b.minY >= a.maxY && overlaps(a.minX, a.maxX, b.minX, b.maxX):
            gap = b.minY - a.maxY
        case .up where b.maxY <= a.minY && overlaps(a.minX, a.maxX, b.minX, b.maxX):
            gap = a.minY - b.maxY
        default:
            return nil
        }
        let misalign =
            direction == .left || direction == .right
            ? abs(b.minY - a.minY) : abs(b.minX - a.minX)
        return (gap, misalign, pane)
    }
    return candidates.min { ($0.gap, $0.misalign) < ($1.gap, $1.misalign) }?.pane
}
