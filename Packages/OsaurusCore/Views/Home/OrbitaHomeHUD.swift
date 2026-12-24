//
//  OrbitaHomeHUD.swift
//  osaurus
//
//  ORBITA's Home, after the "Plancia" boards: the greeting, the projects
//  and the active accesses, the agents in orbit around VEGA with the
//  command box, and the instruments (memory, speed, local servers).
//  Everything shown is live state; nothing here reaches past this Mac.
//

import SwiftUI

// MARK: - Typography

enum OrbitaHUDFont {
    static let mono = Font.system(size: 11, weight: .medium, design: .monospaced)
    static let monoSmall = Font.system(size: 10, weight: .medium, design: .monospaced)
    static let label = Font.system(size: 11, weight: .semibold, design: .monospaced)
    /// Dates, paths and model names.
    static let stamp = Font.system(size: 12, design: .monospaced)
    static let heading = Font.system(size: 12, weight: .semibold, design: .monospaced)
    static let title = Font.system(size: 28, weight: .semibold, design: .default)
    static let body = Font.system(size: 13, weight: .regular)
}

/// A HUD text button: uppercase monospaced label in the accent.
struct OrbitaHUDLinkButton: View {
    let title: String
    let action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        let palette = PlanciaPalette(theme)
        Button(action: action) {
            Text(verbatim: title.uppercased())
                .font(OrbitaHUDFont.label)
                .tracking(1.2)
                .foregroundStyle(hovering ? palette.text : palette.accent)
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

// MARK: - Home

/// ORBITA's Home, the "Plancia" board: projects and accesses on the left,
/// the agents in orbit around VEGA with the command box under them, and the
/// instruments on the right. Narrower windows put the side columns below.
struct OrbitaHomeHUD: View {
    /// How the three parts share the width they get.
    enum Arrangement: Equatable {
        /// Side columns on both sides of the orbit.
        case threeColumns
        /// The orbit on top, the side columns next to each other below it.
        case stacked

        static let sideWidth: CGFloat = 236
        static let instrumentsWidth: CGFloat = 176
        static let gap: CGFloat = 24

        static func fitting(_ width: CGFloat) -> Arrangement {
            width >= 980 ? .threeColumns : .stacked
        }

        /// What the message box, the line under it and the page's margins
        /// need below the orbit.
        static let belowOrbit: CGFloat = 260
        /// The greeting and its button, which sit above the orbit when stacked.
        static let stackedHeader: CGFloat = 130

        /// The square the orbit is drawn in: never wider than its design,
        /// and small enough to keep the message box in view.
        func orbitSide(in width: CGFloat, height: CGFloat) -> CGFloat {
            let room = self == .threeColumns
                ? width - Self.sideWidth - Self.instrumentsWidth - 2 * Self.gap : width
            let taken = Self.belowOrbit + (self == .stacked ? Self.stackedHeader : 0)
            return min(max(min(room, height - taken), 280), 620)
        }
    }

    /// The three columns at their design width.
    static let maxWidth: CGFloat = 1160

    let windowState: ChatWindowState
    /// The height Home is shown in.
    var viewportHeight: CGFloat = 900
    var onCustomize: () -> Void = {}

    @ObservedObject private var servers = OrbitaLocalServersMonitor.shared
    @ObservedObject private var providerManager = RemoteProviderManager.shared
    @ObservedObject private var agentManager = AgentManager.shared
    @ObservedObject private var projects = ProjectManager.shared
    @Environment(\.theme) private var theme
    @State private var command = ""
    @FocusState private var commandFocused: Bool
    @State private var width: CGFloat = 1100

    private var palette: PlanciaPalette { PlanciaPalette(theme) }

    var body: some View {
        let arrangement = Arrangement.fitting(width)
        let side = arrangement.orbitSide(in: width, height: viewportHeight)
        Group {
            switch arrangement {
            case .threeColumns:
                HStack(alignment: .top, spacing: Arrangement.gap) {
                    VStack(alignment: .leading, spacing: 32) {
                        header
                        projectsSection
                        OrbitaAccessPanel(windowState: windowState)
                    }
                    .frame(width: Arrangement.sideWidth, alignment: .topLeading)
                    centre(side: side)
                        .frame(maxWidth: .infinity)
                    instruments
                        .frame(width: Arrangement.instrumentsWidth)
                }
            case .stacked:
                VStack(alignment: .leading, spacing: 32) {
                    header
                    centre(side: side)
                        .frame(maxWidth: .infinity)
                    HStack(alignment: .top, spacing: 32) {
                        VStack(alignment: .leading, spacing: 32) {
                            projectsSection
                            OrbitaAccessPanel(windowState: windowState)
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        instruments
                            .frame(width: Arrangement.instrumentsWidth)
                    }
                }
            }
        }
        // `minWidth: 0` keeps the measured width the window's own: without
        // it the columns hold it at their width and never stack.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onAppear { servers.start() }
        .onDisappear { servers.stop() }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            TimelineView(.everyMinute) { context in
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: Self.stamp(context.date))
                        .font(OrbitaHUDFont.stamp)
                        .foregroundStyle(palette.accentSoft)
                    Text(verbatim: Self.greeting(context.date))
                        .font(OrbitaHUDFont.title)
                        .foregroundStyle(palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            .settingsLandingAnchor("home.overview")
            OrbitaHUDLinkButton(title: "Personalizza") { onCustomize() }
                .settingsLandingAnchor("home.customize")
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

    // MARK: Orbit and command

    private func centre(side: CGFloat) -> some View {
        VStack(spacing: 20) {
            PlanciaOrbit(
                vega: agentManager.agent(for: Agent.defaultId) ?? .default,
                squad: squad,
                side: side,
                onOpen: { agent in
                    windowState.showMainSurface(.chat)
                    windowState.startNewChat(with: agent.id)
                },
                onShowAll: { windowState.showSettings(tab: .agents) },
                onCreate: { windowState.showMainSurface(.newAgent) })
            VStack(spacing: 12) {
                commandBox
                Text(verbatim: squad.isEmpty
                    ? "Crea il primo agente, oppure parla con \(OrbitaBranding.orchestratorName)."
                    : "Scegli un agente sull\u{2019}orbita, oppure parla con \(OrbitaBranding.orchestratorName).")
                    .font(OrbitaHUDFont.body)
                    .foregroundStyle(palette.textMuted)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: 640)
        }
    }

    private var commandBox: some View {
        let shape = RoundedRectangle(cornerRadius: PlanciaComposer.radius, style: .continuous)
        return VStack(alignment: .leading, spacing: 10) {
            TextField(text: $command, axis: .vertical) {
                Text(verbatim: "Chiedi qualcosa a \(OrbitaBranding.orchestratorName) o dai un compito")
                    .foregroundStyle(palette.textMuted)
            }
            .textFieldStyle(.plain)
            .lineLimit(1...5)
            .font(.system(size: 16))
            .foregroundStyle(palette.text)
            .focused($commandFocused)
            .onSubmit(runCommand)
            .frame(minHeight: 32)
            .accessibilityLabel(Text(verbatim: "Comando per \(OrbitaBranding.orchestratorName)"))
            HStack(spacing: 14) {
                Button(action: continueInChat) {
                    Image(systemName: "plus")
                        .font(.system(size: 17))
                        .foregroundStyle(palette.textSoft)
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Text(verbatim: "Continua in chat per aggiungere file, cartelle o workflow"))
                .accessibilityLabel(Text(verbatim: "Continua in chat per aggiungere file, cartelle o workflow"))
                if let model = Self.shortModelName(agentManager.effectiveModel(for: Agent.defaultId)) {
                    Text(verbatim: model)
                        .font(OrbitaHUDFont.body)
                        .foregroundStyle(palette.textSoft)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Button(action: runCommand) { Image(systemName: "arrow.up") }
                    .buttonStyle(PlanciaRoundButtonStyle())
                    .keyboardShortcut(.return, modifiers: [.command])
                    .accessibilityLabel(Text("Send", bundle: .module))
            }
        }
        .padding(EdgeInsets(top: 14, leading: 18, bottom: 12, trailing: 14))
        .background(palette.panel, in: shape)
        .overlay(shape.strokeBorder(PlanciaPalette.chatLine, lineWidth: PlanciaComposer.lineWidth))
    }

    /// The model's own name, without the provider in front of it.
    static func shortModelName(_ id: String?) -> String? {
        guard let name = id?.split(separator: "/").last, !name.isEmpty else { return nil }
        return String(name)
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

    /// Carries the draft into a new VEGA chat, where the full composer is.
    private func continueInChat() {
        let draft = command
        windowState.showMainSurface(.chat)
        windowState.startNewChat(with: Agent.defaultId)
        command = ""
        DispatchQueue.main.async {
            if !draft.isEmpty { windowState.session.input = draft }
            windowState.focusComposer()
        }
    }

    private var squad: [Agent] {
        agentManager.agents.filter { $0.id != Agent.defaultId }
    }

    // MARK: Projects

    private var projectsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            PlanciaHeading("Progetti")
            let active = Array(projects.projects.prefix(5))
            if active.isEmpty {
                Text(verbatim: "Nessun progetto ancora.")
                    .font(OrbitaHUDFont.body)
                    .foregroundStyle(palette.textMuted)
            }
            ForEach(active) { project in
                Button {
                    windowState.showMainSurface(.chat)
                    windowState.startNewChat(in: project)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: project.name)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.text)
                            .lineLimit(1)
                        if let path = project.folderPath, !path.isEmpty {
                            Text(verbatim: (path as NSString).abbreviatingWithTildeInPath)
                                .font(OrbitaHUDFont.stamp)
                                .foregroundStyle(palette.textMuted)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            OrbitaHUDLinkButton(title: "Tutti i progetti \u{203A}") { windowState.showSettings(tab: .projects) }
        }
    }

    // MARK: Instruments

    private var instruments: some View {
        VStack(spacing: 22) {
            PlanciaHeading("Strumenti")
            PlanciaMemoryDial()
            PlanciaSpeedDial()
            VStack(spacing: 12) {
                serverStatus(servers.ollama)
                if servers.lmStudio.online { serverStatus(servers.lmStudio) }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func serverStatus(_ server: OrbitaLocalServersMonitor.Server) -> some View {
        let linked = OrbitaLocalServersMonitor.isLinked(
            server, providers: providerManager.configuration.providers)
        return VStack(spacing: 4) {
            HStack(spacing: 7) {
                PlanciaLamp(isOn: server.online)
                Text(verbatim: "\(server.name) \(server.online ? "acceso" : "spento")")
                    .font(OrbitaHUDFont.body)
                    .foregroundStyle(palette.textSoft)
            }
            if server.online, let first = server.models.first {
                Text(verbatim: server.models.count > 1 ? "\(first) e altri \(server.models.count - 1)" : first)
                    .font(OrbitaHUDFont.stamp)
                    .foregroundStyle(palette.textMuted)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            if server.online && !linked {
                OrbitaHUDLinkButton(title: "Collega") { OrbitaLocalServersMonitor.link(server) }
                    .help(Text(verbatim: "Aggiunge \(server.name) ai provider: i suoi modelli compaiono nel selettore della chat."))
            }
        }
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
    @Environment(\.theme) private var theme

    static let shown: [SystemPermission] = [
        .calendar, .reminders, .contacts, .automationMail, .disk, .microphone, .screenRecording,
        .accessibility, .location,
    ]

    var body: some View {
        let palette = PlanciaPalette(theme)
        VStack(alignment: .leading, spacing: 9) {
            PlanciaHeading("Accessi")
                .padding(.bottom, 5)
            ForEach(Self.shown, id: \.self) { permission in
                let granted = permissions.isGranted(permission)
                HStack(spacing: 10) {
                    PlanciaLamp(isOn: granted)
                    Text(verbatim: Self.name(permission))
                        .font(.system(size: 14))
                        .foregroundStyle(granted ? palette.text : palette.textMuted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 4)
                    Text(verbatim: granted ? "attivo" : "spento")
                        .font(OrbitaHUDFont.stamp)
                        .foregroundStyle(granted ? palette.ok : palette.textMuted)
                }
                .accessibilityElement(children: .combine)
            }
            if !log.entries.isEmpty {
                Text(verbatim: "Ultime richieste")
                    .font(OrbitaHUDFont.stamp)
                    .foregroundStyle(palette.textMuted)
                    .padding(.top, 8)
                ForEach(log.entries.prefix(5)) { entry in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: "\(Self.time(entry.date)) \(entry.requester) \u{203A} \(entry.subject)")
                            .font(OrbitaHUDFont.monoSmall)
                            .foregroundStyle(palette.text)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(verbatim: entry.outcome)
                            .font(OrbitaHUDFont.monoSmall)
                            .foregroundStyle(entry.granted ? palette.ok : palette.second)
                    }
                }
            }
            OrbitaHUDLinkButton(title: "Gestisci \u{203A}") { windowState.showSettings(tab: .permissions) }
                .padding(.top, 5)
        }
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
        case .disk: return "Accesso al disco"
        case .microphone: return "Microfono"
        case .screenRecording: return "Registrazione schermo"
        case .accessibility: return "Accessibilità"
        case .location: return "Posizione"
        default: return permission.displayName
        }
    }
}
