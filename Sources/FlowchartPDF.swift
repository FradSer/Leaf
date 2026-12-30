import AppKit
import CoreText
import MermaidLayout
import MermaidRender

/// Keep MermaidKit's geometry and vector output, adjusting connection
/// points and labels only where the default scene loses information.
enum FlowchartPDF {
    static func render(_ source: String, theme: DiagramTheme) -> Data? {
        page(source, theme: theme)?.data
    }

    static func page(_ source: String, theme: DiagramTheme) -> (data: Data, scale: CGFloat)? {
        func standard() -> (Data, CGFloat)? {
            MermaidRenderer.pdfData(source: source, theme: theme).map { ($0, 1) }
        }
        guard source.contains("flowchart") || source.contains("graph") || source.contains("autonumber") ||
              source.contains("quadrantChart") || source.contains("requirementDiagram") || source.contains("erDiagram"),
              let parsed = MermaidParser.parseWithMetadata(source) else {
            return standard()
        }
        let measure = MermaidRenderer.textMeasurer
        let colors = theme.resolved
        let content: RenderScene
        var bounds: CGRect
        switch parsed.diagram {
        case let .flowchart(chart):
            let layout = DiagramLayoutEngine.layout(chart, measure: measure)
            content = scene(layout, theme: theme)
            bounds = CGRect(origin: .zero, size: layout.size)
            for edge in layout.edges {
                for p in edge.points {
                    bounds = bounds.union(CGRect(x: p.x - 10, y: p.y - 10, width: 20, height: 20))
                }
            }
        case let .er(chart):
            return MermaidRenderer.pdfData(source: source, theme: theme, spacing: erSpacing(chart)).map { ($0, 1) }
        case let .swimlane(chart):
            let layout = DiagramLayoutEngine.layout(chart, measure: measure)
            let font = NSFont.systemFont(ofSize: 10, weight: .semibold)
            let widths = layout.lanes.map { ($0.label as NSString).size(withAttributes: [.font: font]).width }
            guard zip(widths, layout.lanes).contains(where: { $0 + 8 > $1.band.height }),
                  let width = widths.max() else { return standard() }
            // Extend the bands to the left. Keep the nodes and their connectors fixed.
            var scene = RenderScene.from(layout, theme: palette(theme), measure: measure)
            for i in scene.elements.indices {
                switch scene.elements[i] {
                case .shape(var band):
                    guard case .roundedRect(let rect, 0) = band.path else { continue }
                    band.path = .roundedRect(rect.union(rect.offsetBy(dx: -width, dy: 0)), radius: 0)
                    scene.elements[i] = .shape(band)
                case .text(var heading) where heading.rotation != 0:
                    heading.rotation = 0
                    heading.center.x -= width / 2
                    scene.elements[i] = .text(heading)
                default: continue
                }
            }
            content = scene
            bounds = CGRect(x: -width, y: 0, width: layout.size.width + width, height: layout.size.height)
        case let .requirement(chart):
            guard let scene = adjustedRequirement(chart, theme: theme) else { return standard() }
            content = scene
            bounds = CGRect(origin: .zero, size: scene.size)
        case let .quadrant(chart):
            guard let scene = adjustedQuadrant(chart, theme: theme) else { return standard() }
            content = scene
            bounds = CGRect(origin: .zero, size: scene.size)
        case let .sequence(chart) where chart.messages.contains(where: { $0.number != nil }):
            guard let layout = adjustedSequence(chart) else {
                return standard()
            }
            content = RenderScene.from(layout, theme: palette(theme), measure: measure)
            bounds = CGRect(origin: .zero, size: layout.size)
        default: return standard()
        }
        guard !bounds.isEmpty else { return nil }
        var title: RenderScene.Text?
        if let caption = parsed.metadata.title {
            let width = max(bounds.width, measure(caption, 12.5).width + 16)
            bounds = CGRect(x: bounds.midX - width / 2, y: bounds.minY - 26, width: width, height: bounds.height + 26)
            title = .init(string: caption, center: CGPoint(x: bounds.midX, y: bounds.minY + 13),
                          fontSize: 12.5, weight: .semibold, color: colors.ink)
        }
        let scale = min(1, 4000 / max(bounds.width, bounds.height))
        var box = CGRect(x: 0, y: 0, width: bounds.width * scale + 12, height: bounds.height * scale + 12)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        context.beginPDFPage(nil)
        context.setFillColor(colors.canvas.cg)
        context.fill(box)
        context.translateBy(x: 6, y: box.height - 6)
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        if let title { draw(title, in: context) }
        for element in content.elements {
            switch element {
            case .text(let label): draw(label, in: context)
            case .shape(let shape): draw(shape, in: context)
            case .polyline(let line): draw(line, in: context)
            }
        }
        context.endPDFPage()
        context.closePDF()
        return (data as Data, scale)
    }

    /// Only a labelled self-loop that reaches into another entity needs more space.
    private static func erSpacing(_ chart: ERDiagram) -> DiagramSpacing {
        guard chart.relations.contains(where: { $0.from == $0.to && !$0.label.isEmpty }) else { return .regular }
        let measure = MermaidRenderer.textMeasurer
        let layout = DiagramLayoutEngine.layout(chart, measure: measure)
        guard chart.relations.count == layout.edges.count else { return .regular }
        var gap: CGFloat = 0
        for (relation, edge) in zip(chart.relations, layout.edges) where relation.from == relation.to {
            guard let center = edge.labelAnchor, edge.points.count == 4 else { continue }
            let size = measure(edge.label, DiagramLayoutEngine.labelFontSize)
            let box = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                             width: size.width, height: size.height)
            guard layout.boxes.contains(where: { $0.name != relation.from && box.intersects($0.frame) }) else { continue }
            let reach = abs(edge.points[1].x - edge.start.x)
            let extra = size.width / 2 <= reach ? size.width / 2 + 6 : size.width + 15
            gap = max(gap, ceil(reach + extra))
        }
        return gap > 0 ? DiagramSpacing(nodeGap: gap) : .regular
    }

    /// The grid can give a long horizontal connector and a short vertical one
    /// the same midpoint. Only move an overlapping verb on its own clear run.
    static func adjustedRequirement(_ chart: RequirementDiagram, theme: DiagramTheme) -> RenderScene? {
        guard chart.relations.count <= MermaidParser.maxEdges else { return nil }
        let measure = MermaidRenderer.textMeasurer
        let layout = DiagramLayoutEngine.layout(chart, measure: measure)
        var scene = RenderScene.from(layout, theme: palette(theme), measure: measure)
        var labels: [(index: Int, text: RenderScene.Text)] = []
        var details: [Int] = []
        for (index, element) in scene.elements.enumerated() {
            guard case .text(let text) = element else { continue }
            if text.backing != nil { labels.append((index, text)) }
            else if text.fontSize == DiagramLayoutEngine.labelFontSize { details.append(index) }
        }
        // MermaidKit 2.13 stops after the first word of the third detail
        // line. Recover the remainder when it fits, and mark any overflow.
        var changed = false
        var row = 0
        for (box, item) in zip(layout.boxes, chart.requirements) {
            defer { row += box.detailLines.count }
            let start = item.id == nil ? 0 : 1
            let last = start + 2
            guard let text = item.text, box.detailLines.indices.contains(last),
                  details.indices.contains(row + last) else { continue }
            let words = text.split(separator: " ").joined(separator: " ")
            let prefix = box.detailLines[start...last].joined(separator: " ")
            guard words.hasPrefix(prefix + " ") else { continue }
            let index = details[row + last]
            guard case .text(var line) = scene.elements[index], line.string == box.detailLines[last] else { continue }
            let full = line.string + words.dropFirst(prefix.count)
            let limit = box.frame.width - 22
            line.string = measure(full, line.fontSize).width <= limit ? full : line.string + "…"
            let width = measure(line.string, line.fontSize).width
            guard width <= limit else { continue }
            line.center.x = box.frame.minX + 11 + width / 2
            scene.elements[index] = .text(line)
            changed = true
        }
        guard labels.count == layout.edges.count else { return nil }
        var boxes = labels.map { $0.text.bounds.insetBy(dx: -3, dy: -3) }
        let segments = layout.edges.map { edge in
            zip(edge.points, edge.points.dropFirst()).map { p, q in
                CGRect(origin: p, size: .zero).union(CGRect(origin: q, size: .zero))
            }
        }
        let canvas = CGRect(origin: .zero, size: layout.size)
        nextLabel: for i in boxes.indices {
            let box = boxes[i]
            guard boxes.indices.contains(where: { i != $0 && box.intersects(boxes[$0]) }) else { continue }
            let path = layout.edges[i].points
            for (a, b) in zip(path, path.dropFirst()) where a.y == b.y {
                let inset = box.width / 2 + 10
                guard abs(a.x - b.x) >= 2 * inset else { continue }
                let step = a.x < b.x ? inset : -inset
                for x in [(a.x + b.x) / 2, a.x + step, b.x - step] {
                    let candidate = box.offsetBy(dx: x - box.midX, dy: a.y - box.midY)
                    let clear = candidate.insetBy(dx: -3, dy: -3)
                    guard canvas.contains(clear),
                          !boxes.indices.contains(where: { $0 != i && clear.intersects(boxes[$0]) }),
                          !layout.boxes.contains(where: { clear.intersects($0.frame) }),
                          !segments.indices.contains(where: { $0 != i && segments[$0].contains(where: clear.intersects) })
                    else { continue }
                    labels[i].text.center = CGPoint(x: x, y: a.y)
                    scene.elements[labels[i].index] = .text(labels[i].text)
                    boxes[i] = candidate
                    changed = true
                    continue nextLabel
                }
            }
        }
        return changed ? scene : nil
    }

    /// Keep point coordinates fixed. Only move a colliding caption when its
    /// new position clears the dots, axes and all other captions.
    static func adjustedQuadrant(_ chart: QuadrantChart, theme: DiagramTheme) -> RenderScene? {
        guard (1...512).contains(chart.points.count) else { return nil } // Bound pairwise checks.
        let measure = MermaidRenderer.textMeasurer
        let layout = DiagramLayoutEngine.layout(chart, measure: measure)
        var scene = RenderScene.from(layout, theme: palette(theme), measure: measure)
        let dots = layout.points.map {
            CGRect(origin: $0.position, size: .zero).insetBy(dx: -layout.dotRadius, dy: -layout.dotRadius)
        }
        var boxes = scene.elements.map { element -> CGRect in
            guard case .text(let label) = element else { return .null }
            return label.bounds
        }
        var changed = false
        for i in scene.elements.indices.dropFirst() {
            // Each point label directly follows its dot in the display list.
            guard case .text(var label) = scene.elements[i],
                  case .shape(let shape) = scene.elements[i - 1], case .ellipse = shape.path else { continue }
            func collides(_ box: CGRect) -> Bool {
                boxes.indices.contains { $0 != i && box.intersects(boxes[$0]) }
            }
            guard collides(boxes[i]) else { continue }
            let step = boxes[i].height / 2 + 2
            for dy in [-step, step, -2 * step, 2 * step] {
                let next = boxes[i].offsetBy(dx: 0, dy: dy)
                let padded = next.insetBy(dx: -2, dy: -2)
                guard next.minY >= layout.plotRect.minY, next.maxY <= layout.plotRect.maxY,
                      !collides(padded), !dots.contains(where: padded.intersects) else { continue }
                label.center.y += dy
                scene.elements[i] = .text(label)
                boxes[i] = next
                changed = true
                break
            }
        }
        return changed ? scene : nil
    }

    /// A numbered message is centered between its two lifelines. Widen only
    /// those columns where the sender's badge would run into the text.
    static func adjustedSequence(_ chart: SequenceDiagram) -> SequenceLayout? {
        let measure = MermaidRenderer.textMeasurer
        let original = DiagramLayoutEngine.layout(chart, measure: measure)
        let heads = Dictionary(uniqueKeysWithValues: original.heads.map { ($0.lifelineX, $0) })
        var widths: [String: CGFloat] = [:]
        for arrow in original.arrows where !arrow.isSelfMessage && !arrow.text.isEmpty {
            guard let number = arrow.number else { continue }
            // MermaidKit places a 4pt inset and 8pt padding around the number. Leave a 4pt gap.
            let inset = measure(String(number), 8).width + 16
            let width = measure(arrow.text, DiagramLayoutEngine.labelFontSize).width
            let extra = width + 2 * inset - abs(arrow.toX - arrow.fromX)
            guard extra > 0 else { continue }
            for x in [arrow.fromX, arrow.toX] {
                guard let head = heads[x] else { continue }
                // Layout adds 14pt of padding on each side of a header.
                widths[head.label] = max(widths[head.label] ?? 0, head.frame.width + extra - 28)
            }
        }
        guard !widths.isEmpty else { return nil }
        return DiagramLayoutEngine.layout(chart) { text, size in
            var result = measure(text, size)
            if size == DiagramLayoutEngine.nodeFontSize, let width = widths[text] {
                result.width = max(result.width, width)
            }
            return result
        }
    }

    private static func palette(_ theme: DiagramTheme) -> RenderTheme {
        let c = theme.resolved
        return RenderTheme(ink: c.ink, accent: c.accent, canvas: c.canvas, hairline: c.hairline,
                           secondaryText: c.secondaryText, tertiaryText: c.tertiaryText,
                           palette: c.palette, prefersDark: theme.prefersDark)
    }

    static func scene(_ layout: FlowchartLayout, theme: DiagramTheme) -> RenderScene {
        let colors = theme.resolved
        var scene = RenderScene.from(layout, theme: palette(theme), measure: MermaidRenderer.textMeasurer)
        // MermaidKit uses a 6% accent fill only on node silhouettes.
        let nodeFill = colors.accent.withAlpha(0.06)
        let outline = colors.ink.withAlpha(theme.prefersDark ? 0.44 : 0.54)
        // Visible connectors precede node details such as subroutine rails.
        let curved = layout.nodes.filter { $0.shape == .stadium || $0.shape == .cylinder }
        let visible = layout.edges.lazy.filter { !$0.invisible }
        var edges = visible.makeIterator()
        let hasLabels = visible.contains { $0.label?.isEmpty == false }
        var paths: [[CGPoint]] = []
        var labels: [(Int, RenderScene.Text)] = []
        var occupied: [CGRect] = []
        for index in scene.elements.indices {
            switch scene.elements[index] {
            case .shape(var shape):
                if shape.fill == nodeFill {
                    shape.stroke?.color = outline
                    scene.elements[index] = .shape(shape)
                }
            case .text(let text):
                if text.backing != nil { labels.append((index, text)) }
            case .polyline(var line):
                guard let edge = edges.next() else { continue }
                if edge.head == .arrow {
                    line.points = route(edge.points, nodes: layout.nodes)
                    line.stroke.color = colors.secondaryText
                    line.stroke.width = edge.thick ? 2.25 : 1.25
                }
                if !curved.isEmpty, line.points.count >= 2 {
                    let last = line.points.count - 1
                    line.points[0] = attached(line.points[0], to: curved)
                    line.points[last] = attached(line.points[last], to: curved)
                }
                scene.elements[index] = .polyline(line)
                guard hasLabels else { continue }
                if edge.label?.isEmpty == false { paths.append(line.points) }
                for (a, b) in zip(line.points, line.points.dropFirst()) {
                    let segment = CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
                                         width: abs(b.x - a.x), height: abs(b.y - a.y))
                    occupied.append(segment.insetBy(dx: -2.5, dy: -2.5))
                }
                if edge.hasArrow, let tip = line.points.last { occupied.append(CGRect(origin: tip, size: .zero).insetBy(dx: -11, dy: -11)) }
                if edge.backArrow, let tip = line.points.first { occupied.append(CGRect(origin: tip, size: .zero).insetBy(dx: -11, dy: -11)) }
            }
        }
        // Multi-line labels have separate backing shapes and text runs.
        guard !labels.isEmpty, labels.count == paths.count else { return scene }
        occupied += layout.nodes.map(\.frame)
        occupied += layout.containers.map(\.frame)
        let canvas = CGRect(origin: .zero, size: layout.size)
        let first = occupied.count
        occupied += labels.map { $0.1.bounds.insetBy(dx: -3, dy: -3) }
        // Reserve future labels at their original positions and earlier ones at their new positions.
        for (i, path) in paths.enumerated() {
            let slot = first + i
            var box = occupied[slot]
            // A shared final leg cannot identify the incoming branch. Try its
            // own segment, with the same clearance checks as all other labels.
            if path.count == 3, paths.indices.contains(where: { $0 != i && paths[$0].last == path.last }) {
                box = box.offsetBy(dx: (path[0].x + path[1].x) / 2 - box.midX,
                                   dy: (path[0].y + path[1].y) / 2 - box.midY)
            }
            guard let offset = labelOffset(box, on: path, in: canvas) else { continue }
            for sign: CGFloat in [1, -1] {
                let candidate = box.offsetBy(dx: sign * offset.x, dy: sign * offset.y)
                guard canvas.contains(candidate),
                      !occupied.indices.contains(where: { $0 != slot && candidate.intersects(occupied[$0]) }) else { continue }
                let (index, text) = labels[i]
                var moved = text
                moved.center = CGPoint(x: candidate.midX, y: candidate.midY)
                moved.backing = nil
                scene.elements[index] = .text(moved)
                occupied[slot] = candidate
                break
            }
        }
        return scene
    }

    /// A long straight run may belong to a bent edge. Try the outside first.
    private static func labelOffset(_ box: CGRect, on path: [CGPoint], in canvas: CGRect) -> CGPoint? {
        for (a, b) in zip(path, path.dropFirst()) {
            if a.x == b.x, abs(a.x - box.midX) < 0.001, box.minY > min(a.y, b.y), box.maxY < max(a.y, b.y) {
                return CGPoint(x: (box.width / 2 + 3) * (a.x < canvas.midX ? -1 : 1), y: 0)
            }
            if a.y == b.y, abs(a.y - box.midY) < 0.001, box.minX > min(a.x, b.x), box.maxX < max(a.x, b.x) {
                return CGPoint(x: 0, y: (box.height / 2 + 3) * (a.y <= canvas.midY ? -1 : 1))
            }
        }
        return nil
    }

    // MermaidKit puts these ports on the bounding box. Move only the end
    // of the shaft inward, along its own axis, to the curve actually drawn.
    private static func attached(_ p: CGPoint, to nodes: [FlowchartLayout.PlacedNode]) -> CGPoint {
        for node in nodes {
            let f = node.frame
            guard f.insetBy(dx: -0.001, dy: -0.001).contains(p) else { continue }
            let dx = p.x - f.midX, dy = p.y - f.midY
            let side = abs(abs(dx) - f.width / 2) < 0.001
            guard side || abs(abs(dy) - f.height / 2) < 0.001 else { continue }
            let inset: CGFloat
            if node.shape == .cylinder {
                guard !side else { continue }
                // The cylinder caps are quadratic Beziers.
                let t = 2 * dx / f.width
                inset = min(f.height * 0.14, 7) * t * t
            } else {
                let r = min(f.width, f.height) / 2
                let d = max(0, r + (side ? abs(dy) - f.height / 2 : abs(dx) - f.width / 2))
                inset = r - sqrt(max(0, r * r - d * d))
            }
            let shift = (side ? dx : dy) > 0 ? -inset : inset
            return side ? CGPoint(x: p.x + shift, y: p.y) : CGPoint(x: p.x, y: p.y + shift)
        }
        return p
    }

    /// Project a shallow step back onto the node outline. Keep true elbows,
    /// detours, and loops, and prefer leaving the arrowhead in place.
    static func route(_ points: [CGPoint], nodes: [FlowchartLayout.PlacedNode]) -> [CGPoint] {
        guard points.count == 4 else { return points }
        let vertical = points[0].x == points[1].x
        func axes(_ p: CGPoint) -> CGPoint { vertical ? p : CGPoint(x: p.y, y: p.x) }
        let a = axes(points[0]), b = axes(points[1]), c = axes(points[2]), d = axes(points[3])
        let step = abs(d.x - a.x)
        guard a.x == b.x, b.y == c.y, c.x == d.x, (b.y - a.y) * (d.y - c.y) > 0,
              step <= 12, step * 2 < min(abs(b.y - a.y), abs(d.y - c.y)) else { return points }

        func slide(_ p: CGPoint, toward q: CGPoint) -> CGPoint? {
            let x = q.x
            var port: CGPoint?
            for node in nodes {
                let lo = axes(node.frame.origin)
                let hi = axes(CGPoint(x: node.frame.maxX, y: node.frame.maxY))
                if node.shape == .diamond, abs(p.y - (hi.y + lo.y) / 2) < 0.001,
                   min(abs(p.x - lo.x), abs(p.x - hi.x)) < 0.001, x > lo.x, x < hi.x,
                   step < (hi.x - lo.x) / 2 {
                    let rise = step * (hi.y - lo.y) / (hi.x - lo.x)
                    port = CGPoint(x: x, y: p.y + (q.y > p.y ? rise : -rise))
                    continue
                }
                // Do not erase a detour around a third node.
                if x > lo.x && x < hi.x && min(a.y, d.y) < hi.y - 0.001 && max(a.y, d.y) > lo.y + 0.001 {
                    return nil
                }
                let inset: CGFloat
                switch node.shape {
                case .rectangle, .subroutine: inset = 5
                case .rounded: inset = 9
                default: continue
                }
                if (abs(p.y - lo.y) < 0.001 || abs(p.y - hi.y) < 0.001),
                   min(p.x, x) >= lo.x + inset, max(p.x, x) <= hi.x - inset { port = CGPoint(x: x, y: p.y) }
            }
            return port.map(axes)
        }
        if let start = slide(a, toward: d) { return [start, points[3]] }
        if let end = slide(d, toward: a) { return [points[0], end] }
        return points
    }

    private static func draw(_ line: RenderScene.Polyline, in context: CGContext) {
        let p = line.points
        guard p.count >= 2 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        let color = line.stroke.color.cg
        context.setStrokeColor(color)
        context.setFillColor(color)
        context.setLineWidth(line.stroke.width)
        if line.stroke.dashed { context.setLineDash(phase: 0, lengths: [4, 3]) }
        func arrow(_ tip: CGPoint, from start: CGPoint) -> CGPoint {
            let length = distance(tip, start)
            guard length > 0 else { return tip }
            let scale = min(8, length / 2) / length
            let x = (start.x - tip.x) * scale, y = (start.y - tip.y) * scale
            context.move(to: tip)
            context.addLine(to: CGPoint(x: tip.x + x - y * 0.43, y: tip.y + y + x * 0.43))
            context.addLine(to: CGPoint(x: tip.x + x + y * 0.43, y: tip.y + y - x * 0.43))
            context.closePath()
            context.fillPath()
            // Overlap the base without letting the shaft blunt the point.
            return CGPoint(x: tip.x + 0.6 * x, y: tip.y + 0.6 * y)
        }
        let last = p.count - 1
        let start = line.startArrow ? arrow(p[0], from: p[1]) : p[0]
        let end = line.endArrow ? arrow(p[last], from: p[last - 1]) : p[last]
        context.move(to: start)
        for i in 1..<last {
            let r = min(5, distance(p[i - 1], p[i]) / 2, distance(p[i], p[i + 1]) / 2)
            context.addArc(tangent1End: p[i], tangent2End: p[i + 1], radius: r)
        }
        context.addLine(to: end)
        context.strokePath()
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(b.x - a.x, b.y - a.y) }

    private static func draw(_ shape: RenderScene.Shape, in context: CGContext) {
        context.beginPath()
        switch shape.path {
        case .roundedRect(let rect, let r):
            context.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
        case .ellipse(let rect): context.addEllipse(in: rect)
        case .polygon(let points):
            context.addLines(between: points)
            context.closePath()
        case .path(let commands):
            for command in commands {
                switch command {
                case .move(let p): context.move(to: p)
                case .line(let p): context.addLine(to: p)
                case .quad(let p, let control): context.addQuadCurve(to: p, control: control)
                case .close: context.closePath()
                }
            }
        }
        if let fill = shape.fill { context.setFillColor(fill.cg) }
        if let stroke = shape.stroke {
            context.setStrokeColor(stroke.color.cg)
            context.setLineWidth(stroke.width)
            context.drawPath(using: shape.fill == nil ? .stroke : .fillStroke)
        } else { context.fillPath() }
    }

    private static func draw(_ text: RenderScene.Text, in context: CGContext) {
        if text.rotation != 0 {
            context.saveGState()
            context.translateBy(x: text.center.x, y: text.center.y)
            context.rotate(by: text.rotation)
            context.translateBy(x: -text.center.x, y: -text.center.y)
        }
        let weight: NSFont.Weight = switch text.weight {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text.string, attributes: [
            .font: NSFont.systemFont(ofSize: text.fontSize, weight: weight),
            kCTForegroundColorAttributeName as NSAttributedString.Key: text.color.cg
        ]))
        var up: CGFloat = 0, down: CGFloat = 0
        let w = CTLineGetTypographicBounds(line, &up, &down, nil)
        let rect = CGRect(x: text.center.x - w / 2, y: text.center.y - (up + down) / 2, width: w, height: up + down)
        if let backing = text.backing {
            context.setFillColor(backing.cg)
            context.fill(rect.insetBy(dx: -3, dy: -3))
        }
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: rect.minX, y: rect.minY + up)
        CTLineDraw(line, context)
        if text.rotation != 0 { context.restoreGState() }
    }
}

private extension RenderScene.Text {
    var bounds: CGRect {
        let size = MermaidRenderer.textMeasurer(string, fontSize)
        let w = rotation == 0 ? size.width : size.height
        let h = rotation == 0 ? size.height : size.width
        return CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
    }
}

private extension DiagramColor {
    var cg: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
}
