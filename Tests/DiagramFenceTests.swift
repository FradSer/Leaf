import Foundation
import Testing
@testable import Leaf

@Test func diagramFencesInsideListItems() throws {
    let md = Mode.all[Mode.detect(URL(fileURLWithPath: "/sample.md"))]
    let prefix = "🌿 观测记录\r\n"
    let inputs: [(String, String, String, String, DiagramKind)] = [
        ("- ", "  ", "```", "flowchart LR\r\nA --> B", .mermaid),
        ("10. ", "    ", "~~~", #"{"type":"Point","coordinates":[114,22]}"#, .geojson),
        ("> 1) ", ">    ", "~~~~", #"{"type":"Topology","objects":{},"arcs":[]}"#, .topojson),
        ("  * ", "    ", "````", "solid Leaf\r\nendsolid Leaf", .stl)
    ]
    var text = prefix
    var offsets = [Int]()
    for (start, body, marker, content, kind) in inputs {
        offsets.append(text.utf16.count)
        text += start + marker + kind.rawValue + " example\r\n"
        text += body + content.replacingOccurrences(of: "\r\n", with: "\r\n" + body) + "\r\n"
        text += body + marker + "\r\n\r\n"
    }
    let blocks = DiagramBlock.find(in: text, mode: md)
    #expect(blocks.map(\.kind) == inputs.map { $0.4 })
    #expect(blocks.map(\.offset) == offsets)
    #expect(blocks.map { $0.source(in: text) } == inputs.map { $0.3 + "\r\n" })
}

@Test func diagramFencesKeepCodeExamplesInert() {
    let md = Mode.all[Mode.detect(URL(fileURLWithPath: "/sample.md"))]
    let text = """
        10. ````markdown
            ```mermaid
            graph LR
            ```
            ````

            ~~~stl
            ~~~

        ~~~geojson
        {}
        ~~~
        """
    let blocks = DiagramBlock.find(in: text, mode: md)
    #expect(blocks.map(\.kind) == [.geojson])
    #expect(blocks.first?.source(in: text) == "{}\n")
}

@Test func diagramFenceRecognizesListContinuationOnlyInsideItem() throws {
    let start = try #require(MarkdownFence.parse("> 10. ~~~~mermaid"))
    #expect(start.quotes == 1 && start.info == "mermaid" && start.width == 4)
    #expect(MarkdownFence.parse(">     ~~~~") == nil)
    #expect(MarkdownFence.parse(">     ~~~~~ ", in: start)?.closes(start) == true)
    for line in [">     ~~~", ">     ~~~~text", ">     ````", "    ~~~~", "> 10. ~~~~"] {
        #expect(MarkdownFence.parse(line, in: start)?.closes(start) != true)
    }
    #expect(MarkdownFence.parse("    ```mermaid") == nil)
    #expect(MarkdownFence.parse("```bad`example") == nil)
}
