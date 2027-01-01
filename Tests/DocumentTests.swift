import AppKit
import Testing
@testable import Leaf

@MainActor
private func makeDocument(_ url: URL, contents: Data) throws -> LeafDocument {
    _ = NSApplication.shared
    try contents.write(to: url)
    let doc = LeafDocument()
    doc.fileType = "public.plain-text"
    try doc.read(from: url, ofType: "public.plain-text")
    doc.fileURL = url
    doc.makeWindowControllers()
    return doc
}

@MainActor
private func withFolder(_ body: (URL) async throws -> Void) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try await body(directory)
}

@Test @MainActor func documentTitleAndModeFollowRename() async throws {
    try await withFolder { directory in
        let original = directory.appendingPathComponent("Leaf 🌿.md")
        let doc = try makeDocument(original, contents: Data("# Test\r\n".utf8))
        defer { doc.close() }
        let view = try #require(doc.editor)
        let controller = try #require(doc.windowControllers.first)
        let window = try #require(controller.window)
        #expect(LeafDocument.autosavesInPlace)
        #expect(LeafDocument.preservesVersions)
        #expect(view.mode.suffix == "md")
        #expect(window.titleVisibility == .visible)
        #expect(window.toolbarStyle == .unifiedCompact)
        let toolbar = try #require(window.toolbar)
        #expect(toolbar.identifier == "Leaf.Toolbar" && toolbar.autosavesConfiguration)
        #expect(window.representedURL?.lastPathComponent == original.lastPathComponent)
        // In a compact toolbar AppKit reveals the proxy and menu on hover.
        #expect(window.standardWindowButton(.documentIconButton) != nil)
        view.toggleFocusView(nil)
        #expect(window.standardWindowButton(.documentIconButton)?.isHidden == false)
        #expect(window.standardWindowButton(.documentVersionsButton) != nil)
        view.toggleFocusView(nil)
        #expect(window.toolbarStyle == .unifiedCompact)
        view.setSelectedRange(NSRange(location: 2, length: 4))
        let target = directory.appendingPathComponent("A draft.swift")
        try FileManager.default.moveItem(at: original, to: target)
        doc.fileURL = target
        controller.synchronizeWindowTitleWithDocumentName()
        await Task.yield()
        #expect(view.mode.suffix == "swift")
        #expect(view.selectedRange() == NSRange(location: 2, length: 4))
        #expect(window.representedURL?.lastPathComponent == target.lastPathComponent)
        #expect(window.title.contains("A draft"))
        #expect(!doc.isDocumentEdited)
    }
}

@Test @MainActor func documentScrollsBehindGlassAndClearsItAtTheEnd() async throws {
    try await withFolder { directory in
        let line = "let title = \"Coastal walk and lighthouse\""
        let source = String(repeating: line + "\n", count: 100) + line
        let doc = try makeDocument(directory.appendingPathComponent("Tide.swift"), contents: Data(source.utf8))
        defer { doc.close() }
        let view = try #require(doc.editor)
        let window = try #require(doc.presentationWindow)
        let root = try #require(window.contentView)
        let scroll = try #require(view.enclosingScrollView)
        let glass = try #require(root.subviews.compactMap { $0 as? NSGlassEffectView }.first)
        let ruler = try #require(scroll.verticalRulerView)
        window.setContentSize(NSSize(width: 500, height: 360))
        root.layoutSubtreeIfNeeded()
        view.textLayoutManager?.textViewportLayoutController.layoutViewport()
        #expect(glass.style == .clear && !glass.isHidden)
        #expect(scroll.frame.minY == root.bounds.minY)
        #expect(scroll.frame.maxY == root.safeAreaRect.maxY)
        #expect(scroll.contentInsets.bottom == 0)
        #expect(view.convert(view.visibleRect, to: root).contains(glass.frame))
        #expect(ruler.convert(ruler.bounds, to: root).minY == scroll.frame.minY)

        view.moveToOffset(source.utf16.count)
        view.textLayoutManager?.textViewportLayoutController.layoutViewport()
        let caret = view.firstRect(forCharacterRange: view.selectedRange(), actualRange: nil)
        #expect(caret.height > 0)
        #expect(root.convert(window.convertFromScreen(caret), from: nil).minY > glass.frame.maxY)
        view.toggleFocusView(nil)
        #expect(glass.isHidden && scroll.contentView.contentInsets.bottom < glass.frame.minY)
        view.toggleFocusView(nil)
        #expect(!glass.isHidden && scroll.contentView.contentInsets.bottom >= glass.frame.maxY)
        root.layoutSubtreeIfNeeded()
        view.scroll(.zero)
        view.textLayoutManager?.textViewportLayoutController.layoutViewport()
        #expect(view.visibleRect.minY == 0)
        #expect(view.selectedRange().location == source.utf16.count)
    }
}

@Test @MainActor func positionHelpFollowsTheLoadedDocument() throws {
    let (window, editor) = try openEditor("txt", "Leaf\n")
    defer { window.close() }
    let root = try #require(window.contentView)
    let glass = try #require(root.subviews.compactMap { $0 as? NSGlassEffectView }.first)
    let row = try #require(glass.contentView as? NSStackView)
    let marker = try #require(row.arrangedSubviews.last as? NSButton)
    let hint = String(localized: "Line and UTF-16 column. Click to go to a line.")
    #expect(marker.toolTip == "UTF-8 · LF\n" + hint)
    editor.replaceContents(with: try Source(Data("\u{feff}🌿\r\nLeaf".utf8)))
    editor.moveToOffset(2)
    #expect(marker.title == "1 : 3")
    #expect(marker.toolTip == "UTF-8 BOM · CRLF\n" + hint)
}

@Test @MainActor func toolbarGroupsFollowTheDocumentAndExposeOptionalCommands() throws {
    let (window, editor) = try openEditor("md", "# Heading")
    defer { editor.cancelPreview(); window.close() }
    let toolbar = try #require(window.toolbar)
    let tools = try #require(toolbar.delegate as? WindowTools)
    #expect(toolbar.allowsUserCustomization && !toolbar.autosavesConfiguration)
    #expect(toolbar.identifier == "Leaf.SampleToolbar")
    #expect(toolbar.centeredItemIdentifiers.isEmpty)
    typealias ID = NSToolbarItem.Identifier
    let groupID = ID("Leaf.Markdown"), diagramID = ID("Leaf.Diagrams"), jumpID = ID("Leaf.GoToLine")
    let defaults = tools.toolbarDefaultItemIdentifiers(toolbar)
    #expect(defaults == [.flexibleSpace, groupID, diagramID, .space, ID("Leaf.Sections"), ID("Leaf.Find")])
    let allowed = tools.toolbarAllowedItemIdentifiers(toolbar)
    #expect(allowed.contains(ID("Leaf.Focus")) && allowed.contains(jumpID))
    let modes = try #require(toolbar.items.first { $0.itemIdentifier == groupID } as? NSToolbarItemGroup)
    let diagram = try #require(toolbar.items.first { $0.itemIdentifier == diagramID })
    #expect(!modes.isHidden && modes.subitems.count == 4 && diagram.isHidden)
    let jump = try #require(tools.toolbar(toolbar, itemForItemIdentifier: jumpID, willBeInsertedIntoToolbar: false))
    editor.toggleReading(nil)
    #expect(modes.selectedIndex == 2)
    jump.validate()
    #expect(!jump.isEnabled)
    editor.toggleReading(nil)
    jump.validate()
    #expect(jump.isEnabled && modes.selectedIndex == 0)
    editor.selectMode(Mode.detect(URL(fileURLWithPath: "/tmp/example.swift")))
    #expect(modes.isHidden && diagram.isHidden)
    editor.selectMode(Mode.detect(URL(fileURLWithPath: "/tmp/example.mmd")))
    #expect(modes.isHidden && !diagram.isHidden)
}

@Test @MainActor func shortDocumentHasNoScrollableFooter() throws {
    let (window, editor) = try openEditor("txt", "Hello")
    defer { window.close() }
    let clip = try #require(editor.enclosingScrollView?.contentView)
    for focused in [false, true, false] {
        if editor.isInFocusMode != focused { editor.toggleFocusView(nil) }
        window.contentView?.layoutSubtreeIfNeeded()
        editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        editor.scroll(NSPoint(x: 0, y: editor.frame.height))
        #expect(abs(clip.bounds.minY) <= 1)
    }
}

@Test @MainActor func hiddenToolbarAndReadingControlsAreIndependentOfFocus() throws {
    let (window, editor) = try openEditor("md", "# Title")
    defer { editor.cancelPreview(); window.close() }
    let toolbar = try #require(window.toolbar)
    toolbar.autosavesConfiguration = false
    toolbar.isVisible = false
    let frame = window.frame
    editor.toggleReading(nil)
    let reader = try #require(editor.markdownPreview)
    let controls = try #require(reader.subviews.first { $0 is NSGlassEffectView })
    #expect(!controls.isHidden)
    editor.toggleFocusView(nil)
    #expect(controls.isHidden && !toolbar.isVisible)
    #expect(editor.dismissPreview())
    #expect(!controls.isHidden && editor.markdownPreview === reader)
    #expect(window.toolbar === toolbar && !toolbar.isVisible)
    #expect(window.frame == frame)
    #expect(editor.dismissPreview() && !toolbar.isVisible)
}

@Test @MainActor func documentRejectsUnreadableText() async throws {
    try await withFolder { directory in
        let file = directory.appendingPathComponent("sample.txt")
        let doc = try makeDocument(file, contents: Data("A\r\n".utf8))
        defer { doc.close() }
        let view = try #require(doc.editor)
        view.insertText("a\u{0}b", replacementRange: NSRange(location: 0, length: 1))
        #expect(view.string == "A\r\n")
        #expect(!doc.isDocumentEdited)
        view.insertText("🌱", replacementRange: NSRange(location: 0, length: 1))
        #expect(view.string == "🌱\r\n")
        #expect(try Source(doc.data(ofType: "public.plain-text")).text == view.string)
    }
}

@Test @MainActor func documentSavesAndRevertsWithoutLosingBytes() async throws {
    try await withFolder { directory in
        let url = directory.appendingPathComponent("sample.jsonl")
        let original = Data("\u{feff}🌿\r\nSecond\nThird\r".utf8)
        let doc = try makeDocument(url, contents: original)
        defer { doc.close() }
        let editor = try #require(doc.editor)
        #expect(editor.mode.suffix == "json")
        #expect(try doc.data(ofType: "public.plain-text") == original)
        let copy = directory.appendingPathComponent("copy.jsonl")
        editor.insertText("New", replacementRange: NSRange(location: 0, length: 0))
        try await doc.save(to: copy, ofType: "public.plain-text", for: .saveToOperation)
        #expect(try Data(contentsOf: copy) == Data("\u{feff}New🌿\r\nSecond\nThird\r".utf8))
        #expect(try Data(contentsOf: url) == original)
        #expect(doc.fileURL == url)
        try doc.revert(toContentsOf: url, ofType: "public.plain-text")
        #expect(try doc.data(ofType: "public.plain-text") == original)
        #expect(!doc.isDocumentEdited)
    }
}

@Test @MainActor func documentAutosaveKeepsOriginalName() async throws {
    try await withFolder { directory in
        for filename in ["x.json", "test.min.swift", "Note.MD", "area.topojson", "story.jsonl", ".env", "README"] {
            let url = directory.appendingPathComponent(filename)
            let doc = try makeDocument(url, contents: Data("Text\n".utf8))
            defer { doc.close() }
            let editor = try #require(doc.editor)
            doc.fileModificationDate = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            editor.insertText("💡", replacementRange: NSRange(location: 0, length: 0))
            editor.breakUndoCoalescing()
            try await doc.save(to: url, ofType: "public.plain-text", for: .autosaveInPlaceOperation)
            #expect(doc.fileURL?.lastPathComponent == filename)
            #expect(try Data(contentsOf: url) == Data("💡Text\n".utf8))
        }
    }
}

@Test @MainActor func documentRecoversFromFailedSaveAndKeepsNewEdits() async throws {
    try await withFolder { directory in
        let url = directory.appendingPathComponent("Tide.swift")
        let original = Data("\u{feff}a\r\n".utf8)
        let doc = try makeDocument(url, contents: original)
        defer { doc.close() }
        let editor = try #require(doc.editor)
        @MainActor func insert(_ value: String) {
            editor.insertText(value, replacementRange: NSRange(location: 0, length: 0))
            editor.breakUndoCoalescing()
        }
        let type = "public.plain-text"
        let missing = directory.appendingPathComponent("absent/Tide.swift")
        insert("b")
        do {
            try await doc.save(to: missing, ofType: type, for: .saveAsOperation)
            Issue.record("Unexpectedly saved to an absent directory")
        } catch {
            #expect(doc.fileURL == url)
            #expect(try Data(contentsOf: url) == original)
        }
        insert("⚓️")
        let copy = directory.appendingPathComponent("copy.swift")
        try await withCheckedThrowingContinuation { (saved: CheckedContinuation<Void, Error>) in
            doc.save(to: copy, ofType: type, for: .saveToOperation) { error in
                if let error { saved.resume(throwing: error) } else { saved.resume() }
            }
            // AppKit may start serializing either side of this edit.
            insert("c")
        }
        let snapshot = try Data(contentsOf: copy)
        let latest = Data("\u{feff}c⚓️ba\r\n".utf8)
        #expect(snapshot == latest || snapshot == Data("\u{feff}⚓️ba\r\n".utf8))
        #expect(try doc.data(ofType: type) == latest)
        try await doc.save(to: url, ofType: type, for: .saveOperation)
        #expect(try Data(contentsOf: url) == latest)
        #expect(doc.fileURL == url)
        #expect(!doc.isDocumentEdited)
    }
}

@Test @MainActor func openingKeepsAnImmediateManualModeChoice() async throws {
    try await withFolder { directory in
        let doc = try makeDocument(directory.appendingPathComponent("script.md"), contents: Data("# Title".utf8))
        defer { doc.close() }
        let view = try #require(doc.editor)
        view.selectMode(Mode.detect(URL(fileURLWithPath: "/tmp/note.swift")))
        await Task.yield()
        #expect(view.mode.suffix == "swift")
        let renamed = directory.appendingPathComponent("renamed.markdown")
        try FileManager.default.moveItem(at: try #require(doc.fileURL), to: renamed)
        doc.fileURL = renamed
        await Task.yield()
        #expect(view.mode.suffix == "swift")
        #expect(view.string == "# Title")
        #expect(!doc.isDocumentEdited)
    }
}
