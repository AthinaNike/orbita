//
//  OrbitaVisuals.swift
//  osaurus
//
//  ORBITA's own look for the first-run window: deep space, a starfield, a
//  planet with its orbit, and a glowing orbit mark where Osaurus had its
//  dinosaur. Colors follow the ORBITA mockup (space #05080D, cyan #4FD8FF,
//  violet #B79CFF).
//

import SwiftUI

enum OrbitaPalette {
    static let space = Color(red: 0x05 / 255, green: 0x08 / 255, blue: 0x0D / 255)
    static let panel = Color(red: 0x0B / 255, green: 0x13 / 255, blue: 0x1B / 255)
    static let line = Color(red: 0x12 / 255, green: 0x30 / 255, blue: 0x3D / 255)
    static let cyan = Color(red: 0x4F / 255, green: 0xD8 / 255, blue: 0xFF / 255)
    static let cyanSoft = Color(red: 0x7F / 255, green: 0xE3 / 255, blue: 0xFF / 255)
    static let violet = Color(red: 0xB7 / 255, green: 0x9C / 255, blue: 0xFF / 255)
    static let text = Color(red: 0xEA / 255, green: 0xF6 / 255, blue: 0xFC / 255)
    static let textMuted = Color(red: 0x9D / 255, green: 0xB4 / 255, blue: 0xC2 / 255)
    static let planet = Color(red: 0x0A / 255, green: 0x18 / 255, blue: 0x22 / 255)
    static let planetRim = Color(red: 0x1F / 255, green: 0x5A / 255, blue: 0x6E / 255)
}

/// The space behind the first-run window. Stars are seeded, so they sit in
/// the same places on every launch and never read as a repeating pattern.
struct OrbitaSpaceBackdrop: View {
    /// Dimmed while the setup panel has the stage.
    var pulled: Bool
    /// The pointer in this view's coordinates, or nil when it is outside.
    var pointer: CGPoint?

    /// The active theme's colors instead of the first run's fixed ones; the
    /// main window sets it. A light theme gets a morning sky without stars.
    var theme: (any ThemeProtocol)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let palette = theme.map(PlanciaPalette.init)
        let accent = palette?.accent ?? OrbitaPalette.cyan
        let second = palette?.second ?? OrbitaPalette.violet
        let isDay = palette.map { !$0.isDark } ?? false
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                palette?.space ?? OrbitaPalette.space
                RadialGradient(
                    colors: [accent.opacity(0.14), .clear],
                    center: UnitPoint(x: 0.78, y: 0.2), startRadius: 0, endRadius: size.width * 0.45
                )
                RadialGradient(
                    colors: [second.opacity(0.12), .clear],
                    center: UnitPoint(x: 0.12, y: 0.86), startRadius: 0, endRadius: size.width * 0.4
                )
                if !isDay {
                    Canvas { context, canvasSize in
                        Self.drawStars(in: &context, size: canvasSize)
                    }
                }
                OrbitaPlanet(palette: palette)
                    .frame(width: 520, height: 480)
                    .position(x: size.width * 0.86, y: size.height * 0.98)
                    .opacity(0.7)
                if !reduceMotion, let pointer {
                    RadialGradient(
                        colors: [OrbitaPalette.cyanSoft.opacity(0.10), .clear],
                        center: UnitPoint(x: pointer.x / max(size.width, 1), y: pointer.y / max(size.height, 1)),
                        startRadius: 0, endRadius: size.width * 0.3
                    )
                    .blendMode(.plusLighter)
                }
                Color.black.opacity(pulled ? 0.35 : 0)
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// A small deterministic generator, so the starfield is stable.
    private struct SeededRandom {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(1 << 53)
        }
    }

    private static func drawStars(in context: inout GraphicsContext, size: CGSize) {
        var random = SeededRandom(state: 0x0_0B17A)
        let tints: [Color] = [
            .white,
            Color(red: 0xDD / 255, green: 0xF3 / 255, blue: 1),
            Color(red: 0xBF / 255, green: 0xD8 / 255, blue: 1),
            Color(red: 1, green: 0xE2 / 255, blue: 0xB0 / 255),
        ]
        let count = Int(size.width * size.height / 2600)
        for _ in 0..<count {
            let x = random.next() * size.width
            let y = random.next() * size.height
            let radius = 0.3 + pow(random.next(), 3) * 1.5
            let opacity = 0.25 + random.next() * 0.7
            let tint = tints[Int(random.next() * Double(tints.count)) % tints.count]
            let rect = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
            context.fill(Path(ellipseIn: rect), with: .color(tint.opacity(opacity)))
        }
        // A few brighter stars with a soft halo and a thin cross.
        for _ in 0..<6 {
            let center = CGPoint(x: random.next() * size.width, y: random.next() * size.height * 0.7)
            let halo = CGRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10)
            context.fill(Path(ellipseIn: halo), with: .color(OrbitaPalette.cyanSoft.opacity(0.15)))
            let core = CGRect(x: center.x - 1.6, y: center.y - 1.6, width: 3.2, height: 3.2)
            context.fill(Path(ellipseIn: core), with: .color(.white))
            var cross = Path()
            cross.move(to: CGPoint(x: center.x - 9, y: center.y))
            cross.addLine(to: CGPoint(x: center.x + 9, y: center.y))
            cross.move(to: CGPoint(x: center.x, y: center.y - 9))
            cross.addLine(to: CGPoint(x: center.x, y: center.y + 9))
            context.stroke(cross, with: .color(OrbitaPalette.cyanSoft.opacity(0.5)), lineWidth: 0.6)
        }
    }
}

/// A wireframe planet with a tilted orbit and its moon.
private struct OrbitaPlanet: View {
    var palette: PlanciaPalette?

    var body: some View {
        let line = palette?.line ?? OrbitaPalette.line
        let accent = palette?.accent ?? OrbitaPalette.cyan
        ZStack {
            Ellipse()
                .stroke(line, style: StrokeStyle(lineWidth: 1, dash: [3, 7]))
                .frame(width: 580, height: 220)
                .rotationEffect(.degrees(-18))
            Circle().fill(palette?.panel ?? OrbitaPalette.planet)
                .overlay(Circle().stroke(palette?.ring ?? OrbitaPalette.planetRim, lineWidth: 1.5))
                .frame(width: 236, height: 236)
            Ellipse().stroke(line, lineWidth: 1).frame(width: 236, height: 76)
            Ellipse().stroke(line, lineWidth: 1).frame(width: 80, height: 236)
            Ellipse()
                .stroke(accent.opacity(0.55), lineWidth: 2)
                .frame(width: 400, height: 88)
                .rotationEffect(.degrees(-18))
            Circle().fill(accent.opacity(0.85))
                .frame(width: 14, height: 14)
                .offset(x: 190, y: -62)
        }
    }
}

/// ORBITA's mark: a glowing core inside tilted orbits, each with a small
/// satellite. It turns slowly unless Reduce Motion is on.
struct OrbitaOrbView: View {
    let size: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
            let t = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, canvasSize in
                Self.draw(in: &context, size: canvasSize, time: t)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private static func draw(in context: inout GraphicsContext, size: CGSize, time: Double) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let unit = min(size.width, size.height) / 2

        // Glow and core.
        let glow = CGRect(x: center.x - unit * 0.55, y: center.y - unit * 0.55, width: unit * 1.1, height: unit * 1.1)
        context.fill(
            Path(ellipseIn: glow),
            with: .radialGradient(
                Gradient(colors: [OrbitaPalette.cyan.opacity(0.45), OrbitaPalette.cyan.opacity(0)]),
                center: center, startRadius: 0, endRadius: unit * 0.55
            )
        )
        let core = CGRect(x: center.x - unit * 0.16, y: center.y - unit * 0.16, width: unit * 0.32, height: unit * 0.32)
        context.fill(Path(ellipseIn: core), with: .color(OrbitaPalette.text))

        // Three tilted orbits, each with a satellite moving along it.
        let orbits: [(tilt: Double, rx: Double, ry: Double, speed: Double, color: Color)] = [
            (-20, 0.92, 0.34, 0.35, OrbitaPalette.cyan),
            (35, 0.78, 0.28, -0.5, OrbitaPalette.violet),
            (90, 0.62, 0.22, 0.7, OrbitaPalette.cyanSoft),
        ]
        for orbit in orbits {
            var ring = context
            ring.translateBy(x: center.x, y: center.y)
            ring.rotate(by: .degrees(orbit.tilt))
            let rx = unit * orbit.rx
            let ry = unit * orbit.ry
            ring.stroke(
                Path(ellipseIn: CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2)),
                with: .color(orbit.color.opacity(0.6)), lineWidth: max(1, unit * 0.025)
            )
            let angle = time * orbit.speed + orbit.tilt
            let point = CGPoint(x: cos(angle) * rx, y: sin(angle) * ry)
            let dot = unit * 0.07
            ring.fill(
                Path(ellipseIn: CGRect(x: point.x - dot, y: point.y - dot, width: dot * 2, height: dot * 2)),
                with: .color(orbit.color)
            )
        }
    }
}
