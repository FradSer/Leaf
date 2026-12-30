import Foundation

func selfCheck() throws {
    func expect(_ ok: Bool, _ message: String) throws {
        if !ok { throw NSError(domain: "Leaf", code: 2, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    for (i, mode) in Mode.all.enumerated() {
        try expect(Mode.detect(URL(fileURLWithPath: "/draft." + mode.suffix)) == i, mode.name + " 类型识别失败")
        if mode.style != "plain" { try expect(Lexer(mode) != nil, mode.name + " 高亮规则无效") }
    }
    for value in ["", "你好，深圳 👨‍👩‍👧‍👧\r\n", "let value = 42\n", "a\r\nb\nc\r"] {
        for bom in [false, true] {
            let bytes = Source.encode(value, bom: bom)
            let copy = try Source(bytes)
            try expect(Source.encode(copy.text, bom: copy.bom) == bytes, "UTF-8 往返失败")
        }
    }
    for bytes in [Data([0, 1]), Data([0xff, 0xfe])] {
        let parsed = try? Source(bytes)
        try expect(parsed == nil, "无效输入未拦截")
    }
    let twoMarks = Data([0xef, 0xbb, 0xbf, 0xef, 0xbb, 0xbf, 0x41])
    let withMark = try Source(twoMarks)
    try expect(withMark.bom && withMark.text == "\u{feff}A" &&
               Source.encode(withMark.text, bom: true) == twoMarks, "文件开头 U+FEFF 丢失")
    for (ext, sample, role) in [("md", "# 记录", 3), ("swift", "let x = 2", 4), ("json", "{\"a\":true}", 3)] {
        let mode = Mode.all[Mode.detect(URL(fileURLWithPath: "/note." + ext))]
        try expect(Lexer(mode)?.scan(sample).first?.role == role, ext + " 着色失败")
    }
    let envIndex = Mode.detect(URL(fileURLWithPath: "/work/.env.local"))
    try expect(Mode.all[envIndex].names.contains(".env"), ".env.local 模式识别失败")
    let buffer = NSMutableString(string: "a\r\nb\rc\n")
    var lines = LineMap()
    lines.edit(buffer, range: NSRange(location: 0, length: buffer.length), delta: buffer.length)
    func ends() -> [Int] { (0..<(lines.count - 1)).map(lines.end) }
    try expect(ends() == [2, 4, 6] && lines.start(3) == 7, "混合换行索引失败")
    func replace(_ at: Int, _ old: Int, _ new: String) {
        buffer.replaceCharacters(in: NSRange(location: at, length: old), with: new)
        let n = new.utf16.count
        lines.edit(buffer, range: NSRange(location: at, length: n), delta: n - old)
    }
    replace(2, 0, "🌿")
    try expect(ends() == [1, 4, 6, 8], "拆分 CRLF 时索引有误")
    replace(2, 2, "")
    try expect(ends() == [2, 4, 6] && lines.line(at: 3) == 1, "合并 CRLF 时索引有误")
    replace(0, buffer.length, "# 开始\n\n## 终点")
    let sections = Section.outline(buffer, mode: Mode.all[1], lines: lines)
    try expect(sections.count == 2 && sections[1].depth == 1 && sections[1].offset == 6, "大纲或定位失败")
    replace(0, buffer.length, "struct Frame {\n    func shoot() {}\n}")
    let symbols = Section.outline(buffer, mode: Mode.all[2], lines: lines)
    try expect(symbols.map { $0.title } == ["Frame", "shoot"], "Swift 符号提取失败")
    replace(0, buffer.length, String(repeating: "a", count: 16_383) + "\r\n🌿\u{2028}\n")
    try expect(ends() == [16_384, 16_387, 16_388], "分块换行索引失败")
    print("Leaf 自检通过　文件模式 \(Mode.all.count) 种，已检查编码、着色、换行索引与大纲。")
}
