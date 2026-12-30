import Foundation

// Break positions and the NSTextView selection both use UTF-16 offsets.
// Update the character before a splice as well: an edit may join or split CRLF.
struct LineMap {
    private(set) var ends: [Int] = []
    private(set) var length = 0
    static let limit = 16 * 1024 * 1024
    var available: Bool { length <= Self.limit }
    var count: Int { ends.count + 1 }

    mutating func edit(_ text: NSString, range: NSRange, delta: Int) {
        let freshLength = text.length
        defer { length = freshLength }
        if freshLength > Self.limit { ends.removeAll(); return }
        guard available, freshLength - delta == length, range.location != NSNotFound,
              range.location <= freshLength, range.length <= freshLength - range.location,
              range.length >= delta else {
            ends = Self.find(text, 0, freshLength)
            return
        }
        let left = max(0, range.location - 1)
        let end = NSMaxRange(range)
        let lo = line(at: left), hi = line(at: end - delta)
        if delta != 0 && hi < ends.count {
            ends.withUnsafeMutableBufferPointer { buffer in
                for i in hi..<buffer.count { buffer[i] += delta }
            }
        }
        let breaks = Self.find(text, left, end)
        if lo != hi || !breaks.isEmpty { ends.replaceSubrange(lo..<hi, with: breaks) }
    }
    private static func find(_ text: NSString, _ start: Int, _ end: Int) -> [Int] {
        guard end > start else { return [] }
        var result = [Int]()
        // Keep the scratch space bounded. One unit of lookahead handles a
        // CRLF split at either a chunk boundary or the end of an edit.
        let chunk = min(16_384, end - start)
        withUnsafeTemporaryAllocation(of: UInt16.self, capacity: chunk + 1) { units in
            for base in stride(from: start, to: end, by: chunk) {
                let count = min(chunk, end - base)
                let n = min(count + 1, text.length - base)
                text.getCharacters(units.baseAddress!, range: NSRange(location: base, length: n))
                for i in 0..<count {
                    let ch = units[i]
                    if ch == 10 || ch == 0x85 || ch == 0x2028 || ch == 0x2029 ||
                        (ch == 13 && (i + 1 == n || units[i + 1] != 10)) {
                        result.append(base + i)
                    }
                }
            }
        }
        return result
    }
    func line(at offset: Int) -> Int {
        var lo = 0, hi = ends.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if ends[mid] < offset { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
    func start(_ line: Int) -> Int {
        line > 0 && line <= ends.count ? ends[line - 1] + 1 : 0
    }
    func lineLength(at offset: Int) -> Int {
        let n = line(at: offset)
        return (n < ends.count ? ends[n] : length) - start(n)
    }
}

struct Section {
    let title: String
    let offset: Int
    let depth: Int

    // Only invoked when the user opens the outline menu. No indexing while typing.
    static func outline(_ text: NSString, mode: Mode, lines: LineMap) -> [Section] {
        guard lines.available else { return [] }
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
            let stop = i < lines.ends.count ? lines.ends[i] : text.length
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
