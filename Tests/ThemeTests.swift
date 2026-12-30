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
        #expect(pair() == ["Leaf 晨光", "Leaf 暮色"])
        defaults.set(false, forKey: "lightAlt")
        defaults.set(true, forKey: "darkAlt")
        #expect(pair() == ["云白", "深松"])
        defaults.set(3, forKey: "themeChoice")
        #expect(Theme(defaults: defaults).mode == .dark)
        #expect(pair() == ["云白", "墨夜"])
        defaults.set(Int.min, forKey: "themeChoice")
        defaults.set(Int.min, forKey: "lightTheme")
        defaults.set(1, forKey: "darkTheme")
        #expect(pair() == ["云白", "深松"])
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
        let mode = try #require(views.compactMap { $0 as? NSSegmentedControl }.first)
        #expect(mode.segmentCount == 3)
        #expect(mode.selectedSegment == Theme.current.mode.rawValue)
        let pickers = views.compactMap { $0 as? NSPopUpButton }
        try #require(pickers.count == 2)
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
