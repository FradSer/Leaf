import AppKit
import Testing
import MermaidRender
@testable import Leaf

@Test func fileBasics() throws { try selfCheck() }
@Test func geographicData() throws { try checkMaps() }
@Test func modelData() throws { try checkSTL() }

private func mode(_ suffix: String) -> Mode {
    Mode.all[Mode.detect(URL(fileURLWithPath: "/tmp/draft." + suffix))]
}

@Test func fencesAndOffsets() throws {
    let ticks = String(repeating: "\u{60}", count: 3)
    let text = """
    🌿 A
    \(ticks)\u{60}markdown
    \(ticks)mermaid
    ignore
    \(ticks)
    \(ticks)\u{60}
    > \(ticks)Mermaid
    > flowchart TD
    > A --> B
    > \(ticks)
      ~~~geoJSON extra
    {"type":"Point","coordinates":[120,40]}
      ~~~~
    \(ticks)stl
    unfinished
    """.replacingOccurrences(of: "\n", with: "\r\n")
    let blocks = DiagramBlock.find(in: text, mode: mode("md"))
    #expect(blocks.map(\.kind) == [.mermaid, .geojson])
    let first = try #require(blocks.first)
    #expect(first.source(in: text) == "flowchart TD\r\nA --> B\r\n")
    #expect(first.offset == (text as NSString).range(of: "> " + ticks + "Mermaid").location)
    #expect(DiagramBlock.find(in: text, mode: mode("txt")).isEmpty)
    for kind in DiagramKind.allCases {
        let full = try #require(DiagramBlock.find(in: text, mode: mode(kind.rawValue)).first)
        #expect(full.source(in: text) == text && full.kind == kind)
    }
    #expect(mode("MMD").diagram == .mermaid)
}

@Test func examples() async throws {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples/图表.md")
    let text = try String(contentsOf: file, encoding: .utf8)
    let blocks = DiagramBlock.find(in: text, mode: mode("md"))
    #expect(blocks.map(\.kind) == DiagramKind.allCases)
    for block in blocks {
        let result = try await RenderedDiagram.make(block.kind, source: block.source(in: text), theme: DiagramTheme(prefersDark: false))
        switch result {
        case .vector(let data, _): #expect(data.starts(with: Data("%PDF".utf8)))
        case .map(let map): #expect(!map.features.isEmpty)
        case .model: #expect(block.kind == .stl)
        }
    }
}

@Test func mermaid() async throws {
    for text in ["flowchart LR\n  A --> B", "sequenceDiagram\n  A->>B: Hello",
                 "pie\n  \"a\": 3\n  \"b\": 4", "classDiagram\n  Animal <|-- Dog",
                 "stateDiagram-v2\n  [*] --> Done", "erDiagram\n  A ||--o{ B : contains"] {
        let block = try #require(DiagramBlock.find(in: text, mode: mode("mmd")).first)
        let result = try await RenderedDiagram.make(block.kind, source: block.source(in: text), theme: DiagramTheme(prefersDark: true))
        guard case .vector(let data, _) = result else { Issue.record("Missing vector diagram"); return }
        let provider = try #require(CGDataProvider(data: data as CFData))
        let pdf = try #require(CGPDFDocument(provider))
        #expect(pdf.numberOfPages == 1)
        let page = try #require(pdf.page(at: 1))
        #expect(!page.getBoxRect(.mediaBox).isEmpty)
    }
}

@Test func lexicalRoles() throws {
    #expect(Lexer(mode("txt")) == nil)
    let samples = [
        ("md", "# Title\n**strong** \u{60}code\u{60}\n> quote", [3,4,5,7]),
        ("json", #"{"key":false,"n":3.14,"str":"true"}"#, [3,4,3,6,3,5]),
        ("swift", "let count = 35 // hello", [4,6,7]),
        ("swift", "items.filter { $0.count > 0 && $12 < 3 }", [6,6]),
        ("css", "h1 { color: #ff0088 }", [4,3]),
        ("html", #"<img alt="A">"#, [3,4,5]),
        ("mmd", "flowchart TD\n  A --> B", [4,4,3])
    ]
    for (name, source, roles) in samples {
        let lexer = try #require(Lexer(mode(name)))
        #expect(lexer.scan(source).map(\.role) == roles)
    }
    let json = try #require(Lexer(mode("json")))
    #expect(json.scan(String(repeating: "1", count: 8193)).first?.range == NSRange(location: 0, length: 8193))
    #expect(json.scan(String(repeating: "1,", count: 3000)).count == 2400)
}

@Test func lineChanges() {
    let text = NSMutableString(capacity: 256)
    var map = LineMap()
    var seed: UInt64 = 20261229
    func offset(_ count: Int) -> Int {
        seed = seed &* 6364136223846793005 &+ 1
        return Int(seed >> 32) % count
    }
    let choices = ["", "🌿", "\n", "abc", "\r", "\r\n", "你好", "\u{85}", "\u{2028}", "\u{2029}"]
    for _ in 0..<3000 {
        let at = offset(text.length + 1)
        let length = offset(min(text.length - at, 4) + 1)
        let replacement = choices[offset(choices.count)]
        let n = replacement.utf16.count
        text.replaceCharacters(in: NSRange(location: at, length: length), with: replacement)
        map.edit(text, range: NSRange(location: at, length: n), delta: n - length)
        let expected = (0..<text.length).filter { i in
            let ch = text.character(at: i)
            return [10,0x85,0x2028,0x2029].contains(ch) ||
                (ch == 13 && (i + 1 == text.length || text.character(at: i + 1) != 10))
        }
        #expect((0..<(map.count - 1)).map(map.end) == expected)
    }
}

@Test func boundedUnfinishedTokens() throws {
    for (suffix, prefix, final, role) in [
        ("swift", "/*a", "let", 4), ("json", #"\""#, "true", 4),
        ("html", "<!--", "<section", 3), ("md", "[word](", "**end**", 4)
    ] {
        let input = String(repeating: prefix, count: 500) + " 🌿 " + final
        let lexer = try #require(Lexer(mode(suffix)))
        let last = try #require(lexer.scan(input).last)
        #expect(last.range == (input as NSString).range(of: final))
        #expect(last.role == role)
    }
}

@Test func fencesAcrossScanBoundaries() {
    let paragraph = String(repeating: "春🌿 x\n", count: 12_000)
    let example = "~~~~markdown\r\n" + paragraph + "~~~stl\r\nignore\r\n~~~\r\n~~~~\r\n"
    let text = example + paragraph + "> ~~~geojson\r\n> {}\r\n> ~~~\r\n"
    let blocks = DiagramBlock.find(in: text, mode: mode("md"))
    #expect(blocks.map(\.kind) == [.geojson])
    #expect(blocks.first?.offset == (example + paragraph).utf16.count)
    #expect(blocks.first?.source(in: text) == "{}\r\n")
}

@Test func utf8EncodingAcrossBufferBoundaries() throws {
    for offset in [-3, -2, -1, 0, 1] {
        let text = String(repeating: "a", count: 49_152 + offset) + "👩🏽‍🔬\r\ne\u{301}\n"
            + String(repeating: "叶", count: 16_384)
        for bom in [true, false] {
            let bytes = Data(((bom ? "\u{feff}" : "") + text).utf8)
            let decoded = try Source(bytes)
            #expect(Source.encode(decoded.text, bom: decoded.bom) == bytes)
        }
    }
}

@Test func numericTokensPreserveSignRadixAndSeparators() throws {
    let examples: [(String, String, [String])] = [
        ("json", #"{"e":-1.25e-3,"s":"-8.5","z":-0,"a":[5,2E+9]}"#, ["-1.25e-3", "-0", "5", "2E+9"]),
        ("geojson", #"{"type":"Point","coordinates":[-122.4194,37.7749,-3]}"#, ["-122.4194", "37.7749", "-3"]),
        ("swift", "let n = [1_024, 0xCA_FE, 0o755, 0b1010_0110, 1.2e-3, 0x1.8p+2]",
         ["1_024", "0xCA_FE", "0o755", "0b1010_0110", "1.2e-3", "0x1.8p+2"]),
        ("swift", "let r2 = 3...5; foo($1, $23, a3, 42) // 0o755", ["3", "5", "42"])
    ]
    for (suffix, line, expected) in examples {
        let lexer = try #require(Lexer(mode(suffix)))
        let numbers = lexer.scan(line).filter { $0.role == 6 }.map { (line as NSString).substring(with: $0.range) }
        #expect(numbers == expected)
    }
}
