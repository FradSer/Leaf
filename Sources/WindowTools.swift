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
    private weak var scroll: LeafScroll?
    private let format = NSPopUpButton(frame: .zero, pullsDown: false)
    private let marker = NSButton(title: "1 : 1", target: nil, action: nil)
    private let outlineMenu = NSMenu(title: String(localized: "Document Outline"))
    private let outlineID = NSToolbarItem.Identifier("Leaf.Sections")
    private let findID = NSToolbarItem.Identifier("Leaf.Find")
    private let diagramID = NSToolbarItem.Identifier("Leaf.Diagrams")
    private let modesID = NSToolbarItem.Identifier("Leaf.Markdown")
    private let focusID = NSToolbarItem.Identifier("Leaf.Focus")
    private let jumpID = NSToolbarItem.Identifier("Leaf.GoToLine")
    private weak var modeGroup: NSToolbarItemGroup?
    private var returnToReading: Bool?
    private weak var diagramButton: NSToolbarItem?
    private(set) var preview: DiagramPreview?
    private(set) var markdown: MarkdownPreview?
    private var manualSplit: CGFloat?
    private var markdownSplit: CGFloat?
    private var expandedFrame: (original: NSRect, split: NSRect)?
    private var focusToolbar: NSToolbar?
    var isFocused: Bool { focusToolbar != nil }

    func install(_ editor: LeafEditor, window: NSWindow, root: NSView, scroll: LeafScroll) {
        self.editor = editor
        self.root = root
        self.scroll = scroll
        outlineMenu.delegate = self
        // Captures and benchmarks must not read or rewrite the user's toolbar.
        let standalone = editor.previewInk != nil || Benchmark.input != nil
        let toolbar = NSToolbar(identifier: standalone ? "Leaf.SampleToolbar" : "Leaf.Toolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = !standalone
        window.toolbarStyle = .unifiedCompact
        window.toolbar = toolbar
        updateMinimum(window)
        format.addItems(withTitles: Mode.all.map { $0.name })
        format.action = #selector(chooseLanguage(_:))
        format.target = self
        format.isBordered = false
        format.controlSize = .small
        format.font = .systemFont(ofSize: 13, weight: .medium)
        format.setAccessibilityLabel(String(localized: "File Mode"))
        format.toolTip = String(localized: "Change the file mode without renaming the file")
        marker.isBordered = false
        marker.contentTintColor = .labelColor
        marker.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        marker.target = editor
        marker.action = #selector(LeafEditor.jumpToLine(_:))
        marker.setAccessibilityLabel(String(localized: "Go to Line"))
        updatePositionHelp(bom: editor.hasBOM, newline: editor.lineBreak)
        marker.setButtonType(.momentaryChange)
        let divider = NSBox()
        divider.boxType = .separator
        let row = NSStackView(views: [format, divider, marker])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 14)
        NSLayoutConstraint.activate([
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.heightAnchor.constraint(equalToConstant: 14),
            marker.widthAnchor.constraint(greaterThanOrEqualToConstant: 48)
        ])
        scroll.installControls(row, in: root)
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
            if !editor.lines.isLarge { editor.textLayoutManager?.textViewportLayoutController.layoutViewport() }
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
        if anchor != nil, editor.lines.isLarge { editor.scroll(.zero) }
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
        if editor.lines.isLarge, let lm = editor.textLayoutManager, let store = lm.textContentManager {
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
            if !editor.lines.isLarge, overflow > 0, overflow <= editor.textContainerInset.height * 2 {
                editor.scroll(NSPoint(x: visible.minX, y: floor(overflow / 2)))
            }
        } else {
            scroll?.isHidden = true
            scroll?.showControls(false)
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
            scroll?.isHidden = false
            scroll?.showControls(!isFocused)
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

    func updatePosition(_ position: String) {
        if marker.title != position { marker.title = position }
    }
    func updatePositionHelp(bom: Bool, newline: String) {
        let ending = newline == "\r\n" ? "CRLF" : (newline == "\r" ? "CR" : "LF")
        let encoding = bom ? "UTF-8 BOM" : "UTF-8"
        let hint = String(localized: "Line and UTF-16 column. Click to go to a line.")
        marker.toolTip = "\(encoding) · \(ending)\n\(hint)"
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
        // Focus is temporary and local. Changing isVisible would be saved
        // as the user's Show/Hide Toolbar choice across launches.
        let frame = window.frame
        if let focusToolbar {
            window.toolbar = focusToolbar
            self.focusToolbar = nil
        } else {
            focusToolbar = window.toolbar
            window.toolbar = nil
        }
        updateMinimum(window)
        if window.frame != frame && !window.styleMask.contains(.fullScreen) {
            window.setFrame(frame, display: true)
        }
        scroll?.showControls(!isFocused && markdown?.split != false)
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
        // A document has either a Markdown view switcher or a diagram toggle.
        // Keep Outline and Find adjacent so AppKit shares their glass.
        [.flexibleSpace, modesID, diagramID, .space, outlineID, findID]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [modesID, diagramID, outlineID, findID, jumpID, focusID, .space, .flexibleSpace]
    }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id == modesID {
            let labels = [String(localized: "Edit"), String(localized: "Side by Side"),
                          String(localized: "Read"), String(localized: "Diagram")]
            let symbols = ["pencil", "rectangle.split.2x1", "book", "point.3.connected.trianglepath.dotted"]
            let images = zip(symbols, labels).map { NSImage(systemSymbolName: $0, accessibilityDescription: $1)! }
            let group = NSToolbarItemGroup(itemIdentifier: id, images: images, selectionMode: .selectOne,
                                            labels: labels, target: self, action: #selector(choosePresentation(_:)))
            group.label = String(localized: "Markdown View")
            group.paletteLabel = group.label
            group.toolTip = String(localized: "Switch Markdown views")
            group.selectedIndex = presentation
            group.isHidden = editor?.mode.style != "md"
            group.autovalidates = false
            let help = [String(localized: "Edit Source"), String(localized: "Side by Side (⌥⌘P)"),
                        String(localized: "Read (⇧⌘R)"), String(localized: "Diagram Preview (⇧⌘V)")]
            for (item, text) in zip(group.subitems, help) { item.toolTip = text }
            if flag { modeGroup = group }
            return group
        }
        let item: NSToolbarItem
        let title: String, symbol: String, shortcut: String
        if id == outlineID {
            let drop = NSMenuToolbarItem(itemIdentifier: id)
            drop.menu = outlineMenu
            drop.showsIndicator = false
            item = drop
            (title, symbol, shortcut) = (String(localized: "Document Outline"), "list.bullet.indent", "")
        } else {
            item = NSToolbarItem(itemIdentifier: id)
            item.target = editor
            switch id {
            case diagramID:
                (title, symbol, shortcut) = (String(localized: "Diagram Preview"), "point.3.connected.trianglepath.dotted", "⇧⌘V")
                item.action = #selector(LeafEditor.toggleDiagrams(_:))
                item.isHidden = editor?.mode.diagram == nil
                item.style = preview == nil ? .plain : .prominent
                if flag { diagramButton = item }
            case focusID:
                (title, symbol, shortcut) = (String(localized: "Focus Mode"), "viewfinder", "⇧⌘D")
                item.action = #selector(LeafEditor.toggleFocusView(_:))
            case jumpID:
                (title, symbol, shortcut) = (String(localized: "Go to Line"), "number", "⌘L")
                item.action = #selector(LeafEditor.jumpToLine(_:))
            case findID:
                (title, symbol, shortcut) = (String(localized: "Find"), "magnifyingglass", "⌘F")
                item.target = self
                item.action = #selector(find(_:))
            default: return nil
            }
        }
        item.label = title
        item.paletteLabel = title
        item.toolTip = shortcut.isEmpty ? title : "\(title) (\(shortcut))"
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        item.isBordered = true
        item.autovalidates = id == jumpID
        item.isEnabled = true
        return item
    }

    @objc private func find(_ sender: Any?) {
        guard let editor else { return }
        let view: NSTextView
        if let markdown, !markdown.split || editor.window?.firstResponder === markdown.reader { view = markdown.reader }
        else { view = editor }
        editor.window?.makeFirstResponder(view)
        let command = NSMenuItem(title: String(localized: "Find"), action: nil, keyEquivalent: "")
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
            let title = String(localized: "No headings or symbols")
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
    func askForPosition(_ title: String.LocalizationValue, label: String.LocalizationValue,
                        current: Int, maximum: Int, go: @escaping (Int) -> Void) {
        let alert = NSAlert()
        alert.messageText = String(localized: title)
        alert.informativeText = String(localized: "Enter a number from 1 to \(maximum).")
        let field = PositionField(frame: NSRect(x: 0, y: 0, width: 230, height: 26))
        field.setAccessibilityLabel(String(localized: label))
        field.maximum = maximum
        field.stringValue = String(current)
        field.confirm = alert.addButton(withTitle: String(localized: "Go"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: self) { result in
            if result == .alertFirstButtonReturn, let position = field.position { go(position) }
        }
    }
}
