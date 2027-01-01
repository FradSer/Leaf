import AppKit
import ImageIO
import MermaidRender

extension Ink {
    var diagramTheme: DiagramTheme {
        DiagramTheme(ink: colors[1], secondaryTextColor: colors[7], tertiaryTextColor: colors[7],
                     canvas: colors[0], accent: colors[3], hairline: colors[2], prefersDark: isDark)
    }
}

/// Reserve space in the reading copy. No offscreen map or model is needed
/// to lay out a long document.
final class MarkdownMedia: NSTextAttachment {
    enum Content: Equatable, Sendable {
        case diagram(DiagramKind, String)
        case image(URL, String)
    }
    let content: Content
    let ink: Ink
    let sourceOffset: Int

    init(_ content: Content, width: CGFloat, ink: Ink, source: Int) {
        self.content = content
        self.ink = ink
        self.sourceOffset = source
        super.init(data: nil, ofType: nil)
        allowsTextAttachmentView = false
        var height = min(360, max(200, width * 0.66))
        if case let .diagram(.mermaid, text) = content {
            // Reserve room for longer diagrams without doing a second layout
            // pass or changing the scroll position when the PDF arrives.
            let rows = text.utf8.lazy.filter { $0 == 10 }.prefix(22).count
            height = max(height, min(540, width * 1.04, CGFloat(rows) * 26))
        }
        bounds = CGRect(x: 0, y: 0, width: max(1, width - 1), height: height.rounded())
    }
    required init?(coder: NSCoder) { nil }
    @MainActor weak var presented: MediaView?

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
                                   textContainer: NSTextContainer?, proposedLineFragment: CGRect,
                                   position: CGPoint) -> CGRect { bounds }

    override func image(for imageBounds: CGRect, attributes: [NSAttributedString.Key: Any],
                        location: any NSTextLocation, textContainer: NSTextContainer?) -> NSImage? { nil }

    @concurrent static func image(_ url: URL) async throws -> CGImage {
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let bytes = info.fileSize, bytes <= 32 * 1024 * 1024,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
        return image
    }
}

final class MediaView: NSView {
    private var pending: Task<Void, Never>?
    private let content: MarkdownMedia.Content
    private var palette: String
    private var source: Int
    private(set) var loaded = false

    func reuse(for media: MarkdownMedia) -> Bool {
        guard content == media.content else { return false }
        if palette != media.ink.name {
            // Only the PDF embeds its colors. Keep the map camera and model pose.
            if case .diagram(.mermaid, _) = content { return false }
            (subviews.first as? STLView)?.needsDisplay = true
            palette = media.ink.name
        }
        source = media.sourceOffset
        return true
    }

    init(frame: NSRect, media: MarkdownMedia) {
        let content = media.content
        self.content = content
        source = media.sourceOffset
        palette = media.ink.name
        super.init(frame: frame)
        let theme = media.ink.diagramTheme
        pending = Task { [weak self] in
            do {
                let view: NSView
                switch content {
                case let .diagram(kind, source):
                    let result = try await RenderedDiagram.make(kind, source: source, theme: theme)
                    guard !Task.isCancelled, let self else { return }
                    switch result {
                    case .vector(let data, let scale):
                        guard let image = NSImage(data: data) else { throw CocoaError(.fileReadCorruptFile) }
                        let button = DiagramButton(image: image, target: self, action: #selector(openDiagram))
                        button.imageScaling = .scaleProportionallyUpOrDown
                        button.isBordered = false
                        button.pdfScale = scale
                        button.toolTip = String(localized: "Zoom in Diagram Preview")
                        button.setAccessibilityLabel(String(localized: "Open Mermaid Diagram"))
                        view = button
                    case .map(let map): view = map.makeView(reusing: nil)
                    case .model(let model):
                        guard let mesh = model.makeView() else { throw CocoaError(.featureUnsupported) }
                        view = mesh
                    }
                case let .image(url, alt):
                    let picture = try await MarkdownMedia.image(url)
                    guard !Task.isCancelled else { return }
                    let image = NSImageView(image: NSImage(cgImage: picture, size: .zero))
                    image.imageScaling = .scaleProportionallyDown
                    image.setAccessibilityLabel(alt)
                    view = image
                }
                self?.show(view)
            } catch {
                guard !Task.isCancelled else { return }
                let message: String
                switch content {
                case .image(_, let alt): message = alt.isEmpty ? String(localized: "Couldn’t display image") : alt
                case .diagram: message = error.localizedDescription
                }
                let label = NSTextField(wrappingLabelWithString: message)
                label.textColor = .secondaryLabelColor
                label.alignment = .center
                self?.show(label)
            }
        }
    }
    required init?(coder: NSCoder) { nil }
    deinit { pending?.cancel() }

    private func show(_ view: NSView) {
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view)
        needsLayout = true
        loaded = true
    }

    // Large diagrams are overviews. Expose the same action as a visible
    // control in the unused margin, clear of the drawing and its labels.
    private var expand: NSButton?
    override func layout() {
        super.layout()
        guard let chart = subviews.first as? DiagramButton, let image = chart.image,
              image.size.width > 0, image.size.height > 0 else { return }
        let fit = min(bounds.width / image.size.width, bounds.height / image.size.height)
        if chart.pdfScale * fit >= 0.7 {
            expand?.isHidden = true
            chart.frame = bounds
            return
        }
        if expand == nil {
            let button = NSButton(title: String(localized: "Zoom In on Diagram"), image: NSImage(systemSymbolName: "plus.magnifyingglass",
                accessibilityDescription: nil)!, target: self, action: #selector(openDiagram))
            button.controlSize = .small
            button.bezelStyle = .glass
            button.refusesFirstResponder = true
            button.setAccessibilityElement(false)
            button.sizeToFit()
            addSubview(button)
            expand = button
        }
        guard let expand else { return }
        expand.isHidden = false
        expand.setFrameOrigin(NSPoint(x: bounds.maxX - expand.frame.width - 8, y: 6))
        let space = expand.frame.maxY + 4
        let overlaps = (bounds.width - image.size.width * fit) / 2 < expand.frame.width + 12 &&
                       (bounds.height - image.size.height * fit) / 2 < space
        chart.frame = overlaps ? bounds.divided(atDistance: space, from: .minYEdge).remainder : bounds
    }

    @objc private func openDiagram() {
        (superview as? ReadingText)?.preview?.editor?.openDiagram(at: source)
    }
}

private final class DiagramButton: NSButton {
    var pdfScale: CGFloat = 1
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .zoomIn)
    }
}
