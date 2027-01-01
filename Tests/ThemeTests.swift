import AppKit
import Testing
@testable import Leaf

@MainActor struct ThemeTests {
    @Test func automaticAppearancePreservesBothChoicesAndOldPreferences() throws {
        let suite = "LeafTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let light = try #require(NSAppearance(named: .aqua))
        let dark = try #require(NSAppearance(named: .darkAqua))
        func pair() -> [String] {
            let theme = Theme(defaults: defaults)
            return [light, dark].map { theme.ink(for: $0).name }
        }
        #expect(Theme(defaults: defaults) == Theme())
        #expect(pair() == [Ink.all[Ink.dawn].name, Ink.all[Ink.dusk].name])
        defaults.set(false, forKey: "lightAlt")
        defaults.set(true, forKey: "darkAlt")
        #expect(pair() == [Ink.all[0].name, Ink.all[3].name])
        defaults.set(3, forKey: "themeChoice")
        #expect(Theme(defaults: defaults).mode == .dark)
        #expect(pair() == [Ink.all[0].name, Ink.all[2].name])
        defaults.set(Int.min, forKey: "themeChoice")
        defaults.set(Int.min, forKey: "lightTheme")
        defaults.set(1, forKey: "darkTheme")
        #expect(pair() == [Ink.all[0].name, Ink.all[3].name])
        var theme = Theme(defaults: defaults)
        for (index, ink) in Ink.all.enumerated() {
            let previous = pair()
            if ink.isDark { theme.dark = index } else { theme.light = index }
            theme.mode = ink.isDark ? .dark : .light
            theme.save(to: defaults)
            #expect(defaults.integer(forKey: "themeChoice") == index + 1)
            #expect(Theme(defaults: defaults) == theme)
            #expect(theme.appearance?.name == (ink.isDark ? .darkAqua : .aqua))
            theme.mode = .system
            theme.save(to: defaults)
            #expect(defaults.integer(forKey: "themeChoice") == 0)
            #expect(Theme(defaults: defaults).appearance == nil)
            #expect(pair() == (ink.isDark ? [previous[0], ink.name] : [ink.name, previous[1]]))
        }
        Theme().save(to: defaults)
        #expect(Theme(defaults: defaults) == Theme())
    }

    @Test func settingsHaveOnePickerForEachAppearance() throws {
        _ = NSApplication.shared
        let controller = SettingsController()
        let window = try #require(controller.window)
        defer { controller.close() }
        #expect(window.styleMask.contains(.closable))
        #expect(window.styleMask.intersection([.resizable, .miniaturizable]).isEmpty)
        #expect(window.tabbingMode == .disallowed)
        #expect(window.collectionBehavior.contains(.auxiliary))
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { descendants($0) } }
        let views = descendants(try #require(window.contentView))
        let language = try #require(views.compactMap { $0 as? NSButton }.first {
            $0.title == String(localized: "Language & Region…")
        })
        #expect(language.isEnabled && language.action != nil)
        #expect(language.toolTip?.contains("Leaf") == true)
        let mode = try #require(views.compactMap { $0 as? NSSegmentedControl }.first)
        #expect(mode.segmentCount == 3)
        #expect(mode.selectedSegment == Theme.current.mode.rawValue)
        var pickers = views.compactMap { $0 as? NSPopUpButton }
        try #require(pickers.count == 3)
        let fonts = pickers.removeFirst()
        #expect(fonts.itemTitles == MonoFont.installed().map(\.title))
        #expect(fonts.titleOfSelectedItem == Theme.current.mono.title)
        #expect(pickers[0].selectedTag() == Theme.current.light)
        #expect(pickers[1].selectedTag() == Theme.current.dark)
        for (index, picker) in pickers.enumerated() {
            let items = picker.itemArray
            #expect(items.first?.tag == (index == 0 ? Ink.dawn : Ink.dusk))
            #expect(items.count == Ink.all.filter { $0.isDark == (index == 1) }.count)
            for item in items {
                let ink = Ink.all[item.tag]
                #expect(ink.name == item.title)
                #expect(ink.isDark == (index == 1))
                #expect(item.image != nil)
                #if compiler(>=6.4)
                if #available(macOS 27, *) { #expect(item.preferredImageVisibility == .visible) }
                #endif
            }
        }
        #expect(Set(pickers.flatMap { $0.itemArray.map(\.tag) }) == Set(Ink.all.indices))
    }

    @Test func monospacedChoicesRoundTripAndRejectUnavailableOrProportionalFaces() throws {
        _ = NSApplication.shared
        let suite = "LeafTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fonts = MonoFont.installed()
        #expect(fonts.first == .system)
        #expect(Set(fonts.map(\.title)).count == fonts.count)
        #expect(fonts.count > 1)
        for mono in fonts {
            var theme = Theme()
            theme.mono = mono
            theme.save(to: defaults)
            #expect(Theme(defaults: defaults) == theme)
            let face = mono.font(size: 17)
            #expect(face.isFixedPitch)
            #expect(face.pointSize == 17)
            if let name = mono.name { #expect(face.fontName == name) }
            let narrow = ("iiii" as NSString).size(withAttributes: [.font: face]).width
            let wide = ("MMMM" as NSString).size(withAttributes: [.font: face]).width
            #expect(abs(narrow - wide) < 0.25)
        }
        for invalid in ["Helvetica", "Leaf-Missing-\(UUID().uuidString)"] {
            defaults.set(invalid, forKey: "monoFont")
            #expect(Theme(defaults: defaults).mono == .system)
        }
        Theme().save(to: defaults)
        #expect(defaults.object(forKey: "monoFont") == nil)
    }

    @Test func changingMonoFontKeepsZoomSelectionAndUndo() throws {
        let text = "let value = 1\nprint(value)"
        let (window, editor) = try openEditor("swift", text)
        defer { window.close() }
        window.makeFirstResponder(editor)
        let manager = try #require(editor.undoManager)
        let zoom = NSMenuItem()
        zoom.tag = 1
        editor.scaleText(zoom)
        manager.beginUndoGrouping()
        editor.insertText("2", replacementRange: NSRange(location: 12, length: 1))
        editor.breakUndoCoalescing()
        manager.endUndoGrouping()
        let selection = NSRange(location: 4, length: 5)
        editor.setSelectedRange(selection)
        var theme = Theme()
        for mono in MonoFont.installed().dropFirst() + [.system] {
            theme.mono = mono
            editor.applyInk(theme)
            #expect(editor.selectedRange() == selection)
            #expect(editor.font?.fontName == mono.font(size: 17).fontName)
            #expect(editor.font?.pointSize == 17)
            #expect((editor.typingAttributes[.font] as? NSFont)?.fontName == editor.font?.fontName)
            #expect(editor.string.hasPrefix("let value = 2"))
        }
        manager.undo()
        #expect(editor.string == text)
        #expect(editor.textLayoutManager != nil)
    }

    @Test func rulerFollowsDigitCountAfterFontChange() async throws {
        let (window, editor) = try openEditor("swift", String(repeating: "\n", count: 9_998))
        defer { window.close() }
        var theme = Theme()
        theme.mono = try #require(MonoFont.installed().first { $0.name != nil })
        editor.applyInk(theme)
        let zoom = NSMenuItem()
        zoom.tag = 4
        editor.scaleText(zoom)
        let ruler = try #require(editor.enclosingScrollView?.verticalRulerView)
        let width = ruler.ruleThickness
        let offset = NSRange(location: 0, length: 0)
        editor.insertText("\n", replacementRange: offset)
        for _ in 0..<100 where ruler.ruleThickness == width { try await Task.sleep(for: .milliseconds(5)) }
        #expect(editor.lines.count == 10_000)
        #expect(ruler.ruleThickness > width)
        editor.insertText("", replacementRange: NSRange(location: 0, length: 1))
        for _ in 0..<100 where ruler.ruleThickness != width { try await Task.sleep(for: .milliseconds(5)) }
        #expect(editor.lines.count == 9_999)
        #expect(ruler.ruleThickness == width)
    }

    @Test func textAndCodeStayLegible() {
        func luminance(_ rgb: [CGFloat]) -> Double {
            zip(rgb, [0.2126, 0.7152, 0.0722]).reduce(0.0) { sum, pair in
                let x = Double(pair.0)
                return sum + pair.1 * (x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4))
            }
        }
        func contrast(_ a: Double, _ b: Double) -> Double {
            (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }
        for ink in Ink.all {
            let colors = ink.colors.map { [$0.redComponent, $0.greenComponent, $0.blueComponent] }
            let block = zip(colors[0], colors[1]).map { $0 * 0.935 + $1 * 0.065 }
            #expect(contrast(luminance(colors[1]), luminance(colors[2])) >= 4.5, "\(ink.name) selection")
            for role in colors.indices where role != 0 && role != 2 {
                for surface in [colors[0], block] {
                    #expect(contrast(luminance(colors[role]), luminance(surface)) >= 4.5, "\(ink.name) role \(role)")
                }
            }
        }
    }
}
