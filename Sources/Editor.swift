import AppKit

extension NSTextView {
    func lineY(at index: Int) -> CGFloat? {
        guard let window else { return nil }
        let rect = firstRect(forCharacterRange: NSRange(location: index, length: 0), actualRange: nil)
        return rect.height > 0 ? convert(window.convertFromScreen(rect), from: nil).minY : nil
    }

    func place(_ index: Int, inset: CGFloat?) {
        guard index > 0 else { scroll(.zero); return }
        scrollRangeToVisible(NSRange(location: index, length: 0))
        guard let inset else { return }
        textLayoutManager?.textViewportLayoutController.layoutViewport()
        if let y = lineY(at: index) { scroll(NSPoint(x: visibleRect.minX, y: max(0, y - inset))) }
    }
}

final class LeafScroll: NSScrollView {
    private let glass = NSGlassEffectView()
    private let glassHeight: CGFloat = 38
    private let bottomMargin: CGFloat = 18
    private(set) var endPadding: CGFloat = 0

    func installControls(_ row: NSStackView, in pane: NSView) {
        glass.style = .clear
        #if compiler(>=6.4)
        if #available(macOS 27, *) { glass.effectIsInteractive = true }
        #endif
        glass.cornerRadius = glassHeight / 2
        glass.contentView = row
        glass.translatesAutoresizingMaskIntoConstraints = false
        pane.addSubview(glass, positioned: .above, relativeTo: self)
        NSLayoutConstraint.activate([
            glass.heightAnchor.constraint(equalToConstant: glassHeight),
            glass.trailingAnchor.constraint(equalTo: pane.trailingAnchor, constant: -22),
            glass.bottomAnchor.constraint(equalTo: pane.bottomAnchor, constant: -bottomMargin)
        ])
        showControls(true)
    }

    func showControls(_ visible: Bool) {
        let bottom = visible ? glassHeight + bottomMargin + 12 : 0
        guard bottom != endPadding else { return }
        glass.isHidden = !visible
        endPadding = bottom
        tile()
    }

    override func tile() {
        super.tile()
        // A scroll-view inset clips the first paint behind the glass. Give
        // only the clip view extra travel, preserving AppKit's ruler inset.
        if contentView.contentInsets.bottom < endPadding {
            contentView.contentInsets.bottom = endPadding
        }
    }

    var minimumTextHeight: CGFloat { max(1, contentSize.height - contentView.contentInsets.bottom - 1) }

    override var backgroundColor: NSColor {
        didSet { glass.tintColor = backgroundColor.withAlphaComponent(0.45) }
    }

    // AppKit can advance to the other pane before the find bar closes.
    // Keep the searched pane active without taking focus from other controls.
    override var isFindBarVisible: Bool {
        didSet {
            guard oldValue, !isFindBarVisible else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let window, !isHiddenOrHasHiddenAncestor, !isFindBarVisible,
                      let documentView, window.firstResponder !== documentView else { return }
                if let current = window.firstResponder as? NSView, !current.isHiddenOrHasHiddenAncestor,
                   !(current is LeafEditor || current is ReadingText) { return }
                window.makeFirstResponder(documentView)
            }
        }
    }
    // A wheel without gesture phases does not send didEndLiveScroll.
    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        if event.phase.isEmpty, event.momentumPhase.isEmpty {
            (documentView as? LeafEditor)?.markdownPreview?.wheelScrolled()
        }
    }
}

final class LeafEditor: NSTextView, NSToolbarItemValidation {
    private let tools = WindowTools()
    private let documentStorage = LeafStorage()
    private let paragraphs = MarkdownParagraphs()
    private var lexer: Lexer?
    private var hasLongLines = false
    private var initialText: NSString?
    private var manuallyUnwrapped = false
    private var zoomDelta: CGFloat = 0
    private(set) var readingDelta: CGFloat = 0
    var markdownPreview: MarkdownPreview? { tools.markdown }
    var isInFocusMode: Bool { tools.isFocused }
    private(set) var mode = Mode.all[0]
    private(set) var wraps = true
    private(set) var showsNumbers = false
    private(set) var lines = LineMap()
    private(set) var previewInk: Int?
    private var ready = false
    private var ruler: LineNumbers?
    var lineBreak = "\n"
    var hasBOM = false
    private var appliedInk: Ink?
    private(set) var mono = Theme.current.mono
    private var deferredInk: Theme?
    var ink: Ink { appliedInk ?? Ink.all[0] }
    private var caretLine = 0

    // A single, top-aligned container always starts at its inset. Asking
    // AppKit to infer this origin can force layout of every line on resize.
    override var textContainerOrigin: NSPoint {
        NSPoint(x: textContainerInset.width, y: textContainerInset.height)
    }

    func install(in window: NSWindow, root: NSView, scroll: LeafScroll, modeID: Int, preview: Int?) {
        previewInk = preview
        if let layout = textLayoutManager {
            layout.replace(documentStorage)
            let navigation = LeafNavigation(dataSource: layout)
            navigation.storage = documentStorage
            layout.textSelectionNavigation = navigation
        }
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        usesFindBar = true
        isIncrementalSearchingEnabled = true
        usesAdaptiveColorMappingForDarkAppearance = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isVerticallyResizable = true
        maxSize = NSSize(width: 10_000_000, height: CGFloat.greatestFiniteMagnitude)
        frame = NSRect(origin: .zero, size: scroll.contentSize)
        scroll.documentView = self
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.contentView.postsFrameChangedNotifications = true
        tools.install(self, window: window, root: root, scroll: scroll)
        documentStorage.colorSlice = { [weak self] text, range in
            self?.colorSlice(text, range) ?? text
        }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(viewChanged(_:)), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        center.addObserver(self, selector: #selector(resized(_:)), name: NSView.frameDidChangeNotification, object: scroll.contentView)
        center.addObserver(self, selector: #selector(themeChanged(_:)), name: .leafTheme, object: nil)
        center.addObserver(self, selector: #selector(selectionChanged(_:)), name: NSTextView.didChangeSelectionNotification, object: self)
        for name: Notification.Name in [.NSUndoManagerWillUndoChange, .NSUndoManagerWillRedoChange] {
            center.addObserver(self, selector: #selector(willReplayEdits(_:)), name: name, object: nil)
        }
        observeStorage()
        textLayoutManager?.renderingAttributesValidator = { [weak self] layout, fragment in
            self?.tint(layout, fragment: fragment)
        }
        ready = true
        selectMode(modeID)
        applyInk()
        updatePosition()
    }

    private func observeStorage() {
        guard let textStorage else { return }
        // Read the character edit before attribute fixing can expand it to a whole paragraph.
        NotificationCenter.default.addObserver(self, selector: #selector(storageChanged(_:)),
            name: NSTextStorage.willProcessEditingNotification, object: textStorage)
    }

    // Asking TextKit for hit testing while the storage is editing can force
    // it to enumerate a half-updated paragraph. Measure before undo begins.
    private var historyAnchor: (index: Int, inset: CGFloat?)?
    @objc private func willReplayEdits(_ note: Notification) {
        guard hasLongLines, wraps, let manager = note.object as? UndoManager, manager === undoManager else { return }
        historyAnchor = visibleAnchor
    }

    @objc private func storageChanged(_ note: Notification) {
        guard let store = note.object as? NSTextStorage, store.editedMask.contains(.editedCharacters) else { return }
        diagramAnchor = nil
        // Before TextKit adjusts the selection, translate the visible position
        // through an undo above the viewport. A group can contain several edits.
        let delta = store.changeInLength
        if hasLongLines, wraps, let undoManager, undoManager.isUndoing || undoManager.isRedoing,
           store.editedRange.location != NSNotFound, NSMaxRange(store.editedRange) - delta < documentStorage.viewportStart {
            if layoutAnchor == nil { layoutAnchor = historyAnchor }
            layoutAnchor?.index += delta
        } else {
            layoutAnchor = nil
        }
        let wasLarge = lines.isLarge
        let previousCount = lines.count
        documentStorage.layoutLines = nil
        let source = initialText?.length == store.length ? initialText : nil
        lines.edit(source ?? store.mutableString, range: store.editedRange, delta: delta)
        if previousCount != lines.count, lexer != nil {
            pendingSplit = store.editedRange
        }
        if hasLongLines || lines.count == 1 {
            documentStorage.layoutLines = lines
        }
        tools.preview?.refresh(afterEdit: true)
        tools.markdown?.refresh(delay: store.length < 4_096 ? 60 : 110, follow: true)
        if lines.isLarge != wasLarge ||
            (showsNumbers && lines.count != previousCount && String(lines.count).count != String(previousCount).count) {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isIncrementalSearchingEnabled = !self.lines.isLarge
                self.syncLineNumbers()
            }
        }
        if wraps || lines.count != previousCount { ruler?.needsDisplay = true }
    }
    func replaceContents(with source: Source) {
        if source.usePages != (textStorage is PagedStorage) {
            setSelectedRange(NSRange(location: 0, length: 0))
            NotificationCenter.default.removeObserver(self, name: NSTextStorage.willProcessEditingNotification, object: textStorage)
            documentStorage.textStorage = source.usePages ? PagedStorage() : NSTextStorage()
            lines = LineMap()
            observeStorage()
        }
        lineBreak = source.newline
        hasBOM = source.bom
        hasLongLines = source.hasLongLines
        if hasLongLines && !wraps { wrap(true) }
        (textStorage as? PagedStorage)?.useLargePages = hasLongLines
        // Read contiguous ASCII during the initial replacement. Expanding
        // separate NSString pages back to UTF-16 is slower on a large log.
        if source.usePages && source.isASCII { initialText = source.text as NSString }
        string = source.text
        initialText = nil
        pendingSplit = nil
        if let store = textStorage, lines.length != store.length {
            lines = LineMap()
            lines.edit(store.mutableString, range: NSRange(location: 0, length: store.length), delta: store.length)
        }
        isIncrementalSearchingEnabled = !lines.isLarge
        setSelectedRange(NSRange(location: 0, length: 0))
        updatePosition()
        syncLineNumbers()
    }
    @objc private func selectionChanged(_ note: Notification) {
        if ready {
            updatePosition()
            tools.preview?.followCaret()
            tools.markdown?.followCaret()
        }
    }
    private func updatePosition() {
        let i = min(selectedRange().location, lines.length)
        let ending = lineBreak == "\r\n" ? "CRLF" : (lineBreak == "\r" ? "CR" : "LF")
        let encoding = hasBOM ? "UTF-8 BOM" : "UTF-8"
        let n = lines.line(at: i)
        if n != caretLine {
            caretLine = n
            ruler?.needsDisplay = true
        }
        let location = "\(n + 1) : \(i - lines.start(n) + 1)"
        tools.updatePosition(location, help: "\(encoding) · \(ending)\n行号与 UTF-16 列号，点按跳转")
    }
    @objc private func themeChanged(_ note: Notification) {
        // Initial capture palettes give way to the user's first explicit choice.
        if previewInk != nil { setPreviewTheme(nil) }
        else { applyInk() }
    }
    private var painted: NSRange?
    private var pendingSplit: NSRange?
    private var wideViewport: NSRect?
    private var diagramAnchor: (range: NSRange, y: CGFloat)?
    private var layoutAnchor: (index: Int, inset: CGFloat?)?

    private var visibleAnchor: (index: Int, inset: CGFloat?)? {
        guard let anchor = reflowAnchor else { return nil }
        let rect = visibleRect
        if anchor.location == selectedRange().location {
            return (anchor.location, lineY(at: anchor.location).map { $0 - rect.minY })
        }
        // Centering the first visible slice would drift up a screen every time.
        let index = characterIndexForInsertion(at: NSPoint(x: rect.midX, y: rect.midY))
        return index == NSNotFound ? nil : (index, rect.height / 2)
    }

    override func layout() {
        // Rebuild the height estimate before revealing the anchor. Starting at
        // the old Y offset can force a walk through every slice of a long line.
        if let anchor = layoutAnchor {
            layoutAnchor = nil
            if (0...lines.length).contains(anchor.index) {
                scrollToLeadingEdge(at: 0)
                textLayoutManager?.textViewportLayoutController.layoutViewport()
                place(anchor.index, inset: anchor.inset)
                if wraps { scrollToLeadingEdge(at: visibleRect.minY) }
            }
        }
        super.layout()
        // The clip view can scroll before TextKit installs the new viewport.
        if painted != nil || wideViewport != nil { paintViewport() }
    }

    @objc private func viewChanged(_ note: Notification) {
        ruler?.needsDisplay = true
        if wideViewport != nil { needsLayout = true }
    }
    @objc private func resized(_ note: Notification) {
        guard ready else { return }
        fitPage()
        viewChanged(note)
        if !inLiveResize { finishReflow() }
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        finishReflow()
    }

    private func finishReflow() {
        guard wraps else { return }
        // The clip frame notification can precede TextKit's new viewport.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.inLiveResize else { return }
            self.needsLayout = true
            guard let anchor = self.diagramAnchor, self.tools.preview != nil,
                  !self.hasMarkedText(), self.selectedRange() == anchor.range,
                  abs(self.visibleRect.minY - anchor.y) < 1 else { return }
            self.layoutSubtreeIfNeeded()
            self.scrollRangeToVisible(anchor.range)
            self.alignDiagram(anchor.range)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if ready { applyInk() }
    }
    func setPreviewTheme(_ index: Int?) {
        previewInk = index
        window?.appearance = index.flatMap { Ink.all[$0].appearance }
        applyInk()
    }
    func applyInk(_ theme: Theme = .current) {
        if hasMarkedText() { deferredInk = theme; return }
        deferredInk = nil
        let palette = previewInk.map { Ink.all[$0] } ?? theme.ink(for: effectiveAppearance)
        let fontChanged = mono != theme.mono
        if fontChanged {
            mono = theme.mono
            if !prose { reflowFont() }
            else if showsNumbers { syncLineNumbers() }
        }
        guard palette.name != appliedInk?.name else {
            if fontChanged { tools.markdown?.recolor() }
            return
        }
        appliedInk = palette
        let colors = palette.colors
        window?.backgroundColor = colors[0]
        backgroundColor = colors[0]
        enclosingScrollView?.backgroundColor = colors[0]
        // Setting NSTextView.textColor rewrites the whole attributed string
        // and invalidates geometry. Only set the initial empty-view default.
        if textStorage?.length == 0 { textColor = colors[1] }
        tools.preview?.recolor()
        tools.markdown?.recolor()
        ruler?.needsDisplay = true
        selectedTextAttributes = [.backgroundColor: colors[2], .foregroundColor: colors[1]]
        insertionPointColor = colors[3]
        invalidateTint(recoloring: true)
    }
    func selectMode(_ index: Int) {
        guard Mode.all.indices.contains(index) else { return }
        paragraphs.reset()
        mode = Mode.all[index]
        documentStorage.wrapsJSON = mode.style == "json"
        documentStorage.delegate = mode.style == "md" ? paragraphs : (mode.writing ? nil : documentStorage)
        tools.setMode(index)
        lexer = Lexer(mode)
        manuallyUnwrapped = false
        showsNumbers = !mode.writing
        applyFont()
        syncLineNumbers()
        wrap(mode.writing || hasLongLines)
        invalidateTint()
    }
    private var prose: Bool { mode.writing && tools.preview == nil }

    func updatePreviewLayout() {
        diagramAnchor = nil
        let anchor = reflowAnchor
        if mode.style == "md" {
            applyFont()
            if showsNumbers { syncLineNumbers() }
            invalidateTint()
        }
        fitPage()
        if let anchor { scrollRangeToVisible(anchor) }
    }
    // A font change invalidates the old height estimate. Preserve a visible
    // insertion point or the current paragraph if the user scrolled away.
    var reflowAnchor: NSRange? {
        guard visibleRect.minY > 0, !hasMarkedText(), let lm = textLayoutManager,
              let content = lm.textContentManager else { return nil }
        var position = selectedRange().location
        if let viewport = lm.textViewportLayoutController.viewportRange, !viewport.isEmpty {
            let start = content.offset(from: content.documentRange.location, to: viewport.location)
            let end = content.offset(from: content.documentRange.location, to: viewport.endLocation)
            if position < start || position > end { position = start }
        }
        guard position >= 0, position <= lines.length else { return nil }
        return NSRange(location: position, length: 0)
    }
    private func applyFont() {
        let size = max(10, min(40, (prose ? 18 : 16) + zoomDelta))
        font = prose ? .systemFont(ofSize: size) : mono.font(size: size)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = prose ? 7 : 4
        if defaultParagraphStyle?.lineSpacing != paragraph.lineSpacing, let textStorage, textStorage.length > 0 {
            textStorage.addAttribute(.paragraphStyle, value: paragraph,
                                     range: NSRange(location: 0, length: textStorage.length))
        }
        defaultParagraphStyle = paragraph
        var attributes = typingAttributes
        attributes[.paragraphStyle] = paragraph
        typingAttributes = attributes
    }
    @objc func scaleText(_ sender: NSMenuItem) {
        if let preview = tools.markdown {
            readingDelta = sender.tag == 0 ? 0 : max(-4, min(16, readingDelta + CGFloat(sender.tag)))
            preview.updateControls()
            preview.refresh()
            if !preview.split { return }
        }
        zoomDelta = sender.tag == 0 ? 0 : max(-4, min(22, zoomDelta + CGFloat(sender.tag)))
        reflowFont()
    }
    private func reflowFont() {
        let anchor = reflowAnchor
        applyFont()
        syncLineNumbers()
        if let anchor { scrollRangeToVisible(anchor) }
    }
    @discardableResult func dismissPreview() -> Bool { tools.dismissMode() }
    override func cancelOperation(_ sender: Any?) {
        if hasMarkedText() { super.cancelOperation(sender) }
        else if enclosingScrollView?.isFindBarVisible == true { enclosingScrollView?.isFindBarVisible = false }
        else if !dismissPreview() { super.cancelOperation(sender) }
    }
    @objc func toggleFocusView(_ sender: Any?) { tools.toggleFocus() }
    func cancelPreview() {
        tools.preview?.cancel()
        tools.markdown?.cancel()
    }
    @objc func toggleMarkdown(_ sender: Any?) { tools.toggleMarkdown(split: true) }
    @objc func toggleReading(_ sender: Any?) { tools.toggleMarkdown(split: false) }
    @objc func toggleDiagrams(_ sender: Any?) { tools.togglePreview() }
    func openDiagram(at offset: Int) { tools.togglePreview(at: offset) }
    private var canJumpToLine: Bool { tools.markdown?.split != false }
    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        item.action != #selector(jumpToLine(_:)) || canJumpToLine
    }
    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(toggleReading(_:)), #selector(toggleMarkdown(_:)):
            let split = menuItem.action == #selector(toggleMarkdown(_:))
            menuItem.state = tools.markdown?.split == split ? .on : .off
            return mode.style == "md"
        case #selector(toggleDiagrams(_:)):
            menuItem.state = tools.preview == nil ? .off : .on
            return mode.supportsDiagrams
        case #selector(toggleFocusView(_:)):
            menuItem.state = tools.isFocused ? .on : .off
            return true
        case #selector(toggleWrap(_:)):
            menuItem.state = wraps ? .on : .off
            return true
        case #selector(toggleNumbers(_:)):
            menuItem.state = showsNumbers ? .on : .off
            return true
        case #selector(jumpToLine(_:)): return canJumpToLine
        case #selector(markup(_:)): return isEditable && mode.style == "md" && !hasMarkedText()
        default: return super.validateMenuItem(menuItem)
        }
    }
    @objc func toggleNumbers(_ sender: Any?) {
        showsNumbers.toggle()
        syncLineNumbers()
        needsDisplay = true
    }
    @objc func toggleWrap(_ sender: Any?) {
        manuallyUnwrapped = wraps
        wrap(!wraps)
    }

    // Switch before TextKit sizes an unwrapped pasted line. The two surviving
    // ends matter too, e.g. when Backspace removes the only newline.
    override func shouldChangeText(inRanges ranges: [NSValue], replacementStrings strings: [String]?) -> Bool {
        guard super.shouldChangeText(inRanges: ranges, replacementStrings: strings) else { return false }
        if !hasLongLines, let strings {
            for (range, string) in zip(ranges, strings) where createsLongLine(range.rangeValue, string) {
                hasLongLines = true
                if !wraps && !manuallyUnwrapped { wrap(true) }
                break
            }
        }
        return true
    }

    private func createsLongLine(_ range: NSRange, _ replacement: String) -> Bool {
        let limit = LeafStorage.threshold
        let bytes = replacement.utf8
        // Each UTF-16 unit can encode at most three UTF-8 bytes.
        guard 3 * (lines.length - range.length) + bytes.count > limit,
              let text = textStorage?.mutableString else { return false }
        let end = NSMaxRange(range)
        let left = lines.start(lines.line(at: range.location))
        var right = lines.end(lines.line(at: end))
        if right > end, right < lines.length, text.character(at: right - 1) == 13 { right -= 1 }
        guard (range.location - left + right - end) * 3 + bytes.count > limit else { return false }
        func byteCount(_ start: Int, _ stop: Int) -> Int {
            guard stop > start else { return 0 }
            return text.substring(with: NSRange(location: start, length: stop - start)).utf8.count
        }
        var length = byteCount(left, range.location)
        for byte in bytes {
            length = byte == 13 || byte == 10 ? 0 : length + 1
            if length > limit { return true }
        }
        return length + byteCount(end, right) > limit
    }
    private func wrap(_ flag: Bool) {
        guard let scroll = enclosingScrollView, let container = textContainer else { return }
        wraps = flag
        scroll.hasHorizontalScroller = !flag
        isHorizontallyResizable = !flag
        autoresizingMask = flag ? [.width] : []
        // The clip view includes the ruler in its width. Size the container
        // explicitly so wrapped lines always end before the window edge.
        container.widthTracksTextView = false
        fitPage()
        documentStorage.segmentsEnabled = flag
        if flag { scrollToLeadingEdge(at: scroll.contentView.bounds.minY) }
        needsDisplay = true
    }

    // The vertical ruler is an inset of the clip view. Zero can place the
    // first few columns under it when a split narrows an unwrapped line.
    private func scrollToLeadingEdge(at y: CGFloat) {
        guard let clip = enclosingScrollView?.contentView else { return }
        scroll(NSPoint(x: -clip.contentInsets.left, y: y))
    }
    private func fitPage() {
        guard let scroll = enclosingScrollView as? LeafScroll, let container = textContainer else { return }
        var size = scroll.contentSize
        if wraps && scroll.rulersVisible { size.width -= ruler?.ruleThickness ?? 0 }
        guard size.width > 0 else { return }
        let measure = min(820, max(520, (font?.pointSize ?? 18) * 36))
        let proseInset = max(24, (size.width - measure) / 2)
        let margin = prose && wraps ? proseInset : (scroll.rulersVisible ? 12 : 22)
        let inset = NSSize(width: margin, height: prose ? 30 : 22)
        if textContainerInset != inset { textContainerInset = inset }
        let minimum = NSSize(width: size.width, height: scroll.minimumTextHeight)
        if minSize != minimum { minSize = minimum }
        if (wraps && frame.width != size.width) || frame.width < size.width || frame.height < minimum.height {
            setFrameSize(NSSize(width: wraps ? size.width : max(size.width, frame.width),
                                height: max(minimum.height, frame.height)))
        }
        let width = wraps ? max(1, size.width - margin * 2) : 10_000_000
        // AppKit can supply the right width with a finite initial height.
        // Seeking past that height would force layout from the start.
        if abs(container.size.width - width) > 0.5 || container.size.height != .greatestFiniteMagnitude {
            container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        }
    }

    private func syncLineNumbers() {
        guard let scroll = enclosingScrollView else { return }
        let visible = showsNumbers
        if visible {
            if ruler == nil {
                let numbers = LineNumbers(scrollView: scroll, orientation: .verticalRuler)
                numbers.clipsToBounds = true
                numbers.reservedThicknessForMarkers = 0
                numbers.clientView = self
                scroll.hasHorizontalRuler = false
                scroll.verticalRulerView = numbers
                scroll.hasVerticalRuler = true
                ruler = numbers
            }
            ruler?.configure(font: mono, size: min(18, max(11, (font?.pointSize ?? 16) - 3)),
                             digits: String(lines.count).count)
        }
        if scroll.rulersVisible != visible { scroll.rulersVisible = visible }
        fitPage()
        tools.preview?.sourceMetricsChanged()
    }

    func moveToOffset(_ offset: Int, alignTop: Bool = false) {
        guard offset >= 0, offset <= (textStorage?.length ?? 0) else { return }
        layoutAnchor = nil
        let target = NSRange(location: offset, length: 0)
        window?.makeFirstResponder(self)
        setSelectedRange(target)
        revealSelection()
        if alignTop { alignDiagram(target) }
    }

    override func scrollRangeToVisible(_ range: NSRange) {
        super.scrollRangeToVisible(range)
        // TextKit can consider the insertion point visible under the controls.
        // Use the selected segment's geometry without walking the document.
        guard range.length == 0, range.location > 0, range == selectedRange(),
              let scroll = enclosingScrollView as? LeafScroll, scroll.endPadding > 0,
              let layout = textLayoutManager,
              let target = layout.textSelections.first?.textRanges.first else { return }
        var caret = NSRect.zero
        layout.enumerateTextSegments(in: target, type: .standard, options: .rangeNotRequired) { _, rect, _, _ in
            caret = rect
            return false
        }
        caret.origin.y += textContainerOrigin.y
        guard caret.height > 0, caret.maxY > visibleRect.maxY - scroll.endPadding else { return }
        caret.origin.x += textContainerOrigin.x
        if caret.maxY > bounds.maxY { layout.textViewportLayoutController.layoutViewport() }
        scrollToVisible(caret)
    }

    func revealSelection() {
        let target = selectedRange()
        if target.location == 0, target.length == 0 {
            // A theme change can invalidate the old height estimate. Returning
            // to the beginning needs no layout search through that estimate.
            scrollToLeadingEdge(at: 0)
            needsLayout = true
            return
        }
        scrollRangeToVisible(target)
        if !wraps, target.length == 0, lines.start(lines.line(at: target.location)) == target.location {
            scrollToLeadingEdge(at: visibleRect.minY)
        }
    }

    private func alignDiagram(_ target: NSRange) {
        guard let window, let layout = textLayoutManager else { return }
        defer { diagramAnchor = (target, visibleRect.minY) }
        var rect = firstRect(forCharacterRange: target, actualRange: nil)
        if rect.height == 0 {
            layout.textViewportLayoutController.layoutViewport()
            rect = firstRect(forCharacterRange: target, actualRange: nil)
        }
        guard rect.height > 0 else { return }
        let y = convert(window.convertFromScreen(rect), from: nil).minY
        scrollToLeadingEdge(at: max(0, y - 24))
        // On a diagram jump, spend a little of the top padding to finish
        // the last visible line. Never snap normal trackpad scrolling.
        layout.textViewportLayoutController.layoutViewport()
        let bottom = visibleRect.maxY - textContainerOrigin.y
        guard let fragment = layout.textLayoutFragment(for: NSPoint(x: 1, y: bottom - 0.5)) else { return }
        let edge = bottom - fragment.layoutFragmentFrame.minY
        if let line = fragment.textLineFragments.first(where: {
            $0.typographicBounds.minY < edge - 0.5 && $0.typographicBounds.maxY > edge + 0.5
        }) {
            let delta = ceil(line.typographicBounds.maxY - edge) + 1
            if delta <= y - visibleRect.minY - 6 {
                scrollToLeadingEdge(at: visibleRect.minY + delta)
            }
        }
    }

    @objc func jumpToLine(_ sender: Any?) {
        guard let window, canJumpToLine else { NSSound.beep(); return }
        window.askForPosition("前往行", label: "行号", current: lines.line(at: selectedRange().location) + 1,
                              maximum: lines.count) { [weak self] number in
            guard let self, number <= lines.count else { return }
            moveToOffset(lines.start(number - 1))
        }
    }
    override func insertNewline(_ sender: Any?) {
        guard !hasMarkedText(), let text = textStorage?.mutableString else {
            return super.insertNewline(sender)
        }
        let selection = selectedRange()
        var insertion = lineBreak
        if !mode.writing, mode.style != "log", mode.style != "data" {
            let start = lines.start(lines.line(at: selection.location))
            var end = start
            while end < selection.location, end - start < 256 {
                let character = text.character(at: end)
                guard character == 32 || character == 9 else { break }
                end += 1
            }
            if end > start { insertion += text.substring(with: NSRange(location: start, length: end - start)) }
        }
        if insertion == "\n" { return super.insertNewline(sender) }
        insertText(insertion, replacementRange: selection)
    }
    @objc func markup(_ sender: NSMenuItem) {
        guard isEditable, mode.style == "md", !hasMarkedText(), let storage = textStorage else { return }
        let text = storage.mutableString
        var ranges = [NSValue](), replacements = [String](), selections = [NSValue]()
        var delta = 0
        for selection in selectedRanges {
            let r = selection.rangeValue
            let part = text.substring(with: r)
            let marker = Self.delimiters(sender.tag, for: part)
            let width = marker.left.utf16.count
            func surrounded(by left: String, _ right: String) -> Bool {
                let n = left.utf16.count
                guard r.location >= n, NSMaxRange(r) + n <= text.length else { return false }
                return text.substring(with: NSRange(location: r.location - n, length: n)) == left &&
                    text.substring(with: NSRange(location: NSMaxRange(r), length: n)) == right
            }
            // A pair of bold delimiters alone is not a pair of italic delimiters.
            let remove = surrounded(by: marker.left, marker.right) &&
                (sender.tag != 2 || !surrounded(by: "**", "**") || surrounded(by: "***", "***"))
            let shift = remove ? -width : width
            let range = remove ? NSRange(location: r.location - width, length: r.length + 2 * width) : r
            // Two selections must never consume the same delimiter.
            if let last = ranges.last, NSMaxRange(last.rangeValue) > range.location { NSSound.beep(); return }
            ranges.append(NSValue(range: range))
            replacements.append(remove ? part : marker.left + part + marker.right)
            selections.append(NSValue(range: NSRange(location: r.location + delta + shift, length: r.length)))
            delta += 2 * shift
        }
        guard shouldChangeText(inRanges: ranges, replacementStrings: replacements) else { return }
        let attributes = typingAttributes
        storage.beginEditing()
        for i in ranges.indices.reversed() {
            let value = NSAttributedString(string: replacements[i], attributes: attributes)
            storage.replaceCharacters(in: ranges[i].rangeValue, with: value)
        }
        storage.endEditing()
        selectedRanges = selections
        didChangeText()
    }

    private static func delimiters(_ tag: Int, for part: String) -> (left: String, right: String) {
        if tag == 1 { return ("**", "**") }
        if tag == 2 { return ("*", "*") }
        // CommonMark code spans require a longer run than any in the contents.
        var run = 0, longest = 0
        for byte in part.utf8 {
            run = byte == 96 ? run + 1 : 0
            longest = max(longest, run)
        }
        let ticks = String(repeating: "`", count: longest + 1)
        if part.utf8.first == 96 || part.utf8.last == 96 ||
            (part.hasPrefix(" ") && part.hasSuffix(" ") && part.contains(where: { $0 != " " })) {
            return (ticks + " ", " " + ticks)
        }
        return (ticks, ticks)
    }
    // Composition can end without replacing the marked characters.
    override func unmarkText() {
        super.unmarkText()
        if let deferredInk { applyInk(deferredInk) }
    }
    override func didChangeText() {
        super.didChangeText()
        // When splitting or joining rows, TextKit can shift an existing run
        // after validating it. Revalidate the two new edges after the edit.
        if let range = pendingSplit, !hasMarkedText(), let lm = textLayoutManager,
           let content = lm.textContentManager {
            pendingSplit = nil
            if hasLongLines, wraps, selectedRange().location == NSMaxRange(range),
               lines.lineLength(at: NSMaxRange(range)) > LeafStorage.threshold {
                layoutAnchor = (selectedRange().location, visibleRect.height / 2)
                needsLayout = true
            }
            for offset in [max(0, range.location - 1), NSMaxRange(range)] where offset < lines.length {
                if wraps && lines.lineLength(at: offset) > LeafStorage.threshold { continue }
                guard let location = content.location(content.documentRange.location, offsetBy: offset),
                      let fragment = lm.textLayoutFragment(for: location) else { continue }
                tint(lm, fragment: fragment)
            }
        }
        updatePosition()
        if let deferredInk { applyInk(deferredInk) }
    }

    // TextKit 2 may discard rendering attributes whenever a fragment is
    // laid out again, including theme and window appearance changes.
    func invalidateTint(recoloring: Bool = false) {
        guard let lm = textLayoutManager, let content = lm.textContentManager else { return }
        lm.invalidateRenderingAttributes(for: content.documentRange)
        painted = nil
        // A fence scan changes colors without editing characters. Notify TextKit
        // about just the visible attributes so it also replaces cached layers.
        if !recoloring, mode.style == "md", tools.preview != nil, !hasMarkedText(),
           let viewport = lm.textViewportLayoutController.viewportRange, let textStorage {
            let start = content.offset(from: content.documentRange.location, to: viewport.location)
            let count = content.offset(from: viewport.location, to: viewport.endLocation)
            if start >= 0, count > 0, count <= textStorage.length - start {
                textStorage.edited(.editedAttributes, range: NSRange(location: start, length: count), changeInLength: 0)
            }
        }
        if (hasLongLines && wraps) || (lines.isLarge && !mode.writing), let textStorage {
            layoutAnchor = visibleAnchor
            lm.setRenderingAttributes([:], for: content.documentRange)
            textStorage.edited(.editedAttributes, range: NSRange(location: 0, length: textStorage.length), changeInLength: 0)
            needsLayout = true
        } else {
            lm.setRenderingAttributes([.foregroundColor: ink.colors[1]], for: content.documentRange)
        }
        paintViewport()
        needsDisplay = true
    }

    // TextKit can reuse layers prepared outside the visible area without
    // re-running its validator. Limit repainting to newly revealed rows.
    private func paintViewport() {
        guard lexer != nil, !hasMarkedText(), let lm = textLayoutManager,
              let content = lm.textContentManager, let viewport = lm.textViewportLayoutController.viewportRange else { return }
        let start = content.offset(from: content.documentRange.location, to: viewport.location)
        let count = content.offset(from: viewport.location, to: viewport.endLocation)
        let current = NSRange(location: start, length: count)
        let shifted = wideViewport.map { $0 != visibleRect } ?? false
        guard start >= 0, count > 0, NSMaxRange(current) <= lines.length, current != painted || shifted else { return }
        let previous = shifted ? nil : painted
        if shifted { wideViewport = nil }
        painted = current
        _ = lm.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            let range = fragment.rangeInElement
            guard range.location.compare(viewport.endLocation) == .orderedAscending else { return false }
            if let previous, NSLocationInRange(content.offset(from: content.documentRange.location, to: range.location), previous) {
                return true
            }
            self.tint(lm, fragment: fragment)
            return true
        }
    }

    // TextKit checks temporary attributes through the entire logical line on
    // selection changes. Keep dense runs in the short presentation copy only.
    private func colorSlice(_ text: NSAttributedString, _ range: NSRange) -> NSAttributedString {
        let palette = ink.colors
        let copy = NSMutableAttributedString(attributedString: text)
        copy.beginEditing()
        copy.addAttribute(.foregroundColor, value: palette[1], range: NSRange(location: 0, length: text.length))
        if let lexer, let source = textStorage?.mutableString, NSMaxRange(range) <= lines.length {
            let kind = mode.style == "md" ? tools.preview?.kind(at: range.location) : nil
            let hits = hasLongLines || mode.style == "json"
                ? lexer.scanWindow(in: source, lines: lines, range: range, diagram: kind)
                : lexer.scan(text.string, diagram: kind)
            for hit in hits {
                copy.addAttribute(.foregroundColor, value: palette[hit.role], range: hit.range)
            }
        }
        copy.endEditing()
        return copy
    }

    private func tint(_ layout: NSTextLayoutManager, fragment: NSTextLayoutFragment) {
        guard !hasMarkedText(), !LeafStorage.isColored(fragment.textElement) else { return }
        layout.setRenderingAttributes([.foregroundColor: ink.colors[1]], for: fragment.rangeInElement)
        guard let lexer, let paragraph = fragment.textElement as? NSTextParagraph,
              let range = paragraph.elementRange, let content = layout.textContentManager else { return }
        let start = content.offset(from: content.documentRange.location, to: range.location)
        let length = paragraph.attributedString.length
        guard start >= 0, length > 0, length <= lines.length - start else { return }
        let palette = ink.colors
        let kind = mode.style == "md" ? tools.preview?.kind(at: start) : nil
        var local = NSRange(location: 0, length: length)
        let hits: [Token]
        if length > 2048 || mode.style == "json" {
            guard let source = textStorage?.mutableString else { return }
            if length > 2048 {
                // A single unwrapped paragraph can be wider than the window.
                wideViewport = visibleRect
                local = visiblePart(of: fragment, length: length)
            }
            hits = lexer.scanWindow(in: source, lines: lines,
                                    range: NSRange(location: start + local.location, length: local.length), diagram: kind)
        } else {
            hits = lexer.scan(paragraph.attributedString.string, diagram: kind)
        }
        if mode.style == "md", kind == nil, !hits.isEmpty, let source = textStorage?.mutableString,
           paragraphs.isLiteral(start, in: source) { return }
        for hit in hits {
            guard let a = content.location(range.location, offsetBy: local.location + hit.range.location),
                  let b = content.location(a, offsetBy: hit.range.length),
                  let span = NSTextRange(location: a, end: b) else { continue }
            layout.setRenderingAttributes([.foregroundColor: palette[hit.role]], for: span)
        }
    }

    private func visiblePart(of fragment: NSTextLayoutFragment, length: Int) -> NSRange {
        let frame = fragment.layoutFragmentFrame
        let clip = visibleRect.offsetBy(dx: -textContainerOrigin.x - frame.minX,
                                        dy: -textContainerOrigin.y - frame.minY).insetBy(dx: -128, dy: -32)
        if fragment.state == .layoutAvailable {
            let rows = fragment.textLineFragments
            if !wraps, let row = rows.first {
                let a = row.characterIndex(for: NSPoint(x: clip.minX, y: 0))
                let b = row.characterIndex(for: NSPoint(x: clip.maxX, y: 0))
                if min(a, b) >= 0, a != b, max(a, b) <= length {
                    return NSRange(location: min(a, b), length: abs(b - a))
                }
            } else if let a = rows.first(where: { $0.typographicBounds.maxY >= clip.minY }),
                      let b = rows.last(where: { $0.typographicBounds.minY <= clip.maxY }) {
                return NSUnionRange(a.characterRange, b.characterRange)
            }
        }
        return NSRange(location: 0, length: min(2048, length))
    }
}

// Vend styled paragraphs to TextKit 2, leaving the editable UTF-8 source,
// marked text and undo history untouched.
final class MarkdownParagraphs: NSObject, NSTextContentStorageDelegate {
    static let lookBehind = 32_768
    private var checked = NSRange()
    private var spans = MarkdownFence.Spans()

    func reset() { checked = NSRange() }

    // A fence edit can restyle later paragraphs that TextKit otherwise reuses.
    func invalidate(in text: NSString, range: NSRange, delta: Int, viewportStart: Int) -> Bool {
        guard checked.length > 0, range.location <= NSMaxRange(checked) else { return false }
        let oldEnd = NSMaxRange(range) - delta
        // The last scanned heading can be pages above the viewport. Expanding
        // a distant undo's invalidation can restart TextKit layout at line 1.
        if oldEnd < viewportStart - Self.lookBehind {
            reset()
            return false
        }
        guard range.location >= checked.location, range.length < 16_384,
              NSMaxRange(range) <= text.length, oldEnd <= NSMaxRange(checked),
              !spans.boundaries.intersects(integersIn: range.location...oldEnd)
        else { reset(); return true }
        let start = max(0, range.location - 128)
        let end = min(text.length, NSMaxRange(range) + 128)
        let sample = text.substring(with: NSRange(location: start, length: end - start)) as NSString
        let length = min(range.length + 1, end - range.location)
        let line = sample.lineRange(for: NSRange(location: range.location - start, length: length))
        if sample.range(of: "```", options: .literal, range: line).location != NSNotFound ||
            sample.range(of: "~~~", options: .literal, range: line).location != NSNotFound {
            reset()
            return true
        }
        // Ordinary typing only shifts cached positions, even in fence-heavy files.
        checked.length += delta
        spans.shift(range, by: delta)
        return false
    }

    func isLiteral(_ offset: Int, in text: NSString) -> Bool {
        guard offset > 0, offset < text.length else { return false }
        if !NSLocationInRange(offset, checked) {
            // Bound work after a distant jump, and share it across visible rows.
            let start = max(0, offset - Self.lookBehind)
            let end = min(text.length, offset + 16_384)
            let sample = text.substring(with: NSRange(location: start, length: end - start))
            spans = MarkdownFence.literalText(in: sample, offset: start)
            let first = start == 0 ? 0 : offset
            checked = NSRange(location: first, length: end - first)
        }
        return spans.bodies.contains(offset)
    }

    func textContentStorage(_ content: NSTextContentStorage, textParagraphWith range: NSRange) -> NSTextParagraph? {
        guard range.length >= 3, range.length <= 8192,
              let storage = content.textStorage else { return nil }
        let text = storage.mutableString
        var p = range.location
        while p < min(range.location + 3, NSMaxRange(range)), text.character(at: p) == 32 { p += 1 }
        let mark = p
        while p < NSMaxRange(range), p - mark < 6, text.character(at: p) == 35 { p += 1 }
        let level = p - mark
        guard level > 0, p < NSMaxRange(range), [9, 32].contains(text.character(at: p)),
              !isLiteral(range.location, in: text) else { return nil }
        let heading = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        let base = (heading.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize ?? 18
        let size = base * (level == 1 ? 1.48 : level == 2 ? 1.2 : 1.06)
        heading.addAttribute(.font, value: NSFont.systemFont(ofSize: size, weight: level == 1 ? .bold : .semibold),
                             range: NSRange(location: 0, length: range.length))
        return NSTextParagraph(attributedString: heading)
    }
}
