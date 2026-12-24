//
//  PlanciaRail.swift
//  osaurus
//
//  The main window's rail: ORBITA's own family of line icons, each with its
//  name under it and one detail in the second color. The icons are drawn on
//  a 24-point grid, so they stay sharp at any size.
//

import SwiftUI

// MARK: - Icons

enum PlanciaIcon: CaseIterable {
    /// An orbit with three bodies.
    case home
    /// A round bubble with two lines of text.
    case chat
    /// Two steps, the arrow that joins them, and a spark: make or improve.
    case workflow
    case lessons
    /// A pulse trace.
    case insights
    case settings

    /// Everything drawn with the line, on the 24-point grid.
    var outline: Path {
        var p = Path()
        let center = CGPoint(x: 12, y: 12)
        func arc(_ center: CGPoint, _ radius: CGFloat, _ start: Double, _ end: Double, back: Bool = false) {
            p.addArc(
                center: center, radius: radius, startAngle: .degrees(start), endAngle: .degrees(end),
                clockwise: back)
        }
        func line(_ points: [(CGFloat, CGFloat)], closed: Bool = false) {
            p.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
            if closed { p.closeSubpath() }
        }
        switch self {
        case .home:
            // Three stretches of one orbit, open where the bodies sit.
            for (start, end) in [(-67.2, -7.2), (34.4, 145.6), (187.2, 247.2)] {
                p.move(to: Self.onCircle(center, 8.8, start))
                arc(center, 8.8, start, end)
            }
            p.addEllipse(in: CGRect(x: 8.4, y: 8.4, width: 7.2, height: 7.2))
        case .chat:
            p.move(to: Self.onCircle(center, 9, 7.7))
            arc(center, 9, 7.7, -213.2, back: true)
            p.addLine(to: CGPoint(x: 3.4, y: 20.7))
            p.addLine(to: CGPoint(x: 7.6, y: 19.8))
            arc(center, 9, 119.4, 75.2, back: true)
            line([(8.3, 10.3), (13.3, 10.3)])
            line([(8.3, 14), (15.7, 14)])
        case .workflow:
            let step = CGSize(width: 2, height: 2)
            p.addRoundedRect(in: CGRect(x: 2.5, y: 3, width: 8, height: 7), cornerSize: step)
            p.addRoundedRect(in: CGRect(x: 13.5, y: 14, width: 8, height: 7), cornerSize: step)
            line([(6.5, 10), (6.5, 14.5)])
            arc(CGPoint(x: 9.5, y: 14.5), 3, 180, 90, back: true)
            p.addLine(to: CGPoint(x: 12.7, y: 17.5))
            line([(10.6, 15.2), (13, 17.5), (10.6, 19.8)])
        case .lessons:
            line([(12, 4.5), (22, 9.3), (12, 14), (2, 9.3)], closed: true)
            line([(6, 11.5), (6, 16.2)])
            p.addCurve(
                to: CGPoint(x: 12, y: 19), control1: CGPoint(x: 6, y: 17.5), control2: CGPoint(x: 8.7, y: 19))
            p.addCurve(
                to: CGPoint(x: 18, y: 16.2), control1: CGPoint(x: 15.3, y: 19), control2: CGPoint(x: 18, y: 17.5))
            p.addLine(to: CGPoint(x: 18, y: 11.5))
            line([(22, 9.3), (22, 14.3)])
        case .insights:
            line([(3, 12), (6.5, 12), (9, 5.5), (13.5, 18.5), (16.2, 12), (18, 12)])
        case .settings:
            // Eight teeth between radius 7.3 and 9.6.
            for tooth in 0..<8 {
                let middle = Double(tooth) * 45 - 90
                let root = 0.27 * 180 / .pi
                let tip = 0.17 * 180 / .pi
                let start = Self.onCircle(center, 7.3, middle - root)
                if tooth == 0 { p.move(to: start) } else { p.addLine(to: start) }
                p.addLine(to: Self.onCircle(center, 9.6, middle - tip))
                p.addLine(to: Self.onCircle(center, 9.6, middle + tip))
                p.addLine(to: Self.onCircle(center, 7.3, middle + root))
                arc(center, 7.3, middle + root, middle + 45 - root)
            }
            p.closeSubpath()
        }
        return p
    }

    /// Solid details in the line's own color.
    var solids: Path {
        var p = Path()
        if self == .home {
            p.addPath(Self.dot(12, 3.2, 1.8))
            p.addPath(Self.dot(20.2, 14.6, 1.8))
        }
        return p
    }

    /// The one detail in the second color.
    var highlight: Path {
        switch self {
        case .home: return Self.dot(3.8, 14.6, 2)
        case .chat: return Self.dot(18.6, 18, 2.1)
        case .lessons: return Self.dot(22, 15.8, 1.4)
        case .insights: return Self.dot(20.3, 12, 1.7)
        case .settings: return Self.dot(12, 12, 2.6)
        case .workflow:
            var p = Path()
            func curve(_ x: CGFloat, _ y: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
                p.addCurve(
                    to: CGPoint(x: x, y: y), control1: CGPoint(x: x1, y: y1), control2: CGPoint(x: x2, y: y2))
            }
            p.move(to: CGPoint(x: 17.5, y: 1.6))
            curve(21.9, 6, 18, 4.5, 19, 5.5)
            curve(17.5, 10.4, 19, 6.5, 18, 7.5)
            curve(13.1, 6, 17, 7.5, 16, 6.5)
            curve(17.5, 1.6, 16, 5.5, 17, 4.5)
            p.closeSubpath()
            return p
        }
    }

    private static func onCircle(_ center: CGPoint, _ radius: CGFloat, _ degrees: Double) -> CGPoint {
        let angle = degrees * .pi / 180
        return CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
    }

    private static func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
    }
}

/// One icon in `ink`, its detail in the theme's second color.
struct PlanciaIconView: View {
    let icon: PlanciaIcon
    let ink: Color
    var size: CGFloat = 26
    @Environment(\.theme) private var theme

    var body: some View {
        let highlight = PlanciaPalette(theme).second
        Canvas { context, canvasSize in
            // The spark and the cap's tassel reach the grid's very edge.
            context.scaleBy(x: canvasSize.width / 24, y: canvasSize.height / 24)
            context.stroke(
                icon.outline, with: .color(ink),
                style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            context.fill(icon.solids, with: .color(ink))
            context.fill(icon.highlight, with: .color(highlight))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Rail item

/// A destination: the icon over its name, with an optional amber count.
struct PlanciaRailItem: View {
    static let height: CGFloat = 56

    let icon: PlanciaIcon
    /// Already localized.
    let label: String
    let isActive: Bool
    /// Things waiting on the person; nil or zero shows nothing.
    var count: Int?
    /// Something is under way here (a lesson), without a number.
    var showsDot = false
    let action: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    var body: some View {
        let palette = PlanciaPalette(theme)
        let ink = isActive ? palette.accent : palette.textSoft
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        Button(action: action) {
            VStack(spacing: 4) {
                PlanciaIconView(icon: icon, ink: ink)
                    .overlay(alignment: .topTrailing) { mark }
                Text(verbatim: label)
                    .font(.system(size: 11))
                    .foregroundStyle(ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .frame(height: Self.height)
            .background(isActive ? palette.active : (isHovered ? theme.surface.hover : .clear), in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(theme.motion.quick, value: isHovered)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    @ViewBuilder
    private var mark: some View {
        if let count, count > 0 {
            Text(verbatim: count > 99 ? "99+" : "\(count)")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(PlanciaPalette.chatInk)
                .padding(.horizontal, 4)
                .frame(minWidth: 16, minHeight: 16)
                .background(PlanciaPalette.chatLine, in: Capsule())
                .offset(x: 9, y: -4)
                .accessibilityHidden(true)
        } else if showsDot {
            Circle()
                .fill(PlanciaPalette.chatLine)
                .frame(width: 8, height: 8)
                .offset(x: 6, y: -2)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Rail

/// Main destinations stay separate from the agent/conversation navigator.
struct MainNavigationRail: View {
    @ObservedObject var windowState: ChatWindowState
    @ObservedObject private var needsYou = HomeNeedsYouModel.shared
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: theme.space.s6) {
            // The badge never carries the meaning alone: VoiceOver reads it.
            destination(.home, icon: .home, label: L("Home"), count: needsYou.rows.count)
                .accessibilityValue(
                    needsYou.rows.isEmpty
                        ? Text(verbatim: "")
                        : Text(verbatim: needsYou.rows.count == 1
                            ? "1 richiesta in attesa" : "\(needsYou.rows.count) richieste in attesa"))
            destination(.chat, icon: .chat, label: L("Chat"))
            destination(.workflows, icon: .workflow, label: L("Workflows"))
            Spacer(minLength: theme.space.s8)
            LessonsRailButton()
            destination(.insights, icon: .insights, label: L("Insights"))
            destination(.settings, icon: .settings, label: L("Settings"))
        }
        .padding(.horizontal, theme.space.s6)
        .padding(.vertical, theme.space.s8)
        .frame(width: ChatShellLayout.railWidth)
        .frame(maxHeight: .infinity)
        .background(Color.clear)
    }

    private func destination(
        _ surface: ChatWindowState.MainSurface, icon: PlanciaIcon, label: String, count: Int? = nil
    ) -> some View {
        PlanciaRailItem(
            icon: icon, label: label, isActive: windowState.mainSurface == surface, count: count
        ) {
            windowState.showMainSurfaceFromRail(surface)
        }
    }
}
