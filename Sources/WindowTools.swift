import AppKit

private final class DocumentSplitView: NSSplitView {
    // Both panes extend under the title bar. Keep the divider below it.
    override func drawDivider(in rect: NSRect) {
        let visible = rect.intersection(safeAreaRect)
        if !visible.isEmpty { super.drawDivider(in: visible) }
    }
}

// AppKit handles the glass behind toolbar controls, their grouping, and the
// scroll edge. The lower language / position control has one glass surface.
@MainActor
final class WindowTools: NSObject, NSToolbarDelegate, NSMenuDelegate {
    private weak var editor: LeafEditor?
    private weak var root: NSView?
    private let glass = NSGlassEffectView()
    private let format = NSPopUpButton(frame: .zero, pullsDown: false)
    private let marker = NSButton(title: "1 : 1", target: nil, action: nil)
    private let outlineMenu = NSMenu(title: "文档大纲")
    private let outlineID = NSToolbarItem.Identifier("Leaf.Sections")
    private let findID = NSToolbarItem.Identifier("Leaf.Find")
    private let diagramID = NSToolbarItem.Identifier("Leaf.Diagrams")
    private let modesID = NSToolbarItem.Identifier("Leaf.Markdown")
    private weak var modeGroup: NSToolbarItemGroup?
    private var returnToReading: Bool?
    private weak var diagramButton: NSToolbarItem?
    private(set) var preview: DiagramPreview?
    private(set) var markdown: MarkdownPreview?
    private var manualSplit: CGFloat?
    private var markdownSplit: CGFloat?
    private var expandedFrame: (original: NSRect, split: NSRect)?
    private(set) var isFocused = false

    func install(_ editor: LeafEditor, window: NSWindow, root: NSView) {
        self.editor = editor
        self.root = root
        outlineMenu.delegate = self
        let toolbar = NSToolbar(identifier: NSToolbar.Identifier("Leaf.Toolbar"))
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = !DemoSession.enabled && Benchmark.input == nil
        // Keep AppKit's file proxy and document menu in the title row.
        window.toolbarStyle = .expanded
        toolbar.centeredItemIdentifiers = [modesID]
        window.toolbar = toolbar
        toolbar.isVisible = true
        updateMinimum(window)
        format.addItems(withTitles: Mode.all.map { $0.name })
        format.action = #selector(chooseLanguage(_:))
        format.target = self
        format.isBordered = false
        format.controlSize = .small
        format.font = .systemFont(ofSize: 13, weight: .medium)
        format.setAccessibilityLabel("文件模式")
        format.toolTip = "切换显示模式，保留原文件名"
        marker.isBordered = false
        marker.contentTintColor = .labelColor
        marker.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        marker.target = editor
        marker.action = #selector(LeafEditor.jumpToLine(_:))
        marker.setAccessibilityLabel("前往行")
        marker.setButtonType(.momentaryChange)
        let divider = NSBox()
        divider.boxType = .separator
        let row = NSStackView(views: [format, divider, marker])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 14)
        glass.style = .regular
        #if compiler(>=6.4)
        if #available(macOS 27, *) { glass.effectIsInteractive = true }
        #endif
        glass.cornerRadius = 19
        glass.contentView = row
        glass.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(glass)
        NSLayoutConstraint.activate([
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.heightAnchor.constraint(equalToConstant: 14),
            marker.widthAnchor.constraint(greaterThanOrEqualToConstant: 48),
            glass.heightAnchor.constraint(equalToConstant: 38),
            glass.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            glass.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18)
        ])
        root.additionalSafeAreaInsets = NSEdgeInsets(top: 0, left: 0, bottom: 68, right: 0)
    }

    func setMode(_ index: Int) {
        format.selectItem(at: index)
        format.invalidateIntrinsicContentSize()
        let supported = Mode.all[index].supportsDiagrams
        let md = Mode.all[index].style == "md"
        diagramButton?.isHidden = !supported || md
        modeGroup?.isHidden = !md
        returnToReading = nil
        if !md { closeMarkdown() }
        if supported { preview?.refresh() }
        else { closePreview() }
    }

    func togglePreview(at offset: Int? = nil) {
        guard let editor, editor.mode.supportsDiagrams else { return }
        if preview != nil {
            let previous = returnToReading
            closePreview()
            if let previous { toggleMarkdown(split: previous) }
            return
        }
        returnToReading = markdown?.split
        closeMarkdown()
        let pane = DiagramPreview(editor: editor)
        preview = pane
        showSplit(pane, fraction: manualSplit)
        updateButtons()
        editor.updatePreviewLayout()
        editor.window?.contentView?.layoutSubtreeIfNeeded()
        resetEstimatedHeight(editor)
        if let offset {
            editor.moveToOffset(offset, alignTop: true)
            editor.window?.makeFirstResponder(pane)
        } else { editor.revealSelection() }
    }
    private func showSplit(_ pane: PreviewPane, fraction: CGFloat?) {
        guard let root, let editor, let window = editor.window else { return }
        // Avoid reusing the old width's estimated scroll offset during
        // resize. Both callers reveal the source after the split settles.
        if editor.visibleRect.minY > 0 {
            if editor.lines.available { editor.textLayoutManager?.textViewportLayoutController.layoutViewport() }
            else { editor.scroll(.zero) }
        }
        let split = DocumentSplitView(frame: root.bounds)
        split.isVertical = true
        split.dividerStyle = .thin
        window.contentView = split
        split.addArrangedSubview(root)
        split.addArrangedSubview(pane)
        let original = window.frame
        updateMinimum(window)
        if !window.styleMask.contains(.fullScreen),
           original.width < window.minSize.width || original.height < window.minSize.height {
            // Use frame coordinates for both axes. setContentSize adds title-bar height.
            var frame = original
            frame.size.width = max(frame.width, window.minSize.width)
            frame.size.height = max(frame.height, window.minSize.height)
            frame.origin.y = original.maxY - frame.height
            if let screen = window.screen?.visibleFrame {
                frame.origin.x = max(screen.minX, min(frame.minX, screen.maxX - frame.width))
                frame.origin.y = max(screen.minY, min(frame.minY, screen.maxY - frame.height))
            }
            window.setFrame(frame, display: true)
            expandedFrame = (original, window.frame)
        }
        pane.startSplit(in: split, userFraction: fraction)
        window.makeFirstResponder(editor)
    }
    private func restoreEditor() {
        guard let root, let editor, let window = editor.window else { return }
        // Reattaching the scroll view can reset the clip origin even if
        // the selection stays unchanged. Save the text position first.
        let anchor = editor.reflowAnchor
        if anchor != nil, !editor.lines.available { editor.scroll(.zero) }
        root.removeFromSuperview()
        window.contentView = root
        updateMinimum(window)
        if let expandedFrame, window.frame == expandedFrame.split, !window.styleMask.contains(.fullScreen) {
            window.setFrame(expandedFrame.original, display: true)
        }
        expandedFrame = nil
        root.layoutSubtreeIfNeeded()
        if let anchor {
            resetEstimatedHeight(editor)
            editor.scrollRangeToVisible(anchor)
        }
        window.makeFirstResponder(editor)
    }
    // A width change can leave TextKit with a one-screen height estimate.
    // Lay out the new viewport before asking it to reveal a distant caret.
    private func resetEstimatedHeight(_ editor: LeafEditor) {
        if !editor.lines.available, let lm = editor.textLayoutManager, let store = lm.textContentManager {
            lm.invalidateLayout(for: store.documentRange)
            lm.textViewportLayoutController.layoutViewport()
        }
    }
    private func closePreview() {
        guard let preview else { return }
        manualSplit = preview.userFraction
        preview.cancel()
        self.preview = nil
        returnToReading = nil
        updateButtons()
        restoreEditor()
        editor?.updatePreviewLayout()
    }

    func toggleMarkdown(split: Bool) {
        guard let root, let editor, editor.mode.style == "md", let window = editor.window else { return }
        let closing = markdown?.split == split
        closeMarkdown()
        if closing { return }
        closePreview()
        let pane = MarkdownPreview(editor: editor, split: split)
        markdown = pane
        if split {
            showSplit(pane, fraction: markdownSplit)
            window.contentView?.layoutSubtreeIfNeeded()
            resetEstimatedHeight(editor)
            editor.revealSelection()
            // When only the vertical padding overflows, share the remaining
            // space between both ends so the first and last lines stay whole.
            let visible = editor.visibleRect
            let overflow = editor.frame.height - visible.height
            if editor.lines.available, overflow > 0, overflow <= editor.textContainerInset.height * 2 {
                editor.scroll(NSPoint(x: visible.minX, y: floor(overflow / 2)))
            }
        } else {
            editor.enclosingScrollView?.isHidden = true
            glass.isHidden = true
            pane.frame = root.bounds
            pane.autoresizingMask = [.width, .height]
            root.addSubview(pane)
            window.initialFirstResponder = pane.reader
            window.makeFirstResponder(pane.reader)
        }
        updateButtons()
        pane.needsLayout = true
    }

    private func closeMarkdown() {
        guard let markdown else { return }
        markdown.cancel()
        self.markdown = nil
        if markdown.split {
            markdownSplit = markdown.userFraction
            restoreEditor()
        } else {
            markdown.removeFromSuperview()
            editor?.enclosingScrollView?.isHidden = false
            glass.isHidden = isFocused
            editor?.window?.initialFirstResponder = editor
            editor?.window?.makeFirstResponder(editor)
            editor?.revealSelection()
        }
        updateButtons()
    }
    private var presentation: Int {
        if preview != nil { return 3 }
        if let markdown { return markdown.split ? 1 : 2 }
        return 0
    }
    private func updateButtons() {
        if modeGroup?.selectedIndex != presentation { modeGroup?.selectedIndex = presentation }
        diagramButton?.style = preview == nil ? .plain : .prominent
    }
    @objc private func choosePresentation(_ sender: NSToolbarItemGroup) {
        let segment = sender.selectedIndex
        guard segment != presentation else { return }
        // Finish AppKit's segment tracking (including AXPress) before
        // replacing the responder chain or adding a second text view.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.editor?.mode.style == "md",
                      segment == self.modeGroup?.selectedIndex, segment != self.presentation else { return }
                self.showPresentation(segment)
            }
        }
    }
    private func showPresentation(_ segment: Int) {
        switch segment {
        case 0: closeMarkdown(); closePreview()
        case 1: toggleMarkdown(split: true)
        case 2: toggleMarkdown(split: false)
        case 3: togglePreview()
        default: break
        }
    }

    func dismissMode() -> Bool {
        if isFocused { toggleFocus() }
        else if preview != nil { togglePreview() }
        else if markdown != nil { closeMarkdown() }
        else { return false }
        return true
    }

    func updatePosition(_ position: String, help: String, available: Bool) {
        if marker.title != position { marker.title = position }
        if marker.toolTip != help { marker.toolTip = help }
        if marker.isEnabled != available { marker.isEnabled = available }
    }
    private func updateMinimum(_ window: NSWindow) {
        let split = preview != nil || markdown?.split == true
        let frame = split ? NSSize(width: 720, height: 320) : NSSize(width: 460, height: 300)
        // Some toolbar configurations add their height to minSize. Read back
        // the effective minimum so focus and appearance changes use one frame.
        window.minSize = frame
        let extra = window.minSize.height - frame.height
        if extra > 0 { window.minSize = NSSize(width: frame.width, height: frame.height - extra) }
    }
    func toggleFocus() {
        guard let window = editor?.window else { return }
        isFocused.toggle()
        // Hiding the toolbar shrinks some windows by its height. At the
        // minimum size only the inverse resize succeeds, causing drift.
        let frame = window.frame
        window.toolbar?.isVisible = !isFocused
        updateMinimum(window)
        if window.frame != frame && !window.styleMask.contains(.fullScreen) {
            window.setFrame(frame, display: true)
        }
        glass.isHidden = isFocused || markdown?.split == false
        root?.additionalSafeAreaInsets = NSEdgeInsets(top: 0, left: 0, bottom: isFocused ? 0 : 68, right: 0)
        markdown?.updateControls()
        if let view = window.firstResponder as? NSView, !view.isHiddenOrHasHiddenAncestor,
           view.isDescendant(of: window.contentView ?? view) { return }
        window.makeFirstResponder(markdown?.split == false ? markdown?.reader : editor)
    }
    @objc private func chooseLanguage(_ sender: NSPopUpButton) {
        editor?.selectMode(sender.indexOfSelectedItem)
        editor?.window?.makeFirstResponder(editor)
    }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [outlineID, .flexibleSpace, modesID, .flexibleSpace, diagramID, findID]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let title: String, symbol: String
        let item: NSToolbarItem
        if id == diagramID {
            title = "图表预览 (⇧⌘V)"
            symbol = "point.3.connected.trianglepath.dotted"
            item = NSToolbarItem(itemIdentifier: id)
            item.target = editor
            item.action = #selector(LeafEditor.toggleDiagrams(_:))
            item.isHidden = editor?.mode.diagram == nil
            item.style = preview == nil ? .plain : .prominent
            if flag { diagramButton = item }
        } else if id == modesID {
            let labels = ["编辑", "并排预览", "阅读", "图表"]
            let symbols = ["pencil", "rectangle.split.2x1", "book", "point.3.connected.trianglepath.dotted"]
            let images = zip(symbols, labels).map { NSImage(systemSymbolName: $0, accessibilityDescription: $1)! }
            let group = NSToolbarItemGroup(itemIdentifier: id, images: images, selectionMode: .selectOne,
                                            labels: labels, target: self, action: #selector(choosePresentation(_:)))
            group.label = "Markdown 视图"
            group.paletteLabel = group.label
            group.selectedIndex = presentation
            group.isHidden = editor?.mode.style != "md"
            group.autovalidates = false
            let help = ["编辑源码", "并排预览 (⌥⌘P)", "阅读 (⇧⌘R)", "图表预览 (⇧⌘V)"]
            for (item, text) in zip(group.subitems, help) { item.toolTip = text }
            if flag { modeGroup = group }
            return group
        } else if id == findID {
            title = "查找"
            symbol = "magnifyingglass"
            item = NSToolbarItem(itemIdentifier: id)
            item.target = self
            item.action = #selector(find(_:))
        } else if id == outlineID {
            let drop = NSMenuToolbarItem(itemIdentifier: id)
            drop.menu = outlineMenu
            drop.showsIndicator = false
            title = "文档大纲"
            symbol = "list.bullet.indent"
            item = drop
        } else { return nil }
        item.label = title
        item.paletteLabel = title
        item.toolTip = title
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        item.isBordered = true
        item.autovalidates = false
        item.isEnabled = true
        return item
    }

    @objc private func find(_ sender: Any?) {
        guard let editor else { return }
        let view: NSTextView
        if let markdown, !markdown.split || editor.window?.firstResponder === markdown.reader { view = markdown.reader }
        else { view = editor }
        editor.window?.makeFirstResponder(view)
        let command = NSMenuItem(title: "查找", action: nil, keyEquivalent: "")
        command.tag = Int(NSTextFinder.Action.showFindInterface.rawValue)
        view.performTextFinderAction(command)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let editor else { return }
        menu.removeAllItems()
        // NSMenuToolbarItem reserves the first row for the pull-down button.
        menu.addItem(withTitle: menu.title, action: nil, keyEquivalent: "").isHidden = true
        guard let text = editor.textStorage?.mutableString else { return }
        let entries = Section.outline(text, mode: editor.mode, lines: editor.lines)
        if entries.isEmpty {
            let title = editor.lines.available ? "没有可跳转的标题或符号" : "大文件已暂停大纲索引"
            menu.addItem(withTitle: title, action: nil, keyEquivalent: "").isEnabled = false
        }
        let caret = markdown.flatMap { $0.split ? nil : $0.readingOffset } ?? editor.selectedRange().location
        let current = entries.lastIndex { $0.offset <= caret }
        for (i, entry) in entries.enumerated() {
            let item = menu.addItem(withTitle: entry.title, action: #selector(go(_:)), keyEquivalent: "")
            item.tag = entry.offset
            item.target = self
            item.indentationLevel = entry.depth
            item.state = current == i ? .on : .off
        }
    }
    @objc private func go(_ item: NSMenuItem) {
        if let markdown, !markdown.split { markdown.go(to: item.tag) }
        else { editor?.moveToOffset(item.tag) }
    }
}

private final class PositionField: NSTextField {
    weak var confirm: NSButton?
    var maximum = 1
    var position: Int? {
        guard let n = Int(stringValue.trimmingCharacters(in: .whitespaces)), (1...maximum).contains(n) else { return nil }
        return n
    }
    override func textDidChange(_ notification: Notification) {
        super.textDidChange(notification)
        confirm?.isEnabled = position != nil
    }
}

extension NSWindow {
    func askForPosition(_ title: String, label: String, current: Int, maximum: Int, go: @escaping (Int) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "输入 1 到 \(maximum) 之间的\(label)。"
        let field = PositionField(frame: NSRect(x: 0, y: 0, width: 230, height: 26))
        field.setAccessibilityLabel(label)
        field.maximum = maximum
        field.stringValue = String(current)
        field.confirm = alert.addButton(withTitle: "前往")
        alert.addButton(withTitle: "取消")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: self) { result in
            if result == .alertFirstButtonReturn, let position = field.position { go(position) }
        }
    }
}
