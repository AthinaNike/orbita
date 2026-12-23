//
//  ProjectOrbitaSections.swift
//  osaurus
//
//  ORBITA's additions to a project's page, after the "Progetti" board of
//  the ORBITA mockup:
//  - each agent's own instructions for this project, on top of its general
//    instructions and the project's shared ones;
//  - the project's archive: its folder, Show in Finder, and a drop area
//    that files a document into the folder by kind.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Per-agent instructions

struct ProjectAgentInstructionsSection: View {
    let projectId: UUID
    @ObservedObject private var agentManager = AgentManager.shared

    /// VEGA plus every user agent.
    private var agents: [Agent] {
        let vega = agentManager.agents.first { $0.id == Agent.defaultId } ?? Agent.default
        return [vega] + agentManager.agents.filter { !$0.isBuiltIn }
    }

    var body: some View {
        SettingsSection(
            title: "Istruzioni degli agenti in questo progetto",
            subtitle:
                "Ogni agente tiene le sue istruzioni generali. Qui scrivi cosa deve fare in più, o in modo diverso, solo dentro questo progetto.",
            anchorId: "projects.agentInstructions"
        ) {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(agents) { agent in
                    ProjectAgentInstructionsEditor(projectId: projectId, agent: agent)
                }
            }
        }
    }
}

private struct ProjectAgentInstructionsEditor: View {
    let projectId: UUID
    let agent: Agent
    @Environment(\.theme) private var theme
    @State private var text = ""
    @State private var saveTask: Task<Void, Never>?
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                AgentAvatarView(
                    mascotId: agent.avatar,
                    name: agent.displayName,
                    tint: theme.dataInk(seed: agent.name),
                    diameter: 22,
                    customImageURL: agent.customAvatarURL,
                    monogramFontSize: 10
                )
                Text(verbatim: agent.displayName)
                    .font(SettingsFont.rowTitle)
                    .foregroundStyle(theme.text.primary)
                Text(verbatim: "local:")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(theme.text.tertiary)
            }
            SettingsTextEditor(
                text: $text,
                placeholder: L("Istruzioni per \(agent.displayName) in questo progetto…"),
                minHeight: 60,
                maxHeight: 180
            )
            .onChange(of: text) { scheduleSave() }
        }
        .onAppear {
            text = ProjectManager.shared.project(for: projectId)?.agentInstructions[agent.id.uuidString] ?? ""
            loaded = true
        }
        .onDisappear(perform: flush)
    }

    private func scheduleSave() {
        guard loaded else { return }
        saveTask?.cancel()
        let value = text
        saveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            save(value)
            saveTask = nil
        }
    }

    private func flush() {
        guard saveTask != nil else { return }
        saveTask?.cancel()
        saveTask = nil
        save(text)
    }

    private func save(_ value: String) {
        guard var project = ProjectManager.shared.project(for: projectId) else { return }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = agent.id.uuidString
        let before = project.agentInstructions[key]
        if trimmed.isEmpty {
            project.agentInstructions.removeValue(forKey: key)
        } else {
            project.agentInstructions[key] = value
        }
        guard project.agentInstructions[key] != before else { return }
        ProjectManager.shared.update(project)
    }
}

// MARK: - Archive and document intake

/// Where a dropped document goes inside the project folder, by its kind.
enum ProjectDocumentFiler {
    static func category(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "pdf", "doc", "docx", "txt", "md", "rtf", "pages", "odt", "tex", "epub": return "Documenti"
        case "xls", "xlsx", "csv", "tsv", "numbers", "ods": return "Fogli di calcolo"
        case "ppt", "pptx", "key", "odp": return "Presentazioni"
        case "png", "jpg", "jpeg", "heic", "gif", "svg", "webp", "tiff", "bmp", "psd": return "Immagini"
        case "mp3", "wav", "m4a", "aac", "flac", "aiff": return "Audio"
        case "mp4", "mov", "m4v", "avi", "mkv": return "Video"
        case "zip", "tar", "gz", "tgz", "7z", "rar", "dmg": return "Archivi"
        case "stl", "step", "stp", "iges", "igs", "fcstd", "f3d", "obj", "3mf", "dxf", "dwg": return "CAD e modelli 3D"
        case "swift", "py", "js", "ts", "c", "cpp", "h", "hpp", "rs", "go", "java", "kt", "rb", "sh", "json",
            "yaml", "yml", "toml", "xml", "html", "css", "ipynb":
            return "Codice e dati"
        default: return "Altro"
        }
    }

    /// Copies `source` into `<folder>/<category>/`, never overwriting: a
    /// name already there gets " 2", " 3", … Returns the relative path.
    static func file(_ source: URL, into folder: URL) throws -> String {
        let category = category(for: source)
        let destinationFolder = folder.appendingPathComponent(category, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
        let base = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension
        var candidate = destinationFolder.appendingPathComponent(source.lastPathComponent)
        var n = 2
        while fm.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            candidate = destinationFolder.appendingPathComponent(name)
            n += 1
        }
        try fm.copyItem(at: source, to: candidate)
        return "\(category)/\(candidate.lastPathComponent)"
    }
}

struct ProjectArchiveSection: View {
    let projectId: UUID
    @Environment(\.theme) private var theme
    @ObservedObject private var projectManager = ProjectManager.shared
    @State private var targeted = false
    @State private var filed: [String] = []
    @State private var lastError: String?
    @State private var kinds: [PlanciaArchiveCount.Kind] = []
    @State private var countIsPartial = false
    /// Bumps after each filing, to count again.
    @State private var filings = 0

    private var project: Project? { projectManager.project(for: projectId) }

    private var folderPath: String? {
        guard let path = project?.folderPath, !path.isEmpty else { return nil }
        return path
    }

    var body: some View {
        SettingsSection(
            title: "Archivio del progetto",
            subtitle:
                "La cartella del progetto su questo Mac. I documenti che aggiungi qui vengono archiviati al suo interno, in una sottocartella per tipo.",
            anchorId: "projects.archive"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "externaldrive")
                        .foregroundStyle(PlanciaPalette(theme).accent)
                    Text(verbatim: folderPath.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Nessuna cartella: sceglila in Working Folder")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(folderPath == nil ? theme.text.tertiary : theme.text.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    if folderPath != nil {
                        SettingsButton(.secondary, "Apri nel Finder", icon: "folder", size: .compact) {
                            openInFinder()
                        }
                        .settingsLandingAnchor("projects.showInFinder")
                    }
                }

                if !kinds.isEmpty {
                    PlanciaArchiveCounts(kinds: kinds, isPartial: countIsPartial)
                }

                dropZone
                    .settingsLandingAnchor("projects.addDocument")

                if let lastError {
                    Text(verbatim: lastError)
                        .font(SettingsFont.rowDescription)
                        .foregroundStyle(theme.status.error.foreground)
                }
                if !filed.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(filed, id: \.self) { line in
                            Text(verbatim: "Archiviato: \(line)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(PlanciaPalette(theme).accentSoft)
                        }
                    }
                }
            }
            .task(id: "\(folderPath ?? "")#\(filings)") { await count() }
        }
    }

    /// Counts off the main actor: a folder can hold thousands of files.
    private func count() async {
        guard let folder = resolveFolder() else {
            kinds = []
            return
        }
        let counting = Task.detached(priority: .utility) {
            let scoped = folder.startAccessingSecurityScopedResource()
            defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
            return PlanciaArchiveCount.kinds(in: folder)
        }
        let result = await withTaskCancellationHandler {
            await counting.value
        } onCancel: {
            counting.cancel()
        }
        guard !Task.isCancelled else { return }
        kinds = result.kinds
        countIsPartial = result.isPartial
    }

    private var dropZone: some View {
        VStack(spacing: 6) {
            Image(systemName: "tray.and.arrow.down")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(PlanciaPalette(theme).accent)
            Text(verbatim: "Aggiungi un documento a questo progetto")
                .font(SettingsFont.rowTitle)
                .foregroundStyle(theme.text.primary)
            Text(verbatim: folderPath == nil
                ? "Prima scegli la cartella del progetto."
                : "Trascina qui i file, oppure fai clic per sceglierli. ORBITA li archivia per tipo.")
                .font(SettingsFont.rowDescription)
                .foregroundStyle(theme.text.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
        .background(targeted ? PlanciaPalette(theme).accent.opacity(0.10) : Color.clear)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(
                    targeted ? PlanciaPalette(theme).accent : theme.border.default,
                    style: StrokeStyle(lineWidth: 1.2, dash: [6, 5]))
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: chooseFiles)
        .onDrop(of: [UTType.fileURL], isTargeted: $targeted) { providers in
            loadURLs(from: providers)
            return folderPath != nil
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private func chooseFiles() {
        guard folderPath != nil else { return }
        Task { @MainActor in
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = true
            panel.title = L("Add documents to the project")
            panel.prompt = L("Add")
            guard await panel.beginModal() == .OK else { return }
            fileAll(panel.urls)
        }
    }

    private func loadURLs(from providers: [NSItemProvider]) {
        for provider in providers {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in fileAll([url]) }
            }
        }
    }

    private func fileAll(_ urls: [URL]) {
        guard let folder = resolveFolder() else {
            lastError = "Non riesco ad aprire la cartella del progetto."
            return
        }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        lastError = nil
        for url in urls {
            let sourceScoped = url.startAccessingSecurityScopedResource()
            defer { if sourceScoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let relative = try ProjectDocumentFiler.file(url, into: folder)
                filed.insert("\(url.lastPathComponent) → \(relative)", at: 0)
            } catch {
                lastError = "\(url.lastPathComponent): \(error.localizedDescription)"
            }
        }
        if filed.count > 8 { filed = Array(filed.prefix(8)) }
        filings += 1
    }

    private func resolveFolder() -> URL? {
        if let data = project?.folderBookmark {
            var stale = false
            if let url = try? URL(
                resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil,
                bookmarkDataIsStale: &stale)
            {
                return url
            }
        }
        return folderPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    private func openInFinder() {
        guard let folder = resolveFolder() else { return }
        let scoped = folder.startAccessingSecurityScopedResource()
        NSWorkspace.shared.activateFileViewerSelecting([folder])
        if scoped { folder.stopAccessingSecurityScopedResource() }
    }
}
