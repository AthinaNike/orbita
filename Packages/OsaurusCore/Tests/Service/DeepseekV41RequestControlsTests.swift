//
//  DeepseekV41RequestControlsTests.swift
//  osaurusTests
//
//  DeepSeek-V4.1 request controls: the vLLM-style `chat_template_kwargs`
//  thinking switch, explicit thinking-off precedence, and the prefix-cache
//  restore count that becomes `usage.prompt_tokens_details.cached_tokens`.
//  DSV4-0731 keeps its existing request contract in every case.
//

import Foundation
import MLXLMCommon
import Testing

@testable import OsaurusCore

@Suite("DeepSeek-V4.1 request controls")
struct DeepseekV41RequestControlsTests {
    private static let v41Model = "DeepSeek-V4.1-Flash-1017-JANG-Q2Q3-IMATRIX"
    private static let v0731Model = "DeepSeek-V4-Flash-0731-JANG"

    private static func decode(_ json: String) throws -> ChatCompletionRequest {
        try JSONDecoder().decode(ChatCompletionRequest.self, from: Data(json.utf8))
    }

    @Test func v41FamilyMatcherExcludes0731() {
        #expect(ModelFamilyNames.isDSV41Family(Self.v41Model))
        #expect(ModelFamilyNames.isDSV41Family("jangq/dsv41-flash"))
        #expect(ModelFamilyNames.isDSV41Family("dsv4.1-flash"))
        #expect(!ModelFamilyNames.isDSV41Family(Self.v0731Model))
        #expect(!ModelFamilyNames.isDSV41Family("JANGQ/DeepSeek-V4-Flash-JANGTQ-K"))
        #expect(!ModelFamilyNames.isDSV41Family("DeepSeek-V3.1"))
        #expect(ModelFamilyNames.isDSV41Family("deepseek-v4-1-flash-1017"))
        #expect(ModelFamilyNames.isDSV41Family("osaurus/deepseek-v4-1-flash-1017"))
        #expect(!ModelFamilyNames.isDSV41Family("deepseek-v4-1017"))
        #expect(!ModelFamilyNames.isDSV41Family("deepseek-v4-flash-1017"))
    }

    @Test func v41HonorsChatTemplateKwargsThinkingSwitch() throws {
        let off = try Self.decode(
            """
            {"model":"\(Self.v41Model)","messages":[{"role":"user","content":"hi"}],
             "chat_template_kwargs":{"enable_thinking":false}}
            """)
        #expect(off.enable_thinking == false)

        let deepseekSpelling = try Self.decode(
            """
            {"model":"\(Self.v41Model)","messages":[{"role":"user","content":"hi"}],
             "chat_template_kwargs":{"thinking":false,"reasoning_effort":"xhigh"}}
            """)
        #expect(deepseekSpelling.enable_thinking == false)
        #expect(deepseekSpelling.reasoning_effort == "xhigh")

        // The top-level fields win when a client sends both.
        let both = try Self.decode(
            """
            {"model":"\(Self.v41Model)","messages":[{"role":"user","content":"hi"}],
             "enable_thinking":true,"reasoning_effort":"high",
             "chat_template_kwargs":{"enable_thinking":false,"reasoning_effort":"low"}}
            """)
        #expect(both.enable_thinking == true)
        #expect(both.reasoning_effort == "high")

        // Malformed kwargs never fail the request.
        let malformed = try Self.decode(
            """
            {"model":"\(Self.v41Model)","messages":[{"role":"user","content":"hi"}],
             "chat_template_kwargs":"enable_thinking=false"}
            """)
        #expect(malformed.enable_thinking == nil)
    }

    @Test func dsv4_0731RequestContractIsUnchanged() throws {
        let request = try Self.decode(
            """
            {"model":"\(Self.v0731Model)","messages":[{"role":"user","content":"hi"}],
             "chat_template_kwargs":{"enable_thinking":false,"reasoning_effort":"max"}}
            """)
        #expect(request.enable_thinking == nil)
        #expect(request.reasoning_effort == nil)
    }

    /// A local V4.1 bundle for the bundle-backed checks below: set
    /// `OSAURUS_DSV41_TEST_MODEL` to its directory. Nil (the checks are skipped)
    /// when it is unset or the directory lacks `file`.
    private static func localV41Bundle(containing file: String) -> URL? {
        guard let path = ProcessInfo.processInfo.environment["OSAURUS_DSV41_TEST_MODEL"],
            !path.isEmpty
        else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        guard FileManager.default.fileExists(atPath: url.appendingPathComponent(file).path) else {
            return nil
        }
        return url
    }

    @Test func cachedTokensReachTheUsageBlock() throws {
        let hint = StreamingStatsHint.encode(
            tokenCount: 2, tokensPerSecond: 20, cachedInputTokenCount: 6000)
        let decoded = try #require(StreamingStatsHint.decode(hint))
        #expect(decoded.cachedInputTokenCount == 6000)

        let usage = Usage(
            prompt_tokens: 6012, completion_tokens: 2, total_tokens: 6014,
            prompt_tokens_details: Usage.cachedPromptDetails(
                decoded.cachedInputTokenCount, promptTokens: 6012))
        let json = String(decoding: try JSONEncoder().encode(usage), as: UTF8.self)
        #expect(json.contains(#""cached_tokens":6000"#), "\(json)")

        #expect(Usage.cachedPromptDetails(nil, promptTokens: 10) == nil)
        #expect(Usage.cachedPromptDetails(0, promptTokens: 10) == nil)
        #expect(Usage.cachedPromptDetails(50, promptTokens: 10)?.cached_tokens == 10)
    }
}
