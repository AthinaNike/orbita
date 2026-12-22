//
//  ChannelAccounts.swift
//  osaurus
//
//  Every Email account is its own channel connection. The primary account
//  keeps the channel's original id (`email`), so history, cursors, triggers
//  and bindings made before there were several keep working. Others get
//  `email-<id>`.
//
//  Nothing here is stored: accounts are the entries of `email.json`.
//

import Foundation

extension Notification.Name {
    /// An account's settings were removed; the object is its connection id.
    static let channelAccountSettingsChanged = Notification.Name("ai.osaurus.channelAccountSettingsChanged")
}

struct ChannelAccount: Equatable, Sendable, Identifiable {
    let kind: AgentChannelKind
    let connectionId: String
    /// The account's own name ("Work mail").
    let name: String
    let isPrimary: Bool
    /// The mail account's id.
    let reference: String?

    var id: String { connectionId }

    /// "Email · Work mail", or "Email" while the account has no name
    /// of its own yet.
    var displayName: String {
        name.isEmpty || name == kind.displayName ? kind.displayName : "\(kind.displayName) · \(name)"
    }
}

enum ChannelAccounts {
    /// Kinds that can hold more than one account.
    static let multiAccountKinds: [AgentChannelKind] = [.email]

    /// The original id of a native channel: its primary account.
    static func primaryConnectionId(_ kind: AgentChannelKind) -> String? {
        ChannelMessageSourceConfig.nativeConnectionId(for: kind)
    }

    // MARK: - Ids

    static func connectionId(emailAccount sourceConnectionId: String) -> String {
        "email-\(sourceConnectionId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
    }

    /// The prefix every extra account id of the kind starts with.
    static func extraPrefix(_ kind: AgentChannelKind) -> String { "\(kind.rawValue)-" }

    // MARK: - Lookup

    static func all() -> [ChannelAccount] {
        multiAccountKinds.flatMap(accounts(kind:))
    }

    /// The kind's accounts, the primary one first.
    static func accounts(kind: AgentChannelKind) -> [ChannelAccount] {
        guard let primaryId = primaryConnectionId(kind) else { return [] }
        switch kind {
        case .email:
            let accounts = EmailChannelConfigurationStore.load().accounts.map { account in
                ChannelAccount(
                    kind: .email, connectionId: account.channelConnectionId,
                    name: account.name.trimmingCharacters(in: .whitespacesAndNewlines),
                    isPrimary: account.channelConnectionId == primaryId,
                    reference: account.connectionId)
            }
            guard accounts.contains(where: \.isPrimary) else {
                let placeholder = ChannelAccount(
                    kind: .email, connectionId: primaryId, name: kind.displayName, isPrimary: true,
                    reference: nil)
                return [placeholder] + accounts
            }
            return accounts.sorted { $0.isPrimary && !$1.isPrimary }
        case .n8n, .customHTTP:
            return []
        }
    }

    static func account(connectionId: String) -> ChannelAccount? {
        let id = AgentChannelConnection.normalizedId(connectionId).lowercased()
        guard let kind = candidateKind(id) else { return nil }
        return accounts(kind: kind).first { $0.connectionId == id }
    }

    /// The native kind an id belongs to, when it is a channel account.
    static func kind(of connectionId: String) -> AgentChannelKind? {
        account(connectionId: connectionId)?.kind
    }

    static func isNative(_ connectionId: String) -> Bool {
        account(connectionId: connectionId) != nil
    }

    static func isPrimary(_ connectionId: String) -> Bool {
        let id = AgentChannelConnection.normalizedId(connectionId).lowercased()
        return AgentChannelKind.allCases.contains { primaryConnectionId($0) == id }
    }

    /// The account's display name, or nil for ids that aren't accounts.
    static func displayName(connectionId: String) -> String? {
        account(connectionId: connectionId)?.displayName
    }

    /// Whether a custom connection may use the id: native ids and the
    /// prefixes of extra accounts are taken.
    static func isReserved(_ connectionId: String) -> Bool {
        let id = AgentChannelConnection.normalizedId(connectionId).lowercased()
        return AgentChannelKind.allCases.contains { kind in
            guard let primary = primaryConnectionId(kind) else { return false }
            return id == primary || (multiAccountKinds.contains(kind) && id.hasPrefix(extraPrefix(kind)))
        }
    }

    private static func candidateKind(_ id: String) -> AgentChannelKind? {
        AgentChannelKind.allCases.first { kind in
            guard let primary = primaryConnectionId(kind) else { return false }
            return id == primary || (multiAccountKinds.contains(kind) && id.hasPrefix(extraPrefix(kind)))
        }
    }
}

/// An account's name: what the user typed, or else what the provider calls
/// it. Kept in `email.json`.
enum ChannelAccountNaming {
    /// Names Osaurus gave before the account had one of its own.
    static func isAutomatic(_ name: String, kind: AgentChannelKind) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == kind.displayName || trimmed == "Main" || trimmed == L("Main")
    }

    @MainActor
    static func rename(connectionId: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let account = ChannelAccounts.account(connectionId: connectionId) else { return }
        switch account.kind {
        case .email:
            var configuration = EmailChannelConfigurationStore.load()
            guard let index = configuration.accounts.firstIndex(where: { $0.channelConnectionId == account.connectionId })
            else { return }
            configuration.accounts[index].name = trimmed
            try? EmailChannelService.shared.saveConfiguration(configuration)
        default:
            return
        }
    }

    /// Names the account after what the provider calls it, unless the user
    /// already named it.
    @MainActor
    static func adopt(_ discovered: String?, connectionId: String) {
        guard let discovered = discovered?.trimmingCharacters(in: .whitespacesAndNewlines), !discovered.isEmpty,
            let account = ChannelAccounts.account(connectionId: connectionId),
            isAutomatic(account.name, kind: account.kind)
        else { return }
        rename(connectionId: connectionId, to: discovered)
    }
}
