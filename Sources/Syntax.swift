import Foundation

struct Mode {
    let name: String, suffix: String, style: String, words: String
    let names: [String]
    var writing: Bool { style == "plain" || style == "md" }
    var diagram: DiagramKind? { DiagramKind(rawValue: suffix) }
    var supportsDiagrams: Bool { style == "md" || diagram != nil }
    init(_ name: String, _ names: String, _ style: String, _ suffix: String, _ words: String) {
        self.name = name
        self.names = names.components(separatedBy: " ")
        self.style = style
        self.suffix = suffix
        self.words = words
    }
    static let all = [
    Mode(String(localized: "Plain Text"), "txt text", "plain", "txt", ""),
    Mode("Markdown", "md markdown mdown mkd mdx", "md", "md", ""),
    Mode("Swift", "swift", "code", "swift", "actor associatedtype async await break case catch class default defer do else enum extension false fileprivate for func guard if import in init internal is let nil open override private protocol public return self static struct switch throws throw true try typealias var weak where while some any final mutating"),
    Mode("JavaScript", "js mjs cjs jsx", "code", "js", "async await break case catch class const default delete do else export extends false finally for from function if import in instanceof let new null of return static switch this throw true try typeof undefined var while yield"),
    Mode("TypeScript", "ts tsx mts cts", "code", "ts", "async await break case catch class const default else enum export extends false finally for from function if import in interface keyof let new null of private public readonly return static string number boolean switch this throw true try type typeof undefined var while yield"),
    Mode("Python", "py pyi pyw", "hash", "py", "False None True and as assert async await break class continue def del elif else except finally for from global if import in is lambda nonlocal not or pass raise return try while with yield"),
    Mode("Shell", "sh bash zsh fish .zshrc .bashrc .profile", "hash", "sh", "case do done echo elif else esac exit export false fi for function if in local read return set then true until while"),
    Mode("Go", "go", "code", "go", "break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var true false nil"),
    Mode("Rust", "rs", "code", "rs", "as async await break const continue crate dyn else enum false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while"),
    Mode("C / C++", "c h cpp cxx hpp cc m mm", "code", "cpp", "auto break case char class const continue default define do double else enum extern false float for if include int long namespace new null nullptr private public return static struct switch template this true typedef unsigned using void while"),
    Mode("JSON", "json jsonl ndjson jsonc", "json", "json", ""),
    Mode("YAML", "yaml yml", "config", "yaml", ""),
    Mode("TOML", "toml ini cfg conf .env .gitconfig", "config", "toml", ""),
    Mode("HTML", "html htm vue svelte", "markup", "html", ""),
    Mode("XML", "xml svg", "markup", "xml", ""),
    Mode("CSS", "css scss less", "css", "css", ""),
    Mode("SQL", "sql", "sql", "sql", "select distinct insert delete update create from order where join group by limit as and or on into values true false null having asc desc set table left right inner case when then end"),
    Mode("CSV / TSV", "csv tsv", "data", "csv", ""),
    Mode(String(localized: "Log"), "log out", "log", "log", ""),
    Mode("Mermaid", "mermaid mmd", "mermaid", "mermaid", "graph flowchart sequenceDiagram stateDiagram classDiagram erDiagram mindmap pie gantt subgraph end participant actor loop alt else opt par note over title section style classDef direction LR RL TD TB BT"),
    Mode("GeoJSON", "geojson", "json", "geojson", ""),
    Mode("TopoJSON", "topojson", "json", "topojson", ""),
    Mode("STL", "stl", "stl", "stl", "solid facet normal outer loop vertex endloop endfacet endsolid")
    ]
    static func detect(_ url: URL?) -> Int {
        guard let url else { return 0 }
        let file = url.lastPathComponent.lowercased()
        let ext = url.pathExtension.lowercased()
        if file.hasPrefix(".env.") { return all.firstIndex { $0.names.contains(".env") } ?? 0 }
        return all.firstIndex { $0.names.contains(file) || $0.names.contains(ext) } ?? 0
    }
}

struct Token {
    let range: NSRange
    let role: Int
}

// 单行词法着色。每个分支只有一组外层捕获，避免写入文档属性。
enum Lexer {
    case json
    case patterns(NSRegularExpression, NSRegularExpression, [Int])
    private static let diagramRules = Dictionary(uniqueKeysWithValues: Mode.all.compactMap { mode -> (DiagramKind, Lexer)? in
        guard let kind = mode.diagram, let lexer = Lexer(mode) else { return nil }
        return (kind, lexer)
    })
    init?(_ mode: Mode) {
        if mode.style == "json" { self = .json; return }
        let quotes = #""(?:\\[^\r\n]|[^"\\\r\n])*"|'(?:\\[^\r\n]|[^'\\\r\n])*'"#
        let number = #"\b(?:0[xX][\dA-Fa-f]+|\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)\b"#
        let hash = #"#[^\r\n]*"#
        let slash = #"//[^\r\n]*|/\*[^\r\n]*?\*/"#
        let words = #"\b(?:"# + mode.words.replacingOccurrences(of: " ", with: "|") + #")\b"#
        var rules: [(Int, String)] = []
        switch mode.style {
        case "plain": return nil
        case "md":
            rules = [(3, #"^ {0,3}#{1,6}(?=[ \t])"#), (7, #"^ {0,3}>[^\r\n]*"#),
                     (3, #"^ {0,3}(?:\x60{3,}|~{3,})[^\r\n]*"#),
                     (5, #"\x60[^\x60\r\n]+\x60"#), (4, #"\*\*[^*\r\n]+\*\*"#),
                     (3, #"\[[^\[\]\r\n]+\]\([^)\r\n]*\)"#), (6, #"^[ \t]*(?:[-*+]|\d+\.)[ \t]"#)]
        case "config":
            rules = [(7, hash), (3, #"^[ \t]*[A-Za-z0-9_.-]+(?=[ \t]*[:=])|^\[[^\]\r\n]+\]"#),
                     (5, quotes), (4, #"(?i:\b(?:null|true|false|yes|no)\b)"#), (6, number)]
        case "markup":
            rules = [(7, #"<!--[^\r\n]*?-->"#), (5, quotes), (3, #"</?[\w:-]+"#), (4, #"(?<![\w:-])[\w:-]+(?==)"#)]
        case "css":
            rules = [(7, slash), (5, quotes), (3, #"#[a-fA-F0-9]{3,8}\b"#),
                     (4, #"(?<![\w-])[\w-]+(?=[ \t]*:)"#), (6, number)]
        case "data":
            rules = [(5, quotes), (3, #"[,\t]"#), (6, number)]
        case "log":
            rules = [(6, #"\b(?:ERROR|WARN|FATAL|WARNING)\b"#), (3, #"\b(?:INFO|DEBUG|TRACE)\b"#), (7, number)]
        case "mermaid":
            rules = [(7, #"%%[^\r\n]*"#), (5, quotes), (4, words), (3, #"(?<![-=.])[-=.]+>+"#), (6, number)]
        case "stl":
            rules = [(4, "(?i:" + words + ")"), (6, number)]
        case "sql":
            rules = [(7, #"--[^\r\n]*"#), (5, quotes), (4, "(?i:" + words + ")"), (6, number)]
        default:
            // Swift's $0 and $12 are shorthand argument names.
            let swift = #"(?<!\$)\b(?:0x[0-9a-fA-F_]++(?:\.[0-9a-fA-F_]++)?(?:[pP][+-]?[0-9_]++)?|0o[0-7_]++|0b[01_]++|[0-9][0-9_]*+(?:\.[0-9_]++)?(?:[eE][+-]?[0-9_]++)?)\b"#
            let literal = mode.suffix == "swift" ? swift : number
            rules = [(7, mode.style == "hash" ? hash : slash), (5, quotes), (4, words), (6, literal)]
            if mode.suffix == "swift" { rules.append((8, #"\b[A-Z]\w*"#)) }
            rules.append((3, #"\b[A-Za-z_]\w*(?=\()"#))
        }
        // If a complete term failed, consume the whole remaining line once.
        // Rechecking every possible opener in its suffix would scan it quadratically.
        let unfinished: String
        switch mode.style {
        case "md": unfinished = #"\[[^\[\]\r\n]+\]\("#
        case "markup": unfinished = #"<!--|["']"#
        case "code", "css": unfinished = #"/\*|["']"#
        case "log", "stl": unfinished = ""
        default: unfinished = #"["']"#
        }
        let source = rules.map { "(" + $0.1 + ")" }.joined(separator: "|")
        guard let rx = try? NSRegularExpression(pattern: source, options: [.anchorsMatchLines]) else { return nil }
        let guarded: NSRegularExpression
        if unfinished.isEmpty {
            guarded = rx
        } else {
            let long = source + "|(?:" + unfinished + #")[^\r\n]*"#
            guard let safe = try? NSRegularExpression(pattern: long, options: [.anchorsMatchLines]) else { return nil }
            guarded = safe
        }
        self = .patterns(rx, guarded, rules.map { $0.0 })
    }

    // Return only the part of each token that belongs to this layout slice.
    // The extra context handles e.g. a number or a key split at a slice boundary.
    func scanWindow(in source: NSString, lines: LineMap, range: NSRange, diagram: DiagramKind? = nil) -> [Token] {
        let lexer = diagram.flatMap { Self.diagramRules[$0] } ?? self
        let line = lines.line(at: range.location)
        let start = lines.start(line), stop = min(lines.length, NSMaxRange(range))
        // One TextKit paragraph may span several Unicode display lines.
        let end = max(lines.end(line), stop)
        guard stop > range.location else { return [] }
        var hits: [Token] = []
        for base in stride(from: range.location, to: stop, by: 2048) {
            let limit = min(stop, base + 2048)
            let left = max(start, base - 96), right = min(end, limit + 96)
            let context = NSRange(location: left, length: right - left)
            if case .json = lexer {
                let state = lines.quotes(in: source, from: start, to: left)
                withUnsafeTemporaryAllocation(of: UInt16.self, capacity: context.length) { buffer in
                    source.getCharacters(buffer.baseAddress!, range: context)
                    scanJSON(UnsafeBufferPointer(buffer), state: state, continuedKey: { first in
                        guard left + first <= limit, right < source.length,
                              let end = lines.stringEnd(in: source, from: left + first),
                              source.character(at: end) == 34 else { return false }
                        var suffix = end + 1
                        while suffix < source.length && suffix - end <= 96 {
                            let c = source.character(at: suffix)
                            if c != 32 && c != 9 { return c == 58 }
                            suffix += 1
                        }
                        return false
                    }) { a, b, role in
                        let lo = max(base, left + a), hi = min(limit, left + b)
                        if hi > lo {
                            // A compact numeric array can have hundreds of digits and commas
                            // per slice. Give adjacent numbers and their comma one paint run.
                            var start = lo - range.location
                            if role == 6, let last = hits.last, last.role == 6,
                               NSMaxRange(last.range) + 1 == start, buffer[lo - left - 1] == 44 {
                                start = hits.removeLast().range.location
                            }
                            hits.append(Token(range: NSRange(location: start, length: hi - range.location - start), role: role))
                        }
                    }
                }
                continue
            }
            let value = source.substring(with: context)
            for hit in lexer.scan(value) {
                let offset = left + hit.range.location
                let lo = max(base, offset), hi = min(limit, offset + hit.range.length)
                if hi > lo {
                    hits.append(Token(range: NSRange(location: lo - range.location, length: hi - lo), role: hit.role))
                }
            }
        }
        return hits
    }

    // A minified JSON line can contain millions of tokens. Scan the bounded
    // UTF-16 slice directly, including strings that began on a previous page.
    private func scanJSON(_ s: UnsafeBufferPointer<UInt16>, state: LineMap.Quotes,
                          continuedKey: ((Int) -> Bool)? = nil,
                          emit: (Int, Int, Int) -> Void) {
        let n = s.count
        var i = 0
        func string(_ start: Int, quote: UInt16) {
            let first = i
            while i < n {
                let c = s[i]
                i += 1
                if c == 10 || c == 13 { i -= 1; break }
                if c == 92 && i < n { i += 1 }
                else if c == quote { break }
            }
            var next = i
            while next < n && (s[next] == 32 || s[next] == 9) { next += 1 }
            let key = next < n ? s[next] == 58 : quote == 34 && continuedKey?(first) == true
            emit(start, i, key ? 3 : 5)
        }
        if state.inside {
            if state.escaped { i = 1 }
            string(0, quote: 34)
        }
        while i < n {
            let start = i, c = s[i]
            i += 1
            switch c {
            case 34, 39: string(start, quote: c)
            case 92 where i < n && (s[i] == 34 || s[i] == 92):
                // An escaped quote in a partially typed value is not a new string.
                i += 1
            case 45, 48...57:
                while i < n && ((48...57).contains(s[i]) || s[i] == 46) { i += 1 }
                if i < n && (s[i] == 101 || s[i] == 69) {
                    i += 1
                    if i < n && (s[i] == 43 || s[i] == 45) { i += 1 }
                    while i < n && (48...57).contains(s[i]) { i += 1 }
                }
                emit(start, i, 6)
            case 110, 116, 102:
                let word = c == 110 ? "null" : c == 116 ? "true" : "false"
                if s[start...].starts(with: word.utf16) {
                    i = start + word.utf16.count
                    emit(start, i, 4)
                }
            case 47 where i < n && s[i] == 47:
                while i < n && s[i] != 10 && s[i] != 13 { i += 1 }
                emit(start, i, 7)
            case 47 where i < n && s[i] == 42:
                i += 1
                while i + 1 < n && !(s[i] == 42 && s[i + 1] == 47) { i += 1 }
                i = min(n, i + 2)
                emit(start, i, 7)
            default: break
            }
        }
    }

    func scan(_ text: String, diagram: DiagramKind? = nil) -> [Token] {
        let lexer = diagram.flatMap { Self.diagramRules[$0] } ?? self
        var hits = [Token]()
        guard case let .patterns(regex, guarded, roles) = lexer else {
            func collectJSON(_ units: UnsafeBufferPointer<UInt16>) {
                scanJSON(units, state: .init()) { a, b, role in
                    if hits.count < 2400 {
                        hits.append(Token(range: NSRange(location: a, length: b - a), role: role))
                    }
                }
            }
            text.utf16.withContiguousStorageIfAvailable(collectJSON)
                ?? Array(text.utf16).withUnsafeBufferPointer(collectJSON)
            return hits
        }
        func collect(_ part: String, offset: Int) {
            let range = NSRange(location: 0, length: part.utf16.count)
            let expression = range.length > 128 ? guarded : regex
            expression.enumerateMatches(in: part, range: range) { match, _, stop in
                guard let match else { return }
                defer { if hits.count >= 2400 { stop.pointee = true } }
                let position = offset + match.range.location
                for i in roles.indices where match.range(at: i + 1).location != NSNotFound {
                    let range = NSRange(location: position, length: match.range.length)
                    hits.append(Token(range: range, role: roles[i]))
                    return
                }
                // The only noncapturing branch is an unfinished term. Each retry
                // masks a distinct impossible delimiter without shifting UTF-16 offsets.
                let tail = (part as NSString).substring(with: match.range)
                let mask: String
                switch tail.utf8.first {
                case 47: mask = "*" // /*
                case 60: mask = "!" // <!--
                case 91: mask = "["
                case 34: mask = "\""
                case 39: mask = "'"
                default: return
                }
                collect(tail.replacingOccurrences(of: mask, with: "\u{1}", options: .literal), offset: position)
            }
        }
        collect(text, offset: 0)
        return hits
    }
}
