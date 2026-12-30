import AppKit

private final class SettingsWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { performClose(sender) }
}

/// AppDelegate creates this window only the first time Settings is invoked.
@MainActor
final class SettingsController: NSWindowController {
    private let mode = NSSegmentedControl(labels: ["跟随系统", "浅色", "深色"], trackingMode: .selectOne,
                                          target: nil, action: nil)
    private let light = ThemeColumn(dark: false)
    private let dark = ThemeColumn(dark: true)
    private let mono = NSPopUpButton(frame: .zero, pullsDown: false)
    private var fonts = [MonoFont]()
    private let reset = NSButton(title: "恢复默认设置", target: nil, action: nil)

    init() {
        let window = SettingsWindow(contentRect: .zero, styleMask: [.titled, .closable],
                                    backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "设置"
        window.collectionBehavior = [.auxiliary, .fullScreenAuxiliary]
        window.tabbingMode = .disallowed
        window.isRestorable = false
        window.isReleasedWhenClosed = false

        mode.setAccessibilityLabel("外观")
        mono.setAccessibilityLabel("等宽字体")
        mono.toolTip = "用于代码编辑、行号及 Markdown 阅读中的代码"
        mono.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for control in [mode, mono, light.picker, dark.picker, reset] {
            control.target = self
            control.action = #selector(change(_:))
        }
        let header = NSStackView(views: [NSTextField(labelWithString: "外观"), NSView(), mode])
        let fontRow = NSStackView(views: [NSTextField(labelWithString: "等宽字体"), NSView(), mono])
        let themes = NSStackView(views: [light, dark])
        themes.spacing = 16
        themes.distribution = .fillEqually
        let footer = NSStackView(views: [NSView(), reset])
        let form = NSStackView(views: [header, fontRow, themes, footer])
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 20
        form.edgeInsets = NSEdgeInsets(top: 18, left: 22, bottom: 20, right: 22)
        for row in [header, fontRow, themes, footer] {
            row.widthAnchor.constraint(equalToConstant: 474).isActive = true
        }
        mono.widthAnchor.constraint(equalTo: dark.widthAnchor).isActive = true
        reloadFonts()
        NotificationCenter.default.addObserver(self, selector: #selector(reloadFonts),
            name: NSFont.fontSetChangedNotification, object: nil)
        window.contentView = form
        window.setContentSize(form.fittingSize)
        window.center()
        if !DemoSession.enabled { window.setFrameAutosaveName("Leaf.Settings") }
    }

    required init?(coder: NSCoder) { nil }

    @objc private func reloadFonts() {
        fonts = MonoFont.installed()
        mono.removeAllItems()
        mono.addItems(withTitles: fonts.map(\.title))
        var theme = Theme.current
        if !fonts.contains(theme.mono) {
            theme.mono = .system
            theme.apply()
        }
        show(theme)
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
        let name = dark ? "深色主题" : "浅色主题"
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
        let source = "// 深圳湾\nlet tide: Double = 1.42\nlet wind = \"东北\"\nprint(tide, wind)"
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
