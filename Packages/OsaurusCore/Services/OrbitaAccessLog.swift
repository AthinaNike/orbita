//
//  OrbitaAccessLog.swift
//  osaurus
//
//  ORBITA keeps a short record of every access request it answered: which
//  agent asked, for what, and what was decided. Home's Accessi attivi panel
//  shows the latest, so access never happens out of sight. Saved on this
//  Mac only.
//

import Foundation

@MainActor
final class OrbitaAccessLog: ObservableObject {
    static let shared = OrbitaAccessLog()

    struct Entry: Codable, Identifiable, Equatable {
        var id = UUID()
        let date: Date
        /// Who asked: an agent's name, or VEGA.
        let requester: String
        /// What it asked for: a tool or a macOS permission.
        let subject: String
        /// The answer, in words.
        let outcome: String
        let granted: Bool
    }

    static let limit = 50
    private static let defaultsKey = "orbita.accessLog"

    @Published private(set) var entries: [Entry]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
            let decoded = try? JSONDecoder().decode([Entry].self, from: data)
        {
            entries = decoded
        } else {
            entries = []
        }
    }

    func record(requester: String?, subject: String, outcome: String, granted: Bool) {
        let name = requester.flatMap { $0.isEmpty ? nil : $0 } ?? OrbitaBranding.orchestratorName
        entries.insert(
            Entry(date: Date(), requester: name, subject: subject, outcome: outcome, granted: granted), at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: Self.defaultsKey) }
    }

    func clear() {
        entries = []
        defaults.removeObject(forKey: Self.defaultsKey)
    }
}
