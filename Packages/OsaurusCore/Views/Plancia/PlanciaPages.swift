//
//  PlanciaPages.swift
//  osaurus
//
//  The Plancia instruments on the other pages:
//  - Automazioni: the day as a 24-hour dial, with what still starts today;
//  - Agenti: the ring around an agent's icon, the context it takes before a
//    chat even starts;
//  - Approfondimenti: how much stayed on this Mac;
//  - Memoria: the room the profile takes in each chat;
//  - Progetto: how many files the archive holds, by kind.
//

import SwiftUI

// MARK: - Automations

/// The times an automation starts on one day.
enum PlanciaDay {
    struct Slot: Identifiable, Equatable {
        let id: String
        let name: String
        let date: Date
    }

    /// Enough for a run every fifteen minutes; denser ones read as a full arc.
    static let slotsPerAutomation = 96

    /// Every start of `events` on the day that holds `now`, in order.
    static func slots(for events: [OsaurusEvent], on now: Date, calendar: Calendar = .current) -> [Slot] {
        let start = calendar.startOfDay(for: now)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return [] }
        var slots: [Slot] = []
        for event in events where event.isEnabled {
            guard let frequency = event.source.schedule?.frequency else { continue }
            var reference = start.addingTimeInterval(-1)
            for index in 0..<slotsPerAutomation {
                guard let next = frequency.nextRunDate(after: reference), next > reference, next < end else { break }
                slots.append(Slot(id: "\(event.id)-\(index)", name: event.name, date: next))
                reference = next
            }
        }
        return slots.sorted { $0.date < $1.date }
    }

    /// The first start after `now` on any day, for a day with nothing left.
    static func next(for events: [OsaurusEvent], after now: Date) -> Slot? {
        events.compactMap { event -> Slot? in
            guard event.isEnabled, let date = event.source.schedule?.frequency.nextRunDate(after: now) else {
                return nil
            }
            return Slot(id: event.id.uuidString, name: event.name, date: date)
        }
        .min { $0.date < $1.date }
    }

    /// Where a moment sits on the dial: midnight at the top, clockwise.
    static func angle(of date: Date, calendar: Calendar = .current) -> Angle {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minutes = Double((parts.hour ?? 0) * 60 + (parts.minute ?? 0))
        return .degrees(minutes / 1440 * 360 - 90)
    }
}

/// The day at the top of the Automations page. Hidden without any automation
/// on a schedule.
struct PlanciaDayPanel: View {
    let events: [OsaurusEvent]
    @Environment(\.theme) private var theme

    private static let shown = 5

    var body: some View {
        if events.contains(where: { $0.isEnabled && $0.source.schedule != nil }) {
            TimelineView(.everyMinute) { timeline in
                content(now: timeline.date)
            }
        }
    }

    private func content(now: Date) -> some View {
        let palette = PlanciaPalette(theme)
        let slots = PlanciaDay.slots(for: events, on: now)
        let upcoming = slots.filter { $0.date > now }
        return HStack(alignment: .center, spacing: 32) {
            PlanciaDayDial(slots: slots, now: now)
            VStack(alignment: .leading, spacing: 12) {
                PlanciaHeading("Ancora oggi")
                ForEach(upcoming.prefix(Self.shown)) { slot in
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        Text(verbatim: Self.time(slot.date))
                            .font(OrbitaHUDFont.stamp)
                            .foregroundStyle(slot == upcoming.first ? palette.second : palette.accent)
                        Text(verbatim: slot.name)
                            .font(OrbitaHUDFont.body)
                            .foregroundStyle(palette.text)
                            .lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                }
                if upcoming.count > Self.shown {
                    let more = upcoming.count - Self.shown
                    note(more == 1 ? "e un’altra partenza" : "e altre \(more) partenze")
                }
                if upcoming.isEmpty {
                    note("Per oggi non parte più niente da solo.")
                    if let next = PlanciaDay.next(for: events, after: now) {
                        note("La prossima è \(next.name), \(Self.day(next.date)).")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .font(OrbitaHUDFont.body)
            .foregroundStyle(PlanciaPalette(theme).textSoft)
            .fixedSize(horizontal: false, vertical: true)
    }

    private static let italian = Locale(identifier: "it_IT")

    static func time(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(italian))
    }

    static func day(_ date: Date) -> String {
        "\(date.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(italian))) alle \(time(date))"
    }
}

/// Twenty-four hours in a circle: the starts as marks, now as the hand.
struct PlanciaDayDial: View {
    let slots: [PlanciaDay.Slot]
    let now: Date
    var diameter: CGFloat = 188
    @Environment(\.theme) private var theme

    var body: some View {
        let palette = PlanciaPalette(theme)
        let upcoming = slots.first { $0.date > now }
        ZStack {
            Canvas { context, size in
                let centre = CGPoint(x: size.width / 2, y: size.height / 2)
                let radius = min(size.width, size.height) / 2 - 18
                func point(_ angle: Angle, _ distance: CGFloat) -> CGPoint {
                    CGPoint(
                        x: centre.x + cos(angle.radians) * distance, y: centre.y + sin(angle.radians) * distance)
                }
                func mark(_ angle: Angle, from inner: CGFloat, to outer: CGFloat) -> Path {
                    Path { path in
                        path.move(to: point(angle, inner))
                        path.addLine(to: point(angle, outer))
                    }
                }
                for hour in 0..<24 {
                    let angle = Angle.degrees(Double(hour) * 15 - 90)
                    context.stroke(
                        mark(angle, from: radius - (hour % 6 == 0 ? 8 : 4), to: radius),
                        with: .color(palette.ring), lineWidth: 1.5)
                }
                let rim = Path(ellipseIn: CGRect(
                    x: centre.x - radius + 14, y: centre.y - radius + 14,
                    width: (radius - 14) * 2, height: (radius - 14) * 2))
                context.stroke(rim, with: .color(palette.active), lineWidth: 6)
                let current = PlanciaDay.angle(of: now)
                for slot in slots {
                    let color =
                        slot == upcoming ? palette.second : slot.date > now ? palette.accent : palette.ring
                    context.stroke(
                        mark(PlanciaDay.angle(of: slot.date), from: radius - 20, to: radius - 8),
                        with: .color(color), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                }
                context.stroke(
                    mark(current, from: 34, to: radius - 24), with: .color(palette.accent), lineWidth: 1.5)
            }
            ForEach([0, 6, 12, 18], id: \.self) { hour in
                let angle = Angle.degrees(Double(hour) * 15 - 90)
                Text(verbatim: hour < 10 ? "0\(hour)" : "\(hour)")
                    .font(OrbitaHUDFont.monoSmall)
                    .foregroundStyle(palette.textMuted)
                    .offset(x: cos(angle.radians) * (diameter / 2 - 8), y: sin(angle.radians) * (diameter / 2 - 8))
            }
            VStack(spacing: 0) {
                Text(verbatim: PlanciaDayPanel.time(now))
                    .font(.system(size: 18, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.text)
                Text(verbatim: "adesso")
                    .font(OrbitaHUDFont.mono)
                    .foregroundStyle(palette.textMuted)
            }
            .padding(8)
            .background(palette.space, in: Circle())
        }
        .frame(width: diameter, height: diameter)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "Automazioni di oggi"))
        .accessibilityValue(Text(verbatim: slots.isEmpty ? "nessuna" : "\(slots.count)"))
    }
}

// MARK: - Agents

/// The ring around an agent's icon: the share of its model's window that its
/// instructions, tools and memory take before the first message.
struct PlanciaContextRing<Icon: View>: View {
    let agent: Agent
    /// Spreads the cards' estimates out, so a long list opens at once.
    var delay: Double = 0
    @ViewBuilder let icon: Icon
    @Environment(\.theme) private var theme
    @State private var fraction: Double?

    var body: some View {
        let palette = PlanciaPalette(theme)
        icon
            .padding(5)
            .overlay {
                Circle().stroke(palette.active, lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: PlanciaDial.lit(fraction))
                    .stroke(
                        (fraction ?? 0) >= 0.5 ? palette.second : palette.accent,
                        style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .help(Text(verbatim: summary))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: summary))
            .task(id: agent.updatedAt) {
                try? await Task.sleep(for: .seconds(0.3 + min(delay, 2)))
                guard !Task.isCancelled, !StorageMutationGate.isRotationInFlight else { return }
                fraction = Self.startupFraction(of: agent.id)
            }
    }

    private var summary: String {
        guard let fraction else { return "Contesto iniziale non ancora calcolato" }
        return "Occupa circa il \(Int((fraction * 100).rounded()))% del contesto prima di iniziare"
    }

    /// Nil when the model's window is unknown.
    @MainActor
    private static func startupFraction(of agentId: UUID) -> Double? {
        let model = AgentManager.shared.effectiveModel(for: agentId)
        guard let window = ContextSizeResolver.resolve(modelId: model).contextLength, window > 0 else { return nil }
        let runsInSandbox = AgentManager.shared.effectiveAutonomousExec(for: agentId)?.enabled == true
        let context = SystemPromptComposer.composePreviewContext(
            agentId: agentId, executionMode: runsInSandbox ? .sandbox(hostRead: nil) : .none, model: model)
        let usable = Double(window) * ContextBudgetManager.safetyMargin
        return min(1, Double(ContextBreakdown.from(context: context).total) / usable)
    }
}

// MARK: - Insights

/// How much of what ran stayed on this Mac.
struct PlanciaLocalDial: View {
    let summary: ActivitySummary
    var diameter: CGFloat = 108

    var body: some View {
        PlanciaDial(
            label: "Su questo Mac",
            value: "\(summary.totalCount - summary.remoteCount)",
            unit: "di \(summary.totalCount)",
            fraction: 1 - summary.remoteShare,
            diameter: diameter)
    }
}

// MARK: - Memory

/// The room the profile takes, out of what each chat keeps for memory.
struct PlanciaProfileDial: View {
    let tokens: Int
    let budget: Int
    var diameter: CGFloat = 108

    var body: some View {
        PlanciaDial(
            label: "Profilo nelle chat",
            value: "\(tokens)",
            unit: "di \(budget) token",
            fraction: budget > 0 ? Double(tokens) / Double(budget) : nil,
            diameter: diameter)
    }
}

// MARK: - Project archive

/// Files in the project's folder, by the kinds the archive files them under.
enum PlanciaArchiveCount {
    struct Kind: Identifiable, Equatable, Sendable {
        let name: String
        let count: Int
        var id: String { name }
    }

    /// Past this many files the counts are a floor, shown with a plus.
    static let limit = 20_000

    /// The most numerous kinds first; "Altro" always last. Hidden files and
    /// the insides of packages are left out.
    static func kinds(in folder: URL) -> (kinds: [Kind], isPartial: Bool) {
        var counts: [String: Int] = [:]
        var seen = 0
        var isPartial = false
        let files = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants])
        while let file = files?.nextObject() as? URL {
            guard !Task.isCancelled else { break }
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            if seen == limit {
                isPartial = true
                break
            }
            seen += 1
            counts[ProjectDocumentFiler.category(for: file), default: 0] += 1
        }
        let kinds = counts.map { Kind(name: $0.key, count: $0.value) }.sorted {
            if ($0.name == "Altro") != ($1.name == "Altro") { return $1.name == "Altro" }
            return $0.count == $1.count ? $0.name < $1.name : $0.count > $1.count
        }
        return (kinds, isPartial)
    }
}

struct PlanciaArchiveCounts: View {
    let kinds: [PlanciaArchiveCount.Kind]
    let isPartial: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        let palette = PlanciaPalette(theme)
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 130), spacing: 12, alignment: .leading)],
            alignment: .leading, spacing: 12
        ) {
            ForEach(kinds) { kind in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: isPartial ? "\(kind.count)+" : "\(kind.count)")
                        .font(.system(size: 20, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.accent)
                    Text(verbatim: kind.name)
                        .font(OrbitaHUDFont.body)
                        .foregroundStyle(palette.textSoft)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}
