import Foundation

func selfCheck() throws {
    func expect(_ ok: Bool, _ message: @autoclosure () -> String) throws {
        if !ok { throw NSError(domain: "Leaf", code: 2, userInfo: [NSLocalizedDescriptionKey: message()]) }
    }
    for (i, mode) in Mode.all.enumerated() {
        try expect(Mode.detect(URL(fileURLWithPath: "/draft." + mode.suffix)) == i,
                   String(localized: "Leaf couldn’t detect \(mode.name) files."))
        if mode.style != "plain" {
            try expect(Lexer(mode) != nil,
                       String(localized: "The syntax highlighting rules for \(mode.name) are invalid."))
        }
    }
    for value in ["", "你好，深圳 👨‍👩‍👧‍👧\r\n", "let value = 42\n", "a\r\nb\nc\r"] {
        for bom in [false, true] {
            let bytes = Source.encode(value, bom: bom)
            let copy = try Source(bytes)
            try expect(Source.encode(copy.text, bom: copy.bom) == bytes,
                       String(localized: "The UTF-8 round trip failed."))
        }
    }
    for bytes in [Data([0, 1]), Data([0xff, 0xfe])] {
        let parsed = try? Source(bytes)
        try expect(parsed == nil, String(localized: "Leaf accepted invalid input."))
    }
    let twoMarks = Data([0xef, 0xbb, 0xbf, 0xef, 0xbb, 0xbf, 0x41])
    let withMark = try Source(twoMarks)
    try expect(withMark.bom && withMark.text == "\u{feff}A" &&
               Source.encode(withMark.text, bom: true) == twoMarks,
               String(localized: "The leading U+FEFF character was lost."))
    for (ext, sample, role) in [("md", "# 记录", 3), ("swift", "let x = 2", 4), ("json", "{\"a\":true}", 3)] {
        let mode = Mode.all[Mode.detect(URL(fileURLWithPath: "/note." + ext))]
        try expect(Lexer(mode)?.scan(sample).first?.role == role,
                   String(localized: "Syntax highlighting failed for .\(ext) files."))
    }
    let envIndex = Mode.detect(URL(fileURLWithPath: "/work/.env.local"))
    try expect(Mode.all[envIndex].names.contains(".env"),
               String(localized: "Leaf couldn’t detect the file mode for .env.local."))
    let buffer = NSMutableString(string: "a\r\nb\rc\n")
    var lines = LineMap()
    lines.edit(buffer, range: NSRange(location: 0, length: buffer.length), delta: buffer.length)
    func ends() -> [Int] { (0..<(lines.count - 1)).map(lines.end) }
    try expect(ends() == [2, 4, 6] && lines.start(3) == 7,
               String(localized: "Leaf couldn’t index mixed line endings."))
    func replace(_ at: Int, _ old: Int, _ new: String) {
        buffer.replaceCharacters(in: NSRange(location: at, length: old), with: new)
        let n = new.utf16.count
        lines.edit(buffer, range: NSRange(location: at, length: n), delta: n - old)
    }
    replace(2, 0, "🌿")
    try expect(ends() == [1, 4, 6, 8], String(localized: "The line index is incorrect after splitting a CRLF pair."))
    replace(2, 2, "")
    try expect(ends() == [2, 4, 6] && lines.line(at: 3) == 1,
               String(localized: "The line index is incorrect after joining a CRLF pair."))
    replace(0, buffer.length, "# 开始\n\n## 终点")
    let sections = Section.outline(buffer, mode: Mode.all[1], lines: lines)
    try expect(sections.count == 2 && sections[1].depth == 1 && sections[1].offset == 6,
               String(localized: "The document outline or heading position is incorrect."))
    replace(0, buffer.length, "struct Frame {\n    func shoot() {}\n}")
    let symbols = Section.outline(buffer, mode: Mode.all[2], lines: lines)
    try expect(symbols.map { $0.title } == ["Frame", "shoot"],
               String(localized: "Leaf couldn’t extract Swift symbols."))
    replace(0, buffer.length, String(repeating: "a", count: 16_383) + "\r\n🌿\u{2028}\n")
    try expect(ends() == [16_384, 16_387, 16_388],
               String(localized: "Leaf couldn’t index line endings across chunks."))
    print(String(localized: "Leaf passed all checks for \(Mode.all.count) file modes, text encoding, syntax highlighting, line indexing, and outlines."))
}
