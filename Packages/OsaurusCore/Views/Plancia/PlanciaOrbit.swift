//
//  PlanciaOrbit.swift
//  osaurus
//
//  The centre of Home: VEGA with its ticked glow ring, and the agents on
//  the orbit around it. A click opens a new chat with that agent. The
//  drawing is laid out for a 580-point square and scales with `side`.
//

import SwiftUI

struct PlanciaOrbit: View {
    static let designSide: CGFloat = 580
    static let orbitRadius: CGFloat = 222
    /// Past this many bodies the names would collide, so the last place on
    /// the orbit opens the full list instead.
    static let capacity = 9

    let vega: Agent
    let squad: [Agent]
    let side: CGFloat
    let onOpen: (Agent) -> Void
    let onShowAll: () -> Void
    let onCreate: () -> Void

    @Environment(\.theme) private var theme

    /// What sits on the orbit: the agents, then "and N more" when they do
    /// not all fit.
    static func layout(count: Int) -> (shown: Int, hidden: Int) {
        count <= capacity ? (count, 0) : (capacity - 1, count - capacity + 1)
    }

    /// Where body `index` of `total` sits, clockwise from the top.
    static func position(_ index: Int, of total: Int, side: CGFloat) -> CGPoint {
        let angle = Double(index) / Double(max(total, 1)) * 2 * .pi - .pi / 2
        let radius = orbitRadius * side / designSide
        return CGPoint(x: side / 2 + cos(angle) * radius, y: side / 2 + sin(angle) * radius)
    }

    var body: some View {
        let palette = PlanciaPalette(theme)
        let scale = side / Self.designSide
        let layout = Self.layout(count: squad.count)
        let total = layout.shown + (layout.hidden > 0 || squad.isEmpty ? 1 : 0)
        ZStack {
            Circle()
                .stroke(palette.ring, lineWidth: 1.5)
                .frame(width: 2 * Self.orbitRadius * scale, height: 2 * Self.orbitRadius * scale)
            PlanciaRing(palette: palette)
                .frame(width: 292 * scale, height: 292 * scale)
            Button { onOpen(vega) } label: {
                avatar(vega, diameter: 180 * scale)
                    .shadow(color: palette.accent.opacity(palette.isDark ? 0.35 : 0.2), radius: 35 * scale)
            }
            .buttonStyle(.plain)
            .help(Text(verbatim: "Nuova chat con \(vega.displayName)"))
            .accessibilityLabel(Text(verbatim: "Nuova chat con \(vega.displayName)"))

            ForEach(Array(squad.prefix(layout.shown).enumerated()), id: \.element.id) { index, agent in
                PlanciaSatellite(name: agent.displayName, palette: palette, scale: scale) {
                    onOpen(agent)
                } picture: {
                    avatar(agent, diameter: 74 * scale)
                }
                .help(agent.description)
                .position(Self.position(index, of: total, side: side))
            }
            if layout.hidden > 0 {
                PlanciaSatellite(
                    name: layout.hidden == 1 ? "un altro" : "altri \(layout.hidden)", palette: palette, scale: scale,
                    action: onShowAll
                ) { symbol("ellipsis", palette: palette, scale: scale) }
                .position(Self.position(total - 1, of: total, side: side))
            } else if squad.isEmpty {
                PlanciaSatellite(name: "Nuovo agente", palette: palette, scale: scale, action: onCreate) {
                    symbol("plus", palette: palette, scale: scale)
                }
                .position(Self.position(0, of: total, side: side))
            }
        }
        .frame(width: side, height: side)
    }

    private func avatar(_ agent: Agent, diameter: CGFloat) -> some View {
        AgentAvatarView(
            mascotId: agent.avatar,
            name: agent.displayName,
            tint: theme.dataInk(seed: agent.name),
            diameter: diameter,
            customImageURL: agent.customAvatarURL,
            monogramFontSize: diameter * 0.38,
            borderWidth: 0,
            bleedsToEdge: true,
            followsLibrarySize: false)
    }

    private func symbol(_ name: String, palette: PlanciaPalette, scale: CGFloat) -> some View {
        Image(systemName: name)
            .font(.system(size: 24 * scale))
            .foregroundStyle(palette.accent)
            .frame(width: 74 * scale, height: 74 * scale)
            .background(palette.panel, in: Circle())
            .overlay(Circle().strokeBorder(palette.ring, lineWidth: 1.5))
    }
}

/// One body on the orbit: its picture and its name on a patch of sky, so the
/// orbit's line never runs through them.
private struct PlanciaSatellite<Picture: View>: View {
    let name: String
    let palette: PlanciaPalette
    let scale: CGFloat
    let action: () -> Void
    @ViewBuilder let picture: Picture
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                picture
                    .padding(8 * scale)
                    .background(palette.space, in: Circle())
                    .scaleEffect(isHovered ? 1.05 : 1)
                Text(verbatim: name)
                    .font(.system(size: max(11, 14 * scale), weight: .semibold))
                    .foregroundStyle(isHovered ? palette.accentSoft : palette.text)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .background(palette.space)
            }
            .frame(width: 128 * scale)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.15), value: isHovered)
    }
}

/// VEGA's ring: a ticked circle and three arcs, turning once in three
/// minutes unless Reduce Motion is on.
private struct PlanciaRing: View {
    let palette: PlanciaPalette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        // Slow enough that ten frames a second look continuous; still while
        // the window is in the background.
        TimelineView(.animation(minimumInterval: 0.1, paused: reduceMotion || activeState == .inactive)) { timeline in
            let turn = reduceMotion
                ? 0 : timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 180) / 180
            ZStack {
                PlanciaTicks(count: 72, length: 10)
                    .stroke(palette.accent.opacity(0.55), lineWidth: 1.5)
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .trim(from: 0, to: 0.187)
                        .stroke(palette.accent, lineWidth: 2)
                        .rotationEffect(.degrees(Double(index) * 120))
                        .padding(17)
                }
            }
            .rotationEffect(.degrees(turn * 360))
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// A small status light: filled when on, hollow when off.
struct PlanciaLamp: View {
    let isOn: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        let palette = PlanciaPalette(theme)
        Circle()
            .fill(isOn ? palette.ok : Color.clear)
            .overlay(Circle().strokeBorder(isOn ? palette.ok : palette.textMuted, lineWidth: 1.5))
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
    }
}
