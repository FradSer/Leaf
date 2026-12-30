import AppKit
import Testing
@testable import Leaf

// Test both directions with the same offsets used by the TextKit viewport.
// Layout-only segments must not leak into the saved text, selections or undo.
@MainActor
private func checkElements(_ storage: LeafStorage, _ expected: String) throws {
    let start = storage.documentRange.location
    var ranges = [NSRange]()
    var rendered = ""
    _ = storage.enumerateTextElements(from: nil, options: []) { element in
        guard let p = element as? NSTextParagraph, let r = p.elementRange,
              let content = p.paragraphContentRange, let separator = p.paragraphSeparatorRange else {
            Issue.record("Incomplete paragraph bounds")
            return false
        }
        let range = NSRange(location: storage.offset(from: start, to: r.location),
                            length: storage.offset(from: r.location, to: r.endLocation))
        #expect(range.location == ranges.last.map(NSMaxRange) ?? 0)
        #expect(range.length == p.attributedString.length)
        #expect(String.Index(utf16Offset: range.location, in: expected).samePosition(in: expected) != nil)
        #expect(storage.offset(from: content.endLocation, to: separator.location) == 0)
        #expect(storage.offset(from: separator.endLocation, to: r.endLocation) == 0)
        rendered += p.attributedString.string
        ranges.append(range)
        return true
    }
    #expect(rendered.utf8.elementsEqual(expected.utf8))
    #expect(ranges.count > 2)
    for range in ranges {
        for reverse in [false, true] {
            let probe = reverse ? NSMaxRange(range) : NSMaxRange(range) - 1
            let anchor = try #require(storage.location(start, offsetBy: probe))
            var found: NSRange?
            let reached = storage.enumerateTextElements(from: anchor, options: reverse ? [.reverse] : []) { element in
                if let r = element.elementRange {
                    found = NSRange(location: storage.offset(from: start, to: r.location),
                                    length: storage.offset(from: r.location, to: r.endLocation))
                }
                return false
            }
            #expect(found == range)
            let edge = try #require(reached)
            let actual = storage.offset(from: start, to: edge)
            #expect(actual == (reverse ? range.location : NSMaxRange(range)))
        }
    }
}

@Test @MainActor func layoutBoundaries() throws {
    let storage = LeafStorage()
    let family = "👨‍👩‍👧‍👧"
    for n in [16_385, 16_386, 16_387, 40_960] {
        let text = String(repeating: "a", count: n)
        storage.textStorage?.setAttributedString(NSAttributedString(string: text))
        try checkElements(storage, text)
    }
    let emoji = String(repeating: "a", count: 2047) + family + "e\u{301}"
    let text = "开头\r\n" + String(repeating: emoji, count: 12) + "\r\nlast"
    storage.textStorage?.setAttributedString(NSAttributedString(string: text))
    try checkElements(storage, text)
}

@Test(arguments: [true, false]) @MainActor func layoutKeepsLeadingMarksAndFormatControls(indexed: Bool) throws {
    let storage = LeafStorage()
    // Place the 256-unit cuts inside leading accents, an Arabic prefix and a Devanagari sequence.
    let source = "a\r\n" + String(repeating: "\u{301}", count: 513)
        + String(repeating: "x", count: 510) + "\u{600}1"
        + String(repeating: "x", count: 509) + "क्\u{200C}ष"
        + String(repeating: "x", count: LeafStorage.threshold)
    if indexed {
        let text = source as NSString
        var lines = LineMap()
        lines.edit(text, range: NSRange(location: 0, length: text.length), delta: text.length)
        storage.layoutLines = lines
    }
    storage.textStorage?.mutableString.setString(source)
    try checkElements(storage, source)
}

@MainActor private final class UndoDelegate: NSObject, NSTextViewDelegate {
    let manager = UndoManager()
    func undoManager(for view: NSTextView) -> UndoManager? { manager }
}

@Test @MainActor func crossSegmentEdit() throws {
    let editor = NSTextView(usingTextLayoutManager: true)
    let storage = LeafStorage()
    let delegate = UndoDelegate()
    editor.textLayoutManager?.replace(storage)
    editor.delegate = delegate
    editor.isRichText = false
    editor.allowsUndo = true
    let manager = delegate.manager
    manager.groupsByEvent = false
    let long = String(repeating: "0123456789", count: 2400)
    let original = "first\r\n" + long + "\r\n" + long + "\n"
    editor.string = original
    var text = original
    for (range, insert) in [(NSRange(location: 2020, length: 3000), "🌿"),
                            (NSRange(location: 0, length: 0), "Hello "),
                            (NSRange(location: 17500, length: 2600), "\r\nbreak\n")] {
        manager.beginUndoGrouping()
        editor.setSelectedRange(range)
        editor.insertText(insert, replacementRange: range)
        manager.endUndoGrouping()
        text = (text as NSString).replacingCharacters(in: range, with: insert)
        #expect(editor.string.utf8.elementsEqual(text.utf8))
        #expect(editor.selectedRange().location == range.location + insert.utf16.count)
        try checkElements(storage, text)
    }
    while manager.canUndo { manager.undo() }
    try checkElements(storage, original)
    #expect(editor.string.utf8.elementsEqual(original.utf8))
    #expect(editor.textLayoutManager != nil)
}

@Test @MainActor func editingAfterSlicedParagraphPreservesPrefixAndUndo() throws {
    let first = String(repeating: "海岸🌿", count: 4_300)
    let original = first + "\r\nhead\r\n中🌅\r\nend\n"
    let (window, editor) = try openEditor("json", original)
    defer { window.close() }
    let layout = try #require(editor.textLayoutManager)
    let storage = try #require(layout.textContentManager as? LeafStorage)
    let undo = UndoDelegate()
    editor.delegate = undo
    undo.manager.groupsByEvent = false
    func beginning() throws -> NSTextElement {
        var first: NSTextElement?
        _ = storage.enumerateTextElements(from: nil, options: []) { first = $0; return false }
        return try #require(first)
    }
    let prefix = try beginning()
    var expected = original
    for (find, replacement) in [("end\n", "end\n文"), ("中🌅\r\nend", "合并"),
                                ("head\r\n", "head\r"), ("head\r", "head\r\n"),
                                ("\r\nhead", "连接"), ("连接", "\n新行")] {
        let range = (expected as NSString).range(of: find)
        try #require(range.location != NSNotFound)
        undo.manager.beginUndoGrouping()
        editor.insertText(replacement, replacementRange: range)
        editor.breakUndoCoalescing()
        undo.manager.endUndoGrouping()
        expected = (expected as NSString).replacingCharacters(in: range, with: replacement)
        try checkElements(storage, expected)
        var result = ""
        _ = layout.enumerateTextLayoutFragments(from: storage.documentRange.location, options: [.ensuresLayout]) {
            result += ($0.textElement as? NSTextParagraph)?.attributedString.string ?? ""
            return true
        }
        #expect(result.utf8.elementsEqual(expected.utf8))
        if find == "end\n" {
            let retained = try beginning()
            #expect(retained === prefix)
        }
    }
    while undo.manager.canUndo { undo.manager.undo() }
    try checkElements(storage, original)
    #expect(editor.string.utf8.elementsEqual(original.utf8))
}

@Test func leadingLongLine() throws {
    let long = String(repeating: "🌿", count: 20_000)
    for lineBreak in ["\r\n", "\r", "\n"] {
        let original = Data(("\u{FEFF}" + long + lineBreak + "end\n").utf8)
        let input = try Source(original)
        #expect(input.newline == lineBreak)
        #expect(input.hasLongLines && input.bom)
        #expect(Source.encode(input.text, bom: input.bom) == original)
    }
    let many = try Source(Data(String(repeating: "short\r\n", count: 16_000).utf8))
    #expect(!many.hasLongLines)
}

@Test func byteScanKeepsLineBreaksAcrossVectors() throws {
    for n in 0..<32 {
        let prefix = String(repeating: "a", count: n)
        for ending in ["\r\n", "\r", "\n"] {
            let text = prefix + ending + "x\r\n\n\r" + String(repeating: "中", count: 12)
            let source = try Source(Data(("\u{feff}" + text).utf8))
            #expect(source.newline == ending)
            #expect(source.bom && source.text.utf8.elementsEqual(text.utf8))
        }
        var bytes = Data(repeating: 65, count: 33)
        bytes[n] = 0
        #expect(throws: Error.self) { try Source(bytes) }
        bytes[n] = 0xFF
        #expect(throws: Error.self) { try Source(bytes) }
    }
}

@Test func byteScanKeepsLongLineThresholds() throws {
    for length in [LeafStorage.threshold, 4 * 1024 * 1024] {
        for extra in [0, 1] {
            let text = "\nA\r\n短\n" + String(repeating: "a", count: length + extra) + "\r\nB\n"
            let source = try Source(Data(text.utf8))
            #expect(source.hasLongLines == (length + extra > LeafStorage.threshold))
            #expect(source.usePages == (length + extra > 4 * 1024 * 1024))
        }
    }
}

@Test @MainActor func accentedAnchorAndWrapToggle() throws {
    let storage = LeafStorage()
    let text = "a\n" + String(repeating: "z", count: 510) + "e\u{301}\u{301}" + String(repeating: "X", count: 16_893)
    storage.textStorage?.setAttributedString(NSAttributedString(string: text))
    for wraps in [true, false, true, false, true] {
        storage.segmentsEnabled = wraps
        let start = storage.documentRange.location
        let anchor = try #require(storage.location(start, offsetBy: 513))
        for reverse in [true, false] {
            var actual: NSRange?
            _ = storage.enumerateTextElements(from: anchor, options: reverse ? [.reverse] : []) { element in
                if let range = element.elementRange {
                    actual = NSRange(location: storage.offset(from: start, to: range.location),
                                     length: storage.offset(from: range.location, to: range.endLocation))
                }
                return false
            }
            let expected = wraps ? NSRange(location: 512, length: 258) : NSRange(location: 2, length: text.utf16.count - 2)
            #expect(actual == expected)
        }
        #expect(storage.textStorage?.string.utf8.elementsEqual(text.utf8) == true)
    }
}

@Test @MainActor func navigationAcrossLayoutSegments() throws {
    let editor = NSTextView(usingTextLayoutManager: true)
    let storage = LeafStorage()
    let layout = try #require(editor.textLayoutManager)
    layout.replace(storage)
    let navigation = LeafNavigation(dataSource: layout)
    navigation.storage = storage
    layout.textSelectionNavigation = navigation
    editor.frame = NSRect(x: 0, y: 0, width: 720, height: 480)
    editor.textContainer?.size = NSSize(width: 700, height: 1_000_000)
    let word = String(repeating: "a", count: 20_032)
    editor.string = "p\n" + word + "\r\nz"
    for location in [513, 514, 515, 1026] {
        let start = NSRange(location: location, length: 0)
        editor.setSelectedRange(start)
        editor.moveToBeginningOfParagraph(nil)
        #expect(editor.selectedRange().location == 2)
        editor.setSelectedRange(start)
        editor.moveToEndOfParagraph(nil)
        #expect(editor.selectedRange().location == 2 + word.utf16.count)
        editor.setSelectedRange(start)
        editor.moveWordLeftAndModifySelection(nil)
        #expect(editor.selectedRange() == NSRange(location: 2, length: location - 2))
    }
}

@Test @MainActor func pagedTextKeepsSnapshotsAndPageBoundaries() throws {
    let storage = PagedStorage()
    let reference = NSTextStorage()
    let width = PagedStorage.pageSize
    let marker = "👩🏽‍🔬e\u{301}🇨🇳\r\n"
    let text = String(repeating: "a", count: width - 1) + marker + String(repeating: "b", count: width * 2)
    for buffer in [reference, storage] { buffer.mutableString.setString(text) }
    let snapshot = storage.string
    let write = storage.snapshot(bom: true)
    let font = NSFont.monospacedSystemFont(ofSize: 16, weight: .medium)
    let span = NSRange(location: width - 3, length: marker.utf16.count + 6)
    let operations = [
        (NSRange(location: width - 1, length: marker.utf16.count), "叶🌿"),
        (NSRange(location: width * 2, length: 0), marker),
        (NSRange(location: width - 2, length: width + 3 + marker.utf16.count), "ok")
    ]
    for buffer in [reference, storage] { buffer.addAttribute(.font, value: font, range: span) }
    for (range, value) in operations {
        for buffer in [reference, storage] { buffer.replaceCharacters(in: range, with: value) }
        #expect(reference.length == storage.length)
        #expect(storage.data(bom: false) == Data(reference.string.utf8))
        #expect(storage.data(bom: true) == Data(("\u{feff}" + reference.string).utf8))
        for i in width - 5 ... width + 20 {
            let actual = storage.attribute(.font, at: i, effectiveRange: nil) as? NSFont
            let expected = reference.attribute(.font, at: i, effectiveRange: nil) as? NSFont
            #expect(actual == expected)
        }
    }
    #expect(snapshot.utf8.elementsEqual(text.utf8))
    #expect(write() == Data(("\u{feff}" + text).utf8))
    storage.mutableString.setString("")
    #expect(storage.length == 0 && storage.data(bom: false).isEmpty)
    storage.mutableString.setString("重开")
    #expect(storage.string == "重开")
}

@Test @MainActor func pagedMarkedTextAndUndo() throws {
    let text = String(repeating: "id 123\n", count: 32_768)
    let editor = NSTextView(usingTextLayoutManager: true)
    let content = LeafStorage()
    let storage = PagedStorage()
    content.textStorage = storage
    editor.textLayoutManager?.replace(content)
    let delegate = UndoDelegate()
    editor.delegate = delegate
    editor.allowsUndo = true
    editor.string = text
    let manager = delegate.manager
    manager.groupsByEvent = false
    let location = PagedStorage.pageSize
    editor.setSelectedRange(NSRange(location: location, length: 0))
    manager.beginUndoGrouping()
    editor.setMarkedText("ye", selectedRange: NSRange(location: 2, length: 0),
                         replacementRange: editor.selectedRange())
    #expect(editor.hasMarkedText())
    editor.insertText("叶🌿", replacementRange: editor.markedRange())
    manager.endUndoGrouping()
    #expect(!editor.hasMarkedText())
    let changed = storage.data(bom: false)
    #expect(storage.mutableString.substring(with: NSRange(location: location, length: 3)) == "叶🌿")
    manager.undo()
    #expect(storage.data(bom: false) == Data(text.utf8))
    manager.redo()
    #expect(storage.data(bom: false) == changed)
    #expect(editor.textLayoutManager != nil)
}

@Test @MainActor func pagedUnicodeKeepsLinesAndUndo() throws {
    // The first physical page would split the surrogate pair without boundary handling.
    let text = "[\"" + String(repeating: "海🌿岸", count: 425_000) + "\",\r\n\"尾\"]\r\n"
    let (window, editor) = try openEditor("json", "\u{feff}" + text)
    defer { window.close() }
    guard let storage = editor.textStorage as? PagedStorage else {
        Issue.record("Long UTF-8 lines must use paged storage")
        return
    }
    let delegate = UndoDelegate()
    editor.delegate = delegate
    let manager = delegate.manager
    manager.groupsByEvent = false
    let start = 4 * PagedStorage.pageSize - 1
    let focus = NSRange(location: start, length: 2)
    #expect(storage.mutableString.substring(with: focus) == "🌿")
    func verify(_ expected: String) {
        var lines = LineMap()
        let native = expected as NSString
        lines.edit(native, range: NSRange(location: 0, length: native.length), delta: native.length)
        #expect(editor.lines.count == lines.count)
        #expect((0..<lines.count).allSatisfy { editor.lines.start($0) == lines.start($0) })
        #expect(editor.lines.length == native.length)
        #expect(storage.data(bom: editor.hasBOM) == Data(("\u{feff}" + expected).utf8))
    }
    verify(text)
    editor.setSelectedRange(focus)
    manager.beginUndoGrouping()
    editor.setMarkedText("ye", selectedRange: NSRange(location: 2, length: 0), replacementRange: focus)
    #expect(editor.hasMarkedText())
    editor.insertText("叶", replacementRange: editor.markedRange())
    manager.endUndoGrouping()
    let first = (text as NSString).replacingCharacters(in: focus, with: "叶")
    verify(first)
    let edit = NSRange(location: start, length: 1)
    manager.beginUndoGrouping()
    editor.insertText("\r\n🌊\u{2028}e\u{301}", replacementRange: edit)
    manager.endUndoGrouping()
    let second = (first as NSString).replacingCharacters(in: edit, with: "\r\n🌊\u{2028}e\u{301}")
    verify(second)
    manager.undo()
    verify(first)
    manager.undo()
    verify(text)
    manager.redo()
    manager.redo()
    verify(second)
}

@Test @MainActor func pagedSearchAcrossBreaksAndPages() throws {
    let editor = NSTextView(usingTextLayoutManager: true)
    let content = LeafStorage()
    content.textStorage = PagedStorage()
    editor.textLayoutManager?.replace(content)
    let lead = String(repeating: "a\n", count: PagedStorage.pageSize / 2 - 2)
    let text = lead + "AcrossPage\r\nLeaf\n" + lead + lead + "👩🏽‍🔬 last\n"
    editor.string = text
    let view = editor.string as NSString
    let reference = text as NSString
    for term in ["AcrossPage", "acrosspage", "\r\nLeaf", "👩🏽‍🔬", "last", "absent"] {
        for options: NSString.CompareOptions in [[], .literal, .caseInsensitive, .backwards, .regularExpression] {
            #expect(view.range(of: term, options: options) == reference.range(of: term, options: options))
        }
    }
}

@Test @MainActor func findNextVerifiesFoldedCandidatesAndEditedUnicode() {
    let width = PagedStorage.pageSize
    let padding = String(repeating: "n000000009\n", count: width / 10)
    let body = padding + "ABC@DEF\r\n" + padding + "Abc`Def\nN00-Frame9\n" + padding
    let storage = PagedStorage()
    storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: body)
    let finder = NSString.CompareOptions(rawValue: CFStringCompareFlags.compareLocalized.rawValue | 1)
    func compare(_ reference: String) {
        let text = storage.string as NSString
        let start = NSRange(location: 17, length: text.length - 20)
        for term in ["abc`def", "ABC@DEF", "n00-frame9", "n000000009", "KLmn", "xxxx", "zz99"] {
            for options in [finder, .caseInsensitive, .literal] {
                let expected = (reference as NSString).range(of: term, options: options, range: start)
                #expect(text.range(of: term, options: options, range: start) == expected)
            }
        }
    }
    compare(body)
    let change = NSRange(location: width - 1, length: 4)
    storage.replaceCharacters(in: change, with: "KLmn🌊")
    compare((body as NSString).replacingCharacters(in: change, with: "KLmn🌊"))
}

@Test @MainActor func indexedParagraphLayoutKeepsRealSeparators() throws {
    let storage = LeafStorage()
    let long = String(repeating: "abc👩🏽‍🔬e\u{301}叶", count: 2_100)
    for ending in ["", "\r\n", "\n", "\r", "\u{2029}"] {
        let text = "\n\r\n" + long + "\r\n\nshort\r" + long + ending
        let ns = text as NSString
        var lines = LineMap()
        lines.edit(ns, range: NSRange(location: 0, length: ns.length), delta: ns.length)
        storage.layoutLines = lines
        storage.textStorage?.setAttributedString(NSAttributedString(string: text))
        try checkElements(storage, text)
        var order = [NSRange]()
        let origin = storage.documentRange.location
        for reverse in [false, true] {
            var result = [NSRange]()
            _ = storage.enumerateTextElements(from: nil, options: reverse ? [.reverse] : []) { element in
                guard let p = element as? NSTextParagraph, let range = p.elementRange,
                      let separator = p.paragraphSeparatorRange else { Issue.record("Missing paragraph"); return false }
                let start = storage.offset(from: origin, to: range.location)
                let length = storage.offset(from: range.location, to: range.endLocation)
                let size = storage.offset(from: separator.location, to: separator.endLocation)
                let content = p.attributedString.string
                let expected = content.hasSuffix("\r\n") ? 2 : (content.last?.isNewline == true ? 1 : 0)
                #expect(size == expected)
                #expect(length <= 530)
                result.append(NSRange(location: start, length: length))
                return true
            }
            if reverse { #expect(Array(result.reversed()) == order) } else { order = result }
        }
    }
}

@Test @MainActor func longParagraphsAcrossPages() {
    let store = PagedStorage()
    store.useLargePages = true
    let width = PagedStorage.pageSize * 4
    let split = width * 2
    let text = "a\n" + String(repeating: "x", count: split - 3) + "\r\n"
        + String(repeating: "y", count: width + 3) + "\u{2029}tail"
    store.mutableString.setString(text)
    let before = store.string as NSString
    func paragraph(at index: Int) -> (span: NSRange, contentEnd: Int) {
        var start = 0, end = 0, content = 0
        (store.string as NSString).getParagraphStart(&start, end: &end, contentsEnd: &content,
                                                      for: NSRange(location: index, length: 1))
        return (NSRange(location: start, length: end - start), content)
    }
    let line = paragraph(at: split)
    #expect(line.span == NSRange(location: 2, length: split - 1))
    #expect(line.contentEnd == split - 1)
    let next = paragraph(at: split + 1)
    #expect(next.span.location == split + 1)
    #expect(next.contentEnd == split + width + 4)
    store.replaceCharacters(in: NSRange(location: 0, length: 1), with: "Leaf")
    #expect(paragraph(at: 5).span.location == 5)
    #expect(before.paragraphRange(for: NSRange(location: split, length: 1)) == line.span)
    for separator in ["\u{2028}", "\u{85}"] {
        store.replaceCharacters(in: NSRange(location: 8, length: 1), with: separator)
        let s = store.string as NSString
        let probe = NSRange(location: 10, length: 1)
        #expect(s.lineRange(for: probe).location == 9)
        #expect(s.paragraphRange(for: probe).location == 5)
        #expect(paragraph(at: 10).span.location == 5)
    }
    store.mutableString.setString(text)
    #expect(paragraph(at: split).span == line.span)
}

@Test @MainActor func pagedSlicesKeepAttributes() {
    let width = PagedStorage.pageSize
    let value = String(repeating: "a\n", count: width * 2)
    let storage = PagedStorage()
    storage.mutableString.setString(value)
    let reference = NSTextStorage(string: value)
    let color: NSAttributedString.Key = .foregroundColor
    for buffer in [storage, reference] {
        buffer.addAttribute(color, value: NSColor.systemTeal,
                            range: NSRange(location: width - 8, length: 15))
    }
    for range in [NSRange(location: width - 19, length: 19),
                  NSRange(location: width - 10, length: 25),
                  NSRange(location: width + 1, length: 10),
                  NSRange(location: storage.length, length: 0)] {
        let actual = storage.attributedSubstring(from: range)
        let expected = reference.attributedSubstring(from: range)
        #expect(actual.isEqual(to: expected))
    }
}
