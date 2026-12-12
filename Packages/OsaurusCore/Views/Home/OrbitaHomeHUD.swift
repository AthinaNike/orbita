//
//  OrbitaHomeHUD.swift
//  osaurus
//
//  ORBITA's Home header, after the "Home HUD" board of the ORBITA mockup:
//  a system line, the greeting, the local-only status chips (LM Studio,
//  Ollama, RAM), VEGA's nebula with a command field, the agent squad, and
//  the active-access panel beside the projects. Everything shown is live
//  state; nothing here reaches past this Mac.
//

import SwiftUI

// MARK: - Typography

enum OrbitaHUDFont {
    static let mono = Font.system(size: 11, weight: .medium, design: .monospaced)
    static let monoSmall = Font.system(size: 10, weight: .medium, design: .monospaced)
    static let label = Font.system(size: 11, weight: .semibold, design: .monospaced)
    static let title = Font.system(size: 30, weight: .semibold, design: .default)
    static let panelTitle = Font.system(size: 13, weight: .semibold, design: .monospaced)
    static let body = Font.system(size: 13, weight: .regular)
    static let bodyStrong = Font.system(size: 13, weight: .semibold)
}

enum OrbitaHUDColor {
    static let ok = Color(red: 0x6B / 255, green: 0xE3 / 255, blue: 0xA2 / 255)
    static let busy = Color(red: 1, green: 0xB5 / 255, blue: 0x47 / 255)
    static let idle = Color(red: 0x6F / 255, green: 0x87 / 255, blue: 0x98 / 255)
    static let amber = Color(red: 1, green: 0xB5 / 255, blue: 0x47 / 255)
}

// MARK: - Panel chrome

/// A HUD panel: dark glass, a thin cyan line, corner brackets, and an
/// uppercase monospaced title.
struct OrbitaHUDPanel<Content: View, Accessory: View>: View {
    let title: String
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: title.uppercased())
                    .font(OrbitaHUDFont.panelTitle)
                    .tracking(1.6)
                    .foregroundStyle(OrbitaPalette.cyan)
                Spacer(minLength: 8)
                accessory()
            }
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(OrbitaPalette.panel.opacity(0.82))
        .overlay(Rectangle().stroke(OrbitaPalette.line, lineWidth: 1))
        .overlay(OrbitaCornerBrackets().stroke(OrbitaPalette.cyan.opacity(0.8), lineWidth: 1.5))
    }
}

extension OrbitaHUDPanel where Accessory == EmptyView {
    init(title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.accessory = { EmptyView() }
        self.content = content
    }
}

/// Short L-shaped marks at the four corners of a panel.
struct OrbitaCornerBrackets: Shape {
    var length: CGFloat = 10

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let l = min(length, rect.width / 3, rect.height / 3)
        p.move(to: CGPoint(x: rect.minX, y: rect.minY + l))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + l, y: rect.minY))
        p.move(to: CGPoint(x: rect.maxX - l, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + l))
        p.move(to: CGPoint(x: rect.maxX, y: rect.maxY - l))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - l, y: rect.maxY))
        p.move(to: CGPoint(x: rect.minX + l, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - l))
        return p
    }
}

/// A small outlined status chip: a colored dot and monospaced text.
struct OrbitaStatusChip: View {
    let text: String
    var dot: Color? = nil
    var tint: Color = OrbitaPalette.textMuted

    var body: some View {
        HStack(spacing: 6) {
            if let dot {
                Circle().fill(dot).frame(width: 6, height: 6)
                    .shadow(color: dot.opacity(0.8), radius: 3)
            }
            Text(verbatim: text)
                .font(OrbitaHUDFont.mono)
                .foregroundStyle(tint)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(OrbitaPalette.space.opacity(0.6))
        .overlay(Rectangle().stroke(OrbitaPalette.line, lineWidth: 1))
    }
}

/// A HUD text button: uppercase monospaced label in cyan.
struct OrbitaHUDLinkButton: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(verbatim: title.uppercased())
                .font(OrbitaHUDFont.label)
                .tracking(1.2)
                .foregroundStyle(hovering ? OrbitaPalette.text : OrbitaPalette.cyan)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Local model servers

/// Polls LM Studio (:1234) and Ollama (:11434) on this Mac. Only loopback
/// requests; nothing leaves the machine.
@MainActor
final class OrbitaLocalServersMonitor: ObservableObject {
    static let shared = OrbitaLocalServersMonitor()

    struct Server: Equatable {
        let name: String
        let port: Int
        var online = false
        var models: [String] = []
    }

    @Published private(set) var lmStudio = Server(name: "LM Studio", port: 1234)
    @Published private(set) var ollama = Server(name: "Ollama", port: 11434)

    private var task: Task<Void, Never>?
    private var watchers = 0

    func start() {
        watchers += 1
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
    }

    func stop() {
        watchers = max(0, watchers - 1)
        guard watchers == 0 else { return }
        task?.cancel()
        task = nil
    }

    func refresh() async {
        async let lm = Self.probe(port: 1234)
        async let ol = Self.probe(port: 11434)
        let (lmModels, olModels) = await (lm, ol)
        lmStudio.online = lmModels != nil
        lmStudio.models = lmModels ?? []
        ollama.online = olModels != nil
        ollama.models = olModels ?? []
    }

    /// The model ids the server lists at `/v1/models`, or nil when nothing
    /// answers on the port.
    nonisolated static func probe(port: Int) async -> [String]? {
        guard let url = URL(string: "http://127.0.0.1:\(port)/v1/models") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 1.5
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.5
        config.connectionProxyDictionary = [:]
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request),
            let http = response as? HTTPURLResponse, http.statusCode == 200
        else { return nil }
        struct Listing: Decodable {
            struct Entry: Decodable { let id: String }
            let data: [Entry]?
        }
        let listing = try? JSONDecoder().decode(Listing.self, from: data)
        return listing?.data?.map(\.id) ?? []
    }

    /// Whether a saved provider already points at this server's port on this
    /// Mac, so its models are in the chat's model picker.
    static func isLinked(_ server: Server, providers: [RemoteProvider]) -> Bool {
        let loopback: Set<String> = ["localhost", "127.0.0.1", "::1", "[::1]"]
        return providers.contains { provider in
            let url = provider.baseURL
            guard let host = url?.host?.lowercased(), loopback.contains(host) else { return false }
            return url?.port == server.port
        }
    }

    /// Saves this server as an OpenAI-compatible provider (no key) and
    /// connects it, the same as adding it by hand in Settings → Providers.
    static func link(_ server: Server) {
        let provider = RemoteProvider(
            name: server.name,
            host: "localhost",
            providerProtocol: .http,
            port: server.port,
            basePath: "/v1",
            authType: .none,
            providerType: .openaiLegacy,
            enabled: true,
            autoConnect: true
        )
        RemoteProviderManager.shared.addProvider(provider, apiKey: nil)
    }
}

// MARK: - VEGA nebula

/// VEGA's mark: a three-armed point-cloud nebula that turns slowly.
struct VegaNebulaView: View {
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Star {
        let radius: Double
        let angle: Double
        let size: Double
        let alpha: Double
        let warm: Bool
    }

    private static let stars: [Star] = {
        var state: UInt64 = 0x5EED_0F_4E6A
        func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(1 << 53)
        }
        var stars: [Star] = []
        for _ in 0..<320 {
            let t = pow(next(), 0.7)
            let arm = Double(Int(next() * 3))
            let angle = arm * 2 * .pi / 3 + t * 3.6 + (next() - 0.5) * 0.55 * (1 - t * 0.4)
            let radius = t * 0.92 + (next() - 0.5) * 0.06
            stars.append(
                Star(
                    radius: radius, angle: angle,
                    size: max(0.008, (1 - t) * 0.022 * next() + 0.006),
                    alpha: 0.35 + 0.65 * (1 - t) * next() + 0.15,
                    warm: next() < 0.12))
        }
        return stars
    }()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
            let spin = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate * 0.08
            Canvas { context, canvasSize in
                let c = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
                let unit = min(canvasSize.width, canvasSize.height) / 2
                let glow = CGRect(x: c.x - unit, y: c.y - unit, width: unit * 2, height: unit * 2)
                context.fill(
                    Path(ellipseIn: glow),
                    with: .radialGradient(
                        Gradient(colors: [
                            OrbitaPalette.cyan.opacity(0.32), OrbitaPalette.cyan.opacity(0.06), .clear,
                        ]),
                        center: c, startRadius: 0, endRadius: unit))
                for star in Self.stars {
                    let a = star.angle + spin * (1.2 - star.radius * 0.5)
                    let p = CGPoint(
                        x: c.x + cos(a) * star.radius * unit,
                        y: c.y + sin(a) * star.radius * unit * 0.78)
                    let s = star.size * unit
                    context.fill(
                        Path(ellipseIn: CGRect(x: p.x - s, y: p.y - s, width: s * 2, height: s * 2)),
                        with: .color((star.warm ? OrbitaHUDColor.amber : OrbitaPalette.cyan).opacity(min(1, star.alpha))))
                }
                let core = unit * 0.2
                context.fill(
                    Path(ellipseIn: CGRect(x: c.x - core, y: c.y - core, width: core * 2, height: core * 2)),
                    with: .radialGradient(
                        Gradient(colors: [.white, OrbitaPalette.cyan.opacity(0.7), .clear]),
                        center: c, startRadius: 0, endRadius: core))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - HUD

struct OrbitaHomeHUD: View {
    let windowState: ChatWindowState
    var onCustomize: () -> Void = {}

    @ObservedObject private var servers = OrbitaLocalServersMonitor.shared
    @ObservedObject private var providerManager = RemoteProviderManager.shared
    @ObservedObject private var agentManager = AgentManager.shared
    @ObservedObject private var projects = ProjectManager.shared
    @ObservedObject private var needsYou = HomeNeedsYouModel.shared
    @State private var command = ""
    @FocusState private var commandFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header
            statusRow
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 16) {
                    vegaPanel
                    squadPanel
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                VStack(alignment: .leading, spacing: 16) {
                    OrbitaAccessPanel(windowState: windowState)
                    projectsPanel
                }
                .frame(width: 300, alignment: .topLeading)
            }
        }
        .onAppear { servers.start() }
        .onDisappear { servers.stop() }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .bottom) {
            TimelineView(.everyMinute) { context in
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: "SYS // HOME · \(Self.stamp(context.date))")
                        .font(OrbitaHUDFont.mono)
                        .tracking(1.4)
                        .foregroundStyle(OrbitaPalette.cyan.opacity(0.85))
                    Text(verbatim: Self.greeting(context.date))
                        .font(OrbitaHUDFont.title)
                        .foregroundStyle(OrbitaPalette.text)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            .settingsLandingAnchor("home.overview")
            Spacer(minLength: 16)
            HStack(spacing: 16) {
                if !needsYou.rows.isEmpty {
                    OrbitaStatusChip(
                        text: "\(needsYou.rows.count) RICHIEDONO ATTENZIONE", dot: OrbitaHUDColor.busy,
                        tint: OrbitaHUDColor.busy)
                }
                OrbitaHUDLinkButton(title: "Personalizza") { onCustomize() }
                    .settingsLandingAnchor("home.customize")
            }
        }
    }

    static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "it_IT")
        f.dateFormat = "dd.MM.yyyy · HH:mm"
        return f.string(from: date)
    }

    static func greeting(_ date: Date, calendar: Calendar = .current) -> String {
        let hour = calendar.component(.hour, from: date)
        let salute: String
        switch hour {
        case 5..<13: salute = "Buongiorno"
        case 13..<18: salute = "Buon pomeriggio"
        default: salute = "Buonasera"
        }
        let first = NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
        return first.isEmpty ? salute : "\(salute), \(first)"
    }

    // MARK: Status

    private var statusRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { statusChips }
            VStack(alignment: .leading, spacing: 8) { statusChips }
        }
    }

    @ViewBuilder
    private var statusChips: some View {
        OrbitaStatusChip(text: "100% LOCALE · NESSUN CLOUD", dot: OrbitaHUDColor.ok, tint: OrbitaHUDColor.ok)
        serverChip(servers.lmStudio)
        serverChip(servers.ollama)
        OrbitaMemoryChip()
    }

    private func serverChip(_ server: OrbitaLocalServersMonitor.Server) -> some View {
        let detail: String
        if !server.online {
            detail = "spento"
        } else if let first = server.models.first {
            detail = server.models.count > 1 ? "\(first) +\(server.models.count - 1)" : first
        } else {
            detail = "in linea"
        }
        let linked = OrbitaLocalServersMonitor.isLinked(
            server, providers: providerManager.configuration.providers)
        return HStack(spacing: 8) {
            OrbitaStatusChip(
                text: "\(server.name.uppercased()) :\(server.port) · \(detail)",
                dot: server.online ? OrbitaHUDColor.ok : OrbitaHUDColor.idle,
                tint: server.online ? OrbitaPalette.text : OrbitaPalette.textMuted)
            if server.online && !linked {
                OrbitaHUDLinkButton(title: "Collega") {
                    OrbitaLocalServersMonitor.link(server)
                }
                .help(Text(verbatim: "Aggiunge \(server.name) ai provider: i suoi modelli compaiono nel selettore della chat."))
            }
        }
    }

    // MARK: VEGA

    private var vegaPanel: some View {
        HStack(alignment: .center, spacing: 20) {
            VegaNebulaView(size: 150)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Circle().fill(OrbitaHUDColor.ok).frame(width: 7, height: 7)
                        .shadow(color: OrbitaHUDColor.ok, radius: 4)
                    Text(verbatim: "VEGA · in ascolto")
                        .font(OrbitaHUDFont.panelTitle)
                        .tracking(1.4)
                        .foregroundStyle(OrbitaPalette.text)
                }
                Text(verbatim: "Chiedi qualcosa o dai un compito: VEGA lo esegue o lo passa allo squadrone.")
                    .font(OrbitaHUDFont.body)
                    .foregroundStyle(OrbitaPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 0) {
                    Text(verbatim: "›")
                        .font(OrbitaHUDFont.panelTitle)
                        .foregroundStyle(OrbitaPalette.cyan)
                        .padding(.leading, 10)
                    TextField(text: $command) {
                        Text(verbatim: "COMANDO").foregroundStyle(OrbitaPalette.textMuted)
                    }
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(OrbitaPalette.text)
                    .focused($commandFocused)
                    .onSubmit(runCommand)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 9)
                    Button(action: runCommand) {
                        Text(verbatim: "ESEGUI")
                            .font(OrbitaHUDFont.label)
                            .tracking(1.2)
                            .foregroundStyle(OrbitaPalette.space)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(OrbitaPalette.cyan)
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.return, modifiers: [.command])
                }
                .background(OrbitaPalette.space.opacity(0.7))
                .overlay(Rectangle().stroke(commandFocused ? OrbitaPalette.cyan : OrbitaPalette.line, lineWidth: 1))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(OrbitaPalette.panel.opacity(0.82))
        .overlay(Rectangle().stroke(OrbitaPalette.line, lineWidth: 1))
        .overlay(OrbitaCornerBrackets(length: 14).stroke(OrbitaPalette.cyan, lineWidth: 1.5))
    }

    private func runCommand() {
        let text = command.trimmingCharacters(in: .whitespacesAndNewlines)
        windowState.showMainSurface(.chat)
        windowState.startNewChat(with: Agent.defaultId)
        command = ""
        guard !text.isEmpty else {
            windowState.focusComposer()
            return
        }
        DispatchQueue.main.async {
            windowState.session.send(text, directUserSend: true)
        }
    }

    // MARK: Squad

    private var squad: [Agent] {
        agentManager.agents.filter { $0.id != Agent.defaultId }
    }

    private var squadPanel: some View {
        OrbitaHUDPanel(
            title: "Squadrone di agenti",
            accessory: {
                OrbitaHUDLinkButton(title: "+ Nuovo agente") { windowState.showMainSurface(.newAgent) }
            },
            content: {
                if squad.isEmpty {
                    Text(verbatim: "Nessun agente ancora. Creane uno, o chiedi a VEGA di farlo per te.")
                        .font(OrbitaHUDFont.body)
                        .foregroundStyle(OrbitaPalette.textMuted)
                } else {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 150, maximum: 260), spacing: 10)],
                        alignment: .leading, spacing: 10
                    ) {
                        ForEach(squad) { agent in
                            OrbitaAgentTile(agent: agent) {
                                windowState.showMainSurface(.chat)
                                windowState.startNewChat(with: agent.id)
                            }
                        }
                    }
                }
            })
    }

    // MARK: Projects

    private var projectsPanel: some View {
        OrbitaHUDPanel(title: "Progetti attivi") {
            OrbitaHUDLinkButton(title: "Tutti i progetti ›") { windowState.showSettings(tab: .projects) }
        } content: {
            let active = Array(projects.projects.prefix(6))
            if active.isEmpty {
                Text(verbatim: "Nessun progetto. Aprili con \u{201C}Tutti i progetti\u{201D} qui sopra e crea il primo.")
                    .font(OrbitaHUDFont.body)
                    .foregroundStyle(OrbitaPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(active) { project in
                        Button {
                            windowState.showMainSurface(.chat)
                            windowState.startNewChat(in: project)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: project.name)
                                    .font(OrbitaHUDFont.bodyStrong)
                                    .foregroundStyle(OrbitaPalette.text)
                                    .lineLimit(1)
                                if let path = project.folderPath, !path.isEmpty {
                                    Text(verbatim: (path as NSString).abbreviatingWithTildeInPath)
                                        .font(OrbitaHUDFont.monoSmall)
                                        .foregroundStyle(OrbitaPalette.textMuted)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

/// RAM in use over total, from the system monitor. Kept in its own view so
/// its two-second updates redraw only this chip.
private struct OrbitaMemoryChip: View {
    @ObservedObject private var monitor = SystemMonitorService.shared

    var body: some View {
        OrbitaStatusChip(
            text: String(format: "RAM %.1f / %.0f GB", monitor.usedMemoryGB, monitor.totalMemoryGB),
            tint: OrbitaPalette.textMuted)
    }
}

/// One agent of the squad: emblem, name, what it does, and its state.
private struct OrbitaAgentTile: View {
    let agent: Agent
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                AgentAvatarView(
                    mascotId: agent.avatar,
                    name: agent.displayName,
                    tint: theme.dataInk(seed: agent.name),
                    diameter: 36,
                    customImageURL: agent.customAvatarURL,
                    monogramFontSize: 14
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: agent.displayName)
                        .font(OrbitaHUDFont.bodyStrong)
                        .foregroundStyle(OrbitaPalette.text)
                        .lineLimit(1)
                    Text(verbatim: agent.description)
                        .font(.system(size: 11))
                        .foregroundStyle(OrbitaPalette.textMuted)
                        .lineLimit(1)
                    Text(verbatim: "● pronto")
                        .font(OrbitaHUDFont.monoSmall)
                        .foregroundStyle(OrbitaHUDColor.ok)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(hovering ? OrbitaPalette.cyan.opacity(0.08) : OrbitaPalette.space.opacity(0.55))
            .overlay(Rectangle().stroke(hovering ? OrbitaPalette.cyan.opacity(0.7) : OrbitaPalette.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(agent.description)
    }
}

// MARK: - Active access

/// Which macOS accesses ORBITA holds right now, always in view on Home:
/// a filled dot for granted, a hollow one for off. Manage opens Settings →
/// Permissions.
struct OrbitaAccessPanel: View {
    let windowState: ChatWindowState
    @ObservedObject private var permissions = SystemPermissionService.shared
    @ObservedObject private var log = OrbitaAccessLog.shared

    static let shown: [SystemPermission] = [
        .calendar, .reminders, .contacts, .automationMail, .disk, .microphone, .screenRecording,
        .accessibility, .location,
    ]

    var body: some View {
        OrbitaHUDPanel(
            title: "Accessi attivi",
            accessory: {
                OrbitaHUDLinkButton(title: "Gestisci ›") { windowState.showSettings(tab: .permissions) }
            },
            content: {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(Self.shown, id: \.self) { permission in
                        let granted = permissions.isGranted(permission)
                        HStack(spacing: 8) {
                            Circle()
                                .fill(granted ? OrbitaHUDColor.ok : Color.clear)
                                .overlay(Circle().stroke(granted ? OrbitaHUDColor.ok : OrbitaHUDColor.idle, lineWidth: 1.2))
                                .frame(width: 8, height: 8)
                            Text(verbatim: Self.name(permission))
                                .font(OrbitaHUDFont.body)
                                .foregroundStyle(granted ? OrbitaPalette.text : OrbitaPalette.textMuted)
                            Spacer(minLength: 4)
                            Text(verbatim: granted ? "ATTIVO" : "spento")
                                .font(OrbitaHUDFont.monoSmall)
                                .foregroundStyle(granted ? OrbitaHUDColor.ok : OrbitaHUDColor.idle)
                        }
                    }
                    if !log.entries.isEmpty {
                        Rectangle().fill(OrbitaPalette.line).frame(height: 1).padding(.vertical, 4)
                        Text(verbatim: "ULTIME RICHIESTE")
                            .font(OrbitaHUDFont.monoSmall)
                            .tracking(1.2)
                            .foregroundStyle(OrbitaPalette.textMuted)
                        ForEach(log.entries.prefix(5)) { entry in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: "\(Self.time(entry.date)) \(entry.requester) › \(entry.subject)")
                                    .font(OrbitaHUDFont.monoSmall)
                                    .foregroundStyle(OrbitaPalette.text)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(verbatim: entry.outcome)
                                    .font(OrbitaHUDFont.monoSmall)
                                    .foregroundStyle(entry.granted ? OrbitaHUDColor.ok : OrbitaHUDColor.busy)
                            }
                        }
                    }
                }
            })
    }

    static func time(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "dd.MM HH:mm"
        return f.string(from: date)
    }

    static func name(_ permission: SystemPermission) -> String {
        switch permission {
        case .calendar: return "Calendario"
        case .reminders: return "Promemoria"
        case .contacts: return "Contatti"
        case .automationMail: return "Posta"
        case .disk: return "Accesso completo al disco"
        case .microphone: return "Microfono"
        case .screenRecording: return "Registrazione schermo"
        case .accessibility: return "Accessibilità"
        case .location: return "Posizione"
        default: return permission.displayName
        }
    }
}
