//
//  AgentChannelPendingContactApproval.swift
//  osaurus
//
//  Allow / Deny for a native channel's pending contact. Allowing writes the
//  real room and sender ids into that channel's own allowlists, the same
//  fields its Receiving step edits, so there is no second list to keep in
//  sync. n8n approvals stay in its sheet, which owns that configuration.
//

import Foundation

enum AgentChannelPendingContactApprovalError: LocalizedError, Equatable {
    case channelUnavailable
    case unsupportedKind(AgentChannelKind)

    var errorDescription: String? {
        switch self {
        case .channelUnavailable:
            return L("This channel is no longer set up.")
        case .unsupportedKind(let kind):
            return L("\(kind.displayName) approvals are handled in its own settings.")
        }
    }
}

enum AgentChannelPendingContactApproval {
    /// Adds the sender to the channel's allowlist, then refreshes its
    /// listener and clears the request. `allowsSending` also lets agents
    /// send from that account; the global Sending switch still applies.
    static func allow(_ contact: AgentChannelPendingContact, allowsSending: Bool = false) async throws {
        switch contact.kind {
        case .email:
            let service = EmailChannelService.shared
            var configuration = service.configuration()
            guard
                let index = configuration.accounts.firstIndex(where: {
                    $0.channelConnectionId == contact.connectionId
                })
            else { throw AgentChannelPendingContactApprovalError.channelUnavailable }
            configuration.accounts[index].senderAllowlist = appending(
                contact.senderId, to: configuration.accounts[index].senderAllowlist)
            if allowsSending { configuration.accounts[index].writeEnabled = true }
            try service.saveConfiguration(configuration)
            await AgentChannelTransportSupervisor.shared.refreshEmailRuntime()
        case .n8n, .customHTTP:
            throw AgentChannelPendingContactApprovalError.unsupportedKind(contact.kind)
        }
        await AgentChannelPendingContactCenter.shared.resolve(contact)
    }

    /// Clears the request and stops asking about this sender for the rest
    /// of the session. Nothing is written to the allowlists.
    static func deny(_ contact: AgentChannelPendingContact) async {
        await AgentChannelPendingContactCenter.shared.deny(contact)
    }

    static func appending(_ id: String?, to list: [String]) -> [String] {
        guard let id = id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty, !list.contains(id) else {
            return list
        }
        return list + [id]
    }
}
