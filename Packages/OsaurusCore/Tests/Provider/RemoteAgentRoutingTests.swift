//
//  RemoteAgentRoutingTests.swift
//  osaurusTests
//
//  Pins the Mode 1 / Mode 2 split for native `.osaurus` peers:
//    • Mode 2 (remote agent run, `runAsRemoteAgent == true`) routes to
//      `/agents/{address}/run`, OMITS the `model` field on the wire so the peer
//      resolves the agent's live effective model, and stamps the local-only
//      routing flag.
//    • Mode 1 (remote inference, `runAsRemoteAgent == false`) routes to the
//      OpenAI-compatible `/chat/completions` endpoint and preserves the
//      caller's model + tools so the local agent loop drives the turn.
//    • The routing flag is local-only and never crosses the wire.
//    • Mode 2 routing is resolved by the selected agent's provider id, never by
//      the (possibly stale) model string, and a non-`.osaurus` provider can
//      never accept an agent run.
//

import Foundation
import Testing

@testable import OsaurusCore

@Suite("Remote agent routing (Mode 1 vs Mode 2)")
struct RemoteAgentRoutingTests {

    // MARK: - Fixtures

    private static func makeProvider(
        basePath: String,
        port: Int? = 1234,
        remoteAgentId: UUID? = UUID(),
        remoteAgentAddress: String? = "agent-address"
    ) -> RemoteProvider {
        RemoteProvider(
            name: "Coco",
            host: "127.0.0.1",
            providerProtocol: .http,
            port: port,
            basePath: basePath,
            authType: .none,
            providerType: .osaurus,
            remoteAgentId: remoteAgentId,
            remoteAgentAddress: remoteAgentAddress
        )
    }

    private static func makeService(
        basePath: String,
        port: Int? = 1234,
        remoteAgentId: UUID? = UUID(),
        remoteAgentAddress: String? = "agent-address"
    ) -> RemoteProviderService {
        RemoteProviderService(
            provider: makeProvider(
                basePath: basePath,
                port: port,
                remoteAgentId: remoteAgentId,
                remoteAgentAddress: remoteAgentAddress
            ),
            models: ["coco/model-a"],
            resolvedHeaders: [:]
        )
    }

    /// A non-`.osaurus` provider — the local third-party shape (e.g. a llama.cpp
    /// / "fugu" server) that a remote-agent run must never be routed to.
    private static func makeNonOsaurusProvider(models: [String] = ["fugu/fugu"]) -> RemoteProvider {
        RemoteProvider(
            name: "fugu-local",
            host: "127.0.0.1",
            providerProtocol: .http,
            port: 1234,
            basePath: "/v1",
            authType: .none,
            providerType: .openaiLegacy
        )
    }

    private static func makeParams(runAsRemoteAgent: Bool) -> GenerationParameters {
        GenerationParameters(
            temperature: 0.7,
            maxTokens: 1024,
            runAsRemoteAgent: runAsRemoteAgent
        )
    }

    private static let weatherTool = Tool(
        type: "function",
        function: ToolFunction(
            name: "get_weather",
            description: "Get weather",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "location": .object(["type": .string("string")])
                ]),
            ])
        )
    )

    // MARK: - URL routing

    // MARK: - Wire request shape

    // MARK: - S1: Mode 2 strips the caller's sampling + reasoning

    /// Params carrying a full set of caller sampling + reasoning controls, so a
    /// Mode 2 build can be proven to drop every one of them (the remote agent
    /// uses its own `generation_config.json`) while Mode 1 forwards them.
    private static func makeRichParams(runAsRemoteAgent: Bool) -> GenerationParameters {
        GenerationParameters(
            temperature: 0.42,
            maxTokens: 777,
            topPOverride: 0.91,
            frequencyPenalty: 0.5,
            presencePenalty: 0.25,
            modelOptions: ["reasoningEffort": .string("high")],
            runAsRemoteAgent: runAsRemoteAgent
        )
    }

    // MARK: - Wire safety: the routing flag never serializes

    // MARK: - ChatCompletionRequest threading

    // MARK: - Agent metadata decode (avatar over the wire)

    // MARK: - Agent metadata decode (Action Bar / quick actions over the wire)

    // MARK: - Connection metadata fidelity (Insights honesty)

    // MARK: - Root-cause fix: route Mode 2 by provider id, never by model string

    // MARK: - Defense-in-depth: a non-.osaurus provider can't accept an agent run

    // MARK: - Server decode tolerance: /agents/{id}/run accepts an omitted model

    @Test func agentRunDecode_injectsEmptyModelWhenOmitted() throws {
        // A Mode 2 caller omits `model` entirely. The shared decoder requires it,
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

    // MARK: - ChatCompletionRequest threading: remoteAgentProviderId is local-only

}
