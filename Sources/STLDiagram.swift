import AppKit
import MetalKit
import simd

/// ASCII STL only. Keep the text in the editor and normalize a copy for display.
struct STLDiagram: Sendable {
    private let vertices: [SIMD3<Float>]
    private let renderer: STLRenderer?

    init(_ source: String) throws {
        var remaining = source[...]
        var line = 0
        func invalid(_ detail: String) -> NSError {
            let prefix = line == 0 ? "STL" : String(localized: "STL line \(line)")
            return NSError(domain: "Leaf.STL", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(prefix) · \(detail)"])
        }
        guard source.utf8.count <= 8 * 1024 * 1024 else { throw invalid(String(localized: "The model exceeds 8 MiB.")) }
        if remaining.first == "\u{feff}" { remaining.removeFirst() }
        let lineLimit = 4096
        func next() throws -> [Substring] {
            while !remaining.isEmpty {
                line += 1
                // Bound the ASCII scan, keeping Character's Unicode and CRLF handling.
                let bytes = remaining.utf8
                let boundary = bytes.prefix(lineLimit + 1).firstIndex { $0 >= 128 || (10...13).contains($0) }
                let end: String.Index
                if let boundary, bytes[boundary] >= 128 {
                    end = remaining.firstIndex(where: \.isNewline) ?? remaining.endIndex
                } else {
                    end = boundary ?? remaining.endIndex
                }
                let row = remaining[..<end]
                guard row.utf8.count <= lineLimit else {
                    throw invalid(String(localized: "The line exceeds \(lineLimit) bytes."))
                }
                if line.isMultiple(of: 1024) || row.utf8.count > 1024 { try Task.checkCancellation() }
                remaining = remaining[end...].dropFirst()
                let words = row.lowercased().split(maxSplits: 5, whereSeparator: \.isWhitespace)
                if !words.isEmpty { return words }
            }
            return []
        }
        func vector(_ words: [Substring], after key: [Substring]) throws -> SIMD3<Double> {
            // Keep small edges at large offsets distinct until the mesh is centered.
            guard words.count == key.count + 3, words.starts(with: key),
                  let x = Double(words[key.count]), let y = Double(words[key.count + 1]),
                  let z = Double(words[key.count + 2]),
                  Float(x).isFinite, Float(y).isFinite, Float(z).isFinite else {
                throw invalid(String(localized: "Use “\(key.joined(separator: " "))” followed by three finite numbers."))
            }
            return SIMD3(x, y, z)
        }
        var points: [SIMD3<Double>] = []
        var inside = false
        while true {
            let header = try next()
            guard let word = header.first else { break }
            if !inside {
                guard word == "solid" else { throw invalid(String(localized: "The model must start with solid.")) }
                inside = true
            } else if word == "endsolid" {
                inside = false
            } else {
                guard points.count < 150_000 else {
                    throw invalid(String(localized: "The model has more than 50,000 triangles."))
                }
                // Some exporters emit zero normals. Use the vertex winding for lighting.
                _ = try vector(header, after: ["facet", "normal"])
                guard try next() == ["outer", "loop"] else { throw invalid(String(localized: "Missing outer loop.")) }
                let i = points.count
                for _ in 0..<3 { points.append(try vector(next(), after: ["vertex"])) }
                // Test before scaling. Float rounding can make collinear points look valid.
                guard simd_cross(points[i + 1] - points[i], points[i + 2] - points[i]) != .zero else {
                    throw invalid(String(localized: "The triangle’s vertices overlap or lie on a single line."))
                }
                guard try next() == ["endloop"] else {
                    throw invalid(String(localized: "Add endloop after the three vertices."))
                }
                guard try next() == ["endfacet"] else { throw invalid(String(localized: "Missing endfacet.")) }
            }
        }
        guard !inside else { throw invalid(String(localized: "Missing endsolid.")) }
        guard !points.isEmpty else { throw invalid(String(localized: "The model has no triangles.")) }
        let center = points.reduce(.zero, +) / Double(points.count)
        let radius = points.reduce(0.0) { max($0, simd_distance($1, center)) }
        let mesh = points.map { SIMD3<Float>(($0 - center) / radius) }
        for i in stride(from: 0, to: mesh.count, by: 3) {
            let n = simd_cross(mesh[i + 1] - mesh[i], mesh[i + 2] - mesh[i])
            guard simd_length_squared(n).isNormal else {
                throw invalid(String(localized: "Triangle \(i / 3 + 1) is too small to display."))
            }
        }
        vertices = mesh
        // Prepare the pipeline once on the diagram worker. A GPU is optional for parsing.
        renderer = STLRenderer.shared
    }

    @MainActor func makeView(reusing previous: STLView? = nil) -> NSView? {
        guard let renderer else { return nil }
        let view = previous ?? STLView(renderer: renderer)
        return view.load(vertices, renderer: renderer) ? view : nil
    }
}

private struct STLRenderer: Sendable {
    static let shared = STLRenderer()
    let pipeline: MTLRenderPipelineState
    let depth: MTLDepthStencilState
    let queue: MTLCommandQueue
    let sampleCount: Int

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.shaders, options: nil) else { return nil }
        let config = MTLRenderPipelineDescriptor()
        config.vertexFunction = library.makeFunction(name: "project")
        config.fragmentFunction = library.makeFunction(name: "shade")
        config.colorAttachments[0].pixelFormat = .bgra8Unorm
        config.depthAttachmentPixelFormat = .depth32Float
        config.rasterSampleCount = device.supportsTextureSampleCount(4) ? 4 : 1
        let test = MTLDepthStencilDescriptor()
        test.depthCompareFunction = .less
        test.isDepthWriteEnabled = true
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: config),
              let depth = device.makeDepthStencilState(descriptor: test) else { return nil }
        self.depth = depth
        self.pipeline = pipeline
        self.queue = queue
        sampleCount = config.rasterSampleCount
    }
}

final class STLView: MTKView {
    private enum Command: CaseIterable {
        case left, right, up, down, zoomIn, zoomOut, reset

        var name: String {
            switch self {
            case .left: String(localized: "Rotate Left")
            case .right: String(localized: "Rotate Right")
            case .up: String(localized: "Rotate Up")
            case .down: String(localized: "Rotate Down")
            case .zoomIn: String(localized: "Zoom In")
            case .zoomOut: String(localized: "Zoom Out")
            case .reset: String(localized: "Reset")
            }
        }
    }

    private static let home = simd_quatf(angle: -1.05, axis: [1, 0, 0]) * simd_quatf(angle: 0.66, axis: [0, 0, 1])
    private(set) var orientation = home
    private var lastPoint = NSPoint.zero
    private(set) var zoom: Float = 1
    private var model: (MTLBuffer, STLRenderer)?

    fileprivate func load(_ vertices: [SIMD3<Float>], renderer: STLRenderer) -> Bool {
        let device = renderer.queue.device
        guard let buffer = vertices.withUnsafeBytes({ raw in
            raw.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: raw.count) }
        }) else { return false }
        model = (buffer, renderer)
        let count = vertices.count / 3
        setAccessibilityLabel(count == 1 ? String(localized: "STL model, 1 triangle")
                                         : String(localized: "STL model, \(count) triangles"))
        needsDisplay = true
        return true
    }

    fileprivate convenience init(renderer: STLRenderer) {
        self.init(frame: .zero, device: renderer.queue.device)
        depthStencilPixelFormat = .depth32Float
        sampleCount = renderer.sampleCount
        isPaused = true
        enableSetNeedsDisplay = true
        focusRingType = .exterior
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityCustomActions(Command.allCases.map { command in
            NSAccessibilityCustomAction(name: command.name) { [weak self] in
                guard let self else { return false }
                self.apply(command)
                return true
            }
        })
        updateHelp()
    }

    private var readingScroll: NSScrollView? {
        guard let scroll = enclosingScrollView, scroll.documentView is NSTextView else { return nil }
        return scroll
    }

    private func updateHelp() {
        toolTip = readingScroll == nil
            ? String(localized: "Drag or use the arrow keys to rotate. Scroll, pinch, or press +/− to zoom. Double-click or press 0 to reset.")
            : String(localized: "Drag or use the arrow keys to rotate. Option-scroll (⌥), pinch, or press +/− to zoom. Double-click or press 0 to reset.")
        setAccessibilityHelp(toolTip)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateHelp()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let size = drawableSize
        guard let (mesh, renderer) = model, size.width > 0, size.height > 0 else { return }
        if let background = (window?.backgroundColor ?? .textBackgroundColor).usingColorSpace(.sRGB) {
            clearColor = MTLClearColorMake(background.redComponent, background.greenComponent, background.blueComponent, 1)
        }
        guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let buffer = renderer.queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        let k = min(size.width, size.height) * CGFloat(zoom) * 0.87
        var rotation = simd_float3x3(orientation)
        var scale = SIMD2<Float>(Float(k / size.width), Float(k / size.height))
        encoder.setRenderPipelineState(renderer.pipeline)
        encoder.setDepthStencilState(renderer.depth)
        encoder.setVertexBuffer(mesh, offset: 0, index: 0)
        encoder.setVertexBytes(&rotation, length: MemoryLayout.size(ofValue: rotation), index: 1)
        encoder.setVertexBytes(&scale, length: MemoryLayout.size(ofValue: scale), index: 2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: mesh.length / MemoryLayout<SIMD3<Float>>.stride)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
    override var acceptsFirstResponder: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 3, dy: 3) }
    override func drawFocusRingMask() { focusRingMaskBounds.fill() }
    override func accessibilityValue() -> Any? { "\(Int((zoom * 100).rounded()))%" }

    override func keyDown(with event: NSEvent) {
        guard window?.firstResponder === self, event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else {
            return super.keyDown(with: event)
        }
        switch event.specialKey {
        case .leftArrow: apply(.left)
        case .rightArrow: apply(.right)
        case .upArrow: apply(.up)
        case .downArrow: apply(.down)
        default:
            switch event.characters {
            case "+": apply(.zoomIn)
            case "-": apply(.zoomOut)
            case "0": apply(.reset)
            default: super.keyDown(with: event)
            }
        }
    }

    private func apply(_ command: Command) {
        let step: Float = .pi / 12
        switch command {
        case .left: rotate(-step, 0)
        case .right: rotate(step, 0)
        case .up: rotate(0, -step)
        case .down: rotate(0, step)
        case .zoomIn: magnify(by: 1.2)
        case .zoomOut: magnify(by: 1 / 1.2)
        case .reset:
            orientation = Self.home
            zoom = 1
            needsDisplay = true
        }
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        lastPoint = event.locationInWindow
        if event.clickCount == 2 { apply(.reset) }
    }
    override func mouseDragged(with event: NSEvent) {
        let point = event.locationInWindow
        rotate(Float(point.x - lastPoint.x) * 0.012, Float(lastPoint.y - point.y) * 0.012)
        lastPoint = point
    }
    private func rotate(_ horizontal: Float, _ vertical: Float) {
        let yaw = simd_quatf(angle: horizontal, axis: [0, 1, 0])
        let pitch = simd_quatf(angle: vertical, axis: [1, 0, 0])
        orientation = simd_normalize(yaw * pitch * orientation)
        needsDisplay = true
    }
    override func scrollWheel(with event: NSEvent) {
        if let scroll = readingScroll, !event.modifierFlags.contains(.option) {
            scroll.scrollWheel(with: event)
            return
        }
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.004 : 0.06)
        magnify(by: exp(min(0.22, max(-0.22, delta))))
    }
    override func magnify(with event: NSEvent) { magnify(by: 1 + event.magnification) }
    private func magnify(by factor: CGFloat) {
        zoom = min(12, max(0.15, zoom * Float(factor)))
        needsDisplay = true
    }
}

private extension STLRenderer {
    // Depth-tested, double-sided surfaces. Barycentric coordinates keep edges
    // antialiased without a second wireframe pass or a continuously running scene.
    private static let shaders = """
    #include <metal_stdlib>
    using namespace metal;
    struct Vertex { float4 position [[position]]; float3 edge; float light; };
    vertex Vertex project(uint id [[vertex_id]], device const float3 *p [[buffer(0)]],
                          constant float3x3 &r [[buffer(1)]], constant float2 &scale [[buffer(2)]]) {
        uint a = id - id % 3;
        float3 v = r * p[id];
        float3 n = normalize(r * cross(p[a+1] - p[a], p[a+2] - p[a]));
        float3 edge = 0;
        edge[id % 3] = 1;
        float light = saturate(dot(n.z < 0 ? -n : n, normalize(float3(-0.42, 0.65, 0.72))));
        return {float4(v.xy * scale, 0.5 - 0.45 * v.z, 1), edge, light};
    }
    fragment float4 shade(Vertex in [[stage_in]]) {
        float3 d = smoothstep(float3(0), 1.2 * fwidth(in.edge), in.edge);
        float3 color = mix(float3(0.13,0.32,0.61), float3(0.44,0.79,0.99), in.light);
        return float4(color * (0.55 + 0.45 * min(d.x, min(d.y,d.z))), 1);
    }
    """
}
