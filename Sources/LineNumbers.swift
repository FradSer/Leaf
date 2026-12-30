import AppKit

// TextKit 2 draws text in its own layers. A vertical ruler stays grounded
// in the scroll view and does not move when a long line scrolls horizontally.
final class LineNumbers: NSRulerView {
    private var normal = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    private var active = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
    private var digit = NSSize.zero, boldDigit = NSSize.zero

    func configure(font: MonoFont, size: CGFloat, digits: Int) {
        normal = font == .system ? .monospacedDigitSystemFont(ofSize: size, weight: .regular) : font.font(size: size)
        active = font == .system ? .monospacedDigitSystemFont(ofSize: size, weight: .semibold) : font.font(size: size, weight: .semibold)
        digit = ("0" as NSString).size(withAttributes: [.font: normal])
        boldDigit = ("0" as NSString).size(withAttributes: [.font: active])
        let width = max(digit.width, boldDigit.width)
        ruleThickness = max(49, 19 + ceil(CGFloat(digits) * width))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let editor = clientView as? LeafEditor else { return }
        let ink = editor.ink.colors
        ink[0].setFill()
        dirtyRect.intersection(bounds).fill()
        guard let layout = editor.textLayoutManager,
              let content = layout.textContentManager,
              let viewport = layout.textViewportLayoutController.viewportRange else { return }
        let origin = convert(editor.textContainerOrigin, from: editor)
        let top = convert(editor.visibleRect, from: editor).minY
        var firstVisible = true
        let caret = editor.lines.line(at: editor.selectedRange().location)
        let regular: [NSAttributedString.Key: Any] = [.font: normal, .foregroundColor: ink[7]]
        let accent: [NSAttributedString.Key: Any] = [.font: active, .foregroundColor: ink[3]]
        // The digit advance is constant within each weight.
        func drawNumber(_ number: Int, _ midY: CGFloat) {
            let label = String(number + 1) as NSString
            let selected = number == caret
            let extent = selected ? boldDigit : digit
            let point = NSPoint(x: bounds.maxX - 6 - CGFloat(label.length) * extent.width, y: midY - extent.height / 2)
            label.draw(at: point, withAttributes: selected ? accent : regular)
        }

        _ = layout.enumerateTextLayoutFragments(from: viewport.location, options: [.ensuresExtraLineFragment]) { fragment in
            // Newly estimated frames can be zero during scrolling. Stop at
            // the text boundary even if their geometry never crosses the clip.
            guard fragment.rangeInElement.location.compare(viewport.endLocation) == .orderedAscending ||
                  editor.lines.length == 0 else { return false }
            let rect = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
            if rect.minY > dirtyRect.maxY { return false }
            guard rect.maxY >= top, let first = fragment.textLineFragments.first else { return true }
            let offset = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            guard offset >= 0, offset <= editor.lines.length else { return false }
            let n = editor.lines.line(at: offset)
            // A single wrapped source line can fill thousands of screens.
            // Keep its number beside the first row visible in the viewport.
            if firstVisible, editor.wraps, editor.lines.lineLength(at: offset) > LeafStorage.threshold {
                if let row = fragment.textLineFragments.first(where: {
                    $0.characterRange.length > 0 && rect.minY + $0.typographicBounds.midY >= top + digit.height / 2
                }) {
                    drawNumber(n, rect.minY + row.typographicBounds.midY)
                    firstVisible = false
                }
            } else if editor.lines.start(n) == offset {
                drawNumber(n, rect.minY + first.typographicBounds.midY)
                firstVisible = false
            }
            if let extra = fragment.textLineFragments.last, extra !== first, extra.characterRange.length == 0,
               n + 2 == editor.lines.count {
                drawNumber(n + 1, rect.minY + extra.typographicBounds.midY)
            }
            return true
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let editor = clientView as? LeafEditor,
              let layout = editor.textLayoutManager, let content = layout.textContentManager else { return }
        let p = editor.convert(event.locationInWindow, from: nil)
        let point = NSPoint(x: 1, y: p.y - editor.textContainerOrigin.y)
        guard let fragment = layout.textLayoutFragment(for: point) else { return }
        if let extra = fragment.textLineFragments.last, extra.characterRange.length == 0,
           point.y >= fragment.layoutFragmentFrame.minY + extra.typographicBounds.minY {
            editor.moveToOffset(editor.lines.length)
            return
        }
        let offset = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        let n = editor.lines.line(at: offset)
        let start = editor.lines.start(n)
        let end = n + 1 < editor.lines.count ? editor.lines.start(n + 1) : editor.lines.length
        window?.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: start, length: end - start))
    }
}
