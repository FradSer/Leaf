import AppKit

private final class SettingsWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { performClose(sender) }
}

/// AppDelegate creates this window only the first time Settings is invoked.
@MainActor
final class SettingsController: NSWindowController {
    private static let languageHelp = String(localized: "Under Applications, add or select Leaf, choose a language, then reopen Leaf.")
    private let mode = NSSegmentedControl(
        labels: [String(localized: "Automatic"), String(localized: "Light"), String(localized: "Dark")],
        trackingMode: .selectOne, target: nil, action: nil)
    private let light = ThemeColumn(dark: false)
    private let dark = ThemeColumn(dark: true)
    private let mono = NSPopUpButton(frame: .zero, pullsDown: false)
    private var fonts = [MonoFont]()
    private let reset = NSButton(title: String(localized: "Restore Defaults"), target: nil, action: nil)

    init() {
        let window = SettingsWindow(contentRect: .zero, styleMask: [.titled, .closable],
                                    backing: .buffered, defer: false)
        super.init(window: window)
        window.title = String(localized: "Settings")
        window.collectionBehavior = [.auxiliary, .fullScreenAuxiliary]
        window.tabbingMode = .disallowed
        window.isRestorable = false
        window.isReleasedWhenClosed = false

        let language = Bundle.main.preferredLocalizations.first ?? "en"
        let name = Locale(identifier: language).localizedString(forIdentifier: language) ?? language
        let current = NSTextField(labelWithString: name)
        current.textColor = .secondaryLabelColor
        let changeLanguage = NSButton(title: String(localized: "Language & Region…"),
                                      target: self, action: #selector(openLanguageSettings))
        changeLanguage.toolTip = Self.languageHelp
        let languageRow = NSStackView(views: [NSTextField(labelWithString: String(localized: "App Language")),
                                              NSView(), current, changeLanguage])
        let appearance = String(localized: "Appearance")
        let font = String(localized: "Monospaced Font")
        mode.setAccessibilityLabel(appearance)
        mono.setAccessibilityLabel(font)
        mono.toolTip = String(localized: "Used for code, line numbers, and code blocks in Markdown")
        mono.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for control in [mode, mono, light.picker, dark.picker, reset] {
            control.target = self
            control.action = #selector(change(_:))
        }
        let header = NSStackView(views: [NSTextField(labelWithString: appearance), NSView(), mode])
        let fontRow = NSStackView(views: [NSTextField(labelWithString: font), NSView(), mono])
        let themes = NSStackView(views: [light, dark])
        themes.spacing = 16
        themes.distribution = .fillEqually
        let footer = NSStackView(views: [NSView(), reset])
        let rows = [languageRow, header, fontRow, themes, footer]
        let form = NSStackView(views: rows)
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 20
        form.edgeInsets = NSEdgeInsets(top: 18, left: 22, bottom: 20, right: 22)
        for row in rows {
            row.widthAnchor.constraint(equalToConstant: 474).isActive = true
        }
        mono.widthAnchor.constraint(equalTo: dark.widthAnchor).isActive = true
        reloadFonts()
        window.contentView = form
        window.setContentSize(form.fittingSize)
        window.center()
        if !DemoSession.enabled { window.setFrameAutosaveName("Leaf.Settings") }
    }

    required init?(coder: NSCoder) { nil }

    // macOS owns per-app language selection, including the native document and save panels.
    @objc private func openLanguageSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension")!
        guard !NSWorkspace.shared.open(url), let window else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Open System Settings, then choose General → Language & Region.")
        alert.informativeText = Self.languageHelp
        alert.beginSheetModal(for: window)
    }

    func reloadFonts() {
        fonts = MonoFont.installed()
        mono.removeAllItems()
        mono.addItems(withTitles: fonts.map(\.title))
        show(.current)
    }

    @objc private func change(_ sender: NSControl) {
        var theme = Theme()
        if sender !== reset {
            theme.mode = Theme.Mode(rawValue: mode.selectedSegment) ?? .system
            theme.light = light.picker.selectedTag()
            theme.dark = dark.picker.selectedTag()
            if fonts.indices.contains(mono.indexOfSelectedItem) { theme.mono = fonts[mono.indexOfSelectedItem] }
        }
        show(theme)
        theme.save(to: .standard)
        theme.apply()
    }

    private func show(_ theme: Theme) {
        mode.selectedSegment = theme.mode.rawValue
        mono.selectItem(at: fonts.firstIndex(of: theme.mono) ?? 0)
        light.show(theme.light, mono: theme.mono)
        dark.show(theme.dark, mono: theme.mono)
        reset.isEnabled = theme != Theme()
    }
}

private final class ThemeColumn: NSStackView {
    let picker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let preview = NSBox()
    private let code = NSTextField(labelWithString: "")

    init(dark: Bool) {
        super.init(frame: .zero)
        let name = dark ? String(localized: "Dark Theme") : String(localized: "Light Theme")
        let heading = NSTextField(labelWithString: name)
        heading.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        picker.setAccessibilityLabel(name)
        let order = Array(Ink.dawn..<Ink.all.count) + Array(0..<Ink.dawn)
        for index in order where Ink.all[index].isDark == dark {
            let ink = Ink.all[index]
            picker.addItem(withTitle: ink.name)
            guard let item = picker.lastItem else { continue }
            item.tag = index
            item.image = ink.swatch
            #if compiler(>=6.4)
            if #available(macOS 27, *) { item.preferredImageVisibility = .visible }
            #endif
        }

        preview.boxType = .custom
        preview.titlePosition = .noTitle
        preview.borderColor = .separatorColor
        preview.borderWidth = 1
        preview.cornerRadius = 10
        let inset = NSView()
        preview.contentViewMargins = .zero
        preview.contentView = inset
        code.maximumNumberOfLines = 0
        code.setAccessibilityElement(false)
        code.translatesAutoresizingMaskIntoConstraints = false
        inset.addSubview(code)
        orientation = .vertical
        alignment = .leading
        spacing = 9
        [heading, picker, preview].forEach(addArrangedSubview)
        NSLayoutConstraint.activate([
            picker.widthAnchor.constraint(equalTo: widthAnchor),
            preview.widthAnchor.constraint(equalTo: widthAnchor),
            preview.heightAnchor.constraint(equalToConstant: 106),
            code.leadingAnchor.constraint(equalTo: inset.leadingAnchor, constant: 15),
            code.centerYAnchor.constraint(equalTo: inset.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func show(_ index: Int, mono: MonoFont) {
        picker.selectItem(withTag: index)
        let ink = Ink.all[index]
        preview.fillColor = ink.colors[0]
        let source = String(localized: "// Shenzhen Bay\nlet tide: Double = 1.42\nlet wind = \"NE\"\nprint(tide, wind)")
        // A font's line height and advance can vary even at the same point size.
        for size in stride(from: CGFloat(13), through: 9, by: -1) {
            code.attributedStringValue = ink.codeBlock(source, language: "swift", size: size, mono: mono)
            let extent = code.intrinsicContentSize
            if extent.width <= 201, extent.height <= 88 { break }
        }
    }
}

private extension Ink {
    var swatch: NSImage {
        NSImage(size: NSSize(width: 24, height: 16), flipped: false) { _ in
            let card = NSBezierPath(roundedRect: NSRect(x: 0.5, y: 0.5, width: 23, height: 15),
                                    xRadius: 4, yRadius: 4)
            colors[0].setFill()
            card.fill()
            colors[1].withAlphaComponent(0.24).setStroke()
            card.stroke()
            for (role, x, y, width) in [(4, 4, 10, 7), (8, 13, 10, 6), (5, 7, 5, 13)] {
                colors[role].setFill()
                NSBezierPath(roundedRect: NSRect(x: x, y: y, width: width, height: 2),
                             xRadius: 1, yRadius: 1).fill()
            }
            return true
        }
    }
}
