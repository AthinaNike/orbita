//
//  ChannelAccountServices.swift
//  osaurus
//
//  One service instance per channel account. The primary account is the
//  shared instance; every extra bot or workspace gets its own, keyed by
//  connection id, reading its own settings file and token.
//

import Foundation
import os

enum ChannelAccountServices {
    private struct Instances: @unchecked Sendable {
    }

    private static let instances = OSAllocatedUnfairLock(initialState: Instances())

    /// Drops a removed account's instance.
    static func forget(_ connectionId: String) {
        let id = normalized(connectionId)
        instances.withLock { cache in
            cache.discord[id] = nil
            cache.telegram[id] = nil
            cache.slack[id] = nil
        }
    }

    /// The sign-in session an extra bot's id names (`discord-<session>`).
    static func sessionId(_ connectionId: String, kind: AgentChannelKind) -> UUID? {
        let prefix = ChannelAccounts.extraPrefix(kind)
        guard connectionId.hasPrefix(prefix) else { return nil }
        return UUID(uuidString: String(connectionId.dropFirst(prefix.count)))
    }

    private static func normalized(_ connectionId: String) -> String {
        AgentChannelConnection.normalizedId(connectionId).lowercased()
    }
}
