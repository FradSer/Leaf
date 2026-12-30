import Foundation

enum DiagramKind: String, Sendable, CaseIterable {
    case mermaid, geojson, topojson, stl

    var title: String {
        switch self {
        case .mermaid: "Mermaid"
        case .geojson: "GeoJSON"
        case .topojson: "TopoJSON"
        case .stl: "STL"
        }
    }
}

// The same fence can begin a diagram, a Markdown example or literal text
// in the outline. A list item adds its marker width to continuation lines.
struct MarkdownFence: Sendable {
    let marker: UInt16
    let width: Int
    let quotes: Int
    let info: String
    private let listIndent: Int
    fileprivate let indent: Int

    fileprivate static let pattern = try! NSRegularExpression(
        pattern: #"(?m)^((?: {0,3}>[ \t]?)*+)((?: {0,3}(?:[-+*]|[0-9]{1,9}[.)])[ \t]{1,4}+(?![ \t]))*+)([ \t]*+)(\x60{3,}+|~{3,}+)([^\r\n]*)"#)

    static func parse(_ line: String, in opening: MarkdownFence? = nil) -> Self? {
        // Most source lines cannot start a list, quote or fence.
        switch line.utf8.first ?? 0 {
        case 9, 32, 42, 43, 45, 48...57, 62, 96, 126: break
        default: return nil
        }
        guard line.utf8.contains(96) || line.utf8.contains(126) else { return nil }
        let text = line as NSString
        guard let hit = pattern.firstMatch(in: line, options: .anchored, range: NSRange(location: 0, length: text.length)) else { return nil }
        return Self(hit, in: text, opening: opening)
    }

    fileprivate init?(_ hit: NSTextCheckingResult, in text: NSString, opening: Self?) {
        let marks = hit.range(at: 4)
        marker = text.character(at: marks.location)
        width = marks.length
        quotes = text.substring(with: hit.range(at: 1)).utf8.count { $0 == 62 }
        func columns(_ group: Int) -> Int {
            text.substring(with: hit.range(at: group)).utf8.reduce(0) { $1 == 9 ? ($0 / 4 + 1) * 4 : $0 + 1 }
        }
        listIndent = columns(2)
        let spaces = columns(3)
        guard spaces <= 3 + (opening?.listIndent ?? 0) else { return nil }
        indent = listIndent + spaces
        info = text.substring(with: hit.range(at: 5)).trimmingCharacters(in: .whitespaces)
        if marker == 96 && info.utf8.contains(96) { return nil }
    }

    func closes(_ opening: Self) -> Bool {
        marker == opening.marker && width >= opening.width && quotes == opening.quotes &&
            listIndent == 0 && indent >= opening.listIndent && indent <= opening.listIndent + 3 && info.isEmpty
    }

    // Source typography needs literal lines too, including an unfinished example.
    struct Spans {
        var bodies = IndexSet()
        var boundaries = IndexSet()

        mutating func shift(_ range: NSRange, by delta: Int) {
            guard delta != 0 else { return }
            let end = NSMaxRange(range) - delta
            let inside = bodies.contains(range.location)
            boundaries.shift(startingAt: end, by: delta)
            bodies.shift(startingAt: end, by: delta)
            if inside && delta > 0 { bodies.insert(integersIn: end..<(end + delta)) }
        }
    }
    static func literalText(in sample: String, offset: Int) -> Spans {
        var result = Spans()
        let text = sample as NSString
        guard text.range(of: "```", options: .literal).location != NSNotFound ||
              text.range(of: "~~~", options: .literal).location != NSNotFound else { return result }
        var open: (fence: Self, start: Int)?
        pattern.enumerateMatches(in: sample, range: NSRange(location: 0, length: text.length)) { hit, _, _ in
            guard let hit, offset == 0 || hit.range.location > 0,
                  let fence = Self(hit, in: text, opening: open?.fence) else { return }
            result.boundaries.insert(integersIn: (offset + hit.range.location)...(offset + NSMaxRange(hit.range)))
            if let previous = open {
                guard fence.closes(previous.fence) else { return }
                result.bodies.insert(integersIn: previous.start..<(offset + hit.range.location))
                open = nil
            } else {
                open = (fence, offset + NSMaxRange(hit.range))
            }
        }
        if let open { result.bodies.insert(integersIn: open.start..<(offset + text.length)) }
        return result
    }
}

struct DiagramBlock: Sendable, Equatable {
    let kind: DiagramKind
    let offset: Int
    let body: NSRange
    let quotes: Int
    let indent: Int

    // Track *all* fences, so a Markdown example inside a longer code fence
    // never becomes a live diagram. TextKit and Foundation both use UTF-16.
    static func find(in text: String, mode: Mode) -> [DiagramBlock] {
        guard !Task.isCancelled else { return [] }
        let source = text as NSString
        let all = NSRange(location: 0, length: source.length)
        if let kind = mode.diagram {
            return [DiagramBlock(kind: kind, offset: 0, body: all, quotes: 0, indent: 0)]
        }
        guard mode.style == "md" else { return [] }
        var open: (fence: MarkdownFence, kind: DiagramKind?, start: Int, body: Int)?
        var result: [DiagramBlock] = []
        // Search fixed windows with a two-unit overlap for split triple markers.
        // Only candidates need complete CR/LF lines for the fence expression.
        let breaks = CharacterSet(charactersIn: "\r\n")
        var scratch = [UInt16](repeating: 0, count: min(all.length, 16_384))
        var base = 0
        while base + 2 < all.length {
            guard !Task.isCancelled else { return [] }
            let count = min(scratch.count, all.length - base)
            source.getCharacters(&scratch, range: NSRange(location: base, length: count))
            var i = 2
            while i < count {
                let c = scratch[i]
                guard c == 96 || c == 126 else { i += 3; continue }
                if scratch[i - 1] == c && scratch[i - 2] == c { break }
                i += 1
            }
            if i >= count { base += count - 2; continue }
            let previous = source.rangeOfCharacter(from: breaks, options: .backwards,
                                                    range: NSRange(location: 0, length: base))
            let start = previous.location == NSNotFound ? 0 : NSMaxRange(previous)
            let end = base + count
            let next = source.rangeOfCharacter(from: breaks, options: [],
                                                range: NSRange(location: end, length: all.length - end))
            base = next.location == NSNotFound ? all.length : NSMaxRange(next)
            let range = NSRange(location: start, length: base - start)
            MarkdownFence.pattern.enumerateMatches(in: text, range: range) { match, _, stop in
                if Task.isCancelled { stop.pointee = true; return }
                guard let match, let fence = MarkdownFence(match, in: source, opening: open?.fence) else { return }
                if let start = open {
                    guard fence.closes(start.fence) else { return }
                    if let kind = start.kind {
                        let body = NSRange(location: start.body, length: match.range.location - start.body)
                        result.append(DiagramBlock(kind: kind, offset: start.start, body: body,
                                                   quotes: start.fence.quotes, indent: start.fence.indent))
                    }
                    open = nil
                } else {
                    let label = fence.info.prefix { !$0.isWhitespace }.lowercased()
                    let body = NSMaxRange(source.lineRange(for: match.range))
                    open = (fence, DiagramKind(rawValue: label), match.range.location, body)
                }
            }
        }
        return result
    }

    func source(in text: String) -> String {
        let raw = (text as NSString).substring(with: body)
        guard quotes > 0 || indent > 0 else { return raw }
        return raw.replacingOccurrences(of: #"(?m)^(?: {0,3}>[ \t]?){\#(quotes)}[ \t]{0,\#(indent)}"#,
                                        with: "", options: .regularExpression)
    }
}
