import AppKit

/// The menu bar. Edit's Copy/Paste/Select All go through the responder
/// chain to the focused terminal view, which implements those actions.
/// macOS adds Start Dictation and Emoji & Symbols to the Edit menu itself.
enum MainMenu {
    @MainActor
    static func make() -> NSMenu {
        let appMenu = NSMenu(title: "Glassmux")
        appMenu.add("About Glassmux", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), icon: "info.circle")
        appMenu.addItem(.separator())
        appMenu.add("Hide Glassmux", #selector(NSApplication.hide(_:)), key: "h", icon: "eye.slash")
        appMenu.add("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), key: "h",
                    modifiers: [.command, .option], icon: "rectangle.on.rectangle.slash")
        appMenu.add("Show All", #selector(NSApplication.unhideAllApplications(_:)), icon: "eye")
        appMenu.addItem(.separator())
        appMenu.add("Quit Glassmux", #selector(NSApplication.terminate(_:)), key: "q", icon: "power")

        let editMenu = NSMenu(title: "Edit")
        editMenu.add("Copy", #selector(NSText.copy(_:)), key: "c", icon: "doc.on.doc")
        editMenu.add("Paste", #selector(NSText.paste(_:)), key: "v", icon: "doc.on.clipboard")
        editMenu.add("Select All", #selector(NSText.selectAll(_:)), key: "a", icon: "selection.pin.in.out")

        let windowMenu = NSMenu(title: "Window")
        windowMenu.add("Minimize", #selector(NSWindow.performMiniaturize(_:)), key: "m", icon: "minus.rectangle")
        windowMenu.add("Zoom", #selector(NSWindow.performZoom(_:)), icon: "arrow.up.left.and.arrow.down.right")
        windowMenu.add("Close", #selector(NSWindow.performClose(_:)), key: "w", icon: "xmark.rectangle")

        let mainMenu = NSMenu()
        for menu in [appMenu, editMenu, windowMenu] {
            mainMenu.addItem(withTitle: menu.title, action: nil, keyEquivalent: "").submenu = menu
        }
        NSApp.windowsMenu = windowMenu
        return mainMenu
    }
}

private extension NSMenu {
    /// Add an item with an SF Symbol icon, matching the icons macOS shows on
    /// the items it adds itself (Start Dictation, Emoji & Symbols).
    @discardableResult
    func add(
        _ title: String,
        _ action: Selector,
        key: String = "",
        modifiers: NSEvent.ModifierFlags = .command,
        icon: String
    ) -> NSMenuItem {
        let item = addItem(withTitle: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        return item
    }
}
