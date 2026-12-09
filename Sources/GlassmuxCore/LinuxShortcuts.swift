/// Something the user can do to workspaces and panes from the keyboard or
/// a menu. The Linux app's shortcut table maps keys to these.
public enum WorkspaceCommand: Hashable, Sendable {
    case newWorkspace
    case renameWorkspace
    case closePane
    case closeWorkspace
    case toggleSidebar
    case split(SplitAxis)
    case toggleZoom
    case equalize
    case focus(FocusDirection)
    case swap(FocusDirection)
    case resize(FocusDirection)
    /// 0-based, in reading order.
    case focusPane(Int)
    /// 0-based, in sidebar order.
    case selectWorkspace(Int)
    case nextWorkspace
    case previousWorkspace
    case newAgent
    case jumpToWaitingAgent
    case quit

    public var title: String {
        switch self {
        case .newWorkspace: "New Workspace"
        case .renameWorkspace: "Rename Workspace…"
        case .closePane: "Close Pane"
        case .closeWorkspace: "Close Workspace"
        case .toggleSidebar: "Toggle Sidebar"
        case .split(.right): "Split Right"
        case .split(.down): "Split Down"
        case .toggleZoom: "Zoom Pane"
        case .equalize: "Equalize Panes"
        case let .focus(direction): "Focus Pane \(direction.name)"
        case let .swap(direction): "Swap Pane \(direction.name)"
        case let .resize(direction): "Move Divider \(direction.name)"
        case let .focusPane(index): "Focus Pane \(index + 1)"
        case let .selectWorkspace(index): "Workspace \(index + 1)"
        case .nextWorkspace: "Next Workspace"
        case .previousWorkspace: "Previous Workspace"
        case .newAgent: "New Agent…"
        case .jumpToWaitingAgent: "Jump to Agent Needing You"
        case .quit: "Quit"
        }
    }
}

extension FocusDirection {
    public var name: String {
        switch self {
        case .left: "Left"
        case .right: "Right"
        case .up: "Up"
        case .down: "Down"
        }
    }
}

/// A key plus the modifiers held with it. Letters are matched by the key's
/// unshifted character, so Ctrl+Shift+O is `o` with `[.ctrl, .shift]`.
public struct KeyChord: Hashable, Sendable {
    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let ctrl = Modifiers(rawValue: 1)
        public static let shift = Modifiers(rawValue: 2)
        public static let alt = Modifiers(rawValue: 4)
        public static let `super` = Modifiers(rawValue: 8)
    }

    public enum Key: Hashable, Sendable {
        /// What the key types with no modifiers: a lowercase letter, a
        /// digit, or punctuation.
        case character(Character)
        case enter
        case arrow(FocusDirection)
    }

    public var key: Key
    public var modifiers: Modifiers

    public init(_ key: Key, _ modifiers: Modifiers) {
        self.key = key
        self.modifiers = modifiers
    }

    /// "Ctrl+Shift+O", "Ctrl+Alt+Left": for the README and tooltips.
    public var label: String {
        var parts: [String] = []
        if modifiers.contains(.ctrl) { parts.append("Ctrl") }
        if modifiers.contains(.alt) { parts.append("Alt") }
        if modifiers.contains(.shift) { parts.append("Shift") }
        if modifiers.contains(.super) { parts.append("Super") }
        switch key {
        case let .character(character): parts.append(character.uppercased())
        case .enter: parts.append("Enter")
        case let .arrow(direction): parts.append(direction.name)
        }
        return parts.joined(separator: "+")
    }
}

public struct Shortcut: Hashable, Sendable {
    public var command: WorkspaceCommand
    public var chord: KeyChord
}

/// The Linux app's fixed shortcuts (configurable in M6): the macOS set,
/// with Cmd becoming Ctrl+Shift as in Ghostty's Linux defaults.
/// Terminal programs don't get Ctrl+Shift combos, Ctrl and Alt alone belong
/// to the shell, and Super belongs to the desktop (LINUX_APP_PLAN.md).
///
/// Ghostty's own Linux bindings come first: a glassmux shortcut only takes
/// a key Ghostty leaves free, or one where Ghostty does the same thing
/// (Ctrl+Shift+T new tab → new workspace, Ctrl+Shift+W close, Ctrl+Shift+O
/// and E splits, Ctrl+Shift+Enter zoom, Ctrl+Alt+Arrow focus, Ctrl+Shift+Q
/// quit). So Ctrl+Shift+Arrow stays Ghostty's (jump to prompt, previous and
/// next tab, which switch workspaces), and so does Ctrl+Alt+Shift+J.
///
/// The app checks these before the terminal sees the key, so they also
/// work from the sidebar, and win over the user's own Ghostty keybinds.
public enum LinuxShortcuts {
    public static let all: [Shortcut] = {
        let ctrlShift: KeyChord.Modifiers = [.ctrl, .shift]
        let ctrlAlt: KeyChord.Modifiers = [.ctrl, .alt]
        let ctrlAltShift: KeyChord.Modifiers = [.ctrl, .alt, .shift]
        func char(_ c: Character, _ mods: KeyChord.Modifiers) -> KeyChord { KeyChord(.character(c), mods) }

        var out: [Shortcut] = [
            Shortcut(command: .newWorkspace, chord: char("t", ctrlShift)),
            Shortcut(command: .closePane, chord: char("w", ctrlShift)),
            Shortcut(command: .closeWorkspace, chord: char("w", ctrlAltShift)),
            Shortcut(command: .toggleSidebar, chord: char("b", ctrlShift)),
            Shortcut(command: .split(.right), chord: char("o", ctrlShift)),
            Shortcut(command: .split(.down), chord: char("e", ctrlShift)),
            Shortcut(command: .toggleZoom, chord: KeyChord(.enter, ctrlShift)),
            Shortcut(command: .equalize, chord: char("=", ctrlAlt)),
            Shortcut(command: .nextWorkspace, chord: char("]", ctrlShift)),
            Shortcut(command: .previousWorkspace, chord: char("[", ctrlShift)),
            Shortcut(command: .quit, chord: char("q", ctrlShift)),
            // macOS's ⇧⌘A and ⇧⌘U plus Alt: Ctrl+Shift+A is Ghostty's
            // select all, Ctrl+Shift+U the input method's Unicode entry.
            Shortcut(command: .newAgent, chord: char("a", ctrlAltShift)),
            Shortcut(command: .jumpToWaitingAgent, chord: char("u", ctrlAltShift)),
        ]
        // Swap uses vim's h/k/l, with n for down: Ghostty has
        // Ctrl+Alt+Shift+J (write the screen to a file and open it).
        let swapKeys: [FocusDirection: Character] = [.left: "h", .down: "n", .up: "k", .right: "l"]
        for direction in FocusDirection.allCases {
            out.append(Shortcut(command: .focus(direction), chord: KeyChord(.arrow(direction), ctrlAlt)))
            out.append(Shortcut(command: .resize(direction), chord: KeyChord(.arrow(direction), ctrlAltShift)))
            out.append(Shortcut(command: .swap(direction), chord: char(swapKeys[direction]!, ctrlAltShift)))
        }
        for n in 1...9 {
            let digit = Character(String(n))
            out.append(Shortcut(command: .selectWorkspace(n - 1), chord: char(digit, ctrlShift)))
            out.append(Shortcut(command: .focusPane(n - 1), chord: char(digit, ctrlAlt)))
        }
        return out
    }()

    private static let byChord = Dictionary(all.map { ($0.chord, $0.command) }, uniquingKeysWith: { a, _ in a })
    private static let byCommand = Dictionary(all.map { ($0.command, $0.chord) }, uniquingKeysWith: { a, _ in a })

    /// The command for the first of `chords` that has one. A key press can
    /// read as several chords (its character in more than one layout).
    public static func command(for chords: [KeyChord]) -> WorkspaceCommand? {
        chords.lazy.compactMap { byChord[$0] }.first
    }

    public static func chord(for command: WorkspaceCommand) -> KeyChord? {
        byCommand[command]
    }
}
