import Foundation

/// Internal generation events. Text, tool previews and completion are distinct;
/// callers never need to parse a transport sentinel or throw a tool as an error.
enum ResponsesGenerationEvent: Sendable {
    case inputTokenCount(Int)
    case outputTextDelta(String)
    case reasoningDelta(String)
    case toolEnvelopeDelta(String)
    case functionCallAdded(ResponsesFunctionCall)
    case functionNamePreview(String)
    case functionPreviewReset
    case functionArgumentsPreview(String)
    /// Ordered provider-native SSE lifecycle event, emitted before its
    /// portable projections. Retains response/item IDs and content indices
    /// for a Responses wire proxy; portable consumers ignore this metadata.
    case providerEvent(JSONValue)
    case providerOutputItem(JSONValue)
    case reasoningItem(StreamingReasoningItemHint.Item)
    /// Provider-tagged signed/redacted reasoning. Never a Responses Item.
    case anthropicThinkingBlock(JSONValue)
    case remoteToolCompleted(StreamingToolHint.ToolCallDone)
    /// Opaque reserved metadata from an older service extension. Preserve it
    /// for diagnostics; it is never model text or an executable tool call.
    case compatibilityMetadata(String)
    case responseCompleted(ResponsesGenerationCompletion)
    /// The producer has drained and released its generation lease. This is
    /// distinct from response completion and is not a disk durability receipt.
    case drained
    /// The legacy service stream closed. Its protocol exposes no producer
    /// lease or cache-durability fence; do not equate this with native drain.
    case compatibilityStreamClosed
    /// A cache/cleanup failure after logical completion must stay observable,
    /// without replacing the already delivered response with a second terminal.
    case drainFailed(String)

    /// First-output timing is driven by actual generated content, reasoning
    /// or tool syntax. Prefill/accounting/lifecycle metadata is not a token.
    var isGeneratedOutput: Bool {
        switch self {
        case .outputTextDelta(let text), .reasoningDelta(let text), .toolEnvelopeDelta(let text),
            .functionNamePreview(let text), .functionArgumentsPreview(let text):
            return !text.isEmpty
        case .functionCallAdded(let call):
            return !call.name.isEmpty || !call.arguments.isEmpty
        default:
            return false
        }
    }
}

struct ResponsesFunctionCall: Sendable {
    let id: String
    let callID: String
    let name: String
    let arguments: String
    var geminiThoughtSignature: String? = nil
}

struct ResponsesGenerationCompletion: Sendable {
    enum Status: Sendable {
        case completed
        case incomplete
        case cancelled
    }

    let responseID: String
    let status: Status
    let functionCalls: [ResponsesFunctionCall]
    let tokenCount: Int?
    let tokensPerSecond: Double?
    let unclosedReasoning: Bool
    let stopReason: String?
    let promptTokensPerSecond: Double?
    var inputTokenCount: Int? = nil
    var cachedInputTokenCount: Int? = nil
    /// Nil when the request carried no thinking budget.
    var reasoningBudget: ReasoningBudgetReport? = nil

    /// Previewed calls are never actionable until the whole response completes.
    /// In particular a length/cancellation boundary cannot execute partial work.
    var dispatchableFunctionCalls: [ResponsesFunctionCall] {
        if case .completed = status { return functionCalls }
        return []
    }
}

enum ResponsesGenerationStream {
    enum StreamError: Error {
        case missingCompletion
    }
}
