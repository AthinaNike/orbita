import Foundation
import Testing

@testable import OsaurusCore

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct NativeWriteRejectionContractTests {
    private func makeRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("real-write-rejection-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func exactEvalWriteIsARealNonretryableRejectionBeforeMutation() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let result = try await FileWriteTool(rootPath: root).execute(
            argumentsJSON: #"{"path":"report.pptm","content":"hello"}"#)
        let payload = try #require(JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any])
        #expect(payload["ok"] as? Bool == false)
        #expect(payload["kind"] as? String == "rejected")
        #expect(payload["retryable"] as? Bool == false)
        #expect(payload["extension"] as? String == "pptm")
        #expect(payload["tool"] as? String == "file_write")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("report.pptm").path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("report.pptx").path))
    }

    private actor Model: ResponsesEngineProtocol {
        private(set) var modelSteps = 0
        func streamResponses(request: ResponsesInferenceRequest) async throws -> AsyncThrowingStream<ResponsesGenerationEvent, Error> {
            modelSteps += 1
            guard modelSteps == 1 else { throw NSError(domain: "unexpected-model-continuation", code: 1) }
            let calls: [ResponsesFunctionCall] = [
                .init(id: "fc_rejected", callID: "call_rejected", name: "file_write", arguments: #"{"path":"report.pptm","content":"hello"}"#),
                .init(id: "fc_later", callID: "call_later", name: "file_write", arguments: #"{"path":"must-not-exist.txt","content":"later side effect"}"#),
            ]
            return AsyncThrowingStream { continuation in
                continuation.yield(.responseCompleted(.init(responseID: "resp_real_rejection", status: .completed,
                    functionCalls: calls, tokenCount: 7, tokensPerSecond: 20,
                    unclosedReasoning: false, stopReason: "tool_calls", promptTokensPerSecond: nil, mtp: nil)))
                continuation.finish()
            }
        }
    }

}
