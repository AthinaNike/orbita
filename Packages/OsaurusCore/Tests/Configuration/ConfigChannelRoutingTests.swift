//
//  ConfigChannelRoutingTests.swift
//  osaurusTests
//
//  `channels.<platform>.routing`: a routing rule plans, applies and exports
//  as the channel automation the Routing table shows, prune is scoped to the
//  declared platform, names are unique across automations and rules, and
//  automatic replies need sending on.
//

import Foundation
import Testing

@testable import OsaurusCore

@Suite(.serialized)
@MainActor
struct ConfigChannelRoutingTests {

    private func withAgent(_ body: (Agent) async throws -> Void) async throws {
        let agent = AgentManager.shared.create(
            name: "Routing Probe \(UUID().uuidString.prefix(6))",
            description: "Exercises channel routing configuration in this isolated test.", systemPrompt: "")
        do {
            try await body(agent)
        } catch {
            _ = await AgentManager.shared.delete(id: agent.id)
            throw error
        }
        _ = await AgentManager.shared.delete(id: agent.id)
    }

    private func emailDocument(
        _ rules: [ChannelRoutingRuleEntry], writeEnabled: Bool? = nil
    ) -> OsaurusConfigDocument {
        var email = ChannelPlatformSection()
        email.routing = rules
        email.writeEnabled = writeEnabled
        var channels = ChannelsSection()
        channels.email = email
        var document = OsaurusConfigDocument()
        document.channels = channels
        return document
    }

    /// Runs `body` against a throwaway Email configuration with one account
    /// that watches two mailboxes and cannot send yet.
    private static func withEmailAccount(_ body: @MainActor () async throws -> Void) async throws {
        let previous = EmailChannelConfigurationStore.overrideDirectory
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("orbita-email-routing-\(UUID().uuidString)", isDirectory: true)
        EmailChannelConfigurationStore.overrideDirectory = directory
        defer {
            EmailChannelConfigurationStore.overrideDirectory = previous
            try? FileManager.default.removeItem(at: directory)
        }
        try EmailChannelConfigurationStore.save(
            EmailChannelConfiguration(accounts: [
                EmailChannelAccount(connectionId: "probe", mailboxes: ["INBOX", "Support"])
            ]))
        try await body()
    }

    private func deleteEvents(named name: String) {
        for event in EventManager.shared.events where event.name == name {
            _ = EventManager.shared.delete(id: event.id)
        }
    }

    // MARK: - Routing

    @Test func aRoutingRulePlansAppliesAndExportsUnderItsChannel() async throws {
        try await AgentChannelConfigurationTestLock.shared.run {
            try await Self.withEmailAccount { try await Self.routingRoundTrip() }
        }
    }

    @MainActor
    private static func routingRoundTrip() async throws {
        try await Self().withAgent { agent in
            let test = Self()
            let name = "Support triage \(UUID().uuidString.prefix(6))"
            defer { test.deleteEvents(named: name) }
            var rule = ChannelRoutingRuleEntry(name: name)
            rule.agent = agent.name
            rule.rooms = ["probe/INBOX", "probe/Support"]
            rule.replies = "automatic"
            // Automatic replies need sending on.
            let document = test.emailDocument([rule], writeEnabled: true)

            let plan = try ConfigPlanner.plan(document: document, prune: false)
            let create = try #require(plan.actions.first { $0.target == "email routing: \(name)" })
            #expect(create.section == "channels")
            #expect(create.kind == .create)
            #expect(
                create.changes.first?.contains("answers in probe/INBOX, probe/Support (replies automatically)") == true)
            #expect(create.risks == [ConfigRisk.channelAutoReply("Email")])

            let results = await ConfigApplier.apply(document: document, prune: false)
            #expect(results.allSatisfy { $0.status != .failed }, "\(results)")
            let event = try #require(EventManager.shared.events.first { $0.name == name })
            #expect(event.source.channelMessage?.kind == .email)
            #expect(event.source.channelMessage?.roomIds == ["probe/INBOX", "probe/Support"])
            #expect(event.reply.autoReply)
            #expect(event.agentId == agent.id)

            // Exported under channels, not automations; re-planning is a no-op.
            let exported = ConfigExporter.export()
            #expect(exported.channels?.email?.routing?.contains { $0.name == name } == true)
            #expect(exported.automations?.contains { $0.name == name } != true)
            let again = try ConfigPlanner.plan(document: test.emailDocument([rule]), prune: false)
            #expect(!again.actions.contains { $0.target.contains(name) }, "\(again.summaryText())")

            // Patch: approval instead of automatic.
            var quieter = ChannelRoutingRuleEntry(name: name)
            quieter.replies = "approval"
            let patch = try ConfigPlanner.plan(document: test.emailDocument([quieter]), prune: false)
            let update = try #require(patch.actions.first { $0.target == "email routing: \(name)" })
            #expect(update.changes == ["replies: automatic -> approval"])
        }
    }

    @Test func pruneOnlyTouchesTheDeclaredChannel() async throws {
        try await withAgent { agent in
            let emailRule = EventManager.shared.create(
                OsaurusEvent(
                    name: "Prune email \(UUID().uuidString.prefix(6))", isEnabled: false,
                    source: .channelMessage(ChannelMessageSourceConfig(kind: .email, roomIds: ["probe/INBOX"])),
                    action: .agent(AgentEventAction(target: .local(agent.id), instructions: ""))))
            let webhookRule = EventManager.shared.create(
                OsaurusEvent(
                    name: "Prune http \(UUID().uuidString.prefix(6))", isEnabled: false,
                    source: .channelMessage(ChannelMessageSourceConfig(kind: .n8n, connectionId: "n8n-probe")),
                    action: .agent(AgentEventAction(target: .local(agent.id), instructions: ""))))
            defer {
                _ = EventManager.shared.delete(id: emailRule.id)
                _ = EventManager.shared.delete(id: webhookRule.id)
            }

            let plan = try ConfigPlanner.plan(document: emailDocument([]), prune: true)
            #expect(plan.actions.contains { $0.kind == .delete && $0.target == "email routing: \(emailRule.name)" })
            #expect(!plan.actions.contains { $0.target.contains(webhookRule.name) })

            // `automations: []` with prune never deletes channel rules.
            var automationsOnly = OsaurusConfigDocument()
            automationsOnly.automations = []
            let triggers = try ConfigPlanner.plan(document: automationsOnly, prune: true)
            #expect(!triggers.actions.contains { $0.target.contains(emailRule.name) })
            #expect(!triggers.actions.contains { $0.target.contains(webhookRule.name) })
        }
    }

    @Test func namesAreUniqueAcrossAutomationsAndRulesAndErrorsNameTheKey() async throws {
        try await withAgent { agent in
            let schedule = EventManager.shared.create(
                OsaurusEvent(
                    name: "Taken name \(UUID().uuidString.prefix(6))", isEnabled: false,
                    source: .schedule(ScheduleSourceConfig(frequency: .daily(hour: 8, minute: 0))),
                    action: .agent(AgentEventAction(target: .local(agent.id), instructions: "x"))))
            defer { _ = EventManager.shared.delete(id: schedule.id) }

            var clash = ChannelRoutingRuleEntry(name: schedule.name)
            clash.agent = agent.name
            var badReplies = ChannelRoutingRuleEntry(name: "Bad replies \(UUID().uuidString.prefix(6))")
            badReplies.agent = agent.name
            badReplies.replies = "none"
            var unknown = ChannelRoutingRuleEntry(name: "Unknown agent \(UUID().uuidString.prefix(6))")
            unknown.agent = "Nobody \(UUID().uuidString.prefix(6))"
            do {
                _ = try ConfigPlanner.plan(document: emailDocument([clash, badReplies, unknown]), prune: false)
                Issue.record("expected validation issues")
            } catch let issues as ConfigPlanIssues {
                #expect(issues.issues.contains { $0.contains("channels.email.routing[\(schedule.name)]") && $0.contains("taken by schedule automation") })
                #expect(issues.issues.contains { $0.contains("channels.email.routing[\(badReplies.name)].replies") })
                #expect(issues.issues.contains { $0.contains("channels.email.routing[\(unknown.name)].agent") })
            }
        }
    }

    @Test func unknownConnectionsAreReported() throws {
        var connection = ChannelConnectionEntry(connection: "No such bridge \(UUID().uuidString.prefix(6))")
        connection.routing = []
        var channels = ChannelsSection()
        channels.connections = [connection]
        var document = OsaurusConfigDocument()
        document.channels = channels
        do {
            _ = try ConfigPlanner.plan(document: document, prune: false)
            Issue.record("expected an unknown connection issue")
        } catch let issues as ConfigPlanIssues {
            #expect(issues.issues.contains { $0.contains("channels.connections[\(connection.connection)]") })
        }
    }

    @Test func exportRuleRoundTripsThroughBuild() throws {
        let target = AgentDispatchTarget.local(UUID())
        let event = OsaurusEvent(
            name: "Ops alias",
            source: .channelMessage(
                ChannelMessageSourceConfig(
                    kind: .email, roomIds: ["C9"], aliases: ["ops"], requireMention: false, continueThreads: false)),
            filter: EventFilter(keywordsAny: ["deploy"]),
            action: .agent(AgentEventAction(target: target, instructions: "Be brief")),
            reply: EventReplyPolicy(autoReply: false))
        var rule = ConfigChannelRouting.exportRule(event)
        rule.agent = "Ops"
        #expect(rule.replies == "approval")
        #expect(rule.rooms == ["C9"])
        #expect(rule.aliases == ["ops"])
        #expect(rule.continueThreads == false)
        #expect(rule.delivery == nil)

        let built = try ConfigEvents.build(
            rule.eventEntry(kind: .email, connection: nil), existing: nil,
            resolveAgent: { $0 == "Ops" ? target : nil }, resolveWorkflow: { _ in nil }, mintBookmarks: false,
            path: "channels.email.routing"
        ).get().event
        var again = ConfigChannelRouting.exportRule(built)
        again.agent = "Ops"
        #expect(again == rule)
        #expect(built.source == event.source)
        #expect(built.filter == event.filter)
        #expect(built.reply == event.reply)
    }

    @Test func automaticRepliesNeedSendingOn() async throws {
        try await AgentChannelConfigurationTestLock.shared.run {
            try await Self.withEmailAccount { try await Self.checkAutomaticReplies() }
        }
    }

    @MainActor
    private static func checkAutomaticReplies() async throws {
        let test = Self()
        try await test.withAgent { agent in
            @MainActor func issues(_ document: OsaurusConfigDocument) -> [String] {
                do {
                    _ = try ConfigPlanner.plan(document: document, prune: false)
                    return []
                } catch let issues as ConfigPlanIssues {
                    return issues.issues
                } catch {
                    return ["\(error)"]
                }
            }
            var rule = ChannelRoutingRuleEntry(name: "Writable probe \(UUID().uuidString.prefix(6))")
            rule.agent = agent.name
            rule.rooms = ["probe/INBOX"]
            rule.replies = "automatic"

            // Sending is off: refused, with both ways out.
            let missing = issues(test.emailDocument([rule]))
            #expect(missing.contains { $0.contains("channels.email.routing") && $0.contains("write_enabled: true") }, "\(missing)")
            #expect(missing.contains { $0.contains("replies: approval") })
            #expect(issues(test.emailDocument([rule], writeEnabled: true)).isEmpty)

            // Replying after approval, or a rule that is off, needs nothing.
            var approval = rule
            approval.replies = "approval"
            #expect(issues(test.emailDocument([approval])).isEmpty)
            var off = rule
            off.enabled = false
            #expect(issues(test.emailDocument([off])).isEmpty)

            // Any room means every watched mailbox.
            var anyRoom = rule
            anyRoom.rooms = nil
            #expect(!issues(test.emailDocument([anyRoom])).isEmpty)
            #expect(issues(test.emailDocument([anyRoom], writeEnabled: true)).isEmpty)
        }
    }

    @Test func rosterNamesTheRoomsAutoRepliesCannotPostIn() {
        typealias R = ChannelAgentRoster.ReplyingRule
        let rules = [
            R(roomIds: ["C1", "C2"], isEnabled: true, replies: true),
            R(roomIds: ["C4"], isEnabled: false, replies: true),
            R(roomIds: ["C5"], isEnabled: true, replies: false),
            R(roomIds: [], isEnabled: true, replies: true),
        ]
        let missing = ChannelAgentRoster.autoReplyRoomsNotWritable(
            rules, readable: ["C1", "C3", " C2 "], writable: ["C1"])
        #expect(missing == ["C2", "C3"])
        #expect(ChannelAgentRoster.autoReplyRoomsNotWritable(rules, readable: [], writable: ["C1", "C2"]).isEmpty)
    }

    // MARK: - What Email does not take

    @Test func emailRefusesPostingAndAWriteList() {
        var email = ChannelPlatformSection()
        email.writeAllowlist = ["probe/INBOX"]
        email.posting = [ChannelPostingEntry(agent: "Anyone", mode: "ask_first")]
        var channels = ChannelsSection()
        channels.email = email
        var document = OsaurusConfigDocument()
        document.channels = channels
        do {
            _ = try ConfigPlanner.plan(document: document, prune: false)
            Issue.record("expected validation issues")
        } catch let issues as ConfigPlanIssues {
            #expect(issues.issues.contains { $0.contains("channels.email.write_allowlist") })
            #expect(issues.issues.contains { $0.contains("channels.email.posting") })
        } catch {
            Issue.record("unexpected error type: \(error)")
        }
    }

    // MARK: - Legacy

    @Test func channelMessageAutomationsMoveToTheirChannelsRouting() {
        var entry = EventEntry(name: "Old email rule")
        var source = EventSourceEntry(kind: "channel_message")
        source.platform = "email"
        source.rooms = ["probe/INBOX"]
        entry.source = source
        entry.agent = "Helper"
        entry.reply = EventReplyEntry()
        entry.reply?.autoReply = true
        var schedule = EventEntry(name: "Daily")
        schedule.source = EventSourceEntry(kind: "schedule")
        var document = OsaurusConfigDocument()
        document.automations = [entry, schedule]

        let (translated, notes) = document.translatingLegacyEvents()
        #expect(translated.automations?.map(\.name) == ["Daily"])
        let rule = translated.channels?.email?.routing?.first
        #expect(rule?.name == "Old email rule")
        #expect(rule?.rooms == ["probe/INBOX"])
        #expect(rule?.eventEntry(kind: .email, connection: nil).reply?.autoReply == true)
        #expect(notes.contains { $0.contains("channels.email.routing") })

        let (again, moreNotes) = translated.translatingLegacyEvents()
        #expect(again == translated)
        #expect(moreNotes.isEmpty)
    }

    @Test func schemaReferenceDocumentsRoutingAndTriggerValues() {
        let text = ConfigSchemaReference.text(sections: [.channels, .automations])
        #expect(text.contains("routing:"))
        #expect(text.contains("sample_body"))
        #expect(text.contains("{{schedule.scheduled_for}}"))
        #expect(text.contains("{{folder.changed_paths}}"))
        #expect(text.contains("{{message.text}}"))
        #expect(text.contains("required"))
    }
}
