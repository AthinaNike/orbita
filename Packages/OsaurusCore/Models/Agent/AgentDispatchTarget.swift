//
//  AgentDispatchTarget.swift
//  osaurus
//
//  The agent a headless run executes. Spawn tools, schedules, watchers and
//  channel routes all carry one of these. The tagged form is kept so files
//  written by earlier versions keep decoding.
//

import Foundation

/// The agent a trigger runs.
public enum AgentDispatchTarget: Hashable, Sendable {
    /// An agent hosted by this instance (`AgentManager`).
    case local(UUID)

    public var localId: UUID? {
        switch self {
        case .local(let id): return id
        }
    }
}

// MARK: - Codable (legacy `UUID` fallback)

extension AgentDispatchTarget: Codable {
    private enum CodingKeys: String, CodingKey {
        case kind, id
    }

    private enum Kind: String, Codable {
        case local
    }

    /// Decodes both the tagged object form written by `encode(to:)` and a
    /// bare UUID string — the shape every pre-existing `agentId` field was
    /// persisted in — so stored schedules, watchers and channel routes keep
    /// decoding as `.local`.
    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let uuid = try? single.decode(UUID.self) {
            self = .local(uuid)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .local:
            self = .local(try container.decode(UUID.self, forKey: .id))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .local(let id):
            try container.encode(Kind.local, forKey: .kind)
            try container.encode(id, forKey: .id)
        }
    }
}

// MARK: - Keyed-container helpers for models that carry a legacy `agentId`

extension KeyedDecodingContainer {
    /// Read an `AgentDispatchTarget` from a model that historically persisted a bare
    /// `agentId` UUID (and, older still, `personaId`). Order: the new
    /// `target` key, then `agentId`, then `personaId`. nil when none are set, or when the stored
    /// target is of a kind this version no longer runs.
    func decodeAgentTarget(
        targetKey: K,
        legacyAgentIdKey: K,
        legacyPersonaIdKey: K? = nil
    ) throws -> AgentDispatchTarget? {
        if let target = try? decodeIfPresent(AgentDispatchTarget.self, forKey: targetKey) {
            return target
        }
        if let id = try decodeIfPresent(UUID.self, forKey: legacyAgentIdKey) {
            return .local(id)
        }
        if let personaKey = legacyPersonaIdKey,
            let id = try decodeIfPresent(UUID.self, forKey: personaKey)
        {
            return .local(id)
        }
        return nil
    }
}

extension KeyedEncodingContainer {
    /// Write an `AgentDispatchTarget` so BOTH the new `target` key and the legacy
    /// `agentId` key are populated.
    mutating func encodeAgentTarget(
        _ target: AgentDispatchTarget?,
        targetKey: K,
        legacyAgentIdKey: K
    ) throws {
        try encodeIfPresent(target, forKey: targetKey)
        try encodeIfPresent(target?.localId, forKey: legacyAgentIdKey)
    }
}

// MARK: - Resolution

/// Turns the identifiers a caller might hand us (UUID, crypto address or
/// display name) into an `AgentDispatchTarget`.
@MainActor
public enum AgentTargetResolver {
    public enum Failure: Error, Equatable, Sendable {
        case notFound
        /// The name matched more than one agent. The caller must use one of
        /// the listed ids instead.
        case ambiguous([String])
    }

    /// Resolve `identifier` against the agents on this Mac. Matching order:
    /// UUID, address, then display name (exact, case-insensitive).
    public static func resolve(
        _ identifier: String,
        localAgents: [Agent] = AgentManager.shared.agents
    ) -> Result<AgentDispatchTarget, Failure> {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.notFound) }

        if let uuid = UUID(uuidString: trimmed) {
            return localAgents.contains { $0.id == uuid } ? .success(.local(uuid)) : .failure(.notFound)
        }
        let folded = trimmed.lowercased()
        if let match = localAgents.first(where: { $0.agentAddress?.lowercased() == folded }) {
            return .success(.local(match.id))
        }
        let hits = localAgents.filter { $0.name.trimmingCharacters(in: .whitespaces).lowercased() == folded }
        switch hits.count {
        case 0: return .failure(.notFound)
        case 1: return .success(.local(hits[0].id))
        default: return .failure(.ambiguous(hits.map(\.id.uuidString)))
        }
    }
}
