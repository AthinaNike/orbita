//
//  ChatRunOutcome.swift
//  osaurus
//
//  How a chat run ended when it did not end on an answer: the cause,
//  whether another attempt can help, and what the person can do next.
//  Read from typed state (the agent loop's exit); the one exception is a
//  local server's out-of-memory error, which arrives only as text.
//

import Foundation

struct ChatRunOutcome: Equatable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        // The memory and residency kinds came from the model runtime ORBITA
        // no longer has. They stay so chats saved with them still read well;
        // `memoryExhausted` is also what a local server's own out-of-memory
        // error becomes.
        case memoryRefused = "memory_refused"
        case memoryLoadRefused = "memory_load_refused"
        case memoryExhausted = "memory_exhausted"
        case modelBusy = "model_busy"
        case modelResidency = "model_residency"
        case outputLimit = "output_limit"
        /// The model ended in reasoning without a visible reply.
        case reasoningOnly = "reasoning_only"
        case emptyResponse = "empty_response"
        case contextTooLong = "context_too_long"
        case stepLimit = "step_limit"
        case interruptedByExit = "interrupted_by_exit"
    }

    enum Cause: String, Sendable {
        case memory
        case modelBusy = "model_busy"
        case outputLimit = "output_limit"
        case contextTooLong = "context_too_long"
        case incomplete
        case stopped
    }

    struct Fact: Equatable, Sendable {
        let label: String
        let value: String
    }

    let kind: Kind
    /// What the runtime knew when the run ended. Live only: a reloaded
    /// chat rebuilds the outcome from `kind` alone.
    var facts: [Fact] = []
    /// The person's Context Window Cap, not the model's window, was the
    /// limit a too-long conversation hit.
    var contextLimitedByCap = false

    // MARK: - Verdict

    var cause: Cause {
        switch kind {
        case .memoryRefused, .memoryLoadRefused, .memoryExhausted: return .memory
        case .modelBusy, .modelResidency: return .modelBusy
        case .outputLimit, .reasoningOnly: return .outputLimit
        case .contextTooLong: return .contextTooLong
        case .emptyResponse, .stepLimit: return .incomplete
        case .interruptedByExit: return .stopped
        }
    }

    /// Whether running the same request again can succeed without the
    /// person changing the request itself.
    var retryable: Bool {
        kind != .contextTooLong
    }

    var fixIn: NodeRunFailure.FixIn {
        switch kind {
        case .outputLimit, .reasoningOnly, .stepLimit:
            return .settings
        case .memoryRefused, .memoryLoadRefused, .modelResidency, .memoryExhausted, .modelBusy, .emptyResponse,
            .interruptedByExit:
            return .retry
        case .contextTooLong:
            return .person
        }
    }

    /// One sentence for the notice, and the neutral line kept in the turn's
    /// model-visible content so a later turn knows this one did not finish.
    var title: String {
        switch kind {
        case .memoryRefused: return L("There wasn't enough free memory to run this.")
        case .memoryLoadRefused: return L("There wasn't enough free memory to load the model.")
        case .memoryExhausted: return L("The model ran out of memory.")
        case .modelBusy: return L("The model was busy with other work.")
        case .modelResidency: return L("Another loaded model was in the way.")
        case .outputLimit: return L("The reply reached its output limit before it finished.")
        case .reasoningOnly: return L("The model stopped inside its reasoning without finishing a reply.")
        case .emptyResponse: return L("The model returned an empty reply.")
        case .contextTooLong: return L("This conversation no longer fits in the model's context.")
        case .stepLimit: return L("The run reached its step limit.")
        case .interruptedByExit: return L("ORBITA quit unexpectedly while a model was working.")
        }
    }

    var explanation: String {
        switch kind {
        case .memoryRefused, .memoryLoadRefused:
            return L("Close other apps or choose a smaller model, then try again.")
        case .memoryExhausted:
            return L("Ask for a smaller part of the file or start a new chat. A smaller model, or closing other apps, also helps.")
        case .modelBusy, .modelResidency:
            return L("Try again in a moment.")
        case .outputLimit:
            return L("Continue to pick up where it stopped, or raise Max Tokens for longer replies.")
        case .reasoningOnly:
            return L("Try again, or turn off Thinking for this request.")
        case .emptyResponse:
            return L("Try again, or rephrase the request.")
        case .contextTooLong:
            return L("Start a new chat, or shorten the input.")
        case .stepLimit:
            return L("Send a message to continue from the last step.")
        case .interruptedByExit:
            return L("This usually means the Mac ran out of memory. A smaller model or a shorter context uses less.")
        }
    }

    /// The setting the details disclosure links to, if one decides this.
    var settingId: String? {
        switch kind {
        case .contextTooLong: return contextLimitedByCap ? Self.contextWindowCapSettingId : nil
        case .stepLimit: return Self.toolAttemptsSettingId
        default: return nil
        }
    }

    /// What the linked setting does, including its risk, for the details.
    var settingNote: String? {
        switch kind {
        case .contextTooLong where contextLimitedByCap:
            return L("Your Context Window Cap, not the model's own window, set this limit.")
        case .stepLimit:
            return L("Max Tool Attempts sets how many steps one run may take.")
        default:
            return nil
        }
    }

    var offersContinue: Bool {
        kind == .outputLimit || kind == .reasoningOnly
    }

    // MARK: - Persistence

    static let stopReasonPrefix = "outcome:"

    /// Stored in `ChatTurn.terminalStopReason`; the turn's other columns
    /// already persist, so the notice survives a reload without a new field.
    var stopReason: String { Self.stopReasonPrefix + kind.rawValue }

    init(kind: Kind, facts: [Fact] = []) {
        self.kind = kind
        self.facts = facts
    }

    init?(stopReason: String?) {
        guard let stopReason, stopReason.hasPrefix(Self.stopReasonPrefix),
            let kind = Kind(rawValue: String(stopReason.dropFirst(Self.stopReasonPrefix.count)))
        else { return nil }
        self.init(kind: kind)
    }

    /// The turn content with the trailing outcome sentence removed, for
    /// rendering above the notice that already says it.
    func contentRemovingTitle(_ content: String) -> String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(title) else { return content }
        return String(trimmed.dropLast(title.count)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `content` with the outcome sentence appended after any partial reply.
    func contentAppendingTitle(_ content: String) -> String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix(title) { return content }
        return trimmed.isEmpty ? title : trimmed + "\n\n" + title
    }

    // MARK: - Settings ids

    static let contextWindowCapSettingId = "settings.chat.contextLength"
    static let toolAttemptsSettingId = "settings.chat.toolAttempts"
}

// MARK: - Classification

extension ChatRunOutcome {
    /// A thrown error that means the model ran out of memory. Local servers
    /// report that only in their error text, so this is the one cause read
    /// from a message.
    static func classify(error: Error) -> ChatRunOutcome? {
        ChatErrorMessages.isSystemResourceExhaustion(error.localizedDescription)
            ? ChatRunOutcome(kind: .memoryExhausted) : nil
    }

    /// The agent loop's own fallback sentences, which it emits only after its
    /// recovery for that stop is spent. The Architect keeps its own
    /// output-limit message and Continue suggestion.
    static func classify(loopFallback text: String, architect: Bool = false) -> ChatRunOutcome? {
        switch text {
        case AgentToolLoop.lengthExhaustedFallback:
            return architect ? nil : ChatRunOutcome(kind: .outputLimit)
        case AgentToolLoop.truncatedToolCallFallback:
            return ChatRunOutcome(kind: .outputLimit)
        case AgentToolLoop.emptyTurnFallback, AgentToolLoop.emptyToolTaskFallback:
            return ChatRunOutcome(kind: .emptyResponse)
        default:
            return nil
        }
    }

    static func classify(exit: AgentToolLoop.Exit) -> ChatRunOutcome? {
        switch exit {
        case .lengthExhausted, .truncatedToolCallExhausted: return ChatRunOutcome(kind: .outputLimit)
        case .incompleteReasoningExhausted: return ChatRunOutcome(kind: .reasoningOnly)
        case .emptyResponseExhausted: return ChatRunOutcome(kind: .emptyResponse)
        case .overBudget: return ChatRunOutcome(kind: .contextTooLong)
        case .iterationCapReached: return ChatRunOutcome(kind: .stepLimit)
        case .finalResponse, .endedBySurface, .toolRejected, .cancelled, .repetitionLoopExhausted:
            return nil
        }
    }
}
