//
//  OfficeTheme.swift
//  osaurus
//
//  The look of every Word / PowerPoint file ORBITA makes: a palette, two
//  fonts and a few derived colours. Sober, neutral presets; `sobrio` is
//  the default when the model passes nothing. Any preset can be adjusted
//  with explicit colours and fonts, which is how the user's own style
//  ("usa il blu della mia azienda, font Georgia") reaches the file: the
//  Ufficio agent passes it in `theme` on every call.
//

import Foundation

struct OfficeTheme: Equatable, Sendable {
    var name: String
    /// Strong fills: cover background, table header, first chart series.
    var primary: String
    /// Small highlights: bars, numbers, bullets, icons.
    var accent: String
    var background: String
    var text: String
    /// Headings and slide titles on `background`.
    var heading: String
    var muted: String
    /// Card / band fill, a step away from `background`.
    var surface: String
    var line: String
    var headingFont: String
    var bodyFont: String
    var chartColors: [String]

    /// Text colour on `primary`.
    var onPrimary: String { OfficeColor.luminance(primary) < 0.5 ? "FFFFFF" : "1F2328" }
    /// Secondary text on `primary`.
    var onPrimaryMuted: String { OfficeColor.mix(onPrimary, primary, 0.28) }
    var isDark: Bool { OfficeColor.luminance(background) < 0.4 }
    /// A colour for icons and marks drawn straight on `background` / `surface`.
    var mark: String { isDark && OfficeColor.luminance(primary) < 0.2 ? accent : primary }

    /// Chart colour `index`, cycling, then lightened on the second lap.
    func chartColor(_ index: Int) -> String {
        let base = chartColors[index % chartColors.count]
        let lap = index / chartColors.count
        return lap == 0 ? base : OfficeColor.mix(base, background, min(0.6, 0.3 * Double(lap)))
    }

    // MARK: Presets

    static let presetNames = ["sobrio", "grafite", "blu", "salvia", "terracotta", "classico", "notte"]

    static let presetSummary =
        "sobrio (default: navy and bronze on white), grafite (charcoal, minimal), blu (corporate blue), salvia (sage green), terracotta (warm clay), classico (black and burgundy, serif titles), notte (dark background)"

    static let `default` = preset("sobrio")!

    static func preset(_ name: String) -> OfficeTheme? {
        switch name.lowercased().trimmingCharacters(in: .whitespaces) {
        case "sobrio", "default", "neutro", "neutral":
            return light(
                "sobrio", primary: "1F3A5F", accent: "B08D57", heading: "1F3A5F", font: "Avenir Next",
                charts: ["1F3A5F", "B08D57", "6F8FA6", "A7B4C2", "4A4F57", "D9C7A7"])
        case "grafite", "graphite", "minimal":
            return light(
                "grafite", primary: "2D3138", accent: "5F8A9B", heading: "2D3138", font: "Helvetica Neue",
                charts: ["2D3138", "5F8A9B", "9AA4AE", "C3CAD1", "6B7178", "8FB3C0"])
        case "blu", "blue", "corporate":
            return light(
                "blu", primary: "1D4E89", accent: "3C8DD9", heading: "1D4E89", font: "Avenir Next",
                charts: ["1D4E89", "3C8DD9", "8DB8E3", "5B6B7F", "B9C6D3", "2C7A7B"])
        case "salvia", "sage", "verde", "green":
            return light(
                "salvia", primary: "3E5C4D", accent: "A0A77C", heading: "3E5C4D", font: "Avenir Next",
                charts: ["3E5C4D", "A0A77C", "7E9C8E", "C8CDB5", "5B6159", "D6B98C"])
        case "terracotta", "caldo", "warm":
            return light(
                "terracotta", primary: "7A3E2E", accent: "D08C60", heading: "7A3E2E", font: "Avenir Next",
                charts: ["7A3E2E", "D08C60", "B5A48F", "8C6E5D", "E3C9A8", "5E5A55"])
        case "classico", "classic", "elegante":
            var theme = light(
                "classico", primary: "26262B", accent: "8B1E3F", heading: "26262B", font: "Helvetica Neue",
                charts: ["26262B", "8B1E3F", "8C8C94", "C9A9B3", "55555D", "D5D5DA"])
            theme.headingFont = "Georgia"
            return theme
        case "notte", "scuro", "dark", "night":
            return OfficeTheme(
                name: "notte", primary: "24344D", accent: "E0B15C", background: "12161D", text: "E7EAEE",
                heading: "F5F6F8", muted: "9AA3AF", surface: "1C222C", line: "2E3644",
                headingFont: "Avenir Next", bodyFont: "Avenir Next",
                chartColors: ["E0B15C", "6FA3D9", "9AA3AF", "D97B66", "7FBF9E", "C7B8E8"])
        default:
            return nil
        }
    }

    private static func light(
        _ name: String, primary: String, accent: String, heading: String, font: String, charts: [String]
    ) -> OfficeTheme {
        OfficeTheme(
            name: name, primary: primary, accent: accent, background: "FFFFFF", text: "1F2328",
            heading: heading, muted: "5F6670", surface: OfficeColor.mix(primary, "FFFFFF", 0.95),
            line: "DFE3E8", headingFont: font, bodyFont: font, chartColors: charts)
    }

    // MARK: Arguments

    static let keys = [
        "preset", "primary_color", "accent_color", "background_color", "text_color", "heading_font", "body_font",
    ]

    /// Builds the theme from the tool's `theme` object (every key optional).
    static func resolve(_ raw: Any?, field: String = "theme") throws -> OfficeTheme {
        guard let raw, !(raw is NSNull) else { return .default }
        if let name = raw as? String {
            guard let theme = preset(name) else { throw unknownPreset(name, field: field) }
            return theme
        }
        guard let dict = raw as? [String: Any] else {
            throw OfficeContentError(
                "`\(field)` must be an object such as {\"preset\": \"sobrio\", \"primary_color\": \"#1F3A5F\"}.",
                field: field)
        }
        var theme = OfficeTheme.default
        if let name = dict["preset"] as? String, !name.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let found = preset(name) else { throw unknownPreset(name, field: "\(field).preset") }
            theme = found
        }
        func color(_ key: String) throws -> String? {
            guard let value = dict[key] as? String, !value.trimmingCharacters(in: .whitespaces).isEmpty else {
                return nil
            }
            guard let hex = OfficeColor.hex(value) else {
                throw OfficeContentError(
                    "`\(field).\(key)` must be a colour such as \"#1F3A5F\" (got \"\(value)\").",
                    field: "\(field).\(key)", expected: "a #RRGGBB colour")
            }
            return hex
        }
        if let primary = try color("primary_color") {
            theme.primary = primary
            theme.heading = OfficeColor.luminance(primary) < 0.75 ? primary : theme.heading
            theme.chartColors[0] = primary
            if !theme.isDark { theme.surface = OfficeColor.mix(primary, theme.background, 0.95) }
        }
        if let accent = try color("accent_color") {
            theme.accent = accent
            theme.chartColors[1] = accent
        }
        if let background = try color("background_color") {
            theme.background = background
            let dark = OfficeColor.luminance(background) < 0.4
            if dark {
                theme.text = "E7EAEE"
                theme.heading = OfficeColor.luminance(theme.heading) < 0.5 ? "F5F6F8" : theme.heading
            } else if theme.name == "notte" {
                theme.text = "1F2328"
                theme.heading = theme.primary
            }
            theme.muted = OfficeColor.mix(theme.text, background, 0.42)
            theme.surface = OfficeColor.mix(dark ? "FFFFFF" : theme.primary, background, dark ? 0.94 : 0.95)
            theme.line = OfficeColor.mix(theme.text, background, dark ? 0.82 : 0.86)
        }
        if let text = try color("text_color") {
            theme.text = text
            theme.muted = OfficeColor.mix(text, theme.background, 0.4)
        }
        for key in ["heading_font", "body_font"] {
            guard let value = dict[key] as? String else { continue }
            let font = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !font.isEmpty else { continue }
            guard font.count <= 64, !font.contains(where: { "<>&\"".contains($0) }) else {
                throw OfficeContentError("`\(field).\(key)` must be a font name such as \"Georgia\".", field: "\(field).\(key)")
            }
            if key == "heading_font" { theme.headingFont = font } else { theme.bodyFont = font }
        }
        return theme
    }

    private static func unknownPreset(_ name: String, field: String) -> OfficeContentError {
        OfficeContentError(
            "Unknown theme preset \"\(name)\".", field: field, expected: presetNames.joined(separator: ", "))
    }
}

enum OfficeColor {
    /// `#1f3a5f`, `1F3A5F`, `#abc` or a few colour names → `RRGGBB`.
    static func hex(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let named = names[value] { return named }
        if value.hasPrefix("#") { value.removeFirst() }
        if value.count == 3 { value = value.map { "\($0)\($0)" }.joined() }
        guard value.count == 6, value.allSatisfy(\.isHexDigit) else { return nil }
        return value.uppercased()
    }

    private static let names: [String: String] = [
        "nero": "000000", "black": "000000", "bianco": "FFFFFF", "white": "FFFFFF",
        "blu": "1D4E89", "blue": "1D4E89", "navy": "1F3A5F", "rosso": "B3261E", "red": "B3261E",
        "verde": "2E7D4F", "green": "2E7D4F", "grigio": "6B7178", "gray": "6B7178", "grey": "6B7178",
        "arancione": "D9822B", "orange": "D9822B", "giallo": "E0B15C", "yellow": "E0B15C",
        "viola": "6B4C9A", "purple": "6B4C9A", "bordeaux": "8B1E3F", "oro": "B08D57", "gold": "B08D57",
        "azzurro": "3C8DD9", "teal": "2C7A7B", "rosa": "D46A8C", "pink": "D46A8C", "beige": "D9C7A7",
    ]

    static func components(_ hex: String) -> (Double, Double, Double) {
        let value = Int(hex, radix: 16) ?? 0
        return (Double((value >> 16) & 0xFF), Double((value >> 8) & 0xFF), Double(value & 0xFF))
    }

    /// `a` blended toward `b` by `t` (0 = a, 1 = b).
    static func mix(_ a: String, _ b: String, _ t: Double) -> String {
        let (r1, g1, b1) = components(a)
        let (r2, g2, b2) = components(b)
        func c(_ x: Double, _ y: Double) -> Int { Int((x + (y - x) * t).rounded()).clamped(0, 255) }
        return String(format: "%02X%02X%02X", c(r1, r2), c(g1, g2), c(b1, b2))
    }

    /// Relative luminance, 0 (black) … 1 (white).
    static func luminance(_ hex: String) -> Double {
        let (r, g, b) = components(hex)
        func lin(_ v: Double) -> Double {
            let s = v / 255
            return s <= 0.03928 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }
}

extension Int {
    fileprivate func clamped(_ low: Int, _ high: Int) -> Int { Swift.min(high, Swift.max(low, self)) }
}
