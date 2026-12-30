import Foundation
import simd

// Keep offsets local to each block. An insertion in the first line moves
// one header per later block, never all of the individual line endings.
struct LineMap {
    private struct Block {
        var offset: Int
        var line: Int
        var breaks: [UInt16]
        let resetsString: Bool
        let firstQuote: UInt16?
        let escapedFirstQuote: UInt16?
        let tail: Quotes
        var outgoing = Quotes()
    }
    // A wrapped JSON value can span many blocks. Only the final line of a
    // block can continue into the next one. Keep its quote and escape parity
    // so a distant viewport need not tokenize the prefix of a minified file.
    struct Quotes {
        private(set) var inside = false
        private(set) var escaped = false
        private var first: UInt16?

        mutating func read(_ units: UnsafeBufferPointer<UInt16>) {
            var i = 0
            while i < units.count {
                // Count quotation marks eight at a time in unescaped spans.
                if !escaped, first != nil, i <= units.count - 8 {
                    let v = UnsafeRawPointer(units.baseAddress! + i).loadUnaligned(as: SIMD8<UInt16>.self)
                    if simd_reduce_min(v ^ 92) != 0 {
                        let notQuotes = simd_min(v ^ 34, SIMD8(repeating: 1))
                        if simd_reduce_add(notQuotes) & 1 != 0 { inside.toggle() }
                        i += 8
                        continue
                    }
                }
                let ch = units[i]
                if first == nil, ch != 92 { first = ch }
                if ch == 34, !escaped { inside.toggle() }
                escaped = ch == 92 && !escaped
                i += 1
            }
        }
        mutating func append(_ next: Quotes) {
            if next.inside { inside.toggle() }
            if escaped, next.first == 34 { inside.toggle() }
            escaped = next.escaped != (escaped && next.first == nil)
        }
    }
    private var blocks: [Block] = []
    private(set) var length = 0
    private(set) var count = 1
    static let largeSize = 16 * 1024 * 1024
    var isLarge: Bool { length > Self.largeSize }
    private static let step = 32_768

    mutating func edit(_ text: NSString, range: NSRange, delta: Int) {
        let size = text.length
        var lo = 0, hi = blocks.count
        if !blocks.isEmpty, size - delta == length, range.location != NSNotFound,
           range.location <= size, range.length <= size - range.location, range.length >= delta {
            // A splice can split or join a CRLF, including across a block edge.
            lo = block { $0.offset <= max(0, range.location - 1) }
            hi = block { $0.offset < NSMaxRange(range) - delta } + 1
            hi = max(lo + 1, hi)
            if hi < blocks.count, blocks[hi].offset + delta - blocks[lo].offset < Self.step / 2 {
                hi += 1
            }
        }
        let start = blocks.isEmpty ? 0 : blocks[lo].offset
        let stop = hi == blocks.count ? size : blocks[hi].offset + delta
        var line = blocks.isEmpty ? 0 : blocks[lo].line
        let previous = hi == blocks.count ? count - 1 : blocks[hi].line
        var replacement = [Block]()
        var base = start
        while base < stop {
            let end = stop - base > Self.step * 2 ? base + Self.step : stop
            let block = Self.find(text, base, end, line)
            replacement.append(block)
            line += block.breaks.count
            base = end
        }
        let added = line - previous
        blocks.replaceSubrange(lo..<hi, with: replacement)
        var state = lo == 0 ? Quotes() : blocks[lo - 1].outgoing
        for i in lo..<blocks.count {
            if i >= lo + replacement.count {
                blocks[i].offset += delta
                blocks[i].line += added
            }
            if blocks[i].resetsString { state = Quotes() }
            state.append(blocks[i].tail)
            blocks[i].outgoing = state
        }
        length = size
        count += added
    }

    private static func find(_ text: NSString, _ start: Int, _ end: Int, _ line: Int) -> Block {
        let n = end - start
        var result = [UInt16]()
        var tail = Quotes()
        var firstQuote, escapedFirstQuote: UInt16?
        var reset = 0
        withUnsafeTemporaryAllocation(of: UInt16.self, capacity: n + 1) { units in
            // One unit of lookahead tells whether the last CR forms a pair.
            text.getCharacters(units.baseAddress!, range: NSRange(location: start, length: min(n + 1, text.length - start)))
            if end == text.length { units[n] = 0 }
            func record(_ i: Int) {
                let ch = units[i]
                if ch == 10 || ch == 0x85 || ch == 0x2028 || ch == 0x2029 ||
                    (ch == 13 && units[i + 1] != 10) {
                    result.append(UInt16(i))
                    // NEL, LS and PS are display breaks, but valid in a JSON string.
                    if ch == 10 || ch == 13 { reset = i + 1 }
                }
            }
            var i = 0
            while i <= n - 8 {
                let v = UnsafeRawPointer(units.baseAddress! + i).loadUnaligned(as: SIMD8<UInt16>.self)
                let breaks = simd_min(simd_min(v ^ 10, v ^ 13), simd_min(v ^ 0x85, (v & 0xfffe) ^ 0x2028))
                if simd_reduce_min(breaks) == 0 {
                    for j in i..<(i + 8) { record(j) }
                }
                i += 8
            }
            for j in i..<n { record(j) }
            let s = UnsafeBufferPointer(rebasing: units[..<n])
            if start > 0 {
                firstQuote = delimiter(s, from: 0)
                escapedFirstQuote = s[0] == 34 || s[0] == 92 ? delimiter(s, from: 1) : firstQuote
            }
            if end < text.length {
                tail.read(UnsafeBufferPointer(rebasing: s[reset...]))
            }
        }
        return Block(offset: start, line: line, breaks: result, resetsString: reset > 0,
                     firstQuote: firstQuote, escapedFirstQuote: escapedFirstQuote, tail: tail)
    }

    func quotes(in text: NSString, from start: Int, to offset: Int) -> Quotes {
        var state = Quotes()
        guard offset > 0 else { return state }
        let last = block { $0.offset <= offset }
        let base = blocks[last].offset
        var start = start
        while start > base {
            let c = text.character(at: start - 1)
            guard c == 0x85 || c == 0x2028 || c == 0x2029 else { break }
            start = self.start(line(at: start) - 1)
        }
        if last > 0, start <= base { state = blocks[last - 1].outgoing }
        start = max(start, base)
        if start < offset {
            withUnsafeTemporaryAllocation(of: UInt16.self, capacity: offset - start) { units in
                text.getCharacters(units.baseAddress!, range: NSRange(location: start, length: units.count))
                state.read(UnsafeBufferPointer(units))
            }
        }
        return state
    }

    // A key's colon may be far beyond a layout slice. Skip complete blocks
    // using their first unescaped quote, never copying a long string.
    private static func delimiter(_ s: UnsafeBufferPointer<UInt16>, from offset: Int) -> UInt16? {
        var i = offset
        while i < s.count {
            if i <= s.count - 8 {
                let v = UnsafeRawPointer(s.baseAddress! + i).loadUnaligned(as: SIMD8<UInt16>.self)
                let special = simd_min(simd_min(v ^ 10, v ^ 13), simd_min(v ^ 34, v ^ 92))
                if simd_reduce_min(special) != 0 { i += 8; continue }
            }
            if s[i] == 34 || s[i] == 10 || s[i] == 13 { return UInt16(i) }
            i += s[i] == 92 ? 2 : 1
        }
        return nil
    }

    func stringEnd(in text: NSString, from start: Int) -> Int? {
        guard start < length else { return nil }
        let index = block { $0.offset <= start }
        let stop = index + 1 < blocks.count ? blocks[index + 1].offset : length
        let local = withUnsafeTemporaryAllocation(of: UInt16.self, capacity: stop - start) { units in
            text.getCharacters(units.baseAddress!, range: NSRange(location: start, length: units.count))
            return Self.delimiter(UnsafeBufferPointer(units), from: 0)
        }
        if let local { return start + Int(local) }
        for i in (index + 1)..<blocks.count {
            let b = blocks[i]
            if let pos = blocks[i - 1].outgoing.escaped ? b.escapedFirstQuote : b.firstQuote {
                return b.offset + Int(pos)
            }
        }
        return nil
    }

    private func block(_ before: (Block) -> Bool) -> Int {
        var lo = 0, hi = blocks.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if before(blocks[mid]) { lo = mid + 1 } else { hi = mid }
        }
        return max(0, lo - 1)
    }
    func line(at offset: Int) -> Int {
        if offset >= length { return count - 1 }
        if offset <= 0 || count == 1 { return 0 }
        let b = blocks[block { $0.offset <= offset }]
        let local = offset - b.offset
        var lo = 0, hi = b.breaks.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if b.breaks[mid] < local { lo = mid + 1 } else { hi = mid }
        }
        return b.line + lo
    }
    func start(_ line: Int) -> Int {
        guard line > 0, line < count else { return 0 }
        let b = blocks[block { $0.line < line }]
        return b.offset + Int(b.breaks[line - b.line - 1]) + 1
    }
    func end(_ line: Int) -> Int { line + 1 < count ? start(line + 1) - 1 : length }
    func lineLength(at offset: Int) -> Int {
        let n = line(at: offset)
        return end(n) - start(n)
    }
}


struct Section {
    let title: String
    let offset: Int
    let depth: Int

    // Only invoked when the user opens the outline menu. No indexing while typing.
    static func outline(_ text: NSString, mode: Mode, lines: LineMap) -> [Section] {
        let expression: String
        switch mode.style {
        case "md":
            expression = #"^ {0,3}(#{1,6})[ \t]+(.+?)(?:[ \t]+#+)?[ \t]*$"#
        case "code", "hash":
            expression = #"^\s*+(?:(?:public|private|internal|fileprivate|open|static|mutating|final|class|async|export|override)\s++)*(?:class|actor|struct|protocol|enum|extension|def|func|function|fn|interface|type|trait)\s++([^\s({:<]+)"#
        case "config", "json":
            expression = #"^\s*+["']?([\p{L}\d_.-]++)["']?\s*+[:=]"#
        default:
            expression = #"^\s*+(\S.+)"#
        }
        guard let regex = try? NSRegularExpression(pattern: expression) else { return [] }
        var sections: [Section] = []
        var fence: MarkdownFence?
        var previous: (title: String, offset: Int)?
        for i in 0..<min(lines.count, 6000) {
            if sections.count == 120 { break }
            let first = lines.start(i)
            let stop = lines.end(i)
            let length = min(256, stop - first)
            guard length > 0 else { previous = nil; continue }
            let line = text.substring(with: NSRange(location: first, length: length))
                .trimmingCharacters(in: .newlines)
            if mode.style == "md" {
                if let boundary = MarkdownFence.parse(line, in: fence) {
                    if let open = fence {
                        if boundary.closes(open) { fence = nil }
                    } else { fence = boundary }
                    previous = nil
                    continue
                }
                if fence != nil { continue }
                // Underlined headings point to the text above the rule.
                let candidate = previous
                previous = nil
                if line.hasPrefix("    ") || line.hasPrefix("\t") { continue }
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard let initial = trimmed.first else { continue }
                if (initial == "-" || initial == "="), trimmed.allSatisfy({ $0 == initial }) {
                    if let candidate {
                        sections.append(Section(title: String(candidate.title.prefix(62)), offset: candidate.offset,
                                                depth: initial == "=" ? 0 : 1))
                    }
                    continue
                }
                if !trimmed.hasPrefix(">"), !["- ", "* ", "+ "].contains(where: trimmed.hasPrefix) {
                    previous = (trimmed, first)
                }
            }
            let part = line as NSString
            guard let m = regex.firstMatch(in: part as String, range: NSRange(location: 0, length: part.length)) else { continue }
            previous = nil
            let level = mode.style == "md" ? max(0, m.range(at: 1).length - 1) : 0
            let name = part.substring(with: m.range(at: m.numberOfRanges - 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty {
                sections.append(Section(title: String(name.prefix(62)), offset: first, depth: level))
            }
        }
        return sections
    }
}
