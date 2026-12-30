import AppKit

class PreviewPane: NSView, NSSplitViewDelegate, NSMenuItemValidation {
    private(set) weak var editor: LeafEditor?

    init(editor: LeafEditor) {
        self.editor = editor
        super.init(frame: NSRect(x: 0, y: 0, width: 460, height: 600))
    }
    required init?(coder: NSCoder) { nil }

    // Keep document commands in the responder chain when a preview has focus.
    @objc func toggleReading(_ sender: Any?) { editor?.toggleReading(sender) }
    @objc func toggleMarkdown(_ sender: Any?) { editor?.toggleMarkdown(sender) }
    @objc func toggleDiagrams(_ sender: Any?) { editor?.toggleDiagrams(sender) }
    @objc func toggleFocusView(_ sender: Any?) { editor?.toggleFocusView(sender) }
    @objc func scaleText(_ sender: NSMenuItem) { editor?.scaleText(sender) }
    @objc func toggleWrap(_ sender: Any?) { editor?.toggleWrap(sender) }
    @objc func toggleNumbers(_ sender: Any?) { editor?.toggleNumbers(sender) }
    @objc func jumpToLine(_ sender: Any?) { editor?.jumpToLine(sender) }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if editor?.markdownPreview?.split == false {
            switch item.action {
            case #selector(toggleWrap(_:)), #selector(toggleNumbers(_:)), #selector(jumpToLine(_:)): return false
            default: break
            }
        }
        return editor?.validateMenuItem(item) ?? false
    }
    override func cancelOperation(_ sender: Any?) { editor?.dismissPreview() }

    private static let minimumWidth: CGFloat = 350
    private(set) var userFraction: CGFloat?
    var wideDiagram: (code: CGFloat, graphic: CGFloat)?

    func startSplit(in split: NSSplitView, userFraction: CGFloat?) {
        self.userFraction = userFraction
        // Let the resize delegate set the first width. Calling setPosition
        // here forces TextKit to lay out an intermediate viewport.
        split.delegate = self
    }

    func divider(in split: NSSplitView) -> CGFloat {
        let width = split.bounds.width
        var position = width * 0.52
        if let userFraction {
            position = width * userFraction
        } else if let wideDiagram {
            position = min(position, max(width * 0.32, wideDiagram.code, width - wideDiagram.graphic))
        }
        return max(Self.minimumWidth, min(position.rounded(), width - split.dividerThickness - Self.minimumWidth))
    }

    func splitView(_ split: NSSplitView, constrainMinCoordinate minX: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        max(Self.minimumWidth, minX)
    }
    func splitView(_ split: NSSplitView, constrainMaxCoordinate maxX: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        min(split.bounds.width - split.dividerThickness - Self.minimumWidth, maxX)
    }

    // The drag constraints alone don't apply when AppKit resizes the entire window.
    func splitView(_ split: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        let x = divider(in: split), start = x + split.dividerThickness
        split.arrangedSubviews.first?.frame = NSRect(x: 0, y: 0, width: x, height: split.bounds.height)
        frame = NSRect(x: start, y: 0, width: max(0, split.bounds.width - start), height: split.bounds.height)
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard let split = superview as? NSSplitView, let first = split.arrangedSubviews.first,
              split.bounds.width > 0, abs(first.frame.width - divider(in: split)) > 1 else { return }
        userFraction = first.frame.width / split.bounds.width
    }
}
