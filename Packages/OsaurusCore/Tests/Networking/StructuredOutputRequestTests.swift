import Foundation
import Testing
@testable import OsaurusCore

@Suite("Structured output request fidelity")
struct StructuredOutputRequestTests {
    private let schema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object(["answer": .object(["type": .string("string")])]),
        "required": .array([.string("answer")]),
        "additionalProperties": .bool(false),
    ])

    @Test func responsesUsagePreservesOnlyMeasuredRatesAndDecodesLegacyPayload() throws {
        let old = try JSONDecoder().decode(OpenResponsesUsage.self,
            from: Data(#"{"input_tokens":2,"output_tokens":3,"total_tokens":5}"#.utf8))
        #expect(old.tokens_per_second == nil)
        for rate in [Double.nan, .infinity, -.infinity, 0, -1] {
            let usage = OpenResponsesUsage(inputTokens: 2, outputTokens: 3, tokensPerSecond: rate)
            let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(usage)) as? [String: Any])
            #expect(object["tokens_per_second"] == nil)
        }
        let chat = ChatCompletionResponse(id: "chat-test", created: 1, model: "fake",
            choices: [ChatChoice(index: 0, message: ChatMessage(role: "assistant", content: "answer"), finish_reason: "stop")],
            usage: Usage(prompt_tokens: 2, completion_tokens: 3, total_tokens: 5, tokens_per_second: 37.25),
            system_fingerprint: nil)
        #expect(chat.toOpenResponsesResponse(responseId: "resp-test").usage?.tokens_per_second == 37.25)
    }

    @Test func chatSchemaRoundTripsWithoutLosingPayload() throws {
        let format = ResponseFormat(type: "json_schema", json_schema:
            ResponseJSONSchema(name: "answer_v1", description: "Typed answer", schema: schema, strict: true))
        let decoded = try JSONDecoder().decode(ResponseFormat.self, from: JSONEncoder().encode(format))
        #expect(decoded == format)
    }

    @Test func responsesFlatSchemaReachesInternalChatRequest() throws {
        let payload = #"{"model":"local-model","input":"answer","text":{"format":{"type":"json_schema","name":"answer_v1","description":"Typed answer","schema":{"type":"object","properties":{"answer":{"type":"string"}},"required":["answer"],"additionalProperties":false},"strict":true}}}"#
        let response = try JSONDecoder().decode(OpenResponsesRequest.self, from: Data(payload.utf8))
        let chat = response.toChatCompletionRequest()
        #expect(chat.response_format?.type == "json_schema")
        #expect(chat.response_format?.json_schema?.schema == schema)
        #expect(chat.response_format?.json_schema?.name == "answer_v1")
        #expect(chat.response_format?.json_schema?.description == "Typed answer")
        #expect(chat.response_format?.json_schema?.strict == true)
        #expect(HTTPHandler.unsupportedSamplerReason(chat) != nil)
    }

    @Test func responsesJSONObjectAlsoPreservesExplicitFormat() throws {
        let payload = #"{"model":"local-model","input":"answer","text":{"format":{"type":"json_object"}}}"#
        let response = try JSONDecoder().decode(OpenResponsesRequest.self, from: Data(payload.utf8))
        #expect(response.toChatCompletionRequest().response_format == ResponseFormat(type: "json_object"))
    }

    @Test func jsonSchemaIsRefusedAndOtherFormatsPass() {
        let format = ResponseFormat(type: "json_schema",
            json_schema: ResponseJSONSchema(name: "answer", schema: schema))
        #expect(RequestValidator.responseFormatReason(format)?.contains("json_object") == true)
        #expect(RequestValidator.responseFormatReason(ResponseFormat(type: "json_object")) == nil)
        #expect(RequestValidator.responseFormatReason(nil) == nil)
    }

    @Test func malformedSchemaEnvelopeTypesAreNotCoerced() {
        for payload in [
            #"{"type":"json_schema","json_schema":{"name":"answer","schema":{"type":"string"},"strict":"true"}}"#,
            #"{"type":"json_schema","json_schema":{"name":42,"schema":{"type":"string"}}}"#,
            #"{"type":"json_schema","json_schema":{"name":"answer"}}"#,
        ] {
            #expect(throws: DecodingError.self) {
                _ = try JSONDecoder().decode(ResponseFormat.self, from: Data(payload.utf8))
            }
        }
    }

}
