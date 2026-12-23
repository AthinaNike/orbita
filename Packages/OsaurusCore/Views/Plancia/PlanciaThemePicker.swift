//
//  PlanciaThemePicker.swift
//  osaurus
//
//  General → Appearance: ORBITA's own five themes as cards that show a
//  small Plancia in each theme's colors. Every other theme (and the user's
//  own) is on the Themes page, opened by the Theme row under it.
//

import SwiftUI

struct PlanciaThemePicker: View {
    @ObservedObject private var themeManager = ThemeManager.shared
    @StateObject private var previews = ThemePreviewCache()
    @Environment(\.theme) private var theme

    private var documents: [ThemeDocument] { ThemePresets.orbitaFamily.map(\.document) }

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 150), spacing: theme.space.s12, alignment: .top)],
            spacing: theme.space.s12
        ) {
            ForEach(ThemePresets.orbitaFamily, id: \.document.id) { entry in
                card(entry.document, summary: entry.summary)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Theme", bundle: .module))
        .task(id: themeManager.systemIncreaseContrast) {
            await previews.refresh(documents, highContrast: themeManager.systemIncreaseContrast)
        }
    }

    private func card(_ document: ThemeDocument, summary: String) -> some View {
        let isActive = themeManager.selectedThemeId == document.id
        let shown = previews.entry(for: document)?.modes.first ?? theme
        let shape = RoundedRectangle(cornerRadius: theme.radius.medium, style: .continuous)
        return Button { themeManager.setActiveTheme(document.id) } label: {
            VStack(alignment: .leading, spacing: theme.space.s0) {
                PlanciaMiniature(palette: PlanciaPalette(shown))
                    .aspectRatio(220 / 116, contentMode: .fit)
                HStack(spacing: theme.space.s8) {
                    VStack(alignment: .leading, spacing: theme.space.s2) {
                        Text(verbatim: document.name)
                            .font(SettingsFont.cardTitle)
                            .foregroundStyle(shown.text.primary)
                        Text(verbatim: summary)
                            .font(SettingsFont.caption)
                            .foregroundStyle(shown.text.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    Spacer(minLength: theme.space.s0)
                    if isActive {
                        Image(systemName: "checkmark")
                            .glyphSize(.caption, weight: .semibold)
                            .foregroundStyle(shown.text.link)
                    }
                }
                .padding(.horizontal, theme.space.s12)
                .padding(.vertical, theme.space.s8)
            }
            .background(shown.surface.canvas)
            .clipShape(shape)
            .overlay(shape.strokeBorder(
                isActive ? theme.border.focus : theme.border.strong,
                lineWidth: isActive ? theme.stroke.focus : theme.stroke.default))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "\(document.name), \(summary)"))
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

/// Home in small: the rail, the orbit with its bodies, and the message box.
/// Drawn on a 220 by 116 board.
private struct PlanciaMiniature: View {
    let palette: PlanciaPalette

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 220, y: size.height / 116)
            let centre = CGPoint(x: 110, y: 46)
            func circle(_ centre: CGPoint, _ radius: CGFloat) -> Path {
                Path(ellipseIn: CGRect(
                    x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
            }
            context.fill(Path(CGRect(x: 0, y: 0, width: 220, height: 116)), with: .color(palette.space))
            context.fill(Path(CGRect(x: 0, y: 0, width: 16, height: 116)), with: .color(palette.active))
            context.stroke(circle(centre, 34), with: .color(palette.accent.opacity(0.5)), lineWidth: 1)
            for index in 0..<5 {
                let angle = (Double(index) * 72 - 90) * .pi / 180
                let body = circle(CGPoint(x: centre.x + cos(angle) * 34, y: centre.y + sin(angle) * 34), 4.5)
                context.fill(body, with: .color(palette.space))
                context.stroke(
                    body, with: .color(index == 1 || index == 4 ? palette.second : palette.accent), lineWidth: 2)
            }
            context.fill(circle(centre, 15), with: .color(palette.active))
            context.stroke(circle(centre, 15), with: .color(palette.accent), lineWidth: 2)
            context.fill(circle(centre, 4), with: .color(palette.accent))
            var dial = Path()
            dial.addArc(
                center: CGPoint(x: 185, y: 40), radius: 13, startAngle: .degrees(120), endAngle: .degrees(390),
                clockwise: false)
            context.stroke(dial, with: .color(palette.second), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
            var lines = Path()
            for (y, width) in [(20.0, 26.0), (29.0, 18.0), (38.0, 22.0)] {
                lines.move(to: CGPoint(x: 28, y: y))
                lines.addLine(to: CGPoint(x: 28 + width, y: y))
            }
            context.stroke(lines, with: .color(palette.accent.opacity(0.6)), lineWidth: 2.5)
            let box = Path(
                roundedRect: CGRect(x: 60, y: 90, width: 100, height: 17), cornerRadius: 6)
            context.fill(box, with: .color(palette.panel))
            context.stroke(box, with: .color(PlanciaPalette.chatLine), lineWidth: 1)
            context.fill(circle(CGPoint(x: 151, y: 98.5), 4.5), with: .color(PlanciaPalette.chatLine))
        }
        .accessibilityHidden(true)
    }
}
