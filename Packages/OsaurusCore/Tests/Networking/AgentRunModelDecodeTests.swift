//
//  AgentRunModelDecodeTests.swift
//  osaurusTests
//
//  `POST /agents/{id}/run` accepts a body without `model`: the agent's own
//  effective model answers.
//

import Foundation
import Testing

@testable import OsaurusCore

@Suite("Agent run request decoding")
struct AgentRunModelDecodeTests {
    @Test func agentRunDecode_injectsEmptyModelWhenOmitted() throws {
        // A caller may omit `model` entirely. The shared decoder requires it,
        // so the run handler pre-injects an empty value; the resolver then maps
        // empty → the agent's effective model (or fails fast if none).
        let json = #"{"messages":[{"role":"user","content":"hi"}]}"#
        let patched = HTTPHandler.injectingEmptyModelIfMissing(Data(json.utf8))
        let req = try JSONDecoder().decode(ChatCompletionRequest.self, from: patched)
        #expect(req.model == "")
        #expect(req.messages.count == 1)
    }

    @Test func agentRunDecode_treatsNullModelAsOmitted() throws {
        let json = #"{"model":null,"messages":[]}"#
        let patched = HTTPHandler.injectingEmptyModelIfMissing(Data(json.utf8))
        let req = try JSONDecoder().decode(ChatCompletionRequest.self, from: patched)
        #expect(req.model == "")
    }

    @Test func agentRunDecode_preservesProvidedModel() throws {
        // A concrete model (or the legacy "default" sentinel) must pass through
        // untouched — only a missing/null model is patched.
        let json = #"{"model":"coco/gemma-3-12b","messages":[]}"#
        let patched = HTTPHandler.injectingEmptyModelIfMissing(Data(json.utf8))
        let req = try JSONDecoder().decode(ChatCompletionRequest.self, from: patched)
        #expect(req.model == "coco/gemma-3-12b")
    }

    @Test func agentRunDecode_passesThroughNonJSONUnchanged() {
        // Not a JSON object → returned as-is (the decode will fail downstream
        // with the normal invalid-body path, not here).
        let raw = Data("not json".utf8)
        #expect(HTTPHandler.injectingEmptyModelIfMissing(raw) == raw)
    }

}
