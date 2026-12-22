//
//  ChatRunOutcomeTests.swift
//  osaurus
//
//  How a chat run that ended without an answer is classified, persisted
//  and rendered: from envelope fields, thrown error types and loop exits.
//

import Foundation
import Testing

@testable import OsaurusCore

struct ChatRunOutcomeTests {
    private static let gib: UInt64 = 1 << 30

    private static func stableRefusal(pressure: String = "warning") -> String {
        ToolEnvelope.failure(
            kind: .rejected,
            message: "configurator_handoff did not run: there is not enough free memory.",
            tool: "configurator_handoff",
            retryable: false,
            metadata: [
                "admission": "stable_memory_refusal",
                "refreshed_capacity": 0,
                "memory_decision": [
                    "canonical_model": "raptor-0.7-4b-jang_6m",
                    "target_already_resident": true,
                    "target_load_bytes": 4 * gib,
                    "per_child_bytes": 2 * gib,
                    "reclaimable_bytes": 3 * gib,
                    "os_reserve_bytes": 3 * gib,
                    "memory_pressure": pressure,
                    "limited_by": ["memoryCapacity"],
                ] as [String: Any],
                "setting_id": ChatRunOutcome.delegationMemoryCheckSettingId,
            ]
        )
    }

    @Test func unrelatedFailuresAndSuccessesAreNotOutcomes() {
        #expect(ChatRunOutcome.classify(envelope: ToolEnvelope.failure(kind: .invalidArgs, message: "bad")) == nil)
        #expect(ChatRunOutcome.classify(envelope: ToolEnvelope.success(result: "ok")) == nil)
        // Message text alone never classifies.
        let textOnly = ToolEnvelope.failure(kind: .executionError, message: "not enough free memory")
        #expect(ChatRunOutcome.classify(envelope: textOnly) == nil)
    }

    @Test func unrelatedErrorsAreNotOutcomes() {
        struct Other: Error {}
        #expect(ChatRunOutcome.classify(error: Other()) == nil)
        #expect(ChatRunOutcome.classify(error: CancellationError()) == nil)
    }

    @Test(arguments: [
        (AgentToolLoop.Exit.lengthExhausted, ChatRunOutcome.Kind.outputLimit),
        (.truncatedToolCallExhausted, .outputLimit),
        (.incompleteReasoningExhausted, .reasoningOnly),
        (.emptyResponseExhausted, .emptyResponse),
        (.overBudget, .contextTooLong),
        (.iterationCapReached, .stepLimit),
    ])
    func loopExitsMapToKinds(exit: AgentToolLoop.Exit, kind: ChatRunOutcome.Kind) {
        #expect(ChatRunOutcome.classify(exit: exit)?.kind == kind)
    }

    @Test func answeredOrStoppedExitsAreNotOutcomes() {
        for exit in [AgentToolLoop.Exit.finalResponse, .cancelled, .toolRejected, .endedBySurface] {
            #expect(ChatRunOutcome.classify(exit: exit) == nil)
        }
    }

    @Test func loopFallbacksMapToKinds() {
        #expect(ChatRunOutcome.classify(loopFallback: AgentToolLoop.lengthExhaustedFallback)?.kind == .outputLimit)
        #expect(ChatRunOutcome.classify(loopFallback: AgentToolLoop.lengthExhaustedFallback, architect: true) == nil)
        #expect(ChatRunOutcome.classify(loopFallback: AgentToolLoop.truncatedToolCallFallback)?.kind == .outputLimit)
        #expect(ChatRunOutcome.classify(loopFallback: AgentToolLoop.emptyTurnFallback)?.kind == .emptyResponse)
        #expect(ChatRunOutcome.classify(loopFallback: AgentToolLoop.emptyToolTaskFallback)?.kind == .emptyResponse)
        #expect(ChatRunOutcome.classify(loopFallback: "A desktop summary") == nil)
    }

    @Test func stopReasonRoundTripsEveryKind() {
        for kind in ChatRunOutcome.Kind.allCases {
            let outcome = ChatRunOutcome(kind: kind)
            #expect(ChatRunOutcome(stopReason: outcome.stopReason)?.kind == kind)
        }
        #expect(ChatRunOutcome(stopReason: "tool_rejected") == nil)
        #expect(ChatRunOutcome(stopReason: "outcome:unknown") == nil)
        #expect(ChatRunOutcome(stopReason: nil) == nil)
    }

    @Test func titleIsAppendedOnceAndRemovedForRendering() {
        let outcome = ChatRunOutcome(kind: .outputLimit)
        #expect(outcome.contentAppendingTitle("") == outcome.title)
        let partial = outcome.contentAppendingTitle("Partial answer")
        #expect(partial == "Partial answer\n\n" + outcome.title)
        #expect(outcome.contentAppendingTitle(partial) == partial)
        #expect(outcome.contentRemovingTitle(partial) == "Partial answer")
        #expect(outcome.contentRemovingTitle(outcome.title).isEmpty)
        #expect(outcome.contentRemovingTitle("Unrelated") == "Unrelated")
    }

    @Test func contextTooLongLinksTheCapOnlyWhenItWasTheLimit() {
        var outcome = ChatRunOutcome(kind: .contextTooLong)
        #expect(!outcome.retryable)
        #expect(outcome.settingId == nil)
        outcome.contextLimitedByCap = true
        #expect(outcome.settingId == ChatRunOutcome.contextWindowCapSettingId)
    }

    @Test func linkedSettingsExistInTheCatalog() {
        let ids = Set(SettingsSearchIndex.entries.map(\.id))
        for kind in ChatRunOutcome.Kind.allCases {
            var outcome = ChatRunOutcome(kind: kind)
            outcome.contextLimitedByCap = true
            if let id = outcome.settingId { #expect(ids.contains(id), "\(kind) links \(id)") }
        }
    }

    @MainActor
    @Test func noticeBlockReplacesTheOutcomeSentence() {
        let outcome = ChatRunOutcome(kind: .outputLimit)
        let turn = ChatTurn(role: .assistant, content: outcome.contentAppendingTitle("Partial answer"))
        turn.runOutcome = outcome
        let blocks = ContentBlock.generateBlocks(from: [turn], streamingTurnId: nil, agentName: "Assistant")

        let paragraphs = blocks.compactMap { block -> String? in
            guard case let .paragraph(_, text, _, _) = block.kind else { return nil }
            return text
        }
        #expect(paragraphs == ["Partial answer"])
        let notices = blocks.compactMap { block -> ChatRunOutcome? in
            guard case let .runNotice(turnId, noticed) = block.kind, turnId == turn.id else { return nil }
            return noticed
        }
        #expect(notices.map(\.kind) == [.outputLimit])

        let empty = ChatTurn(role: .assistant, content: ChatRunOutcome(kind: .memoryRefused).title)
        empty.runOutcome = ChatRunOutcome(kind: .memoryRefused)
        let emptyBlocks = ContentBlock.generateBlocks(from: [empty], streamingTurnId: nil, agentName: "Assistant")
        #expect(!emptyBlocks.contains { if case .paragraph = $0.kind { return true } else { return false } })
        #expect(emptyBlocks.contains { if case .runNotice = $0.kind { return true } else { return false } })
    }

    @MainActor
    @Test func streamingTurnShowsNoNotice() {
        let turn = ChatTurn(role: .assistant, content: "")
        turn.runOutcome = ChatRunOutcome(kind: .outputLimit)
        let blocks = ContentBlock.generateBlocks(from: [turn], streamingTurnId: turn.id, agentName: "Assistant")
        #expect(!blocks.contains { if case .runNotice = $0.kind { return true } else { return false } })
    }
}
