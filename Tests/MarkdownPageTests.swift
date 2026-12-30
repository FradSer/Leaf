import Foundation
import Testing
@testable import Leaf

private let strideUnits = 20_480

@Test func markdownKeepsFenceContentsOnOnePage() {
    let examples = [
        "```sh\nprintf hello\n# not a heading\nprintf bye\n```\n",
        "````text\n```mermaid\nflowchart LR\n\nA --> B\n```\n````\n",
        "   ~~~mermaid\nflowchart TD\n\nA --> B\n  ~~~~  \n",
        "```geojson\n{\n\n\"type\":\"Point\",\"coordinates\":[1,2]}\n```\n",
        "```topojson\n{\n\n\"type\":\"Topology\",\"objects\":{\"A\":{\"type\":\"Point\",\"coordinates\":[1,2]}},\"arcs\":[]}\n```\n",
        "```stl\nsolid a\n\nfacet normal 0 0 1\nouter loop\nvertex 0 0 0\nvertex 1 0 0\nvertex 0 1 0\nendloop\nendfacet\nendsolid a\n```\n",
        "> ```swift\n> let value = \"🧑🏽‍🔬\"\n>\n> print(value)\n> ```\n",
        "```\n🌅\n\n# plain code\n```\n"
    ]
    for sample in examples {
        for newline in ["\n", "\r\n", "\r"] {
            let block = sample.replacingOccurrences(of: "\n", with: newline)
            for shift in [-6, 3] {
                let start = strideUnits + shift
                let lead = String(repeating: "x", count: start - newline.utf16.count) + newline
                let source = (lead + block + String(repeating: "end\n", count: 2_000)) as NSString
                let page = MarkdownPage(source, near: start)
                #expect(page.text.contains(block))
                #expect(MarkdownPage(source, near: start + block.utf16.count - 1).index == page.index)
            }
        }
    }
}

@Test func markdownSeamsStayBoundedAndReversible() {
    let before = String(repeating: "a", count: strideUnits - 12) + "\n"
    let code = "```swift\n\n" + String(repeating: "let x = 1\n", count: 620) + "```\n"
    let shifted = MarkdownPage((before + code) as NSString, near: before.utf16.count)
    #expect(shifted.index == 1 && shifted.text == code)
    for value in [
        before + code,
        before + "~~~text\n" + String(repeating: "🌅\n\n# literal\n", count: 5_000),
        "🪴" + String(repeating: "\u{301}", count: strideUnits * 4),
        "a" + String(repeating: "🌅", count: strideUnits * 2),
        "a" + String(repeating: "🇨🇳", count: strideUnits),
        String(repeating: "x", count: strideUnits + 4_095) + "\r\n" + String(repeating: "y", count: 6_000)
    ] {
        let source = value as NSString
        let count = MarkdownPage(source, near: 0).count
        var copy = ""
        for index in 0..<count {
            let page = MarkdownPage(source, near: 0, page: index)
            #expect(page.range.location == copy.utf16.count)
            #expect((1...28_672).contains(page.range.length))
            #expect(page.range.length == page.text.utf16.count)
            #expect(page.text.utf16.last != 13)
            #expect(MarkdownPage(source, near: page.range.location).index == index)
            #expect(MarkdownPage(source, near: NSMaxRange(page.range) - 1).index == index)
            copy += page.text
        }
        #expect(copy.utf8.elementsEqual(value.utf8))
    }
}
