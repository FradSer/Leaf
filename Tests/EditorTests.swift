import AppKit
import PDFKit
import Testing
@testable import Leaf

@MainActor func openEditor(_ suffix: String, _ text: String,
                           storageDelegate: NSTextContentStorageDelegate? = nil) throws -> (NSWindow, LeafEditor) {
    _ = NSApplication.shared
    let url = URL(fileURLWithPath: "/tmp/Leaf-test.\(suffix)")
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.isRestorable = false
    window.tabbingMode = .disallowed
    window.animationBehavior = .none
    let root = try #require(window.contentView)
    let scroll = LeafScroll(frame: root.bounds)
    scroll.autoresizingMask = [.width, .height]
    root.addSubview(scroll)
    let editor = LeafEditor(usingTextLayoutManager: true)
    editor.install(in: window, root: root, scroll: scroll, modeID: Mode.detect(url), preview: 0)
    if let storageDelegate {
        let storage = try #require(editor.textLayoutManager?.textContentManager as? NSTextContentStorage)
        storage.delegate = storageDelegate
    }
    editor.replaceContents(with: try Source(Data(text.utf8)))
    // Establish focus and the first viewport without starting a window event loop.
    window.initialFirstResponder = editor
    window.makeFirstResponder(editor)
    root.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    CATransaction.flush()
    editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
    return (window, editor)
}

@MainActor private func foreground(_ layout: NSTextLayoutManager, at offset: Int) -> NSColor? {
    guard let content = layout.textContentManager else { return nil }
    var color: NSColor?
    layout.enumerateRenderingAttributes(from: content.documentRange.location, reverse: false) { _, attributes, r in
        let lo = content.offset(from: content.documentRange.location, to: r.location)
        let hi = content.offset(from: content.documentRange.location, to: r.endLocation)
        if lo <= offset, offset < hi {
            color = attributes[.foregroundColor] as? NSColor
            return false
        }
        return true
    }
    return color
}

@Test @MainActor func palettesOnlyChangeRendering() throws {
    for mode in ["txt", "swift", "md", "json"] {
        let (window, editor) = try openEditor(mode, "sample\nmore text")
        defer { window.close() }
        let layout = try #require(editor.textLayoutManager)
        let storage = try #require(editor.textStorage)
        let snapshot = NSAttributedString(attributedString: storage)
        editor.setSelectedRange(NSRange(location: 1, length: 3))
        for i in [Ink.dusk, 9, 7, Ink.dawn] {
            editor.setPreviewTheme(i)
            layout.textViewportLayoutController.layoutViewport()
            #expect(foreground(layout, at: 7) == Ink.all[i].colors[1])
            #expect(storage.isEqual(to: snapshot))
            #expect(editor.selectedRange() == NSRange(location: 1, length: 3))
        }
        editor.insertText("文", replacementRange: editor.selectedRange())
        layout.textViewportLayoutController.layoutViewport()
        #expect(foreground(layout, at: 1) == Ink.all[Ink.dawn].colors[1])
        #expect(editor.string == "s文le\nmore text")
    }
}

@Test @MainActor func horizontalScrollTintsTheRevealedPartOfWideLines() throws {
    let text = String(repeating: "let point = 123; ", count: 780)
    let (window, editor) = try openEditor("swift", text)
    defer { window.close() }
    let layout = try #require(editor.textLayoutManager)
    try #require(!editor.wraps && editor.lines.length > 8192)
    let last = (text as NSString).range(of: "123", options: .backwards).location
    for (offset, role) in [(0, 4), (last, 6), (0, 4)] {
        editor.moveToOffset(offset)
        window.contentView?.layoutSubtreeIfNeeded()
        layout.textViewportLayoutController.layoutViewport()
        editor.layoutSubtreeIfNeeded()
        #expect(foreground(layout, at: offset) == editor.ink.colors[role])
    }
}

@Test @MainActor func wrappedJSONUsesDisplayColorsWithoutEditingSource() throws {
    let row = #"{"coast":"海岸","ready":true,"tide":4.2}"#
    let text = "[" + String(repeating: row + ",", count: 1024) + row + "]"
    let (window, editor) = try openEditor("json", text)
    defer { window.close() }
    let layout = try #require(editor.textLayoutManager)
    let content = try #require(layout.textContentManager)
    let storage = try #require(editor.textStorage)
    let saved = NSAttributedString(attributedString: storage)
    let container = try #require(editor.textContainer)
    let ruler = try #require(editor.enclosingScrollView?.verticalRulerView)
    func columnWidth() -> CGFloat { container.size.width + 2 * editor.textContainerInset.width }
    let originalWidth = columnWidth()
    editor.toggleNumbers(nil)
    #expect(abs(columnWidth() - originalWidth - ruler.ruleThickness) <= 1)
    editor.toggleNumbers(nil)
    #expect(abs(columnWidth() - originalWidth) <= 1)
    let middle = (1 + row.utf16.count) * 512 + 1
    editor.moveToOffset(middle)
    for palette in [Ink.dusk, Ink.dawn] {
        editor.setPreviewTheme(palette)
        window.contentView?.layoutSubtreeIfNeeded()
        layout.textViewportLayoutController.layoutViewport()
        for (word, role) in [("coast", 3), ("海岸", 5), ("true", 4), ("4.2", 6)] {
            let offset = middle + (row as NSString).range(of: word).location
            let location = try #require(content.location(content.documentRange.location, offsetBy: offset))
            var paragraph: NSTextParagraph?
            _ = content.enumerateTextElements(from: location) { paragraph = $0 as? NSTextParagraph; return false }
            let element = try #require(paragraph)
            let range = try #require(element.elementRange)
            let i = content.offset(from: range.location, to: location)
            let color = element.attributedString.attribute(.foregroundColor, at: i, effectiveRange: nil) as? NSColor
            #expect(color == Ink.all[palette].colors[role])
            #expect(element.attributedString.length <= 322)
        }
    }
    let unchanged = storage.isEqual(to: saved)
    #expect(unchanged && editor.selectedRange().location == middle)
}

@Test @MainActor func JSONColorAfterUnicodeBreaks() throws {
    let s = "[\"a\u{2028}true\u{2029}null\u{85}42\",false]"
    let (window, editor) = try openEditor("json", s)
    defer { window.close() }
    window.contentView?.layoutSubtreeIfNeeded()
    let layout = try #require(editor.textLayoutManager)
    layout.textViewportLayoutController.layoutViewport()
    for (token, role) in [("true", 5), ("null", 5), ("42", 5), ("false", 4)] {
        let offset = (s as NSString).range(of: token).location
        #expect(foreground(layout, at: offset) == editor.ink.colors[role])
    }
}

@Test @MainActor func previewRepaintsExistingText() async throws {
    let text = "# 路线\n\n~~~mermaid\nflowchart TD\n  A --> B\n~~~\n"
        + String(repeating: "海岸线\n", count: 55) + "~~~mermaid\nsequenceDiagram\nA->>B: Hi\n~~~\n"
    let (window, editor) = try openEditor("md", text)
    defer { window.close() }
    let root = try #require(window.contentView)
    let layout = try #require(editor.textLayoutManager)
    let first = (text as NSString).range(of: "flowchart")
    let second = (text as NSString).range(of: "sequenceDiagram")

    func checkColor(_ keyword: NSRange, palette: Int) async throws {
        for _ in 0..<200 {
            if foreground(layout, at: keyword.location) == Ink.all[palette].colors[4] { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("No matching keyword color at UTF-16 offset \(keyword.location), palette \(palette)")
    }

    layout.textViewportLayoutController.layoutViewport()
    editor.toggleDiagrams(nil)
    let split = try #require(window.contentView as? NSSplitView)
    split.layoutSubtreeIfNeeded()
    layout.textViewportLayoutController.layoutViewport()
    for i in Array(Ink.all.indices) + [3] {
        if i != 0 { editor.setPreviewTheme(i) }
        try await checkColor(first, palette: i)
    }
    for location in [second, first] {
        editor.moveToOffset(location.location)
        layout.textViewportLayoutController.layoutViewport()
        try await checkColor(location, palette: 3)
    }
    editor.toggleDiagrams(nil)
    #expect(window.contentView === root)
    #expect(foreground(layout, at: first.location) != Ink.all[3].colors[4])
    #expect(editor.string.utf8.elementsEqual(text.utf8))
    #expect(editor.textLayoutManager === layout)
}

@Test @MainActor func previewColorsOverlappingViewports() async throws {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Examples/图表.md")
    let text = try String(contentsOf: url, encoding: .utf8)
    let (window, editor) = try openEditor("md", text)
    defer { editor.cancelPreview(); window.close() }
    let layout = try #require(editor.textLayoutManager)
    func offset(_ token: String) -> Int { (text as NSString).range(of: token).location }
    let content = try #require(layout.textContentManager)
    layout.ensureLayout(for: content.documentRange)
    layout.textViewportLayoutController.layoutViewport()
    editor.toggleDiagrams(nil)
    window.contentView?.layoutSubtreeIfNeeded()
    layout.textViewportLayoutController.layoutViewport()
    for _ in 0..<200 {
        if foreground(layout, at: offset("flowchart")) == editor.ink.colors[4] { break }
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(foreground(layout, at: offset("flowchart")) == editor.ink.colors[4])
    // Model plain fragments prefetched beyond the viewport before the scan finished.
    let start = try #require(layout.textViewportLayoutController.viewportRange?.endLocation)
    let tail = try #require(NSTextRange(location: start, end: content.documentRange.endLocation))
    layout.setRenderingAttributes([:], for: tail)
    for fence in ["geojson", "mermaid", "geojson"] {
        editor.moveToOffset(offset("```" + fence), alignTop: true)
        editor.needsLayout = true
        window.contentView?.layoutSubtreeIfNeeded()
        guard fence == "geojson" else { continue }
        for (token, role) in [("FeatureCollection", 5), ("properties", 3), ("起点", 5),
                              ("Point", 5), ("113.9498", 6), ("LineString", 5), ("113.976", 6)] {
            #expect(foreground(layout, at: offset(token)) == editor.ink.colors[role], "\(token)")
        }
    }
    #expect(editor.string == text)
}

@Test @MainActor func codeIndentationAndLineEndings() throws {
    for (suffix, newline, expected) in [("swift", "\r\n", "\t  "), ("json", "\n", "\t  "),
                                       ("md", "\r", ""), ("txt", "\n", "")] {
        let text = "线路🌿" + newline + "\t  记录"
        let (window, editor) = try openEditor(suffix, text)
        defer { window.close() }
        editor.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
        editor.insertNewline(nil)
        #expect(editor.string.utf8.elementsEqual((text + newline + expected).utf8))
        #expect(editor.lines.count == 3)
        #expect(editor.selectedRange().location == editor.lines.length)
    }
}

@Test @MainActor func changeModePreservesContent() throws {
    let text = "# 标题\n\nHello 🌿\n"
    let (window, editor) = try openEditor("md", text)
    defer { window.close() }
    let selection = (text as NSString).range(of: "Hello")
    editor.setSelectedRange(selection)
    for ext in ["swift", "txt", "json", "md"] {
        editor.selectMode(Mode.detect(URL(fileURLWithPath: "/tmp/draft." + ext)))
        let style = editor.textStorage?.attribute(.paragraphStyle, at: selection.location, effectiveRange: nil) as? NSParagraphStyle
        #expect(style?.lineSpacing == (editor.mode.writing ? 7 : 4))
        #expect(editor.string.utf8.elementsEqual(text.utf8))
        #expect(editor.selectedRange() == selection)
        #expect(editor.textLayoutManager != nil)
    }
}

@Test @MainActor func rulerStopsAtViewportEvenWithUnreliableFrames() throws {
    let (window, editor) = try openEditor("log", String(repeating: "INFO task\n", count: 4_096))
    defer { window.close() }
    let layout = try #require(editor.textLayoutManager)
    let content = try #require(layout.textContentManager)
    let ruler = try #require(editor.enclosingScrollView?.verticalRulerView as? LineNumbers)
    window.contentView?.layoutSubtreeIfNeeded()
    layout.textViewportLayoutController.layoutViewport()
    let viewport = try #require(layout.textViewportLayoutController.viewportRange)
    let end = content.offset(from: content.documentRange.location, to: viewport.endLocation)
    #expect(end > 0 && end < editor.lines.length)
    var validated = 0
    layout.renderingAttributesValidator = { _, _ in validated += 1 }
    layout.invalidateRenderingAttributes(for: content.documentRange)
    let bitmap = try #require(ruler.bitmapImageRepForCachingDisplay(in: ruler.bounds))
    let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    // Force the geometric stop to be ineffective, as for a stream of zero frames.
    ruler.draw(NSRect(x: 0, y: 0, width: ruler.bounds.width, height: 1_000_000))
    #expect(validated <= editor.lines.line(at: end) + 2)
}

@Test @MainActor func mermaidSelection() async throws {
    let result = try await RenderedDiagram.make(.mermaid, source: "flowchart LR\n Alpha --> Beta", theme: .init(prefersDark: false))
    guard case let .vector(data, _) = result else { Issue.record("Expected a Mermaid page"); return }
    let view = try #require(MermaidPage(data: data))
    #expect(!view.bounds.isEmpty)
    view.selectAll(nil)
    let selection = try #require(view.selection?.string)
    #expect(selection.contains("Alpha") && selection.contains("Beta"))
}

private final class LayoutCounter: NSObject, NSTextLayoutManagerDelegate {
    var count = 0
    func textLayoutManager(_ textLayoutManager: NSTextLayoutManager,
                           textLayoutFragmentFor location: any NSTextLocation,
                           in textElement: NSTextElement) -> NSTextLayoutFragment {
        count += 1
        return NSTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
    }
}

@Test @MainActor func midLineEditKeepsLayoutLocal() async throws {
    let text = "{\"frames\":  [" + String(repeating: "12,", count: 349_520) + "0]}"
    let (window, editor) = try openEditor("json", text)
    defer { window.close() }
    let layout = try #require(editor.textLayoutManager)
    let counter = LayoutCounter()
    layout.delegate = counter
    func flush() {
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
    }
    window.makeFirstResponder(editor)
    flush()
    var peak = 0
    for batch in 0...1 {
        editor.moveToOffset(batch * editor.lines.length / 2)
        flush()
        for i in 0..<16 {
            counter.count = 0
            editor.insertText(i.isMultiple(of: 4) ? "文" : "a", replacementRange: editor.selectedRange())
            flush()
            peak = max(peak, counter.count)
            try await Task.sleep(for: .milliseconds(2))
        }
    }
    // This document contains 2,048 slices. Detect a prefix walk without a timing limit.
    #expect(peak > 0)
    #expect(peak < 256)
}

@Test(arguments: [true, false]) @MainActor func tailEditingKeepsTheNewLineVisible(unicode: Bool) throws {
    let prefix = unicode ? String(repeating: "天光、潮汐、候鸟与桥下的倒影 🌅 ", count: 390_000)
                         : String(repeating: "x", count: LineMap.largeSize)
    let source = "[\"" + prefix + "\",\n" + String(repeating: "{\"ok\":true},\n", count: 5_000) + "0]\n"
    let (window, editor) = try openEditor("json", source)
    defer { window.close() }
    #expect(editor.lines.count == 5_003)
    let layout = try #require(editor.textLayoutManager)
    let content = try #require(layout.textContentManager)
    let counter = LayoutCounter()
    layout.delegate = counter
    window.contentView?.layoutSubtreeIfNeeded()
    editor.moveToOffset(editor.lines.length)
    layout.textViewportLayoutController.layoutViewport()
    for letter in ["文", "a"] {
        counter.count = 0
        editor.insertText(letter, replacementRange: editor.selectedRange())
        window.contentView?.layoutSubtreeIfNeeded()
        layout.textViewportLayoutController.layoutViewport()
        let range = try #require(layout.textViewportLayoutController.viewportRange)
        #expect(content.offset(from: content.documentRange.location, to: range.endLocation) == editor.lines.length)
        #expect(editor.selectedRange().location == editor.lines.length)
        #expect(counter.count < 256)
    }
    #expect(editor.textStorage?.mutableString.substring(from: source.utf16.count) == "文a")
}

@Test(arguments: [true, false]) @MainActor func undoInSlicedParagraphKeepsViewport(unicode: Bool) throws {
    let prefix = unicode ? String(repeating: "落日 🌅 ", count: 1_200_000)
                         : String(repeating: "x", count: LineMap.largeSize)
    let source = "[\"" + prefix + "\",\r\n" + String(repeating: "{\"ok\":true},\n", count: 5_000) + "0]\n"
    let (window, editor) = try openEditor("json", source)
    defer { window.close() }
    let doc = LeafDocument()
    editor.delegate = doc
    defer { withExtendedLifetime(doc) {} }
    let undo = try #require(editor.undoManager)
    undo.groupsByEvent = false
    let layout = try #require(editor.textLayoutManager)
    let content = try #require(layout.textContentManager)
    let counter = LayoutCounter()
    layout.delegate = counter
    func flush() {
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
    }
    window.makeFirstResponder(editor)
    flush()
    for location in [0, prefix.utf16.count / 2 + 16] {
        editor.moveToOffset(location)
        flush()
        undo.beginUndoGrouping()
        editor.insertText("文aaa文aaa文aaa文aaa", replacementRange: editor.selectedRange())
        editor.breakUndoCoalescing()
        undo.endUndoGrouping()
        flush()
    }
    editor.moveToOffset(editor.lines.length)
    flush()
    for redo in [false, false, true, true, false, false] {
        counter.count = 0
        if redo { undo.redo() } else { undo.undo() }
        flush()
        let range = try #require(layout.textViewportLayoutController.viewportRange)
        #expect(content.offset(from: content.documentRange.location, to: range.endLocation) == editor.lines.length)
        #expect(editor.selectedRange().location == editor.lines.length)
        #expect(counter.count < 2_000)
    }
    // Scroll away from the caret. The same passage should still be in view
    // after several pairs of history operations above it.
    editor.scrollRangeToVisible(NSRange(location: prefix.utf16.count * 3 / 4, length: 0))
    flush()
    let before = try #require(layout.textViewportLayoutController.viewportRange)
    let center = content.offset(from: content.documentRange.location, to: before.location)
        + content.offset(from: before.location, to: before.endLocation) / 2
    #expect(center < prefix.utf16.count)
    for _ in 0..<3 {
        undo.redo()
        flush()
        undo.undo()
        flush()
        let range = try #require(layout.textViewportLayoutController.viewportRange)
        #expect(content.offset(from: content.documentRange.location, to: range.location) <= center)
        #expect(center <= content.offset(from: content.documentRange.location, to: range.endLocation))
        #expect(editor.selectedRange().location == editor.lines.length)
    }
    let storage = try #require(editor.textStorage as? PagedStorage)
    #expect(storage.data(bom: false) == Data(source.utf8))
}

@Test @MainActor func singleLineLayoutAfterEdits() throws {
    let text = String(repeating: "x", count: 511) + "👩🏽‍💻" + String(repeating: "z", count: 20_000)
    let (window, editor) = try openEditor("json", text)
    defer { window.close() }
    let layout = try #require(editor.textLayoutManager)
    let storage = try #require(layout.textContentManager as? LeafStorage)
    func verify(_ expected: String) {
        var rendered = ""
        _ = layout.enumerateTextLayoutFragments(from: storage.documentRange.location, options: [.ensuresLayout]) { fragment in
            rendered += (fragment.textElement as? NSTextParagraph)?.attributedString.string ?? ""
            return true
        }
        #expect(rendered.utf8.elementsEqual(expected.utf8))
        #expect(editor.string.utf8.elementsEqual(expected.utf8))
    }
    var current = text
    verify(current)
    for (range, insert) in [(NSRange(location: 511, length: "👩🏽‍💻".utf16.count), "文"),
                            (NSRange(location: 511, length: 1), "叶"),
                            (NSRange(location: 512, length: 0), "\r\n"),
                            (NSRange(location: 512, length: 2), ""),
                            (NSRange(location: 1, length: 0), "首行\r\n"),
                            (NSRange(location: 20_510, length: 0), "\r\n尾行"),
                            (NSRange(location: 2, length: 4), "跨行🌿"),
                            (NSRange(location: 510, length: 1), "e\u{301}")] {
        editor.setSelectedRange(range)
        editor.insertText(insert, replacementRange: range)
        current = (current as NSString).replacingCharacters(in: range, with: insert)
        #expect(editor.selectedRange().location == range.location + insert.utf16.count)
        verify(current)
    }
}

@Test @MainActor func replaceLargeDocumentAndIndentUsingIndex() throws {
    let (window, editor) = try openEditor("swift", "let a = 1\n")
    defer { window.close() }
    let layout = try #require(editor.textLayoutManager)
    let row = "\t  let number = 42\r\n"
    let font = try #require(editor.font)
    let text = String(repeating: row, count: LineMap.largeSize / row.utf8.count + 1)
    let source = try Source(Data(text.utf8))
    #expect(source.usePages)
    editor.replaceContents(with: source)
    // Avoid rendering a multi-megabyte attributed string in failure diagnostics.
    let paged = editor.textStorage is PagedStorage
    #expect(paged)
    #expect(editor.lines.count == text.utf16.count / row.utf16.count + 1)
    let offset = text.utf16.count - 2
    editor.setSelectedRange(NSRange(location: offset, length: 0))
    editor.insertNewline(nil)
    let span = NSRange(location: offset, length: editor.selectedRange().location - offset)
    #expect(editor.textStorage?.mutableString.substring(with: span) == "\r\n\t  ")
    #expect(editor.selectedRange().location == offset + 5)
    #expect(editor.lines.length == text.utf16.count + 5)
    let restored = "let name = \"叶🌿\"\n\nlet x = 1\n"
    editor.replaceContents(with: try Source(Data(restored.utf8)))
    let stillPaged = editor.textStorage is PagedStorage
    #expect(!stillPaged)
    #expect(editor.textLayoutManager === layout)
    #expect(editor.string == restored)
    #expect(editor.lines.count == 4)
    editor.setSelectedRange(NSRange(location: 0, length: 0))
    editor.insertText("a\n", replacementRange: editor.selectedRange())
    #expect(editor.lines.count == 5)
    #expect(editor.string == "a\n" + restored)
    #expect(editor.textStorage?.attribute(.font, at: 2, effectiveRange: nil) as? NSFont == font)
}

@Test @MainActor func largeParagraphAfterSplices() throws {
    let head = String(repeating: "x", count: LineMap.largeSize + 49)
    let (window, editor) = try openEditor("json", head + "\r\nnext\n")
    defer { window.close() }
    let layout = try #require(editor.textLayoutManager)
    let storage = try #require(layout.textContentManager as? LeafStorage)
    #expect(editor.lines.count == 3)
    func part(at offset: Int, endsWith: String) throws {
        let origin = storage.documentRange.location
        let anchor = try #require(storage.location(origin, offsetBy: offset))
        var checked = false
        _ = storage.enumerateTextElements(from: anchor) { element in
            guard let p = element as? NSTextParagraph, let r = p.elementRange else { return false }
            let start = storage.offset(from: origin, to: r.location)
            let value = p.attributedString.string
            #expect(start <= offset && offset < start + value.utf16.count)
            #expect(value.utf16.count <= 514)
            #expect(value.hasSuffix(endsWith))
            checked = true
            return false
        }
        #expect(checked)
    }
    var tail = head.utf16.count
    try part(at: tail, endsWith: "x\r\n")
    editor.insertText("🌿", replacementRange: NSRange(location: 513, length: 0))
    tail += 2
    try part(at: tail + 1, endsWith: "x\r\n")
    editor.insertText("\n", replacementRange: NSRange(location: 19, length: 0))
    tail += 1
    try part(at: 0, endsWith: "x\n")
    try part(at: tail, endsWith: "x\r\n")
    editor.insertText("z", replacementRange: NSRange(location: tail, length: 2))
    try part(at: tail + 1, endsWith: "znext\n")
    #expect(editor.lines.length == tail + 6)
}

@Test @MainActor func longMarkdownKeepsHeadings() throws {
    let text = "# 标题\n" + String(repeating: "s", count: 20_000) + "\n## 二级\n"
    let (window, editor) = try openEditor("md", text)
    defer { window.close() }
    let layout = try #require(editor.textLayoutManager)
    let storage = try #require(layout.textContentManager as? LeafStorage)
    var sizes = [CGFloat]()
    _ = storage.enumerateTextElements(from: nil) { element in
        if let text = (element as? NSTextParagraph)?.attributedString, text.string.hasPrefix("#"),
           let font = text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont {
            sizes.append(font.pointSize)
        }
        return true
    }
    try #require(sizes.count == 2)
    #expect(sizes[0] > sizes[1] && sizes[1] > 18)
    #expect(editor.string.utf8.elementsEqual(text.utf8))
}

@Test @MainActor func pastingOrJoiningLongLinesUsesBoundedLayout() throws {
    let segment = String(repeating: "x", count: 8_193)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    for sample in [segment + segment, String(repeating: "中文", count: 4096)] {
        let original = "{}\r\n"
        let (window, editor) = try openEditor("json", original)
        defer { window.close() }
        window.makeFirstResponder(editor)
        let doc = LeafDocument()
        editor.delegate = doc
        let undo = try #require(editor.undoManager)
        undo.groupsByEvent = false
        editor.moveToOffset(1)
        board.clearContents()
        board.setString(sample, forType: .string)
        undo.beginUndoGrouping()
        #expect(editor.readSelection(from: board, type: .string))
        editor.breakUndoCoalescing()
        undo.endUndoGrouping()
        #expect(editor.wraps)
        #expect(editor.selectedRange().location == 1 + sample.utf16.count)
        #expect(editor.string.utf8.elementsEqual(("{" + sample + "}\r\n").utf8))
        undo.undo()
        #expect(editor.string.utf8.elementsEqual(original.utf8))
        undo.redo()
        #expect(editor.string.utf8.elementsEqual(("{" + sample + "}\r\n").utf8))
        withExtendedLifetime(doc) {}
    }

    let rows = segment + "\r\n" + segment
    let (window, editor) = try openEditor("json", rows)
    defer { window.close() }
    #expect(!editor.wraps)
    editor.insertText("", replacementRange: NSRange(location: segment.utf16.count, length: 2))
    #expect(editor.wraps)
    #expect(editor.string.utf8.elementsEqual((segment + segment).utf8))
}

@Test @MainActor func manyShortLinesAndExplicitWrapChoice() throws {
    let (window, editor) = try openEditor("json", "")
    defer { window.close() }
    editor.insertText(String(repeating: "42,\n", count: 5000), replacementRange: editor.selectedRange())
    #expect(!editor.wraps)
    editor.toggleWrap(nil)
    editor.toggleWrap(nil)
    editor.insertText(String(repeating: "a", count: 17_000), replacementRange: editor.selectedRange())
    #expect(!editor.wraps)
}

@Test @MainActor func wrapThresholdIncludesUTF8OnBothSidesOfTheEdit() throws {
    let cjk = String(repeating: "叶", count: 2800)
    let (first, editor) = try openEditor("swift", cjk + "\r\n" + cjk)
    defer { first.close() }
    editor.insertText("", replacementRange: NSRange(location: cjk.utf16.count, length: 2))
    #expect(editor.wraps)
    let ascii = String(repeating: "q", count: LeafStorage.threshold)
    let (second, code) = try openEditor("swift", ascii + "\r\n")
    defer { second.close() }
    code.insertText("x", replacementRange: NSRange(location: 0, length: 1))
    #expect(!code.wraps)
    code.insertText("x", replacementRange: NSRange(location: 0, length: 0))
    #expect(code.wraps)
}

@Test @MainActor func pastedLineSpansLargeDocument() throws {
    let row = String(repeating: "x", count: 8500)
    let long = String(repeating: "let x = 10\n", count: 1_530_000) + row + "\r\n" + row
    let (window, editor) = try openEditor("swift", long)
    defer { window.close() }
    try #require(editor.lines.count == 1_530_002 && !editor.wraps)
    let position = editor.lines.length - row.utf16.count - 2
    editor.moveToOffset(position)
    editor.insertText("", replacementRange: NSRange(location: position, length: 2))
    #expect(editor.wraps)
    #expect(editor.lines.length == long.utf16.count - 2)
}

@Test @MainActor func literalHeadingsFollowTheSurroundingFence() throws {
    let source = "# Real\r\n~~~~sh\r\n# literal\r\n~~~\r\n# also literal\r\n~~~~\r\n# Last\r\n"
    let (window, editor) = try openEditor("md", source)
    defer { window.close() }
    let layout = try #require(editor.textLayoutManager)
    let storage = try #require(layout.textContentManager)
    let normal = try #require(editor.font).pointSize
    func styled() -> [Bool] {
        var result = [Bool]()
        layout.textViewportLayoutController.layoutViewport()
        _ = storage.enumerateTextElements(from: nil) { element in
            if let t = (element as? NSTextParagraph)?.attributedString, t.string.hasPrefix("#"),
               let font = t.attribute(.font, at: 0, effectiveRange: nil) as? NSFont {
                result.append(font.pointSize > normal)
            }
            return true
        }
        return result
    }
    let point = (source as NSString).range(of: "# literal").location
    #expect(styled() == [true, false, false, true])
    #expect(foreground(layout, at: point) == editor.ink.colors[1])
    let open = (source as NSString).range(of: "~~~~sh")
    editor.insertText("normal", replacementRange: open)
    #expect(styled() == [true, true, false, true])
    #expect(foreground(layout, at: point) == editor.ink.colors[3])
    editor.insertText("~~~~sh", replacementRange: open)
    #expect(styled() == [true, false, false, true])
    #expect(foreground(layout, at: point) == editor.ink.colors[1])
    #expect(editor.string.utf8.elementsEqual(source.utf8))
}
