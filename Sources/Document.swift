import AppKit
import simd
import Synchronization

// 只读普通文件，拒绝不能无损解码的内容。保留原始 UTF-8 BOM 和已有换行。
struct Source {
    let text: String
    let bom: Bool
    let newline: String
    let hasLongLines: Bool
    let usePages: Bool
    let isASCII: Bool
    init(_ data: Data) throws {
        let prefix = data.starts(with: [0xEF, 0xBB, 0xBF])
        var ending: String?
        var longest = 0
        var bits: UInt8 = 0
        let decoded = data.withUnsafeBytes { bytes -> String? in
            var start = prefix ? 3 : 0
            func recordBreak(_ first: Int, _ last: Int) {
                if ending == nil {
                    ending = bytes[first] == 10 ? "\n" : (first + 1 < bytes.count && bytes[first + 1] == 10 ? "\r\n" : "\r")
                }
                longest = max(longest, first - start)
                start = last + 1
            }

            // Only lines crossing a block boundary can exceed either length threshold.
            let lanes = SIMD16<UInt8>(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15)
            var combined = SIMD16<UInt8>.zero
            var offset = start
            while offset <= bytes.count - 16 {
                let chunk = bytes.loadUnaligned(fromByteOffset: offset, as: SIMD16<UInt8>.self)
                guard simd_reduce_min(chunk) > 0 else { return nil }
                combined |= chunk
                // XOR yields zero on LF or CR. Expand each match to an all-ones byte.
                let difference = simd_min(chunk ^ 10, chunk ^ 13)
                if simd_reduce_min(difference) == 0 {
                    let mask = simd_min(difference, SIMD16(repeating: 1)) &- 1
                    recordBreak(offset + Int(simd_reduce_min(lanes | ~mask)),
                                offset + Int(simd_reduce_max(lanes & mask)))
                }
                offset += 16
            }
            bits = simd_reduce_max(combined)
            for i in offset..<bytes.count {
                let byte = bytes[i]
                guard byte != 0 else { return nil }
                bits |= byte
                if byte == 10 || byte == 13 { recordBreak(i, i) }
            }
            longest = max(longest, bytes.count - start)
            return String(validating: bytes.dropFirst(prefix ? 3 : 0), as: UTF8.self)
        }
        guard let decoded else {
            throw NSError(domain: "Leaf", code: 1, userInfo: [NSLocalizedDescriptionKey:
                String(localized: "Leaf couldn’t open this file because it contains null bytes or invalid UTF-8 text.")])
        }
        text = decoded
        bom = prefix
        newline = ending ?? "\n"
        hasLongLines = longest > LeafStorage.threshold
        // Page multi-megabyte lines for fast paragraph lookup. Also avoid
        // promoting an entire large ASCII file on the first Unicode edit.
        isASCII = bits < 128
        usePages = longest > 4 * 1024 * 1024 || (data.count > LineMap.largeSize && isASCII)
    }
    static func encode(_ string: String, bom: Bool) -> Data {
        // Read UTF-16 storage once. Foundation returns the next scalar boundary.
        let text = string as NSString
        var data = bom ? Data([0xEF, 0xBB, 0xBF]) : Data()
        data.reserveCapacity(text.length + data.count)
        var remaining = NSRange(location: 0, length: text.length)
        var bytes = [UInt8](repeating: 0, count: min(text.length, 16_384) * 3)
        while remaining.length > 0 {
            var used = 0, tail = NSRange()
            guard text.getBytes(&bytes, maxLength: bytes.count, usedLength: &used,
                                encoding: String.Encoding.utf8.rawValue, options: [],
                                range: remaining, remaining: &tail),
                  used > 0, tail.length < remaining.length else {
                data.append(contentsOf: text.substring(from: remaining.location).utf8)
                break
            }
            data.append(contentsOf: bytes.prefix(used))
            remaining = tail
        }
        return data
    }
}

final class Documents: NSDocumentController, NSMenuDelegate {
    override func typeForContents(of url: URL) throws -> String { "public.plain-text" }
    @objc func newTab(_ sender: Any?) {
        guard let host = NSApp.keyWindow, host.tabbingMode != .disallowed else { newDocument(sender); return }
        do {
            let doc = try openUntitledDocumentAndDisplay(false)
            doc.makeWindowControllers()
            if let tab = doc.windowControllers.first?.window {
                host.addTabbedWindow(tab, ordered: .above)
                tab.makeKeyAndOrderFront(nil)
            } else { doc.showWindows() }
        } catch { NSApp.presentError(error) }
    }
    override func noteNewRecentDocumentURL(_ url: URL) {
        if DemoSession.palette(for: url) == nil, url != Benchmark.input {
            super.noteNewRecentDocumentURL(url)
        }
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let urls = recentDocumentURLs
        for url in urls {
            let name = url.lastPathComponent
            let duplicate = urls.contains { $0 != url && $0.lastPathComponent == name }
            let title = duplicate ? name + " — " + url.deletingLastPathComponent().lastPathComponent : name
            let item = menu.addItem(withTitle: title, action: #selector(openRecent(_:)), keyEquivalent: "")
            item.representedObject = url
            item.toolTip = url.path
            item.target = self
        }
        if !urls.isEmpty { menu.addItem(.separator()) }
        menu.addItem(withTitle: String(localized: "Clear Menu"), action: #selector(clearRecentDocuments(_:)), keyEquivalent: "").target = self
    }
    @objc private func openRecent(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        openDocument(withContentsOf: url, display: true) { _, _, error in
            if let error, (error as? CocoaError)?.code != .userCancelled { NSApp.presentError(error) }
        }
    }
    override func beginOpenPanel(_ panel: NSOpenPanel, forTypes types: [String]?,
                                 completionHandler: @escaping (Int) -> Void) {
        super.beginOpenPanel(panel, forTypes: nil, completionHandler: completionHandler)
    }
}

@objc(LeafDocument)
final class LeafDocument: NSDocument, NSTextViewDelegate {
    private let inbox = Mutex<Source?>(nil)
    private(set) var editor: LeafEditor?
    private var bom = false
    private var duplicateName: String?
    private var editorURL: URL?
    // AppKit owns the document title menu, locking and autosave scheduling.
    // Benchmarks undo temporary insertions and must never write their input.
    override class var autosavesInPlace: Bool { Benchmark.input == nil }
    // Keep the first filename and extension under the user's control.
    override class var autosavesDrafts: Bool { false }
    // All languages use one UTF-8 reader. AppKit must not give a JSON file
    // the preferred extension of public.plain-text during an in-place write.
    nonisolated override func fileNameExtension(forType typeName: String, saveOperation: SaveOperationType) -> String? {
        if let fileURL { return fileURL.pathExtension.isEmpty ? nil : fileURL.pathExtension }
        return super.fileNameExtension(forType: typeName, saveOperation: saveOperation)
    }
    // Keep NSDocument construction on the main actor. AppKit can otherwise
    // call the Swift initializer on a background operation queue.
    override var shouldRunSavePanelWithAccessoryView: Bool { false }

    nonisolated override func read(from url: URL, ofType typeName: String) throws {
        let info = try url.resourceValues(forKeys: [.isRegularFileKey])
        guard info.isRegularFile == true else { throw CocoaError(.fileReadUnsupportedScheme) }
        let original = Revision(url)
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        let source = try Source(data)
        revision.withLock { $0 = original }
        inbox.withLock { $0 = source }
    }
    private typealias Snapshot = @Sendable () -> Data
    private let outbox = Mutex<(encode: Snapshot, versioned: Bool)?>(nil)
    override func canAsynchronouslyWrite(to url: URL, ofType typeName: String, for saveOperation: SaveOperationType) -> Bool {
        // AppKit makes this decision on the main actor before blocking UI for
        // its serialized write. The writer must never wait for the main actor.
        guard let capture = snapshot() else { return false }
        outbox.withLock { $0 = (capture, false) }
        return true
    }
    private func snapshot() -> Snapshot? {
        guard let editor else { return nil }
        if let storage = editor.textStorage as? PagedStorage { return storage.snapshot(bom: bom) }
        return { [text = editor.string, bom] in Source.encode(text, bom: bom) }
    }
    nonisolated override func writeSafely(to url: URL, ofType typeName: String, for operation: SaveOperationType) throws {
        // AppKit can reject a destination before asking for the document data.
        defer { outbox.withLock { $0 = nil } }
        try super.writeSafely(to: url, ofType: typeName, for: operation)
        if operation == .saveOperation || operation == .saveAsOperation || operation == .autosaveInPlaceOperation {
            let updated = Revision(url)
            revision.withLock { $0 = updated }
        }
    }
    nonisolated override func data(ofType typeName: String) throws -> Data {
        let encode: Snapshot?
        if Thread.isMainThread {
            encode = MainActor.assumeIsolated { snapshot() }
        } else {
            encode = outbox.withLock { $0?.encode }
            unblockUserInteraction()
        }
        guard let encode else { throw CocoaError(.fileWriteUnknown) }
        return encode()
    }
    // A different inode can have exactly the same modification date. Never
    // apply a pending snapshot to a file that has been replaced externally.
    private struct Revision: Equatable {
        let url: URL
        let file: Data
        let generation: Data
        let modified: Date
        init?(_ location: URL) {
            var url = location
            url.removeAllCachedResourceValues()
            guard let info = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .isRegularFileKey,
                    .fileResourceIdentifierKey, .generationIdentifierKey, .contentModificationDateKey]),
                  info.volumeIsLocal == true, info.isRegularFile == true,
                  !FileManager.default.isUbiquitousItem(at: url),
                  let file = info.fileResourceIdentifier as? Data,
                  let generation = info.generationIdentifier as? Data,
                  let modified = info.contentModificationDate else { return nil }
            self.url = url
            self.file = file
            self.generation = generation
            self.modified = modified
        }
    }
    private let revision = Mutex<Revision?>(nil)
    private var checkpoint: (revision: Revision, time: ContinuousClock.Instant)?
    nonisolated override var backupFileURL: URL? {
        // The coordinated writer has already preserved the on-disk version.
        if outbox.withLock({ $0?.versioned == true }) { return nil }
        return super.backupFileURL
    }

    // AppKit's normal in-place save can wait for a Spotlight update on the
    // main thread after the write. Keep the file transaction on a worker.
    // Explicit saves, new files, recovery copies and other providers use AppKit.
    override func save(to url: URL, ofType type: String, for operation: SaveOperationType,
                       completionHandler complete: @escaping (Error?) -> Void) {
        guard operation == .autosaveInPlaceOperation, url == fileURL, type == fileType,
              autosavedContentsFileURL == nil, fileModificationDate != nil, !isDraft, !isLocked,
              revision.withLock({ $0?.url == url }) else {
            super.save(to: url, ofType: type, for: operation, completionHandler: complete)
            return
        }
        performAsynchronousFileAccess { [self] finish in
            guard url == fileURL, let original = revision.withLock({ $0 }),
                  let date = fileModificationDate, let capture = snapshot() else {
                finish()
                complete(CocoaError(.fileWriteUnknown))
                return
            }
            let token = changeCountToken(for: operation)
            // Keep the pre-edit version once per session and at hourly intervals.
            let recent = checkpoint.flatMap {
                $0.revision == original && $0.time.duration(to: .now) < .seconds(3600) ? $0.time : nil
            }
            let end: @MainActor @Sendable (Result<Revision, Error>) -> Void = { [self] result in
                let error: Error?
                switch result {
                case .success(let current):
                    fileModificationDate = current.modified
                    checkpoint = (current, recent ?? .now)
                    updateChangeCount(withToken: token, for: operation)
                    error = nil
                case .failure(let problem): error = problem
                }
                finish()
                complete(error)
            }
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let coordinator = NSFileCoordinator(filePresenter: self)
                var result: Result<Revision, Error>?
                var error: NSError?
                coordinator.coordinate(writingItemAt: url, options: [], error: &error) { target in
                    result = Result {
                        guard target == url, original.modified == date, Revision(target) == original else {
                            throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: url,
                                NSLocalizedDescriptionKey: String(localized: "Another app changed this file. Check the version on disk.")])
                        }
                        guard FileManager.default.isWritableFile(atPath: target.path) else { throw CocoaError(.fileWriteNoPermission) }
                        if recent == nil, self.backupFileURL != nil {
                            _ = try NSFileVersion.addOfItem(at: target, withContentsOf: target, options: [])
                        }
                        self.outbox.withLock { $0 = (capture, true) }
                        try self.writeSafely(to: target, ofType: type, for: operation)
                        guard let saved = self.revision.withLock({ $0 }) else { throw CocoaError(.fileWriteUnknown) }
                        return saved
                    }
                }
                let final = result ?? .failure(error ?? CocoaError(.fileWriteUnknown) as NSError)
                continueAsynchronousWorkOnMainThread { MainActor.assumeIsolated { end(final) } }
            }
        }
    }
    override func duplicate() throws -> NSDocument {
        // AppKit removes the extension from the localized copy name. A mode
        // can have many extensions (.jsonl, .jsonc), or none at all (.env).
        let copy = try super.duplicate()
        if let copy = copy as? LeafDocument, let mode = editor?.mode {
            let suffix = fileURL?.pathExtension ?? duplicateName.map { ($0 as NSString).pathExtension } ?? mode.suffix
            if let name = copy.displayName {
                copy.duplicateName = suffix.isEmpty || name.hasSuffix("." + suffix) ? name : name + "." + suffix
                copy.displayName = copy.duplicateName
            }
            if let index = Mode.all.firstIndex(where: { $0.suffix == mode.suffix }),
               copy.editor?.mode.suffix != mode.suffix { copy.editor?.selectMode(index) }
        }
        return copy
    }
    override func prepareSavePanel(_ panel: NSSavePanel) -> Bool {
        guard super.prepareSavePanel(panel) else { return false }
        panel.allowedContentTypes = []
        panel.allowsOtherFileTypes = true
        panel.isExtensionHidden = false
        if let fileURL {
            panel.nameFieldStringValue = fileURL.lastPathComponent
        } else if let name = displayName {
            panel.nameFieldStringValue = name != duplicateName && (name as NSString).pathExtension.isEmpty
                ? name + "." + (editor?.mode.suffix ?? "txt") : name
        }
        return true
    }
    override var fileURL: URL? {
        didSet {
            guard fileURL != oldValue else { return }
            Task { @MainActor [weak self] in
                // Initial delivery and several rapid renames can coalesce. Compare
                // with the path the editor actually opened, preserving manual modes.
                guard let self, let editor, let url = fileURL, url != editorURL else { return }
                let previous = editorURL
                editorURL = url
                let index = Mode.detect(url)
                let changed = previous.map { Mode.detect($0) != index } ?? (duplicateName != url.lastPathComponent)
                if changed, editor.mode.suffix != Mode.all[index].suffix { editor.selectMode(index) }
                if previous?.deletingLastPathComponent() != url.deletingLastPathComponent() {
                    editor.markdownPreview?.refresh()
                }
            }
        }
    }
    func undoManager(for view: NSTextView) -> UndoManager? { self.undoManager }
    func textView(_ textView: NSTextView, shouldChangeTextInRanges ranges: [NSValue],
                  replacementStrings strings: [String]?) -> Bool {
        // Never autosave text that Source would reject as binary on the next open.
        if strings?.contains(where: { $0.utf8.contains(0) }) == true {
            NSSound.beep()
            return false
        }
        return true
    }
    override func revert(toContentsOf url: URL, ofType typeName: String) throws {
        try super.revert(toContentsOf: url, ofType: typeName)
        loadText()
    }
    private func loadText() {
        guard let editor, let source = inbox.withLock({ value in
            defer { value = nil }
            return value
        }) else { return }
        bom = source.bom
        editor.replaceContents(with: source)
    }
    override func close() {
        editor?.cancelPreview()
        super.close()
    }
    override func makeWindowControllers() {
        let preview = DemoSession.palette(for: fileURL)
        let screen = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1280, height: 820)
        let size = NSSize(width: min(960, screen.width * 0.89), height: min(662, screen.height * 0.85))
        let rect = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: rect,
                              styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let standalone = preview != nil || Benchmark.input != nil
        window.tabbingMode = standalone ? .disallowed : .automatic
        window.tabbingIdentifier = "Leaf.Documents"
        window.titlebarSeparatorStyle = .line
        window.isRestorable = !standalone
        if let preview { window.appearance = Ink.all[preview].appearance }
        let root = NSView(frame: rect)
        window.contentView = root
        let scroll = LeafScroll(frame: root.bounds)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.clipsToBounds = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        root.addSubview(scroll)
        // Content insets alone still let text scroll under the window controls.
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor)
        ])
        let controller = NSWindowController(window: window)
        if preview != nil { controller.shouldCascadeWindows = false }
        addWindowController(controller)
        let view = LeafEditor(usingTextLayoutManager: true)
        editor = view
        view.delegate = self
        editorURL = fileURL
        let location = editorURL ?? displayName.map { URL(fileURLWithPath: $0) }
        view.install(in: window, root: root, scroll: scroll, modeID: Mode.detect(location), preview: preview)
        loadText()
        window.center()
        window.initialFirstResponder = view
        window.makeFirstResponder(view)
        DispatchQueue.main.async { [weak view] in
            view?.scrollRangeToVisible(NSRange(location: 0, length: 0))
        }
    }

    var presentationWindow: NSWindow? { windowControllers.first?.window }
    func prepareExample() throws {
        presentationWindow?.contentView?.layoutSubtreeIfNeeded()
        guard let editor, editor.textLayoutManager != nil, let win = presentationWindow,
              editor.textStorage?.length ?? 0 > 0, editor.previewInk != nil,
              win.toolbar?.isVisible == true, let root = win.contentView,
              let glass = root.subviews.compactMap({ $0 as? NSGlassEffectView }).first,
              glass.style == .clear, glass.contentView is NSStackView,
              let scroll = editor.enclosingScrollView, scroll.frame.contains(glass.frame),
              win.contentLayoutRect.contains(scroll.frame),
              !glass.isHidden, glass.bounds.width > 60, glass.bounds.height > 24,
              root.bounds.contains(glass.frame) else {
            throw NSError(domain: "Leaf", code: 21, userInfo: [NSLocalizedDescriptionKey: String(localized: "The sample editor, toolbar, or glass controls aren’t ready.")])
        }
        if editor.mode.writing {
            editor.moveToOffset(editor.textStorage?.length ?? 0)
        } else {
            editor.moveToOffset(editor.lines.start(min(9, editor.lines.count - 1)))
        }
        editor.scrollRangeToVisible(NSRange(location: 0, length: 0))
        win.contentView?.layoutSubtreeIfNeeded()
        win.displayIfNeeded()
    }
}
