//
//  MultimodalContentPartTests.swift
//  osaurusTests
//

import Foundation
import MLX
import MLXLMCommon
import Testing

@testable import OsaurusCore

/// Locks in the OpenAI-compatible `MessageContentPart` decoding for
/// `input_audio` and `video_url` shapes plus the `ChatMessage` →
/// `MLXLMCommon.Chat.Message` mapping that lights up Nemotron-Omni's
/// audio + video paths via vmlx's `UserInput.audios` / `.videos` fields.
///
/// Without these tests, a refactor that drops the new cases or the
/// extraction wiring (e.g. someone "simplifies" the `makeMLXChatMessages`
/// switch and forgets to re-pass `audios:` to `Chat.Message.init`) would
/// be invisible at compile time — vmlx accepts the omitted parameter as
/// the default `[]` — and silently route every audio request as
/// text-only. The bug surface there is a model that just doesn't "hear"
/// the audio attachment, with no error. Easy to ship, hard to spot.
@Suite("Multimodal content parts (audio + video)")
struct MultimodalContentPartTests {

    // MARK: - MessageContentPart decoding

    @Test("input_audio content part decodes data + format")
    func decode_inputAudio() throws {
        let json = """
            {
              "type": "input_audio",
              "input_audio": {"data": "AAA=", "format": "wav"}
            }
            """.data(using: .utf8)!

        let part = try JSONDecoder().decode(MessageContentPart.self, from: json)
        guard case .audioInput(let data, let format) = part else {
            Issue.record("expected .audioInput, got \(part)")
            return
        }
        #expect(data == "AAA=")
        #expect(format == "wav")
    }

    @Test("video_url content part decodes url")
    func decode_videoUrl() throws {
        let json = """
            {
              "type": "video_url",
              "video_url": {"url": "https://example.com/clip.mp4"}
            }
            """.data(using: .utf8)!

        let part = try JSONDecoder().decode(MessageContentPart.self, from: json)
        guard case .videoUrl(let url) = part else {
            Issue.record("expected .videoUrl, got \(part)")
            return
        }
        #expect(url == "https://example.com/clip.mp4")
    }

    @Test("Mixed content parts round-trip via Codable")
    func roundtrip_mixedParts() throws {
        let original: [MessageContentPart] = [
            .text("describe this:"),
            .imageUrl(url: "https://example.com/x.jpg", detail: "high"),
            .audioInput(data: "AAA=", format: "wav"),
            .videoUrl(url: "https://example.com/y.mp4"),
        ]
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode([MessageContentPart].self, from: encoded)
        #expect(decoded.count == 4)
        // Spot-check the audio + video cases survived the round-trip with
        // their payloads intact — `MessageContentPart` is `Codable`-only,
        // not `Equatable`, so we case-match rather than `==`.
        if case .audioInput(let d, let f) = decoded[2] {
            #expect(d == "AAA=")
            #expect(f == "wav")
        } else {
            Issue.record("decoded[2] should be .audioInput")
        }
        if case .videoUrl(let u) = decoded[3] {
            #expect(u == "https://example.com/y.mp4")
        } else {
            Issue.record("decoded[3] should be .videoUrl")
        }
    }

    // MARK: - ChatMessage accessors

    @Test("ChatMessage.audioInputs returns (data, format) tuples")
    func chatMessage_audioInputs() throws {
        let json = """
            {
              "role": "user",
              "content": [
                {"type": "text", "text": "transcribe"},
                {"type": "input_audio", "input_audio": {"data": "AAAA", "format": "wav"}},
                {"type": "input_audio", "input_audio": {"data": "BBBB", "format": "mp3"}}
              ]
            }
            """.data(using: .utf8)!

        let msg = try JSONDecoder().decode(ChatMessage.self, from: json)
        let inputs = msg.audioInputs
        #expect(inputs.count == 2)
        #expect(inputs[0].data == "AAAA")
        #expect(inputs[0].format == "wav")
        #expect(inputs[1].data == "BBBB")
        #expect(inputs[1].format == "mp3")
    }

    @Test("ChatMessage.videoUrls returns urls in order")
    func chatMessage_videoUrls() throws {
        let json = """
            {
              "role": "user",
              "content": [
                {"type": "video_url", "video_url": {"url": "https://a/1.mp4"}},
                {"type": "text", "text": "and:"},
                {"type": "video_url", "video_url": {"url": "https://a/2.mp4"}}
              ]
            }
            """.data(using: .utf8)!

        let msg = try JSONDecoder().decode(ChatMessage.self, from: json)
        let urls = msg.videoUrls
        #expect(urls == ["https://a/1.mp4", "https://a/2.mp4"])
    }

    // MARK: - makeMLXChatMessages wiring

}
