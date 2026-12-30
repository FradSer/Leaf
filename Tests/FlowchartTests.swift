import AppKit
import MermaidLayout
import MermaidRender
import PDFKit
import Testing
@testable import Leaf

private func layout(_ source: String) throws -> FlowchartLayout {
    guard case let .flowchart(chart) = MermaidParser.parse(source) else { throw CocoaError(.fileReadCorruptFile) }
    return DiagramLayoutEngine.layout(chart, measure: MermaidRenderer.textMeasurer)
}

@Test func flowchartPorts() throws {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples/图表.md")
    let md = try String(contentsOf: file, encoding: .utf8)
    let block = try #require(DiagramBlock.find(in: md, mode: Mode.all[Mode.detect(file)]).first)
    let source = block.source(in: md)
    let graph = try layout(source)
    let left = try #require(graph.nodes.first { $0.id == "C" }).frame
    let merge = try #require(graph.edges.first { abs($0.start.y - left.maxY) < 0.01 && $0.start.x < left.maxX })
    let route = FlowchartPDF.route(merge.points, nodes: graph.nodes)
    try #require(route.count == 2)
    #expect(route[0].x == route[1].x)
    #expect(route[0].y == left.maxY)
    #expect(abs(route[0].x - left.midX) < left.width / 2 - 4)

    // Verify the finished vector output, including any renderer tip inset.
    let data = try #require(FlowchartPDF.render(source, theme: .init(prefersDark: false)))
    let provider = try #require(CGDataProvider(data: data as CFData))
    let document = try #require(CGPDFDocument(provider))
    let page = try #require(document.page(at: 1))
    let box = page.getBoxRect(.mediaBox)
    let scale: CGFloat = 4
    let width = Int(ceil(box.width * scale)), height = Int(ceil(box.height * scale))
    let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
    ctx.translateBy(x: 0, y: CGFloat(height) - box.height * scale)
    ctx.scaleBy(x: scale, y: scale)
    ctx.drawPDFPage(page)
    let pixels = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
    let pad = CGPoint(x: (box.width - graph.size.width) / 2, y: (box.height - graph.size.height) / 2)
    func hasInk(_ x: CGFloat, _ y: CGFloat) -> Bool {
        let column = Int((x + pad.x) * scale)
        let row = Int((y + pad.y) * scale)
        guard column > 0, column < width - 1, row >= 0, row < height else { return false }
        return (-1...1).contains { pixels[row * width + column + $0] < 215 }
    }
    #expect(graph.edges.count == 5)
    for edge in graph.edges {
        #expect(hasInk(edge.end.x, edge.end.y - 1.5))
        if let anchor = edge.labelPoint {
            let side: CGFloat = anchor.x < graph.size.width / 2 ? -1 : 1
            // The entire shaft passes the label. The glyphs remain on its outer side.
            let rows = stride(from: anchor.y - 11, through: anchor.y + 11, by: 0.5)
            #expect(rows.allSatisfy { hasInk(anchor.x, $0) })
            #expect(rows.contains { y in (6...27).contains { hasInk(anchor.x + CGFloat($0) * side, y) } })
        }
    }
    let run = stride(from: route[0].y + 2, to: route[1].y - 2, by: 0.5)
    #expect(run.allSatisfy { hasInk(route[0].x, $0) })
}

@Test func flowchartHorizontalLabels() throws {
    let source = """
    ---
    title: 文稿同步
    ---
    flowchart LR
        A[本机] <--> B[(缓存)]
        B -.-> C{在线？}
        C -->|是| D[[推送]]
        C -->|否| E[等待]
        E --> E
        D ==> F[完成]
        E -.-> F
    """
    let graph = try layout(source)
    for ink in Ink.all {
        let theme = ink.diagramTheme
        let scene = FlowchartPDF.scene(graph, theme: theme)
        let outlines = scene.elements.compactMap { element -> Double? in
            guard case let .shape(shape) = element, shape.fill != nil else { return nil }
            return shape.stroke?.color.alpha
        }
        #expect(outlines.count == graph.nodes.count)
        #expect(outlines.allSatisfy { $0 == (theme.prefersDark ? 0.44 : 0.54) })
        let data = try #require(FlowchartPDF.render(source, theme: theme))
        let document = try #require(PDFDocument(data: data))
        let page = try #require(document.page(at: 0))
        for word in ["是", "否"] {
            let point = try #require(graph.edges.first { $0.label == word }?.labelPoint)
            let selection = try #require(document.findString(word, withOptions: .literal).first)
            let rect = selection.bounds(for: page)
            // The caption band is above the layout. The PDF origin is bottom-left.
            let shaftY = graph.size.height + 6 - point.y
            #expect(word == "是" ? rect.minY > shaftY + 2 : rect.maxY < shaftY - 2)
            #expect(abs(rect.midX - 6 - point.x) < 1)
            #expect(page.bounds(for: .mediaBox).contains(rect))
        }
    }
}

@Test func flowchartLabelClearance() throws {
    typealias Edge = FlowchartLayout.PlacedEdge
    func vertical(_ x: CGFloat, end: CGFloat = 80, arrow: Bool = false, text: String? = nil) -> Edge {
        Edge(start: CGPoint(x: x, y: 20), end: CGPoint(x: x, y: end), label: text,
             dashed: false, hasArrow: arrow, labelPoint: text == nil ? nil : CGPoint(x: x, y: 50))
    }
    func label(_ obstacles: [Edge]) throws -> RenderScene.Text {
        let graph = FlowchartLayout(size: CGSize(width: 100, height: 100), nodes: [],
                                    edges: [vertical(44, text: "是")] + obstacles)
        let scene = FlowchartPDF.scene(graph, theme: .init(prefersDark: false))
        for case let .text(text) in scene.elements { return text }
        throw CocoaError(.fileReadCorruptFile)
    }
    #expect(try label([]).center.x < 44)
    #expect(try label([vertical(30)]).center.x > 44)
    // The short shaft alone clears the text. Its tip or a neighboring label cannot.
    #expect(try label([vertical(30, end: 36)]).center.x < 44)
    #expect(try label([vertical(30, end: 36, arrow: true)]).center.x > 44)
    #expect(try label([vertical(20, text: "否")]).center.x > 44)
    let blocked = try label([vertical(30), vertical(58)])
    #expect(blocked.center.x == 44)
    #expect(blocked.backing != nil)
}

@Test func flowchartLabelFallback() throws {
    let word = "AnUnusuallyWideLabel"
    let source = "flowchart TD\n A -->|\(word)| B"
    let graph = try layout(source)
    let point = try #require(graph.edges.first?.labelPoint)
    let data = try #require(FlowchartPDF.render(source, theme: .init(prefersDark: true)))
    let document = try #require(PDFDocument(data: data))
    let page = try #require(document.page(at: 0))
    let selection = try #require(document.findString(word, withOptions: .literal).first)
    let rect = selection.bounds(for: page)
    #expect(abs(rect.midX - 6 - point.x) < 1)
    #expect(page.bounds(for: .mediaBox).contains(rect))
}

@Test func flowchartProtectsBends() throws {
    let graph = try layout("graph LR\n A --> B --> C")
    let frame = try #require(graph.nodes.first).frame
    let a = CGPoint(x: frame.maxX, y: frame.midY)
    let b = CGPoint(x: frame.maxX + 20, y: frame.midY)
    func routed(_ p: [CGPoint]) -> [CGPoint] { FlowchartPDF.route(p, nodes: graph.nodes) }
    let c = CGPoint(x: b.x, y: a.y + 2)
    let d = CGPoint(x: b.x + 12, y: c.y)
    let step = [a, b, c, d]
    let aligned = CGPoint(x: a.x, y: d.y)
    #expect(routed(step) == [aligned, d])
    #expect(routed(step.reversed()) == [d, aligned])
    let detour = [a, b, c, CGPoint(x: graph.size.width, y: d.y)]
    let loop = [a, b, c, aligned]
    let elbow = [a, b, CGPoint(x: b.x, y: b.y + 24), CGPoint(x: d.x, y: b.y + 24)]
    #expect(routed(detour) == detour)
    #expect(routed(loop) == loop)
    #expect(routed(elbow) == elbow)
}

@Test func flowchartDecisionPortsAndSharedLabels() throws {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Tools/Fixtures/Comprehensive.md")
    let md = try String(contentsOf: file, encoding: .utf8)
    let blocks = DiagramBlock.find(in: md, mode: Mode.all[Mode.detect(file)])
    let graph = try layout(try #require(blocks.dropFirst().first).source(in: md))
    var projected = 0
    for edge in graph.edges where edge.points.count == 4 {
        guard let node = graph.nodes.first(where: {
            $0.shape == .diamond && abs(edge.start.x - $0.frame.maxX) < 0.01 &&
            abs(edge.start.y - $0.frame.midY) < 0.01
        }) else { continue }
        let route = FlowchartPDF.route(edge.points, nodes: graph.nodes)
        try #require(route.count == 2)
        #expect(route.last == edge.end)
        #expect(route[0].x == edge.end.x)
        let dx = (route[0].x - node.frame.midX) / (node.frame.width / 2)
        let dy = (route[0].y - node.frame.midY) / (node.frame.height / 2)
        #expect(abs(abs(dx) + abs(dy) - 1) < 0.001)
        projected += 1
    }
    #expect(projected == 3)
    let leg = try #require(graph.edges.first { $0.label == "能" })
    let scene = FlowchartPDF.scene(graph, theme: .init(prefersDark: false))
    let labels = scene.elements.compactMap { item -> RenderScene.Text? in
        guard case let .text(label) = item, label.string == "能" else { return nil }
        return label
    }
    let label = try #require(labels.first)
    #expect(label.center.x > leg.start.x && label.center.x < leg.end.x)
    #expect(abs(label.center.y - leg.start.y) < 20)
}

@Test func flowchartTextLayer() throws {
    let source = """
    ---
    title: Review
    ---
    flowchart RL
        subgraph S[Stages]
        A[选择] <-->|next| B[[Save]]
        B -.->|later<br/>soon| C[(Store)]
        end
        C ==> D{Done?}
        D --> A
    """
    let data = try #require(FlowchartPDF.render(source, theme: .init(prefersDark: true)))
    let document = try #require(PDFDocument(data: data))
    let text = try #require(document.page(at: 0)?.string).filter { !$0.isWhitespace }
    for word in ["Review", "Stages", "选择", "next", "later", "soon", "Save", "Store", "Done?"] {
        #expect(text.contains(word))
    }
}

@Test func sequenceNumberClearance() throws {
    let source = """
    ---
    title: 同步
    ---
    sequenceDiagram
        autonumber 249
        participant E as 编辑器
        participant S as 存储
        E->>S: 持久化 Write snapshot<br/>保留历史
        S-->>E: Acknowledge successful commit
        S->>S: 核验
        autonumber off
        E->>S: 完成
    """
    guard case let .sequence(chart) = MermaidParser.parse(source) else { throw CocoaError(.fileReadCorruptFile) }
    let graph = try #require(FlowchartPDF.adjustedSequence(chart))
    #expect(graph.arrows.map(\.number) == [249, 250, 251, nil])
    let measure = MermaidRenderer.textMeasurer
    for arrow in graph.arrows where !arrow.isSelfMessage {
        guard let number = arrow.number else { continue }
        let space = abs(arrow.toX - arrow.fromX) - measure(arrow.text, DiagramLayoutEngine.labelFontSize).width
        let badge = measure(String(number), 8).width + 12
        #expect(space / 2 - badge >= 3.99)
    }
    let data = try #require(FlowchartPDF.render(source, theme: .init(prefersDark: true)))
    let document = try #require(PDFDocument(data: data))
    let page = try #require(document.page(at: 0))
    #expect(abs(page.bounds(for: .mediaBox).width - graph.size.width - 12) < 1)
    let text = try #require(page.string).filter { !$0.isWhitespace }
    for token in ["同步", "249", "250", "251", "持久化", "保留历史", "commit", "核验", "完成"] {
        #expect(text.contains(token))
    }
}

@Test func sequencePreservesShortMessages() throws {
    let source = "sequenceDiagram\nautonumber\nA->>B: OK\nB->>B: Retry"
    guard case let .sequence(chart) = MermaidParser.parse(source) else { throw CocoaError(.fileReadCorruptFile) }
    #expect(FlowchartPDF.adjustedSequence(chart) == nil)
}

@Test func requirementThirdLinePreservesRemainingWords() throws {
    let source = """
    requirementDiagram
        requirement accuracy {
            id: SYS-1
            text: The engine shall lay out every supported dialect without geometric defects
            risk: high
        }
    """
    let data = try #require(FlowchartPDF.render(source, theme: .init(prefersDark: false)))
    let pdf = try #require(PDFDocument(data: data))
    #expect(pdf.string?.contains("geometric defects") == true)
    #expect(pdf.string?.contains("risk: high") == true)
}

@Test func requirementVerbsStayDistinctOnCrossingRoutes() throws {
    let grid = "requirementDiagram\n" + ["A", "B", "C", "D", "E", "F"]
        .map { "    requirement \($0) { id: \($0) }" }.joined(separator: "\n") + "\n"
    let theme = DiagramTheme(prefersDark: false)
    for relations in ["F - satisfies -> A\nB - contains -> E", "B - contains -> E\nF - satisfies -> A"] {
        let data = try #require(FlowchartPDF.render(grid + relations, theme: theme))
        let pdf = try #require(PDFDocument(data: data))
        let page = try #require(pdf.page(at: 0))
        let a = try #require(pdf.findString("satisfies", withOptions: .literal).first).bounds(for: page)
        let b = try #require(pdf.findString("contains", withOptions: .literal).first).bounds(for: page)
        #expect(!a.insetBy(dx: -3, dy: -3).intersects(b))
    }
    let clear = grid + "A - satisfies -> D\nB - contains -> E"
    guard case let .requirement(chart) = MermaidParser.parse(clear) else { throw CocoaError(.fileReadCorruptFile) }
    #expect(FlowchartPDF.adjustedRequirement(chart, theme: theme) == nil)
}

@Test func erLoopAvoidsNeighbouringAttribute() throws {
    let source = """
    erDiagram
        NODE {
            string id
            cgrect frame
            bool isContainer
        }
        EDGE {
            uuid id
            string label
            int pointCount
        }
        NODE ||--o{ NODE : contains
    """
    let data = try #require(FlowchartPDF.render(source, theme: .init(prefersDark: false)))
    let pdf = try #require(PDFDocument(data: data))
    let page = try #require(pdf.page(at: 0))
    let label = try #require(pdf.findString("contains", withOptions: .literal).first).bounds(for: page)
    let field = try #require(pdf.findString("uuid", withOptions: .literal).first).bounds(for: page)
    #expect(!label.insetBy(dx: -3, dy: -3).intersects(field))
}

@Test func quadrantCaptionsKeepDataPointsAndAxisOrientation() throws {
    let source = """
    quadrantChart
        y-axis Low Impact --> High Impact
        C4 boundary boxes: [0.42, 0.5]
        Theme preset gallery: [0.24, 0.48]
        Port labels: [0.36, 0.44]
    """
    let theme = DiagramTheme(prefersDark: false)
    guard case .quadrant(let chart) = MermaidParser.parse(source) else { throw CocoaError(.fileReadCorruptFile) }
    let layout = DiagramLayoutEngine.layout(chart, measure: MermaidRenderer.textMeasurer)
    let scene = try #require(FlowchartPDF.adjustedQuadrant(chart, theme: theme))
    let centers = scene.elements.compactMap { element -> CGPoint? in
        guard case .shape(let shape) = element, case .ellipse(let dot) = shape.path else { return nil }
        return CGPoint(x: dot.midX, y: dot.midY)
    }
    #expect(centers == layout.points.map(\.position))
    let data = try #require(FlowchartPDF.render(source, theme: theme))
    let pdf = try #require(PDFDocument(data: data))
    let page = try #require(pdf.page(at: 0))
    func label(_ text: String) throws -> CGRect {
        let hit = try #require(pdf.findString(text, withOptions: .literal).first)
        return hit.bounds(for: page)
    }
    let a = try label("C4 boundary boxes"), b = try label("Theme preset gallery")
    let axis = try label("Low Impact")
    #expect(a.minY > b.maxY)
    #expect(axis.height > axis.width)
    let loose = "quadrantChart\nA: [0.2, 0.2]\nB: [0.8, 0.8]"
    guard case .quadrant(let clear) = MermaidParser.parse(loose) else { throw CocoaError(.fileReadCorruptFile) }
    #expect(FlowchartPDF.adjustedQuadrant(clear, theme: theme) == nil)
}

@Test func longSwimlaneHeadingsHaveTheirOwnColumn() throws {
    let source = """
    swimlane-beta LR
        subgraph layout[MermaidLayout]
            A[Parse]
        end
        subgraph render[MermaidRender]
            B[Draw]
        end
        A --> B
    """
    let data = try #require(FlowchartPDF.render(source, theme: .init(prefersDark: false)))
    let pdf = try #require(PDFDocument(data: data))
    let page = try #require(pdf.page(at: 0))
    func bounds(_ title: String) throws -> CGRect {
        try #require(pdf.findString(title, withOptions: .literal).first).bounds(for: page)
    }
    let layout = try bounds("MermaidLayout"), render = try bounds("MermaidRender")
    let node = try bounds("Parse")
    #expect(layout.minY > render.maxY + 4)
    #expect(layout.width > layout.height)
    #expect(layout.maxX + 8 < node.minX)
    #expect(page.bounds(for: .mediaBox).contains(layout))
}

@Test(arguments: ["LR", "RL", "TD", "BT"])
func flowchartCurvedOutlines(direction: String) throws {
    let horizontal = direction == "LR" || direction == "RL"
    let start = horizontal ? "A([Source])" : "A[(Source)]"
    let end = horizontal ? "D([Target])" : "D[(Target)]"
    let graph = try layout("flowchart \(direction)\n\(start) --> B\nA --> C\nB --> \(end)\nC --> D")
    let from = try #require(graph.nodes.first { $0.id == "A" }).frame
    let to = try #require(graph.nodes.first { $0.id == "D" }).frame
    let scene = FlowchartPDF.scene(graph, theme: .init(prefersDark: false))
    let lines = scene.elements.compactMap { element -> [CGPoint]? in
        guard case .polyline(let line) = element else { return nil }
        return line.points
    }
    try #require(lines.count == 4)
    for i in lines.indices {
        let frame = i < 2 ? from : to
        let p = try #require(i < 2 ? lines[i].first : lines[i].last)
        if horizontal {
            let r = frame.height / 2
            let dx = abs(p.x - frame.midX) - (frame.width / 2 - r)
            #expect(abs(hypot(dx, p.y - frame.midY) - r) < 0.01)
        } else {
            let t = (p.x - frame.midX) / (frame.width / 2)
            let cap = min(frame.height * 0.14, 7)
            #expect(abs(abs(p.y - frame.midY) + cap * t * t - frame.height / 2) < 0.01)
        }
    }
}
