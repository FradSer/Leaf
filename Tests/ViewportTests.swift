import AppKit
import Testing
@testable import Leaf

@Test func lineIndexTracksChangesAroundBlockEdges() {
    let text = NSMutableString(string: String(repeating: "a\r\nb\n\u{85}c\u{2028}\u{2029}", count: 23_000))
    var lines = LineMap()
    lines.edit(text, range: NSRange(location: 0, length: text.length), delta: text.length)
    func change(_ range: NSRange, _ s: String) {
        text.replaceCharacters(in: range, with: s)
        let n = s.utf16.count
        lines.edit(text, range: NSRange(location: range.location, length: n), delta: n - range.length)
        let snapshot = lines
        #expect(lines.length == text.length)
        var expected = [0]
        var i = 0
        while i < text.length {
            i = NSMaxRange(text.lineRange(for: NSRange(location: i, length: 0)))
            if i < text.length || text.lineRange(for: NSRange(location: i, length: 0)).length == 0 {
                expected.append(i)
            }
        }
        #expect(lines.count == expected.count)
        #expect(expected.indices.allSatisfy { snapshot.start($0) == expected[$0] })
        for offset in [0, 1, 32_767, 32_768, 65_535, 65_536, range.location, text.length - 1, text.length]
            where (0...text.length).contains(offset) {
            let row = lines.line(at: offset)
            #expect(lines.start(row) == text.lineRange(for: NSRange(location: offset, length: 0)).location)
        }
    }
    change(NSRange(location: 32_767, length: 2), "\r\n")
    change(NSRange(location: 32_768, length: 0), "海🌊")
    change(NSRange(location: 32_768, length: 3), "")
    change(NSRange(location: 65_535, length: 65_539), "\r")
    change(NSRange(location: 0, length: 3), String(repeating: "\n", count: 65_536))
    change(NSRange(location: text.length, length: 0), "end")
    change(NSRange(location: 0, length: text.length), "")
    change(NSRange(location: 0, length: 0), String(repeating: "x", count: 200_000) + "\r\nz\n")
}

@Test func minifiedJSONWindowKeepsQuoteAndTokenBoundaries() throws {
    let lexer = Lexer.json
    let prefix = "{\"note\":\"" + String(repeating: "z", count: 32_767 - 9)
    let text = NSMutableString(string: prefix + "\\\"true\\\" " + String(repeating: " 42 null 🌿 ", count: 8_000)
        + "\",\"ready\":true,\"speed\":-17.5e+2}\r\n")
    var lines = LineMap()
    lines.edit(text, range: NSRange(location: 0, length: text.length), delta: text.length)
    func role(_ needle: String, inside expected: Int, anchor: Int) {
        let r = text.range(of: needle, options: .backwards)
        let i = r.location + anchor
        let w = NSRange(location: i, length: 1)
        let hits = lexer.scanWindow(in: text, lines: lines, range: w)
        #expect(hits.count == 1)
        #expect(hits.first?.role == expected)
        #expect(hits.first?.range == NSRange(location: 0, length: 1))
    }
    role("ready", inside: 3, anchor: 2)
    role("true", inside: 4, anchor: 2)
    role("-17.5e+2", inside: 6, anchor: 4)
    for base in [32_768, 65_536, 83_135] {
        let hits = lexer.scanWindow(in: text, lines: lines, range: NSRange(location: base, length: 512))
        #expect(hits.count == 1 && hits.first?.role == 5)
        #expect(hits.first?.range == NSRange(location: 0, length: 512))
    }
    let before = lines
    text.insert("\r\n", at: 10)
    lines.edit(text, range: NSRange(location: 10, length: 2), delta: 2)
    #expect(before.count == 2 && lines.count == 3)
    #expect(!lines.quotes(in: text, from: 12, to: 75_000).inside)
    text.deleteCharacters(in: NSRange(location: 10, length: 2))
    lines.edit(text, range: NSRange(location: 10, length: 0), delta: -2)
    role("ready", inside: 3, anchor: 3)
}

@Test func distantQuotesStayInSyncAcrossEdits() {
    let value = NSMutableString(string: String(repeating: #"{"k":"a\"b\\c","t":true},"#, count: 8_192))
    var lines = LineMap()
    lines.edit(value, range: NSRange(location: 0, length: value.length), delta: value.length)
    for (i, count, replacement) in [(32_767, 0, "\\"), (65_535, 3, "\""), (9, 1, ""), (32_766, 3, "\r\n"),
                                    (32_766, 2, String(repeating: "\\", count: 65_540))] {
        value.replaceCharacters(in: NSRange(location: i, length: count), with: replacement)
        let size = replacement.utf16.count
        lines.edit(value, range: NSRange(location: i, length: size), delta: size - count)
        var escaped = false, inside = false, start = 0
        for n in 0..<value.length {
            if n.isMultiple(of: 1021) || n == value.length - 1 {
                let state = lines.quotes(in: value, from: start, to: n)
                #expect(state.escaped == escaped && state.inside == inside)
            }
            let c = value.character(at: n)
            if c == 34 && !escaped { inside.toggle() }
            escaped = c == 92 && !escaped
            if c == 10 || c == 13 { inside = false; start = n + 1 }
        }
    }
}

@Test func wrappedJSONKeepsKeysAndUnicodeStringContent() {
    let key = String(repeating: "a", count: 66_000) + #"\"key"#
    let text = NSMutableString(string: "{\"" + key + "\":\"before\u{2028}true\u{2029}null\u{85}42\"}")
    var lines = LineMap()
    lines.edit(text, range: NSRange(location: 0, length: text.length), delta: text.length)
    func color(at offset: Int) -> Int? {
        let hits = Lexer.json.scanWindow(in: text, lines: lines, range: NSRange(location: offset, length: 1))
        return hits.first?.role
    }
    #expect(lines.count == 4)
    for i in [2, 255, 33_000, 65_535, 65_999] { #expect(color(at: i) == 3) }
    for word in ["before", "true", "null", "42"] {
        #expect(color(at: text.range(of: word).location) == 5)
    }
}

@Test func numericVectorPaintPreservesTokenKinds() {
    let numbers = String(repeating: "-2e-12,0,3.125,1e+4,", count: 500)
    let s = ("[" + numbers + "true,\"42,43\",null,12]") as NSString
    var lines = LineMap()
    lines.edit(s, range: NSRange(location: 0, length: s.length), delta: s.length)
    let window = NSRange(location: 18, length: s.length - 18)
    let runs = Lexer.json.scanWindow(in: s, lines: lines, range: window)
    #expect(runs.count < 20)
    #expect(runs.allSatisfy { $0.range.location >= 0 && NSMaxRange($0.range) <= window.length })
    func role(_ needle: String) -> Int? {
        let pos = s.range(of: needle, options: .backwards).location - window.location
        return runs.first { NSLocationInRange(pos, $0.range) }?.role
    }
    #expect(role("-2e-12") == 6)
    #expect(role("true") == 4)
    #expect(role("42,43") == 5)
    #expect(role("null") == 4)
    #expect(role("]") == nil)
}

@Test func keyDelimiterCrossesBlockWithEscapedQuote() {
    let head = "{\"" + String(repeating: "a", count: 32_765)
    let s = NSMutableString(string: head + "\\\"" + String(repeating: "x", count: 60_000) + "\":true}")
    var lines = LineMap()
    lines.edit(s, range: NSRange(location: 0, length: s.length), delta: s.length)
    #expect(lines.stringEnd(in: s, from: 2) == s.range(of: "\":").location)
    s.deleteCharacters(in: NSRange(location: 32_767, length: 1))
    lines.edit(s, range: NSRange(location: 32_767, length: 0), delta: -1)
    #expect(lines.stringEnd(in: s, from: 2) == 32_767)
}
