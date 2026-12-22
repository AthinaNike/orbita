//
//  ChannelTrustedSenderTests.swift
//  osaurusTests
//
//  Trust Allowlisted Senders (#3518): a channel run from an allowlisted
//  sender on a connection that opted in may use Apple app tools; every other
//  externally denied tool stays denied, and trust can never be minted from
//  an untrusted external context.
//

import Foundation
import Testing

@testable import OsaurusCore

@MainActor
struct ChannelTrustedSenderTests {

    private static let stillDenied = [
        "agent_channel_send_message", "agent_channel_publish", "file_write", "shell_run",
        PromptWorkingFolderTool.toolName,
    ]

    // MARK: - Surface gate

    // MARK: - Dispatch resolver

    @Test func surfaceBindingNeverTrustsAnInAppRun() async {
        let observed = await Self.surfaceVerdicts(external: false, trusted: true)
        #expect(observed.trusted == false)
        #expect(observed.calendar == false && observed.fileWrite == false)
    }

    private static func surfaceVerdicts(
        external: Bool, trusted: Bool
    ) async -> (calendar: Bool, fileWrite: Bool, trusted: Bool) {
        var result = (calendar: false, fileWrite: false, trusted: false)
        await BackgroundTaskManager.withSurface(external: external, trustedChannelSender: trusted) {
            // An unstructured task, like the one `ChatSession.send` starts.
            result = await Task {
                (
                    ToolRegistry.isDeniedForCurrentSurface("calendar_events"),
                    ToolRegistry.isDeniedForCurrentSurface("file_write"),
                    ChatExecutionContext.isTrustedChannelSender
                )
            }.value
        }
        return result
    }

    private static func source(_ path: String) throws -> String {
        try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent(path),
            encoding: .utf8
        )
    }

    @Test func delegationCarriesParentSurfaceOnTheRequest() throws {
        let source = try Self.source("Services/AgentDelegation/AgentDelegationDispatcher.swift")
        #expect(source.contains("externalSurface: ChatExecutionContext.isExternalSurface,"))
        #expect(source.contains("request.trustedChannelSender = ChatExecutionContext.isTrustedChannelSender"))
    }

    /// Integration tripwire for the hand-offs between the gate decision and
    /// the dispatched run: each provider forwards its gate's verdict, and
    /// the relay puts it on both the new run and steered follow-ups.
    @Test func gateVerdictReachesTheDispatchedRun() throws {
        for provider in ["Telegram", "Discord", "IMessage", "WhatsApp", "Slack"] {
            let source = try Self.source("Services/\(provider)/\(provider)ConnectionService.swift")
            #expect(source.contains("authorization.senderTrusted"), "\(provider)")
        }
        let relay = try Self.source("Services/AgentChannel/AgentChannelInboundRelay.swift")
        #expect(relay.contains("dispatch.trustedChannelSender = request.senderTrusted"))
        #expect(relay.components(separatedBy: "trustedChannelSender: request.senderTrusted").count - 1 == 2)
        #expect(!relay.contains("taskManager.submitQuickReply("))
        let events = try Self.source("Services/Event/ChannelMessageEventSource.swift")
        #expect(events.contains("senderTrusted: message.senderTrusted"))
    }

    // MARK: - Refusal text

    @Test func appleToolDenialIsNonRetryableAndNamesTheSetting() throws {
        let envelope = ToolRegistry.externalSurfaceDenialEnvelope(tool: "calendar_events")
        let object = try #require(
            JSONSerialization.jsonObject(with: Data(envelope.utf8)) as? [String: Any])
        #expect(object["retryable"] as? Bool == false)
        let message = try #require(object["message"] as? String)
        #expect(message.contains("Trust Allowlisted Senders"))
        #expect(message.contains("'calendar_events'"))

        let other = ToolRegistry.externalSurfaceDenialMessage(tool: "file_write")
        #expect(!other.contains("Trust Allowlisted Senders"))
        #expect(other.contains("only run from the Osaurus app"))
    }

    // MARK: - Configuration

    /// A stored file written before the field existed decodes with trust
    /// off, and a saved `true` survives a round trip.
    private static func checkTrustField<T: Codable & Equatable>(_ off: T, on: T) throws {
        let encoded = try JSONEncoder().encode(on)
        var legacy = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(legacy["trustAllowlistedSenders"] as? Bool == true, "\(T.self)")
        legacy.removeValue(forKey: "trustAllowlistedSenders")
        let decodedLegacy = try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: legacy))
        let reencoded = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(decodedLegacy)) as? [String: Any])
        #expect(reencoded["trustAllowlistedSenders"] as? Bool == false, "\(T.self)")
        #expect(try JSONDecoder().decode(T.self, from: encoded) == on, "\(T.self)")
        #expect(off != on, "\(T.self)")
    }

}
