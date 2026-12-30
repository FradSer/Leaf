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
    Mode("纯文本", "txt text", "plain", "txt", ""),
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
    Mode("日志", "log out", "log", "log", ""),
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
struct Lexer {
    static let lineLimit = 8192
    private static let diagramRules = Dictionary(uniqueKeysWithValues: Mode.all.compactMap { mode -> (DiagramKind, Lexer)? in
        guard let kind = mode.diagram, let lexer = Lexer(mode) else { return nil }
        return (kind, lexer)
    })
    let regex: NSRegularExpression
    private let guarded: NSRegularExpression
    let roles: [Int]
    init?(_ mode: Mode) {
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
        case "json":
            let decimal = #"(?<![\w.])-?(?:0|[1-9][0-9]*+)(?:\.[0-9]++)?(?:[eE][+-]?[0-9]++)?(?![\w.])"#
            rules = [(7, slash), (3, #""(?:\\[^\r\n]|[^"\\\r\n])*"(?=[ \t]*:)"#),
                     (5, quotes), (4, #"\b(?:null|true|false)\b"#), (6, decimal)]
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
        case "code", "json", "css": unfinished = #"/\*|["']"#
        case "log", "stl": unfinished = ""
        default: unfinished = #"["']"#
        }
        let source = rules.map { "(" + $0.1 + ")" }.joined(separator: "|")
        guard let rx = try? NSRegularExpression(pattern: source, options: [.anchorsMatchLines]) else { return nil }
        regex = rx
        if unfinished.isEmpty {
            guarded = rx
        } else {
            let long = source + "|(?:" + unfinished + #")[^\r\n]*"#
            guard let safe = try? NSRegularExpression(pattern: long, options: [.anchorsMatchLines]) else { return nil }
            guarded = safe
        }
        roles = rules.map { $0.0 }
    }

    func scan(_ text: String, diagram: DiagramKind? = nil) -> [Token] {
        let lexer = diagram.flatMap { Self.diagramRules[$0] } ?? self
        if text.utf16.count > Self.lineLimit {
            var run = 0
            for unit in text.utf16 {
                run = (unit == 10 || unit == 13) ? 0 : run + 1
                if run > Self.lineLimit { return [] }
            }
        }
        var hits = [Token]()
        func collect(_ part: String, offset: Int) {
            let range = NSRange(location: 0, length: part.utf16.count)
            let expression = range.length > 128 ? lexer.guarded : lexer.regex
            expression.enumerateMatches(in: part, range: range) { match, _, stop in
                guard let match else { return }
                defer { if hits.count >= 2400 { stop.pointee = true } }
                let position = offset + match.range.location
                for i in lexer.roles.indices where match.range(at: i + 1).location != NSNotFound {
                    let range = NSRange(location: position, length: match.range.length)
                    hits.append(Token(range: range, role: lexer.roles[i]))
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
