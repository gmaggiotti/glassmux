//! Split-tree layout for the panes of a tab. Pure functions, no I/O: easy to
//! unit test and to reason about.

use crate::protocol::Rect;

pub type PaneId = u32;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Split {
    /// Side by side, with a one-column separator between them.
    Right,
    /// Stacked top and bottom.
    Down,
}

#[derive(Debug, Clone, PartialEq)]
pub enum Node {
    Leaf(PaneId),
    Split {
        dir: Split,
        first: Box<Node>,
        second: Box<Node>,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Direction {
    Left,
    Right,
    Up,
    Down,
}

impl Node {
    pub fn panes(&self) -> Vec<PaneId> {
        match self {
            Node::Leaf(id) => vec![*id],
            Node::Split { first, second, .. } => {
                let mut v = first.panes();
                v.extend(second.panes());
                v
            }
        }
    }

    /// Split the leaf `target`, putting `new` after it. Returns false if
    /// `target` isn't in this tree.
    pub fn split(&mut self, target: PaneId, dir: Split, new: PaneId) -> bool {
        match self {
            Node::Leaf(id) if *id == target => {
                *self = Node::Split {
                    dir,
                    first: Box::new(Node::Leaf(target)),
                    second: Box::new(Node::Leaf(new)),
                };
                true
            }
            Node::Leaf(_) => false,
            Node::Split { first, second, .. } => {
                first.split(target, dir, new) || second.split(target, dir, new)
            }
        }
    }

    /// Remove a leaf; its sibling takes the parent's place. Returns None when
    /// the tree becomes empty (the removed leaf was the root).
    pub fn remove(self, target: PaneId) -> Option<Node> {
        match self {
            Node::Leaf(id) if id == target => None,
            leaf @ Node::Leaf(_) => Some(leaf),
            Node::Split { dir, first, second } => {
                match (first.remove(target), second.remove(target)) {
                    (Some(a), Some(b)) => Some(Node::Split {
                        dir,
                        first: Box::new(a),
                        second: Box::new(b),
                    }),
                    (Some(n), None) | (None, Some(n)) => Some(n),
                    (None, None) => None,
                }
            }
        }
    }

    /// Area of every pane (title row included) within `area`.
    pub fn layout(&self, area: Rect) -> Vec<(PaneId, Rect)> {
        let mut out = vec![];
        self.layout_into(area, &mut out);
        out
    }

    fn layout_into(&self, area: Rect, out: &mut Vec<(PaneId, Rect)>) {
        match self {
            Node::Leaf(id) => out.push((*id, area)),
            Node::Split {
                dir: Split::Right,
                first,
                second,
            } => {
                // One column goes to the separator.
                let usable = area.w.saturating_sub(1);
                let left = usable / 2 + usable % 2;
                first.layout_into(Rect { w: left, ..area }, out);
                second.layout_into(
                    Rect {
                        x: area.x + left + 1,
                        w: usable - left,
                        ..area
                    },
                    out,
                );
            }
            Node::Split {
                dir: Split::Down,
                first,
                second,
            } => {
                let top = area.h / 2 + area.h % 2;
                first.layout_into(Rect { h: top, ..area }, out);
                second.layout_into(
                    Rect {
                        y: area.y + top,
                        h: area.h - top,
                        ..area
                    },
                    out,
                );
            }
        }
    }
}

/// Size of the terminal content of a pane whose area (title row included) is
/// `area`. Never zero, because PTYs and parsers need at least 1x1.
pub fn content_size(area: Rect) -> (u16, u16) {
    (area.h.saturating_sub(1).max(1), area.w.max(1))
}

/// The pane to move focus to from `from` in direction `dir`: the nearest
/// pane on that side that overlaps it.
pub fn neighbor(areas: &[(PaneId, Rect)], from: PaneId, dir: Direction) -> Option<PaneId> {
    let (_, a) = areas.iter().find(|(id, _)| *id == from)?;
    let overlaps = |lo1: u16, hi1: u16, lo2: u16, hi2: u16| lo1 < hi2 && lo2 < hi1;
    areas
        .iter()
        .filter(|(id, _)| *id != from)
        .filter_map(|(id, b)| {
            let gap = match dir {
                Direction::Right
                    if b.x >= a.right() && overlaps(a.y, a.bottom(), b.y, b.bottom()) =>
                {
                    b.x - a.right()
                }
                Direction::Left
                    if b.right() <= a.x && overlaps(a.y, a.bottom(), b.y, b.bottom()) =>
                {
                    a.x - b.right()
                }
                Direction::Down
                    if b.y >= a.bottom() && overlaps(a.x, a.right(), b.x, b.right()) =>
                {
                    b.y - a.bottom()
                }
                Direction::Up if b.bottom() <= a.y && overlaps(a.x, a.right(), b.x, b.right()) => {
                    a.y - b.bottom()
                }
                _ => return None,
            };
            Some((gap, *id))
        })
        .min()
        .map(|(_, id)| id)
}

#[cfg(test)]
mod tests {
    use super::*;

    const AREA: Rect = Rect {
        x: 0,
        y: 0,
        w: 81,
        h: 24,
    };

    #[test]
    fn splits_right_with_separator() {
        let mut n = Node::Leaf(1);
        assert!(n.split(1, Split::Right, 2));
        let l = n.layout(AREA);
        assert_eq!(
            l[0],
            (
                1,
                Rect {
                    x: 0,
                    y: 0,
                    w: 40,
                    h: 24
                }
            )
        );
        assert_eq!(
            l[1],
            (
                2,
                Rect {
                    x: 41,
                    y: 0,
                    w: 40,
                    h: 24
                }
            )
        );
    }

    #[test]
    fn splits_down_and_nests() {
        let mut n = Node::Leaf(1);
        n.split(1, Split::Right, 2);
        n.split(2, Split::Down, 3);
        let l = n.layout(AREA);
        assert_eq!(n.panes(), vec![1, 2, 3]);
        assert_eq!(
            l[1].1,
            Rect {
                x: 41,
                y: 0,
                w: 40,
                h: 12
            }
        );
        assert_eq!(
            l[2].1,
            Rect {
                x: 41,
                y: 12,
                w: 40,
                h: 12
            }
        );
    }

    #[test]
    fn remove_collapses_parent() {
        let mut n = Node::Leaf(1);
        n.split(1, Split::Right, 2);
        n.split(2, Split::Down, 3);
        let n = n.remove(2).unwrap();
        assert_eq!(n.panes(), vec![1, 3]);
        let n = n.remove(1).unwrap();
        assert_eq!(n, Node::Leaf(3));
        assert!(n.remove(3).is_none());
    }

    #[test]
    fn finds_neighbors() {
        let mut n = Node::Leaf(1);
        n.split(1, Split::Right, 2);
        n.split(2, Split::Down, 3);
        let l = n.layout(AREA);
        assert_eq!(neighbor(&l, 1, Direction::Right), Some(2));
        assert_eq!(neighbor(&l, 3, Direction::Left), Some(1));
        assert_eq!(neighbor(&l, 2, Direction::Down), Some(3));
        assert_eq!(neighbor(&l, 3, Direction::Up), Some(2));
        assert_eq!(neighbor(&l, 1, Direction::Left), None);
    }

    #[test]
    fn content_size_never_zero() {
        assert_eq!(
            content_size(Rect {
                x: 0,
                y: 0,
                w: 0,
                h: 1
            }),
            (1, 1)
        );
        assert_eq!(
            content_size(Rect {
                x: 0,
                y: 0,
                w: 80,
                h: 24
            }),
            (23, 80)
        );
    }
}
