//
//  ThemePresets.swift
//  osaurus
//
//  Bundled, read-only themes. Each is a preference set run through the same
//  generator as user themes. Osaurus is the default (`activeThemeId == nil`).
//

import Foundation

public enum ThemePresets {
    public static let osaurusID = UUID(uuidString: "6F5A0001-0000-4000-8000-000000000001")!
    public static let graphiteID = UUID(uuidString: "6F5A0001-0000-4000-8000-000000000002")!
    public static let nordID = UUID(uuidString: "6F5A0001-0000-4000-8000-000000000003")!
    public static let paperID = UUID(uuidString: "6F5A0001-0000-4000-8000-000000000004")!
    public static let terminalID = UUID(uuidString: "6F5A0001-0000-4000-8000-000000000005")!
    public static let eclissiID = UUID(uuidString: "6F5A0001-0000-4000-8000-000000000006")!
    public static let abissoID = UUID(uuidString: "6F5A0001-0000-4000-8000-000000000007")!
    public static let tramontoID = UUID(uuidString: "6F5A0001-0000-4000-8000-000000000008")!
    public static let albaID = UUID(uuidString: "6F5A0001-0000-4000-8000-000000000009")!

    private static let shipped = Date(timeIntervalSince1970: 1_793_000_000)

    private static func preset(
        _ id: UUID, _ name: String, appearance: ThemeAppearance = .both, preferences: ThemePreferences
    ) -> ThemeDocument {
        ThemeDocument(
            id: id, name: name, author: "Osaurus", createdAt: shipped, updatedAt: shipped,
            appearance: appearance, preferences: preferences
        )
    }

    /// ORBITA's default look, "Nero e ciano": a dark HUD over deep space.
    /// Cyan for actions, focus and links, amber for the second needle, solid
    /// near-black surfaces with a blue cast. Dark only, so the app always
    /// looks like a control room. It keeps the Osaurus preset id, so a fresh
    /// install (`activeThemeId == nil`) opens on it.
    public static let osaurus = orbita(
        osaurusID, "Orbita", tone: .cool,
        colors: OrbitaThemeColors(
            canvas: "#04070C", sidebar: "#060B12", subtle: "#09111B", raised: "#0A141F", overlay: "#0F1B2A",
            overlayHover: "#16283C", bubble: "#0F2333", selection: "#14405A",
            border: "#16324A", borderStrong: "#2B5674",
            text: "#E6F6FF", textSoft: "#CFE8F5", textSecondary: "#B4CEDE", textTertiary: "#7F9BB0",
            accent: .cyan, second: .amber
        )
    )

    /// "Nero puro e argento".
    public static let eclissi = orbita(
        eclissiID, "Eclissi", tone: .neutral,
        colors: OrbitaThemeColors(
            canvas: "#000000", sidebar: "#0A0B0B", subtle: "#0F1011", raised: "#111213", overlay: "#18191A",
            overlayHover: "#222426", bubble: "#1B1D1F", selection: "#2D3133",
            border: "#282A2D", borderStrong: "#434649",
            text: "#F1F3F4", textSoft: "#E0E2E4", textSecondary: "#C7C9CB", textTertiary: "#95989A",
            accent: .init(base: "#E9EDF0", hover: "#FFFFFF", pressed: "#CBD0D4"), second: .amber
        )
    )

    /// "Blu profondo e azzurro".
    public static let abisso = orbita(
        abissoID, "Abisso", tone: .cool,
        colors: OrbitaThemeColors(
            canvas: "#0E1D3C", sidebar: "#102143", subtle: "#12254D", raised: "#132751", overlay: "#162D5E",
            overlayHover: "#263B67", bubble: "#1C3360", selection: "#1F428A",
            border: "#233F77", borderStrong: "#3B5C9F",
            text: "#EEF3FF", textSoft: "#D5E0F6", textSecondary: "#B9C6E0", textTertiary: "#8F9DBA",
            accent: .init(base: "#8FC2FF", hover: "#B9D9FF", pressed: "#73A8E8"), second: .amber
        )
    )

    /// "Bruno caldo e ambra": the needles swap, amber leads and cyan follows.
    public static let tramonto = orbita(
        tramontoID, "Tramonto", tone: .warm,
        colors: OrbitaThemeColors(
            canvas: "#0F0B07", sidebar: "#140F0A", subtle: "#1D140D", raised: "#20170F", overlay: "#2A1E15",
            overlayHover: "#3B2B1D", bubble: "#322316", selection: "#55371F",
            border: "#47311F", borderStrong: "#6E5037",
            text: "#FBF2EA", textSoft: "#F0E1D4", textSecondary: "#D8C7BA", textTertiary: "#A99686",
            accent: .init(base: "#FFB547", hover: "#FFCB7D", pressed: "#E89C2E"), second: .cyan
        )
    )

    /// "Chiaro e blu", the daylight one: a pale sky, dark blue needles and
    /// darker amber, so text and dials stay readable on white. Light only.
    public static let alba = orbita(
        albaID, "Alba", tone: .cool, appearance: .light,
        colors: OrbitaThemeColors(
            canvas: "#F6F9FC", sidebar: "#E9F0F6", subtle: "#EEF3F8", raised: "#FFFFFF", overlay: "#FFFFFF",
            overlayHover: "#D3E2EE", bubble: "#D9E8F3", selection: "#BFDDF0",
            border: "#C3D3E0", borderStrong: "#7F99AE",
            text: "#0B1B2B", textSoft: "#1D3347", textSecondary: "#3A5267", textTertiary: "#526A7E",
            accent: .init(base: "#00658F", hover: "#004E70", pressed: "#003F5B"),
            second: .init(base: "#A35A00", hover: "#8A4B00", pressed: "#733E00"),
            ink: "#FFFFFF", button: "#E3EDF5"
        )
    )

    /// ORBITA's own five themes, in picker order, with the line under each name.
    static let orbitaFamily: [(document: ThemeDocument, summary: String)] = [
        (osaurus, "Nero e ciano"),
        (eclissi, "Nero puro e argento"),
        (abisso, "Blu profondo e azzurro"),
        (tramonto, "Bruno caldo e ambra"),
        (alba, "Chiaro e blu"),
    ]

    /// The colors that tell one ORBITA theme from another, as `#RRGGBB`.
    private struct OrbitaThemeColors {
        struct Accent {
            let base: String
            let hover: String
            let pressed: String
            static let cyan = Accent(base: "#4FD8FF", hover: "#7DE3FF", pressed: "#2FBDE6")
            static let amber = Accent(base: "#FFB547", hover: "#FFC772", pressed: "#E89C2E")
        }

        let canvas, sidebar, subtle, raised, overlay, overlayHover, bubble, selection: String
        let border, borderStrong: String
        let text, textSoft, textSecondary, textTertiary: String
        let accent: Accent
        /// The second needle: the brand action and the dials' other hand.
        let second: Accent

        /// Text on the accent and second fills: near-black on bright ones,
        /// white on the daylight theme's dark ones.
        var ink = "#05080D"
        /// Secondary buttons, where `overlay` would vanish on a white card.
        var button: String?

        /// Overrides for the one mode the theme supports.
        func tokens(light: Bool) -> [String: ThemeTokenOverride] {
            func only(_ value: JSONValue) -> ThemeTokenOverride {
                light ? ThemeTokenOverride(light: value) : ThemeTokenOverride(dark: value)
            }
            let solid: [String: String] = [
                "color.surface.canvas": canvas,
                "color.surface.sidebar": sidebar,
                "color.surface.subtle": subtle,
                "color.surface.code": subtle,
                "color.surface.raised": raised,
                "color.surface.overlay": overlay,
                "color.surface.disabled": raised,
                "color.chat.assistant.background": subtle,
                "color.chat.user.background": bubble,
                "color.selection.background": selection,
                "color.selection.foreground": text,
                "color.border.default": border,
                "color.border.subtle": bubble,
                "color.border.strong": borderStrong,
                "color.border.focus": accent.base,
                "color.text.primary": text,
                "color.text.secondary": textSecondary,
                "color.text.tertiary": textTertiary,
                "color.text.placeholder": textTertiary,
                "color.text.link": accent.base,
                "color.text.linkHover": accent.hover,
                "color.cursor": accent.base,
                "color.action.primary.default.background": accent.base,
                "color.action.primary.default.foreground": ink,
                "color.action.primary.hover.background": accent.hover,
                "color.action.primary.hover.foreground": ink,
                "color.action.primary.pressed.background": accent.pressed,
                "color.action.primary.pressed.foreground": ink,
                "color.action.brand.default.background": second.base,
                "color.action.brand.default.foreground": ink,
                "color.action.brand.hover.background": second.hover,
                "color.action.brand.hover.foreground": ink,
                "color.action.brand.pressed.background": second.pressed,
                "color.action.brand.pressed.foreground": ink,
                "color.action.secondary.default.background": button ?? overlay,
                "color.action.secondary.default.foreground": textSoft,
                "color.action.secondary.hover.background": overlayHover,
                "color.action.secondary.hover.foreground": text,
                "color.action.secondary.pressed.background": button ?? overlay,
                "color.action.secondary.pressed.foreground": text,
                "material.window.tint": sidebar,
                "material.window.fallback": sidebar,
            ]
            var tokens = solid.mapValues { only(.string($0 + "FF")) }
            // Washes of the accent over whatever is behind them.
            for (key, alpha) in [("hover", "14"), ("pressed", "22"), ("selected", "2E")] {
                tokens["color.surface.\(key)"] = only(.string(accent.base + alpha))
            }
            tokens["font.family.code"] = only(.string("SF Mono"))
            // Instrument panels have tight corners; only the chat is round.
            tokens["radius.medium"] = only(.number(4))
            tokens["radius.large"] = only(.number(4))
            tokens["radius.xlarge"] = only(.number(6))
            tokens["radius.bubble"] = only(.number(20))
            return tokens
        }
    }

    private static func orbita(
        _ id: UUID, _ name: String, tone: ThemeTone, appearance: ThemeAppearance = .dark,
        colors: OrbitaThemeColors
    ) -> ThemeDocument {
        ThemeDocument(
            id: id, name: name, author: "ORBITA", createdAt: shipped, updatedAt: shipped,
            appearance: appearance,
            preferences: ThemePreferences(
                accent: .custom(colors.accent.base), tone: tone, corners: .subtle, transparency: .solid
            ),
            overrides: ThemeOverrides(tokens: colors.tokens(light: appearance == .light))
        )
    }

    /// The monochrome look Osaurus 1.0 shipped with.
    public static let graphite = preset(
        graphiteID, "Graphite", preferences: ThemePreferences(accent: .swatch(.graphite), tone: .neutral)
    )

    public static let nord = preset(nordID, "Nord", preferences: ThemePreferences(accent: .swatch(.blue), tone: .cool))

    public static let paper = preset(
        paperID, "Paper", appearance: .light,
        preferences: ThemePreferences(accent: .swatch(.amber), tone: .warm, corners: .subtle, transparency: .solid)
    )

    public static let terminal = preset(
        terminalID, "Terminal", appearance: .dark,
        preferences: ThemePreferences(
            accent: .swatch(.green), tone: .neutral,
            readability: ThemeReadability(uiFont: "SF Mono")
        )
    )

    public static let all: [ThemeDocument] = [
        osaurus, eclissi, abisso, tramonto, alba, graphite, nord, paper, terminal,
    ]

    public static func preset(id: UUID) -> ThemeDocument? {
        all.first { $0.id == id }
    }

    public static func isPreset(_ id: UUID) -> Bool {
        all.contains { $0.id == id }
    }
}
