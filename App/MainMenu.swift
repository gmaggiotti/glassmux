import AppKit
import GlassmuxCore

/// The menu bar. Edit's Copy/Paste/Select All go through the responder
/// chain to the focused terminal view, which implements those actions.
/// macOS adds Start Dictation and Emoji & Symbols to the Edit menu itself.
///
/// Every shortcut here must also be in `GhosttyUserConfig.reservedKeys`, or
/// the terminal view may swallow it (see docs/ARCHITECTURE.md).
enum MainMenu {
    @MainActor
    static func make(workspaces ws: WorkspaceController, voice: VoiceController) -> NSMenu {
        let appMenu = NSMenu(title: "Glassmux")
        appMenu.add("About Glassmux", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), icon: "info.circle")
        appMenu.addItem(.separator())
        appMenu.add("Hide Glassmux", #selector(NSApplication.hide(_:)), key: "h", icon: "eye.slash")
        appMenu.add(
            "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), key: "h",
            modifiers: [.command, .option], icon: "rectangle.on.rectangle.slash")
        appMenu.add("Show All", #selector(NSApplication.unhideAllApplications(_:)), icon: "eye")
        appMenu.addItem(.separator())
        appMenu.add("Quit Glassmux", #selector(NSApplication.terminate(_:)), key: "q", icon: "power")

        let fileMenu = NSMenu(title: "File")
        fileMenu.add(
            "New Workspace", #selector(WorkspaceController.newWorkspace(_:)), key: "t",
            icon: "plus.square.on.square", target: ws)
        fileMenu.add(
            "New Agent…", #selector(WorkspaceController.newAgent(_:)), key: "a",
            modifiers: [.command, .shift], icon: "sparkles", target: ws)
        fileMenu.add(
            "Rename Workspace…", #selector(WorkspaceController.renameSelectedWorkspace(_:)),
            icon: "pencil", target: ws)
        fileMenu.addItem(.separator())
        fileMenu.add(
            "Close Pane", #selector(WorkspaceController.closeFocusedPane(_:)), key: "w",
            icon: "xmark.square", target: ws)
        fileMenu.add(
            "Close Workspace", #selector(WorkspaceController.closeSelectedWorkspace(_:)), key: "w",
            modifiers: [.command, .shift], icon: "xmark.rectangle", target: ws)

        let editMenu = NSMenu(title: "Edit")
        editMenu.add("Copy", #selector(NSText.copy(_:)), key: "c", icon: "doc.on.doc")
        editMenu.add("Paste", #selector(NSText.paste(_:)), key: "v", icon: "doc.on.clipboard")
        editMenu.add("Select All", #selector(NSText.selectAll(_:)), key: "a", icon: "selection.pin.in.out")
        editMenu.addItem(.separator())
        // Scrollback search in the focused terminal (libghostty's search).
        let findMenu = NSMenu(title: "Find")
        findMenu.add(
            "Find…", #selector(WorkspaceController.findInTerminal(_:)), key: "f", icon: "magnifyingglass",
            target: ws)
        findMenu.add(
            "Find Next", #selector(WorkspaceController.findNextInTerminal(_:)), key: "g", icon: "chevron.down",
            target: ws)
        findMenu.add(
            "Find Previous", #selector(WorkspaceController.findPreviousInTerminal(_:)), key: "g",
            modifiers: [.command, .shift], icon: "chevron.up", target: ws)
        findMenu.add(
            "Use Selection for Find", #selector(WorkspaceController.useSelectionForFind(_:)), key: "e",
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
            "Toggle Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), key: "b",
            icon: "sidebar.left")
        viewMenu.add(
            "Toggle Trace Inspector", #selector(WorkspaceController.toggleTraceInspector(_:)), key: "i",
            modifiers: [.command, .option], icon: "chart.bar.doc.horizontal", target: ws)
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
            "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), key: "f",
            modifiers: [.command, .control], icon: "arrow.up.backward.and.arrow.down.forward.rectangle")

        let paneMenu = NSMenu(title: "Pane")
        paneMenu.add(
            "Split Right", #selector(WorkspaceController.splitRight(_:)), key: "d",
            icon: "rectangle.split.2x1", target: ws)
        paneMenu.add(
            "Split Down", #selector(WorkspaceController.splitDown(_:)), key: "d",
            modifiers: [.command, .shift], icon: "rectangle.split.1x2", target: ws)
        paneMenu.add(
            "Open Browser", #selector(WorkspaceController.openBrowser(_:)), key: "b",
            modifiers: [.command, .shift], icon: "globe", target: ws)
        paneMenu.add(
            "Focus Address Bar", #selector(WorkspaceController.focusAddressBar(_:)), key: "l",
            icon: "character.cursor.ibeam", target: ws)
        paneMenu.addItem(.separator())
        paneMenu.add(
            "Zoom Pane", #selector(WorkspaceController.toggleZoom(_:)), key: "\r",
            modifiers: [.command, .shift], icon: "arrow.up.left.and.arrow.down.right.square", target: ws)
        paneMenu.add(
            "Equalize Panes", #selector(WorkspaceController.equalizePanes(_:)), key: "=",
            modifiers: [.command, .control], icon: "square.grid.2x2", target: ws)
        paneMenu.addItem(.separator())
        let arrows: [(String, String, Int)] = [
            ("Left", "arrow.left.square", NSLeftArrowFunctionKey),
            ("Right", "arrow.right.square", NSRightArrowFunctionKey),
            ("Up", "arrow.up.square", NSUpArrowFunctionKey),
            ("Down", "arrow.down.square", NSDownArrowFunctionKey),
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
        for (i, (name, icon, key)) in arrows.enumerated() {
            let k = String(Character(UnicodeScalar(key)!))
            paneMenu.add(
                "Focus Pane \(name)", focus[i], key: k, modifiers: [.command, .option], icon: icon, target: ws)
            swapMenu.add(
                "Swap \(name)", swap[i], key: k, modifiers: [.command, .option, .shift], icon: icon, target: ws)
            resizeMenu.add(
                "Move Divider \(name)", resize[i], key: k, modifiers: [.command, .control], icon: icon, target: ws)
        }
        let focusNumberMenu = NSMenu(title: "Focus Pane Number")
        for n in 1...9 {
            focusNumberMenu.add(
                "Pane \(n)", #selector(WorkspaceController.focusPaneByTag(_:)), key: "\(n)",
                modifiers: [.command, .control], icon: "\(n).square", target: ws
            ).tag = n - 1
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
            "Close Window", #selector(NSWindow.performClose(_:)), key: "w",
            modifiers: [.command, .control], icon: "macwindow")
        windowMenu.addItem(.separator())
        windowMenu.add(
            "Next Workspace", #selector(WorkspaceController.selectNextWorkspace(_:)), key: "}",
            icon: "chevron.right.square", target: ws)
        windowMenu.add(
            "Previous Workspace", #selector(WorkspaceController.selectPreviousWorkspace(_:)), key: "{",
            icon: "chevron.left.square", target: ws)
        windowMenu.add(
            "Jump to Agent Needing You", #selector(WorkspaceController.jumpToWaitingAgent(_:)), key: "u",
            modifiers: [.command, .shift], icon: "exclamationmark.bubble", target: ws)
        windowMenu.addItem(.separator())
        for n in 1...9 {
            windowMenu.add(
                "Workspace \(n)", #selector(WorkspaceController.selectWorkspaceByTag(_:)), key: "\(n)",
                icon: "terminal", target: ws
            ).tag = n - 1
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
