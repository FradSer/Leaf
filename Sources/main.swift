import AppKit

@MainActor
enum DemoSession {
    static var target: URL? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--leaf-capture"), args.indices.contains(i + 1) else { return nil }
        let url = URL(fileURLWithPath: args[i + 1])
        // The ready file does not exist yet. Normalize the existing parent
        // so /private/tmp and /tmp agree with NSDocument's sample URLs.
        let folder = url.deletingLastPathComponent().standardizedFileURL
        guard url.lastPathComponent == "ready.txt",
              folder.lastPathComponent.hasPrefix(".leaf-session.") else { return nil }
        return folder.appendingPathComponent("ready.txt")
    }
    static var enabled: Bool { target != nil }
    private static let files = ["深圳湾.md", "Tide.swift"]
    static let gallery = CommandLine.arguments.contains("--gallery") ?
        ["随记.txt", "session.json", "潮汐记录.md", "同步状态.mmd", "图表.md"] : []
    static func palette(for url: URL?) -> Int? {
        guard let target, let url,
              url.deletingLastPathComponent().standardizedFileURL.path == target.deletingLastPathComponent().path,
              files.contains(url.lastPathComponent) || gallery.contains(url.lastPathComponent) else { return nil }
        return ["Tide.swift", "同步状态.mmd", "潮汐记录.md"].contains(url.lastPathComponent) ? Ink.dusk : Ink.dawn
    }

    static func openExample(_ name: String, in session: URL) async throws -> LeafDocument {
        // Only capture new copies of the bundled examples, never an existing document.
        let copy = session.appendingPathComponent(name)
        guard palette(for: copy) != nil, let resources = Bundle.main.resourceURL else { throw CocoaError(.fileNoSuchFile) }
        let example = resources.appendingPathComponent("Examples").appendingPathComponent(name)
        try Data(contentsOf: example).write(to: copy, options: .withoutOverwriting)
        let (doc, existed) = try await NSDocumentController.shared.openDocument(withContentsOf: copy, display: true)
        guard !existed, let leaf = doc as? LeafDocument, leaf.presentationWindow != nil else {
            throw CocoaError(.fileReadUnknown)
        }
        return leaf
    }

    static func start(_ readyURL: URL) async {
        let session = readyURL.deletingLastPathComponent()
        do {
            try String(ProcessInfo.processInfo.processIdentifier).write(
                to: session.appendingPathComponent("pid"), atomically: true, encoding: .utf8)
            var examples: [LeafDocument] = []
            for name in files {
                let leaf = try await openExample(name, in: session)
                guard let window = leaf.presentationWindow else { throw CocoaError(.fileReadUnknown) }
                window.center()
                let direction: CGFloat = examples.isEmpty ? -1 : 1
                window.setFrameOrigin(NSPoint(x: window.frame.minX + 22 * direction, y: window.frame.minY - 17 * direction))
                window.makeKeyAndOrderFront(nil)
                examples.append(leaf)
            }
            NSApp.activate()
            try await Task.sleep(nanoseconds: 450_000_000)
            for doc in examples { try doc.prepareExample() }
            try await Task.sleep(nanoseconds: 450_000_000)
            let ids = examples.compactMap { $0.presentationWindow?.windowNumber }
            guard ids.count == 2, ids[0] != ids[1], ids.allSatisfy({ $0 > 0 }) else { throw CocoaError(.fileReadUnknown) }
            let message = ids.map { String($0) }.joined(separator: "\n") + "\n"
            try message.write(to: readyURL, atomically: true, encoding: .utf8)
            LeafCapture.start(readyURL: readyURL)
        } catch {
            let detail = String(localized: "Couldn’t open the sample windows.\n") + error.localizedDescription
            try? detail.write(to: session.appendingPathComponent("error.txt"), atomically: true, encoding: .utf8)
            NSLog("%@", detail)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var settings: SettingsController?
    @objc func showSettings(_ sender: Any?) {
        if settings == nil { settings = SettingsController() }
        settings?.showWindow(sender)
    }
    @objc func showTerminalHelp(_ sender: Any?) {
        let url = Bundle.main.preferredLocalizations.first == "zh-Hans"
            ? "https://leaf.frad.me/#terminal" : "https://leaf.frad.me/en/#terminal"
        NSWorkspace.shared.open(URL(string: url)!)
    }
    @objc private func fontsChanged(_ note: Notification) {
        // A temporarily deactivated font should come back when re-enabled.
        let theme = Theme(defaults: .standard)
        if theme != Theme.current { theme.apply() }
        settings?.reloadFonts()
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        !DemoSession.enabled && Benchmark.input == nil
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(self, selector: #selector(fontsChanged(_:)),
            name: NSFont.fontSetChangedNotification, object: nil)
        if let input = Benchmark.input {
            Task { @MainActor in await Benchmark.run(input) }
        } else if let url = DemoSession.target {
            Task { @MainActor in await DemoSession.start(url) }
        }
    }
}

if CommandLine.arguments.contains("--check") {
    do { try selfCheck() }
    catch {
        print(String(localized: "Leaf self-check failed. ") + error.localizedDescription)
        exit(1)
    }
    exit(0)
}
let app = NSApplication.shared
let documents = Documents()
let delegate = AppDelegate()
app.setActivationPolicy(.regular)
app.delegate = delegate
app.appearance = Theme.current.appearance
installMenus(documents)
app.run()
