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

    private static let shipped = Date(timeIntervalSince1970: 1_793_000_000)

    private static func preset(
        _ id: UUID, _ name: String, appearance: ThemeAppearance = .both, preferences: ThemePreferences
    ) -> ThemeDocument {
        ThemeDocument(
            id: id, name: name, author: "Osaurus", createdAt: shipped, updatedAt: shipped,
            appearance: appearance, preferences: preferences
        )
    }

    /// ORBITA's default look: a dark HUD over deep space. Cyan for actions,
    /// focus and links, amber for brand highlights, solid near-black
    /// surfaces with a blue cast. Dark only, so the app always looks like a
    /// control room. It keeps the Osaurus preset id, so a fresh install
    /// (`activeThemeId == nil`) opens on it.
    public static let osaurus = ThemeDocument(
        id: osaurusID, name: "ORBITA", author: "ORBITA", createdAt: shipped, updatedAt: shipped,
        appearance: .dark,
        preferences: ThemePreferences(
            accent: .custom("#4FD8FF"), tone: .cool, corners: .subtle, transparency: .solid
        ),
        overrides: ThemeOverrides(tokens: orbitaHUDTokens)
    )

    /// Dark-mode token overrides for the ORBITA HUD palette.
    private static let orbitaHUDTokens: [String: ThemeTokenOverride] = {
        let dark: [String: String] = [
            "color.surface.canvas": "#05080DFF",
            "color.surface.sidebar": "#070C14FF",
            "color.surface.subtle": "#09111BFF",
            "color.surface.code": "#09111BFF",
            "color.surface.raised": "#0C1622FF",
            "color.surface.overlay": "#0F1B2AFF",
            "color.surface.disabled": "#0C1622FF",
            "color.surface.hover": "#4FD8FF14",
            "color.surface.pressed": "#4FD8FF22",
            "color.surface.selected": "#4FD8FF2E",
            "color.chat.assistant.background": "#09111BFF",
            "color.chat.user.background": "#0F2333FF",
            "color.selection.background": "#14405AFF",
            "color.selection.foreground": "#E6F6FFFF",
            "color.border.default": "#16324AFF",
            "color.border.subtle": "#0F2333FF",
            "color.border.strong": "#2B5674FF",
            "color.border.focus": "#4FD8FFFF",
            "color.text.primary": "#E6F6FFFF",
            "color.text.secondary": "#B4CEDEFF",
            "color.text.tertiary": "#7F9BB0FF",
            "color.text.placeholder": "#7F9BB0FF",
            "color.text.link": "#4FD8FFFF",
            "color.text.linkHover": "#8BE6FFFF",
            "color.cursor": "#4FD8FFFF",
            "color.action.primary.default.background": "#4FD8FFFF",
            "color.action.primary.default.foreground": "#05080DFF",
            "color.action.primary.hover.background": "#7DE3FFFF",
            "color.action.primary.hover.foreground": "#05080DFF",
            "color.action.primary.pressed.background": "#2FBDE6FF",
            "color.action.primary.pressed.foreground": "#05080DFF",
            "color.action.brand.default.background": "#FFB547FF",
            "color.action.brand.default.foreground": "#05080DFF",
            "color.action.brand.hover.background": "#FFC772FF",
            "color.action.brand.hover.foreground": "#05080DFF",
            "color.action.brand.pressed.background": "#E89C2EFF",
            "color.action.brand.pressed.foreground": "#05080DFF",
            "color.action.secondary.default.background": "#0F1B2AFF",
            "color.action.secondary.default.foreground": "#CFE8F5FF",
            "color.action.secondary.hover.background": "#16283CFF",
            "color.action.secondary.hover.foreground": "#E6F6FFFF",
            "color.action.secondary.pressed.background": "#0F1B2AFF",
            "color.action.secondary.pressed.foreground": "#E6F6FFFF",
            "material.window.tint": "#05080DFF",
            "material.window.fallback": "#05080DFF",
        ]
        var tokens = dark.mapValues { ThemeTokenOverride(dark: .string($0)) }
        tokens["font.family.code"] = ThemeTokenOverride(dark: .string("SF Mono"))
        return tokens
    }()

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

    public static let all: [ThemeDocument] = [osaurus, graphite, nord, paper, terminal]

    public static func preset(id: UUID) -> ThemeDocument? {
        all.first { $0.id == id }
    }

    public static func isPreset(_ id: UUID) -> Bool {
        all.contains { $0.id == id }
    }
}
