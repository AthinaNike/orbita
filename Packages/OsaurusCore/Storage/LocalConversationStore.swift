//
//  LocalConversationStore.swift
//  ORBITA
//
//  Archivio delle chat aperto e solo locale, al posto di `SyncConversationStore`
//  (che dipendeva dal componente proprietario OsaurusSync).
//
//  Ogni chat è un file JSON in `<root>/conversations/<id>.json`, scritto in modo
//  atomico. All'apertura si legge l'indice dei metadati (le chat senza turni)
//  e lo si tiene in memoria; i turni si leggono dal file quando servono.
//  Tutte le scritture passano da una coda seriale, e le letture aspettano le
//  scritture in coda, così una lettura vede sempre l'ultima scrittura.
//

import Foundation

final class LocalConversationStore: ConversationStore, @unchecked Sendable {
    static let shared = LocalConversationStore()

    private let queue = DispatchQueue(label: "orbita.conversations.store")
    private let lock = NSLock()
    private var opened = false
    /// Metadati di ogni chat (turni vuoti), per id.
    private var metadata: [UUID: ChatSessionData] = [:]
    /// Numero di turni di ogni chat, per id.
    private var turnCountsById: [UUID: Int] = [:]
    private let directoryOverride: URL?

    init(directory: URL? = nil) {
        directoryOverride = directory
    }

    var directory: URL {
        directoryOverride ?? OsaurusPaths.root().appendingPathComponent("conversations", isDirectory: true)
    }

    private func fileURL(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString.lowercased()).json", isDirectory: false)
    }

    private static let encoder: JSONEncoder = {
        // Date nel formato nativo di Foundation (secondi dal 2001): il giro
        // salva/rileggi è esatto, senza perdere i decimali dei secondi.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        return decoder
    }()

    // MARK: - Apertura

    func open() throws {
        try queue.sync {
            if lock.withLock({ opened }) { return }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var loaded: [UUID: ChatSessionData] = [:]
            var counts: [UUID: Int] = [:]
            let files = (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "json" {
                guard let session = readFile(file) else { continue }
                counts[session.id] = session.turns.count
                var meta = session
                meta.turns = []
                loaded[session.id] = meta
            }
            lock.withLock {
                metadata = loaded
                turnCountsById = counts
                opened = true
            }
        }
    }

    var isOpenNonBlocking: Bool { lock.withLock { opened } }

    #if DEBUG
        /// Dimentica l'indice in memoria, così il prossimo `open()` rilegge la
        /// cartella (i test cambiano `OsaurusPaths.overrideRoot`).
        func _resetForTesting() {
            queue.sync {
                lock.withLock {
                    metadata = [:]
                    turnCountsById = [:]
                    opened = false
                }
            }
        }
    #endif

    /// Aspetta (fino a `timeout` secondi) che le scritture in coda finiscano.
    /// Si usa all'uscita dell'app.
    func drain(timeout: TimeInterval) {
        let done = DispatchSemaphore(value: 0)
        queue.async { done.signal() }
        _ = done.wait(timeout: .now() + timeout)
    }

    // MARK: - Scrittura

    func saveSession(_ session: ChatSessionData) throws {
        try queue.sync { try writeNow(session) }
    }

    func saveSessionAsync(
        _ session: ChatSessionData,
        onSaved: (@Sendable () -> Void)?,
        onDropped: (@Sendable (ChatSessionData) -> Void)?
    ) {
        queue.async { [self] in
            guard lock.withLock({ opened }) else {
                onDropped?(session)
                return
            }
            do {
                try writeNow(session)
                onSaved?()
            } catch {
                print("[LocalConversationStore] salvataggio di \(session.id) fallito: \(error)")
                onDropped?(session)
            }
        }
    }

    func updateSessionTitleAsync(id: UUID, title: String, updatedAt: Date?) {
        mutateAsync(id: id) { session in
            session.title = title
            if let updatedAt { session.updatedAt = updatedAt }
        }
    }

    func updateSessionProjectAsync(id: UUID, projectId: UUID?) {
        mutateAsync(id: id) { $0.projectId = projectId }
    }

    func clearProjectAsync(projectId: UUID) {
        queue.async { [self] in
            let ids = lock.withLock { metadata.values.filter { $0.projectId == projectId }.map(\.id) }
            for id in ids { mutateNow(id: id) { $0.projectId = nil } }
        }
    }

    func updateSessionArchivedAsync(id: UUID, archived: Bool) {
        mutateAsync(id: id) { $0.archived = archived }
    }

    func updateSessionPinnedAsync(id: UUID, pinned: Bool) {
        mutateAsync(id: id) { $0.pinned = pinned }
    }

    func deleteSession(id: UUID) throws {
        try queue.sync { try deleteNow(id: id) }
    }

    func deleteSessionsAsync(
        ids: [UUID],
        onDropped: (@Sendable ([UUID]) -> Void)?,
        completion: (@Sendable () -> Void)?
    ) {
        queue.async { [self] in
            var dropped: [UUID] = []
            for id in ids {
                do { try deleteNow(id: id) } catch { dropped.append(id) }
            }
            if !dropped.isEmpty { onDropped?(dropped) }
            completion?()
        }
    }

    // MARK: - Lettura

    func loadSession(id: UUID) -> ChatSessionData? {
        queue.sync { readFile(fileURL(for: id)) }
    }

    func loadAllMetadata() -> [ChatSessionData] {
        queue.sync {
            lock.withLock { Array(metadata.values) }.sorted { $0.updatedAt > $1.updatedAt }
        }
    }

    func loadMetadata(forAgent agentId: UUID?, source: SessionSource?) -> [ChatSessionData] {
        loadAllMetadata().filter { session in
            (agentId == nil || session.agentId == agentId) && (source == nil || session.source == source)
        }
    }

    func loadMetadata(ids: [UUID]) -> [ChatSessionData] {
        queue.sync {
            lock.withLock { ids.compactMap { metadata[$0] } }
        }
    }

    func turnCounts(forAgent agentId: UUID?) -> [UUID: Int] {
        queue.sync {
            lock.withLock {
                var counts: [UUID: Int] = [:]
                for (id, meta) in metadata where agentId == nil || meta.agentId == agentId {
                    counts[id] = turnCountsById[id] ?? 0
                }
                return counts
            }
        }
    }

    func sessionIds(withContentContaining text: String) -> Set<UUID> {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return queue.sync {
            let ids = lock.withLock { Array(metadata.keys) }
            var found: Set<UUID> = []
            for id in ids {
                guard let session = readFile(fileURL(for: id)) else { continue }
                let matches =
                    session.title.localizedCaseInsensitiveContains(query)
                    || session.turns.contains { $0.content.localizedCaseInsensitiveContains(query) }
                if matches { found.insert(id) }
            }
            return found
        }
    }

    func findSession(source: SessionSource, externalKey: String, agentId: UUID?) -> ChatSessionData? {
        findSession(externalKey: externalKey, agentId: agentId) { $0.source == source }
    }

    func findSession(pluginId: String, externalKey: String, agentId: UUID?) -> ChatSessionData? {
        findSession(externalKey: externalKey, agentId: agentId) { $0.sourcePluginId == pluginId }
    }

    private func findSession(
        externalKey: String,
        agentId: UUID?,
        where matches: (ChatSessionData) -> Bool
    ) -> ChatSessionData? {
        let candidate = queue.sync {
            lock.withLock {
                metadata.values
                    .filter { $0.externalSessionKey == externalKey && $0.agentId == agentId && matches($0) }
                    .max { $0.updatedAt < $1.updatedAt }
            }
        }
        guard let candidate else { return nil }
        return loadSession(id: candidate.id)
    }

    // MARK: - Interni (solo sulla coda)

    private func readFile(_ url: URL) -> ChatSessionData? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            return try Self.decoder.decode(ChatSessionData.self, from: data)
        } catch {
            print("[LocalConversationStore] lettura di \(url.lastPathComponent) fallita: \(error)")
            return nil
        }
    }

    private func writeNow(_ session: ChatSessionData) throws {
        guard lock.withLock({ opened }) else { throw LocalConversationStoreError.notOpen }
        let data = try Self.encoder.encode(session)
        try data.write(to: fileURL(for: session.id), options: [.atomic])
        var meta = session
        meta.turns = []
        lock.withLock {
            metadata[session.id] = meta
            turnCountsById[session.id] = session.turns.count
        }
    }

    private func mutateAsync(id: UUID, _ change: @escaping @Sendable (inout ChatSessionData) -> Void) {
        queue.async { [self] in mutateNow(id: id, change) }
    }

    private func mutateNow(id: UUID, _ change: (inout ChatSessionData) -> Void) {
        guard var session = readFile(fileURL(for: id)) else { return }
        change(&session)
        do {
            try writeNow(session)
        } catch {
            print("[LocalConversationStore] modifica di \(id) fallita: \(error)")
        }
    }

    private func deleteNow(id: UUID) throws {
        let url = fileURL(for: id)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        lock.withLock {
            metadata[id] = nil
            turnCountsById[id] = nil
        }
    }
}

enum LocalConversationStoreError: Error, LocalizedError {
    case notOpen

    var errorDescription: String? {
        switch self {
        case .notOpen: return "L'archivio delle chat non è aperto"
        }
    }
}
