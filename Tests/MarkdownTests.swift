import AppKit
import Testing
@testable import Leaf

private let specimen = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Tools/Fixtures/Comprehensive.md")

private func markdown(_ source: String, width: CGFloat = 648, theme: Int = 0) async throws -> sending ReadingCopy {
    let page = MarkdownPage(source as NSString, near: 0)
    return try await MarkdownStyle(ink: Ink.all[theme], size: 18, width: width,
                                   directory: specimen.deletingLastPathComponent()).render(page)
}

@Test func markdownDocumentIncludesAllSupportedDiagrams() async throws {
    let source = try String(contentsOf: specimen, encoding: .utf8)
    let output = try await markdown(source)
    let text = output.text.string
    let full = NSRange(location: 0, length: output.text.length)
    var diagrams = [(DiagramKind, String, Int)]()
    var images = [String]()
    output.text.enumerateAttribute(.attachment, in: full) { value, _, _ in
        guard let media = value as? MarkdownMedia else { return }
        switch media.content {
        case .diagram(let kind, let body): diagrams.append((kind, body, media.sourceOffset))
        case .image(let url, _): images.append(url.lastPathComponent)
        }
    }
    let original = DiagramBlock.find(in: source, mode: Mode.all[1])
    #expect(diagrams.map { $0.0 } == [.mermaid, .mermaid, .geojson, .topojson, .stl])
    #expect(diagrams.map { $0.2 } == original.map(\.offset))
    #expect(images == ["Leaf-Light.png"])
    #expect(text.contains("东堤上空气象云图"))
    #expect(text.contains("```mermaid") && text.contains("Draft --> Review"))
    #expect(!text.contains("solid beacon"))
    for (kind, input, _) in diagrams {
        _ = try await RenderedDiagram.make(kind, source: input, theme: Ink.all[0].diagramTheme)
    }
    #expect(text.hasSuffix("LEAF-END"))
    #expect(output.headings["field-notes"] != nil && output.headings["appendix"] != nil)
    #expect(output.headings.count >= 14)
    #expect(output.headings["note-1"] != nil && output.headings["reference-1"] != nil)
    #expect(!text.contains("[^correction]") && text.contains("[1]: 复核员"))
    #expect(text.contains("原片 | 复核") && text.contains("👩‍💻") && text.contains("🧑🏽‍🔬"))
    #expect(text.contains("☑") && text.contains("☐"))
    #expect(text.contains("Café") && text.utf8.contains(0xcc))
    #expect(text.contains("相差两秒。 回看画面"))
    #expect(text.contains("🧑🏽‍🔬\n复核员"))
    #expect(text.contains("<details>") && text.contains("Field copy"))
    func attribute(_ key: NSAttributedString.Key, at phrase: String) throws -> Any? {
        let index = (text as NSString).range(of: phrase).location
        try #require(index != NSNotFound)
        return output.text.attribute(key, at: index, effectiveRange: nil)
    }
    #expect(try attribute(.strikethroughStyle, at: "143 cm") as? Int == 1)
    #expect(try attribute(.obliqueness, at: "原始读数") != nil)
    #expect(try attribute(.leafQuoteDepth, at: "浪尖掠过") as? Int == 1)
    #expect(try attribute(.leafQuoteDepth, at: "同一机位的第二张") as? Int == 2)
    #expect(try (attribute(.link, at: "现场记录") as? URL)?.relativeString == "#field-notes")
    #expect(try attribute(.foregroundColor, at: "let readings") as? NSColor == Ink.all[0].colors[4])
    #expect(try attribute(.foregroundColor, at: "\"transect\"") as? NSColor == Ink.all[0].colors[3])
}

@Test func markdownTablesLinksAndBoundaries() async throws {
    let sample = """
    Name | Value | Note
    :-- | --: | :--:
    A | | final
    B | **7.8** | local

    [A](https://example.com) [B](javascript:example) [C](file:///tmp/a)

    ![outside](../test.png) ![server](https://example.invalid/test.png)
    """
    let normal = try await markdown(sample)
    #expect(normal.text.string.contains("A\t\tfinal"))
    let compact = try await markdown(sample, width: 90, theme: 3)
    #expect(compact.text.string.contains("Note  final"))
    #expect(compact.text.string.contains("Value  7.8"))
    #expect(!normal.hasMedia)
    var links = [String]()
    normal.text.enumerateAttribute(.link, in: NSRange(location: 0, length: normal.text.length)) { value, _, _ in
        if let url = value as? URL { links.append(url.absoluteString) }
    }
    #expect(links == ["https://example.com", "https://example.invalid/test.png"])
}

@Test func markdownTasksRequireLiteralSourceMarkers() async throws {
    let sample = """
    - [x] **done**
    - [ ]\tpending
    - [X]\t🌊
    - \\[x\\] escaped
    - `[ ]` code
    - **[X] styled**
    - [[x] linked](https://example.invalid/)
    """
    let text = try await markdown(sample).text
    #expect(text.string == "☑\tdone\n☐\tpending\n☑\t🌊\n•\t[x] escaped\n•\t[ ] code\n•\t[X] styled\n•\t[x] linked")
    let plain = text.string as NSString
    let code = plain.range(of: "[ ] code")
    let link = plain.range(of: "[x] linked")
    try #require(code.location != NSNotFound && link.location != NSNotFound)
    #expect(text.attribute(.backgroundColor, at: code.location, effectiveRange: nil) != nil)
    #expect(text.attribute(.link, at: link.location, effectiveRange: nil) != nil)
}

@Test func markdownParentContinuationsAndQuotedTasks() async throws {
    let sample = "1. Parent\n   - Child\n\n   Continued\n2. Next\n\n> > - [x] Nested\n> > - Item"
    let text = try await markdown(sample).text
    #expect(text.string == "1.\tParent\n◦\tChild\nContinued\n2.\tNext\n☑\tNested\n•\tItem")
    let plain = text.string as NSString
    let continuation = plain.range(of: "Continued")
    try #require(continuation.location != NSNotFound)
    let style = text.attribute(.paragraphStyle, at: continuation.location, effectiveRange: nil) as? NSParagraphStyle
    #expect((style?.headIndent ?? 0) > 0 && style?.firstLineHeadIndent == style?.headIndent)
    for marker in ["☑", "•"] {
        let offset = plain.range(of: marker).location
        try #require(offset != NSNotFound)
        #expect(text.attribute(.leafQuoteDepth, at: offset, effectiveRange: nil) as? Int == 2)
    }
}

@Test func markdownCodeAndTablesInContainers() async throws {
    let source = """
    1. ~~~swift
       let x = 1
       ~~~
    2. Next

    > > ~~~json
    > > {"level": 7}
    > > ~~~

    > | A | B |
    > |---|---|
    > |1|2|
    > |||
    > |3|4|
    """
    let output = try await markdown(source).text
    let text = output.string as NSString
    #expect(output.string.hasPrefix("1.\tlet x = 1\n2.\tNext"))
    #expect(output.string.contains("\t1\t2\n \n\t3\t4"))
    for (phrase, block, depth) in [("let x", "code", 0), ("level", "code", 2), ("A", "header", 1), ("3", "row", 1)] {
        let i = text.range(of: phrase).location
        try #require(i != NSNotFound)
        #expect(output.attribute(.leafBlock, at: i, effectiveRange: nil) as? String == block)
        #expect(output.attribute(.leafQuoteDepth, at: i, effectiveRange: nil) as? Int == depth)
    }
}

@Test func markdownSeamsPreserveUnicodeAndSourceOffsets() {
    for original in [String(repeating: "👩🏾‍🔬🌅e\u{301}中", count: 8_000),
                     String(repeating: "## A\r\n\r\n- one\r\n- two\r\n", count: 5_000),
                     String(repeating: "title\rbody\r\r", count: 6_000)] {
        let source = original as NSString
        let count = MarkdownPage(source, near: 0).count
        var copy = ""
        for index in 0..<count {
            let p = MarkdownPage(source, near: 0, page: index)
            #expect(p.range.length == p.text.utf16.count && p.range.length > 0)
            #expect(p.range.location == copy.utf16.count)
            #expect(MarkdownPage(source, near: p.range.location).index == index)
            #expect(MarkdownPage(source, near: NSMaxRange(p.range) - 1).index == index)
            copy += p.text
        }
        #expect(copy.utf8.elementsEqual(original.utf8))
        #expect(MarkdownPage(source, near: source.length).index == count - 1)
    }
}

@MainActor private func ready(_ window: NSWindow, _ editor: LeafEditor) async throws -> MarkdownPreview {
    window.contentView?.layoutSubtreeIfNeeded()
    let pane = try #require(editor.markdownPreview)
    for _ in 0..<400 where pane.isRendering || pane.page == nil {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(!pane.isRendering && pane.page != nil)
    return pane
}

@Test func footnotesSkipInlineAndFencedCode() async throws {
    let source = """
    See [^n] and `[^n]`.

    ~~~text
    [^n]: sample
    ~~~

    [^n]: note
    """
    let output = try await markdown(source)
    #expect(output.text.string == "See [1] and [^n].\n[^n]: sample\n[1]: note")
    #expect(output.headings["note-1"] != nil)
}

@Test @MainActor func readingIsIndependentAndPreservesSelection() async throws {
    let source = "# Heading\r\n\r\n**正文** 🌊\r\n"
    let (window, editor) = try openEditor("md", source)
    defer { editor.cancelPreview(); window.close() }
    editor.moveToOffset(3)
    editor.toggleReading(nil)
    let full = try await ready(window, editor)
    #expect(full.reader.textLayoutManager != nil && !full.reader.isEditable && full.reader.isSelectable)
    #expect(full.reader.string == "Heading\n正文 🌊")
    #expect(editor.enclosingScrollView?.isHidden == true)
    let glass = try #require(full.subviews.compactMap { $0 as? NSGlassEffectView }.first)
    #expect(!glass.isHidden && glass.style == .clear)
    let scroll = try #require(full.reader.enclosingScrollView)
    #expect(scroll.frame.minY == 0 && scroll.frame.contains(glass.frame))
    #expect(scroll.contentInsets.bottom == 0)
    #expect(scroll.contentView.contentInsets.bottom >= glass.frame.maxY)
    editor.toggleMarkdown(nil)
    let split = try await ready(window, editor)
    #expect(split.split && split !== full)
    let splitScroll = try #require(split.reader.enclosingScrollView)
    #expect(splitScroll.contentView.contentInsets.bottom < glass.frame.minY)
    #expect(editor.selectedRange().location == 3 && editor.enclosingScrollView?.isHidden == false)
    #expect(editor.string == source)
    editor.insertText("🌿", replacementRange: editor.selectedRange())
    editor.insertText("☺", replacementRange: editor.selectedRange())
    let updated = try await ready(window, editor)
    #expect(updated.reader.string.hasPrefix("H🌿☺eading"))
    #expect(editor.string.hasPrefix("# H🌿☺eading"))
    editor.setPreviewTheme(3)
    let recolored = try await ready(window, editor)
    #expect(recolored.palette == Ink.all[3].name)
    editor.selectMode(0)
    #expect(editor.markdownPreview == nil && !(window.contentView is NSSplitView))
    #expect(editor.textLayoutManager != nil)
    editor.toggleReading(nil)
    #expect(editor.markdownPreview == nil)
}

@Test @MainActor func readingCopiesCodeWithNewlines() async throws {
    let source = "~~~swift\nlet tide = 1\nprint(tide)\n~~~"
    let (window, editor) = try openEditor("md", source)
    defer { editor.cancelPreview(); window.close() }
    editor.toggleReading(nil)
    let reader = try await ready(window, editor).reader
    reader.selectAll(nil)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.declareTypes([.string], owner: nil)
    #expect(reader.writeSelection(to: board, type: .string))
    #expect(board.string(forType: .string) == "let tide = 1\nprint(tide)")
    #expect(editor.string == source)
}

@Test @MainActor func markdownPagesNavigateInBothDirections() async throws {
    let source = "# First\n\n" + String(repeating: "Tide **high** 🌅\n\n", count: 4_800) + "# Last"
    let (window, editor) = try openEditor("md", source)
    defer { editor.cancelPreview(); window.close() }
    editor.toggleMarkdown(nil)
    let pane = try await ready(window, editor)
    let count = try #require(pane.page?.count)
    #expect(count > 2 && pane.reader.string.hasPrefix("First"))
    let controls = try #require(pane.subviews.first { $0 is NSGlassEffectView })
    let scroll = try #require(pane.reader.enclosingScrollView)
    #expect(!controls.isHidden && scroll.frame.contains(controls.frame))
    #expect(scroll.contentView.contentInsets.bottom >= controls.frame.maxY)
    editor.moveToOffset(source.utf16.count / 2)
    editor.moveToOffset(source.utf16.count)
    _ = try await ready(window, editor)
    #expect(pane.reader.string.hasSuffix("Last") && pane.page?.index == count - 1)
    pane.showPage(1)
    _ = try await ready(window, editor)
    #expect(pane.page?.index == 1)
    #expect(editor.selectedRange().location == source.utf16.count)
    pane.showPage(0)
    _ = try await ready(window, editor)
    #expect(pane.reader.string.hasPrefix("First"))
    #expect(source == editor.string)
}

@Test @MainActor func largeMarkdownResolvesIntroductoryIndexWithoutMovingTheInsertionPoint() async throws {
    let start = "# Survey index\n\n[index]: #survey-index\n\n## Method\n\n## Method\n\n"
    let source = start + String(repeating: "Station 14\n\n", count: 6_000)
        + "~~~mermaid\nflowchart TD\nA --> B\n~~~\n\n[Back to start][index]"
    let (window, editor) = try openEditor("md", source)
    defer { editor.cancelPreview(); window.close() }
    let end = source.utf16.count
    editor.moveToOffset(end)
    editor.toggleReading(nil)
    let pane = try await ready(window, editor)
    let text = try #require(pane.reader.textStorage)
    #expect(text.string.hasSuffix("Back to start"))
    let link = try #require(text.attribute(.link, at: text.length - 1, effectiveRange: nil) as? URL)
    #expect(link.relativeString == "#survey-index")
    let mediaIndex = text.mutableString.range(of: "\u{fffc}").location
    try #require(mediaIndex != NSNotFound)
    let media = try #require(text.attribute(.attachment, at: mediaIndex, effectiveRange: nil) as? MarkdownMedia)
    #expect(media.sourceOffset == (source as NSString).range(of: "~~~mermaid").location)
    pane.reader.clicked(onLink: link, at: text.length - 1)
    for _ in 0..<400 where pane.page?.index != 0 {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(pane.reader.string.hasPrefix("Survey index"))
    #expect(pane.reader.headings["method-1"] != nil)
    #expect(editor.selectedRange().location == end && editor.string == source)
}

@Test func veryLargeVectorPagesCanBeReadAtHighZoom() {
    #expect(DiagramPreview.maximumZoom(for: NSSize(width: 4012, height: 12)) >= 128)
    #expect(DiagramPreview.maximumZoom(for: NSSize(width: 560, height: 700)) == 16)
}

@Test func markdownFootnotesPreserveLiteralsAndExistingLinks() async throws {
    let source = #"正文[^n]，\[^n]，[原文 [^n]](https://example.org)，`[^n]`"# + "\r\n\r\n[^n]: 说明"
    let copy = try await markdown(source)
    let linked = (copy.text.string as NSString).range(of: "原文 [^n]")
    try #require(linked.location != NSNotFound)
    #expect((copy.text.attribute(.link, at: NSMaxRange(linked) - 1, effectiveRange: nil) as? URL)?.host == "example.org")
    #expect(copy.text.string == "正文[1]，[^n]，原文 [^n]，[^n]\n[1]: 说明")
}

@Test func markdownFormattedAltMakesOneAttachment() async throws {
    let copy = try await markdown("![**深圳湾** 的 `早晨`](Leaf-Light.png)")
    #expect(copy.text.string == "\u{fffc}")
    let media = try #require(copy.text.attribute(.attachment, at: 0, effectiveRange: nil) as? MarkdownMedia)
    guard case .image(_, let alt) = media.content else { Issue.record("Expected an image"); return }
    #expect(alt == "深圳湾 的 早晨")
}

@Test func markdownSourcePositionsWithUnicodeAndCRLF() async throws {
    let source = "🌅\u{2028}e\u{301}\u{85}🧑🏽‍🔬\r\n\r\n- [x] 完成\r\n\r\n~~~mermaid\r\nflowchart LR\r\nA --> B\r\n~~~"
    let copy = try await markdown(source)
    #expect(copy.text.string.contains("☑\t完成"))
    #expect(copy.anchors.last?.source == (source as NSString).range(of: "~~~mermaid").location)
}

@Test @MainActor func markdownLastPageRequestWinsDuringReflow() async throws {
    let source = "# First\n\n" + String(repeating: "🌅 **high** tide\r\n\r\n", count: 2_600) + "# End"
    let (window, editor) = try openEditor("md", source)
    defer { editor.cancelPreview(); window.close() }
    editor.toggleReading(nil)
    let pane = try await ready(window, editor)
    let last = try #require(pane.page?.count) - 1
    try #require(last > 1)
    pane.showPage(1)
    pane.showPage(0)
    _ = try await ready(window, editor)
    #expect(pane.page?.index == 0)
    pane.showPage(1)
    pane.followLink("first")
    _ = try await ready(window, editor)
    #expect(pane.page?.index == 0)
    pane.showPage(last)
    let larger = NSMenuItem()
    larger.tag = 1
    editor.scaleText(larger)
    _ = try await ready(window, editor)
    #expect(pane.page?.index == last && pane.reader.string.hasSuffix("End"))
    #expect(editor.string == source && editor.selectedRange().location == 0)
}

@Test func markdownAdjacentFootnotesHaveSeparateTargets() async throws {
    let copy = try await markdown("甲[^a] 和乙[^b]\n\n[^a]: 甲的说明\n[^b]: 乙的说明")
    #expect(copy.text.string == "甲[1] 和乙[2]\n[1]: 甲的说明\n[2]: 乙的说明")
    let second = try #require(copy.headings["note-2"])
    #expect(second == (copy.text.string as NSString).range(of: "[2]:").location)
}

@Test @MainActor func markdownFindsPunctuatedHeadingAcrossPages() async throws {
    let page = String(repeating: "正文和图表 🌊\r\n\r\n", count: 2_200)
    let source = "[跳转](#标题测试)\n\n" + page + "# 标**题**测试\n\n" + page + "# 标题测试"
    let (window, editor) = try openEditor("md", source)
    defer { editor.cancelPreview(); window.close() }
    editor.toggleReading(nil)
    let pane = try await ready(window, editor)
    let first = MarkdownPage(source as NSString, near: (source as NSString).range(of: "# 标**题").location)
    let link = try #require(pane.reader.textStorage?.attribute(.link, at: 0, effectiveRange: nil) as? URL)
    pane.reader.clicked(onLink: link, at: 0)
    for _ in 0..<400 where pane.page?.index == 0 { try await Task.sleep(for: .milliseconds(5)) }
    #expect(pane.page?.index == first.index)
    #expect(pane.reader.headings["标题测试"] != nil)
    #expect(editor.selectedRange().location == 0)
}

@Test func markdownImagesWithoutAltHaveReadableFallbacks() async throws {
    let copy = try await markdown("![](Leaf-Light.png)\n\n![](https://example.invalid/cloud.png)")
    let media = try #require(copy.text.attribute(.attachment, at: 0, effectiveRange: nil) as? MarkdownMedia)
    guard case .image(_, let alt) = media.content else { Issue.record("Expected an image"); return }
    #expect(alt == "Leaf-Light.png")
    #expect(copy.text.string == "\u{fffc}\ncloud.png")
    #expect((copy.text.attribute(.link, at: copy.text.length - 1, effectiveRange: nil) as? URL)?.host == "example.invalid")
}

@Test func markdownLiteralAndLiveMediaAfterPageSeam() async throws {
    let prefix = String(repeating: "🌅", count: 10_230) + "\r\n\r\n"
    let sample = "```\r\n~~~mermaid\r\nflowchart LR\r\n\r\nA --> B\r\n~~~\r\n```\r\n"
    let live = "> - ~~~mermaid\r\n>   flowchart LR\r\n>   C --> D\r\n>   ~~~\r\n"
    let source = prefix + sample + "\r\n" + live + String(repeating: "\r\n正文", count: 1_100)
    let page = MarkdownPage(source as NSString, near: prefix.utf16.count)
    let style = MarkdownStyle(ink: Ink.all[0], size: 18, width: 360, directory: nil)
    let literal = try await style.render(page)
    #expect(literal.text.string.contains("A --> B") && !literal.hasMedia)
    let diagram = try #require(DiagramBlock.find(in: source, mode: Mode.all[1]).first)
    let next = try await style.render(MarkdownPage(source as NSString, near: diagram.offset))
    let index = (next.text.string as NSString).range(of: "\u{fffc}").location
    try #require(index != NSNotFound)
    let media = try #require(next.text.attribute(.attachment, at: index, effectiveRange: nil) as? MarkdownMedia)
    #expect(media.sourceOffset == (prefix + sample + "\r\n").utf16.count)
    #expect(media.sourceOffset == diagram.offset)
}
