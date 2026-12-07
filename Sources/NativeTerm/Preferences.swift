import AppKit
import SwiftTerm

extension Notification.Name {
    static let preferencesDidChange = Notification.Name("NativeTerm.preferencesDidChange")
}

@MainActor
final class Preferences {
    static let shared = Preferences()

    private let configURL: URL

    private enum Keys {
        static let fontName = "font_name"
        static let fontSize = "font_size"
        static let foreground = "foreground"
        static let background = "background"
        static let cursor = "cursor_color"
        static let selection = "selection_color"
        static let scrollbackLines = "scrollback_lines"
        static let alwaysShowVerticalScrollbar = "always_show_vertical_scrollbar"
        static let alwaysShowHorizontalScrollbar = "always_show_horizontal_scrollbar"
        static func ansi(_ index: Int) -> String { "ansi_\(index)" }
    }

    // Defaults
    static let defaultFontName = "Menlo"
    static let defaultFontSize: CGFloat = 13
    static let defaultScrollbackLines = 5000

    static let defaultForeground = "#D8DEE9"
    static let defaultBackground = "#1E1E2E"
    static let defaultCursor = "#F5E0DC"
    static let defaultSelection = "#45475A"
    static let defaultANSI: [String] = [
        "#45475A", // black
        "#F38BA8", // red
        "#A6E3A1", // green
        "#F9E2AF", // yellow
        "#89B4FA", // blue
        "#F5C2E7", // magenta
        "#94E2D5", // cyan
        "#BAC2DE", // white
        "#585B70", // bright black
        "#F38BA8", // bright red
        "#A6E3A1", // bright green
        "#F9E2AF", // bright yellow
        "#89B4FA", // bright blue
        "#F5C2E7", // bright magenta
        "#94E2D5", // bright cyan
        "#A6ADC8"  // bright white
    ]

    var fontName: String { didSet { saveAndNotify() } }
    var fontSize: CGFloat { didSet { saveAndNotify() } }
    var foregroundHex: String { didSet { saveAndNotify() } }
    var backgroundHex: String { didSet { saveAndNotify() } }
    var cursorHex: String { didSet { saveAndNotify() } }
    var selectionHex: String { didSet { saveAndNotify() } }
    var ansiHex: [String] { didSet { saveAndNotify() } }
    var scrollbackLines: Int { didSet { saveAndNotify() } }
    var alwaysShowVerticalScrollbar: Bool { didSet { saveAndNotify() } }
    var alwaysShowHorizontalScrollbar: Bool { didSet { saveAndNotify() } }

    private var isApplying = false

    private init() {
        self.configURL = AppPaths.optionsFileURL

        self.fontName = Self.defaultFontName
        self.fontSize = Self.defaultFontSize
        self.foregroundHex = Self.defaultForeground
        self.backgroundHex = Self.defaultBackground
        self.cursorHex = Self.defaultCursor
        self.selectionHex = Self.defaultSelection
        self.ansiHex = Self.defaultANSI
        self.scrollbackLines = Self.defaultScrollbackLines
        self.alwaysShowVerticalScrollbar = false
        self.alwaysShowHorizontalScrollbar = false

        loadFromDisk()
        // Ensure config file exists with defaults/comments.
        saveToDisk()
    }

    private func saveAndNotify() {
        guard !isApplying else { return }
        saveToDisk()
        NotificationCenter.default.post(name: .preferencesDidChange, object: self)
    }

    func updateWithoutNotify(_ block: (Preferences) -> Void) {
        isApplying = true
        block(self)
        isApplying = false
        saveToDisk()
        NotificationCenter.default.post(name: .preferencesDidChange, object: self)
    }

    func reloadFromDisk() {
        isApplying = true
        loadFromDisk()
        isApplying = false
        NotificationCenter.default.post(name: .preferencesDidChange, object: self)
    }

    // MARK: - Persistence

    private func loadFromDisk() {
        guard let text = try? String(contentsOf: configURL, encoding: .utf8) else { return }
        let values = Self.parse(text)

        if let v = values[Keys.fontName], !v.isEmpty { fontName = v }
        if let v = values[Keys.fontSize], let n = Double(v), n > 0 { fontSize = CGFloat(n) }
        if let v = values[Keys.foreground], NSColor(hex: v) != nil { foregroundHex = v }
        if let v = values[Keys.background], NSColor(hex: v) != nil { backgroundHex = v }
        if let v = values[Keys.cursor], NSColor(hex: v) != nil { cursorHex = v }
        if let v = values[Keys.selection], NSColor(hex: v) != nil { selectionHex = v }
        if let v = values[Keys.scrollbackLines], let n = Int(v), n > 0 { scrollbackLines = n }
        if let v = values[Keys.alwaysShowVerticalScrollbar] { alwaysShowVerticalScrollbar = Self.parseBool(v) }
        if let v = values[Keys.alwaysShowHorizontalScrollbar] { alwaysShowHorizontalScrollbar = Self.parseBool(v) }

        var loadedANSI = ansiHex.count == 16 ? ansiHex : Self.defaultANSI
        var anyANSI = false
        for i in 0..<16 {
            if let v = values[Keys.ansi(i)], NSColor(hex: v) != nil {
                loadedANSI[i] = v
                anyANSI = true
            }
        }
        if anyANSI || values.keys.contains(where: { $0.hasPrefix("ansi_") }) {
            ansiHex = loadedANSI
        }
    }

    private func saveToDisk() {
        let dir = configURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var lines: [String] = []
        lines.append("# NativeTerm options")
        lines.append("# Edit this file and restart NativeTerm (or reopen Settings) to apply manual changes.")
        lines.append("# Colors are hex RGB (#RRGGBB). Booleans: true/false.")
        lines.append("")
        lines.append("[font]")
        lines.append("\(Keys.fontName) = \(fontName)")
        lines.append("\(Keys.fontSize) = \(formatNumber(fontSize))")
        lines.append("")
        lines.append("[colors]")
        lines.append("\(Keys.foreground) = \(foregroundHex)")
        lines.append("\(Keys.background) = \(backgroundHex)")
        lines.append("\(Keys.cursor) = \(cursorHex)")
        lines.append("\(Keys.selection) = \(selectionHex)")
        lines.append("")
        lines.append("[ansi]")
        for i in 0..<16 {
            let value = ansiHex.indices.contains(i) ? ansiHex[i] : Self.defaultANSI[i]
            lines.append("\(Keys.ansi(i)) = \(value)")
        }
        lines.append("")
        lines.append("[scrollbar]")
        lines.append("\(Keys.alwaysShowVerticalScrollbar) = \(alwaysShowVerticalScrollbar)")
        lines.append("\(Keys.alwaysShowHorizontalScrollbar) = \(alwaysShowHorizontalScrollbar)")
        lines.append("# horizontal scrollbar is reserved (terminal grid reflows by width; no horizontal scrolling)")
        lines.append("")
        lines.append("[terminal]")
        lines.append("\(Keys.scrollbackLines) = \(scrollbackLines)")
        lines.append("")

        let text = lines.joined(separator: "\n")
        try? text.write(to: configURL, atomically: true, encoding: .utf8)
    }

    private static func parse(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") { continue }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
            var value = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            // Strip inline comments, but preserve hex colors like #RRGGBB.
            if value.hasPrefix("#") {
                // Keep the hex color token only.
                let token = value.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? value
                value = token
            } else if let range = value.range(of: " #") {
                value = String(value[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
            if !key.isEmpty {
                out[key] = value
            }
        }
        return out
    }

    private static func parseBool(_ value: String) -> Bool {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "true", "yes", "on": return true
        default: return false
        }
    }

    private func formatNumber(_ value: CGFloat) -> String {
        if value.rounded() == value { return String(Int(value)) }
        return String(Double(value))
    }

    // MARK: - Derived values

    var terminalFont: NSFont {
        if let font = NSFont(name: fontName, size: fontSize) {
            return font
        }
        if let menlo = NSFont(name: "Menlo", size: fontSize) {
            return menlo
        }
        return NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
    }

    var foregroundNSColor: NSColor { NSColor(hex: foregroundHex) ?? NSColor(hex: Self.defaultForeground)! }
    var backgroundNSColor: NSColor { NSColor(hex: backgroundHex) ?? NSColor(hex: Self.defaultBackground)! }
    var cursorNSColor: NSColor { NSColor(hex: cursorHex) ?? NSColor(hex: Self.defaultCursor)! }
    var selectionNSColor: NSColor { NSColor(hex: selectionHex) ?? NSColor(hex: Self.defaultSelection)! }

    var ansiColors: [SwiftTerm.Color] {
        let hexes = ansiHex.count == 16 ? ansiHex : Self.defaultANSI
        return hexes.map { hex in
            let ns = NSColor(hex: hex) ?? .white
            let c = ns.usingColorSpace(.sRGB) ?? ns
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c.getRed(&r, green: &g, blue: &b, alpha: &a)
            func clamp(_ v: CGFloat) -> UInt16 { UInt16(min(max(v, 0), 1) * 65535) }
            return SwiftTerm.Color(red: clamp(r), green: clamp(g), blue: clamp(b))
        }
    }

    var shellPath: String {
        ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
    }

    var configFilePath: String { configURL.path }
}

// MARK: - NSColor hex helpers

extension NSColor {
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let value = UInt32(s, radix: 16) else { return nil }
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        self.init(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }

    func toHexString() -> String {
        guard let color = usingColorSpace(.sRGB) else { return "#FFFFFF" }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        let ri = Int(round(min(max(r, 0), 1) * 255))
        let gi = Int(round(min(max(g, 0), 1) * 255))
        let bi = Int(round(min(max(b, 0), 1) * 255))
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }
}
