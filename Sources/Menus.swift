import AppKit

@MainActor
func installMenus(_ documents: Documents) {
    let bar = NSMenu()
    let cmd = NSEvent.ModifierFlags.command
    let shift: NSEvent.ModifierFlags = [.command, .shift]
    func group(_ title: String) -> NSMenu {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        bar.addItem(item)
        let sub = NSMenu(title: title)
        item.submenu = sub
        return sub
    }
    @discardableResult
    func add(_ menu: NSMenu, _ title: String, _ action: String, _ key: String = "",
             _ modifiers: NSEvent.ModifierFlags = [.command], _ tag: Int = 0) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: NSSelectorFromString(action), keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.tag = tag
        menu.addItem(item)
        return item
    }
    let app = group("Leaf")
    add(app, "关于 Leaf", "orderFrontStandardAboutPanel:")
    app.addItem(.separator())
    add(app, "设置…", "showSettings:", ",").target = NSApp.delegate
    app.addItem(.separator())
    let service = NSMenu(title: "服务")
    let anchor = app.addItem(withTitle: "服务", action: nil, keyEquivalent: "")
    anchor.submenu = service
    NSApp.servicesMenu = service
    app.addItem(.separator())
    add(app, "隐藏 Leaf", "hide:", "h")
    add(app, "隐藏其他", "hideOtherApplications:", "h", [.command, .option])
    add(app, "显示全部", "unhideAllApplications:")
    app.addItem(.separator())
    add(app, "退出 Leaf", "terminate:", "q")

    let file = group("文件")
    add(file, "新建", "newDocument:", "n").target = documents
    add(file, "新建标签页", "newTab:", "t").target = documents
    add(file, "打开…", "openDocument:", "o").target = documents
    let recent = NSMenu(title: "打开最近使用的文稿")
    recent.delegate = documents
    file.addItem(withTitle: recent.title, action: nil, keyEquivalent: "").submenu = recent
    file.addItem(.separator())
    add(file, "关闭", "performClose:", "w")
    add(file, "保存", "saveDocument:", "s")
    add(file, "复制为副本", "duplicateDocument:", "s", shift)
    add(file, "另存为…", "saveDocumentAs:", "s", [.command, .shift, .option]).isAlternate = true
    add(file, "重新命名…", "renameDocument:")
    add(file, "移到…", "moveDocument:")
    add(file, "复原到", "revertDocumentToSaved:")

    let edit = group("编辑")
    add(edit, "撤销", "undo:", "z")
    add(edit, "重做", "redo:", "z", shift)
    edit.addItem(.separator())
    add(edit, "剪切", "cut:", "x")
    add(edit, "拷贝", "copy:", "c")
    add(edit, "粘贴", "paste:", "v")
    add(edit, "全选", "selectAll:", "a")
    edit.addItem(.separator())
    func find(_ name: String, _ key: String, _ flags: NSEvent.ModifierFlags, _ action: NSTextFinder.Action) {
        add(edit, name, "performTextFinderAction:", key, flags, Int(action.rawValue))
    }
    find("查找…", "f", cmd, .showFindInterface)
    find("查找并替换…", "f", [.command, .option], .showReplaceInterface)
    find("查找下一个", "g", cmd, .nextMatch)
    find("查找上一个", "g", shift, .previousMatch)
    find("使用所选内容查找", "e", cmd, .setSearchString)

    let md = group("Markdown")
    add(md, "加粗", "markup:", "b", cmd, 1)
    add(md, "斜体", "markup:", "i", cmd, 2)
    add(md, "行内代码", "markup:", "k", cmd, 3)

    let view = group("显示")
    add(view, "阅读 Markdown", "toggleReading:", "r", shift)
    add(view, "并排预览 Markdown", "toggleMarkdown:", "p", [.option, .command])
    add(view, "图表预览", "toggleDiagrams:", "v", shift)
    view.addItem(.separator())
    add(view, "专注模式", "toggleFocusView:", "d", shift)
    add(view, "显示行号", "toggleNumbers:", "l", shift)
    add(view, "前往行…", "jumpToLine:", "l")
    view.addItem(.separator())
    add(view, "放大文字", "scaleText:", "=", cmd, 1)
    add(view, "缩小文字", "scaleText:", "-", cmd, -1)
    add(view, "实际大小", "scaleText:", "0", cmd, 0)
    add(view, "自动换行", "toggleWrap:", "l", [.option, .command])
    view.addItem(.separator())
    add(view, "隐藏工具栏", "toggleToolbarShown:", "t", [.option, .command])
    add(view, "自定工具栏…", "runToolbarCustomizationPalette:")
    add(view, "切换全屏", "toggleFullScreen:", "f", [.command, .control])
    let windows = group("窗口")
    add(windows, "最小化", "performMiniaturize:", "m")
    add(windows, "缩放", "performZoom:")
    add(windows, "合并所有窗口", "mergeAllWindows:")
    add(windows, "全部置于顶层", "arrangeInFront:")
    NSApp.windowsMenu = windows
    let help = group("帮助")
    add(help, "在终端中使用 leaf", "showTerminalHelp:").target = NSApp.delegate
    NSApp.helpMenu = help
    NSApp.mainMenu = bar
}
