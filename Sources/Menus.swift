import AppKit

@MainActor
func installMenus(_ documents: Documents) {
    let bar = NSMenu()
    let cmd = NSEvent.ModifierFlags.command
    let shift: NSEvent.ModifierFlags = [.command, .shift]
    func group(_ name: String.LocalizationValue) -> NSMenu {
        let title = String(localized: name)
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        bar.addItem(item)
        let sub = NSMenu(title: title)
        item.submenu = sub
        return sub
    }
    @discardableResult
    func add(_ menu: NSMenu, _ title: String.LocalizationValue, _ action: String, _ key: String = "",
             _ modifiers: NSEvent.ModifierFlags = [.command], _ tag: Int = 0) -> NSMenuItem {
        let item = NSMenuItem(title: String(localized: title), action: NSSelectorFromString(action), keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.tag = tag
        menu.addItem(item)
        return item
    }
    let app = group("Leaf")
    add(app, "About Leaf", "orderFrontStandardAboutPanel:")
    app.addItem(.separator())
    add(app, "Settings…", "showSettings:", ",").target = NSApp.delegate
    app.addItem(.separator())
    let service = NSMenu(title: String(localized: "Services"))
    let anchor = app.addItem(withTitle: service.title, action: nil, keyEquivalent: "")
    anchor.submenu = service
    NSApp.servicesMenu = service
    app.addItem(.separator())
    add(app, "Hide Leaf", "hide:", "h")
    add(app, "Hide Others", "hideOtherApplications:", "h", [.command, .option])
    add(app, "Show All", "unhideAllApplications:")
    app.addItem(.separator())
    add(app, "Quit Leaf", "terminate:", "q")

    let file = group("File")
    add(file, "New", "newDocument:", "n").target = documents
    add(file, "New Tab", "newTab:", "t").target = documents
    add(file, "Open…", "openDocument:", "o").target = documents
    let recent = NSMenu(title: String(localized: "Open Recent"))
    recent.delegate = documents
    file.addItem(withTitle: recent.title, action: nil, keyEquivalent: "").submenu = recent
    file.addItem(.separator())
    add(file, "Close", "performClose:", "w")
    add(file, "Save", "saveDocument:", "s")
    add(file, "Duplicate", "duplicateDocument:", "s", shift)
    add(file, "Save As…", "saveDocumentAs:", "s", [.command, .shift, .option]).isAlternate = true
    add(file, "Rename…", "renameDocument:")
    add(file, "Move To…", "moveDocument:")
    add(file, "Revert To", "revertDocumentToSaved:")

    let edit = group("Edit")
    add(edit, "Undo", "undo:", "z")
    add(edit, "Redo", "redo:", "z", shift)
    edit.addItem(.separator())
    add(edit, "Cut", "cut:", "x")
    add(edit, "Copy", "copy:", "c")
    add(edit, "Paste", "paste:", "v")
    add(edit, "Select All", "selectAll:", "a")
    edit.addItem(.separator())
    func find(_ name: String.LocalizationValue, _ key: String, _ flags: NSEvent.ModifierFlags, _ action: NSTextFinder.Action) {
        add(edit, name, "performTextFinderAction:", key, flags, Int(action.rawValue))
    }
    find("Find…", "f", cmd, .showFindInterface)
    find("Find and Replace…", "f", [.command, .option], .showReplaceInterface)
    find("Find Next", "g", cmd, .nextMatch)
    find("Find Previous", "g", shift, .previousMatch)
    find("Use Selection for Find", "e", cmd, .setSearchString)

    let md = group("Markdown")
    add(md, "Bold", "markup:", "b", cmd, 1)
    add(md, "Italic", "markup:", "i", cmd, 2)
    add(md, "Inline Code", "markup:", "k", cmd, 3)

    let view = group("View")
    add(view, "Read Markdown", "toggleReading:", "r", shift)
    add(view, "Show Markdown Side by Side", "toggleMarkdown:", "p", [.option, .command])
    add(view, "Diagram Preview", "toggleDiagrams:", "v", shift)
    view.addItem(.separator())
    add(view, "Focus Mode", "toggleFocusView:", "d", shift)
    add(view, "Show Line Numbers", "toggleNumbers:", "l", shift)
    add(view, "Go to Line…", "jumpToLine:", "l")
    view.addItem(.separator())
    add(view, "Make Text Bigger", "scaleText:", "=", cmd, 1)
    add(view, "Make Text Smaller", "scaleText:", "-", cmd, -1)
    add(view, "Actual Size", "scaleText:", "0", cmd, 0)
    add(view, "Wrap Lines", "toggleWrap:", "l", [.option, .command])
    view.addItem(.separator())
    add(view, "Hide Toolbar", "toggleToolbarShown:", "t", [.option, .command])
    add(view, "Customize Toolbar…", "runToolbarCustomizationPalette:")
    add(view, "Enter Full Screen", "toggleFullScreen:", "f", [.command, .control])
    let windows = group("Window")
    add(windows, "Minimize", "performMiniaturize:", "m")
    add(windows, "Zoom", "performZoom:")
    add(windows, "Merge All Windows", "mergeAllWindows:")
    add(windows, "Bring All to Front", "arrangeInFront:")
    NSApp.windowsMenu = windows
    let help = group("Help")
    add(help, "Use leaf in Terminal", "showTerminalHelp:").target = NSApp.delegate
    NSApp.helpMenu = help
    NSApp.mainMenu = bar
}
