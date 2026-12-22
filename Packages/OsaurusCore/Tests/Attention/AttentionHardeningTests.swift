//
//  AttentionHardeningTests.swift
//  osaurusTests
//
//  The caller side of a shared conversation (host-history sends, mailbox
//  polling, the events page), the attention stores on disk (caps, corrupt
//  files, concurrent writes), `ask_owner`, the phone's view of a settled
//  item, and how Insights finds and times an interaction.
//

import Foundation
import Testing

@testable import OsaurusCore

private let owner = Participant(kind: .owner, handle: "tpae")
private let scoutAddress = "0xab1200000000000000000000000000000000f291"

private func tempURL(_ name: String) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("osaurus-\(name)-\(UUID().uuidString).json")
}

private func quarantined(_ url: URL) throws -> Bool {
    try FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        .contains { $0.lastPathComponent.hasPrefix(url.lastPathComponent + ".corrupt-") }
}

private func permissions(_ url: URL) throws -> Int? {
    (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
}

// MARK: - Caller client

@Suite("Shared agent caller client", .serialized)
struct SharedAgentCallerClientTests {
    init() { RemoteAgentHostHistory.resetForTesting() }

    private let system = ChatMessage(role: "system", content: "sys")
    private func user(_ text: String) -> ChatMessage { ChatMessage(role: "user", content: text) }
    private func assistant(_ text: String) -> ChatMessage { ChatMessage(role: "assistant", content: text) }

}

// MARK: - Stores on disk

@Suite("Attention stores", .serialized)
@MainActor
struct AttentionStoreTests {
    @Test func conversationEventsAreCappedPerConversation() {
        let log = ConversationEventLog()
        log.resetForTesting(fileURL: tempURL("events"))
        let busy = UUID()
        let quiet = UUID()
        log.record(sessionId: quiet, text: "joined", icon: "person")
        let start = Date()
        for index in 0 ..< ConversationEventLog.perConversationCapacity + 3 {
            log.record(sessionId: busy, text: "e\(index)", icon: "bell", at: start.addingTimeInterval(Double(index)))
        }
        let kept = log.events(for: busy)
        #expect(kept.count == ConversationEventLog.perConversationCapacity)
        #expect(kept.first?.text == "e3")
        #expect(log.events(for: quiet).count == 1)
    }

    @Test func conversationEventsSurviveAReload() throws {
        let url = tempURL("events")
        let log = ConversationEventLog()
        log.resetForTesting(fileURL: url)
        let session = UUID()
        log.record(sessionId: session, text: "joined", icon: "person", key: "joined:a")
        log.reloadForTesting()
        #expect(log.events(for: session).map(\.text) == ["joined"])
        #expect(log.record(sessionId: session, text: "joined", icon: "person", key: "joined:a") == nil)
        #expect(try permissions(url) == 0o600)

        log.forget(sessionId: session)
        log.reloadForTesting()
        #expect(log.events(for: session).isEmpty)
    }

    @Test func aCorruptEventLogIsSetAside() throws {
        let url = tempURL("events")
        try Data("[{".utf8).write(to: url)
        let log = ConversationEventLog()
        log.resetForTesting(fileURL: url)
        log.reloadForTesting()
        #expect(log.events(for: UUID()).isEmpty)
        #expect(try quarantined(url))
    }

    @Test func notificationPreferencesRoundTripAndSurviveCorruption() throws {
        let url = tempURL("notification-prefs")
        NotificationPreferencesStore.setOverrideFileURL(url)
        defer { NotificationPreferencesStore.setOverrideFileURL(nil) }

        #expect(NotificationPreferencesStore.load() == nil)
        var prefs = NotificationPreferences.default
        let category = try #require(NotificationCategory.allCases.first)
        let channel = try #require(NotificationChannelID.allCases.first)
        prefs.set(category, channel, !prefs.isOn(category, channel))
        NotificationPreferencesStore.save(prefs)
        #expect(NotificationPreferencesStore.load() == prefs)
        #expect(try permissions(url) == 0o600)

        try Data("{nope".utf8).write(to: url)
        #expect(NotificationPreferencesStore.load() == nil)
        #expect(try quarantined(url))
        NotificationPreferencesStore.save(.default)
        #expect(NotificationPreferencesStore.load() == .default)
    }

}

// MARK: - ask_owner

@Suite("ask_owner", .serialized)
@MainActor
struct AskOwnerToolTests {
    init() {
        OwnerApprovalService.shared.resetForTesting(leasesFileURL: tempURL("leases"))
    }

    private func route() -> OwnerApprovalRoute {
        OwnerApprovalRoute(
            agentId: UUID(), agentName: "Research Agent", agentAddress: scoutAddress,
            caller: Participant(kind: .teammate, handle: "alice", wallet: "0x\(UUID().uuidString.prefix(8))a11ce"),
            workspaceId: nil, hostedSessionId: nil, conversationKey: UUID().uuidString, timeout: 30,
            onStatus: { _ in })
    }

    private func ask(_ question: String, answer: AttentionResolution?) async throws -> String {
        if let answer {
            Task { @MainActor in
                for _ in 0 ..< 300 {
                    if let item = AttentionCenter.shared.pending.first(where: {
                        $0.toolName == AskOwnerTool.toolName && $0.body == question
                    }) {
                        AttentionCenter.shared.resolve(id: item.id, with: answer)
                        return
                    }
                    try? await Task.sleep(nanoseconds: 10_000_000)
                }
            }
        }
        let route = route()
        return try await ChatExecutionContext.$ownerApprovalRoute.withValue(route) {
            try await AskOwnerTool().execute(argumentsJSON: #"{"question":"\#(question)"}"#)
        }
    }

    @Test func theOwnersReplyIsTheResult() async throws {
        let question = "Which branch? \(UUID().uuidString)"
        let result = try await ask(
            question, answer: AttentionResolution(outcome: .replied, surface: .phone, replyText: "main"))
        #expect(!ToolEnvelope.isError(result))
        #expect(result.contains("main"))
    }

    @Test func aDismissalIsAnError() async throws {
        let question = "Ship it? \(UUID().uuidString)"
        let result = try await ask(question, answer: AttentionResolution(outcome: .dismissed, surface: .desktop))
        #expect(ToolEnvelope.isError(result))
    }

}

// MARK: - Phone and Insights

@Suite("Attention on the phone and in Insights")
@MainActor
struct AttentionInsightsTests {

    @Test func agentAddressFindsRowsByParticipantOrDestination() throws {
        let store = ActivityLogStore()
        try store.openInMemory()
        let scout = Participant(kind: .remoteAgent, agentName: "Scout", agentAddress: scoutAddress)
        let teammate = Participant(kind: .teammate, handle: "alice", wallet: "0x9c3e0000000000000000000000000000000011aa")
        try store.append(
            RequestLog(
                source: .httpAPI, method: "POST", path: "/agents/x/run", statusCode: 200, durationMs: 1,
                participant: scout))
        try store.append(
            RequestLog(
                source: .httpAPI, method: "POST", path: "/agents/x/run", statusCode: 200, durationMs: 1,
                participant: teammate))

        let filter = ActivityFilter(agentAddress: scoutAddress.uppercased())
        let rows = try store.fetch(filter: filter)
        #expect(rows.count == 1)
        #expect(rows.first?.relatedAgentAddress == scoutAddress)
        #expect(InsightsService.filterInMemory(try store.fetch(), filter).count == 1)

        let clause = ActivityLogStore.whereClause(filter)
        #expect(clause.sql.contains("agent_address"))
        #expect(clause.sql.contains("participant_key"))
    }

    @Test func onlyAgentsHaveARelatedAgentAddress() {
        let teammate = Participant(kind: .teammate, handle: "alice", wallet: "0x9c3e0000000000000000000000000000000011aa")
        let log = RequestLog(
            source: .httpAPI, method: "POST", path: "/agents/x/run", statusCode: 200, durationMs: 1,
            participant: teammate)
        #expect(log.relatedAgentAddress == nil)
    }

    @Test func timelineShowsAskedNotifiedAndSettled() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let raised = 1_700_000_000_000.0
        let details = [
            "raised_at_ms": String(Int(raised)),
            "delivered_at_ms": String(Int(raised + 200)),
            "settled_at_ms": String(Int(raised + 42_000)),
            "delivered_to": "in_app,phone",
        ]
        let steps = InteractionTimeline.steps(details: details, method: "approved", timeZone: utc)
        #expect(steps.map(\.id) == ["raised", "delivered", "settled"])
        #expect(!steps[1].value.contains("+"))
        #expect(steps[2].value.contains("+42.0s"))
        #expect(steps[1].label == "Notified")
        #expect(steps[1].value.contains(NotificationChannelID.phone.displayName))

        #expect(InteractionTimeline.steps(details: [:], method: "approved").isEmpty)
        let unsettled = InteractionTimeline.steps(details: ["raised_at_ms": String(Int(raised))], method: "approved")
        #expect(unsettled.map(\.id) == ["raised"])
    }
}
