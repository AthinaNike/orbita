//
//  ChannelAgentRosterTests.swift
//  osaurusTests
//
//  A channel's routing picture: every channel automation is a rule in
//  routing order, posting summarizes per agent, the plain-language
//  summary and warnings, the by-agent overview, and the writes the
//  channel sheet performs (add rule, duplicate, set rooms, set posting).
//

import Foundation
import Testing

@testable import OsaurusCore

@Suite
struct ChannelAgentRosterTests {
    /// The connection a custom HTTP rule without an explicit connection lands on.
    private let slack = AgentChannelKind.customHTTP.rawValue

    private func binding(
        agent: UUID, room: String, mode: AgentChannelBindingOutboundMode, connection: String? = nil,
        enabled: Bool = true, id: String? = nil
    ) -> AgentChannelBinding {
        AgentChannelBinding(
            id: id ?? "b-\(room)-\(agent.uuidString.prefix(4))", agentId: agent, connectionId: connection ?? slack,
            roomId: room, outboundMode: mode, enabled: enabled)
    }

    @Test func everyChannelAutomationIsARuleInRoutingOrder() {
        let triage = UUID()
        let ops = UUID()
        let dinoki = UUID()
        let sales = UUID()
        let anyRoom = EventTestFixtures.channelAgentEvent(name: "Dinoki", kind: .customHTTP, agentId: dinoki)
        let support = EventTestFixtures.channelAgentEvent(
            name: "Triage", kind: .customHTTP, agentId: triage, rooms: ["C-SUP"])
        let opsRooms = EventTestFixtures.channelAgentEvent(
            name: "Ops", kind: .customHTTP, agentId: ops, rooms: ["C-OPS", "C-INC"])
        let aliased = EventTestFixtures.channelAgentEvent(
            name: "Sales", kind: .customHTTP, agentId: sales, aliases: ["sales"])
        let roster = ChannelAgentRoster.build(
            events: [anyRoom, support, opsRooms, aliased], bindings: [], connectionId: slack, writableRoomIds: [])

        // Alias rules first, then room rules (in creation order), then any-room.
        #expect(roster.rules.map(\.id) == [aliased.id, support.id, opsRooms.id, anyRoom.id])
        #expect(roster.rules.map(\.scope) == [.alias, .room, .room, .anyRoom])
        #expect(roster.rules[1].target == .agent(.local(triage)))
        #expect(roster.rules[2].roomIds == ["C-OPS", "C-INC"])
        // Every local agent gets a posting entry; nothing is writable here.
        #expect(roster.posting.map(\.agentId) == [sales, triage, ops, dinoki])
        #expect(roster.posting.allSatisfy { $0.posting == .unavailable })
    }

    @Test func manyAgentsAcrossManyRoomsReadAsRoutingLines() {
        let triage = UUID()
        let ops = UUID()
        let dinoki = UUID()
        let roster = ChannelAgentRoster.build(
            events: [
                EventTestFixtures.channelAgentEvent(kind: .customHTTP, agentId: triage, rooms: ["C-SUP"]),
                EventTestFixtures.channelAgentEvent(kind: .customHTTP, agentId: ops, rooms: ["C-SUP", "C-OPS"]),
                EventTestFixtures.channelAgentEvent(kind: .customHTTP, agentId: dinoki),
                EventTestFixtures.channelAgentEvent(kind: .customHTTP, agentId: UUID(), isEnabled: false),
            ],
            bindings: [], connectionId: slack, writableRoomIds: [])
        let lines = roster.routingLines()
        #expect(lines.map(\.kind) == [.room("C-SUP"), .room("C-OPS"), .everywhereElse])
        #expect(lines[0].targets == [.agent(.local(triage)), .agent(.local(ops))])
        #expect(lines[1].targets == [.agent(.local(ops))])
        #expect(lines[2].targets == [.agent(.local(dinoki))])

        let warnings = roster.routingWarnings(readableRoomIds: ["C-SUP", "C-OPS", "C-DEV"])
        // Two agents answer #support; every room is covered by Any room.
        #expect(warnings == [.severalAnswer(.room("C-SUP"), [.agent(.local(triage)), .agent(.local(ops))])])
    }

    @Test func warningsCallOutLostAndUnansweredMessages() {
        let ops = UUID()
        let none = ChannelAgentRoster.build(events: [], bindings: [], connectionId: slack, writableRoomIds: [])
        #expect(none.routingWarnings(readableRoomIds: ["C1"]) == [.nobodyAnswers])

        let roomOnly = ChannelAgentRoster.build(
            events: [EventTestFixtures.channelAgentEvent(kind: .customHTTP, agentId: ops, rooms: ["C1"])],
            bindings: [], connectionId: slack, writableRoomIds: [])
        #expect(roomOnly.routingWarnings(readableRoomIds: ["C1", "C2"]) == [.uncoveredRooms(["C2"])])
        #expect(roomOnly.routingLines().last == .init(kind: .everywhereElse, targets: [], mentionOnly: false))

        let noAgent = EventTestFixtures.channelAgentEvent(kind: .customHTTP, agentId: nil)
        let missing = ChannelAgentRoster.build(events: [noAgent], bindings: [], connectionId: slack, writableRoomIds: [])
        #expect(missing.routingWarnings(readableRoomIds: []).contains(.missingTarget(noAgent.id)))

        // A mention names the one bot, so mention-only rules still both answer.
        let first = UUID()
        let second = UUID()
        let a = EventTestFixtures.channelAgentEvent(kind: .customHTTP, agentId: first, requireMention: true)
        let b = EventTestFixtures.channelAgentEvent(kind: .customHTTP, agentId: second, requireMention: true)
        let mentions = ChannelAgentRoster.build(events: [a, b], bindings: [], connectionId: slack, writableRoomIds: [])
        #expect(
            mentions.routingWarnings(readableRoomIds: [])
                == [.severalAnswer(.everywhereElse, [.agent(.local(first)), .agent(.local(second))])])
        #expect(mentions.routingLines().last?.mentionOnly == true)
    }

    @Test func workflowRulesHaveNoPostingEntry() {
        let workflowId = UUID()
        let event = OsaurusEvent(
            name: "Triage", source: .channelMessage(ChannelMessageSourceConfig(kind: .customHTTP)),
            action: .workflow(WorkflowEventAction(workflowID: workflowId)),
            reply: EventReplyPolicy(replyWithWorkflowOutput: true))
        let roster = ChannelAgentRoster.build(
            events: [event], bindings: [], connectionId: slack, writableRoomIds: ["C1"])
        #expect(roster.rules.count == 1)
        #expect(roster.rules[0].target == .workflow(workflowId))
        #expect(roster.rules[0].repliesAutomatically)
        #expect(roster.posting.isEmpty)
    }

    @Test func postingSummarizesTheConnectionsBindings() {
        let agent = UUID()
        let askBoth = [binding(agent: agent, room: "C1", mode: .confirm), binding(agent: agent, room: "C2", mode: .confirm)]
        #expect(ChannelAgentRoster.postingSummary(askBoth) == .askFirst)
        #expect(ChannelAgentRoster.postingSummary([binding(agent: agent, room: "C1", mode: .autonomous)]) == .withoutAsking)
        #expect(
            ChannelAgentRoster.postingSummary([
                binding(agent: agent, room: "C1", mode: .confirm), binding(agent: agent, room: "C2", mode: .autonomous),
            ]) == .mixed)
        #expect(ChannelAgentRoster.postingSummary([binding(agent: agent, room: "C1", mode: .off)]) == .off)
        #expect(ChannelAgentRoster.postingSummary([binding(agent: agent, room: "C1", mode: .confirm, enabled: false)]) == .off)
        #expect(ChannelAgentRoster.postingSummary([]) == .off)
    }

    @Test func newRuleIsScopedToTheChosenRoomsWithAUniqueName() {
        let agent = UUID()
        let anyRoom = ChannelAgentRoster.newRule(
            kind: .customHTTP, connectionId: slack, connectionName: "Slack", target: .agent(.local(agent)),
            targetName: "Ops Agent")
        #expect(anyRoom.name == "Ops Agent on Slack")
        #expect(anyRoom.source.channelMessage?.roomIds.isEmpty == true)
        #expect(anyRoom.source.channelMessage?.aliases.isEmpty == true)
        #expect(anyRoom.filter.isEmpty)
        #expect(anyRoom.reply.autoReply)
        #expect(anyRoom.agentId == agent)

        let scoped = ChannelAgentRoster.newRule(
            kind: .customHTTP, connectionId: slack, connectionName: "Slack", target: .agent(.local(agent)),
            targetName: "Ops Agent", roomIds: ["C-OPS", "C-INC"], roomName: { $0 == "C-OPS" ? "#ops" : $0 },
            existingNames: ["Ops Agent in #ops, C-INC on Slack"])
        #expect(scoped.source.channelMessage?.roomIds == ["C-OPS", "C-INC"])
        #expect(scoped.name == "Ops Agent in #ops, C-INC on Slack 2")

        let workflow = ChannelAgentRoster.newRule(
            kind: .n8n, connectionId: "n8n-main", connectionName: "n8n", target: .workflow(UUID()), targetName: "Triage")
        #expect(workflow.reply.replyWithWorkflowOutput)
        #expect(!workflow.reply.autoReply)
        #expect(workflow.source.channelMessage?.connectionId == "n8n-main")
    }

    @Test func newWorkflowRuleBindsInputsFromTheMessageAndDefersToReplySteps() {
        let def = WorkflowDefinition(
            inputSchema: WF.object(["request": WF.string, "sender_id": WF.string, "budget": WF.number], required: ["request", "sender_id", "budget"]),
            outputSchema: WF.object([:]),
            nodes: [WorkflowNode(id: "ack", name: "Ack", kind: .reply(ReplySpec(text: "On it")))],
            edges: [], output: .object([:]))
        let rule = ChannelAgentRoster.newRule(
            kind: .customHTTP, connectionId: "tg", connectionName: "Telegram", target: .workflow(UUID()),
            targetName: "Triage", workflowDefinition: def)
        let mapping = rule.action.workflow?.inputMapping ?? [:]
        #expect(mapping["request"] == "{{text}}")
        #expect(mapping["sender_id"]?.contains("sender_id") == true)
        #expect(mapping["budget"] == nil)
        #expect(!rule.reply.replyWithWorkflowOutput, "the workflow replies from its own steps")
        #expect(ChannelAgentRoster.unboundRequiredInputs(def).map(\.key) == ["budget"])

        var plain = def
        plain.nodes = [WF.code("work")]
        let posting = ChannelAgentRoster.newRule(
            kind: .customHTTP, connectionId: "tg", connectionName: "Telegram", target: .workflow(UUID()),
            targetName: "Triage", workflowDefinition: plain)
        #expect(posting.reply.replyWithWorkflowOutput)
    }

    @Test func duplicateAndSetRoomsKeepTheRestOfTheRule() {
        var original = EventTestFixtures.channelAgentEvent(
            name: "Ops", kind: .customHTTP, agentId: UUID(), rooms: ["C1"], aliases: ["ops"], instructions: "Be brief",
            autoReply: false)
        original.filter = EventFilter(keywordsAny: ["deploy"])
        let copy = try! #require(
            ChannelAgentRoster.duplicate(
                original, roomIds: ["C2"], connectionName: "Slack", targetName: "Ops", existingNames: ["Ops"]))
        #expect(copy.id != original.id)
        #expect(copy.source.channelMessage?.roomIds == ["C2"])
        #expect(copy.source.channelMessage?.aliases == ["ops"])
        #expect(copy.filter == original.filter)
        #expect(copy.action == original.action)
        #expect(copy.reply == original.reply)
        #expect(copy.name == "Ops in C2 on Slack")

        let moved = ChannelAgentRoster.withRooms(original, roomIds: [])
        #expect(moved.id == original.id)
        #expect(moved.source.channelMessage?.roomIds.isEmpty == true)
        #expect(moved.source.channelMessage?.aliases == ["ops"])
        #expect(ChannelAgentRoster.uniqueName("A", among: ["a", "A 2"]) == "A 3")
    }

    @Test func presenceDetailReadsLikeTheRules() {
        let agent = UUID()
        let other = UUID()
        func detail(_ events: [OsaurusEvent], bindings: [AgentChannelBinding] = [], writable: [String] = ["C1"])
            -> String?
        {
            ChannelAgentRoster.build(events: events, bindings: bindings, connectionId: slack, writableRoomIds: writable)
                .presenceDetail(for: agent, roomName: { $0 == "C-OPS" ? "#ops" : $0 })
        }
        // Not on the channel at all.
        #expect(detail([], writable: []) == nil)
        #expect(detail([EventTestFixtures.channelAgentEvent(kind: .customHTTP, agentId: other)], writable: []) == nil)

        let plain = EventTestFixtures.channelAgentEvent(kind: .customHTTP, agentId: agent)
        #expect(detail([plain]) == "Answers, replies automatically")
        #expect(
            detail([plain], bindings: [binding(agent: agent, room: "C1", mode: .confirm)])
                == "Answers, replies automatically, posts after asking first")
        #expect(
            detail([plain], bindings: [binding(agent: agent, room: "C1", mode: .autonomous)])
                == "Answers, replies automatically, posts without asking")

        let held = EventTestFixtures.channelAgentEvent(kind: .customHTTP, agentId: agent, rooms: ["C-OPS"], autoReply: false)
        #expect(detail([held]) == "Answers in #ops, replies after your approval")
        let second = EventTestFixtures.channelAgentEvent(kind: .customHTTP, agentId: agent, rooms: ["C-INC"])
        #expect(detail([held, second]) == "Answers in #ops, C-INC, replies depend on the rule")

        let paused = EventTestFixtures.channelAgentEvent(kind: .customHTTP, agentId: agent, isEnabled: false)
        #expect(detail([paused]) == "Answering is off")

        let aliased = EventTestFixtures.channelAgentEvent(kind: .customHTTP, agentId: agent, aliases: ["ops"])
        #expect(detail([aliased]) == "Answers to “ops”, replies automatically")

        // Post-only (a digest agent).
        #expect(detail([], bindings: [binding(agent: agent, room: "C1", mode: .confirm)]) == "Posts after asking first")
        // An entry that exists but does nothing (posting switched off).
        #expect(detail([], bindings: [binding(agent: agent, room: "C1", mode: .off)]) == "Not active here")
    }

}
