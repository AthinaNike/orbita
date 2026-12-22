//
//  OsaurusRouterReasoningContractTests.swift
//  osaurusTests
//
//  Router models take the reasoning levels the router publishes on `/models`,
//  never name-matched static profiles, and the encrypted route applies the
//  contract's upstream fields itself.
//

import Foundation
import Testing

@testable import OsaurusCore

@Suite(.serialized)
struct OsaurusRouterReasoningContractTests {
    private static let qwenContract = #"""
        {"efforts":["none","low","medium","xhigh"],"default":"xhigh","upstream":{
          "none":{"chat_template_kwargs":{"enable_thinking":false}},
          "low":{"chat_template_kwargs":{"reasoning_effort":"low"}},
          "medium":{"chat_template_kwargs":{"reasoning_effort":"medium"}},
          "xhigh":{"chat_template_kwargs":{"reasoning_effort":"xhigh"}}}}
        """#

    private static func modelJSON(id: String, reasoning: String?) -> Data {
        let reasoningField = reasoning.map { #","reasoning":\#($0)"# } ?? ""
        return Data(
            #"""
            {"id":"\#(id)","provider":"nearai","context_length":262144,
             "input_micro_per_mtok":"1","output_micro_per_mtok":"2",
             "input_display":"$1","output_display":"$2","stale":false\#(reasoningField)}
            """#.utf8)
    }

    private static func decode(_ data: Data) throws -> OsaurusRouterModel {
        try JSONDecoder().decode(OsaurusRouterModel.self, from: data)
    }

    // MARK: Decoding

    @Test func decodesTheContractIntoCapabilities() throws {
        let model = try Self.decode(Self.modelJSON(id: "qwen-3-8-27b", reasoning: Self.qwenContract))
        let contract = try #require(model.reasoning)
        #expect(contract.efforts == ["none", "low", "medium", "xhigh"])
        #expect(contract.upstream["none"]?["chat_template_kwargs"] == .object(["enable_thinking": .bool(false)]))
        let capabilities = try #require(contract.capabilities)
        #expect(capabilities.levels.map(\.id) == ["none", "low", "medium", "xhigh"])
        #expect(capabilities.defaultLevelId == "xhigh")
    }

    @Test func olderRouterOrMalformedContractKeepsTheModel() throws {
        #expect(try Self.decode(Self.modelJSON(id: "kimi-k3", reasoning: nil)).reasoning == nil)
        let malformed = try Self.decode(Self.modelJSON(id: "kimi-k3", reasoning: #"{"efforts":"low"}"#))
        #expect(malformed.id == "kimi-k3")
        #expect(malformed.reasoning == nil)
        let empty = try Self.decode(Self.modelJSON(id: "kimi-k3", reasoning: #"{"efforts":[]}"#))
        #expect(empty.reasoning?.capabilities == nil)
    }

    // MARK: Picker and profiles

    // MARK: Request wire

    @Test func routerIsClosedWorldAndPassesItsEffortsThrough() {
        let router = RemoteProvider(
            name: "Osaurus", host: "router.osaurus.ai", providerProtocol: .https, port: nil,
            basePath: "/v1", authType: .none, providerType: .osaurusRouter)
        let pickerId = "\(RemoteProviderManager.pickerPrefix(for: router.name))/qwen-3-8-27b"
        #expect(!RemoteReasoningPolicy.isOpenWorldRemoteModel(modelID: pickerId, providers: [router]))

        let policy = RemoteReasoningPolicy.resolve(
            providerType: .osaurusRouter, host: "router.osaurus.ai", model: "deepseek-v4-1-flash-1017")
        #expect(policy.controls(effort: "none").effort == "none")
        #expect(policy.controls(effort: " XHigh ").effort == "xhigh")
        #expect(policy.controls(effort: nil).effort == nil)
    }

    @Test(arguments: ["none", "xhigh"])
    func plaintextRouterTurnSendsTheEffortUnchanged(effort: String) async throws {
        let service = RemoteProviderService(
            provider: RemoteProvider(
                name: "Osaurus", host: "router.osaurus.ai", providerProtocol: .https, port: nil,
                basePath: "/v1", authType: .none, providerType: .osaurusRouter),
            models: ["qwen-3-8-27b"], resolvedHeaders: [:])
        let request = await service.buildChatRequest(
            messages: [ChatMessage(role: "user", content: "hi")],
            parameters: GenerationParameters(
                temperature: 0.2, maxTokens: 256, modelOptions: ["reasoningEffort": .string(effort)]),
            model: "qwen-3-8-27b", stream: true, tools: nil, toolChoice: nil)
        let payload = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        #expect(payload["reasoning_effort"] as? String == effort)
        #expect(payload["chat_template_kwargs"] == nil)
        #expect(payload["thinking"] == nil)
    }
}
