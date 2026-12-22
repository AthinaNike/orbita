//
//  HTTPHandlerEndpointTests.swift
//  OsaurusCoreTests
//
//  Handler-level coverage relocated from the (now-deleted) `Router.swift`
//  unit tests. The legacy `Router` was a dead reference dispatcher; the
//  production HTTP path is fully owned by `HTTPHandler`. These tests boot a
//  real NIO server (loopback-trusted, so the protected routes pass the auth
//  gate without a token) and assert the same endpoint behavior the old
//  `router_*` tests covered: `/health`, `/`, `/models`, `/v1/models`, and a
//  404 for an unknown path.
//

import Foundation
@preconcurrency import MLXLMCommon
import NIOCore
import NIOHTTP1
import NIOPosix
import Testing

@testable import OsaurusCore

@Suite(.serialized)
struct HTTPHandlerEndpointTests {

    @Test(arguments: ["/v1/embeddings", "/embeddings", "/api/embed", "/embed"])
    func embeddings_rejectUnsupportedModelBeforeLoading(_ path: String) async throws {
        let server = try await startServer()
        defer { Task { await server.shutdown() } }
        for model in ["mxbai-embed-large-v1", "bge-small-en-v1.5", "other/potion-base-4M", "bad\"model\\\n"] {
            var request = URLRequest(url: URL(string: "http://\(server.host):\(server.port)\(path)")!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "input": "test"])
            let (data, response) = try await URLSession.shared.data(for: request)
            #expect((response as? HTTPURLResponse)?.statusCode == 400)
            let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(object["data"] == nil)
            #expect(object["embeddings"] == nil)
            let message: String
            if path.hasSuffix("embeddings") {
                let error = try #require(object["error"] as? [String: Any])
                #expect(error["code"] as? String == "unsupported_embedding_model")
                #expect(error["param"] as? String == "model")
                message = try #require(error["message"] as? String)
            } else {
                message = try #require(object["error"] as? String)
            }
            #expect(message.contains(model))
        }
    }

    @Test func schemaNumbersRejectedBeforeDTORoundingAndSSE() async throws {
        let server = try await startServer()
        defer { Task { await server.shutdown() } }
        for responses in [false, true] {
            for number in ["9007199254740993", "1.0000000000000001", "9.007199254740993e15"] {
                let suffix = "{\"const\":" + number + "}"
                let body = responses
                    ? "{\"model\":\"fake\",\"input\":\"test\",\"stream\":true,\"text\":{\"format\":{\"type\":\"json_schema\",\"name\":\"n\",\"schema\":" + suffix + "}}}"
                    : "{\"model\":\"fake\",\"messages\":[],\"stream\":true,\"response_format\":{\"type\":\"json_schema\",\"json_schema\":{\"name\":\"n\",\"schema\":" + suffix + "}}}"
                let path = responses ? "/v1/responses" : "/v1/chat/completions"
                var request = URLRequest(url: URL(string: "http://\(server.host):\(server.port)\(path)")!)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = Data(body.utf8)
                let (data, response) = try await URLSession.shared.data(for: request)
                let http = try #require(response as? HTTPURLResponse)
                #expect(http.statusCode == 400)
                #expect(http.value(forHTTPHeaderField: "Content-Type")?.contains("application/json") == true)
                #expect(String(decoding: data, as: UTF8.self).contains("Unsupported JSON schema"))
                #expect(!String(decoding: data, as: UTF8.self).contains("data: "))
            }
        }
    }

    @Test func responsesInvalidSchemaFailsBeforeStreamingHead() async throws {
        let server = try await startServer()
        defer { Task { await server.shutdown() } }
        let formats: [[String: Any]] = [
            ["type": "json_schema"],
            ["type": "json_schema", "name": "bad", "schema": ["type": "string", "pattern": "[a-z]+"]],
            ["type": "unknown_format"],
        ]
        for format in formats {
            var request = URLRequest(url: URL(string: "http://\(server.host):\(server.port)/v1/responses")!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "model": "fake", "input": "answer", "stream": true, "text": ["format": format],
            ])
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = try #require(response as? HTTPURLResponse)
            #expect(http.statusCode == 400)
            #expect(http.value(forHTTPHeaderField: "Content-Type")?.contains("application/json") == true)
            let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let error = try #require(body["error"] as? [String: Any])
            #expect(error["code"] as? String == "invalid_request_error")
            #expect(!String(decoding: data, as: UTF8.self).contains("data: "))
        }
    }

    @Test func health_endpoint_returns_healthy_json() async throws {
        let server = try await startServer()
        defer { Task { await server.shutdown() } }

        let (data, resp) = try await URLSession.shared.data(
            from: URL(string: "http://\(server.host):\(server.port)/health")!
        )
        #expect((resp as? HTTPURLResponse)?.statusCode == 200)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(obj?["status"] as? String == "healthy")
    }

    @Test func root_endpoint_returns_banner() async throws {
        let server = try await startServer()
        defer { Task { await server.shutdown() } }

        let (data, resp) = try await URLSession.shared.data(
            from: URL(string: "http://\(server.host):\(server.port)/")!
        )
        #expect((resp as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self).contains("Osaurus Server is running"))
    }

    @Test func models_endpoint_returns_list() async throws {
        let server = try await startServer()
        defer { Task { await server.shutdown() } }

        let (data, resp) = try await URLSession.shared.data(
            from: URL(string: "http://\(server.host):\(server.port)/models")!
        )
        #expect((resp as? HTTPURLResponse)?.statusCode == 200)
        let modelsResponse = try JSONDecoder().decode(ModelsResponse.self, from: data)
        #expect(modelsResponse.object == "list")
        #expect(modelsResponse.data.count >= 0)

        // OpenAI-compatible alias.
        let (_, resp2) = try await URLSession.shared.data(
            from: URL(string: "http://\(server.host):\(server.port)/v1/models")!
        )
        #expect((resp2 as? HTTPURLResponse)?.statusCode == 200)
    }

    @Test func unknown_path_returns_404() async throws {
        let server = try await startServer()
        defer { Task { await server.shutdown() } }

        var request = URLRequest(url: URL(string: "http://\(server.host):\(server.port)/unknown")!)
        request.httpMethod = "POST"
        let (_, resp) = try await URLSession.shared.data(for: request)
        #expect((resp as? HTTPURLResponse)?.statusCode == 404)
    }

    // MARK: - Agent metadata resolution

    /// A paired remote peer addresses agent metadata by the agent's crypto
    /// address (the stable identity it knows), not the host-local UUID. The
    /// host must resolve that address via `AgentIdentityRegistry` so model
    /// discovery returns the real metadata instead of `invalid_agent_id`
    /// (which degraded the remote model picker to `["default"]`).
    @Test func getAgent_byCryptoAddress_resolvesMetadata() async throws {
        // Storage lock before the server lease: the streaming suite takes
        // them in that order, and the reverse deadlocks the parallel run.
        try await ChatHistoryTestStorage.run {
            let server = try await startServer()
            defer { Task { await server.shutdown() } }
            let hostAgentId = UUID()
            let address = "0xfeed000000000000000000000000000000000099"
            let agent = Agent(
                id: hostAgentId,
                name: "Metadata Peer",
                defaultModel: "fake-metadata-model",
                isBuiltIn: false,
                agentIndex: 0,
                agentAddress: address,
                autonomousExec: AutonomousExecConfig(enabled: false)
            )
            AgentManager.shared.add(agent)
            AgentIdentityRegistry.shared.update(
                addresses: [address],
                indices: [0],
                addressByAgentId: [hostAgentId: address]
            )
            defer {
                AgentIdentityRegistry.shared.update(addresses: [], indices: [], addressByAgentId: [:])
            }

            // Address resolves to this agent's metadata.
            let (data, resp) = try await URLSession.shared.data(
                from: URL(string: "http://\(server.host):\(server.port)/agents/\(address)")!
            )
            #expect((resp as? HTTPURLResponse)?.statusCode == 200)
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            #expect(obj?["id"] as? String == hostAgentId.uuidString)
            #expect(obj?["default_model"] as? String == "fake-metadata-model")
            #expect(obj?["description"] as? String == "")
            // A blank description is not an error state.
            #expect(obj?["description_required"] == nil)
            #expect(obj?["description_validation"] == nil)
            let (listData, listResponse) = try await URLSession.shared.data(
                from: URL(string: "http://\(server.host):\(server.port)/agents")!)
            #expect((listResponse as? HTTPURLResponse)?.statusCode == 200)
            let list = try JSONSerialization.jsonObject(with: listData) as? [String: Any]
            let rows = list?["agents"] as? [[String: Any]]
            let listed = rows?.first { $0["id"] as? String == hostAgentId.uuidString }
            #expect(listed != nil)
            #expect(listed?["description_required"] == nil)


            // An address with no registry mapping still fails closed.
            let unknown = "0xdead000000000000000000000000000000000000"
            let (badData, badResp) = try await URLSession.shared.data(
                from: URL(string: "http://\(server.host):\(server.port)/agents/\(unknown)")!
            )
            #expect((badResp as? HTTPURLResponse)?.statusCode == 400)
            #expect(String(decoding: badData, as: UTF8.self).contains("invalid_agent_id"))

            _ = await AgentManager.shared.delete(id: hostAgentId)
        }
    }

    /// A client only knows the chat defaults, so the Orchestrator's own
    /// configure-oriented ones go over the wire; other agents keep nil.
    @Test func clientQuickActions_sendsTheOrchestratorsDefaults() {
        let orchestrator = HTTPHandler.clientQuickActions(for: .default)
        #expect(orchestrator == AgentQuickAction.defaultConfigurationQuickActions)
        #expect(orchestrator?.isEmpty == false)

        let plain = Agent(id: UUID(), name: "Plain", description: "", isBuiltIn: false)
        #expect(HTTPHandler.clientQuickActions(for: plain) == nil)

        var hidden = Agent.default
        hidden.chatQuickActions = []
        #expect(HTTPHandler.clientQuickActions(for: hidden)?.isEmpty == true)
    }

    // MARK: - Test Server Bootstrap

    private struct TestServer {
        let group: MultiThreadedEventLoopGroup
        let channel: Channel
        let lease: HTTPServerTestLease
        let host: String
        let port: Int

        func shutdown() async {
            _ = try? await channel.close()
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                group.shutdownGracefully { _ in cont.resume() }
            }
            await lease.release()
        }
    }

    private func startServer() async throws -> TestServer {
        let config = ServerConfiguration.default
        let lease = await HTTPServerTestLock.shared.acquire()
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        do {
            let bootstrap = ServerBootstrap(group: group)
                .serverChannelOption(ChannelOptions.backlog, value: 256)
                .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
                .childChannelInitializer { channel in
                    channel.pipeline.configureHTTPServerPipeline().flatMap {
                        channel.pipeline.addHandler(
                            HTTPHandler(
                                configuration: config,
                                apiKeyValidator: .empty,
                                eventLoop: channel.eventLoop,
                                trustLoopback: true
                            )
                        )
                    }
                }
                .childChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
                .childChannelOption(ChannelOptions.socketOption(.tcp_nodelay), value: 1)

            let ch = try await bootstrap.bind(host: "127.0.0.1", port: 0).get()
            let port = ch.localAddress?.port ?? 0
            return TestServer(group: group, channel: ch, lease: lease, host: "127.0.0.1", port: port)
        } catch {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                group.shutdownGracefully { _ in cont.resume() }
            }
            await lease.release()
            throw error
        }
    }

    private struct RuntimeSettingsResponse: Decodable {
        let status: String
        let settings: VMLXServerRuntimeSettings
        let effects: RuntimeSettingsEffects?
    }

    private struct RuntimeSettingsEffects: Decodable {
        let loadedModelRefreshNeeded: Bool?
        let runtimeConfigInvalidated: Bool?
        let compiledDecodeRestartRequired: Bool?

        private enum CodingKeys: String, CodingKey {
            case loadedModelRefreshNeeded = "loaded_model_refresh_needed"
            case runtimeConfigInvalidated = "runtime_config_invalidated"
            case compiledDecodeRestartRequired = "compiled_decode_restart_required"
        }
    }

    private func putRuntimeSettings(
        _ settings: VMLXServerRuntimeSettings,
        server: TestServer
    ) async throws -> (Data, URLResponse) {
        var request = URLRequest(
            url: URL(string: "http://\(server.host):\(server.port)/admin/runtime-settings")!
        )
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(settings)
        return try await URLSession.shared.data(for: request)
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "osaurus-runtime-settings-endpoint-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    private func withOverriddenRuntimeSettingsDirectory(
        _ dir: URL,
        _ body: @MainActor @Sendable () async throws -> Void
    ) async throws {
        try await ServerConfigStoreTestLock.shared.run {
            let previous = ServerRuntimeSettingsStore.overrideDirectory
            ServerRuntimeSettingsStore.overrideDirectory = dir
            ServerRuntimeSettingsStore.invalidateSnapshot()
            defer {
                ServerRuntimeSettingsStore.overrideDirectory = previous
                ServerRuntimeSettingsStore.invalidateSnapshot()
                try? FileManager.default.removeItem(at: dir)
            }
            try await body()

        }
    }
}
