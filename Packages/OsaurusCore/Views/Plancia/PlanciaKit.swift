//
//  PlanciaKit.swift
//  osaurus
//
//  The pieces the "Plancia" look is built from: the palette read from the
//  active theme, the dial, the section heading, the ring behind the orbit
//  and the rounded amber composer chrome. Colors come from theme roles, so
//  the four ORBITA themes (and any other) recolor every piece at once.
//

import SwiftUI

// MARK: - Palette

/// The HUD's colors in the active theme. `accent` is the first needle and
/// `second` the other one; `chatLine` never changes, because the composer's
/// amber line is the same in every theme.
struct PlanciaPalette {
    let space: Color
    let bar: Color
    let panel: Color
    let active: Color
    let line: Color
    let ring: Color
    let accent: Color
    let accentSoft: Color
    let second: Color
    let text: Color
    let textSoft: Color
    let textMuted: Color
    /// Granted, on, running.
    let ok: Color
    let isDark: Bool

    static let chatLine = Color(red: 1, green: 0xB5 / 255, blue: 0x47 / 255)
    static let chatInk = Color(red: 0x05 / 255, green: 0x08 / 255, blue: 0x0D / 255)

    init(_ theme: any ThemeProtocol) {
        space = theme.surface.canvas
        bar = theme.surface.sidebar
        panel = theme.surface.raised
        active = theme.chat.userBackground
        line = theme.border.default
        ring = theme.border.strong
        accent = theme.text.link
        accentSoft = theme.text.linkHover
        second = (theme.action.brand ?? theme.action.primary).default.background
        text = theme.text.primary
        textSoft = theme.text.secondary
        textMuted = theme.text.tertiary
        isDark = theme.isDark
        ok = theme.isDark
            ? Color(red: 0x6B / 255, green: 0xE3 / 255, blue: 0xA2 / 255)
            : Color(red: 0x14 / 255, green: 0x72 / 255, blue: 0x4A / 255)
    }
}

// MARK: - Numbers

/// Italian number formatting for the instruments.
enum PlanciaFormat {
    static func decimal(_ value: Double, digits: Int = 1) -> String {
        value.formatted(
            .number.precision(.fractionLength(digits)).locale(Locale(identifier: "it_IT")))
    }

    /// `850`, `6k`, `128k`.
    static func tokens(_ count: Int) -> String {
        count < 1000 ? "\(count)" : "\(Int((Double(count) / 1000).rounded()))k"
    }

    /// `133 ms`, `4,2 s`, `2 min 5 s`.
    static func duration(_ seconds: TimeInterval) -> String {
        guard seconds >= 1 else { return "\(Int((max(0, seconds) * 1000).rounded())) ms" }
        guard seconds >= 60 else { return "\(decimal(seconds)) s" }
        let whole = Int(seconds.rounded())
        return "\(whole / 60) min \(whole % 60) s"
    }
}

// MARK: - Heading

/// The uppercase monospaced heading over each block of instruments.
struct PlanciaHeading: View {
    let title: String
    @Environment(\.theme) private var theme

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(verbatim: title.uppercased())
            .font(OrbitaHUDFont.heading)
            .tracking(0.7)
            .foregroundStyle(PlanciaPalette(theme).accent)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Dial

/// A round instrument: a ticked rim, a track, and the needle's arc.
struct PlanciaDial: View {
    enum Needle { case first, second }

    let label: String
    let value: String
    let unit: String
    /// 0...1; nil while there is nothing to measure yet.
    let fraction: Double?
    var needle: Needle = .first
    var diameter: CGFloat = 140

    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let tickCount = 60

    /// The part of the ring that is lit, kept between empty and full.
    static func lit(_ fraction: Double?) -> Double {
        guard let fraction, fraction.isFinite else { return 0 }
        return min(max(fraction, 0), 1)
    }

    var body: some View {
        let palette = PlanciaPalette(theme)
        let unitLength = diameter / 120
        VStack(spacing: 6) {
            ZStack {
                PlanciaTicks(count: Self.tickCount, length: 4 * unitLength)
                    .stroke(palette.ring, lineWidth: max(1, unitLength))
                Circle()
                    .stroke(palette.active, lineWidth: 5 * unitLength)
                    .padding(10 * unitLength)
                Circle()
                    .trim(from: 0, to: Self.lit(fraction))
                    .stroke(needle == .first ? palette.accent : palette.second, lineWidth: 5 * unitLength)
                    .rotationEffect(.degrees(-90))
                    .padding(10 * unitLength)
                    .animation(reduceMotion ? nil : theme.motion.standard, value: fraction)
                VStack(spacing: 0) {
                    Text(verbatim: value)
                        .font(.system(size: diameter > 120 ? 23 : 18, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.text)
                    Text(verbatim: unit)
                        .font(OrbitaHUDFont.mono)
                        .foregroundStyle(palette.textMuted)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 20 * unitLength)
            }
            .frame(width: diameter, height: diameter)
            Text(verbatim: label)
                .font(OrbitaHUDFont.body)
                .foregroundStyle(palette.textSoft)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityValue(Text(verbatim: "\(value) \(unit)"))
    }
}

/// Evenly spaced marks just inside a circle's edge.
struct PlanciaTicks: Shape {
    let count: Int
    let length: CGFloat

    func path(in rect: CGRect) -> Path {
        let outer = min(rect.width, rect.height) / 2
        let inner = max(0, outer - length)
        var path = Path()
        for index in 0..<max(count, 1) {
            let angle = Double(index) / Double(max(count, 1)) * 2 * .pi - .pi / 2
            path.move(to: CGPoint(x: rect.midX + cos(angle) * inner, y: rect.midY + sin(angle) * inner))
            path.addLine(to: CGPoint(x: rect.midX + cos(angle) * outer, y: rect.midY + sin(angle) * outer))
        }
        return path
    }
}

// MARK: - Speed

/// Tokens per second of the latest reply on this Mac, for the Velocità dial.
/// Kept in memory only: after a launch the dial waits for the first reply.
@MainActor
final class PlanciaSpeedometer: ObservableObject {
    static let shared = PlanciaSpeedometer()

    @Published private(set) var tokensPerSecond: Double?

    /// The dial's full scale: 50 token/s, stretched for faster models.
    static func fraction(of rate: Double?) -> Double? {
        rate.map { $0 / max(50, $0 * 1.25) }
    }

    func record(_ rate: Double?) {
        guard let rate, rate.isFinite, rate > 0, rate != tokensPerSecond else { return }
        tokensPerSecond = rate
    }
}

struct PlanciaSpeedDial: View {
    var diameter: CGFloat = 140
    /// The rate to show; nil shows the latest reply on this Mac.
    var rate: Double?
    @ObservedObject private var speed = PlanciaSpeedometer.shared

    var body: some View {
        let shown = rate ?? speed.tokensPerSecond
        PlanciaDial(
            label: "Velocità",
            value: shown.map { PlanciaFormat.decimal($0, digits: $0 < 10 ? 1 : 0) } ?? "–",
            unit: "token/s",
            fraction: PlanciaSpeedometer.fraction(of: shown),
            needle: .second,
            diameter: diameter)
    }
}

/// RAM in use over total. Its own view, so the monitor's two-second updates
/// redraw only this dial.
struct PlanciaMemoryDial: View {
    var diameter: CGFloat = 140
    @ObservedObject private var monitor = SystemMonitorService.shared

    var body: some View {
        let total = monitor.totalMemoryGB
        PlanciaDial(
            label: "Memoria",
            value: total > 0 ? PlanciaFormat.decimal(monitor.usedMemoryGB) : "–",
            unit: total > 0 ? "di \(PlanciaFormat.decimal(total, digits: 0)) GB" : "GB",
            fraction: total > 0 ? monitor.usedMemoryGB / total : nil,
            diameter: diameter)
    }
}

// MARK: - Composer chrome

/// The rounded message box with its amber line, the same in every theme.
enum PlanciaComposer {
    static let radius: CGFloat = 20
    static let lineWidth: CGFloat = 1.5
    static let sendDiameter: CGFloat = 44
}

/// The round amber Send, and its Stop, queue and send-now variants.
struct PlanciaRoundButtonStyle: ButtonStyle {
    var diameter: CGFloat = PlanciaComposer.sendDiameter
    /// Muted for a message that waits in the queue.
    var isQuiet = false
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: diameter * 0.4, weight: .semibold))
            .foregroundStyle(isQuiet ? theme.text.primary : PlanciaPalette.chatInk)
            .frame(width: diameter, height: diameter)
            .background(isQuiet ? theme.surface.overlay : PlanciaPalette.chatLine, in: Circle())
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
            .contentShape(Circle())
    }
}
