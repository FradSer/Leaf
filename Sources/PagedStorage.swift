import AppKit

// Only the first and last paragraphs in a page can span other pages.
private struct TextPage {
    var value: NSAttributedString
    let firstBreak: Int
    let lastStart: Int

    init(_ value: NSAttributedString) {
        self.value = value
        let s = value.string as NSString
        var first = 0, last = 0
        s.getParagraphStart(nil, end: nil, contentsEnd: &first, for: NSRange(location: 0, length: 0))
        if first < s.length {
            s.getParagraphStart(&last, end: nil, contentsEnd: nil, for: NSRange(location: s.length, length: 0))
        }
        firstBreak = first
        lastStart = last
    }
}

// An immutable NSString snapshot remains valid across edits.
private final class PagedText: NSString {
    private var slices = [NSString]()
    private var starts = [0]

    typealias Paragraph = (span: NSRange, contentEnd: Int)
    private var longParagraphs = [Paragraph]()

    convenience init(_ pages: [TextPage]) {
        self.init()
        slices = pages.map { $0.value.string as NSString }
        starts.reserveCapacity(slices.count + 1)
        for slice in slices { starts.append(starts.last! + slice.length) }

        // Rebuild the sparse list from page edges, without rereading long
        // paragraphs. A CR at the end of a page can pair with the next LF.
        var start = 0
        for (i, page) in pages.enumerated() where page.firstBreak < page.value.length {
            let end = starts[i] + page.firstBreak
            if end - start >= PagedStorage.pageSize {
                let crlf = character(at: end) == 13 && end + 1 < length && character(at: end + 1) == 10
                longParagraphs.append((NSRange(location: start, length: end - start + (crlf ? 2 : 1)), end))
            }
            start = starts[i] + page.lastStart
        }
        if length - start >= PagedStorage.pageSize {
            longParagraphs.append((NSRange(location: start, length: length - start), length))
        }
    }

    func paragraph(_ range: NSRange) -> Paragraph? {
        if range.location == length, range.length == 0, longParagraphs.last?.contentEnd == length { return longParagraphs.last }
        return longParagraphs.first { NSLocationInRange(range.location, $0.span) && NSMaxRange(range) <= NSMaxRange($0.span) }
    }

    override func getParagraphStart(_ startPtr: UnsafeMutablePointer<Int>?, end endPtr: UnsafeMutablePointer<Int>?,
                                    contentsEnd contentsEndPtr: UnsafeMutablePointer<Int>?, for range: NSRange) {
        guard let p = paragraph(range) else {
            return super.getParagraphStart(startPtr, end: endPtr, contentsEnd: contentsEndPtr, for: range)
        }
        startPtr?.pointee = p.span.location
        endPtr?.pointee = NSMaxRange(p.span)
        contentsEndPtr?.pointee = p.contentEnd
    }
    override func paragraphRange(for range: NSRange) -> NSRange {
        paragraph(range)?.span ?? super.paragraphRange(for: range)
    }

    override func range(of term: String, options: NSString.CompareOptions,
                        range: NSRange, locale: Locale?) -> NSRange {
        let step = PagedStorage.pageSize
        guard range.length > 2 * step, range.location >= 0, range.location <= length - range.length,
              locale == nil, options.intersection([.backwards, .anchored, .regularExpression]).isEmpty,
              !term.isEmpty, term.utf16.count <= step, term.utf8.allSatisfy({ (32...126).contains($0) }),
              range.location == 0 || rangeOfComposedCharacterSequence(at: range.location).location == range.location else {
            return super.range(of: term, options: options, range: range, locale: locale)
        }
        // Horspool can reject entire ASCII blocks. Folding bit 5 and checking
        // only three positions may admit extra candidates. Foundation still
        // decides every positive match, and all mixed-script or numeric cases.
        let key = term.utf16.map { $0 | 0x20 }
        let last = key.count - 1, middle = key.count / 2
        var shift = [Int](repeating: key.count, count: 128)
        for i in 0..<last { shift[Int(key[i])] = last - i }
        func possible(_ part: NSRange) -> Bool {
            guard key.count >= 4, !options.contains(.numeric) else { return true }
            return withUnsafeTemporaryAllocation(of: UInt16.self, capacity: part.length) { units in
                getCharacters(units.baseAddress!, range: part)
                guard units.reduce(0, |) < 128 else { return true }
                var i = last
                while i < units.count {
                    let c = units[i] | 0x20
                    if c == key[last], units[i - last + middle] | 0x20 == key[middle],
                       units[i - last] | 0x20 == key[0] { return true }
                    i += shift[Int(c)]
                }
                return false
            }
        }
        // Printable ASCII terms cannot cross a line ending.
        var start = range.location
        let end = NSMaxRange(range)
        while end - start > step {
            let tail = NSRange(location: start + step / 2, length: step / 2)
            var stop = super.range(of: "\n", options: [.backwards, .literal], range: tail, locale: nil)
            if stop.location == NSNotFound {
                stop = super.range(of: "\r", options: [.backwards, .literal], range: tail, locale: nil)
            }
            if stop.location == NSNotFound { break }
            let part = NSRange(location: start, length: NSMaxRange(stop) - start)
            if possible(part) {
                let hit = autoreleasepool { (substring(with: part) as NSString).range(of: term, options: options) }
                if hit.location != NSNotFound { return NSRange(location: start + hit.location, length: hit.length) }
            }
            start = NSMaxRange(stop)
        }
        return super.range(of: term, options: options, range: NSRange(location: start, length: end - start), locale: nil)
    }

    func start(_ page: Int) -> Int { starts[page] }
    func page(_ offset: Int) -> Int {
        var lo = 0, hi = slices.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if starts[mid + 1] <= offset { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    // Swift takes an immutable copy when bridging NSString to String. A page
    // snapshot never changes, so copying must not flatten the document.
    override func copy(with zone: NSZone? = nil) -> Any { self }
    override var length: Int { starts[slices.count] }
    override func character(at index: Int) -> unichar {
        let p = page(index)
        return slices[p].character(at: index - starts[p])
    }
    override func getCharacters(_ buffer: UnsafeMutablePointer<unichar>, range: NSRange) {
        var p = page(range.location)
        var i = range.location
        while i < NSMaxRange(range) {
            let end = min(starts[p + 1], NSMaxRange(range))
            slices[p].getCharacters(buffer + (i - range.location),
                range: NSRange(location: i - starts[p], length: end - i))
            i = end
            p += 1
        }
    }
}

// Keep physical pages independent of TextKit paragraphs and user-visible lines.
final class PagedStorage: NSTextStorage {
    static let pageSize = 65_536
    var useLargePages = false
    private var text = PagedText()
    private var pages = [TextPage]()
    private var hasLineOnlyBreaks = false

    func longLine(at index: Int) -> (span: NSRange, contentEnd: Int)? {
        guard !hasLineOnlyBreaks else { return nil }
        return text.paragraph(NSRange(location: index, length: 1))
    }

    override var string: String { text as String }
    override var length: Int { text.length }

    // Layout slices usually fit in a single immutable page. Ask it for
    // the attributed text directly, avoiding repeated attribute bridging.
    override func attributedSubstring(from range: NSRange) -> NSAttributedString {
        let p = text.page(range.location)
        guard range.length > 0, NSMaxRange(range) <= text.start(p + 1) else {
            return super.attributedSubstring(from: range)
        }
        ensureAttributesAreFixed(in: range)
        let local = NSRange(location: range.location - text.start(p), length: range.length)
        return pages[p].value.attributedSubstring(from: local)
    }

    override var fixesAttributesLazily: Bool { true }
    override func attributes(at index: Int, effectiveRange range: NSRangePointer?) -> [NSAttributedString.Key: Any] {
        ensureAttributesAreFixed(in: NSRange(location: index, length: 1))
        return rawAttributes(at: index, effectiveRange: range)
    }

    private func rawAttributes(at index: Int, effectiveRange range: NSRangePointer?) -> [NSAttributedString.Key: Any] {
        let p = text.page(index)
        let attributes = pages[p].value.attributes(at: index - text.start(p), effectiveRange: range)
        range?.pointee.location += text.start(p)
        return attributes
    }

    override func setAttributes(_ attrs: [NSAttributedString.Key: Any]?, range: NSRange) {
        guard range.length > 0 else { return }
        for p in text.page(range.location)...text.page(NSMaxRange(range) - 1) {
            let base = text.start(p)
            let begin = max(range.location, base), end = min(NSMaxRange(range), text.start(p + 1))
            if begin == base && end == text.start(p + 1) {
                pages[p].value = NSAttributedString(string: pages[p].value.string, attributes: attrs)
            } else {
                let page = NSMutableAttributedString(attributedString: pages[p].value)
                page.setAttributes(attrs, range: NSRange(location: begin - base, length: end - begin))
                pages[p].value = NSAttributedString(attributedString: page)
            }
        }
        edited(.editedAttributes, range: range, changeInLength: 0)
    }

    private func split(_ value: NSString, make: (NSRange) -> NSAttributedString) -> [TextPage] {
        // Coarser pages reduce TextKit attribute checks on long paragraphs.
        let pageSize = Self.pageSize * (useLargePages ? 4 : 1)
        var parts = [TextPage]()
        var start = 0
        while start < value.length {
            // Balance the last two pages to avoid creating a new page for every keystroke.
            let remaining = value.length - start
            var end = remaining <= pageSize ? value.length : start + min(remaining / 2, pageSize)
            if end < value.length, UTF16.isLeadSurrogate(value.character(at: end - 1)) { end -= 1 }
            parts.append(TextPage(make(NSRange(location: start, length: end - start))))
            start = end
        }
        return parts
    }

    override func replaceCharacters(in range: NSRange, with str: String) {
        // An insertion inherits the preceding attributes, a replacement the first replaced ones.
        let first = max(0, range.location - (range.length == 0 ? 1 : 0))
        let attrs = length > 0 ? rawAttributes(at: first, effectiveRange: nil) : [:]
        let value = str as NSString
        // NEL and LS separate lines but not paragraphs. Once either appears,
        // let Foundation resolve line breaks until the next full replacement.
        if range.length == length { hasLineOnlyBreaks = false }
        if !hasLineOnlyBreaks, str.utf8.count != value.length {
            hasLineOnlyBreaks = str.unicodeScalars.contains { $0.value == 0x85 || $0.value == 0x2028 }
        }
        if range.length == length {
            pages = split(value) { NSAttributedString(string: value.substring(with: $0), attributes: attrs) }
        } else {
            let p = text.page(first), end = NSMaxRange(range)
            let q = text.page(max(first, end - 1)) + 1
            let joined = NSMutableAttributedString()
            if range.location > text.start(p) {
                joined.append(pages[p].value.attributedSubstring(from: NSRange(location: 0, length: range.location - text.start(p))))
            }
            joined.append(NSAttributedString(string: str, attributes: attrs))
            if end < text.start(q) {
                let suffix = NSRange(location: end - text.start(q - 1), length: text.start(q) - end)
                joined.append(pages[q - 1].value.attributedSubstring(from: suffix))
            }
            pages.replaceSubrange(p..<q, with: split(joined.mutableString, make: joined.attributedSubstring(from:)))
        }
        text = PagedText(pages)
        edited(.editedCharacters, range: range, changeInLength: value.length - range.length)
    }

    func data(bom: Bool) -> Data {
        snapshot(bom: bom)()
    }

    // Capture only immutable strings. Subsequent edits replace pages and may
    // proceed while a background file writer encodes the previous contents.
    func snapshot(bom: Bool) -> @Sendable () -> Data {
        let parts = pages.map { $0.value.string }
        let count = length
        return { Self.encode(parts, length: count, bom: bom) }
    }

    private static func encode(_ parts: [String], length: Int, bom: Bool) -> Data {
        var data = Data()
        data.reserveCapacity(length + 3)
        if bom { data.append(contentsOf: [0xEF, 0xBB, 0xBF]) }
        for content in parts {
            // A Cocoa page may expose only UTF-16. Iterating its UTF-8
            // view twice (count, then copy) would repeat the conversion.
            if content.utf8.withContiguousStorageIfAvailable({ data.append(contentsOf: $0) }) == nil {
                data.append(Source.encode(content, bom: false))
            }
        }
        return data
    }
}
