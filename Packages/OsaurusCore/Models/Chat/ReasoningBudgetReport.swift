//
//  ReasoningBudgetReport.swift
//  osaurus
//

import Foundation

/// An explicit API thinking budget as the server resolved it. `applied`
/// means the limit was sent on; whether the model reached it is not
/// observable, so this never claims a forced close.
struct ReasoningBudgetReport: Codable, Sendable, Equatable {
    let requestedTokens: Int
    let applied: Bool

    private enum CodingKeys: String, CodingKey {
        case requestedTokens = "requested_tokens"
        case applied
    }

    var jsonValue: JSONValue {
        .object(["requested_tokens": .number(Double(requestedTokens)), "applied": .bool(applied)])
    }
}
