import AppKit
import Testing
@testable import Leaf

@Test @MainActor func markdownCommandsRespectEachSelection() throws {
    let original = "🌊 tide and 海水.\n"
    let (window, editor) = try openEditor("md", original)
    defer { window.close() }
    window.makeFirstResponder(editor)
    let bold = NSMenuItem()
    bold.tag = 1
    let ranges = ["tide", "海水"].map { (original as NSString).range(of: $0) }
    editor.selectedRanges = ranges.map(NSValue.init(range:))
    try #require(editor.selectedRanges.count == 2)
    editor.markup(bold)
    let selected = editor.selectedRanges.map { (editor.string as NSString).substring(with: $0.rangeValue) }
    #expect(editor.string == "🌊 **tide** and **海水**.\n")
    #expect(selected == ["tide", "海水"])
    editor.markup(bold)
    #expect(editor.string == original)
    #expect(editor.selectedRanges.map(\.rangeValue) == ranges)
}

@Test @MainActor func markdownCodeCanContainBackticksAndToggle() throws {
    let original = "print ⟶ value `ok` here"
    let (window, editor) = try openEditor("md", original)
    defer { window.close() }
    let command = NSMenuItem()
    command.tag = 3
    let range = (original as NSString).range(of: "value `ok` here")
    editor.setSelectedRange(range)
    editor.markup(command)
    #expect(editor.string == "print ⟶ ``value `ok` here``")
    editor.markup(command)
    #expect(editor.string == original)
    #expect(editor.selectedRange() == range)
}

@Test @MainActor func multiRangeReturnUsesDocumentLineEndings() throws {
    let source = "  one1\r\n\ttwo2\r\n  三3\r\n"
    let (window, editor) = try openEditor("swift", source)
    defer { window.close() }
    window.makeFirstResponder(editor)
    editor.selectedRanges = ["1", "2", "3"].map { NSValue(range: (source as NSString).range(of: $0)) }
    try #require(editor.selectedRanges.count == 3)
    editor.insertNewline(nil)
    // A standard Mac text view replaces only the primary selection on Return.
    #expect(editor.string == "  one\r\n  \r\n\ttwo2\r\n  三3\r\n")
    #expect(editor.selectedRange() == NSRange(location: 9, length: 0))
}

@Test func markdownOutlineExcludesFencedHeadings() throws {
    let source = """
    # Intro ###
    ~~~~markdown
    # Sample inside
    ~~~
    ## Also hidden
    ~~~~
    Real heading
    ------------
      ### 正文 🌊 ##
    ```sh
    # shell comment
    ```
    # Last
    ```
    # unfinished code
    """.replacingOccurrences(of: "\n", with: "\r\n") as NSString
    var lines = LineMap()
    lines.edit(source, range: NSRange(location: 0, length: source.length), delta: source.length)
    let list = Section.outline(source, mode: Mode.all[1], lines: lines)
    #expect(list.map(\.title) == ["Intro", "Real heading", "正文 🌊", "Last"])
    #expect(list.map(\.depth) == [0, 1, 2, 0])
    #expect(list.map(\.offset) == ["# Intro","Real heading","  ### 正文","# Last"].map { source.range(of: $0).location })
}

@Test @MainActor func compositionRefreshesTheSplitAfterUnmark() async throws {
    let (window, editor) = try openEditor("md", "# 计划\n\nBay ")
    defer { editor.cancelPreview(); window.close() }
    editor.moveToOffset(editor.lines.length)
    editor.toggleMarkdown(nil)
    window.contentView?.layoutSubtreeIfNeeded()
    let pane = try #require(editor.markdownPreview)
    func settle() async throws {
        for _ in 0..<200 where pane.isRendering {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(!pane.isRendering)
    }
    try await settle()
    try #require(pane.reader.string.contains("Bay"))
    editor.setMarkedText("shen", selectedRange: NSRange(location: 4, length: 0),
                         replacementRange: editor.selectedRange())
    try #require(editor.hasMarkedText())
    try await settle()
    #expect(!pane.reader.string.contains("shen"))
    editor.unmarkText()
    try await settle()
    #expect(!editor.hasMarkedText())
    #expect(editor.string.hasSuffix("Bay shen"))
    #expect(pane.reader.string.contains("Bay shen"))
}

@Test @MainActor func formattingPreservesUnicodeAndUndoHistory() throws {
    let original = "🌿 e\u{301} / 中文 / `name`\n"
    let (window, editor) = try openEditor("md", original)
    defer { window.close() }
    let document = LeafDocument()
    editor.delegate = document
    let undo = try #require(editor.undoManager)
    undo.groupsByEvent = false
    window.makeFirstResponder(editor)
    let command = NSMenuItem()
    let initial = ["🌿 e\u{301}", "中文"].map { (original as NSString).range(of: $0) }
    editor.selectedRanges = initial.map(NSValue.init(range:))
    func format(_ tag: Int) {
        command.tag = tag
        undo.beginUndoGrouping()
        editor.markup(command)
        undo.endUndoGrouping()
    }
    format(1)
    let changed = "**🌿 e\u{301}** / **中文** / `name`\n"
    #expect(editor.string.utf8.elementsEqual(changed.utf8))
    #expect(undo.canUndo)
    undo.undo()
    #expect(editor.string.utf8.elementsEqual(original.utf8))
    undo.redo()
    #expect(editor.string.utf8.elementsEqual(changed.utf8))
    undo.undo()
    let literal = (original as NSString).range(of: "`name`")
    editor.setSelectedRange(literal)
    format(3)
    #expect(editor.string.contains("`` `name` ``"))
    format(3)
    #expect(editor.string.utf8.elementsEqual(original.utf8))
    #expect(editor.selectedRange() == literal)
    #expect(editor.textLayoutManager != nil)
}

@Test @MainActor func boldAndItalicCanBeCombinedAtAnInsertionPoint() throws {
    let (window, editor) = try openEditor("md", "")
    defer { window.close() }
    window.makeFirstResponder(editor)
    let command = NSMenuItem()
    let font = try #require(editor.font)
    for (tag, expected, location) in [(1, "****", 2), (2, "******", 3), (1, "**", 1), (2, "", 0)] {
        command.tag = tag
        editor.markup(command)
        #expect(editor.string == expected)
        if !expected.isEmpty {
            #expect(editor.textStorage?.attribute(.font, at: location, effectiveRange: nil) as? NSFont == font)
        }
        #expect(editor.selectedRange() == NSRange(location: location, length: 0))
    }
}

@Test @MainActor func distantUndoDoesNotExpandMarkdownLayout() {
    let padding = String(repeating: "Note\n", count: 10_000)
    let text = NSMutableString(string: padding + "~~~sh\n# comment\n~~~\n# Heading\n" + padding)
    let paragraphs = MarkdownParagraphs()
    let comment = text.range(of: "# comment").location
    let fence = text.range(of: "~~~sh")
    let inserted = NSRange(location: fence.location - 1, length: 1)
    text.insert("x", at: inserted.location)
    let wasLiteral = paragraphs.isLiteral(comment + 1, in: text)
    #expect(wasLiteral)
    text.deleteCharacters(in: inserted)
    let distant = paragraphs.invalidate(in: text, range: NSRange(location: inserted.location, length: 0),
                                       delta: -1, viewportStart: text.length - 100)
    #expect(!distant)
    let literal = paragraphs.isLiteral(comment, in: text)
    #expect(literal)
    text.deleteCharacters(in: fence)
    let nearby = paragraphs.invalidate(in: text, range: NSRange(location: fence.location, length: 0),
                                      delta: -fence.length, viewportStart: comment)
    #expect(nearby)
    let restyled = paragraphs.isLiteral(comment - fence.length, in: text)
    #expect(!restyled)
}

@Test @MainActor func markdownTypingAndUndoStayLocalBesideAFence() throws {
    let sample = "## Input\n\n~~~sh\n# edit\n~~~\n\nHello\n\n"
    let (window, editor) = try openEditor("md", sample)
    defer { window.close() }
    let document = LeafDocument()
    editor.delegate = document
    defer { withExtendedLifetime(document) {} }
    let undo = try #require(editor.undoManager)
    undo.groupsByEvent = false
    let layout = try #require(editor.textLayoutManager)
    window.makeFirstResponder(editor)
    for field in ["Hello", "# edit", "~~~sh", "## Input"] {
        let end = NSMaxRange((sample as NSString).range(of: field))
        editor.moveToOffset(end)
        layout.textViewportLayoutController.layoutViewport()
        undo.beginUndoGrouping()
        for (i, c) in "涛abc".enumerated() {
            editor.insertText(String(c), replacementRange: editor.selectedRange())
            layout.textViewportLayoutController.layoutViewport()
            #expect(editor.selectedRange() == NSRange(location: end + i + 1, length: 0))
        }
        editor.breakUndoCoalescing()
        undo.endUndoGrouping()
        let changed = (sample as NSString).replacingCharacters(in: NSRange(location: end, length: 0), with: "涛abc")
        #expect(editor.string == changed)
        undo.undo()
        try #require(editor.string == sample)
        undo.redo()
        #expect(editor.string == changed)
        undo.undo()
        try #require(editor.string == sample)
    }
}
