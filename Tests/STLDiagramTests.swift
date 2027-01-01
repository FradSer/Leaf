@testable import Leaf
import AppKit
import Metal
import Testing

private let triangle = """
    solid example
      facet normal 0 0 0
        outer loop
          vertex 0 0 0
          vertex 1e-2 0 0
          vertex 0 1 0
        endloop
      endfacet
    endsolid example
    """

@Test @MainActor func stlKeyboardAndAccessibilityControls() throws {
    guard MTLCreateSystemDefaultDevice() != nil else { return }
    let (window, editor) = try openEditor("md", "")
    defer { window.close() }
    let model = try STLDiagram(triangle)
    let view = try #require(model.makeView() as? STLView)
    #expect(view.accessibilityLabel() == String(localized: "STL model, 1 triangle"))
    #expect(view.toolTip?.contains("⌥") == false)
    view.frame = NSRect(x: 0, y: 0, width: 300, height: 200)
    editor.addSubview(view)
    #expect(view.toolTip?.contains("⌥") == true)

    final class Receiver: NSResponder {
        var keys = [String]()
        override func keyDown(with event: NSEvent) { keys.append(event.characters ?? "") }
    }
    let receiver = Receiver()
    view.nextResponder = receiver
    defer { view.nextResponder = editor }
    func key(_ characters: String, _ flags: NSEvent.ModifierFlags = []) {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0) else { Issue.record("Missing key event"); return }
        view.keyDown(with: event)
    }
    let home = view.orientation.vector
    try #require(window.makeFirstResponder(editor))
    key("+")
    #expect(view.zoom == 1)
    try #require(window.makeFirstResponder(view))
    key(String(UnicodeScalar(NSRightArrowFunctionKey)!), [.function, .numericPad])
    #expect(view.orientation.vector != home)
    key("+", .shift)
    #expect(view.zoom > 1)
    key("-", .command)
    key("0", .option)
    key("a")
    #expect(receiver.keys == ["+", "-", "0", "a"])
    #expect(view.zoom > 1)
    key("-")
    #expect(abs(view.zoom - 1) < 0.001)
    key("0")
    #expect(view.orientation.vector == home && view.zoom == 1)
    #expect(view.accessibilityValue() as? String == "100%")
    let actions = try #require(view.accessibilityCustomActions())
    let rotate = try #require(actions.first { $0.name == String(localized: "Rotate Up") }?.handler)
    let reset = try #require(actions.first { $0.name == String(localized: "Reset") }?.handler)
    #expect(rotate())
    #expect(view.orientation.vector != home)
    #expect(reset())
    #expect(view.orientation.vector == home)
}

func checkSTL() throws {
    _ = try STLDiagram(triangle)
    _ = try STLDiagram("\u{feff}" + triangle.uppercased().replacingOccurrences(of: "\n", with: "\r\n") + "\n\n" + triangle)
    _ = try STLDiagram(triangle.replacingOccurrences(of: "example", with: "海湾🌿")
        .replacingOccurrences(of: "\n", with: "\u{2028}"))
    let header = "solid example".padding(toLength: 4096, withPad: " ", startingAt: 0)
    let body = String(triangle.dropFirst("solid example\n".count))
    _ = try STLDiagram(header + "\r\n" + body)
    let translated = triangle.replacingOccurrences(of: "vertex 0 ", with: "vertex 20000000 ")
        .replacingOccurrences(of: "vertex 1e-2 ", with: "vertex 20000000.01 ")
    _ = try STLDiagram(translated)
    for input in [
        "", "solid\nendsolid", "solid\n" + triangle,
        triangle.replacingOccurrences(of: "endsolid example", with: ""),
        triangle.replacingOccurrences(of: "endloop", with: "endfacet"),
        triangle.replacingOccurrences(of: "vertex 0 1 0", with: ""),
        triangle.replacingOccurrences(of: "1e-2", with: "0"),
        triangle + "\n" + triangle.replacingOccurrences(of: "1e-2 0 0", with: "1 2 3")
            .replacingOccurrences(of: "0 1 0", with: "2 4 6"),
        triangle.replacingOccurrences(of: "1e-2", with: "1e999"),
        triangle.replacingOccurrences(of: "1e-2", with: "NaN"),
        triangle.replacingOccurrences(of: "normal 0", with: "normal inf"),
        triangle.replacingOccurrences(of: "normal 0", with: "normal 1e50"),
        header + " \n" + body
    ] {
        do {
            _ = try STLDiagram(input)
            throw NSError(domain: "Leaf.Tests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid STL accepted"])
        } catch let error as NSError where error.domain == "Leaf.STL" {
            continue
        }
    }
}

@Test @MainActor func stlEditingModelKeepsViewpoint() async throws {
    guard MTLCreateSystemDefaultDevice() != nil else { return }
    let (window, editor) = try openEditor("stl", triangle)
    defer { editor.cancelPreview(); window.close() }
    editor.toggleDiagrams(nil)
    let pane = try #require((window.contentView as? NSSplitView)?.arrangedSubviews.last as? DiagramPreview)
    func current() -> STLView? {
        pane.subviews.flatMap(\.subviews).compactMap { $0 as? STLView }.first
    }
    for _ in 0..<300 where current() == nil { try await Task.sleep(for: .milliseconds(5)) }
    let view = try #require(current())
    let actions = try #require(view.accessibilityCustomActions())
    let rotate = try #require(actions.first { $0.name == String(localized: "Rotate Up") }?.handler)
    let zoomIn = try #require(actions.first { $0.name == String(localized: "Zoom In") }?.handler)
    try #require(rotate() && zoomIn())
    let orientation = view.orientation.vector, zoom = view.zoom
    editor.insertText("\n" + triangle, replacementRange: NSRange(location: triangle.utf16.count, length: 0))
    let expected = String(localized: "STL model, \(2) triangles")
    for _ in 0..<300 where current()?.accessibilityLabel() != expected {
        try await Task.sleep(for: .milliseconds(5))
    }
    let updated = try #require(current())
    try #require(updated.accessibilityLabel() == expected)
    #expect(updated.orientation.vector == orientation)
    #expect(updated.zoom == zoom)
}
