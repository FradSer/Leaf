import AppKit
import PDFKit
import Testing
@testable import Leaf

@MainActor private func waitForPage(in pane: DiagramPreview, replacing previous: MermaidPage? = nil) async throws -> MermaidPage {
    for _ in 0..<300 {
        let views = pane.subviews.flatMap(\.subviews).compactMap { $0 as? NSScrollView }
        if let page = views.first?.documentView as? MermaidPage, page !== previous {
            pane.window?.contentView?.layoutSubtreeIfNeeded()
            return page
        }
        try await Task.sleep(for: .milliseconds(5))
    }
    throw CocoaError(.fileReadUnknown)
}

@Test @MainActor func diagramRefreshAfterUnmark() async throws {
    let source = "```mermaid\nflowchart LR\nA[Start] --> B[Done]\n```"
    let (window, editor) = try openEditor("md", source)
    defer { editor.cancelPreview(); window.close() }
    editor.toggleDiagrams(nil)
    let pane = try #require((window.contentView as? NSSplitView)?.arrangedSubviews.last as? DiagramPreview)
    let page = try await waitForPage(in: pane)
    let range = (source as NSString).range(of: "Start")
    editor.setMarkedText("确认", selectedRange: NSRange(location: 2, length: 0), replacementRange: range)
    try #require(editor.hasMarkedText())
    // Let the edit debounce expire before a composition is committed without a replacement.
    try await Task.sleep(for: .milliseconds(300))
    editor.unmarkText()
    #expect(!editor.hasMarkedText())
    let updated = try await waitForPage(in: pane, replacing: page)
    #expect(pane.kind(at: range.location) == .mermaid)
    updated.selectAll(nil)
    #expect(updated.selection?.string?.contains("确认") == true)
}

@Test(arguments: [10, 64], ["LR", "TD"])
@MainActor func diagramKeepsZoomWhileEditing(nodes: Int, direction: String) async throws {
    let horizontal = direction == "LR"
    let source = "flowchart \(direction)\nA[Start] --> " + (0..<nodes).map { "N\($0)" }.joined(separator: " --> ")
    let (window, editor) = try openEditor("mmd", source)
    defer { editor.cancelPreview(); window.close() }
    editor.toggleDiagrams(nil)
    let pane = try #require((window.contentView as? NSSplitView)?.arrangedSubviews.last as? DiagramPreview)
    let page = try await waitForPage(in: pane)
    let scroll = try #require(page.enclosingScrollView)
    scroll.magnification = 1.5 / page.scale
    let clip = scroll.contentView
    let top = page.frame.height - clip.bounds.height - 120 * page.scale
    clip.scroll(to: horizontal ? NSPoint(x: 120 * page.scale, y: 0) : NSPoint(x: 0, y: top))
    func offset(_ page: MermaidPage) -> CGFloat {
        (horizontal ? clip.bounds.minX : page.frame.height - clip.bounds.maxY) / page.scale
    }
    let origin = offset(page)
    try #require(abs(origin - 120) < 1)
    editor.insertText(horizontal ? "A[New observation start]" : "X --> A[Start]",
                      replacementRange: (source as NSString).range(of: "A[Start]"))
    let updated = try await waitForPage(in: pane, replacing: page)
    let size = horizontal ? \NSRect.width : \NSRect.height
    try #require(updated.frame[keyPath: size] / updated.scale > page.frame[keyPath: size] / page.scale)
    #expect(abs(scroll.magnification * updated.scale - 1.5) < 0.01)
    #expect(abs(offset(updated) - origin) < 1)
    let buttons = pane.subviews.flatMap(\.subviews).compactMap { $0 as? NSButton }
    #expect(buttons.contains { $0.title == "150%" && !$0.isHidden })
    #expect(window.firstResponder === editor)
}

@Test @MainActor func diagramKeepsChosenOverviewWhenRecolored() async throws {
    let source = "flowchart LR\n" + (0..<64).map { "N\($0) --> N\($0 + 1)" }.joined(separator: "\n")
    let (window, editor) = try openEditor("mmd", source)
    defer { editor.cancelPreview(); window.close() }
    editor.toggleDiagrams(nil)
    let pane = try #require((window.contentView as? NSSplitView)?.arrangedSubviews.last as? DiagramPreview)
    let page = try await waitForPage(in: pane)
    let scroll = try #require(page.enclosingScrollView)
    try #require(page.scale < 1)
    pane.scale(by: 0)
    let fit = scroll.magnification
    try #require(abs(fit * page.frame.width - scroll.contentSize.width) < 1)
    editor.setPreviewTheme(Ink.dusk)
    let updated = try await waitForPage(in: pane, replacing: page)
    #expect(abs(scroll.magnification * updated.frame.width - scroll.contentSize.width) < 1)
}

@Test @MainActor func diagramNavigationSeparatesSameSizeCharts() async throws {
    let first = "```mermaid\nflowchart LR\nA --> B --> C --> D --> E --> F --> G --> H\n```"
    let source = first + "\n\n" + first.replacingOccurrences(of: " LR", with: " RL")
    let (window, editor) = try openEditor("md", source)
    defer { editor.cancelPreview(); window.close() }
    editor.toggleDiagrams(nil)
    let pane = try #require((window.contentView as? NSSplitView)?.arrangedSubviews.last as? DiagramPreview)
    let page = try await waitForPage(in: pane)
    let scroll = try #require(page.enclosingScrollView)
    let fit = scroll.magnification
    scroll.magnification = 2
    pane.navigate(by: 1)
    let next = try await waitForPage(in: pane, replacing: page)
    #expect(next.frame.size == page.frame.size)
    #expect(editor.selectedRange().location == first.utf16.count + 2)
    #expect(abs(scroll.magnification - fit) < 0.01)
}
