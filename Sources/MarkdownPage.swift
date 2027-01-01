import AppKit

/// Bound preview work even when the editor has disabled line indexing.
/// Pick the same seam from either direction without copying the whole document.
struct MarkdownPage: Sendable {
    let text: String
    let references: String
    let range: NSRange
    let index: Int
    let count: Int

    func contains(_ offset: Int) -> Bool {
        NSLocationInRange(offset, range) || (index + 1 == count && offset == NSMaxRange(range))
    }

    private static let step = 20_480
    private static let overlap = 4_096
    private static let localReference = try! NSRegularExpression(
        pattern: #"(?m)^ {0,3}\[[\p{L}\p{N}_-]+\]:[ \t]+#[\p{L}\p{N}_-]+[ \t]*$"#)
    private static let paragraph = try! NSRegularExpression(
        pattern: #"(?m)^(?:[ \t]*+\r?\n|[ \t]*+\r(?!\n)|(?= {0,3}#{1,6}[ \t]))"#)

    // One extra unit on each side distinguishes line starts and split CRLFs.
    private static func boundary(in sample: String) -> Int {
        let text = sample as NSString
        let center = overlap + 1
        let window = NSRange(location: center, length: overlap)
        let hit = paragraph.firstMatch(in: sample, options: .withoutAnchoringBounds, range: window)?.range
            ?? text.rangeOfCharacter(from: .newlines, range: window)
        var cut = center
        if hit.location != NSNotFound {
            cut = NSMaxRange(hit)
            if text.character(at: cut - 1) == 13 && text.character(at: cut) == 10 { cut -= 1 }
        } else {
            // A pathological combining sequence can span many pages. Bound
            // grapheme lookup too, falling back to a Unicode scalar boundary.
            let cluster = text.rangeOfComposedCharacterSequence(at: center)
            if cluster.location < center {
                if NSMaxRange(cluster) <= NSMaxRange(window) { cut = NSMaxRange(cluster) }
                else if cluster.location > 0 { cut = cluster.location }
                else if CFStringIsSurrogateLowCharacter(text.character(at: center)) { cut += 1 }
            }
        }
        return avoidingFences(in: text, near: cut)
    }

    // Headings and blank lines inside fenced code are literal. Close the block
    // on this page where possible, or start the next page at its opening line.
    private static func avoidingFences(in text: NSString, near cut: Int) -> Int {
        guard text.range(of: "```", options: .literal).location != NSNotFound ||
              text.range(of: "~~~", options: .literal).location != NSNotFound else { return cut }
        var open: (start: Int, fence: MarkdownFence)?
        var units = [UInt16](repeating: 0, count: text.length)
        text.getCharacters(&units, range: NSRange(location: 0, length: text.length))
        var line = 0, candidate = false, fallback = cut
        for i in units.indices {
            let c = units[i]
            if c == 96 || c == 126 {
                if i >= line + 2, units[i - 1] == c, units[i - 2] == c { candidate = true }
                continue
            }
            guard c == 10 || c == 13 else { continue }
            if open == nil && line >= cut { break }
            defer { line = i + 1; candidate = false }
            // The first line may be a suffix. Only trust complete lines.
            guard candidate, line > 0,
                  let fence = MarkdownFence.parse(String(decoding: units[line..<i], as: UTF16.self),
                                                  in: open?.fence) else { continue }
            if let block = open {
                guard fence.closes(block.fence) else {
                    // An unmatched bare marker may close a block begun before
                    // the sample. Keep the next tagged block intact either way.
                    if block.fence.info.isEmpty, !fence.info.isEmpty { fallback = min(fallback, line) }
                    continue
                }
                let end = i + (c == 13 && i + 1 < units.count && units[i + 1] == 10 ? 2 : 1)
                if end > cut { return end < units.count ? end : block.start }
                open = nil
                fallback = cut
            } else { open = (line, fence) }
        }
        if let open, !open.fence.info.isEmpty { return open.start }
        return fallback
    }

    init(_ source: NSString, near offset: Int, page: Int? = nil) {
        let length = source.length
        let pages = max(1, (length - Self.overlap + Self.step - 1) / Self.step)
        func seam(_ i: Int) -> Int {
            if i <= 0 { return 0 }
            if i >= pages { return length }
            let radius = Self.overlap + 1
            let window = NSRange(location: i * Self.step - radius, length: 2 * radius)
            return window.location + Self.boundary(in: source.substring(with: window))
        }
        // Boundaries can move in either direction by at most one overlap.
        let candidate = min(pages - 1, max(0, page ?? ((min(length, offset) + Self.overlap) / Self.step)))
        let left = seam(candidate)
        let previous = page == nil && offset < left && candidate > 0
        let index = previous ? candidate - 1 : candidate
        let start = previous ? seam(index) : left
        let end = previous ? left : seam(index + 1)
        self.index = index
        count = pages
        range = NSRange(location: start, length: end - start)
        text = source.substring(with: range)
        // Resolve a document's introductory index without indexing every
        // link in a large file. Import only fragment references before code.
        if start > 0, (text as NSString).range(of: "][", options: .literal).location != NSNotFound {
            let prefix = source.substring(to: Self.overlap)
            let intro = prefix.prefix { $0 != "`" && $0 != "~" }
            let value = String(intro) as NSString
            let matches = Self.localReference.matches(in: value as String, range: NSRange(location: 0, length: value.length))
            references = matches.filter { NSMaxRange($0.range) < value.length }
                .map { value.substring(with: $0.range) + "\n" }.joined()
        } else { references = "" }
    }
}

/// Source lines are one-based in Foundation Markdown and UTF-16 offsets in TextKit.
struct ReadingCopy {
    var text = NSMutableAttributedString()
    var anchors: [(source: Int, rendered: Int)] = []
    var headings: [String: Int] = [:]
    var hasMedia = false
}

extension NSAttributedString.Key {
    static let leafBlock = NSAttributedString.Key("LeafBlock")
    static let leafColor = NSAttributedString.Key("LeafColor")
    static let leafQuoteDepth = NSAttributedString.Key("LeafQuoteDepth")
}

private typealias Attributes = [NSAttributedString.Key: Any]

/// Foundation supplies the block structure, inline runs, URLs and source positions.
/// Construct a separate, selectable reading copy. Never restyle the editable buffer.
struct MarkdownStyle {
    let ink: Ink
    let size: CGFloat
    let width: CGFloat
    let directory: URL?
    var mono = MonoFont.system
    private var colors: [NSColor] { ink.colors }

    // Foundation Markdown counts only CR, LF and CRLF as source line breaks.
    private static let otherBreaks = CharacterSet(charactersIn: "\u{85}\u{2028}\u{2029}")

    @concurrent func render(_ page: MarkdownPage) async throws -> sending ReadingCopy {
        try Task.checkCancellation()
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible, appliesSourcePositionAttributes: true)
        let input = page.references.isEmpty ? page.text : page.references + "\n" + page.text
        let prefix = page.references.isEmpty ? 0 : page.references.utf16.count + 1
        var parsed = try NSAttributedString(markdown: input, options: options)
        try Task.checkCancellation()
        let source = input as NSString
        var lines = LineMap()
        let lineSource = source.rangeOfCharacter(from: Self.otherBreaks).location == NSNotFound
            ? source : source.components(separatedBy: Self.otherBreaks).joined(separator: " ") as NSString
        lines.edit(lineSource, range: NSRange(location: 0, length: source.length), delta: source.length)
        let key = NSAttributedString.Key(AttributeScopes.FoundationAttributes.PresentationIntentAttribute.name)
        let notes = Footnotes(source: source, parsed: parsed, lines: lines, key: key)
        if let protected = notes.protected {
            parsed = try NSAttributedString(markdown: protected, options: options)
        }
        let plain = parsed.string as NSString
        var output = ReadingCopy()
        var occurrences: [String: Int] = [:]
        var seenItems = Set<Int>()
        var followsList = false
        var table: [(column: Int, row: Int, value: NSAttributedString)] = []
        var columns = [PresentationIntent.TableColumn]()
        var tableID: Int?
        var tableQuote = 0

        func append(_ content: NSAttributedString, before: CGFloat, after: CGFloat,
                    indent: CGFloat = 0, hanging: CGFloat = 0, block: String? = nil,
                    quoteDepth: Int = 0, tabs: [NSTextTab] = []) {
            guard content.length > 0 else { return }
            let start = output.text.length
            output.text.append(content)
            output.text.append(NSAttributedString(string: "\n", attributes: [.font: body]))
            let style = NSMutableParagraphStyle()
            style.paragraphSpacingBefore = start == 0 ? 0 : before
            style.paragraphSpacing = after
            style.lineSpacing = max(3, size * 0.28)
            style.firstLineHeadIndent = indent
            style.headIndent = indent + hanging
            if !tabs.isEmpty { style.tabStops = tabs }
            if block == "code" { style.tailIndent = -12 }
            let span = NSRange(location: start, length: output.text.length - start)
            output.text.addAttribute(.paragraphStyle, value: style, range: span)
            if quoteDepth > 0 || block != nil {
                output.text.addAttributes([.leafBlock: block ?? "quote", .leafColor: colors[quoteDepth > 0 ? 3 : 1],
                                          .leafQuoteDepth: quoteDepth], range: span)
            }
        }

        // Markdown strips escapes and inline delimiters. Only a literal task
        // marker after the list separator can replace the first four units.
        func taskMark(_ text: NSMutableAttributedString, at start: Int) -> String? {
            guard text.length >= 4, text.mutableString.character(at: 0) == 91,
                  start > 0, start + 4 <= source.length,
                  source.character(at: start - 1) == 32 || source.character(at: start - 1) == 9 else { return nil }
            let token = source.substring(with: NSRange(location: start, length: 4))
            guard token == text.mutableString.substring(to: 4) else { return nil }
            switch token {
            case "[x] ", "[X] ", "[x]\t", "[X]\t": return "☑"
            case "[ ] ", "[ ]\t": return "☐"
            default: return nil
            }
        }

        func finishTable() {
            guard !table.isEmpty else { return }
            let rows = Dictionary(grouping: table, by: \.row)
            let ids = 0...(rows.keys.max() ?? 0)
            let indent = CGFloat(tableQuote * 16)
            var widths = [CGFloat](repeating: 0, count: columns.count)
            for cell in table where widths.indices.contains(cell.column) {
                widths[cell.column] = max(widths[cell.column], ceil(cell.value.size().width))
            }
            let spare = width - indent - widths.reduce(0, +) - CGFloat(widths.count) * size - 12
            let compact = spare < 0
            let stretch = max(0, spare / CGFloat(max(1, widths.count - 1)))
            var x: CGFloat = indent + 8
            let tabs = columns.enumerated().map { i, column -> NSTextTab in
                defer { x += widths[i] + stretch + size }
                switch column.alignment {
                case .right: return NSTextTab(textAlignment: .right, location: x + widths[i])
                case .center: return NSTextTab(textAlignment: .center, location: x + widths[i] / 2)
                default: return NSTextTab(textAlignment: .left, location: x)
                }
            }
            var headers: [Int: String] = [:]
            for cell in rows[0] ?? [] { headers[cell.column] = cell.value.string }
            for row in ids {
                if compact, row == 0, ids.count > 1 { continue }
                let value = NSMutableAttributedString()
                var next = 0
                for cell in rows[row] ?? [] {
                    if compact {
                        if value.length > 0 { value.append(NSAttributedString(string: "\u{2028}")) }
                        if row != 0, let header = headers[cell.column] {
                            value.append(NSAttributedString(string: header + "  ",
                                attributes: [.font: NSFont.systemFont(ofSize: size * 0.88, weight: .semibold),
                                             .foregroundColor: colors[7]]))
                        }
                    } else {
                        let n = max(1, cell.column - next + 1)
                        value.append(NSAttributedString(string: String(repeating: "\t", count: n), attributes: [.font: body]))
                        next = cell.column + 1
                    }
                    value.append(cell.value)
                }
                // Foundation drops empty cells but preserves the original row ordinals.
                if value.length == 0 { value.append(NSAttributedString(string: " ", attributes: [.font: body])) }
                append(value, before: 6, after: row == ids.last ? 14 : 6, indent: indent + (compact ? 8 : 0),
                       block: row == 0 ? "header" : "row", quoteDepth: tableQuote, tabs: compact ? [] : tabs)
            }
            table.removeAll(keepingCapacity: true)
            tableID = nil
        }

        let full = NSRange(location: 0, length: parsed.length)
        parsed.enumerateAttribute(key, in: full) { structural, span, stop in
            if Task.isCancelled { stop.pointee = true; return }
            let intent = structural as? PresentationIntent
            let chain = intent?.components ?? []
            let kind = chain.first?.kind
            let raw = plain.substring(with: span)
            let position = parsed.attribute(.markdownSourcePosition, at: span.location, effectiveRange: nil)
                as? AttributedString.MarkdownSourcePosition
            let lineStart = lines.start(max(0, (position?.startLine ?? 1) - 1))
            let sourceOffset = page.range.location + max(0, lineStart - prefix)
            var heading = 0, depth = 0, quote = 0
            var list: (id: Int, ordinal: Int, ordered: Bool)?
            var column: Int?, row = 0
            var currentTable: Int?
            for (i, part) in chain.enumerated() {
                switch part.kind {
                case .header(let level): heading = level
                case .blockQuote: quote += 1
                case .listItem(let ordinal):
                    depth += 1
                    if list == nil {
                        list = (part.identity, ordinal, i + 1 < chain.count && chain[i + 1].kind == .orderedList)
                    }
                case .tableCell(let index): column = index
                case .tableRow(let index): row = index
                case .table(let cols):
                    currentTable = part.identity
                    if currentTable != tableID { finishTable(); columns = cols; tableID = currentTable }
                default: break
                }
            }
            if currentTable == nil { finishTable() }
            let levels = min(quote, 5)
            if currentTable != nil { tableQuote = levels }
            let inset = min(width / 3, CGFloat(max(0, depth - 1)) * size * 1.25 + CGFloat(levels * 16))
            if position != nil, (table.isEmpty || column == nil) {
                output.anchors.append((sourceOffset, output.text.length))
            }
            if case .thematicBreak = kind {
                append(NSAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: 2)]),
                       before: 6, after: 15, block: "rule", quoteDepth: levels)
                return
            }
            let text = NSMutableAttributedString()
            var code = false
            if case .codeBlock(let hint) = kind {
                let language = hint?.split(whereSeparator: \.isWhitespace).first?.lowercased() ?? ""
                if let diagram = DiagramKind(rawValue: language), !raw.isEmpty {
                    let media = MarkdownMedia(.diagram(diagram, raw), width: width - inset, ink: ink, source: sourceOffset)
                    output.hasMedia = true
                    append(NSAttributedString(attachment: media), before: 4, after: 16, indent: inset, quoteDepth: levels)
                    return
                }
                code = true
                text.append(ink.codeBlock(raw.hasSuffix("\n") ? String(raw.dropLast()) : raw,
                                          language: language, size: size * 0.86, mono: mono))
            } else {
                let title = column != nil && row == 0
                parsed.enumerateAttributes(in: span, options: .longestEffectiveRangeNotRequired) { attrs, part, _ in
                    var value = plain.substring(with: part)
                    let image = attrs[.imageURL] as? URL
                    if let image, value == "\u{fffc}" {
                        value = image.lastPathComponent.isEmpty ? String(localized: "Image") : image.lastPathComponent
                    }
                    if let image, let url = localImage(image) {
                        let media = MarkdownMedia(.image(url, value), width: width - inset, ink: ink, source: sourceOffset)
                        output.hasMedia = true
                        text.append(NSAttributedString(attachment: media))
                    } else {
                        let style = inline(attrs, heading: heading, quote: quote > 0, cell: column != nil, title: title)
                        text.append(NSAttributedString(string: value, attributes: style))
                    }
                }
            }
            if let column {
                table.append((column, row, text))
                return
            }
            if !notes.numbers.isEmpty, case .paragraph = kind {
                notes.link(text, source: source, start: lineStart, output: &output, size: size, color: colors[3])
            }
            if heading > 0 {
                let slug = raw.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0.isWhitespace }
                    .split(whereSeparator: \.isWhitespace).joined(separator: "-")
                if !slug.isEmpty {
                    var n = occurrences[slug, default: 0]
                    var name = n == 0 ? slug : slug + "-" + String(n)
                    while output.headings[name] != nil { n += 1; name = slug + "-" + String(n) }
                    occurrences[slug] = n + 1
                    output.headings[name] = output.text.length
                }
            }
            let leading = inset + (code ? 12 : 0)
            if let list {
                let hang = size * (list.ordered ? max(1.45, CGFloat(String(list.ordinal).count) * 0.6 + 0.95) : 1.25)
                let first = seenItems.insert(list.id).inserted
                if first {
                    var mark = list.ordered ? "\(list.ordinal)." : (depth % 2 == 1 ? "•" : "◦")
                    if case .paragraph = kind, let position,
                       let task = taskMark(text, at: lineStart + position.startColumn - 1) {
                        text.deleteCharacters(in: NSRange(location: 0, length: 4))
                        mark = task
                    }
                    text.insert(NSAttributedString(string: mark + "\t", attributes: [
                        .font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: colors[3]]), at: 0)
                }
                append(text, before: code ? 10 : 0, after: code ? 18 : 5, indent: leading + (first ? 0 : hang),
                       hanging: first ? hang : 0, block: code ? "code" : nil, quoteDepth: levels,
                       tabs: [NSTextTab(textAlignment: .left, location: leading + hang)])
            } else if code {
                append(text, before: 10, after: 18, indent: leading, block: "code", quoteDepth: levels)
            } else {
                append(text, before: heading > 0 ? 12 : (followsList ? 7 : 0),
                       after: heading == 1 ? 14 : (heading > 0 || quote > 0 ? 8 : 13),
                       indent: inset, quoteDepth: levels)
            }
            followsList = list != nil
        }
        try Task.checkCancellation()
        finishTable()
        if output.text.length > 0 { output.text.deleteCharacters(in: NSRange(location: output.text.length - 1, length: 1)) }
        return output
    }

    private var body: NSFont { .systemFont(ofSize: size) }

    private func inline(_ attrs: Attributes, heading: Int, quote: Bool, cell: Bool, title: Bool) -> Attributes {
        let intent = InlinePresentationIntent(rawValue: attrs[.inlinePresentationIntent] as? UInt ?? 0)
        let scale: CGFloat = switch heading {
        case 1: 1.76
        case 2: 1.31
        case 3: 1.13
        default: cell ? 0.90 : 1
        }
        let strong = title || heading > 0 || intent.contains(.stronglyEmphasized)
        let weight: NSFont.Weight = heading == 1 ? .bold : (strong ? .semibold : .regular)
        let code = intent.contains(.code)
        let font: NSFont = code ? mono.font(size: size * scale * 0.9, weight: weight)
                                : .systemFont(ofSize: size * scale, weight: weight)
        var result: Attributes = [.font: font, .foregroundColor: colors[code ? 5 : (quote ? 7 : 1)]]
        if code { result[.backgroundColor] = colors[1].withAlphaComponent(0.065) }
        if intent.contains(.emphasized) { result[.obliqueness] = 0.18 }
        if intent.contains(.strikethrough) { result[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let target = (attrs[.link] ?? attrs[.imageURL]) as? URL,
           ["https", "http", "mailto"].contains(target.scheme?.lowercased()) || target.relativeString.hasPrefix("#") {
            result[.link] = target
            result[.foregroundColor] = colors[3]
        }
        return result
    }

    private func localImage(_ image: URL) -> URL? {
        guard let folder = directory?.resolvingSymlinksInPath(), image.scheme == nil,
              image.host == nil, !image.path.hasPrefix("/"),
              ["png","jpg","jpeg","gif","webp","heic","tiff"].contains(image.pathExtension.lowercased()) else { return nil }
        let url = folder.appendingPathComponent(image.path).resolvingSymlinksInPath()
        guard url.path.hasPrefix(folder.path + "/") else { return nil }
        return url
    }
}

extension Ink {
    func codeBlock(_ source: String, language: String, size: CGFloat, mono: MonoFont) -> NSAttributedString {
        let value = NSMutableAttributedString(string: source, attributes: [
            .font: mono.font(size: size), .foregroundColor: colors[1]])
        if let mode = Mode.all.first(where: { $0.names.contains(language) }), let lexer = Lexer(mode) {
            for hit in lexer.scan(source) {
                value.addAttribute(.foregroundColor, value: colors[hit.role], range: hit.range)
            }
        }
        value.mutableString.replaceOccurrences(of: "\n", with: "\u{2028}", range: NSRange(location: 0, length: value.length))
        return value
    }
}

/// A short footnote definition can otherwise be consumed as a link reference
/// by Foundation. Escape only its opening bracket, outside code fences.
private struct Footnotes {
    private static let definition = try! NSRegularExpression(pattern: #"(?m)^ {0,3}(\[\^[^\s\]]{1,64}\]):[ \t]+"#)
    private static let reference = try! NSRegularExpression(pattern: #"\[\^[^\s\]]{1,64}\]"#)
    var numbers: [String: Int] = [:]
    var protected: String?
    private var positions = IndexSet()

    init(source: NSString, parsed: NSAttributedString, lines: LineMap, key: NSAttributedString.Key) {
        guard source.contains("[^") else { return }
        let definitions = Self.definition.matches(in: source as String, range: NSRange(location: 0, length: source.length))
        guard !definitions.isEmpty else { return }
        var code = IndexSet()
        parsed.enumerateAttribute(key, in: NSRange(location: 0, length: parsed.length)) { value, range, _ in
            guard case .codeBlock = (value as? PresentationIntent)?.components.first?.kind,
                  let pos = parsed.attribute(.markdownSourcePosition, at: range.location, effectiveRange: nil)
                    as? AttributedString.MarkdownSourcePosition else { return }
            code.insert(integersIn: pos.startLine...max(pos.startLine, pos.endLine))
        }
        let value = NSMutableString(string: source)
        for match in definitions where !code.contains(lines.line(at: match.range.location) + 1) {
            let label = source.substring(with: match.range(at: 1))
            if numbers[label] == nil { numbers[label] = numbers.count + 1 }
            positions.insert(match.range(at: 1).location)
        }
        for index in positions.reversed() { value.insert("\\", at: index) }
        if !positions.isEmpty { protected = value as String }
    }

    func link(_ value: NSMutableAttributedString, source: NSString, start: Int,
              output: inout ReadingCopy, size: CGFloat, color: NSColor) {
        var cursor = start, delta = 0
        for match in Self.reference.matches(in: value.string, range: NSRange(location: 0, length: value.length)) {
            let r = NSRange(location: match.range.location + delta, length: match.range.length)
            let token = value.mutableString.substring(with: r)
            guard let number = numbers[token] else { continue }
            // Markdown removes escapes and joins soft breaks. Match the original
            // markers in order so adjacent definitions retain separate targets.
            let original = source.range(of: token, options: .literal,
                                        range: NSRange(location: cursor, length: source.length - cursor))
            guard original.location != NSNotFound else { continue }
            cursor = NSMaxRange(original)
            var begin = original.location
            while begin > start, source.character(at: begin - 1) == 92 { begin -= 1 }
            guard (original.location - begin).isMultiple(of: 2),
                  value.attribute(.link, at: r.location, effectiveRange: nil) == nil,
                  value.attribute(.backgroundColor, at: r.location, effectiveRange: nil) == nil else { continue }
            let definition = positions.contains(original.location)
            if definition, r.location > 0, value.mutableString.character(at: r.location - 1) == 32 {
                value.mutableString.replaceCharacters(in: NSRange(location: r.location - 1, length: 1), with: "\n")
            }
            let label = definition ? "note-\(number)" : "reference-\(number)"
            if output.headings[label] == nil { output.headings[label] = output.text.length + r.location }
            let slug = definition ? "reference-\(number)" : "note-\(number)"
            let marker = NSAttributedString(string: "[\(number)]", attributes: [
                .font: NSFont.systemFont(ofSize: size * (definition ? 0.89 : 0.72), weight: .medium),
                .foregroundColor: color, .baselineOffset: definition ? 0 : size * 0.3, .link: URL(string: "#" + slug)!])
            value.replaceCharacters(in: r, with: marker)
            delta += marker.length - r.length
        }
    }
}
