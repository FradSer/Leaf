import AppKit
import PDFKit
import MermaidLayout
import MermaidRender

// A document owns a preview only while its split is open. The editor never
// sends the document through a Markdown-to-HTML conversion.
final class DiagramPreview: PreviewPane {
    override var acceptsFirstResponder: Bool { true }
    private let title = NSButton(title: String(localized: "Diagram"), target: nil, action: nil)
    private let detail = NSTextField(labelWithString: "")
    private let percentage = NSButton(title: "100%", target: nil, action: nil)
    private let navigation = controls([
        ("chevron.up", String(localized: "Previous Diagram")),
        ("chevron.down", String(localized: "Next Diagram"))
    ])
    private let zoom = controls([
        ("minus", String(localized: "Zoom Out of Diagram")),
        ("arrow.up.left.and.arrow.down.right", String(localized: "Fit to Window")),
        ("plus", String(localized: "Zoom In on Diagram"))
    ])
    private let canvas = NSView()
    private var blocks: [DiagramBlock] = []
    // Use the same bounded source page as the reader above the line-index
    // threshold. Diagram ranges are local to that page.
    private var sourcePage: MarkdownPage?
    private var base: Int { sourcePage?.range.location ?? 0 }
    private var tinted = false
    private var index = 0
    private var update: Task<Void, Never>?
    private var rendering: Task<Void, Never>?
    private var displayed: (kind: DiagramKind, source: String, palette: String, offset: Int)?
    private var sizedBlock: Int?

    private static func controls(_ items: [(String, String)]) -> NSSegmentedControl {
        let images = items.map { NSImage(systemSymbolName: $0.0, accessibilityDescription: $0.1)! }
        let buttons = NSSegmentedControl(images: images, trackingMode: .momentary, target: nil, action: nil)
        buttons.controlSize = .small
        for (i, item) in items.enumerated() { buttons.setToolTip(item.1, forSegment: i) }
        return buttons
    }

    override init(editor: LeafEditor) {
        super.init(editor: editor)
        title.isBordered = false
        title.contentTintColor = .labelColor
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.target = self
        title.action = #selector(reveal)
        title.toolTip = String(localized: "Show Diagram Source")
        title.cell?.lineBreakMode = .byTruncatingTail
        detail.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        detail.lineBreakMode = .byTruncatingTail
        detail.isHidden = true
        percentage.font = detail.font
        percentage.isBordered = false
        percentage.heightAnchor.constraint(equalToConstant: 24).isActive = true
        percentage.widthAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        percentage.isHidden = true
        percentage.action = #selector(VectorDiagram.toggleActualSize)
        navigation.setAccessibilityLabel(String(localized: "Switch Diagrams"))
        zoom.setAccessibilityLabel(String(localized: "Diagram Zoom"))
        zoom.target = self
        zoom.action = #selector(scaleDiagram)
        zoom.isHidden = true
        navigation.target = self
        navigation.action = #selector(step)
        let symbol = NSImage(systemSymbolName: "xmark", accessibilityDescription: String(localized: "Close Diagram Preview"))!
        let close = NSButton(image: symbol, target: editor, action: #selector(LeafEditor.toggleDiagrams(_:)))
        close.isBordered = false
        close.contentTintColor = .labelColor
        close.widthAnchor.constraint(equalToConstant: 24).isActive = true
        close.heightAnchor.constraint(equalToConstant: 24).isActive = true
        close.toolTip = String(localized: "Close Diagram Preview (⇧⌘V)")
        let bar = NSStackView(views: [title, NSView(), detail, percentage, zoom, navigation, close])
        bar.spacing = 4
        for view in [bar, canvas] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        canvas.clipsToBounds = true
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            bar.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            bar.heightAnchor.constraint(equalToConstant: 42),
            canvas.topAnchor.constraint(equalTo: bar.bottomAnchor),
            canvas.bottomAnchor.constraint(equalTo: bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo: leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    func sourceMetricsChanged() {
        guard userFraction == nil, let displayed, displayed.kind == .mermaid,
              let page = (canvas.subviews.first as? VectorDiagram)?.documentView else { return }
        sizedBlock = nil
        sizePreview(page: page.frame.size, source: displayed.source)
    }

    // Measure short blocks once. A divider moved by mouse or accessibility wins.
    private func sizePreview(page: CGSize = .zero, source: String = "") {
        guard sizedBlock != index, userFraction == nil, let split = superview as? NSSplitView else { return }
        sizedBlock = index
        wideDiagram = nil
        if page.width > page.height, let editor, let font = editor.font, source.utf8.count <= 8192 {
            let gutter = editor.showsNumbers ? editor.enclosingScrollView?.verticalRulerView?.ruleThickness ?? 0 : 0
            var longest: CGFloat = 0
            source.enumerateLines { line, _ in
                longest = max(longest, (line as NSString).size(withAttributes: [.font: font]).width)
            }
            let code = longest + gutter + 2 * editor.textContainerInset.width + 20
            // Allow 16 points of padding on each side of the magnified page.
            wideDiagram = (code, page.width * 1.4 + 32 + split.dividerThickness)
        }
        let x = divider(in: split)
        if split.arrangedSubviews.first?.frame.width != x { split.setPosition(x, ofDividerAt: 0) }
    }

    func recolor() {
        detail.textColor = editor?.ink.colors[7]
        guard blocks.indices.contains(index), let editor else { return }
        if blocks[index].kind == .mermaid { render(sourcePage?.text ?? editor.string) }
        else { canvas.subviews.first?.needsDisplay = true }
    }
    func cancel() {
        update?.cancel()
        rendering?.cancel()
    }

    func refresh(afterEdit: Bool = false) {
        cancel()
        blocks.removeAll()
        sourcePage = nil
        update = Task { [weak self] in
            if afterEdit { try? await Task.sleep(for: .milliseconds(180)) }
            guard !Task.isCancelled, let self, let editor, !editor.hasMarkedText() else { return }
            if editor.lines.isLarge {
                guard editor.mode.style == "md", let storage = editor.textStorage else {
                    showMessage(String(localized: "Diagram preview is paused because this file is too large."))
                    return
                }
                sourcePage = MarkdownPage(storage.mutableString, near: editor.selectedRange().location)
            }
            let text = sourcePage?.text ?? editor.string
            let result = await DiagramBlock.scan(text, mode: editor.mode)
            guard !Task.isCancelled else { return }
            blocks = result
            if editor.mode.style == "md" && sourcePage == nil {
                if tinted || !result.isEmpty { editor.invalidateTint() }
                tinted = !result.isEmpty
            }
            guard !blocks.isEmpty else {
                if sourcePage == nil {
                    showMessage(String(localized: "Add a code block to preview a diagram"),
                                hint: String(localized: "Use Mermaid, GeoJSON, TopoJSON, or STL."))
                } else {
                    showMessage(String(localized: "No diagrams on this page"),
                                hint: String(localized: "Move the insertion point into a diagram code block to preview it."))
                }
                return
            }
            let caret = editor.selectedRange().location - base
            index = blockIndex(at: caret) ?? 0
            render(text)
        }
    }

    private func blockIndex(at offset: Int) -> Int? {
        var lo = 0, hi = blocks.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if blocks[mid].offset <= offset { lo = mid + 1 } else { hi = mid }
        }
        return lo == 0 ? nil : lo - 1
    }

    func kind(at offset: Int) -> DiagramKind? {
        let local = offset - base
        guard let i = blockIndex(at: local), NSLocationInRange(local, blocks[i].body) else { return nil }
        return blocks[i].kind
    }

    func followCaret() {
        guard let editor else { return }
        let caret = editor.selectedRange().location
        if sourcePage?.contains(caret) == false { refresh(); return }
        guard !blocks.isEmpty else { return }
        let offset = caret - base
        if let i = blockIndex(at: offset),
           i != index, offset <= NSMaxRange(blocks[i].body) {
            index = i
            render(sourcePage?.text ?? editor.string)
        }
    }

    @objc private func reveal() {
        guard blocks.indices.contains(index) else { return }
        editor?.moveToOffset(base + blocks[index].offset, alignTop: true)
    }
    @objc private func step() {
        navigate(by: navigation.selectedSegment == 0 ? -1 : 1)
    }
    func navigate(by delta: Int) {
        guard let editor else { return }
        let next = index + delta
        guard blocks.indices.contains(next) else { return }
        index = next
        reveal()
        render(sourcePage?.text ?? editor.string)
    }

    @objc private func scaleDiagram() {
        scale(by: zoom.selectedSegment - 1)
    }
    nonisolated static func maximumZoom(for page: NSSize) -> CGFloat {
        max(page.width, page.height) >= 4000 ? 128 : 16
    }

    override func scaleText(_ sender: NSMenuItem) {
        if displayedKind == .mermaid { scale(by: sender.tag) }
        else { super.scaleText(sender) }
    }

    func scale(by direction: Int) {
        guard let pdf = canvas.subviews.first as? VectorDiagram else { return }
        let step: CGFloat = pdf.maxMagnification > 16 ? 1.4 : 1.1
        switch direction {
        case -1: pdf.magnification = max(pdf.minMagnification, pdf.magnification / step)
        case 0: pdf.fit()
        default: pdf.magnification = min(pdf.maxMagnification, pdf.magnification * step)
        }
    }
    var displayedKind: DiagramKind? { displayed?.kind }
    var displayedPalette: String? { displayed?.palette }

    private func render(_ text: String) {
        guard let editor, blocks.indices.contains(index) else { return }
        let block = blocks[index]
        let offset = base + block.offset
        guard NSMaxRange(block.body) <= (text as NSString).length else { return }
        title.title = block.kind.title + (blocks.count > 1 ? "  \(index + 1) / \(blocks.count)" : "")
        title.isEnabled = true
        navigation.isHidden = blocks.count <= 1
        navigation.setEnabled(index > 0, forSegment: 0)
        navigation.setEnabled(index + 1 < blocks.count, forSegment: 1)
        rendering?.cancel()
        let palette = editor.ink
        let colors = palette.colors
        detail.textColor = colors[7]
        percentage.contentTintColor = colors[7]
        let theme = palette.diagramTheme
        rendering = Task { [weak self, displayed] in
            do {
                let source = await block.extract(from: text)
                try Task.checkCancellation()
                // Keep pan, zoom and rotation when the diagram is unchanged.
                if let displayed, displayed.kind == block.kind,
                   block.kind != .mermaid || displayed.palette == palette.name,
                   displayed.source == source {
                    self?.displayed?.offset = offset
                    return
                }
                let result = try await RenderedDiagram.make(block.kind, source: source, theme: theme)
                guard let self, !Task.isCancelled else { return }
                let sameBlock = displayed?.offset == offset
                self.displayed = (block.kind, source, palette.name, offset)
                switch result {
                case .vector(let pdf, let scale):
                    guard let page = MermaidPage(data: pdf, scale: scale) else { throw CocoaError(.fileReadCorruptFile) }
                    sizePreview(page: page.frame.size, source: source)
                    let view = canvas.subviews.first as? VectorDiagram ?? VectorDiagram(frame: canvas.bounds.insetBy(dx: 16, dy: 16))
                    if view.superview == nil {
                        view.contentView = CenteredClip(frame: view.bounds)
                        view.allowsMagnification = true
                        view.minMagnification = 0.001
                        view.setAccessibilityLabel(String(localized: "Mermaid diagram"))
                        view.indicator = percentage
                        percentage.target = view
                        display(view, padding: 16)
                    }
                    view.backgroundColor = colors[0]
                    let fromReader = window?.firstResponder === self
                    let previous = view.documentView as? MermaidPage
                    let focused = previous != nil && window?.firstResponder === previous
                    if let previous, displayed?.source == source { page.restoreSelection(from: previous) }
                    view.show(page, detail: fromReader, sameBlock: sameBlock)
                    if fromReader || focused { window?.makeFirstResponder(page) }
                case .map(let map):
                    sizePreview()
                    display(map.makeView(reusing: canvas.subviews.first))
                case .model(let model):
                    sizePreview()
                    let previous = sameBlock ? canvas.subviews.first as? STLView : nil
                    guard let view = model.makeView(reusing: previous) else {
                        showMessage(String(localized: "Metal couldn’t display this STL model."))
                        return
                    }
                    detail.stringValue = String(localized: "Drag to turn · Scroll to zoom")
                    detail.toolTip = view.toolTip
                    detail.setAccessibilityLabel(String(localized: "Model Controls"))
                    display(view)
                }
            } catch {
                if !Task.isCancelled { self?.showMessage(error.localizedDescription) }
            }
        }
    }

    private func showMessage(_ message: String, hint: String? = nil) {
        displayed = nil
        zoom.isHidden = true
        percentage.isHidden = true
        detail.isHidden = true
        if blocks.isEmpty {
            title.title = String(localized: "Diagram Preview")
            title.isEnabled = false
            navigation.isHidden = true
        }
        let label = NSTextField(wrappingLabelWithString: message)
        label.textColor = .labelColor
        if let hint {
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            style.paragraphSpacing = 6
            let text = NSMutableAttributedString(string: message + "\n" + hint, attributes: [
                .font: NSFont.systemFont(ofSize: 13), .paragraphStyle: style,
                .foregroundColor: NSColor.secondaryLabelColor
            ])
            text.addAttributes([.font: NSFont.systemFont(ofSize: 15, weight: .semibold),
                                .foregroundColor: NSColor.labelColor],
                               range: NSRange(location: 0, length: message.utf16.count))
            label.attributedStringValue = text
        }
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        canvas.subviews = [label]
        NSLayoutConstraint.activate([
            label.centerYAnchor.constraint(equalTo: canvas.centerYAnchor),
            label.centerXAnchor.constraint(equalTo: canvas.centerXAnchor),
            label.widthAnchor.constraint(equalTo: canvas.widthAnchor, constant: -48)
        ])
    }

    private func display(_ view: NSView, padding: CGFloat = 0) {
        zoom.isHidden = !(view is VectorDiagram)
        percentage.isHidden = zoom.isHidden
        detail.isHidden = displayed?.kind != .stl
        if view.superview === canvas { return }
        view.frame = canvas.bounds.insetBy(dx: padding, dy: padding)
        view.autoresizingMask = [.width, .height]
        canvas.subviews = [view]
    }
}

private extension DiagramBlock {
    @concurrent func extract(from text: String) async -> String {
        Task.isCancelled ? "" : source(in: text)
    }

    @concurrent static func scan(_ text: String, mode: Mode) async -> [DiagramBlock] {
        find(in: text, mode: mode)
    }
}

enum RenderedDiagram: Sendable {
    case vector(Data, scale: CGFloat), map(MapDiagram), model(STLDiagram)

    @concurrent static func make(_ kind: DiagramKind, source: String, theme: DiagramTheme) async throws -> Self {
        try Task.checkCancellation()
        switch kind {
        case .mermaid:
            guard source.utf8.count <= 128 * 1024 else {
                let message = String(localized: "This Mermaid diagram exceeds 128 KiB.")
                throw NSError(domain: "Leaf", code: 26, userInfo: [NSLocalizedDescriptionKey: message])
            }
            guard let pdf = FlowchartPDF.page(source, theme: theme) else {
                let issue = MermaidParser.diagnose(source).first
                let message: String
                if source.count > MermaidParser.maxTextSize {
                    message = String(localized: "Mermaid diagrams can contain up to \(MermaidParser.maxTextSize) characters.")
                } else if issue?.message.contains("MermaidParser.maxEdges") == true {
                    message = String(localized: "Mermaid flowcharts can have up to \(MermaidParser.maxEdges) edges.")
                } else if let line = issue?.line {
                    message = String(localized: "Mermaid line \(line) · Check the diagram type and syntax.")
                } else {
                    message = String(localized: "Leaf couldn’t draw this Mermaid diagram. Check the diagram type and syntax.")
                }
                throw NSError(domain: "Leaf", code: 27, userInfo: [NSLocalizedDescriptionKey: message])
            }
            return .vector(pdf.data, scale: pdf.scale)
        case .geojson, .topojson: return .map(try MapDiagram(source, topoJSON: kind == .topojson))
        case .stl: return .model(try STLDiagram(source))
        }
    }
}

private final class CenteredClip: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let frame = documentView?.frame else { return rect }
        if frame.width < rect.width { rect.origin.x = frame.midX - rect.width / 2 }
        if frame.height < rect.height { rect.origin.y = frame.midY - rect.height / 2 }
        return rect
    }
}

private final class VectorDiagram: NSScrollView {
    private var fitted: CGFloat = 1
    weak var indicator: NSButton?
    private var shownPercent = -1
    private var atTarget: Bool { shownPercent == 100 || (shownPercent < 100 && magnification == maxMagnification) }

    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        guard let indicator else { return }
        let percent = Int((magnification * ((documentView as? MermaidPage)?.scale ?? 1) * 100).rounded())
        if percent != shownPercent {
            shownPercent = percent
            indicator.title = percent == 0 ? "<1%" : "\(percent)%"
            let action = atTarget ? String(localized: "Fit to Window (⌘0)")
                                  : String(localized: "Actual Diagram Size (100%)")
            indicator.toolTip = action
            indicator.setAccessibilityLabel(String(localized: "\(action), currently \(indicator.title)"))
        }
    }

    @objc func toggleActualSize() {
        guard let page = documentView as? MermaidPage else { return }
        if atTarget { fit() }
        else { magnification = min(maxMagnification, 1 / page.scale) }
        // Route subsequent zoom commands to the diagram without interrupting composition.
        if let window, window.firstResponder !== indicator,
           (window.firstResponder as? NSTextView)?.hasMarkedText() != true {
            window.makeFirstResponder(page)
        }
    }

    func show(_ page: MermaidPage, detail: Bool, sameBlock: Bool) {
        let previous = documentView as? MermaidPage
        let visible = contentView.bounds
        let zoom = magnification
        let wasFitted = following
        documentView = page
        maxMagnification = DiagramPreview.maximumZoom(for: page.frame.size)
        fit()
        // Keep the same diagram coordinates at the upper left as a label
        // changes the page size or the PDF reduction factor.
        if sameBlock, let previous {
            if !wasFitted {
                let ratio = page.scale / previous.scale
                magnification = min(maxMagnification, max(minMagnification, zoom / ratio))
                let top = max(0, previous.frame.height - visible.maxY) * ratio
                contentView.scroll(to: NSPoint(x: max(0, visible.minX) * ratio,
                                              y: page.frame.height - top - contentView.bounds.height))
            }
            return
        }
        // The full overview of a long graph can be a subpixel line.
        // Start at its upper left with readable labels. Fit stays available.
        if (detail && fitted * page.scale < 1) || (page.scale < 1 && fitted * page.scale < 0.5) {
            magnification = min(maxMagnification, (detail ? 1 : 0.9) / page.scale)
            contentView.scroll(to: NSPoint(x: 0, y: page.frame.height - contentView.bounds.height))
            reflectScrolledClipView(contentView)
        }
    }

    private var following: Bool { abs(fitted - magnification) < 0.01 * fitted }

    func fit() {
        guard let documentView, !bounds.isEmpty, !documentView.frame.isEmpty else { return }
        magnify(toFit: documentView.frame)
        fitted = magnification
    }

    override func setFrameSize(_ newSize: NSSize) {
        let follow = newSize != frame.size && following
        super.setFrameSize(newSize)
        if follow { fit() }
    }
}

// A generated chart is a single vector page with a known text layer.
// Draw it directly so opening it does not launch PDFView's OCR work.
final class MermaidPage: NSView, NSMenuItemValidation {
    private let document: PDFDocument
    private let page: PDFPage
    let scale: CGFloat
    private var anchor = NSPoint.zero
    private(set) var selection: PDFSelection? { didSet { needsDisplay = true } }

    init?(data: Data, scale: CGFloat = 1) {
        guard let document = PDFDocument(data: data), let page = document.page(at: 0) else { return nil }
        self.document = document
        self.page = page
        self.scale = scale
        // FlowchartPDF keeps a six-point print margin outside its transform.
        // Keep six *diagram* points at the edges when panning a reduced page.
        let trim = 6 * (1 - scale)
        let content = page.bounds(for: .mediaBox).insetBy(dx: trim, dy: trim)
        super.init(frame: CGRect(origin: .zero, size: content.size))
        setBoundsOrigin(content.origin)
        setAccessibilityLabel(String(localized: "Mermaid diagram"))
    }
    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        return super.becomeFirstResponder()
    }
    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return super.resignFirstResponder()
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action != #selector(copy(_:)) || selection?.string?.isEmpty == false
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        page.draw(with: .mediaBox, to: context)
        context.restoreGState()
        selection?.draw(for: page, with: .mediaBox, active: window?.firstResponder === self)
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        anchor = convert(event.locationInWindow, from: nil)
        selection = event.clickCount > 1 ? page.selectionForWord(at: anchor) : nil
    }
    override func mouseDragged(with event: NSEvent) {
        autoscroll(with: event)
        selection = page.selection(from: anchor, to: convert(event.locationInWindow, from: nil))
    }
    override func selectAll(_ sender: Any?) {
        selection = page.selection(for: NSRange(location: 0, length: page.numberOfCharacters))
    }
    // A PDFSelection belongs to its document. Recreate its ranges on a recolored page.
    func restoreSelection(from previous: MermaidPage) {
        guard let old = previous.selection else { return }
        let restored = PDFSelection(document: document)
        for i in 0..<old.numberOfTextRanges(on: previous.page) {
            let range = old.range(at: i, on: previous.page)
            guard NSMaxRange(range) <= page.numberOfCharacters,
                  let part = page.selection(for: range) else { return }
            restored.add(part)
        }
        if old.string == restored.string { selection = restored }
    }
    @objc func copy(_ sender: Any?) {
        guard let text = selection?.string else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
