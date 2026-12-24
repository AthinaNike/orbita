//
//  PlanciaChatPanel.swift
//  osaurus
//
//  The instruments beside a chat in a wide window: how full the context is,
//  how fast the model writes, the steps of the latest run, the documents
//  the chat has read, and the model that answers. Read-only, except that a
//  document opens in Finder.
//

import AppKit
import SwiftUI

// MARK: - Route

/// The steps of one run, from the turns after the latest request.
enum PlanciaRoute {
    struct Step: Identifiable, Equatable {
        let id: String
        let title: String
        var duration: TimeInterval?
        /// The answer itself: the last stop, in the second color.
        var isArrival = false
        /// Still under way.
        var isRunning = false
    }

    /// Longer runs show their latest steps; the rest are counted.
    static let limit = 10

    static func steps(for turns: [ChatTurn], isStreaming: Bool) -> [Step] {
        let start = turns.lastIndex { $0.role == .user }.map { $0 + 1 } ?? 0
        let run = turns[start...].filter { $0.role == .assistant }
        var steps: [Step] = []
        for turn in run {
            let isLast = isStreaming && turn.id == run.last?.id
            if turn.isReasoningActive, isLast {
                steps.append(Step(id: "\(turn.id)-thinking", title: "Sta ragionando", isRunning: true))
            } else if let duration = turn.thinkingDuration {
                steps.append(Step(id: "\(turn.id)-thinking", title: "Ha ragionato", duration: duration))
            }
            for call in turn.toolCalls ?? [] {
                let done = turn.toolResults[call.id] != nil
                steps.append(
                    Step(
                        id: "\(turn.id)-\(call.id)",
                        title: ToolDisplayName.friendly(
                            for: call.function.name, running: !done && isLast, arguments: call.function.arguments),
                        duration: turn.toolCallDurations[call.id],
                        isRunning: !done && isLast))
            }
        }
        if let last = run.last, !last.contentIsBlank, last.toolCalls?.isEmpty ?? true {
            steps.append(
                Step(
                    id: "\(last.id)-answer", title: isStreaming ? "Sta scrivendo" : "Risposta",
                    isArrival: true, isRunning: isStreaming))
        }
        return steps
    }
}

// MARK: - Documents

/// The files a chat has read: attached by the person or opened by the agent.
enum PlanciaDocuments {
    struct Item: Identifiable, Equatable {
        let id: String
        let name: String
        /// Where it is on this Mac, when known.
        var url: URL?
    }

    static let limit = 8
    static let readingTools: Set<String> = ["file_read", "sandbox_read_file", "pdf_info"]

    /// Newest first, each file once.
    static func items(for turns: [ChatTurn], folder: URL?) -> [Item] {
        var seen: Set<String> = []
        var items: [Item] = []
        func add(_ item: Item) {
            if seen.insert(item.id).inserted { items.append(item) }
        }
        for turn in turns.reversed() {
            for call in (turn.toolCalls ?? []).reversed()
            where readingTools.contains(call.function.name) && turn.toolResults[call.id] != nil {
                guard let path = path(in: call.function.arguments) else { continue }
                let onThisMac = call.function.name != "sandbox_read_file"
                let url = onThisMac ? resolve(path, folder: folder) : nil
                add(Item(id: url?.path ?? path, name: (path as NSString).lastPathComponent, url: url))
            }
            for attachment in turn.attachments {
                guard let name = attachment.filename else { continue }
                add(Item(id: "attachment-\(name)", name: name))
            }
        }
        return items
    }

    static func path(in arguments: String) -> String? {
        guard let data = arguments.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let path = object["path"] as? String, !path.isEmpty
        else { return nil }
        return path
    }

    private static func resolve(_ path: String, folder: URL?) -> URL? {
        let expanded = (path as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") { return URL(fileURLWithPath: expanded).standardizedFileURL }
        return folder?.appendingPathComponent(expanded).standardizedFileURL
    }
}

// MARK: - Panel

struct PlanciaChatPanel: View {
    @ObservedObject var session: ChatSession
    @Environment(\.theme) private var theme

    private var palette: PlanciaPalette { PlanciaPalette(theme) }

    var body: some View {
        let steps = PlanciaRoute.steps(for: session.turns, isStreaming: session.isStreaming)
        let folder = session.folderState.context?.rootPath
        let documents = PlanciaDocuments.items(for: session.turns, folder: folder)
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                section("Strumenti", spacing: 16) {
                    HStack(alignment: .top) {
                        contextDial
                        Spacer(minLength: 8)
                        PlanciaSpeedDial(diameter: 108, rate: latestRate)
                    }
                }
                if !steps.isEmpty { section("Rotta", spacing: 14) { route(steps) } }
                if !documents.isEmpty || folder != nil {
                    section("Documenti letti", spacing: 12) { documentList(documents, folder: folder) }
                }
                if let model = modelLine {
                    section("Modello", spacing: 8) {
                        Text(verbatim: model)
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(palette.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollIndicators(.automatic)
        .background(palette.bar)
        .overlay(alignment: .leading) { ThemeHairlineDivider(axis: .vertical) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Instruments", bundle: .module))
    }

    private func section(
        _ title: String, spacing: CGFloat, @ViewBuilder content: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            PlanciaHeading(title)
            content()
        }
    }

    // MARK: Dials

    private var contextDial: some View {
        let gauge = session.contextGauge
        let fraction = gauge.map { Double($0.used) / Double($0.usable) }
        return PlanciaDial(
            label: "Contesto",
            value: fraction.map { "\(Int((min($0, 9.99) * 100).rounded()))%" } ?? "–",
            unit: gauge.map { "\(PlanciaFormat.tokens($0.used)) di \(PlanciaFormat.tokens($0.usable))" } ?? "token",
            fraction: fraction,
            diameter: 108)
    }

    /// This chat's latest measured speed; the dial falls back to the latest
    /// reply on this Mac.
    private var latestRate: Double? {
        session.turns.last { $0.role == .assistant && $0.generationTokensPerSecond != nil }?.generationTokensPerSecond
    }

    // MARK: Route

    private func route(_ steps: [PlanciaRoute.Step]) -> some View {
        let shown = Array(steps.suffix(PlanciaRoute.limit))
        let hidden = steps.count - shown.count
        return VStack(alignment: .leading, spacing: 0) {
            if hidden > 0 {
                Text(verbatim: hidden == 1 ? "Un passaggio prima di questi" : "\(hidden) passaggi prima di questi")
                    .font(OrbitaHUDFont.body)
                    .foregroundStyle(palette.textMuted)
                    .padding(.bottom, 10)
            }
            ForEach(shown) { step in
                HStack(alignment: .top, spacing: 12) {
                    VStack(spacing: 0) {
                        Circle()
                            .fill(step.isRunning ? Color.clear : dotColor(step))
                            .overlay(Circle().strokeBorder(dotColor(step), lineWidth: 2))
                            .frame(width: 10, height: 10)
                            .padding(.top, 5)
                        if step.id != shown.last?.id {
                            Rectangle().fill(palette.ring).frame(width: 1.5).frame(maxHeight: .infinity)
                        }
                    }
                    .frame(width: 12)
                    .accessibilityHidden(true)
                    Text(verbatim: step.title)
                        .font(.system(size: 14))
                        .foregroundStyle(palette.text)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, 16)
                    if let duration = step.duration {
                        Text(verbatim: PlanciaFormat.duration(duration))
                            .font(OrbitaHUDFont.stamp)
                            .foregroundStyle(palette.textMuted)
                            .padding(.top, 2)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func dotColor(_ step: PlanciaRoute.Step) -> Color {
        step.isArrival ? palette.second : palette.accent
    }

    // MARK: Documents

    private func documentList(_ items: [PlanciaDocuments.Item], folder: URL?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(items.prefix(PlanciaDocuments.limit)) { item in
                if let url = item.url {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                        documentRow(item.name, symbol: "doc.text", ink: palette.accent)
                    }
                    .buttonStyle(.plain)
                    .help(Text(verbatim: "Mostra nel Finder"))
                } else {
                    documentRow(item.name, symbol: "doc.text", ink: palette.textSoft)
                }
            }
            if items.count > PlanciaDocuments.limit {
                let more = items.count - PlanciaDocuments.limit
                Text(verbatim: more == 1 ? "e un altro" : "e altri \(more)")
                    .font(OrbitaHUDFont.body)
                    .foregroundStyle(palette.textMuted)
            }
            if let folder {
                documentRow(folder.lastPathComponent, symbol: "folder", ink: palette.textSoft)
            }
        }
    }

    private func documentRow(_ name: String, symbol: String, ink: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .frame(width: 18)
                .accessibilityHidden(true)
            Text(verbatim: name)
                .font(OrbitaHUDFont.body)
                .lineLimit(2)
                .truncationMode(.middle)
        }
        .foregroundStyle(ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    // MARK: Model

    private var modelLine: String? {
        guard let id = session.selectedModel else { return nil }
        guard let item = session.pickerItems.first(where: { $0.id == id }) else {
            return OrbitaHomeHUD.shortModelName(id)
        }
        if case .remote(let provider, _) = item.source { return "\(item.displayName) su \(provider)" }
        return item.displayName
    }
}
