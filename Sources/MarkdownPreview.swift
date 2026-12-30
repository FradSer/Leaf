import AppKit

// The find bar can return focus to the hidden source in a read-only window.
private final class ReadingScroll: NSScrollView {
    override var isFindBarVisible: Bool {
        didSet {
            guard oldValue, !isFindBarVisible else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let window, !isHiddenOrHasHiddenAncestor, !isFindBarVisible else { return }
                if let current = window.firstResponder as? NSView, !current.isHiddenOrHasHiddenAncestor { return }
                window.makeFirstResponder(documentView)
            }
        }
    }
}

/// A read-only TextKit 2 surface. Editing, marked text, undo and saving continue
/// to belong to the original LeafEditor, even in reading mode.
final class MarkdownPreview: PreviewPane {
    let split: Bool
    let reader = ReadingText(usingTextLayoutManager: true)
    private let scroll = ReadingScroll()
    private let glass = NSGlassEffectView()
    private let previous = NSButton()
    private let next = NSButton()
    private let position = NSButton()
    private let reset = NSButton()
    private var pending: Task<Void, Never>?
    private var linkSearch: Task<Void, Never>?
    private var measure: CGFloat = 0
    private var reflow: (index: Int, inset: CGFloat)?
    private var anchors: [(source: Int, rendered: Int)] = []
    private(set) var page: MarkdownPage?
    private var requestedPage: Int?
    private var pageIndex: Int { requestedPage ?? page?.index ?? 0 }
    private(set) var palette: String?
    private(set) var isRendering = false
    private enum Follow { case caret, viewport }
    private var followAfterRender: Follow?
    private var sourceOffset = 0
    private var size: CGFloat { (split ? 16 : 18) + (editor?.readingDelta ?? 0) }
    var readingOffset: Int {
        let first = reader.firstVisibleCharacter
        return anchors.last { $0.rendered <= first }?.source ?? page?.range.location ?? sourceOffset
    }

    init(editor: LeafEditor, split: Bool) {
        self.split = split
        sourceOffset = editor.selectedRange().location
        super.init(editor: editor)
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.clipsToBounds = true
        scroll.automaticallyAdjustsContentInsets = false
        addSubview(scroll)
        reader.importsGraphics = true
        reader.preview = self
        reader.isEditable = false
        reader.isSelectable = true
        reader.isRichText = true
        reader.allowsUndo = false
        reader.usesFindBar = true
        reader.usesAdaptiveColorMappingForDarkAppearance = false
        reader.isVerticallyResizable = true
        reader.isHorizontallyResizable = false
        reader.maxSize = NSSize(width: 10_000_000, height: CGFloat.greatestFiniteMagnitude)
        reader.autoresizingMask = [.width]
        reader.textContainer?.widthTracksTextView = false
        reader.textContainer?.lineFragmentPadding = 0
        reader.textLayoutManager?.delegate = reader
        reader.setAccessibilityLabel("Markdown 阅读")
        scroll.documentView = reader
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(reader, selector: #selector(ReadingText.viewportChanged),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        if split, let source = editor.enclosingScrollView {
            NotificationCenter.default.addObserver(self, selector: #selector(sourceScrolled),
                name: NSScrollView.didEndLiveScrollNotification, object: source)
        }
        configureGlass()
        recolor()
    }
    required init?(coder: NSCoder) { nil }

    private func configureGlass() {
        func button(_ symbol: String, _ help: String, _ action: Selector, _ control: NSButton = NSButton()) -> NSButton {
            control.image = NSImage(systemSymbolName: symbol, accessibilityDescription: help)
            control.toolTip = help
            control.tag = symbol == "minus" ? -1 : 1
            control.contentTintColor = .labelColor
            control.isBordered = false
            control.target = self
            control.action = action
            control.widthAnchor.constraint(equalToConstant: 27).isActive = true
            control.heightAnchor.constraint(equalToConstant: 28).isActive = true
            return control
        }
        let row = NSStackView()
        row.alignment = .centerY
        row.spacing = 5
        row.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
        position.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        position.isBordered = false
        position.contentTintColor = .labelColor
        position.toolTip = "前往预览页"
        position.target = self
        position.action = #selector(goToPage)
        row.addArrangedSubview(button("chevron.left", "上一页", #selector(turn(_:)), previous))
        row.addArrangedSubview(position)
        row.addArrangedSubview(button("chevron.right", "下一页", #selector(turn(_:)), next))
        if !split {
            row.addArrangedSubview(button("minus", "缩小文字", #selector(resizeText(_:))))
            reset.isBordered = false
            reset.contentTintColor = .labelColor
            reset.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            reset.target = self
            reset.action = #selector(resizeText(_:))
            reset.toolTip = "恢复实际大小"
            row.addArrangedSubview(reset)
            row.addArrangedSubview(button("plus", "放大文字", #selector(resizeText(_:))))
            let divider = NSBox()
            divider.boxType = .separator
            divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
            divider.heightAnchor.constraint(equalToConstant: 14).isActive = true
            row.addArrangedSubview(divider)
            row.addArrangedSubview(button("square.and.pencil", "返回编辑 (⇧⌘R)", #selector(toggleReading(_:))))
        }
        glass.style = .regular
        #if compiler(>=6.4)
        if #available(macOS 27, *) { glass.effectIsInteractive = true }
        #endif
        glass.cornerRadius = 19
        glass.contentView = row
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        NSLayoutConstraint.activate([
            glass.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -22),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18),
            glass.heightAnchor.constraint(equalToConstant: 38)
        ])
        updateControls()
    }

    func updateControls() {
        let count = page?.count ?? 1, index = pageIndex
        let paged = count > 1
        previous.isHidden = !paged
        position.isHidden = !paged
        next.isHidden = !paged
        previous.isEnabled = index > 0
        next.isEnabled = index + 1 < count
        position.title = "\(index + 1) / \(count)"
        position.setAccessibilityLabel("前往预览页，当前第 \(index + 1) 页，共 \(count) 页")
        reset.title = "\(Int((size / 18 * 100).rounded()))%"
        reset.setAccessibilityLabel("恢复实际大小，当前 \(reset.title)")
        glass.isHidden = (split && !paged) || (window?.toolbar?.isVisible == false && !paged)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let bottom: CGFloat = glass.isHidden ? 0 : 68
        scroll.frame = NSRect(x: 0, y: bottom, width: bounds.width,
                              height: max(1, bounds.height - safeAreaInsets.top - bottom))
        let area = scroll.contentSize
        guard area.width > 100, area.height > 1 else { return }
        let inset = max(area.width < 520 ? 24 : 32, floor((area.width - max(640, min(804, size * 36))) / 2))
        let width = area.width - 2 * inset
        if abs(width - measure) > 0.5, page != nil, reflow == nil { reflow = reader.readingPosition }
        reader.minSize = NSSize(width: area.width, height: max(1, area.height - 1))
        if reader.frame.width != area.width || reader.frame.height < reader.minSize.height {
            reader.setFrameSize(NSSize(width: area.width, height: max(reader.frame.height, reader.minSize.height)))
        }
        let margin = NSSize(width: inset, height: split ? 28 : 30)
        if margin != reader.textContainerInset { reader.textContainerInset = margin }
        guard abs(width - measure) > 0.5 else { return }
        measure = width
        reader.textContainer?.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        refresh(delay: page == nil ? 0 : 85)
    }

    func recolor() {
        guard let colors = editor?.ink.colors else { return }
        reader.backgroundColor = colors[0]
        scroll.backgroundColor = colors[0]
        reader.selectedTextAttributes = [.foregroundColor: colors[1], .backgroundColor: colors[2]]
        reader.linkTextAttributes = [.foregroundColor: colors[3], .underlineStyle: NSUnderlineStyle.single.rawValue]
        if measure > 0, !isRendering { refresh() }
    }

    func cancel() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(sourceScrolled), object: nil)
        linkSearch?.cancel()
        linkSearch = nil
        pending?.cancel()
        pending = nil
        requestedPage = nil
        isRendering = false
        followAfterRender = nil
    }

    func refresh(delay: Int = 0, pageIndex: Int? = nil, follow: Bool = false, alignTop: Bool = false) {
        guard measure > 0 else { return }
        // A restyle leaves pending links and source scrolls intact.
        if follow || pageIndex != nil || alignTop { cancel() }
        else { pending?.cancel() }
        // A resize or text zoom restarts layout without changing the destination.
        if let pageIndex { requestedPage = pageIndex; updateControls() }
        isRendering = true
        pending = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
            guard let self, !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled {
                    isRendering = false
                    if requestedPage != nil { requestedPage = nil; updateControls() }
                    if let target = followAfterRender {
                        followAfterRender = nil
                        if target == .caret { followCaret() }
                        else { sourceScrolled() }
                    }
                }
            }
            guard let editor, let store = editor.textStorage, !editor.hasMarkedText() else { return }
            if follow {
                sourceOffset = editor.selectedRange().location
                if followAfterRender == .caret { followAfterRender = nil }
            }
            let pageIndex = requestedPage
            let snapshot = MarkdownPage(store.mutableString, near: sourceOffset, page: pageIndex)
            let folder = (editor.delegate as? LeafDocument)?.fileURL?.deletingLastPathComponent()
            do {
                // Keep a pending page turn or caret jump when the palette changes.
                var style: MarkdownStyle
                var rendered: ReadingCopy
                repeat {
                    style = MarkdownStyle(ink: editor.ink, size: size, width: measure, directory: folder, mono: editor.mono)
                    rendered = try await style.render(snapshot)
                    try Task.checkCancellation()
                } while style.ink.name != editor.ink.name || style.mono != editor.mono
                let reposition = page?.index != snapshot.index || pageIndex != nil || follow
                let top = reader.visibleRect.minY
                let position = reposition ? nil : reflow ?? reader.readingPosition
                reflow = nil
                let selection = reader.selectedRange()
                let keepSelection = !reposition && selection.length > 0 &&
                    reader.string.utf16.elementsEqual(rendered.text.string.utf16)
                if pageIndex != nil { sourceOffset = snapshot.range.location }
                reader.hasMedia = rendered.hasMedia
                reader.headings = rendered.headings
                // Replacing the page can temporarily lay out its first paragraph.
                // Reconcile live attachments once the reading position is restored.
                reader.restoringViewport = true
                reader.textStorage?.setAttributedString(rendered.text)
                if keepSelection { reader.setSelectedRange(selection) }
                anchors = rendered.anchors
                page = snapshot
                requestedPage = nil
                palette = style.ink.name
                updateControls()
                layoutSubtreeIfNeeded()
                reader.textLayoutManager?.textViewportLayoutController.layoutViewport()
                if reposition {
                    reveal(sourceOffset, alignTop: alignTop)
                } else if let position, position.index < rendered.text.length {
                    reader.place(position.index, inset: position.inset)
                } else {
                    reader.scroll(NSPoint(x: 0, y: top))
                }
                if reader.hasMedia, top > 0 {
                    reader.textLayoutManager?.textViewportLayoutController.layoutViewport()
                    if let position, position.index < rendered.text.length, let y = reader.lineY(at: position.index) {
                        reader.scroll(NSPoint(x: 0, y: max(0, y - position.inset)))
                    }
                }
                reader.restoringViewport = false
                reader.updateMedia()
            } catch {
                if !Task.isCancelled {
                    reader.string = "无法预览此段 Markdown。"
                    reader.hasMedia = false
                    reader.headings.removeAll()
                    anchors.removeAll()
                    page = nil
                    updateControls()
                }
            }
        }
    }

    private func reveal(_ offset: Int, alignTop: Bool) {
        let target = anchors.last { $0.source <= offset }?.rendered ?? 0
        if alignTop { reader.place(target, inset: 16) }
        else if target == 0 { reader.scroll(.zero) }
        else { reader.scrollRangeToVisible(NSRange(location: target, length: 0)) }
    }

    // Update once when the user stops scrolling. Scrolling the reading pane
    // independently never moves the insertion point or scrolls the editor.
    func wheelScrolled() {
        guard split else { return }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(sourceScrolled), object: nil)
        perform(#selector(sourceScrolled), with: nil, afterDelay: 0.085)
    }
    @objc private func sourceScrolled() {
        if isRendering { followAfterRender = .viewport; return }
        guard let editor, editor.markdownPreview === self, !editor.hasMarkedText(), let lm = editor.textLayoutManager,
              let store = lm.textContentManager, let viewport = lm.textViewportLayoutController.viewportRange else { return }
        go(to: store.offset(from: store.documentRange.location, to: viewport.location))
    }

    private func stopPageTurn() {
        guard requestedPage != nil else { return }
        cancel()
        updateControls()
    }

    // Search only on a link click, keeping a single candidate page in memory.
    // Verify the parsed heading so examples inside code remain inert.
    func followLink(_ name: String) {
        stopPageTurn()
        linkSearch?.cancel()
        if let target = reader.headings[name] {
            sourceOffset = anchors.last { $0.rendered <= target }?.source ?? sourceOffset
            reader.place(target, inset: 20)
            return
        }
        guard let page, page.count > 1, let editor,
              let token = name.split(separator: "-").max(by: { $0.count < $1.count }) else { return }
        // Formatting or punctuation inside a heading can split its slug in
        // the source. Use a bounded hint, then verify the actual parsed slug.
        let word = String(token)
        let hint = word.unicodeScalars.prefix(24).map { NSRegularExpression.escapedPattern(for: String($0)) }
        let marked = try? NSRegularExpression(pattern: hint.joined(separator: #"[\p{P}\p{S}]*+"#),
                                              options: .caseInsensitive)
        let style = MarkdownStyle(ink: editor.ink, size: size, width: measure, directory: nil, mono: editor.mono)
        linkSearch = Task { [weak self] in
            for i in 0..<page.count where i != page.index {
                await Task.yield()
                guard let self, !Task.isCancelled, let source = self.editor?.textStorage?.mutableString else { return }
                let candidate = MarkdownPage(source, near: 0, page: i)
                let span = NSRange(location: 0, length: candidate.range.length)
                guard candidate.text.localizedCaseInsensitiveContains(word) ||
                      marked?.firstMatch(in: candidate.text, range: span) != nil,
                      let copy = try? await style.render(candidate),
                      let target = copy.headings[name],
                      let anchor = copy.anchors.last(where: { $0.rendered <= target }),
                      !Task.isCancelled else { continue }
                go(to: anchor.source)
                return
            }
            if !Task.isCancelled { NSSound.beep() }
        }
    }
    func followCaret() {
        guard split, let editor, !editor.hasMarkedText() else { return }
        if isRendering { followAfterRender = .caret; return }
        go(to: editor.selectedRange().location, alignTop: false)
    }
    func go(to offset: Int, alignTop: Bool = true) {
        stopPageTurn()
        sourceOffset = offset
        if page?.contains(offset) == true {
            reveal(offset, alignTop: alignTop)
        } else { refresh(alignTop: alignTop) }
    }
    func showPage(_ index: Int) {
        guard let page, index >= 0, index < page.count, index != pageIndex else { return }
        refresh(pageIndex: index)
    }
    @objc private func turn(_ sender: NSButton) {
        showPage(pageIndex + (sender === previous ? -1 : 1))
    }
    @objc private func goToPage() {
        guard let window, let page else { return }
        window.askForPosition("前往预览页", label: "页码", current: pageIndex + 1,
                              maximum: page.count) { [weak self] number in
            self?.showPage(number - 1)
        }
    }
    @objc private func resizeText(_ sender: NSButton) {
        let item = NSMenuItem()
        item.tag = sender.tag
        scaleText(item)
    }
}

final class ReadingText: NSTextView, NSTextLayoutManagerDelegate {
    weak var preview: MarkdownPreview?
    fileprivate var restoringViewport = false
    var headings: [String: Int] = [:]
    var hasMedia = false {
        didSet {
            if oldValue && !hasMedia { subviews.compactMap { $0 as? MediaView }.forEach { $0.removeFromSuperview() } }
        }
    }

    // A point offset alone loses the paragraph when text is resized.
    var firstVisibleCharacter: Int {
        guard visibleRect.minY > 0 else { return 0 }
        let index = characterIndexForInsertion(at: NSPoint(x: textContainerOrigin.x + 1,
            y: max(textContainerOrigin.y + 1, visibleRect.minY + 21)))
        return index == NSNotFound ? 0 : index
    }

    var readingPosition: (index: Int, inset: CGFloat)? {
        let index = firstVisibleCharacter
        guard index > 0, let y = lineY(at: index) else { return nil }
        return (index, y - visibleRect.minY)
    }

    func lineY(at index: Int) -> CGFloat? {
        guard let window else { return nil }
        let rect = firstRect(forCharacterRange: NSRange(location: index, length: 0), actualRange: nil)
        return rect.height > 0 ? convert(window.convertFromScreen(rect), from: nil).minY : nil
    }

    func place(_ index: Int, inset: CGFloat) {
        guard index > 0 else { scroll(.zero); return }
        scrollRangeToVisible(NSRange(location: index, length: 0))
        textLayoutManager?.textViewportLayoutController.layoutViewport()
        if let y = lineY(at: index) { scroll(NSPoint(x: 0, y: max(0, y - inset))) }
    }

    override func clicked(onLink link: Any, at charIndex: Int) {
        guard let url = link as? URL else { return }
        if url.relativeString.hasPrefix("#") {
            if let fragment = url.fragment?.removingPercentEncoding { preview?.followLink(fragment.lowercased()) }
        } else { super.clicked(onLink: link, at: charIndex) }
    }

    // Code and compact tables use line separators for one decorated paragraph.
    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if type == .string, selectedRanges.count == 1, let textStorage {
            let text = textStorage.mutableString.substring(with: selectedRange())
            return pboard.setString(text.replacingOccurrences(of: "\u{2028}", with: "\n"), forType: type)
        }
        return super.writeSelection(to: pboard, type: type)
    }

    @objc func viewportChanged() {
        if hasMedia { needsLayout = true }
    }

    override func layout() {
        super.layout()
        if !restoringViewport { updateMedia() }
    }
    func updateMedia() {
        guard hasMedia, let lm = textLayoutManager, let visible = lm.textViewportLayoutController.viewportRange,
              !visible.isEmpty else { return }
        var expired = Set(subviews.compactMap { $0 as? MediaView })
        lm.enumerateTextLayoutFragments(from: visible.location, options: []) { fragment in
            if fragment.rangeInElement.location.compare(visible.endLocation) != .orderedAscending { return false }
            guard let text = (fragment.textElement as? NSTextParagraph)?.attributedString,
                  let content = lm.textContentManager else { return true }
            text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, range, _ in
                guard let media = value as? MarkdownMedia,
                      let location = content.location(fragment.rangeInElement.location, offsetBy: range.location) else { return }
                let origin = fragment.layoutFragmentFrame.origin
                let rect = fragment.frameForTextAttachment(at: location).offsetBy(
                    dx: self.textContainerOrigin.x + origin.x, dy: self.textContainerOrigin.y + origin.y)
                guard rect.intersects(self.visibleRect) else { return }
                // Editing a nearby paragraph should not reset the map or
                // the model's orientation, or regenerate an unchanged PDF.
                let view = media.presented ?? expired.first { $0.reuse(for: media) } ?? MediaView(frame: rect, media: media)
                media.presented = view
                expired.remove(view)
                if view.frame != rect { view.frame = rect }
                if view.superview == nil { self.addSubview(view) }
            }
            return true
        }
        for view in expired { view.removeFromSuperview() }
    }

    override var textContainerOrigin: NSPoint {
        NSPoint(x: textContainerInset.width, y: textContainerInset.height)
    }

    nonisolated func textLayoutManager(_ textLayoutManager: NSTextLayoutManager,
                            textLayoutFragmentFor location: any NSTextLocation,
                            in textElement: NSTextElement) -> NSTextLayoutFragment {
        ReadingFragment(textElement: textElement, range: textElement.elementRange)
    }

    override func cancelOperation(_ sender: Any?) {
        if enclosingScrollView?.isFindBarVisible == true {
            enclosingScrollView?.isFindBarVisible = false
        } else { preview?.cancelOperation(sender) }
    }
}

// Draw paragraph decoration only for laid-out TextKit 2 fragments.
private final class ReadingFragment: NSTextLayoutFragment {
    override var renderingSurfaceBounds: CGRect {
        let rect = super.renderingSurfaceBounds
        guard let text = (textElement as? NSTextParagraph)?.attributedString, text.length > 0,
              text.attribute(.leafBlock, at: 0, effectiveRange: nil) != nil,
              let width = textLayoutManager?.textContainer?.size.width else { return rect }
        return rect.union(CGRect(x: -layoutFragmentFrame.minX, y: -10, width: width,
                                 height: layoutFragmentFrame.height + 20))
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        if let text = (textElement as? NSTextParagraph)?.attributedString, text.length > 0,
           let block = text.attribute(.leafBlock, at: 0, effectiveRange: nil) as? String,
           let first = textLineFragments.first, let last = textLineFragments.last,
           let width = textLayoutManager?.textContainer?.size.width {
            let y = point.y + first.typographicBounds.minY
            let height = last.typographicBounds.maxY - first.typographicBounds.minY
            let color = text.attribute(.leafColor, at: 0, effectiveRange: nil) as? NSColor ?? .labelColor
            let edge = point.x - layoutFragmentFrame.minX
            let levels = text.attribute(.leafQuoteDepth, at: 0, effectiveRange: nil) as? Int ?? 0
            let margin = CGFloat(16 * levels)
            let x = edge + margin
            context.saveGState()
            if levels > 0 {
                context.setFillColor(color.withAlphaComponent(0.65).cgColor)
                for depth in 0..<levels {
                    let bar = CGRect(x: edge + CGFloat(16 * depth), y: y, width: 3, height: height)
                    context.addPath(CGPath(roundedRect: bar, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
                }
                context.fillPath()
            }
            switch block {
            case "code", "header":
                context.setFillColor(color.withAlphaComponent(0.065).cgColor)
                let pad: CGFloat = block == "code" ? 9 : 6
                let rect = CGRect(x: x, y: y - pad, width: width - margin, height: height + pad * 2)
                context.addPath(CGPath(roundedRect: rect, cornerWidth: pad, cornerHeight: pad, transform: nil))
                context.fillPath()
            case "row", "rule":
                context.setFillColor(color.withAlphaComponent(0.19).cgColor)
                context.fill(CGRect(x: x, y: (y + height + 3).rounded(), width: width - margin, height: 1))
            default: break
            }
            context.restoreGState()
        }
        super.draw(at: point, in: context)
    }
}
