import AppKit

// TextKit normally lays out a paragraph as a unit. For minified sources give
// it bounded layout elements, without adding characters to the text storage.
final class LeafStorage: NSTextContentStorage, NSTextContentStorageDelegate {
    static let threshold = 16_384
    var segmentsEnabled = true {
        didSet {
            guard segmentsEnabled != oldValue, let textStorage, textStorage.length > Self.threshold else { return }
            cache.removeAllObjects()
            textStorage.edited(.editedAttributes, range: NSRange(location: 0, length: textStorage.length), changeInLength: 0)
        }
    }
    fileprivate var navigatingSource = false
    private static let step = 256
    var wrapsJSON = false
    private let controls = CharacterSet.controlCharacters as NSCharacterSet
    private final class Part: NSTextParagraph {
        var separator: NSTextRange?
        var colorRange: NSRange?
        override var attributedString: NSAttributedString {
            guard let colorRange, let manager = textContentManager as? LeafStorage,
                  let paint = manager.colorSlice else { return super.attributedString }
            if let cached = manager.paintCache.object(forKey: self) { return cached }
            let colored = paint(super.attributedString, colorRange)
            manager.paintCache.setObject(colored, forKey: self)
            return colored
        }
        override var paragraphContentRange: NSTextRange? {
            guard let elementRange, let separator else { return elementRange }
            return NSTextRange(location: elementRange.location, end: separator.location)
        }
        override var paragraphSeparatorRange: NSTextRange? {
            separator ?? elementRange.map { NSTextRange(location: $0.endLocation) }
        }
    }
    var colorSlice: ((NSAttributedString, NSRange) -> NSAttributedString)?
    // Layout fragments reference their elements weakly. Evicting an element
    // can trigger layout from the start. Only cache the expendable color runs.
    private let paintCache: NSCache<Part, NSAttributedString> = {
        let cache = NSCache<Part, NSAttributedString>()
        cache.countLimit = 96
        return cache
    }()
    private final class PaintedParagraph: NSTextParagraph {}
    static func isColored(_ element: NSTextElement?) -> Bool {
        element is PaintedParagraph || (element as? Part)?.colorRange != nil
    }

    func textContentStorage(_ content: NSTextContentStorage, textParagraphWith range: NSRange) -> NSTextParagraph? {
        guard layoutLines == nil, let storage = content.textStorage, storage.length > LineMap.largeSize,
              range.length > 0, range.length <= 2048, let colorSlice else { return nil }
        return PaintedParagraph(attributedString: colorSlice(storage.attributedSubstring(from: range), range))
    }

    private final class Group {
        let start: Int
        var parts = [Int: Part]()
        init(_ start: Int) { self.start = start }
    }
    private let cache = NSMapTable<NSTextElement, Group>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

    // A paragraph may span thousands of layout elements. Resolve both ends
    // from the editor's index without copying or walking the entire line.
    var layoutLines: LineMap?
    private var indexedGroups = [Int: Group]()

    var viewportStart: Int {
        guard let viewport = textLayoutManagers.first?.textViewportLayoutController.viewportRange else { return 0 }
        return offset(from: documentRange.location, to: viewport.location)
    }

    override func processEditing(for storage: NSTextStorage, edited mask: NSTextStorageEditActions,
        range: NSRange, changeInLength delta: Int, invalidatedRange: NSRange) {
        // Slice offsets can move from the edited line onwards. Keep earlier
        // elements and their geometry together. Include the preceding code
        // unit because an edit may form or split a CRLF pair.
        var invalid = invalidatedRange
        // Only extend layout invalidation. Expanding the edited character range
        // would also move the insertion point and break undo coalescing.
        if mask.contains(.editedCharacters), let markdown = delegate as? MarkdownParagraphs,
           markdown.invalidate(in: storage.mutableString, range: range, delta: delta, viewportStart: viewportStart) {
            let end = min(storage.length, NSMaxRange(range) + MarkdownParagraphs.lookBehind)
            invalid = NSUnionRange(invalid, NSRange(location: range.location, length: end - range.location))
        }
        var start = 0
        if mask.contains(.editedCharacters), !indexedGroups.isEmpty {
            let first = min(range.location, invalidatedRange.location)
            if first > 0, first <= storage.length, let lines = layoutLines, lines.length == storage.length {
                start = paragraph(at: first - 1, text: storage.mutableString, lines: lines).span.location
            }
            invalid = NSRange(location: start, length: storage.length - start)
        }
        if start > 0 { indexedGroups = indexedGroups.filter { $0.key < start } }
        else { indexedGroups.removeAll(keepingCapacity: true) }
        super.processEditing(for: storage, edited: mask, range: range,
                             changeInLength: delta, invalidatedRange: invalid)
    }

    private func paragraph(at index: Int, text: NSString, lines: LineMap) -> (span: NSRange, contentEnd: Int) {
        let n = lines.line(at: index), start = lines.start(n), last = lines.end(n)
        if last == lines.length { return (NSRange(location: start, length: last - start), last) }
        let crlf = last > start && text.character(at: last) == 10 && text.character(at: last - 1) == 13
        return (NSRange(location: start, length: last + 1 - start), crlf ? last - 1 : last)
    }

    // Prefer object and array boundaries to cutting a key in half. Keep the
    // search short and deterministic in both enumeration directions.
    private func jsonBreak(before index: Int, in text: NSString) -> Int {
        withUnsafeTemporaryAllocation(of: UInt16.self, capacity: 64) { s in
            text.getCharacters(s.baseAddress!, range: NSRange(location: index - s.count, length: s.count))
            var comma: Int?
            for i in stride(from: s.count - 1, through: 1, by: -1) where s[i] == 44 {
                let offset = index - s.count + i + 1
                if s[i - 1] == 125 || s[i - 1] == 93 { return offset }
                if comma == nil { comma = offset }
            }
            return comma ?? index
        }
    }

    override func enumerateTextElements(from anchor: (any NSTextLocation)?,
        options: NSTextContentManager.EnumerationOptions = [],
        using block: (NSTextElement) -> Bool) -> (any NSTextLocation)? {
        guard segmentsEnabled, !navigatingSource, let storage = textStorage, storage.length > Self.threshold else {
            return super.enumerateTextElements(from: anchor, options: options, using: block)
        }
        let reverse = options.contains(.reverse)
        let origin = documentRange.location
        let position = anchor.map { offset(from: origin, to: $0) } ?? (reverse ? storage.length : 0)
        var stop: (any NSTextLocation)?
        func visit(_ text: NSAttributedString, length: Int, separator: NSTextRange?, group: Group) -> Bool {
            let base = group.start
            let baseOffset = text === storage ? base : 0
            let last = length > Self.threshold ? (length - 3) / Self.step : 0
            var cluster = NSRange()
            func boundary(_ n: Int) -> Int {
                if n <= 0 { return 0 }
                if n > last { return length }
                if let range = group.parts[n]?.colorRange { return range.location - base }
                // A single cluster can span many slices. Scan it only once.
                let raw = base + n * Self.step
                let index = wrapsJSON ? jsonBreak(before: raw, in: storage.mutableString) : raw
                if !NSLocationInRange(index, cluster) {
                    let s = storage.mutableString
                    cluster = s.rangeOfComposedCharacterSequence(at: index)
                    // Format marks can join two separate NSString clusters.
                    if cluster.location > base, controls.characterIsMember(s.character(at: cluster.location - 1)) ||
                        controls.characterIsMember(s.character(at: cluster.location)) {
                        let source = storage.string
                        let end = source.index(after: String.Index(utf16Offset: cluster.location, in: source))
                        cluster = NSRange(source.index(before: end)..<end, in: source)
                    }
                }
                // NSString can group leading combining marks with the preceding newline.
                return max(0, cluster.location - base)
            }
            // A trailing CRLF (or a single final character) stays with the
            // preceding part, even when enumerating from within that suffix.
            var n = max(0, min(last, (position - base) / Self.step))
            if reverse, boundary(n) >= position - base { n -= 1 }
            while n < last, boundary(n + 1) <= position - base - (reverse ? 1 : 0) { n += 1 }
            var edge = boundary(reverse ? n + 1 : n)
            while n >= 0, n <= last {
                let next = boundary(reverse ? n : n + 1)
                let (lo, hi) = reverse ? (next, edge) : (edge, next)
                edge = next
                if hi > lo {
                    let part: Part
                    if let existing = group.parts[n] {
                        part = existing
                    } else {
                        let styled = length <= Self.threshold && text === storage
                            ? delegate?.textContentStorage?(self, textParagraphWith: NSRange(location: base, length: length)) : nil
                        let portion = styled?.attributedString ?? text.attributedSubstring(from: NSRange(location: baseOffset + lo, length: hi - lo))
                        let slice = Part(attributedString: portion)
                        if length > Self.threshold, colorSlice != nil {
                            slice.colorRange = NSRange(location: base + lo, length: hi - lo)
                        }
                        if hi == length { slice.separator = separator }
                        guard let from = self.location(origin, offsetBy: base + lo),
                              let to = self.location(origin, offsetBy: base + hi) else { return false }
                        slice.textContentManager = self
                        slice.elementRange = NSTextRange(location: from, end: to)
                        part = slice
                        group.parts[n] = part
                    }
                    if !block(part) {
                        stop = reverse ? part.elementRange?.location : part.elementRange?.endLocation
                        return false
                    }
                }
                n += reverse ? -1 : 1
            }
            return true
        }
        // Getting the host paragraph first would copy the whole minified line
        // on every edit. Keep real paragraph endings, including trailing CRLF.
        if let lines = layoutLines, lines.length == storage.length {
            let text = storage.mutableString
            var probe = reverse ? position - 1 : position
            while probe >= 0 && probe < storage.length {
                let line = paragraph(at: probe, text: text, lines: lines)
                let start = line.span.location, end = NSMaxRange(line.span)
                guard start <= probe, probe < end else { break }
                var separator: NSTextRange?
                if line.contentEnd < end, let a = location(origin, offsetBy: line.contentEnd),
                   let b = location(origin, offsetBy: end) {
                    separator = NSTextRange(location: a, end: b)
                }
                let group = indexedGroups[start] ?? Group(start)
                indexedGroups[start] = group
                if !visit(storage, length: line.span.length, separator: separator, group: group) { break }
                probe = reverse ? start - 1 : end
            }
            return stop ?? (reverse ? origin : documentRange.endLocation)
        }
        let end = super.enumerateTextElements(from: anchor, options: options) { element in
            guard let paragraph = element as? NSTextParagraph, let range = element.elementRange,
                  paragraph.attributedString.length > Self.threshold else { return block(element) }
            let base = self.offset(from: origin, to: range.location)
            let length = paragraph.attributedString.length
            guard base >= 0, base <= storage.length, length <= storage.length - base else {
                return block(element)
            }
            let group: Group
            if let prior = cache.object(forKey: element), prior.start == base {
                group = prior
            } else {
                group = Group(base)
                cache.setObject(group, forKey: element)
            }
            return visit(paragraph.attributedString, length: length,
                         separator: paragraph.paragraphSeparatorRange, group: group)
        }
        return stop ?? end
    }
}

// Word, sentence and paragraph commands operate on real source boundaries.
final class LeafNavigation: NSTextSelectionNavigation {
    weak var storage: LeafStorage?
    override func destinationSelection(for selection: NSTextSelection, direction: Direction,
        destination: Destination, extending: Bool, confined: Bool) -> NSTextSelection? {
        let prior = storage?.navigatingSource ?? false
        if destination == .word || destination == .paragraph || destination == .sentence {
            storage?.navigatingSource = true
        }
        defer { storage?.navigatingSource = prior }
        return super.destinationSelection(for: selection, direction: direction, destination: destination,
                                          extending: extending, confined: confined)
    }
}
