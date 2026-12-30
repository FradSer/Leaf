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

struct DiagramBlock: Sendable, Equatable {
    let kind: DiagramKind
    let offset: Int
    let body: NSRange
    let quotes: Int

    // Track *all* fences, so a Markdown example inside a longer code fence
    // never becomes a live diagram. TextKit and Foundation both use UTF-16.
    private static let fence = try! NSRegularExpression(
        pattern: #"(?m)^((?: {0,3}>[ \t]?)*+) {0,3}(\x60{3,}+|~{3,}+)([^\r\n]*)"#)

    static func find(in text: String, mode: Mode) -> [DiagramBlock] {
        guard !Task.isCancelled else { return [] }
        let source = text as NSString
        let all = NSRange(location: 0, length: source.length)
        if let kind = mode.diagram {
            return [DiagramBlock(kind: kind, offset: 0, body: all, quotes: 0)]
        }
        guard mode.style == "md" else { return [] }
        var open: (char: UInt16, width: Int, quotes: Int, kind: DiagramKind?, start: Int, body: Int)?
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
            fence.enumerateMatches(in: text, range: range) { match, _, stop in
                if Task.isCancelled { stop.pointee = true; return }
                guard let match else { return }
                let marks = match.range(at: 2)
                let char = source.character(at: marks.location)
                let quotes = source.substring(with: match.range(at: 1)).utf8.filter { $0 == 62 }.count
                let tail = source.substring(with: match.range(at: 3)).trimmingCharacters(in: .whitespaces)
                if let start = open {
                    guard char == start.char, marks.length >= start.width, start.quotes == quotes,
                          tail.isEmpty else { return }
                    if let kind = start.kind {
                        let body = NSRange(location: start.body, length: match.range.location - start.body)
                        result.append(DiagramBlock(kind: kind, offset: start.start, body: body, quotes: quotes))
                    }
                    open = nil
                } else {
                    if char == 96 && tail.utf8.contains(96) { return }
                    let label = tail.prefix { !$0.isWhitespace }.lowercased()
                    let body = NSMaxRange(source.lineRange(for: match.range))
                    open = (char, marks.length, quotes, DiagramKind(rawValue: label), match.range.location, body)
                }
            }
        }
        return result
    }

    func source(in text: String) -> String {
        let raw = (text as NSString).substring(with: body)
        guard quotes > 0 else { return raw }
        return raw.replacingOccurrences(of: #"(?m)^(?: {0,3}>[ \t]?){\#(quotes)}"#,
                                        with: "", options: .regularExpression)
    }
}
