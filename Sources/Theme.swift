@preconcurrency import AppKit

// Canvas, text, selection, accent, keyword, string, literal, comment, type.
// See Resources/Theme-Licenses.txt for source palettes and adaptations.
struct Ink {
    let name: String
    let colors: [NSColor]
    let isDark: Bool

    private init(_ name: String, _ hex: [Int]) {
        precondition(hex.count == 9)
        self.name = name
        colors = hex.map { n in
            NSColor(srgbRed: CGFloat(n >> 16) / 255, green: CGFloat((n >> 8) & 255) / 255,
                    blue: CGFloat(n & 255) / 255, alpha: 1)
        }
        isDark = colors[0].brightnessComponent < 0.5
    }

    var appearance: NSAppearance? { NSAppearance(named: isDark ? .darkAqua : .aqua) }

    // Existing preferences use one-based menu tags. Append new
    // entries here and arrange the menu separately. Zero follows macOS.
    static let dawn = 4, dusk = 5
    static let all = [
        Ink(String(localized: "Cloud"), [0xFCFCFD, 0x252A33, 0xCFE5FF, 0x0B60C4, 0x6839B4, 0x167147, 0xA24910, 0x656A78, 0x08737C]),
        Ink(String(localized: "Parchment"), [0xFBF6EA, 0x353129, 0xF3DDB0, 0x94501A, 0x86436A, 0x436827, 0x115F88, 0x6E6556, 0x056968]),
        Ink(String(localized: "Midnight"), [0x191B22, 0xE6E8F0, 0x364873, 0x87B9FF, 0xD5A5FF, 0x91D6AC, 0xFFB482, 0x9EA6B9, 0x80D5E2]),
        Ink(String(localized: "Pine"), [0x112523, 0xE0F0EA, 0x285953, 0x69DED0, 0xE3BCFF, 0xCCD88F, 0xFFBB8F, 0x93B3AB, 0x88C5F8]),

        Ink(String(localized: "Leaf Dawn"), [0xFAF9F6, 0x232522, 0xBEE3D7, 0x006D59, 0x6945A2, 0x346833, 0xA0441F, 0x62665F, 0x1B607E]),
        Ink(String(localized: "Leaf Dusk"), [0x191B1A, 0xEAEAE4, 0x2D554D, 0x7EDCC0, 0xC8AFF4, 0xB7D99A, 0xF4B782, 0x9CABA2, 0x8DCCE3]),
        Ink("GitHub Light", [0xFFFFFF, 0x1F2328, 0xBBDFFF, 0x0969DA, 0xCF222E, 0x0A3069, 0x0550AE, 0x59636E, 0x6639BA]),
        Ink("GitHub Dark", [0x0D1117, 0xF0F6FC, 0x1E4273, 0x4493F8, 0xFF7B72, 0xA5D6FF, 0x79C0FF, 0x9198A1, 0xD2A8FF]),
        Ink("Catppuccin Latte", [0xEFF1F5, 0x4C4F69, 0xD2D5DD, 0x195BD9, 0x8235E0, 0x307323, 0xAD4907, 0x60647E, 0x81580E]),
        Ink("Catppuccin Mocha", [0x1E1E2E, 0xCDD6F4, 0x3B3D4F, 0x89B4FA, 0xCBA6F7, 0xA6E3A1, 0xFAB387, 0x9399B2, 0xF9E2AF]),
        Ink("Dracula", [0x282A36, 0xF8F8F2, 0x44475A, 0xBD93F9, 0xFF79C6, 0xF1FA8C, 0xFFB86C, 0x9DADE0, 0x8BE9FD]),
        Ink("Nord", [0x2E3440, 0xD8DEE9, 0x434C5E, 0x88C0D0, 0x8FB0D1, 0xA3BE8C, 0xC79FC1, 0x9EACC2, 0x8FBCBB]),
        Ink("Solarized Light", [0xFDF6E3, 0x52686F, 0xEEE8D5, 0x196BA0, 0x626E00, 0x1C736F, 0xA75300, 0x586E75, 0x565EB1]),
        Ink("Solarized Dark", [0x002B36, 0x93A1A1, 0x073642, 0x45A2DF, 0x9AAA16, 0x3CADA4, 0xD49D1A, 0x879DA0, 0xA099E6])
    ]
}

extension Notification.Name {
    static let leafTheme = Notification.Name("LeafPaletteDidChange")
}

/// Only names cross the boundary to the background Markdown renderer.
struct MonoFont: Equatable, Sendable {
    let name: String?
    let title: String
    static let system = MonoFont(name: nil, title: String(localized: "System Monospaced"))

    @MainActor static func installed(named preferred: String? = nil) -> [MonoFont] {
        let manager = NSFontManager.shared
        let available = manager.availableFontNames(with: .fixedPitchFontMask) ?? []
        let names = preferred.map { preferred in available.filter { $0 == preferred } } ?? available
        let families = Set(names.compactMap { NSFont(name: $0, size: 16)?.familyName })
        return [.system] + families.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.compactMap { family in
            guard let font = manager.font(withFamily: family, traits: .fixedPitchFontMask, weight: 5, size: 16),
                  names.contains(font.fontName), font.isFixedPitch else { return nil }
            // A few CJK families advertise fixed pitch but vary the Latin advances.
            let widths = ["i", "M", "0", " "].map { ($0 as NSString).size(withAttributes: [.font: font]).width }
            guard let low = widths.min(), let high = widths.max(), low > 0, high - low < 0.05 else { return nil }
            return MonoFont(name: font.fontName, title: family)
        }
    }

    func font(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        guard let name, let face = NSFont(name: name, size: size) else {
            return .monospacedSystemFont(ofSize: size, weight: weight)
        }
        if weight >= .semibold,
           let bold = CTFontCreateCopyWithSymbolicTraits(face, size, nil, .boldTrait, .boldTrait),
           (bold as NSFont).isFixedPitch { return bold as NSFont }
        return face
    }
}

struct Theme: Equatable {
    enum Mode: Int { case system, light, dark }
    var mode = Mode.system
    var light = Ink.dawn
    var dark = Ink.dusk
    var mono = MonoFont.system

    init() {}

    @MainActor init(defaults: UserDefaults) {
        // A stale font name must never trigger a system font download.
        if let name = defaults.string(forKey: "monoFont") {
            mono = MonoFont.installed(named: name).last ?? .system
        }
        func preferred(_ dark: Bool) -> Int {
            let value = defaults.integer(forKey: dark ? "darkTheme" : "lightTheme")
            if (1...Ink.all.count).contains(value), Ink.all[value - 1].isDark == dark { return value - 1 }
            if let alternate = defaults.object(forKey: dark ? "darkAlt" : "lightAlt") as? Bool {
                return (dark ? 2 : 0) + (alternate ? 1 : 0)
            }
            return dark ? Ink.dusk : Ink.dawn
        }
        light = preferred(false)
        dark = preferred(true)
        let tag = defaults.integer(forKey: "themeChoice")
        guard (1...Ink.all.count).contains(tag) else { return }
        if Ink.all[tag - 1].isDark { dark = tag - 1; mode = .dark }
        else { light = tag - 1; mode = .light }
    }

    private var fixed: Int? {
        switch mode {
        case .system: nil
        case .light: light
        case .dark: dark
        }
    }
    var appearance: NSAppearance? { fixed.flatMap { Ink.all[$0].appearance } }

    func ink(for appearance: NSAppearance) -> Ink {
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return Ink.all[isDark ? dark : light]
    }
    func save(to defaults: UserDefaults) {
        defaults.set(mono.name, forKey: "monoFont")
        defaults.set(light + 1, forKey: "lightTheme")
        defaults.set(dark + 1, forKey: "darkTheme")
        defaults.set(fixed.map { $0 + 1 } ?? 0, forKey: "themeChoice")
    }

    @MainActor static private(set) var current = Theme(defaults: .standard)
    @MainActor func apply() {
        Self.current = self
        NSApp.appearance = appearance
        NotificationCenter.default.post(name: .leafTheme, object: nil)
    }
}
