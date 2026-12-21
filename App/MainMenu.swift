import AppKit
import GlassmuxCore

/// The menu bar. Edit's Copy/Paste/Select All go through the responder
/// chain to the focused terminal view, which implements those actions.
/// macOS adds Start Dictation and Emoji & Symbols to the Edit menu itself.
///
/// Shortcuts come from `Keybindings` (the user's `keybind` lines over the
/// defaults); `GhosttyUserConfig.reservedKeys` is built from the same table,
/// so the terminal view doesn't swallow them (see docs/ARCHITECTURE.md).
/// Only system items (Hide, Copy, Paste, Minimize …) keep fixed keys.
enum MainMenu {
    @MainActor
    static func make(workspaces ws: WorkspaceController, voice: VoiceController, keys: Keybindings) -> NSMenu {
        NSMenu.keys = keys
        let appMenu = NSMenu(title: "Glassmux")
        appMenu.add("About Glassmux", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), icon: "info.circle")
        appMenu.addItem(.separator())
        appMenu.add("Hide Glassmux", #selector(NSApplication.hide(_:)), key: "h", icon: "eye.slash")
        appMenu.add(
            "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), key: "h",
            modifiers: [.command, .option], icon: "rectangle.on.rectangle.slash")
        appMenu.add("Show All", #selector(NSApplication.unhideAllApplications(_:)), icon: "eye")
        appMenu.addItem(.separator())
        appMenu.add("Quit Glassmux", #selector(NSApplication.terminate(_:)), command: .quit, icon: "power")

        let fileMenu = NSMenu(title: "File")
        fileMenu.add(
            "New Workspace", #selector(WorkspaceController.newWorkspace(_:)), command: .newWorkspace,
            icon: "plus.square.on.square", target: ws)
        fileMenu.add(
            "New Agent…", #selector(WorkspaceController.newAgent(_:)), command: .newAgent, icon: "sparkles", target: ws)
        fileMenu.add(
            "Rename Workspace…", #selector(WorkspaceController.renameSelectedWorkspace(_:)),
            icon: "pencil", target: ws)
        fileMenu.addItem(.separator())
        fileMenu.add(
            "Close Pane", #selector(WorkspaceController.closeFocusedPane(_:)), command: .closePane,
            icon: "xmark.square", target: ws)
        fileMenu.add(
            "Close Workspace", #selector(WorkspaceController.closeSelectedWorkspace(_:)), command: .closeWorkspace,
            icon: "xmark.rectangle", target: ws)

        let editMenu = NSMenu(title: "Edit")
        editMenu.add("Copy", #selector(NSText.copy(_:)), key: "c", icon: "doc.on.doc")
        editMenu.add("Paste", #selector(NSText.paste(_:)), key: "v", icon: "doc.on.clipboard")
        editMenu.add("Select All", #selector(NSText.selectAll(_:)), key: "a", icon: "selection.pin.in.out")
        editMenu.addItem(.separator())
        // Scrollback search in the focused terminal (libghostty's search).
        let findMenu = NSMenu(title: "Find")
        findMenu.add(
            "Find…", #selector(WorkspaceController.findInTerminal(_:)), command: .find, icon: "magnifyingglass",
            target: ws)
        findMenu.add(
            "Find Next", #selector(WorkspaceController.findNextInTerminal(_:)), command: .findNext,
            icon: "chevron.down",
            target: ws)
        findMenu.add(
            "Find Previous", #selector(WorkspaceController.findPreviousInTerminal(_:)), command: .findPrevious,
            icon: "chevron.up", target: ws)
        findMenu.add(
            "Use Selection for Find", #selector(WorkspaceController.useSelectionForFind(_:)),
            command: .useSelectionForFind,
            icon: "text.magnifyingglass", target: ws)
        editMenu.addSubmenu(findMenu, icon: "magnifyingglass")
        let voiceMenu = NSMenu(title: "Voice")
        // Shown for the shortcut only: holding it is handled by VoiceController's
        // key monitor, which takes the key before the menu bar sees it.
        let talk = voiceMenu.addItem(withTitle: "Push to Talk (hold)", action: nil, keyEquivalent: " ")
        talk.keyEquivalentModifierMask = .option
        talk.image = NSImage(systemSymbolName: "mic", accessibilityDescription: nil)
        voiceMenu.add(
            "Send on Release", #selector(VoiceController.toggleAutoSend(_:)), icon: "paperplane", target: voice)
        editMenu.addSubmenu(voiceMenu, icon: "waveform")

        let viewMenu = NSMenu(title: "View")
        viewMenu.add(
            "Toggle Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), command: .toggleSidebar,
            icon: "sidebar.left")
        viewMenu.add(
            "Toggle Trace Inspector", #selector(WorkspaceController.toggleTraceInspector(_:)),
            command: .toggleTraceInspector, icon: "chart.bar.doc.horizontal", target: ws)
        viewMenu.addItem(.separator())
        let appearance = AppearanceController.shared
        viewMenu.add(
            "Toggle Light/Dark", #selector(AppearanceController.toggleAppearance(_:)),
            icon: "circle.lefthalf.filled", target: appearance)
        let appearanceMenu = NSMenu(title: "Appearance")
        for mode in AppearanceMode.allCases {
            let item = appearanceMenu.add(
                mode.title, #selector(AppearanceController.chooseAppearance(_:)),
                icon: mode.symbolName, target: appearance)
            item.representedObject = mode.rawValue
        }
        viewMenu.addItem(withTitle: "Appearance", action: nil, keyEquivalent: "").submenu = appearanceMenu
        viewMenu.addItem(.separator())
        viewMenu.add(
            "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), command: .toggleFullScreen,
            icon: "arrow.up.backward.and.arrow.down.forward.rectangle")

        let paneMenu = NSMenu(title: "Pane")
        paneMenu.add(
            "Split Right", #selector(WorkspaceController.splitRight(_:)), command: .split(.right),
            icon: "rectangle.split.2x1", target: ws)
        paneMenu.add(
            "Split Down", #selector(WorkspaceController.splitDown(_:)), command: .split(.down),
            icon: "rectangle.split.1x2", target: ws)
        paneMenu.add(
            "Open Browser", #selector(WorkspaceController.openBrowser(_:)), command: .openBrowser, icon: "globe",
            target: ws)
        paneMenu.add(
            "Focus Address Bar", #selector(WorkspaceController.focusAddressBar(_:)), command: .focusAddressBar,
            icon: "character.cursor.ibeam", target: ws)
        paneMenu.addItem(.separator())
        paneMenu.add(
            "Zoom Pane", #selector(WorkspaceController.toggleZoom(_:)), command: .toggleZoom,
            icon: "arrow.up.left.and.arrow.down.right.square", target: ws)
        paneMenu.add(
            "Equalize Panes", #selector(WorkspaceController.equalizePanes(_:)), command: .equalize,
            icon: "square.grid.2x2", target: ws)
        paneMenu.addItem(.separator())
        let arrows: [(String, String, FocusDirection)] = [
            ("Left", "arrow.left.square", .left),
            ("Right", "arrow.right.square", .right),
            ("Up", "arrow.up.square", .up),
            ("Down", "arrow.down.square", .down),
        ]
        let focus = [
            #selector(WorkspaceController.focusPaneLeft(_:)), #selector(WorkspaceController.focusPaneRight(_:)),
            #selector(WorkspaceController.focusPaneUp(_:)), #selector(WorkspaceController.focusPaneDown(_:)),
        ]
        let swap = [
            #selector(WorkspaceController.swapPaneLeft(_:)), #selector(WorkspaceController.swapPaneRight(_:)),
            #selector(WorkspaceController.swapPaneUp(_:)), #selector(WorkspaceController.swapPaneDown(_:)),
        ]
        let resize = [
            #selector(WorkspaceController.resizePaneLeft(_:)), #selector(WorkspaceController.resizePaneRight(_:)),
            #selector(WorkspaceController.resizePaneUp(_:)), #selector(WorkspaceController.resizePaneDown(_:)),
        ]
        let swapMenu = NSMenu(title: "Swap Pane")
        let resizeMenu = NSMenu(title: "Resize Pane")
        for (i, (name, icon, direction)) in arrows.enumerated() {
            paneMenu.add("Focus Pane \(name)", focus[i], command: .focus(direction), icon: icon, target: ws)
            swapMenu.add("Swap \(name)", swap[i], command: .swap(direction), icon: icon, target: ws)
            resizeMenu.add("Move Divider \(name)", resize[i], command: .resize(direction), icon: icon, target: ws)
        }
        let focusNumberMenu = NSMenu(title: "Focus Pane Number")
        for n in 1...9 {
            focusNumberMenu.add(
                "Pane \(n)", #selector(WorkspaceController.focusPaneByTag(_:)), command: .focusPane(n - 1),
                icon: "\(n).square", tag: n - 1, target: ws)
        }
        paneMenu.addItem(.separator())
        paneMenu.add(
            "Reveal Agent Worktree in Finder", #selector(WorkspaceController.revealAgentWorktree(_:)),
            icon: "folder", target: ws)
        paneMenu.addItem(.separator())
        paneMenu.addSubmenu(focusNumberMenu, icon: "number.square")
        paneMenu.addSubmenu(swapMenu, icon: "arrow.left.arrow.right.square")
        paneMenu.addSubmenu(resizeMenu, icon: "arrow.up.and.down.and.arrow.left.and.right")

        let windowMenu = NSMenu(title: "Window")
        windowMenu.add("Minimize", #selector(NSWindow.performMiniaturize(_:)), key: "m", icon: "minus.rectangle")
        windowMenu.add("Zoom", #selector(NSWindow.performZoom(_:)), icon: "arrow.up.left.and.arrow.down.right")
        windowMenu.add(
            "Close Window", #selector(NSWindow.performClose(_:)), command: .closeWindow, icon: "macwindow")
        windowMenu.addItem(.separator())
        windowMenu.add(
            "Next Workspace", #selector(WorkspaceController.selectNextWorkspace(_:)), command: .nextWorkspace,
            icon: "chevron.right.square", target: ws)
        windowMenu.add(
            "Previous Workspace", #selector(WorkspaceController.selectPreviousWorkspace(_:)),
            command: .previousWorkspace,
            icon: "chevron.left.square", target: ws)
        windowMenu.add(
            "Jump to Agent Needing You", #selector(WorkspaceController.jumpToWaitingAgent(_:)),
            command: .jumpToWaitingAgent, icon: "exclamationmark.bubble", target: ws)
        windowMenu.addItem(.separator())
        for n in 1...9 {
            windowMenu.add(
                "Workspace \(n)", #selector(WorkspaceController.selectWorkspaceByTag(_:)),
                command: .selectWorkspace(n - 1), icon: "terminal", tag: n - 1, target: ws)
        }

        let mainMenu = NSMenu()
        for menu in [appMenu, fileMenu, editMenu, viewMenu, paneMenu, windowMenu] {
            mainMenu.addItem(withTitle: menu.title, action: nil, keyEquivalent: "").submenu = menu
        }
        NSApp.windowsMenu = windowMenu
        return mainMenu
    }
}

extension NSMenu {
    /// The table `MainMenu.make` was given, for `add(_:_:command:…)`.
    @MainActor fileprivate static var keys = Keybindings.defaults(for: .macOS)

    /// Add an item whose shortcut is the command's in the table, if any.
    /// A menu item has only one key equivalent, so each further key gets a
    /// hidden twin: the terminal gave those keys up too (`reservedKeys`).
    @MainActor @discardableResult
    fileprivate func add(
        _ title: String,
        _ action: Selector,
        command: WorkspaceCommand,
        icon: String,
        tag: Int = 0,
        target: AnyObject? = nil
    ) -> NSMenuItem {
        let chords = NSMenu.keys.chords(for: command)
        let item = add(title, action, chord: chords.first, icon: icon, target: target)
        item.tag = tag
        for chord in chords.dropFirst() {
            let twin = add(title, action, chord: chord, icon: icon, target: target)
            twin.tag = tag
            twin.isHidden = true
            twin.allowsKeyEquivalentWhenHidden = true
        }
        return item
    }

    private func add(
        _ title: String, _ action: Selector, chord: KeyChord?, icon: String, target: AnyObject?
    ) -> NSMenuItem {
        guard let chord else {
            return add(title, action, key: "", modifiers: [], icon: icon, target: target)
        }
        let (key, mods) = chord.macKeyEquivalent
        var flags: NSEvent.ModifierFlags = []
        if mods.contains(.super) { flags.insert(.command) }
        if mods.contains(.ctrl) { flags.insert(.control) }
        if mods.contains(.alt) { flags.insert(.option) }
        if mods.contains(.shift) { flags.insert(.shift) }
        return add(title, action, key: key, modifiers: flags, icon: icon, target: target)
    }

    /// Add an item with an SF Symbol icon, matching the icons macOS shows on
    /// the items it adds itself (Start Dictation, Emoji & Symbols).
    @discardableResult
    fileprivate func add(
        _ title: String,
        _ action: Selector,
        key: String = "",
        modifiers: NSEvent.ModifierFlags = .command,
        icon: String,
        target: AnyObject? = nil
    ) -> NSMenuItem {
        let item = addItem(withTitle: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        item.target = target
        return item
    }

    fileprivate func addSubmenu(_ menu: NSMenu, icon: String) {
        let item = addItem(withTitle: menu.title, action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        item.submenu = menu
    }
}
