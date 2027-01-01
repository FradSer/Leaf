import AppKit
import Metal
import Testing
@testable import Leaf

@MainActor private func openPreview(_ window: NSWindow, editor: LeafEditor) async throws -> DiagramPreview {
    editor.toggleDiagrams(nil)
    let split = try #require(window.contentView as? NSSplitView)
    split.layoutSubtreeIfNeeded()
    let pane = try #require(split.arrangedSubviews.last as? DiagramPreview)
    for _ in 0..<400 {
        if pane.displayedKind != nil { break }
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(pane.displayedKind == .mermaid)
    split.layoutSubtreeIfNeeded()
    return pane
}

private let examples = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Examples")

@Test @MainActor func dismissingFindRestoresTheSearchedPane() async throws {
    let (window, editor) = try openEditor("md", "# Title\n\nTest **text**.\n")
    defer { editor.cancelPreview(); window.close() }
    window.initialFirstResponder = editor
    editor.toggleMarkdown(nil)
    window.contentView?.layoutSubtreeIfNeeded()
    let pane = try #require(editor.markdownPreview)
    let find = NSMenuItem()
    find.tag = Int(NSTextFinder.Action.showFindInterface.rawValue)
    for view in [editor as NSTextView, pane.reader] {
        let scroll = try #require(view.enclosingScrollView)
        window.makeFirstResponder(view)
        view.performTextFinderAction(find)
        for _ in 0..<50 where window.firstResponder === view { try await Task.sleep(for: .milliseconds(10)) }
        let field = try #require(window.firstResponder as? NSTextView)
        try #require(scroll.isFindBarVisible && field !== view)
        field.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        for _ in 0..<50 where window.firstResponder !== view { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!scroll.isFindBarVisible)
        #expect(window.firstResponder === view)
    }
}

@Test @MainActor func readingKeepsTheParagraphAndSelectionWhileZooming() async throws {
    let source = (1...110).map { "## Point \($0)\n\nObservation \($0) at low tide." }.joined(separator: "\n\n")
    let (window, editor) = try openEditor("md", source)
    defer { editor.cancelPreview(); window.close() }
    editor.toggleReading(nil)
    window.contentView?.layoutSubtreeIfNeeded()
    let pane = try #require(editor.markdownPreview)
    func settle() async throws {
        for _ in 0..<200 where pane.isRendering { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!pane.isRendering && pane.page != nil)
        window.contentView?.layoutSubtreeIfNeeded()
        pane.reader.textLayoutManager?.textViewportLayoutController.layoutViewport()
    }
    try await settle()
    let reader = pane.reader
    let line = try #require(reader.headings["point-80"])
    pane.followLink("point-80")
    let selection = NSRange(location: line, length: 8)
    reader.setSelectedRange(selection)
    try await settle()
    let y = try #require(reader.lineY(at: line)) - reader.visibleRect.minY
    #expect(abs(y - 20) < 3)
    let zoom = NSMenuItem()
    zoom.tag = 6
    pane.scaleText(zoom)
    try await settle()
    #expect(reader.selectedRange() == selection)
    let current = try #require(reader.lineY(at: line)) - reader.visibleRect.minY
    #expect(abs(current - y) < 35)
    #expect(editor.selectedRange().location == 0)
    #expect(editor.string == source)
}

@Test @MainActor func liveSourceScrollingFollowsParagraphsWithoutMovingTheCaret() async throws {
    let source = (1...320).map { "## Point \($0)\n\nObservation \($0)." }.joined(separator: "\n\n")
    let (window, editor) = try openEditor("md", source)
    defer { editor.cancelPreview(); window.close() }
    editor.toggleMarkdown(nil)
    window.contentView?.layoutSubtreeIfNeeded()
    let pane = try #require(editor.markdownPreview)
    for _ in 0..<200 where pane.isRendering { try await Task.sleep(for: .milliseconds(10)) }
    let target = (source as NSString).range(of: "Point 200")
    editor.scrollRangeToVisible(target)
    let lm = try #require(editor.textLayoutManager)
    lm.textViewportLayoutController.layoutViewport()
    let viewport = try #require(lm.textViewportLayoutController.viewportRange)
    let store = try #require(lm.textContentManager)
    let first = store.offset(from: store.documentRange.location, to: viewport.location)
    try #require(first > 100)
    // A scroll can finish while the previous page is being styled.
    pane.refresh(delay: 80)
    NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: editor.enclosingScrollView)
    for _ in 0..<200 where pane.isRendering { try await Task.sleep(for: .milliseconds(10)) }
    pane.reader.textLayoutManager?.textViewportLayoutController.layoutViewport()
    #expect(abs(pane.readingOffset - first) < 60)
    // AppKit can coalesce line deltas. Establish a known
    // second viewport, then let a phase-less wheel event trigger the sync.
    editor.scrollRangeToVisible((source as NSString).range(of: "Point 257"))
    lm.textViewportLayoutController.layoutViewport()
    #expect(abs(pane.readingOffset - first) < 60)
    let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                     wheel1: -3, wheel2: 0, wheel3: 0))
    editor.enclosingScrollView?.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
    var start = first
    for _ in 0..<150 {
        try await Task.sleep(for: .milliseconds(10))
        lm.textViewportLayoutController.layoutViewport()
        let moved = try #require(lm.textViewportLayoutController.viewportRange)
        start = store.offset(from: store.documentRange.location, to: moved.location)
        if start > first + 100 && abs(pane.readingOffset - start) < 60 { break }
    }
    #expect(start > first + 100)
    #expect(abs(pane.readingOffset - start) < 60)
    #expect(editor.selectedRange() == NSRange(location: 0, length: 0))
}

@Test @MainActor func splitRestoresNarrowWindowAndRespectsManualResizing() throws {
    let (window, editor) = try openEditor("md", "# Leaf")
    defer { editor.cancelPreview(); window.close() }
    window.setContentSize(NSSize(width: 480, height: 560))
    let item = NSMenuItem(title: "", action: #selector(LeafEditor.jumpToLine(_:)), keyEquivalent: "")
    editor.toggleMarkdown(nil)
    let split = try #require(editor.markdownPreview)
    #expect(window.frame.width == 720)
    #expect(split.validateMenuItem(item))
    editor.toggleReading(nil)
    #expect(window.frame.width == 480)
    let reader = try #require(editor.markdownPreview)
    #expect(!reader.validateMenuItem(item))
    editor.toggleMarkdown(nil)
    window.setContentSize(NSSize(width: 840, height: 560))
    editor.cancelOperation(nil)
    #expect(window.frame.width == 840)
    #expect(editor.markdownPreview == nil)
}

@Test @MainActor func markdownSplitKeepsBothEndsWhenOnlyPaddingOverflows() throws {
    let text = "# Walk" + String(repeating: "\nShort line", count: 28)
    let (window, editor) = try openEditor("md", text)
    editor.enclosingScrollView?.automaticallyAdjustsContentInsets = false
    defer { editor.cancelPreview(); window.close() }
    window.contentView?.layoutSubtreeIfNeeded()
    let layout = try #require(editor.textLayoutManager)
    let storage = try #require(layout.textContentManager)
    layout.ensureLayout(for: storage.documentRange)
    layout.textViewportLayoutController.layoutViewport()
    editor.moveToOffset(text.utf16.count)
    layout.textViewportLayoutController.layoutViewport()
    let inset = editor.textContainerInset.height
    // Fit the actual text plus one of the two margins, independent of font metrics.
    let height = ceil(layout.usageBoundsForTextContainer.maxY) + inset
    window.setContentSize(NSSize(width: 960, height: height))
    window.contentView?.layoutSubtreeIfNeeded()
    editor.scroll(.zero)
    editor.toggleMarkdown(nil)
    window.contentView?.layoutSubtreeIfNeeded()
    editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
    let visible = editor.visibleRect
    #expect(visible.height < editor.frame.height)
    #expect(visible.minY <= inset)
    #expect(visible.maxY >= editor.frame.height - inset)
    #expect(editor.selectedRange().location == text.utf16.count)
}

@Test @MainActor func reducedPDFOpensWithReadableLabelsAndNoMagnifiedMargins() async throws {
    let text = "flowchart LR\n" + (0..<100).map { "N\($0) -->|Apply changes to the next snapshot| N\($0 + 1)" }.joined(separator: "\n")
    let (window, editor) = try openEditor("mmd", text)
    defer { editor.cancelPreview(); window.close() }
    let pane = try await openPreview(window, editor: editor)
    let scroll = try #require(pane.subviews.flatMap(\.subviews).compactMap { $0 as? NSScrollView }.first)
    let page = try #require(scroll.documentView as? MermaidPage)
    #expect(page.scale < 0.25)
    #expect(scroll.magnification * page.scale > 0.75)
    #expect(abs((6 - page.bounds.minX) / page.scale - 6) < 0.01)
    #expect(abs(scroll.contentView.bounds.minX) < 1)
    let clip = try #require(editor.enclosingScrollView?.contentView)
    #expect(abs(clip.bounds.minX + clip.contentInsets.left) < 1)
    pane.scale(by: 0)
    #expect(scroll.magnification * page.frame.width <= scroll.contentSize.width + 1)
    let fit = scroll.magnification
    let button = try #require(pane.subviews.flatMap(\.subviews).compactMap { $0 as? NSButton }.first { $0.title.hasSuffix("%") })
    let caret = editor.selectedRange()
    page.selectAll(nil)
    let selected = try #require(page.selection)
    window.makeFirstResponder(editor)
    button.performClick(nil)
    #expect(abs(scroll.magnification * page.scale - 1) < 0.001)
    let action = String(localized: "Fit to Window (⌘0)")
    #expect(button.title == "100%" && button.toolTip == action)
    #expect(button.accessibilityLabel() == String(localized: "\(action), currently \(button.title)"))
    #expect(window.firstResponder === page || window.firstResponder === button)
    let reset = NSMenuItem(title: "", action: #selector(LeafEditor.scaleText(_:)), keyEquivalent: "0")
    reset.tag = 0
    #expect(window.firstResponder?.tryToPerform(#selector(LeafEditor.scaleText(_:)), with: reset) == true)
    #expect(abs(scroll.magnification - fit) < 0.001)
    #expect(page.selection === selected && editor.selectedRange() == caret)
    #expect(editor.string == text)
}

// This fixture contains no headings. Count even the paragraphs used only
// for height estimates, which a fragment delegate would miss.
private final class ParagraphCounter: NSObject, NSTextContentStorageDelegate {
    var count = 0
    func textContentStorage(_ storage: NSTextContentStorage, textParagraphWith range: NSRange) -> NSTextParagraph? {
        count += 1
        return nil
    }
}

private func deepDocument() -> (source: String, previous: Int, last: Int) {
    let chart = "~~~mermaid\nflowchart LR\nA --> B\n~~~\n\n"
    let source = chart + String(repeating: "short paragraph\n\n", count: 1_000_000) + chart + chart
    let last = source.utf16.count - chart.utf16.count
    return (source, last - chart.utf16.count, last)
}

@Test @MainActor func markdownSplitAfterDeepJumpBeforeViewportSettles() throws {
    let (source, offset, _) = deepDocument()
    let counter = ParagraphCounter()
    let (window, editor) = try openEditor("md", source, storageDelegate: counter)
    defer { editor.cancelPreview(); window.close() }
    let layout = try #require(editor.textLayoutManager)
    let storage = try #require(layout.textContentManager as? NSTextContentStorage)
    // Start with a real first viewport, then change width in the same event as the jump.
    window.contentView?.layoutSubtreeIfNeeded()
    editor.moveToOffset(offset)
    editor.toggleMarkdown(nil)
    window.contentView?.layoutSubtreeIfNeeded()
    let range = try #require(layout.textViewportLayoutController.viewportRange)
    #expect(editor.selectedRange().location == offset)
    #expect(storage.offset(from: storage.documentRange.location, to: range.location) <= offset)
    #expect(storage.offset(from: storage.documentRange.location, to: range.endLocation) > offset)
    #expect(counter.count > 0 && counter.count < 5_000)
}

@Test @MainActor func diagramsFollowLargeMarkdownWithoutLosingSourceOffsets() async throws {
    let (source, previous, last) = deepDocument()
    let counter = ParagraphCounter()
    let (window, editor) = try openEditor("md", source, storageDelegate: counter)
    defer { editor.cancelPreview(); window.close() }
    let end = source.utf16.count
    #expect(editor.lines.isLarge && editor.lines.count > 2_000_000)
    try #require(editor.textContainer?.size.height == .greatestFiniteMagnitude)
    editor.moveToOffset(previous)
    let pane = try await openPreview(window, editor: editor)
    #expect(pane.kind(at: previous + 15) == .mermaid)
    let lm = try #require(editor.textLayoutManager)
    let content = try #require(lm.textContentManager)
    func expectVisible(_ offset: Int) throws {
        window.contentView?.layoutSubtreeIfNeeded()
        lm.textViewportLayoutController.layoutViewport()
        let range = try #require(lm.textViewportLayoutController.viewportRange)
        #expect(editor.selectedRange().location == offset)
        #expect(content.offset(from: content.documentRange.location, to: range.location) <= offset)
        #expect(content.offset(from: content.documentRange.location, to: range.endLocation) > offset)
    }
    try expectVisible(previous)
    var appearance = Theme()
    appearance.mono = try #require(MonoFont.installed().first { $0.name != nil })
    editor.applyInk(appearance)
    try expectVisible(previous)
    editor.applyInk(Theme())
    try expectVisible(previous)
    pane.navigate(by: 1)
    try expectVisible(last)
    editor.moveToOffset(0)
    for _ in 0..<400 where pane.kind(at: 15) != .mermaid {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(pane.kind(at: 15) == .mermaid)
    #expect(pane.kind(at: last + 15) == nil)
    editor.moveToOffset(previous)
    for _ in 0..<400 where pane.kind(at: last + 15) != .mermaid {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(pane.kind(at: last + 15) == .mermaid)
    editor.toggleDiagrams(nil)
    try expectVisible(previous)
    let zoom = NSMenuItem()
    zoom.tag = 1
    editor.scaleText(zoom)
    try expectVisible(previous)
    editor.toggleMarkdown(nil)
    try expectVisible(previous)
    let reading = try #require(editor.markdownPreview)
    for _ in 0..<400 where reading.isRendering { try await Task.sleep(for: .milliseconds(5)) }
    try expectVisible(previous)
    editor.toggleReading(nil)
    window.contentView?.layoutSubtreeIfNeeded()
    editor.cancelOperation(nil)
    try expectVisible(previous)
    editor.moveToOffset(end)
    func expectEnd() throws {
        window.contentView?.layoutSubtreeIfNeeded()
        lm.textViewportLayoutController.layoutViewport()
        let range = try #require(lm.textViewportLayoutController.viewportRange)
        #expect(editor.selectedRange().location == end)
        #expect(content.offset(from: content.documentRange.location, to: range.endLocation) == end)
    }
    try expectEnd()
    for palette in [Ink.dusk, Ink.dawn] {
        editor.setPreviewTheme(palette)
        try expectEnd()
    }
    editor.toggleDiagrams(nil)
    try expectEnd()
    #expect(counter.count > 0)
    #expect(counter.count < 50_000)
    #expect(editor.textStorage?.length == end)
}

@Test @MainActor func wideChartKeepsManualDividerAndZoom() async throws {
    let text = try String(contentsOf: examples.appendingPathComponent("同步状态.mmd"), encoding: .utf8)
    let (window, editor) = try openEditor("mmd", text)
    defer { editor.cancelPreview(); window.close() }
    window.setContentSize(NSSize(width: 1200, height: 610))
    let pane = try await openPreview(window, editor: editor)
    let split = try #require(window.contentView as? NSSplitView)
    let source = try #require(split.arrangedSubviews.first)
    #expect(source.frame.width >= 350 && source.frame.width <= 400)
    #expect(pane.userFraction == nil)
    let originalWidth = source.frame.width
    let scale = NSMenuItem()
    scale.tag = 16
    editor.scaleText(scale)
    #expect(source.frame.width > originalWidth)
    #expect(pane.userFraction == nil)
    scale.tag = 0
    editor.scaleText(scale)
    split.layoutSubtreeIfNeeded()
    #expect(abs(source.frame.width - originalWidth) <= 1)
    let view = try #require(pane.subviews.flatMap(\.subviews).compactMap { $0 as? NSScrollView }.first)
    let indicator = try #require(pane.subviews.flatMap(\.subviews).compactMap { $0 as? NSButton }.first { $0.title.hasSuffix("%") })
    let fit = view.magnification
    #expect(fit > 1.25)
    #expect(indicator.title == "\(Int((100 * fit).rounded()))%")
    func checkFit() throws {
        let page = try #require(view.documentView as? MermaidPage)
        let dx = view.contentSize.width - page.frame.width * view.magnification
        let dy = view.contentSize.height - page.frame.height * view.magnification
        // AppKit rounds the split boundary. Both axes must fit, with one filled.
        #expect(abs(min(dx, dy)) <= 1)
        #expect(indicator.title == "\(Int((100 * view.magnification).rounded()))%")
    }
    try checkFit()
    indicator.performClick(nil)
    #expect(indicator.title == "100%")
    indicator.performClick(nil)
    try checkFit()
    pane.scale(by: 1)
    let enlarged = view.magnification
    #expect(enlarged > fit)
    #expect(indicator.title == "\(Int((100 * enlarged).rounded()))%")
    let oldPage = try #require(view.documentView as? MermaidPage)
    oldPage.selectAll(nil)
    let selectedText = try #require(oldPage.selection?.string)
    try #require(window.makeFirstResponder(oldPage))
    editor.setPreviewTheme(2)
    for _ in 0..<400 where pane.displayedPalette != editor.ink.name { try await Task.sleep(for: .milliseconds(5)) }
    #expect(pane.displayedPalette == editor.ink.name)
    let newPage = try #require(view.documentView as? MermaidPage)
    #expect(window.firstResponder === newPage)
    #expect(newPage.selection?.string == selectedText)
    #expect(abs(view.magnification - enlarged) < 0.001)
    pane.scale(by: 0)
    try checkFit()
    split.setPosition(530, ofDividerAt: 0)
    #expect(pane.userFraction != nil)
    var theme = Theme()
    theme.mono = try #require(MonoFont.installed().first { $0.name != nil })
    editor.applyInk(theme)
    #expect(abs(source.frame.width - 530) <= 1)
    editor.toggleDiagrams(nil)
    let reopened = try await openPreview(window, editor: editor)
    #expect(abs(source.frame.width - 530) <= 1)
    #expect(reopened.userFraction != nil)
    window.setContentSize(NSSize(width: 720, height: 500))
    window.contentView?.layoutSubtreeIfNeeded()
    #expect(source.frame.width >= 350)
    #expect(reopened.frame.width >= 350)
    window.setContentSize(NSSize(width: 1200, height: 610))
    window.contentView?.layoutSubtreeIfNeeded()
    #expect(abs(source.frame.width - 530) <= 1)
    #expect(editor.string == text)
}

@Test(arguments: [38, 350, 499, 572]) @MainActor func diagramJumpFinishesLastRow(width: Int) throws {
    let url = examples.appendingPathComponent("图表.md")
    let text = try String(contentsOf: url, encoding: .utf8)
    let (window, editor) = try openEditor("md", text)
    defer { editor.cancelPreview(); window.close() }
    let scroll = try #require(editor.enclosingScrollView)
    scroll.autoresizingMask = [.width]
    editor.toggleDiagrams(nil)
    scroll.setFrameSize(NSSize(width: CGFloat(width), height: 542))
    window.contentView?.layoutSubtreeIfNeeded()
    let manager = try #require(editor.textLayoutManager)
    for block in DiagramBlock.find(in: text, mode: editor.mode).dropFirst() {
        editor.moveToOffset(block.offset, alignTop: true)
        manager.textViewportLayoutController.layoutViewport()
        let bottom = editor.visibleRect.maxY - editor.textContainerOrigin.y
        let fragment = try #require(manager.textLayoutFragment(for: NSPoint(x: 1, y: bottom - 0.5)))
        let y = bottom - fragment.layoutFragmentFrame.minY
        for line in fragment.textLineFragments {
            let rect = line.typographicBounds
            #expect(y <= rect.minY + 0.5 || y >= rect.maxY - 0.5, "\(block.kind)")
        }
        #expect(editor.selectedRange().location == block.offset)
    }
}

@Test @MainActor func longPlainTextReflowsWithoutChangingContent() throws {
    let text = String(repeating: "看海 🌊 07:30 Walk along the shoreline and observe the tide. ", count: 15)
    let (window, editor) = try openEditor("txt", text)
    defer { window.close() }
    let manager = try #require(editor.textLayoutManager)
    let content = try #require(manager.textContentManager)
    var counts: [Int] = []
    for width in [934, 480] {
        window.setContentSize(NSSize(width: width, height: 600))
        window.contentView?.layoutSubtreeIfNeeded()
        manager.ensureLayout(for: content.documentRange)
        let lines = try #require(manager.textLayoutFragment(for: content.documentRange.location)).textLineFragments
        #expect(lines.count > 1)
        #expect(lines.last.map { NSMaxRange($0.characterRange) } == text.utf16.count)
        counts.append(lines.count)
    }
    #expect(counts[0] < counts[1])
    // fitPage controls both dimensions, even before the first resize.
    #expect(editor.textContainer?.widthTracksTextView == false)
    #expect(editor.textContainer?.size.height == .greatestFiniteMagnitude)
    #expect(editor.string == text && editor.wraps && !editor.showsNumbers)
}

@Test @MainActor func narrowSplitKeepsToolbarAndSourceReadable() async throws {
    let text = try String(contentsOf: examples.appendingPathComponent("图表.md"), encoding: .utf8)
    let (window, editor) = try openEditor("md", text)
    defer { editor.cancelPreview(); window.close() }
    window.setContentSize(NSSize(width: 720, height: 600))
    let pane = try await openPreview(window, editor: editor)
    let split = try #require(window.contentView as? NSSplitView)
    func verifyBar() throws {
        split.layoutSubtreeIfNeeded()
        let bar = try #require(pane.subviews.compactMap { $0 as? NSStackView }.first)
        let title = try #require(bar.arrangedSubviews.first as? NSButton)
        let button = bar.arrangedSubviews.compactMap { $0 as? NSButton }.first { !$0.isHidden && $0.title.hasSuffix("%") }
        let hint = bar.arrangedSubviews.compactMap { $0 as? NSTextField }.first { !$0.isHidden }
        #expect((button != nil) == (pane.displayedKind == .mermaid))
        #expect((hint != nil) == (pane.displayedKind == .stl))
        let detail = try #require((button as NSView?) ?? hint)
        #expect(bar.detachedViews.allSatisfy { $0.isHidden })
        #expect(!detail.isHidden && detail.frame.width + 1 >= detail.intrinsicContentSize.width)
        #expect(title.frame.width + 1 >= title.intrinsicContentSize.width)
        #expect(pane.bounds.contains(bar.frame))
    }
    try verifyBar()
    guard MTLCreateSystemDefaultDevice() != nil else { return }
    pane.navigate(by: 3)
    for _ in 0..<400 where pane.displayedKind != .stl { try await Task.sleep(for: .milliseconds(5)) }
    #expect(pane.displayedKind == .stl)
    try verifyBar()
    pane.navigate(by: -3)
    for _ in 0..<400 where pane.displayedKind != .mermaid { try await Task.sleep(for: .milliseconds(5)) }
    #expect(pane.displayedKind == .mermaid)
    try verifyBar()
}

@Test @MainActor func compactWindowResumesItsFrameAfterPreview() throws {
    let (window, editor) = try openEditor("md", "📚\n")
    defer { editor.cancelPreview(); window.close() }
    window.minSize = NSSize(width: 460, height: 300)
    for size in [NSSize(width: 460, height: 300), NSSize(width: 820, height: 300)] {
        window.setFrame(NSRect(origin: .zero, size: size), display: false)
        window.center()
        let initial = window.frame
        for mode in [0, 1] {
            if mode == 0 { editor.toggleMarkdown(nil) } else { editor.toggleDiagrams(nil) }
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(window.frame.width >= 720 && window.frame.height >= 320)
            #expect(window.frame.maxY == initial.maxY)
            #expect(editor.dismissPreview())
            #expect(window.frame == initial)
        }
    }
}

@Test @MainActor func focusAndPreviewPreserveCompactDocumentGeometry() throws {
    _ = NSApplication.shared
    let document = LeafDocument()
    document.makeWindowControllers()
    defer { document.close() }
    let window = try #require(document.presentationWindow)
    let editor = try #require(document.editor)
    editor.selectMode(1)
    editor.replaceContents(with: try Source(Data("# Title\n\nA 🌿 note".utf8)))
    let selection = NSRange(location: 2, length: 5)
    editor.setSelectedRange(selection)
    window.setFrame(NSRect(x: 0, y: 0, width: 460, height: 300), display: false)
    window.center()
    let compact = window.frame
    for split in [false, true] {
        if split { editor.toggleMarkdown(nil) }
        let frame = window.frame
        #expect(frame.size == window.minSize)
        editor.setPreviewTheme(Ink.dusk)
        #expect(window.frame == frame)
        let wasVisible = try #require(window.toolbar).isVisible
        editor.toggleFocusView(nil)
        #expect(window.toolbar == nil)
        #expect(window.frame == frame)
        #expect(editor.dismissPreview())
        #expect(window.toolbar?.isVisible == wasVisible)
        editor.setPreviewTheme(Ink.dawn)
        #expect(window.frame == frame)
        if split { #expect(editor.dismissPreview()) }
        #expect(window.frame == compact)
        #expect(editor.selectedRange() == selection)
        #expect(window.firstResponder === editor)
    }
}
