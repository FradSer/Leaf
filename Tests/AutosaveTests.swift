import AppKit
import Testing
@testable import Leaf

private let noteType = "public.plain-text"
private let initialDate = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down) - 10)
private func bytes(_ text: String) -> Data { Data("\u{feff}\(text)\r\n".utf8) }

@MainActor private func withNote(_ test: @MainActor (LeafDocument, URL, LeafEditor, UndoManager) async throws -> Void) async throws {
    _ = NSApplication.shared
    let files = FileManager.default
    let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: folder) }
    let url = folder.appendingPathComponent("Note.txt")
    try bytes("a").write(to: url)
    try files.setAttributes([.posixPermissions: 0o640, .modificationDate: initialDate], ofItemAtPath: url.path)
    let doc = LeafDocument()
    defer { doc.close() }
    doc.fileType = noteType
    try doc.read(from: url, ofType: noteType)
    doc.fileURL = url
    doc.fileModificationDate = initialDate
    doc.makeWindowControllers()
    let editor = try #require(doc.editor)
    let undo = try #require(doc.undoManager)
    undo.groupsByEvent = false
    try #require(!doc.isDraft && !doc.isLocked && doc.autosavedContentsFileURL == nil)
    // The first edit starts AppKit's asynchronous autosave-safety check.
    // Wait for its undo notification before deliberately replacing the file.
    prepend("b", editor, undo)
    for _ in 0..<200 where !doc.isDocumentEdited {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(doc.isDocumentEdited && doc.hasUnautosavedChanges)
    try await test(doc, url, editor, undo)
}

@MainActor private func prepend(_ text: String, _ editor: LeafEditor, _ undo: UndoManager) {
    undo.beginUndoGrouping()
    editor.insertText(text, replacementRange: NSRange(location: 0, length: 0))
    editor.breakUndoCoalescing()
    undo.endUndoGrouping()
}

@Test @MainActor func autosaveTokenCoversOnlyTheWrittenEdit() async throws {
    try await withNote { doc, url, editor, undo in
        // The coordinated save publishes its new date after writing the snapshot,
        // before applying the change token. Make the next edit at that exact point.
        let nextEdit: @MainActor @Sendable () -> Void = {
            if editor.string == "ba\r\n" { prepend("🌿", editor, undo) }
        }
        let observation = doc.observe(\.fileModificationDate) { _, _ in
            if Thread.isMainThread { MainActor.assumeIsolated { nextEdit() } }
        }
        try await doc.save(to: url, ofType: noteType, for: .autosaveInPlaceOperation)
        observation.invalidate()
        #expect(try Data(contentsOf: url) == bytes("ba"))
        #expect(editor.string == "🌿ba\r\n")
        #expect(doc.isDocumentEdited && doc.hasUnautosavedChanges)
        undo.undo()
        #expect(editor.string == "ba\r\n")
        #expect(!doc.isDocumentEdited && !doc.hasUnautosavedChanges)
        undo.redo()
        #expect(editor.string == "🌿ba\r\n")
        #expect(doc.isDocumentEdited && doc.hasUnautosavedChanges)
    }
}

@Test @MainActor func autosaveCanStartAgainInsideCompletion() async throws {
    try await withNote { doc, url, editor, undo in
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            doc.save(to: url, ofType: noteType, for: .autosaveInPlaceOperation) { error in
                if let error { done.resume(throwing: error); return }
                #expect(!doc.isDocumentEdited && !doc.hasUnautosavedChanges)
                prepend("林", editor, undo)
                doc.save(to: url, ofType: noteType, for: .autosaveInPlaceOperation) { error in
                    if let error { done.resume(throwing: error) } else { done.resume() }
                }
            }
        }
        #expect(try Data(contentsOf: url) == bytes("林ba"))
        #expect(!doc.isDocumentEdited && !doc.hasUnautosavedChanges)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect(attributes[.posixPermissions] as? Int == 0o640)
        #expect(attributes[.modificationDate] as? Date == doc.fileModificationDate)
    }
}

private enum DiskChange: CaseIterable { case replacement, inPlace, deletion, timestamp }

@Test(arguments: DiskChange.allCases)
@MainActor private func autosaveDoesNotOverwriteExternalChanges(_ change: DiskChange) async throws {
    try await withNote { doc, url, editor, undo in
        let files = FileManager.default
        switch change {
        case .inPlace:
            let file = try FileHandle(forWritingTo: url)
            try file.write(contentsOf: bytes("x"))
            try file.close()
            try files.setAttributes([.modificationDate: initialDate], ofItemAtPath: url.path)
        case .replacement:
            let before = try files.attributesOfItem(atPath: url.path)
            try bytes("x").write(to: url, options: .atomic)
            try files.setAttributes([.modificationDate: initialDate], ofItemAtPath: url.path)
            let after = try files.attributesOfItem(atPath: url.path)
            try #require(before[.systemFileNumber] as? UInt64 != after[.systemFileNumber] as? UInt64)
            try #require(after[.modificationDate] as? Date == initialDate)
        case .deletion:
            try files.removeItem(at: url)
        case .timestamp:
            try files.setAttributes([.modificationDate: initialDate.addingTimeInterval(60)], ofItemAtPath: url.path)
        }
        await #expect(throws: Error.self) {
            try await doc.save(to: url, ofType: noteType, for: .autosaveInPlaceOperation)
        }
        #expect(doc.isDocumentEdited && doc.hasUnautosavedChanges)
        #expect(editor.string == "ba\r\n")
        if change == .deletion { #expect(!files.fileExists(atPath: url.path)) }
        else { #expect(try Data(contentsOf: url) == bytes(change == .timestamp ? "a" : "x")) }
    }
}

@Test @MainActor func autosaveTracksTheFileAfterSaveAndRevert() async throws {
    try await withNote { doc, url, editor, undo in
        try await doc.save(to: url, ofType: noteType, for: .saveOperation)
        prepend("c", editor, undo)
        try await doc.save(to: url, ofType: noteType, for: .autosaveInPlaceOperation)
        #expect(try Data(contentsOf: url) == bytes("cba"))
        try bytes("新").write(to: url, options: .atomic)
        try doc.revert(toContentsOf: url, ofType: noteType)
        prepend("d", editor, undo)
        try await doc.save(to: url, ofType: noteType, for: .autosaveInPlaceOperation)
        #expect(try Data(contentsOf: url) == bytes("d新"))
        #expect(!doc.isDocumentEdited && !doc.hasUnautosavedChanges)
    }
}
