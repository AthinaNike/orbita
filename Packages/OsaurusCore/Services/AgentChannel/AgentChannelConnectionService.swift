//
//  AgentChannelConnectionService.swift
//  osaurus
//
//  Standard action dispatcher for agent communication channels.
//

import Foundation

enum AgentChannelConnectionServiceError: LocalizedError, Equatable, Sendable {
    case connectionNotFound(String)
    case connectionDisabled(String)
    case globalWritesDisabled(generation: Int)
    case unsupportedKind(AgentChannelKind)
    case unsupportedAction(action: AgentChannelAction, connectionId: String)
    case customExecutionNotImplemented(String)

    var errorDescription: String? {
        switch self {
        case .connectionNotFound(let connectionId):
            return L("Agent channel connection `\(connectionId)` is not configured.")
        case .connectionDisabled(let connectionId):
            return L("Agent channel connection `\(connectionId)` is disabled.")
        case .globalWritesDisabled(let generation):
            return L("Global Agent Channel writes are disabled by the write kill switch (generation \(generation)).")
        case .unsupportedKind(let kind):
            return L("Agent channel kind `\(kind.rawValue)` is not executable yet.")
        case .unsupportedAction(let action, let connectionId):
            return L("Agent channel connection `\(connectionId)` does not support `\(action.rawValue)`.")
        case .customExecutionNotImplemented(let connectionId):
            return L("Custom JSON channel `\(connectionId)` is configured, but custom HTTP execution is not enabled yet.")
        }
    }
}

final class AgentChannelConnectionService: @unchecked Sendable {
    static let shared = AgentChannelConnectionService()

    private static let emailConnectionId = AgentChannelConnection.nativeEmailConnectionId
    private let emailService: EmailChannelService
    private let customJSONRunner: any AgentChannelCustomJSONRunning
    private let writeKillSwitch: ChannelWriteKillSwitch

    init(
        emailService: EmailChannelService = .shared,
        customJSONRunner: any AgentChannelCustomJSONRunning = AgentChannelCustomJSONRunner(),
        writeKillSwitch: ChannelWriteKillSwitch = .shared
    ) {
        self.emailService = emailService
        self.customJSONRunner = customJSONRunner
        self.writeKillSwitch = writeKillSwitch
    }

    /// One row per channel account (every mail account),
    /// then the custom connections.
    func listConnections() -> [[String: Any]] {
        var rows: [[String: Any]] = []
        let email = emailService.configuration()
        let emailIds = email.accounts.isEmpty ? [Self.emailConnectionId] : email.accounts.map(\.channelConnectionId)
        for id in emailIds { rows.append(emailConnectionDictionary(id)) }
        let customRows = AgentChannelConfigurationStore.load().connections
            .filter { !ChannelAccounts.isReserved($0.id) }
            .map(connectionDictionary)
        rows.append(contentsOf: customRows)
        return rows
    }

    func diagnostics(connectionId: String?) async -> [String: Any] {
        do {
            let connection = try resolveConnection(connectionId)
            switch connection.kind {
            case .email:
                let diagnostics = await emailService.diagnostics(channelConnectionId: connection.id)
                var payload = diagnostics.dictionary
                payload["connection_id"] = connection.id
                payload["kind"] = connection.kind.rawValue
                payload["standard_actions"] = connection.supportedActions.map(\.rawValue)
                payload["action_policies"] = actionPolicies(for: connection).map(\.dictionary)
                payload["relay_receive_policy"] = relayReceivePolicy(for: connection).dictionary
                payload["message_store"] = emailService.messageStoreDiagnostics()
                payload["transport_health"] = await AgentChannelTransportHealthCenter.shared
                    .allStates(connectionId: connection.id)
                    .map(\.dictionary)
                payload["receive_transport"] = [
                    "status": diagnostics.receiveReady ? "configured" : "not_configured",
                    "transport_id": EmailChannelTransportRuntime.transportId,
                    "summary": "Watched mailboxes are checked when Receive Mail is on, at least one account is watched, and allowed senders are configured.",
                ]
                return payload
            case .customHTTP:
                var payload = await customJSONRunner.diagnostics(connection: connection)
                payload["standard_actions"] = connection.supportedActions.map(\.rawValue)
                payload["custom_actions"] = connection.customHTTP?.actions.keys.sorted() ?? []
                payload["action_policies"] = actionPolicies(for: connection).map(\.dictionary)
                payload["relay_receive_policy"] = relayReceivePolicy(for: connection).dictionary
                return payload
            case .n8n:
                // Outbound (optional push) rides the custom JSON runner; the
                // inbound webhook ingress owns receive health.
                var payload: [String: Any]
                if connection.customHTTP != nil {
                    payload = await customJSONRunner.diagnostics(connection: connection)
                } else {
                    payload = [
                        "connection_id": connection.id,
                        "kind": connection.kind.rawValue,
                        "status": connection.enabled ? "configured" : "disabled",
                        "outbound": "not_configured",
                    ]
                }
                payload["standard_actions"] = connection.supportedActions.map(\.rawValue)
                payload["action_policies"] = actionPolicies(for: connection).map(\.dictionary)
                payload["relay_receive_policy"] = relayReceivePolicy(for: connection).dictionary
                payload["inbound_ingress"] = await AgentChannelWebhookIngress.shared
                    .healthSnapshot(connectionId: connection.id)
                    .dictionary
                payload["receive_transport"] = [
                    "status": EventManager.channelListeners(kind: connection.kind, connectionId: connection.id)
                        .isEmpty ? "not_configured" : "configured",
                    "transport_id": AgentChannelWebhookIngress.transportId,
                    "summary":
                        "n8n posts verified envelopes to /channels/n8n/\(connection.id)/inbound and polls /channels/n8n/\(connection.id)/tasks/{task_id} for replies.",
                ]
                return payload
            }
        } catch {
            return [
                "status": "unavailable",
                "failure": error.localizedDescription,
            ]
        }
    }

    func listSpaces(connectionId: String?) async throws -> [[String: Any]] {
        let connection = try requireAction(.listSpaces, connectionId: connectionId)
        switch connection.kind {
        case .email:
            return await emailService.listSpaces(channelConnectionId: connection.id).map { row in
                var out = row
                out["connection_id"] = connection.id
                return out
            }
        case .customHTTP, .n8n:
            return try await customJSONRunner.listSpaces(connection: connection)
        }
    }

    func listRooms(connectionId: String?, spaceId: String) async throws -> [[String: Any]] {
        let connection = try requireAction(.listRooms, connectionId: connectionId)
        switch connection.kind {
        case .email:
            return await emailService.listRooms(spaceId: spaceId, channelConnectionId: connection.id).map { row in
                var out = row
                out["space_id"] = spaceId
                out["connection_id"] = connection.id
                return out
            }
        case .customHTTP, .n8n:
            return try await customJSONRunner.listRooms(connection: connection, spaceId: spaceId)
        }
    }

    func readMessages(connectionId: String?, roomId: String, limit: Int?) async throws -> [String: Any] {
        let connection = try requireAction(.readMessages, connectionId: connectionId)
        switch connection.kind {
        case .email:
            var payload = try emailService.readMailbox(roomId: roomId, limit: limit, channelConnectionId: connection.id)
            payload["connection_id"] = connection.id
            payload["standard_kind"] = "mailbox_messages"
            return payload
        case .customHTTP, .n8n:
            return try await customJSONRunner.readMessages(connection: connection, roomId: roomId, limit: limit)
        }
    }

    func readThread(connectionId: String?, threadId: String, limit: Int?) async throws -> [String: Any] {
        let connection = try requireAction(.readThread, connectionId: connectionId)
        switch connection.kind {
        case .email:
            var payload = try emailService.readThread(threadId: threadId, limit: limit, channelConnectionId: connection.id)
            payload["connection_id"] = connection.id
            payload["standard_kind"] = "thread_messages"
            return payload
        case .customHTTP, .n8n:
            return try await customJSONRunner.readThread(connection: connection, threadId: threadId, limit: limit)
        }
    }

    func searchMessages(
        connectionId: String?,
        query: String,
        roomIds: [String]?,
        limitPerRoom: Int?,
        maxMatches: Int?
    ) async throws -> [String: Any] {
        let connection = try requireAction(.searchMessages, connectionId: connectionId)
        switch connection.kind {
        case .email:
            var payload = try emailService.searchMessages(
                query: query, roomIds: roomIds, limitPerRoom: limitPerRoom, maxMatches: maxMatches,
                channelConnectionId: connection.id)
            payload["connection_id"] = connection.id
            payload["room_ids"] = roomIds ?? []
            payload["standard_kind"] = "message_search"
            return payload
        case .customHTTP, .n8n:
            return try await customJSONRunner.searchMessages(
                connection: connection,
                query: query,
                roomIds: roomIds,
                limitPerRoom: limitPerRoom,
                maxMatches: maxMatches
            )
        }
    }

    func draftMessage(connectionId: String?, roomId: String, content: String) throws -> [String: Any] {
        let connection = try requireAction(.draftMessage, connectionId: connectionId)
        switch connection.kind {
        case .customHTTP, .n8n:
            return try customJSONRunner.draftMessage(connection: connection, roomId: roomId, content: content)
        case .email:
            throw AgentChannelConnectionServiceError.unsupportedKind(connection.kind)
        }
    }

    func sendMessage(
        connectionId: String?,
        roomId: String,
        content: String,
        confirmSend: Bool
    ) async throws -> [String: Any] {
        let connection = try requireAction(.sendMessage, connectionId: connectionId)
        try requireGlobalWritesEnabled()
        switch connection.kind {
        case .customHTTP, .n8n:
            return try await customJSONRunner.sendMessage(
                connection: connection,
                roomId: roomId,
                content: content,
                confirmSend: confirmSend
            )
        case .email:
            throw AgentChannelConnectionServiceError.unsupportedKind(connection.kind)
        }
    }

    func replyThread(
        connectionId: String?,
        threadId: String,
        content: String,
        confirmSend: Bool
    ) async throws -> [String: Any] {
        let connection = try requireAction(.replyThread, connectionId: connectionId)
        try requireGlobalWritesEnabled()
        switch connection.kind {
        case .email:
            var payload = try await emailService.replyToThread(
                threadId: threadId,
                content: content,
                confirmSend: confirmSend,
                channelConnectionId: connection.id
            )
            payload["connection_id"] = connection.id
            payload["standard_kind"] = "thread_reply_sent"
            return payload
        case .customHTTP, .n8n:
            return try await customJSONRunner.replyThread(
                connection: connection,
                threadId: threadId,
                content: content,
                confirmSend: confirmSend
            )
        }
    }

    func editMessage(
        connectionId: String?,
        roomId: String,
        messageId: String,
        content: String,
        confirmSend: Bool
    ) async throws -> [String: Any] {
        let connection = try requireAction(.editMessage, connectionId: connectionId)
        try requireGlobalWritesEnabled()
        var payload: [String: Any]
        switch connection.kind {
        case .customHTTP, .n8n:
            payload = try await customJSONRunner.editMessage(
                connection: connection,
                roomId: roomId,
                messageId: messageId,
                content: content,
                confirmSend: confirmSend
            )
        case .email:
            throw AgentChannelConnectionServiceError.unsupportedKind(connection.kind)
        }
        payload["connection_id"] = connection.id
        payload["room_id"] = roomId
        payload["standard_kind"] = "message_edited"
        return payload
    }

    func deleteMessage(
        connectionId: String?,
        roomId: String,
        messageId: String,
        confirmSend: Bool
    ) async throws -> [String: Any] {
        let connection = try requireAction(.deleteMessage, connectionId: connectionId)
        try requireGlobalWritesEnabled()
        var payload: [String: Any]
        switch connection.kind {
        case .customHTTP, .n8n:
            payload = try await customJSONRunner.deleteMessage(
                connection: connection,
                roomId: roomId,
                messageId: messageId,
                confirmSend: confirmSend
            )
        case .email:
            throw AgentChannelConnectionServiceError.unsupportedKind(connection.kind)
        }
        payload["connection_id"] = connection.id
        payload["room_id"] = roomId
        payload["standard_kind"] = "message_deleted"
        return payload
    }

    func setReaction(
        connectionId: String?,
        roomId: String,
        messageId: String,
        reaction: String,
        adding: Bool,
        confirmSend: Bool
    ) async throws -> [String: Any] {
        let action: AgentChannelAction = adding ? .addReaction : .removeReaction
        let connection = try requireAction(action, connectionId: connectionId)
        try requireGlobalWritesEnabled()
        var payload: [String: Any]
        switch connection.kind {
        case .customHTTP, .n8n:
            payload = try await customJSONRunner.setReaction(
                connection: connection,
                roomId: roomId,
                messageId: messageId,
                reaction: reaction,
                adding: adding,
                confirmSend: confirmSend
            )
        case .email:
            throw AgentChannelConnectionServiceError.unsupportedKind(connection.kind)
        }
        payload["connection_id"] = connection.id
        payload["room_id"] = roomId
        payload["standard_kind"] = adding ? "reaction_added" : "reaction_removed"
        return payload
    }

    func sendTyping(
        connectionId: String?,
        roomId: String,
        confirmSend: Bool
    ) async throws -> [String: Any] {
        let connection = try requireAction(.sendTyping, connectionId: connectionId)
        try requireGlobalWritesEnabled()
        var payload: [String: Any]
        switch connection.kind {
        case .customHTTP, .n8n:
            payload = try await customJSONRunner.sendTyping(
                connection: connection,
                roomId: roomId,
                confirmSend: confirmSend
            )
        case .email:
            throw AgentChannelConnectionServiceError.unsupportedKind(connection.kind)
        }
        payload["connection_id"] = connection.id
        payload["room_id"] = roomId
        payload["standard_kind"] = "typing_sent"
        return payload
    }

    func authorizeInboundMessage(
        _ request: AgentChannelInboundMessageAuthorizationRequest,
        messageStore: AgentChannelMessageStore? = nil
    ) throws -> AgentChannelInboundAuthorizationDecision {
        let requestedConnectionId = request.connectionId.flatMap(Self.normalizedOptionalId)
        let providerEventId = request.providerEventId.flatMap(Self.normalizedOptionalId)
        let providerMessageId = request.providerMessageId.flatMap(Self.normalizedOptionalId)
        let spaceId = request.spaceId.flatMap(Self.normalizedOptionalId)
        let roomId = Self.normalizedId(request.roomId)
        let senderId = request.senderId.flatMap(Self.normalizedOptionalId)
        guard let requestedConnectionId else {
            return Self.inboundAuthorizationDeny(
                reason: "connection_id_required",
                connectionId: "",
                providerEventId: providerEventId,
                providerMessageId: providerMessageId,
                spaceId: spaceId,
                roomId: roomId,
                senderId: senderId
            )
        }

        let connection: AgentChannelConnection
        do {
            connection = try resolveConnection(requestedConnectionId)
        } catch AgentChannelConnectionServiceError.connectionNotFound(_) {
            return Self.inboundAuthorizationDeny(
                reason: "connection_not_found",
                connectionId: requestedConnectionId,
                providerEventId: providerEventId,
                providerMessageId: providerMessageId,
                spaceId: spaceId,
                roomId: roomId,
                senderId: senderId
            )
        }

        let policy = connection.inboundAuthorization

        func deny(
            _ reason: String,
            decision: AgentChannelInboundAuthorizationDecisionValue = .deny,
            details: [String: String] = [:]
        ) -> AgentChannelInboundAuthorizationDecision {
            AgentChannelInboundAuthorizationDecision(
                decision: decision,
                shouldDispatch: false,
                reason: reason,
                auditDecisionReason: policy.auditDecisionReason,
                connectionId: connection.id,
                providerEventId: providerEventId,
                providerMessageId: providerMessageId,
                spaceId: spaceId,
                roomId: roomId,
                senderId: senderId,
                details: details
            )
        }

        guard connection.enabled else {
            return deny("connection_disabled")
        }
        guard !policy.requireProviderEventId || providerEventId != nil else {
            return deny("provider_event_id_required")
        }
        guard policy.requireProviderEventId || providerMessageId != nil else {
            return deny("provider_message_id_required_for_receive_recording")
        }
        if !connection.spaceAllowlist.isEmpty {
            guard let spaceId, connection.spaceAllowlist.contains(spaceId) else {
                return deny("space_not_allowlisted")
            }
        } else if spaceId != nil, !policy.allowUnscopedSpaces {
            return deny("space_allowlist_required")
        }
        guard !policy.roomAllowlist.isEmpty, policy.roomAllowlist.contains(roomId) else {
            Self.recordPendingContact(request, connection: connection, roomAllowed: false)
            return deny("room_not_allowlisted")
        }
        if request.isSelfMessage, !policy.allowSelfMessages {
            return deny("self_message_denied")
        }
        if request.isBotMessage, !policy.allowBotMessages {
            return deny("bot_message_denied")
        }
        guard let senderId,
            !policy.senderAllowlist.isEmpty,
            connection.kind == .email
                ? EmailChannelConfiguration.allowlist(policy.senderAllowlist, contains: senderId)
                : policy.senderAllowlist.contains(senderId)
        else {
            Self.recordPendingContact(request, connection: connection, roomAllowed: true)
            return deny("sender_not_allowlisted")
        }
        if policy.requireProviderEventId {
            guard let messageStore else {
                return deny("message_store_required_for_replay_check")
            }
            do {
                if let providerEventId,
                    try messageStore.isEventSeen(connectionId: connection.id, providerEventId: providerEventId) {
                    return deny("duplicate_event_\(policy.duplicateBehavior)", decision: .duplicate)
                }
            } catch {
                return deny(
                    "authorization_store_error",
                    details: ["store_error": error.localizedDescription]
                )
            }
        }

        return AgentChannelInboundAuthorizationDecision(
            decision: .allow,
            shouldDispatch: true,
            reason: "allowed",
            auditDecisionReason: policy.auditDecisionReason,
            connectionId: connection.id,
            providerEventId: providerEventId,
            providerMessageId: providerMessageId,
            spaceId: spaceId,
            roomId: roomId,
            senderId: senderId
        )
    }

    /// Channels where an unknown person writing in an allowed room waits for
    /// approval.
    static let approvesSendersFromFirstMessage: Set<AgentChannelKind> = [.email]

    /// Turns a refused first message into an Allow / Deny request. n8n
    /// records its own from the verified ingress.
    static func shouldRecordPendingContact(
        _ request: AgentChannelInboundMessageAuthorizationRequest,
        kind: AgentChannelKind,
        roomAllowed: Bool
    ) -> Bool {
        guard roomAllowed, approvesSendersFromFirstMessage.contains(kind), !request.isBotMessage, !request.isSelfMessage,
            let senderId = request.senderId, !senderId.isEmpty
        else { return false }
        return true
    }

    private static func recordPendingContact(
        _ request: AgentChannelInboundMessageAuthorizationRequest,
        connection: AgentChannelConnection,
        roomAllowed: Bool
    ) {
        guard shouldRecordPendingContact(request, kind: connection.kind, roomAllowed: roomAllowed),
            let senderId = request.senderId
        else { return }
        let kind = connection.kind
        let connectionId = connection.id
        let roomId = request.roomId
        let senderName = request.senderName
        let eventId = request.providerEventId ?? request.providerMessageId ?? ""
        Task {
            await AgentChannelPendingContactCenter.shared.record(
                connectionId: connectionId,
                conversationId: roomId,
                senderId: senderId,
                senderDisplay: senderName,
                eventId: eventId,
                kind: kind,
                roomAllowed: roomAllowed
            )
        }
    }

    /// Resolved read-only view of a connection id (native projection or
    /// custom JSON row). Used by the proactive publish path to re-validate
    /// a binding's destination without duplicating the projection logic.
    func resolvedConnectionView(id: String) throws -> AgentChannelConnection {
        try resolveConnection(id)
    }

    private func requireAction(
        _ action: AgentChannelAction,
        connectionId: String?
    ) throws -> AgentChannelConnection {
        let connection = try resolveConnection(connectionId)
        guard connection.enabled else {
            throw AgentChannelConnectionServiceError.connectionDisabled(connection.id)
        }
        guard connection.supportedActions.contains(action) else {
            throw AgentChannelConnectionServiceError.unsupportedAction(
                action: action,
                connectionId: connection.id
            )
        }
        return connection
    }

    private func requireGlobalWritesEnabled() throws {
        let snapshot = writeKillSwitch.snapshot()
        guard snapshot.writeEnabled else {
            throw AgentChannelConnectionServiceError.globalWritesDisabled(generation: snapshot.generation)
        }
    }

    private func resolveConnection(_ connectionId: String?) throws -> AgentChannelConnection {
        let id = AgentChannelConnection.normalizedId(connectionId ?? "")
        let resolvedId = id.isEmpty ? Self.emailConnectionId : id
        let lowered = resolvedId.lowercased()
        if lowered.hasPrefix(ChannelAccounts.extraPrefix(.email)),
            emailService.configuration().account(channelConnectionId: lowered) != nil
        {
            return emailConnection(lowered)
        }
        if lowered == Self.emailConnectionId {
            return emailConnection(Self.emailConnectionId)
        }
        guard let connection = AgentChannelConfigurationStore.load().connection(id: resolvedId) else {
            throw AgentChannelConnectionServiceError.connectionNotFound(resolvedId)
        }
        return connection
    }

    // MARK: - Accounts

    private static func accountName(_ connectionId: String, kind: AgentChannelKind) -> String {
        ChannelAccounts.displayName(connectionId: connectionId) ?? kind.displayName
    }

    /// Reading is local (mail stored as it arrived) and the only write is a
    /// reply to received mail: email has no edits, deletes, reactions or
    /// typing, and agents can't start new mail to arbitrary addresses.
    private func emailConnection(_ channelConnectionId: String) -> AgentChannelConnection {
        let account = emailService.configuration().account(channelConnectionId: channelConnectionId)
        let rooms = account?.roomIds ?? []
        let writeEnabled = account?.writeEnabled ?? false
        return AgentChannelConnection(
            id: channelConnectionId,
            name: Self.accountName(channelConnectionId, kind: .email),
            kind: .email,
            enabled: true,
            supportedActions: [
                .diagnostics,
                .listSpaces,
                .listRooms,
                .readMessages,
                .readThread,
                .searchMessages,
                .replyThread,
            ],
            spaceAllowlist: account.map { [$0.connectionId] } ?? [],
            readRoomAllowlist: rooms,
            writeRoomAllowlist: writeEnabled ? rooms : [],
            writeEnabled: writeEnabled,
            defaultReadLimit: account?.defaultReadLimit ?? 25,
            // Credentials belong to the mail accounts (Mail, or the IMAP
            // password in the Keychain), not to the channel.
            secrets: [],
            inboundAuthorization: AgentChannelInboundAuthorizationPolicy(
                senderAllowlist: account?.senderAllowlist ?? [],
                roomAllowlist: rooms,
                allowUnscopedSpaces: false,
                allowBotMessages: false,
                allowSelfMessages: false,
                requireProviderEventId: true,
                auditDecisionReason: "email_receive_authorization"
            )
        )
    }

    private func emailConnectionDictionary(_ channelConnectionId: String) -> [String: Any] {
        let connection = emailConnection(channelConnectionId)
        var row = connectionDictionary(connection)
        let watched = !connection.spaceAllowlist.isEmpty
        row["credential_saved"] = watched
        row["configured"] = watched && !connection.readRoomAllowlist.isEmpty
        return row
    }

    private func connectionDictionary(_ connection: AgentChannelConnection) -> [String: Any] {
        [
            "id": connection.id,
            "name": connection.name,
            "kind": connection.kind.rawValue,
            "enabled": connection.enabled,
            "standard_actions": connection.supportedActions.map(\.rawValue),
            "space_allowlist": connection.spaceAllowlist,
            "read_room_allowlist": connection.readRoomAllowlist,
            "write_room_allowlist": connection.writeRoomAllowlist,
            "write_enabled": connection.writeEnabled,
            "default_read_limit": connection.defaultReadLimit,
            "secret_names": connection.secrets.map(\.name),
            "custom_http_configured": connection.customHTTP != nil,
            "inbound_authorization": connection.inboundAuthorization.dictionary,
            "action_policies": actionPolicies(for: connection).map(\.dictionary),
            "relay_receive_policy": relayReceivePolicy(for: connection).dictionary,
        ]
    }

    private func actionPolicies(for connection: AgentChannelConnection) -> [AgentChannelActionPolicy] {
        AgentChannelAction.allCases.map { action in
            actionPolicy(for: action, connection: connection)
        }
    }

    private func actionPolicy(
        for action: AgentChannelAction,
        connection: AgentChannelConnection
    ) -> AgentChannelActionPolicy {
        let statusAndReason = actionStatus(for: action, connection: connection)
        return AgentChannelActionPolicy(
            action: action,
            effect: statusAndReason.status == .unsupported ? .unsupportedConfiguredOnly : action.baseEffect,
            status: statusAndReason.status,
            reason: statusAndReason.reason,
            requiresConfirmation: action.requiresSendConfirmation,
            dedupeKey: dedupeKey(for: action),
            idempotencyRequired: action.requiresSendConfirmation,
            constraints: action.providerNeutralConstraints
        )
    }

    private func actionStatus(
        for action: AgentChannelAction,
        connection: AgentChannelConnection
    ) -> (status: AgentChannelActionStatus, reason: String?) {
        guard connection.enabled else {
            return (.disabled, "Connection is disabled.")
        }
        guard connection.supportedActions.contains(action) else {
            return (.unsupported, "Connection does not advertise this standard action.")
        }

        switch connection.kind {
        case .customHTTP, .n8n:
            guard let customHTTP = connection.customHTTP else {
                if connection.kind == .n8n {
                    return action == .diagnostics
                        ? (.available, nil)
                        : (.configuredOnly, "No outbound webhook is configured; replies are delivered by polling.")
                }
                return (.unavailable, "Custom HTTP configuration is missing.")
            }
            guard action == .diagnostics || customHTTP.actions[action.rawValue] != nil else {
                return (.unavailable, "No custom HTTP mapping is configured for this action.")
            }
            switch action {
            case .diagnostics:
                return (.available, nil)
            case .listSpaces:
                return (.available, nil)
            case .listRooms:
                guard !connection.spaceAllowlist.isEmpty else {
                    return (.unavailable, "No spaces are allowlisted for this connection.")
                }
                return (.available, nil)
            case .readMessages, .readThread, .searchMessages:
                guard !connection.readRoomAllowlist.isEmpty else {
                    return (.unavailable, "No rooms are allowlisted for read access.")
                }
                return (.available, nil)
            case .draftMessage, .sendMessage, .replyThread, .editMessage, .deleteMessage,
                .addReaction, .removeReaction, .sendTyping:
                guard connection.writeEnabled else {
                    return (.unavailable, "Write access is disabled for this connection.")
                }
                guard !connection.writeRoomAllowlist.isEmpty else {
                    return (.unavailable, "No rooms are allowlisted for write access.")
                }
                guard action == .draftMessage || writeKillSwitch.snapshot().writeEnabled else {
                    return (.unavailable, "Global Agent Channel writes are disabled.")
                }
                return (.available, nil)
            }
        case .email:
            switch action {
            case .diagnostics, .listSpaces:
                return (.available, nil)
            case .listRooms:
                guard !connection.spaceAllowlist.isEmpty else {
                    return (.unavailable, "No spaces are allowlisted for this connection.")
                }
                return (.available, nil)
            case .readMessages, .readThread, .searchMessages:
                guard !connection.readRoomAllowlist.isEmpty else {
                    return (.unavailable, "No rooms are allowlisted for read access.")
                }
                return (.available, nil)
            case .draftMessage, .sendMessage, .replyThread, .editMessage, .deleteMessage,
                .addReaction, .removeReaction, .sendTyping:
                guard connection.writeEnabled else {
                    return (.unavailable, "Write access is disabled for this connection.")
                }
                guard !connection.writeRoomAllowlist.isEmpty else {
                    return (.unavailable, "No rooms are allowlisted for write access.")
                }
                guard action == .draftMessage || writeKillSwitch.snapshot().writeEnabled else {
                    return (.unavailable, "Global Agent Channel writes are disabled.")
                }
                return (.available, nil)
            }
        }
    }

    private func relayReceivePolicy(for connection: AgentChannelConnection) -> AgentChannelRelayReceivePolicy {
        guard connection.enabled else {
            return AgentChannelRelayReceivePolicy(
                status: .disabled,
                reason: "Connection is disabled.",
                providerEventIdRequired: connection.inboundAuthorization.requireProviderEventId,
                inboundAuthorization: connection.inboundAuthorization
            )
        }
        let listeners = EventManager.channelListeners(kind: connection.kind, connectionId: connection.id)
        if connection.kind != .customHTTP, !listeners.isEmpty {
            return AgentChannelRelayReceivePolicy(
                status: .available,
                reason: listeners.repliesAutomatically
                    ? "Verified inbound messages fire this channel's events and replies use existing write allowlists."
                    : "Verified inbound messages fire this channel's events; automatic provider replies are disabled.",
                providerEventIdRequired: connection.inboundAuthorization.requireProviderEventId,
                inboundAuthorization: connection.inboundAuthorization
            )
        }
        return AgentChannelRelayReceivePolicy(
            status: .unsupported,
            reason: "No live receive relay is registered for this connection.",
            providerEventIdRequired: connection.inboundAuthorization.requireProviderEventId,
            inboundAuthorization: connection.inboundAuthorization
        )
    }

    private func dedupeKey(for action: AgentChannelAction) -> String? {
        switch action {
        case .readMessages, .readThread, .searchMessages:
            return "connection_id + room_id + provider_message_id"
        case .sendMessage, .replyThread, .editMessage, .deleteMessage, .addReaction, .removeReaction:
            return "provider_send_id + confirm_send_true"
        case .sendTyping:
            return "connection_id + room_id + short_time_window"
        case .diagnostics, .listSpaces, .listRooms, .draftMessage:
            return nil
        }
    }

    private static func normalizedId(_ id: String) -> String {
        AgentChannelConnection.normalizedId(id)
    }

    private static func normalizedOptionalId(_ id: String?) -> String? {
        let normalized = AgentChannelConnection.normalizedId(id ?? "")
        return normalized.isEmpty ? nil : normalized
    }

    private static func inboundAuthorizationDeny(
        reason: String,
        connectionId: String,
        providerEventId: String?,
        providerMessageId: String?,
        spaceId: String?,
        roomId: String,
        senderId: String?
    ) -> AgentChannelInboundAuthorizationDecision {
        AgentChannelInboundAuthorizationDecision(
            decision: .deny,
            shouldDispatch: false,
            reason: reason,
            auditDecisionReason: AgentChannelInboundAuthorizationPolicy.defaultAuditDecisionReason,
            connectionId: connectionId,
            providerEventId: providerEventId,
            providerMessageId: providerMessageId,
            spaceId: spaceId,
            roomId: roomId,
            senderId: senderId
        )
    }
}
