import AppKit
import Metal
import Testing
@testable import Leaf

@MainActor struct ThemeRefreshTests {
    private func ready(_ editor: LeafEditor) async throws -> MarkdownPreview {
        editor.window?.contentView?.layoutSubtreeIfNeeded()
        let pane = try #require(editor.markdownPreview)
        for _ in 0..<400 where pane.isRendering || pane.page == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(!pane.isRendering && pane.page != nil)
        return pane
    }

    @Test(arguments: [false, true]) func fontChangeWaitsForComposition(commit: Bool) throws {
        let (window, editor) = try openEditor("swift", "// ")
        defer { window.close() }
        window.makeFirstResponder(editor)
        let original = editor.font
        var theme = Theme()
        theme.mono = try #require(MonoFont.installed().first { $0 != editor.mono })
        editor.setMarkedText("ye", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: 3, length: 0))
        editor.applyInk(theme)
        #expect(editor.hasMarkedText())
        #expect(editor.font == original)
        if commit { editor.insertText("叶", replacementRange: editor.markedRange()) }
        else { editor.unmarkText() }
        #expect(!editor.hasMarkedText())
        #expect(editor.font?.fontName == theme.mono.font(size: 16).fontName)
        #expect(editor.string == (commit ? "// 叶" : "// ye"))
        #expect(window.firstResponder === editor)
    }

    @Test func fontRefreshKeepsProseAndUpdatesInlineAndFencedCode() async throws {
        let source = "Ordinary `inline` text.\n\n```swift\nlet tide = 42\n```"
        let (window, editor) = try openEditor("md", source)
        defer { editor.cancelPreview(); window.close() }
        let prose = editor.font
        var theme = Theme()
        theme.mono = try #require(MonoFont.installed().first { $0.name != nil })
        editor.toggleMarkdown(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        editor.applyInk(theme)
        let pane = try await ready(editor)
        let text = try #require(pane.reader.textStorage)
        func font(_ term: String) throws -> NSFont {
            let location = text.mutableString.range(of: term).location
            try #require(location != NSNotFound)
            return try #require(text.attribute(.font, at: location, effectiveRange: nil) as? NSFont)
        }
        #expect(editor.font == prose)
        #expect(try !font("Ordinary").isFixedPitch)
        #expect(try font("inline").fontName == theme.mono.name)
        #expect(try font("tide").fontName == theme.mono.name)
        let selected = text.mutableString.range(of: "inline")
        pane.reader.setSelectedRange(selected)
        editor.applyInk(Theme())
        _ = try await ready(editor)
        #expect(try font("tide").fontName == MonoFont.system.font(size: 13).fontName)
        #expect(pane.reader.selectedRange() == selected)
        #expect(editor.string == source)
    }

    @Test func fontChangeKeepsCrossPageLinkNavigation() async throws {
        let source = String(repeating: "A morning on the coast.\n\n", count: 2_500) + "# Last lighthouse"
        let (window, editor) = try openEditor("md", source)
        defer { editor.cancelPreview(); window.close() }
        editor.toggleReading(nil)
        let pane = try await ready(editor)
        let last = try #require(pane.page?.count) - 1
        try #require(last > 1)
        var theme = Theme()
        theme.mono = try #require(MonoFont.installed().first { $0 != editor.mono })
        pane.followLink("last-lighthouse")
        editor.applyInk(theme)
        for _ in 0..<300 where pane.page?.index != last { try await Task.sleep(for: .milliseconds(5)) }
        #expect(pane.page?.index == last)
        #expect(pane.reader.headings["last-lighthouse"] != nil)
        #expect(editor.selectedRange().location == 0)
    }

    @Test func recolorKeepsRequestedPage() async throws {
        let source = String(repeating: "A morning on the coast.\n\n", count: 1_100) + "# End"
        let (window, editor) = try openEditor("md", source)
        defer { editor.cancelPreview(); window.close() }
        editor.toggleReading(nil)
        let pane = try await ready(editor)
        try #require(pane.page?.count == 2)
        pane.showPage(1)
        editor.setPreviewTheme(1)
        editor.setPreviewTheme(2)
        _ = try await ready(editor)
        #expect(pane.page?.index == 1)
        #expect(pane.reader.string.hasSuffix("End"))
        #expect(pane.palette == Ink.all[2].name)
        #expect(window.firstResponder === pane.reader)
        #expect(editor.selectedRange().location == 0)
    }

    @Test(arguments: [false, true]) func recolorWaitsForComposition(commit: Bool) async throws {
        let (window, editor) = try openEditor("md", "# Coast\n\nShore ")
        defer { editor.cancelPreview(); window.close() }
        editor.toggleMarkdown(nil)
        let pane = try await ready(editor)
        editor.moveToOffset(editor.lines.length)
        editor.setMarkedText("ye", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: editor.selectedRange())
        editor.setPreviewTheme(1)
        editor.setPreviewTheme(3)
        #expect(editor.hasMarkedText())
        #expect(editor.ink.name == Ink.all[0].name)
        #expect(pane.reader.backgroundColor == Ink.all[0].colors[0])
        _ = try await ready(editor)
        if commit { editor.insertText("叶", replacementRange: editor.markedRange()) }
        else { editor.unmarkText() }
        _ = try await ready(editor)
        #expect(!editor.hasMarkedText())
        #expect(editor.ink.name == Ink.all[3].name)
        #expect(pane.palette == editor.ink.name)
        #expect(pane.reader.string.hasSuffix(commit ? "叶" : "ye"))
        #expect(window.firstResponder === editor)
    }

    @Test func mediaReuseChecksPaletteOnlyForMermaid() {
        let chart = MarkdownMedia.Content.diagram(.mermaid, "flowchart LR\nA --> B")
        let contents: [MarkdownMedia.Content] = [.diagram(.geojson, "{}"), .diagram(.topojson, "{}"),
            .image(URL(fileURLWithPath: "/dev/null"), "image"), chart]
        for content in contents {
            let media = MarkdownMedia(content, width: 320, ink: Ink.all[0], source: 0)
            let view = MediaView(frame: media.bounds, media: media)
            let next = MarkdownMedia(content, width: 320, ink: Ink.all[1], source: 10)
            #expect(view.reuse(for: media))
            #expect(view.reuse(for: next) == (content != chart))
        }
    }

    @Test func recolorPreservesInlineModelAndFocus() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let example = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples/图表.md")
        let text = try String(contentsOf: example, encoding: .utf8)
        let stl = try #require(text.range(of: "```stl"))
        let (window, editor) = try openEditor("md", String(text[stl.lowerBound...]))
        defer { editor.cancelPreview(); window.close() }
        editor.toggleReading(nil)
        let pane = try await ready(editor)
        let media = try #require(pane.reader.subviews.compactMap { $0 as? MediaView }.first)
        for _ in 0..<400 where !media.loaded { try await Task.sleep(for: .milliseconds(5)) }
        let model = try #require(media.subviews.first as? STLView)
        try #require(window.makeFirstResponder(model))
        for palette in [1, 2] {
            editor.setPreviewTheme(palette)
            _ = try await ready(editor)
            #expect(model.window === window)
            #expect(window.firstResponder === model)
        }
    }
}

@MainActor @Test func colorChangeKeepsVisibleSourceBesideDiagram() async throws {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Tools/Fixtures/Comprehensive.md")
    let text = try String(contentsOf: url, encoding: .utf8)
    let (window, editor) = try openEditor("md", text)
    defer { editor.cancelPreview(); window.close() }
    let block = DiagramBlock.find(in: text, mode: editor.mode)[1]
    let layout = try #require(editor.textLayoutManager)
    window.setContentSize(NSSize(width: 940, height: 775))
    editor.openDiagram(at: block.offset)
    let pane = try #require(window.contentView?.subviews.compactMap { $0 as? DiagramPreview }.first)
    for _ in 0..<300 where pane.displayedKind == nil { try await Task.sleep(for: .milliseconds(5)) }
    try #require(pane.displayedKind == .mermaid)
    func first() -> Int {
        window.contentView?.layoutSubtreeIfNeeded()
        layout.textViewportLayoutController.layoutViewport()
        return editor.characterIndexForInsertion(at: NSPoint(x: editor.textContainerOrigin.x + 1,
                                                             y: editor.visibleRect.minY + 15))
    }
    let start = first()
    try #require(abs(block.offset - start) < 60)
    for index in [Ink.dusk, Ink.dawn] {
        let top = first()
        editor.setPreviewTheme(index)
        try await Task.sleep(for: .milliseconds(50))
        #expect(first() == top)
        #expect(editor.selectedRange().location == block.offset)
        // A reader may have scrolled away without moving the insertion point.
        editor.scroll(NSPoint(x: 0, y: editor.visibleRect.minY + 810))
        #expect(first() > start + 100)
    }
    #expect(editor.string == text)
}
