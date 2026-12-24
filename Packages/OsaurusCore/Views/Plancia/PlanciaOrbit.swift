//
//  PlanciaOrbit.swift
//  osaurus
//
//  The centre of Home: VEGA with its ticked glow ring, and the agents on
//  the orbit around it. A click opens a new chat with that agent. The
//  drawing is laid out for a 580-point square and scales with `side`.
//

import AppKit
import QuartzCore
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
/// minutes unless Reduce Motion is on; still while the window is in the
/// background.
private struct PlanciaRing: View {
    let palette: PlanciaPalette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        PlanciaRingSurface(color: NSColor(palette.accent), turns: !reduceMotion && activeState != .inactive)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

private struct PlanciaRingSurface: NSViewRepresentable {
    let color: NSColor
    let turns: Bool

    func makeNSView(context: Context) -> PlanciaRingView { PlanciaRingView() }

    func updateNSView(_ view: PlanciaRingView, context: Context) {
        view.paint(color)
        view.setTurning(turns)
    }
}

/// The ring as layers. Core Animation turns it, so Home is not laid out and
/// drawn again for every frame.
final class PlanciaRingView: NSView {
    static let period: CFTimeInterval = 180
    private static let turnKey = "plancia.turn"

    private let ring = CALayer()
    private let ticks = CAShapeLayer()
    private let arcs = (0..<3).map { _ in CAShapeLayer() }
    private var drawnSize = CGSize.zero

    override var isFlipped: Bool { true }

    var isTurning: Bool { ring.animation(forKey: Self.turnKey) != nil }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        ticks.lineWidth = 1.5
        arcs.forEach { $0.lineWidth = 2 }
        for shape in [ticks] + arcs {
            shape.fillColor = nil
            ring.addSublayer(shape)
        }
        layer?.addSublayer(ring)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        guard bounds.size != drawnSize, bounds.width > 0 else { return }
        drawnSize = bounds.size
        let square = CGRect(origin: .zero, size: bounds.size)
        withoutImplicitAnimation {
            ring.bounds = square
            ring.position = CGPoint(x: square.midX, y: square.midY)
            for shape in [ticks] + arcs { shape.frame = square }
            ticks.path = PlanciaTicks(count: 72, length: 10).path(in: square).cgPath
            for (index, arc) in arcs.enumerated() {
                let start = CGFloat(index) * 2 * .pi / 3
                let path = CGMutablePath()
                path.addArc(
                    center: CGPoint(x: square.midX, y: square.midY),
                    radius: max(0, min(square.width, square.height) / 2 - 17),
                    startAngle: start, endAngle: start + 0.187 * 2 * .pi, clockwise: false)
                arc.path = path
            }
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        withoutImplicitAnimation {
            for shape in [ticks] + arcs { shape.contentsScale = scale }
        }
    }

    func paint(_ color: NSColor) {
        withoutImplicitAnimation {
            ticks.strokeColor = color.withAlphaComponent(0.55).cgColor
            arcs.forEach { $0.strokeColor = color.cgColor }
        }
    }

    /// Starts or stops the turn, holding the angle it stopped at.
    func setTurning(_ turning: Bool) {
        guard turning != isTurning else { return }
        let key = "transform.rotation.z"
        guard turning else {
            let angle = ring.presentation()?.value(forKeyPath: key) as? CGFloat ?? 0
            withoutImplicitAnimation { ring.setValue(angle, forKeyPath: key) }
            ring.removeAnimation(forKey: Self.turnKey)
            return
        }
        let turn = CABasicAnimation(keyPath: key)
        let angle = ring.value(forKeyPath: key) as? CGFloat ?? 0
        turn.fromValue = angle
        turn.toValue = angle + 2 * .pi
        turn.duration = Self.period
        turn.repeatCount = .infinity
        turn.isRemovedOnCompletion = false
        // Slow enough that ten frames a second look continuous.
        turn.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 15, preferred: 10)
        ring.add(turn, forKey: Self.turnKey)
    }

    private func withoutImplicitAnimation(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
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
