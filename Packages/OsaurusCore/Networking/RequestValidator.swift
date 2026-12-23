//
//  RequestValidator.swift
//  OsaurusCore
//
//  Pure helper for accepting/rejecting sampler params before they reach
//  the chat engine. Lives in OsaurusCore at module level (not on
//  HTTPHandler) so external packages — notably OsaurusEvalsKit — can
//  exercise it as a regression suite without taking a dependency on
//  the NIO ChannelHandler. The HTTP layer wraps this helper to keep the
//  reject-with-400 logic in one place.
//

import Foundation

public enum RequestValidator {
    private static let repetitionPenaltyValidationMessage =
        "Parameter 'repetition_penalty' must be a finite number greater than zero."
    static let reasoningBudgetValidationMessage =
        "Thinking budget ('thinking_token_budget' / 'reasoning.max_tokens') must be a positive integer."

    /// Expose only known, fixed validation diagnostics. Decoder descriptions
    /// for malformed JSON or unrelated fields can contain caller input.
    static func chatRequestDecodingMessage(for error: Error) -> String {
        if let parameter = error as? ChatTemplateParameters.InvalidParameter {
            return parameter.localizedDescription
        }
        if let decoding = error as? DecodingError, case .dataCorrupted(let context) = decoding,
            context.codingPath.map(\.stringValue) == ["repetition_penalty"],
            context.debugDescription == repetitionPenaltyValidationMessage
        {
            return context.debugDescription
        }
        if let decoding = error as? DecodingError, case .dataCorrupted(let context) = decoding,
            context.debugDescription == reasoningBudgetValidationMessage
        {
            return context.debugDescription
        }
        return "Invalid request format"
    }

    /// A thinking budget counts reasoning tokens; zero or negative has no
    /// meaning. Omission leaves reasoning length to the model.
    static func reasoningBudgetReason(_ value: Int?) -> String? {
        guard let value else { return nil }
        return value > 0 ? nil : reasoningBudgetValidationMessage
    }

    /// Multiplicative penalties divide positive logits; zero, negatives and
    /// nonfinite values have no valid sampling meaning. Omission is untouched.
    static func repetitionPenaltyReason(_ value: Float?) -> String? {
        guard let value else { return nil }
        guard value.isFinite, value > 0 else {
            return repetitionPenaltyValidationMessage
        }
        return nil
    }

    /// ORBITA hands generation to Ollama, LM Studio or a provider and has no
    /// constrained decoder of its own, so its server refuses `json_schema`
    /// up front instead of answering with JSON that may not match.
    static func responseFormatReason(_ format: ResponseFormat?) -> String? {
        guard format?.type == "json_schema" else { return nil }
        return "response_format type 'json_schema' is not supported. Use 'json_object'."
    }

    /// Reasons we reject a `ChatCompletionRequest` (or its primitive
    /// equivalents) outright with HTTP 400. We only flag the cases our
    /// docs declare unsupported (`n>1`, unknown response formats,
    /// etc.) — any field we silently ignored historically continues to
    /// be ignored here so we don't regress on existing clients.
    ///
    /// Returns `nil` when the request is acceptable; otherwise a
    /// human-readable explanation suitable for the 400 body.
    public static func unsupportedSamplerReason(
        n: Int?,
        responseFormatType: String?,
        logprobs: Bool? = nil,
        topLogprobs: Int? = nil
    ) -> String? {
        if let n, n > 1 {
            return "Parameter 'n' > 1 is not supported. Submit one request per completion."
        }
        if let type = responseFormatType {
            switch type {
            case "json_object", "text":
                break  // supported / no-op
            default:
                return
                    "response_format type '\(type)' is not supported. Use 'json_object'."
            }
        }
        // The provider path does not surface token log-probabilities; reject
        // explicitly instead of returning a response that silently lacks the requested field.
        if logprobs == true {
            return "Parameter 'logprobs' is not supported."
        }
        if let topLogprobs, topLogprobs > 0 {
            return "Parameter 'top_logprobs' is not supported."
        }
        return nil
    }
}
