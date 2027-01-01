import AppKit
import ScreenCaptureKit

/// Used only by --leaf-capture. Never asks for a display or captures a screen region.
@MainActor
enum LeafCapture {
    private struct CaptureFailure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    static func start(readyURL: URL) {
        Task {
            let directory = readyURL.deletingLastPathComponent()
            let report = directory.appendingPathComponent("error.txt")
            do {
                let ready = try String(contentsOf: readyURL, encoding: .utf8)
                let rows = ready.split(whereSeparator: { $0.isNewline })
                guard rows.count == 2, let light = UInt32(rows[0]), let dark = UInt32(rows[1]),
                      light > 0, dark > 0, light != dark else {
                    throw CaptureFailure(
                        String(localized: "Provide two different Leaf window IDs, first light and then dark."))
                }
                let previous = NSApp.keyWindow
                defer {
                    if NSApp.isActive, previous?.isVisible == true {
                        previous?.makeKeyAndOrderFront(nil)
                    }
                }

                let output = directory.appendingPathComponent("Screenshots", isDirectory: true)
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
                var log = ""
                @MainActor func save(_ number: CGWindowID, _ name: String) async throws {
                    let image = try await snapshot(of: number)
                    guard let png = NSBitmapImageRep(cgImage: image)
                        .representation(using: .png, properties: [:]) else {
                        throw CaptureFailure(String(localized: "Leaf couldn’t encode \(name)."))
                    }
                    try png.write(to: output.appendingPathComponent(name), options: .atomic)
                    log += "\(name)  \(image.width) × \(image.height) px  ·  window \(number)\n"
                }
                try await save(light, "Leaf-Light.png")
                try await save(dark, "Leaf-Dark.png")
                if !DemoSession.gallery.isEmpty,
                   let win = NSApp.window(withWindowNumber: Int(light)),
                   let doc = win.windowController?.document as? LeafDocument, let editor = doc.editor {
                    let frame = win.frame
                    let offset = editor.selectedRange().location
                    editor.moveToOffset(0)
                    try await reading(editor, name: "Markdown.png", save: save)
                    win.setContentSize(NSSize(width: min(1200, win.screen?.visibleFrame.width ?? 960),
                                              height: min(740, win.screen?.visibleFrame.height ?? 662)))
                    win.center()
                    try await reading(editor, name: "Markdown-Split.png", split: true, save: save)
                    win.setFrame(frame, display: true)
                    editor.moveToOffset(offset)
                }
                for name in DemoSession.gallery {
                    try await captureExample(name, in: directory, save: save)
                }
                try log.write(to: directory.appendingPathComponent("complete.txt"),
                              atomically: true, encoding: .utf8)
            } catch {
                let cause = error as NSError
                let detail = [
                    String(localized: "Leaf couldn’t capture the example windows.") + " \(cause.localizedDescription) [\(cause.domain) \(cause.code)]",
                    String(localized: "Keep the example windows open and the screen unlocked."),
                    String(localized: "If macOS reports a permission issue, check Leaf in System Settings → Privacy & Security → Screen & System Audio Recording."),
                    String(localized: "The editor stays open. To capture a window manually, press ⇧⌘4, press the Space bar, then click the window.")
                ].joined(separator: "\n")
                do {
                    try detail.write(to: report, atomically: true, encoding: .utf8)
                } catch {
                    NSLog("Leaf: %@\n%@", detail, error.localizedDescription)
                }
            }
        }
    }

    private static func reading(_ editor: LeafEditor, name: String, split: Bool = false,
                                save: @MainActor (CGWindowID, String) async throws -> Void) async throws {
        guard let window = editor.window else { throw CaptureFailure(name) }
        if split { editor.toggleMarkdown(nil) } else { editor.toggleReading(nil) }
        defer { if split { editor.toggleMarkdown(nil) } else { editor.toggleReading(nil) } }
        window.contentView?.layoutSubtreeIfNeeded()
        guard let pane = editor.markdownPreview, pane.reader.textLayoutManager != nil, !pane.reader.isEditable else {
            throw CaptureFailure(String(localized: "Leaf couldn’t open the Markdown reader."))
        }
        let deadline = ContinuousClock.now + .seconds(8)
        while pane.page == nil || pane.isRendering {
            guard .now < deadline else {
                throw CaptureFailure(String(localized: "Markdown layout didn’t finish in time."))
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        if name == "Markdown-Diagram.png" {
            func ready(_ view: NSView) -> Bool {
                (view as? MediaView)?.loaded == true && view.frame.height > 100 || view.subviews.contains(where: ready)
            }
            while !ready(pane) {
                guard .now < deadline else {
                    throw CaptureFailure(String(localized: "The Markdown diagram wasn’t ready in time."))
                }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        guard pane.reader.string.hasPrefix("深圳湾"), pane.palette == editor.ink.name,
              split || pane.subviews.contains(where: { ($0 as? NSGlassEffectView)?.style == .clear && !$0.isHidden })
        else { throw CaptureFailure(String(localized: "The Markdown text or Liquid Glass controls weren’t ready.")) }
        try await save(CGWindowID(window.windowNumber), name)
    }

    private static func captureExample(_ name: String, in directory: URL,
                                       save: @MainActor (CGWindowID, String) async throws -> Void) async throws {
        let doc = try await DemoSession.openExample(name, in: directory)
        guard let window = doc.presentationWindow, let editor = doc.editor else {
            throw CaptureFailure(String(localized: "Leaf couldn’t open \(name)."))
        }
        defer { if !doc.isDocumentEdited, doc.fileURL == directory.appendingPathComponent(name) { doc.close() } }
        if name == "同步状态.mmd" {
            let width = min(1200, window.screen?.visibleFrame.width ?? 960)
            window.setContentSize(NSSize(width: width, height: min(window.frame.height, 610)))
        }
        window.center()
        window.makeKeyAndOrderFront(nil)
        try doc.prepareExample()
        editor.moveToOffset(0)
        let id = CGWindowID(window.windowNumber)
        if !editor.mode.supportsDiagrams {
            try await save(id, name == "session.json" ? "JSON.png" : "Plain.png")
            return
        }
        if name == "潮汐记录.md" {
            try await reading(editor, name: "Markdown-Dark.png", save: save)
            return
        }
        if name == "图表.md" {
            try await reading(editor, name: "Markdown-Diagram.png", save: save)
        }
        editor.toggleDiagrams(nil)
        guard let pane = window.contentView?.subviews.compactMap({ $0 as? DiagramPreview }).first else {
            throw CaptureFailure(String(localized: "Leaf couldn’t open the diagram preview for \(name)."))
        }
        @MainActor func diagram(_ kind: DiagramKind, _ filename: String) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while pane.displayedKind != kind || pane.displayedPalette != editor.ink.name {
                guard .now < deadline else {
                    throw CaptureFailure(String(localized: "The preview for \(filename) wasn’t ready in time."))
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            // Allow map tiles and the native transient scroll indicator to settle.
            if kind != .mermaid { try await Task.sleep(for: .seconds(1)) }
            try await save(id, filename)
        }
        if name == "同步状态.mmd" {
            try await diagram(.mermaid, "Mermaid-Horizontal.png")
            return
        }
        try await diagram(.mermaid, "Mermaid.png")
        // Glass and toolbar controls finish their system appearance transition after the PDF is ready.
        editor.setPreviewTheme(Ink.dusk)
        try await Task.sleep(for: .seconds(1))
        try await diagram(.mermaid, "Mermaid-Dark.png")
        editor.setPreviewTheme(Ink.dawn)
        pane.scale(by: 1)
        try await Task.sleep(for: .seconds(1))
        try await diagram(.mermaid, "Mermaid-Zoom.png")
        pane.scale(by: 0)
        for (kind, file) in [(DiagramKind.geojson, "GeoJSON.png"), (.topojson, "TopoJSON.png"), (.stl, "STL.png")] {
            pane.navigate(by: 1)
            try await diagram(kind, file)
        }
    }

    private static func snapshot(of number: CGWindowID) async throws -> CGImage {
        guard let window = NSApp.window(withWindowNumber: Int(number)),
              let doc = window.windowController?.document as? LeafDocument,
              DemoSession.palette(for: doc.fileURL) != nil, !doc.isDocumentEdited,
              window.isVisible, !window.isMiniaturized else {
            throw CaptureFailure(
                String(localized: "The example window \(String(number)) has changed or is no longer visible."))
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.makeMain()
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        // Let the compositor present the active title bar and the editor's final layout.
        try await Task.sleep(nanoseconds: 350_000_000)
        NSLog("Leaf window %d active=%d key=%d", number, NSApp.isActive, window.isKeyWindow)
        let content = try await SCShareableContent.currentProcess
        guard let source = content.windows.first(where: { $0.windowID == number }),
              NSApp.window(withWindowNumber: Int(number)) === window,
              DemoSession.palette(for: doc.fileURL) != nil, !doc.isDocumentEdited,
              window.isVisible, !window.isMiniaturized else {
            throw CaptureFailure(
                String(localized: "ScreenCaptureKit couldn’t find Leaf’s example window \(String(number))."))
        }
        // Some metadata can be redacted. NSApp already verified this exact local window.
        if let owner = source.owningApplication, owner.processID > 0,
           owner.processID != ProcessInfo.processInfo.processIdentifier {
            throw CaptureFailure(
                String(localized: "Capture stopped because window \(String(number)) belongs to another process."))
        }

        let filter = SCContentFilter(desktopIndependentWindow: source)
        let config = SCStreamConfiguration()
        config.showsCursor = false
        config.includeChildWindows = false
        config.ignoreShadowsSingleWindow = true
        let scale = filter.pointPixelScale > 0 ? CGFloat(filter.pointPixelScale) : window.backingScaleFactor
        let size = filter.contentRect.isEmpty ? window.frame.size : filter.contentRect.size
        guard size.width > 0, size.height > 0, scale > 0 else {
            throw CaptureFailure(String(localized: "Window \(String(number)) has no visible pixels."))
        }
        config.width = Int((size.width * scale).rounded())
        config.height = Int((size.height * scale).rounded())
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }
}
