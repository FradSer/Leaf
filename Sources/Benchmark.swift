import AppKit
import QuartzCore

/// Invoked by Tools/benchmark.py on a temporary fixture. Never saves the document.
@MainActor
enum Benchmark {
    nonisolated static let input: URL? = {
        let args = CommandLine.arguments
        guard args.count == 3, ["--leaf-benchmark", "--leaf-benchmark-preview"].contains(args[1]) else { return nil }
        let file = URL(fileURLWithPath: args[2]).standardizedFileURL
        guard file.deletingLastPathComponent().lastPathComponent.hasPrefix("leaf-bench-") else { return nil }
        return file
    }()

    private static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    static func run(_ file: URL) async {
        do {
            let start = now()
            let (doc, existing) = try await NSDocumentController.shared.openDocument(withContentsOf: file, display: true)
            guard !existing, let leaf = doc as? LeafDocument, let editor = leaf.editor,
                  let window = leaf.presentationWindow, let storage = editor.textStorage else {
                throw CocoaError(.fileReadUnknown)
            }
            func display() {
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                CATransaction.flush()
            }
            display()
            let ready = now()
            guard window.isVisible, window.firstResponder === editor, editor.textLayoutManager != nil,
                  editor.lines.length == storage.length, !doc.isDocumentEdited else {
                throw CocoaError(.fileReadCorruptFile)
            }
            guard let manager = doc.undoManager else { throw CocoaError(.fileWriteUnknown) }
            // Programmatic insertions have no key event to close the undo group.
            manager.groupsByEvent = false
            let count = storage.length
            let lineCount = editor.lines.available ? editor.lines.count : 0
            try await Task.sleep(for: .milliseconds(150))
            var entries = [[UInt64]]()
            var jumps = [UInt64]()
            var viewports = [[Int]]()
            var initial: UInt64 = 0, lastInput: UInt64 = 0
            var pages = [Int](), refreshed = [UInt64](), scrolls = [UInt64](), pageJumps = [UInt64]()
            func waitForPreview(_ pane: MarkdownPreview, from start: UInt64) async throws -> UInt64 {
                while pane.isRendering || pane.page == nil {
                    guard now() - start < 10_000_000_000 else { throw CocoaError(.fileReadUnknown) }
                    try await Task.sleep(for: .milliseconds(1))
                }
                display()
                let elapsed = now() - start
                guard let page = pane.page, !pane.reader.isEditable,
                      pane.reader.textLayoutManager?.textViewportLayoutController.viewportRange != nil,
                      page.range.location <= editor.selectedRange().location,
                      NSMaxRange(page.range) >= editor.selectedRange().location,
                      NSMaxRange(page.range) <= storage.length,
                      storage.mutableString.substring(with: page.range).utf8.elementsEqual(page.text.utf8)
                else { throw CocoaError(.fileReadCorruptFile) }
                return elapsed
            }
            if CommandLine.arguments[1] == "--leaf-benchmark-preview" {
                let t = now()
                editor.toggleMarkdown(nil)
                display()
                guard let pane = editor.markdownPreview else { throw CocoaError(.featureUnsupported) }
                initial = try await waitForPreview(pane, from: t)
            }
            // Keep offsets valid for mixed Unicode. Re-read the live length after each batch.
            for position in 0...2 {
                let offset = storage.length * position / 2
                let target = offset == storage.length ? offset :
                    storage.mutableString.rangeOfComposedCharacterSequence(at: offset).location
                let before = now()
                editor.moveToOffset(target)
                display()
                // A changed selection alone doesn't mean TextKit has reached
                // a distant page. Include deferred viewport work in the jump.
                guard let layout = editor.textLayoutManager, let content = layout.textContentManager else {
                    throw CocoaError(.fileReadUnknown)
                }
                while true {
                    if let viewport = layout.textViewportLayoutController.viewportRange {
                        let origin = content.documentRange.location
                        let lo = content.offset(from: origin, to: viewport.location)
                        let hi = content.offset(from: origin, to: viewport.endLocation)
                        if lo <= target, target <= hi {
                            jumps.append(now() - before)
                            viewports.append([lo, target, hi])
                            break
                        }
                    }
                    guard now() - before < 5_000_000_000 else { throw CocoaError(.fileReadCorruptFile) }
                    try await Task.sleep(for: .milliseconds(1))
                    display()
                }
                if let pane = editor.markdownPreview {
                    pageJumps.append(try await waitForPreview(pane, from: before))
                    pages.append(pane.page?.index ?? -1)
                }
                try await Task.sleep(for: .milliseconds(100))
                editor.breakUndoCoalescing()
                manager.beginUndoGrouping()
                for i in 0..<16 {
                    let input = i.isMultiple(of: 4) ? "文" : "a"
                    let range = editor.selectedRange()
                    let t0 = now()
                    editor.insertText(input, replacementRange: range)
                    let t1 = now()
                    display()
                    let t2 = now()
                    guard range.length == 0, editor.selectedRange() == NSRange(location: range.location + 1, length: 0) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    entries.append([t1 - t0, t2 - t0])
                    lastInput = t2
                    try await Task.sleep(for: .milliseconds(16))
                }
                manager.endUndoGrouping()
                if let pane = editor.markdownPreview {
                    refreshed.append(try await waitForPreview(pane, from: lastInput))
                    let reader = pane.reader
                    let step: CGFloat = position == 2 ? -118 : 118
                    for _ in 0..<20 {
                        let y = reader.visibleRect.minY
                        let start = now()
                        reader.scroll(NSPoint(x: 0, y: y + step))
                        display()
                        if abs(reader.visibleRect.minY - y) < 1 { break }
                        scrolls.append(now() - start)
                        try await Task.sleep(for: .milliseconds(16))
                    }
                }
            }
            guard storage.length == count + entries.count, editor.lines.length == storage.length,
                  doc.isDocumentEdited, manager.canUndo, editor.textLayoutManager != nil else {
                throw CocoaError(.fileWriteUnknown)
            }
            let encodingStart = now()
            let data = try doc.data(ofType: "public.plain-text")
            let encoding = now() - encodingStart
            let original = try Data(contentsOf: file, options: .mappedIfSafe)
            guard data.count == original.count + entries.count * 3 / 2 else {
                throw CocoaError(.fileWriteInapplicableStringEncoding)
            }
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            // The second and third groups edit far above the current viewport.
            // Commit each undo separately so deferred layout is included.
            var undos = [UInt64]()
            for _ in 0..<3 {
                let before = now()
                manager.undo()
                display()
                undos.append(now() - before)
            }
            guard !manager.canUndo, try doc.data(ofType: "public.plain-text") == original else {
                throw CocoaError(.fileWriteUnknown)
            }
            var result: [String: Any] = [
                "ready_ns": ready, "open_ns": ready - start, "utf16": count, "lines": lineCount,
                "mode": editor.mode.suffix, "jump_ns": jumps, "edits_ns": entries, "undo_ns": undos,
                "viewports": viewports, "encode_ns": encoding, "peak_rss": usage.ru_maxrss
            ]
            if initial > 0 {
                result["preview"] = ["initial_ns": initial, "pages": pages, "jump_ns": pageJumps,
                                     "after_typing_ns": refreshed, "scroll_ns": scrolls] as [String: Any]
            }
            let json = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
            print(String(decoding: json, as: UTF8.self))
            manager.removeAllActions()
            doc.updateChangeCount(.changeCleared)
            doc.close()
            NSApp.terminate(nil)
        } catch {
            NSLog("Leaf benchmark failed: %@", String(describing: error))
            exit(1)
        }
    }
}
