import Foundation

/// Something the user can do to workspaces and panes from the keyboard or
/// a menu. Both apps' shortcut tables map keys to these, and each has a
/// stable `name` for the `keybind` lines in glassmux's config.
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
    // Only in the macOS app so far.
    case closeWindow
    case toggleTraceInspector
    case toggleFullScreen
    case openBrowser
    case focusAddressBar
    case find
    case findNext
    case findPrevious
    case useSelectionForFind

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
        case .closeWindow: "Close Window"
        case .toggleTraceInspector: "Toggle Trace Inspector"
        case .toggleFullScreen: "Enter Full Screen"
        case .openBrowser: "Open Browser"
        case .focusAddressBar: "Focus Address Bar"
        case .find: "Find…"
        case .findNext: "Find Next"
        case .findPrevious: "Find Previous"
        case .useSelectionForFind: "Use Selection for Find"
        }
    }

    /// The action's name in `keybind` lines: kebab-case, with a parameter
    /// after a colon as in Ghostty (`focus-pane:left`, `focus-workspace:3`).
    public var name: String {
        switch self {
        case .newWorkspace: "new-workspace"
        case .renameWorkspace: "rename-workspace"
        case .closePane: "close-pane"
        case .closeWorkspace: "close-workspace"
        case .toggleSidebar: "toggle-sidebar"
        case .split(.right): "split-right"
        case .split(.down): "split-down"
        case .toggleZoom: "zoom-pane"
        case .equalize: "equalize-panes"
        case let .focus(direction): "focus-pane:\(direction.keyName)"
        case let .swap(direction): "swap-pane:\(direction.keyName)"
        case let .resize(direction): "move-divider:\(direction.keyName)"
        case let .focusPane(index): "focus-pane:\(index + 1)"
        case let .selectWorkspace(index): "focus-workspace:\(index + 1)"
        case .nextWorkspace: "next-workspace"
        case .previousWorkspace: "previous-workspace"
        case .newAgent: "new-agent"
        case .jumpToWaitingAgent: "jump-to-waiting-agent"
        case .quit: "quit"
        case .closeWindow: "close-window"
        case .toggleTraceInspector: "toggle-trace-inspector"
        case .toggleFullScreen: "toggle-full-screen"
        case .openBrowser: "open-browser"
        case .focusAddressBar: "focus-address-bar"
        case .find: "find"
        case .findNext: "find-next"
        case .findPrevious: "find-previous"
        case .useSelectionForFind: "use-selection-for-find"
        }
    }

    /// Every command, in menu order.
    public static let all: [WorkspaceCommand] = {
        var out: [WorkspaceCommand] = [
            .newWorkspace, .newAgent, .renameWorkspace, .closePane, .closeWorkspace, .closeWindow,
            .toggleSidebar, .toggleTraceInspector, .toggleFullScreen,
            .split(.right), .split(.down), .openBrowser, .focusAddressBar, .toggleZoom, .equalize,
        ]
        out += FocusDirection.allCases.map { .focus($0) }
        out += FocusDirection.allCases.map { .swap($0) }
        out += FocusDirection.allCases.map { .resize($0) }
        out += (0..<9).map { .focusPane($0) }
        out += [.nextWorkspace, .previousWorkspace, .jumpToWaitingAgent]
        out += (0..<9).map { .selectWorkspace($0) }
        out += [.find, .findNext, .findPrevious, .useSelectionForFind, .quit]
        return out
    }()

    private static let byName = Dictionary(all.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })

    public init?(name: String) {
        guard let command = Self.byName[name.lowercased()] else { return nil }
        self = command
    }

    /// Whether the app on `platform` has this command.
    public func isAvailable(on platform: Platform) -> Bool {
        switch self {
        case .closeWindow, .toggleTraceInspector, .toggleFullScreen, .openBrowser, .focusAddressBar,
            .find, .findNext, .findPrevious, .useSelectionForFind:
            platform == .macOS
        default:
            true
        }
    }
}

public enum Platform: Sendable {
    case macOS
    case linux

    public static var current: Platform {
        #if os(Linux)
            .linux
        #else
            .macOS
        #endif
    }

    public var name: String {
        switch self {
        case .macOS: "macOS"
        case .linux: "Linux"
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

    /// Lowercase, as in action names and Ghostty's `arrow_left`.
    public var keyName: String { name.lowercased() }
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
        /// Super on Linux, Cmd on macOS (Ghostty's `super`).
        public static let `super` = Modifiers(rawValue: 8)
    }

    public enum Key: Hashable, Sendable {
        /// What the key types with no modifiers: a lowercase letter, a
        /// digit, punctuation, or a space.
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
        case .character(" "): parts.append("Space")
        case let .character(character): parts.append(character.uppercased())
        case .enter: parts.append("Enter")
        case let .arrow(direction): parts.append(direction.name)
        }
        return parts.joined(separator: "+")
    }

    // MARK: - Ghostty's trigger syntax

    /// Key names Ghostty uses for characters that can't stand alone in a
    /// trigger, or are clearer spelled out.
    private static let keyNames: [String: Character] = [
        "equal": "=", "minus": "-", "comma": ",", "period": ".", "slash": "/",
        "backslash": "\\", "semicolon": ";", "quote": "'", "backquote": "`",
        "bracket_left": "[", "bracket_right": "]", "space": " ",
    ]

    /// Reads a trigger in Ghostty's syntax: `ctrl+shift+o`, `super+d`,
    /// `ctrl+alt+arrow_left`, `ctrl+shift+bracket_right`, `ctrl+alt+=`.
    /// Modifiers may be written as Ghostty allows (`cmd`, `opt`, `control`).
    public init(trigger text: String) throws {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { throw GlassmuxError("no keys given") }
        if trimmed.contains(">") {
            throw GlassmuxError("key sequences (\(trimmed)) aren't supported; use one chord")
        }
        for prefix in ["global:", "all:", "unconsumed:", "performable:"] where trimmed.lowercased().hasPrefix(prefix) {
            throw GlassmuxError("Ghostty's “\(prefix)” prefix doesn't apply to glassmux's shortcuts; remove it")
        }
        // The key is after the last "+", unless the key itself is "+".
        var parts = trimmed.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        if trimmed.hasSuffix("++") || trimmed == "+" {
            parts.removeLast(2)
            parts.append("+")
        }
        guard let keyName = parts.popLast(), !keyName.isEmpty else {
            throw GlassmuxError("“\(trimmed)” has no key after its modifiers")
        }
        var modifiers: Modifiers = []
        for part in parts {
            switch part.lowercased() {
            case "ctrl", "control": modifiers.insert(.ctrl)
            case "shift": modifiers.insert(.shift)
            case "alt", "opt", "option": modifiers.insert(.alt)
            case "super", "cmd", "command": modifiers.insert(.super)
            default:
                throw GlassmuxError("“\(part)” isn't a modifier (use ctrl, shift, alt or super)")
            }
        }
        self.modifiers = modifiers
        let lower = keyName.lowercased()
        if lower.hasPrefix("arrow_"),
            let direction = FocusDirection.allCases.first(where: { $0.keyName == lower.dropFirst(6) })
        {
            key = .arrow(direction)
        } else if lower == "enter" || lower == "return" {
            key = .enter
        } else if lower.hasPrefix("digit_"), lower.count == 7, let digit = lower.last, digit.isNumber {
            key = .character(digit)
        } else if let character = Self.keyNames[lower] {
            key = .character(character)
        } else if keyName.count == 1, let character = lower.first {
            key = .character(character)
        } else {
            throw GlassmuxError(
                "“\(keyName)” isn't a key glassmux knows (use a character, enter, arrow_left … or names like bracket_left)"
            )
        }
    }

    /// The trigger in Ghostty's syntax (`super+shift+bracket_left`), for
    /// `keybind = …=unbind` lines in libghostty's config.
    public var ghosttyTrigger: String {
        var parts: [String] = []
        if modifiers.contains(.super) { parts.append("super") }
        if modifiers.contains(.ctrl) { parts.append("ctrl") }
        if modifiers.contains(.alt) { parts.append("alt") }
        if modifiers.contains(.shift) { parts.append("shift") }
        switch key {
        case .enter: parts.append("enter")
        case let .arrow(direction): parts.append("arrow_\(direction.keyName)")
        case let .character(character) where character.isNumber: parts.append("digit_\(character)")
        case let .character(character):
            parts.append(Self.keyNames.first { $0.value == character }?.key ?? String(character))
        }
        return parts.joined(separator: "+")
    }

    /// Every trigger Ghostty might have this chord bound under, to unbind
    /// it. Ghostty keeps a key's position (`digit_1`, `bracket_left`) and
    /// the character it types (`1`, `[`) as separate triggers: unbinding
    /// one leaves the other bound, and its defaults use both kinds.
    public var ghosttyTriggers: [String] {
        let trigger = ghosttyTrigger
        guard case let .character(character) = key, character != " " else { return [trigger] }
        let name = trigger.split(separator: "+").last.map(String.init) ?? ""
        guard name.count > 1 else { return [trigger] }
        return [trigger, trigger.dropLast(name.count) + String(character)]
    }

    // MARK: - macOS menus

    /// How a macOS menu item spells this chord: its key equivalent and
    /// modifiers. AppKit matches shifted punctuation by the character it
    /// types, so Cmd+Shift+] is "}" with Cmd (US layout), as the menu has
    /// always done; letters keep Shift. Arrows are AppKit's function keys.
    public var macKeyEquivalent: (key: String, modifiers: Modifiers) {
        switch key {
        case .enter:
            return ("\r", modifiers)
        case let .arrow(direction):
            let scalar: UInt32 =
                switch direction {
                case .up: 0xF700
                case .down: 0xF701
                case .left: 0xF702
                case .right: 0xF703
                }
            return (String(Character(UnicodeScalar(scalar)!)), modifiers)
        case let .character(character):
            if modifiers.contains(.shift), let shifted = Self.usShifted[character] {
                return (String(shifted), modifiers.subtracting(.shift))
            }
            return (String(character), modifiers)
        }
    }

    private static let usShifted: [Character: Character] = [
        "1": "!", "2": "@", "3": "#", "4": "$", "5": "%", "6": "^", "7": "&", "8": "*", "9": "(", "0": ")",
        "-": "_", "=": "+", "[": "{", "]": "}", "\\": "|", ";": ":", "'": "\"", ",": "<", ".": ">", "/": "?",
        "`": "~",
    ]
}

public struct Shortcut: Hashable, Sendable {
    public var command: WorkspaceCommand
    public var chord: KeyChord

    public init(command: WorkspaceCommand, chord: KeyChord) {
        self.command = command
        self.chord = chord
    }
}

/// The app's shortcuts: the platform's defaults, changed by `keybind`
/// lines in glassmux's config (`Paths.config`).
///
/// - `keybind = ctrl+shift+x=split-right`: the action's keys become yours
///   (its defaults are dropped), and the key leaves any action that had it.
/// - `keybind = ctrl+shift+o=unbind`: the key does nothing in glassmux and
///   reaches the terminal.
/// - A bad line, or a key bound twice in the file, is skipped with an error
///   naming the line and the fix; that action keeps its default.
public struct Keybindings: Equatable, Sendable {
    public let platform: Platform
    /// In table order; a command may have several chords.
    public private(set) var shortcuts: [Shortcut]
    private var byChord: [KeyChord: WorkspaceCommand] = [:]
    /// Chords of the defaults, to tell which ones the user freed.
    private let defaultChords: [KeyChord]

    init(platform: Platform, shortcuts: [Shortcut]) {
        self.platform = platform
        self.shortcuts = shortcuts
        defaultChords = shortcuts.map(\.chord)
        reindex()
    }

    private mutating func reindex() {
        byChord = Dictionary(shortcuts.map { ($0.chord, $0.command) }, uniquingKeysWith: { a, _ in a })
    }

    public static func defaults(for platform: Platform) -> Keybindings {
        Keybindings(
            platform: platform, shortcuts: platform == .linux ? linuxDefaults : macDefaults)
    }

    /// The command for the first of `chords` that has one. A key press can
    /// read as several chords (its character in more than one layout).
    public func command(for chords: [KeyChord]) -> WorkspaceCommand? {
        chords.lazy.compactMap { byChord[$0] }.first
    }

    /// The command's first chord, for menus and tooltips; nil if unbound.
    public func chord(for command: WorkspaceCommand) -> KeyChord? {
        shortcuts.first { $0.command == command }?.chord
    }

    /// All the command's chords, the one menus show first.
    public func chords(for command: WorkspaceCommand) -> [KeyChord] {
        shortcuts.filter { $0.command == command }.map(\.chord)
    }

    /// Triggers glassmux handles, so the terminal mustn't (macOS's
    /// libghostty swallows any key Ghostty binds).
    public var ghosttyTriggersInUse: [String] {
        shortcuts.flatMap(\.chord.ghosttyTriggers)
    }

    /// Default triggers the user freed: they belong to the terminal now.
    public var ghosttyTriggersFreed: [String] {
        let used = Set(shortcuts.map(\.chord))
        return defaultChords.filter { !used.contains($0) }.flatMap(\.ghosttyTriggers)
    }

    // MARK: - The config file

    /// The platform's defaults with the config file's `keybind` lines
    /// applied, and a problem for each line that couldn't be. A missing
    /// file is no problem.
    public static func load(paths: Paths = Paths(), platform: Platform = .current) -> (Keybindings, [GlassmuxError]) {
        guard let text = try? String(contentsOf: paths.config, encoding: .utf8) else {
            return (defaults(for: platform), [])
        }
        return parse(text, file: paths.config.path, platform: platform)
    }

    public static func parse(_ text: String, file: String, platform: Platform) -> (Keybindings, [GlassmuxError]) {
        enum Entry {
            case bind(KeyChord, WorkspaceCommand)
            case unbind(KeyChord)
        }
        var problems: [GlassmuxError] = []
        var entries: [Entry] = []
        var boundAt: [KeyChord: (line: Int, command: WorkspaceCommand)] = [:]
        let example = "for example keybind = \(platform == .linux ? "ctrl+shift+o" : "super+d")=split-right"

        for (index, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let number = index + 1
            func problem(_ message: String) {
                problems.append(GlassmuxError("\(file):\(number): \(message)", code: "bad_config"))
            }
            let line = stripComment(raw).trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            guard let equals = line.firstIndex(of: "=") else {
                problem("“\(line)” isn't a setting; write keybind = <keys>=<action>, \(example)")
                continue
            }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            guard key == "keybind" else {
                problem("unknown setting “\(key)”; glassmux's config only has keybind lines so far")
                continue
            }
            guard let (trigger, action) = splitBinding(value) else {
                problem("write keybind = <keys>=<action>, \(example)")
                continue
            }
            let chord: KeyChord
            do {
                chord = try KeyChord(trigger: trigger)
            } catch {
                problem("can't read the keys “\(trigger)”: \(error)")
                continue
            }
            if chord.modifiers.subtracting(.shift).isEmpty {
                problem("\(trigger) would take the key from typing; add ctrl, alt or super")
                continue
            }
            if action.lowercased() == "unbind" {
                entries.append(.unbind(chord))
                continue
            }
            guard let command = WorkspaceCommand(name: action) else {
                problem("unknown action “\(action)”; the README lists them (Shortcuts)")
                continue
            }
            guard command.isAvailable(on: platform) else {
                problem("\(command.name) isn't in the \(platform.name) app yet")
                continue
            }
            if let earlier = boundAt[chord], earlier.command != command {
                problem(
                    "\(trigger) is already bound to \(earlier.command.name) on line \(earlier.line); remove one of the lines"
                )
                continue
            }
            boundAt[chord] = (number, command)
            entries.append(.bind(chord, command))
        }

        var table = defaults(for: platform)
        // An action you bind loses its default keys: your lines are its keys.
        var rebound = Set<WorkspaceCommand>()
        for case let .bind(_, command) in entries { rebound.insert(command) }
        table.shortcuts.removeAll { rebound.contains($0.command) }
        for entry in entries {
            switch entry {
            case let .bind(chord, command):
                table.shortcuts.removeAll { $0.chord == chord }
                table.shortcuts.append(Shortcut(command: command, chord: chord))
            case let .unbind(chord):
                table.shortcuts.removeAll { $0.chord == chord }
            }
        }
        table.reindex()
        return (table, problems)
    }

    /// Drops a comment: a "#" that starts the line or follows a space. Any
    /// other "#" is a key (`ctrl+#=split-right`).
    static func stripComment(_ line: Substring) -> Substring {
        var previous: Character = " "
        for index in line.indices {
            if line[index] == "#", previous.isWhitespace { return line[..<index] }
            previous = line[index]
        }
        return line
    }

    /// Splits `ctrl+shift+o=split-right` at the "=" between the keys and
    /// the action. A "=" right after "+" is the key itself (`ctrl+==…`).
    static func splitBinding(_ value: String) -> (String, String)? {
        var index = value.startIndex
        while let equals = value[index...].firstIndex(of: "=") {
            if equals != value.startIndex, value[value.index(before: equals)] != "+" {
                let trigger = value[..<equals].trimmingCharacters(in: .whitespaces)
                let action = value[value.index(after: equals)...].trimmingCharacters(in: .whitespaces)
                return trigger.isEmpty || action.isEmpty ? nil : (trigger, action)
            }
            index = value.index(after: equals)
        }
        return nil
    }

    // MARK: - Defaults

    /// The Linux defaults: the macOS set, with Cmd becoming Ctrl+Shift as
    /// in Ghostty's Linux defaults. Terminal programs don't get Ctrl+Shift
    /// combos, Ctrl and Alt alone belong to the shell, and Super belongs to
    /// the desktop (LINUX_APP_PLAN.md).
    ///
    /// Ghostty's own Linux bindings come first: a glassmux shortcut only
    /// takes a key Ghostty leaves free, or one where Ghostty does the same
    /// thing (Ctrl+Shift+T new tab → new workspace, Ctrl+Shift+W close,
    /// Ctrl+Shift+O and E splits, Ctrl+Shift+Enter zoom, Ctrl+Alt+Arrow
    /// focus, Ctrl+Shift+Q quit). So Ctrl+Shift+Arrow stays Ghostty's (jump
    /// to prompt, previous and next tab, which switch workspaces), and so
    /// does Ctrl+Alt+Shift+J.
    ///
    /// The app checks these before the terminal sees the key, so they also
    /// work from the sidebar, and win over the user's own Ghostty keybinds.
    static let linuxDefaults: [Shortcut] = {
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

    /// The macOS defaults: the menu bar's key equivalents (MAC_APP_PLAN.md).
    static let macDefaults: [Shortcut] = {
        let cmd: KeyChord.Modifiers = .super
        let cmdShift: KeyChord.Modifiers = [.super, .shift]
        let cmdCtrl: KeyChord.Modifiers = [.super, .ctrl]
        let cmdAlt: KeyChord.Modifiers = [.super, .alt]
        func char(_ c: Character, _ mods: KeyChord.Modifiers) -> KeyChord { KeyChord(.character(c), mods) }

        var out: [Shortcut] = [
            Shortcut(command: .quit, chord: char("q", cmd)),
            Shortcut(command: .newWorkspace, chord: char("t", cmd)),
            Shortcut(command: .newAgent, chord: char("a", cmdShift)),
            Shortcut(command: .closePane, chord: char("w", cmd)),
            Shortcut(command: .closeWorkspace, chord: char("w", cmdShift)),
            Shortcut(command: .find, chord: char("f", cmd)),
            Shortcut(command: .findNext, chord: char("g", cmd)),
            Shortcut(command: .findPrevious, chord: char("g", cmdShift)),
            Shortcut(command: .useSelectionForFind, chord: char("e", cmd)),
            Shortcut(command: .toggleSidebar, chord: char("b", cmd)),
            Shortcut(command: .toggleTraceInspector, chord: char("i", cmdAlt)),
            Shortcut(command: .toggleFullScreen, chord: char("f", cmdCtrl)),
            Shortcut(command: .split(.right), chord: char("d", cmd)),
            Shortcut(command: .split(.down), chord: char("d", cmdShift)),
            Shortcut(command: .openBrowser, chord: char("b", cmdShift)),
            Shortcut(command: .focusAddressBar, chord: char("l", cmd)),
            Shortcut(command: .toggleZoom, chord: KeyChord(.enter, cmdShift)),
            Shortcut(command: .equalize, chord: char("=", cmdCtrl)),
            Shortcut(command: .closeWindow, chord: char("w", cmdCtrl)),
            Shortcut(command: .nextWorkspace, chord: char("]", cmdShift)),
            Shortcut(command: .previousWorkspace, chord: char("[", cmdShift)),
            Shortcut(command: .jumpToWaitingAgent, chord: char("u", cmdShift)),
        ]
        for direction in FocusDirection.allCases {
            out.append(Shortcut(command: .focus(direction), chord: KeyChord(.arrow(direction), cmdAlt)))
            out.append(Shortcut(command: .swap(direction), chord: KeyChord(.arrow(direction), [.super, .alt, .shift])))
            out.append(Shortcut(command: .resize(direction), chord: KeyChord(.arrow(direction), cmdCtrl)))
        }
        for n in 1...9 {
            let digit = Character(String(n))
            out.append(Shortcut(command: .selectWorkspace(n - 1), chord: char(digit, cmd)))
            out.append(Shortcut(command: .focusPane(n - 1), chord: char(digit, cmdCtrl)))
        }
        return out
    }()
}
