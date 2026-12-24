//
//  PrefixHashTests.swift
//  osaurusTests
//

import Foundation
import NIOCore
import NIOEmbedded
import NIOHTTP1
import Testing

@testable import OsaurusCore

private struct CtxBox: @unchecked Sendable {
    let ctx: ChannelHandlerContext
}

private extension EmbeddedChannel {
    func testContext() throws -> ChannelHandlerContext {
        // Mark the embedded channel active so writers that (correctly) skip
        // writes on an inactive channel — e.g. `SSEResponseWriter`'s
        // backpressure-aware path guards on `channel.isActive` — actually
        // emit outbound parts under test. `connect` on an `EmbeddedChannel`
        // just flips it active without any real networking.
        if !self.isActive {
            try? self.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 0)).wait()
        }
        do {
            return try self.pipeline.context(handlerType: TestContextHandler.self).map { CtxBox(ctx: $0) }.wait().ctx
        } catch {
            try self.pipeline.addHandler(TestContextHandler()).wait()
            return try self.pipeline.context(handlerType: TestContextHandler.self).map { CtxBox(ctx: $0) }.wait().ctx
        }
    }
}

private final class TestContextHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
}

struct PrefixHashTests {

    private func fixtureTool(
        description: String,
        parameterDescription: String? = nil
    ) -> Tool {
        var pathSchema: [String: JSONValue] = ["type": .string("string")]
        if let parameterDescription {
            pathSchema["description"] = .string(parameterDescription)
        }
        return Tool(
            type: "function",
            function: ToolFunction(
                name: "mutable_context",
                description: description,
                parameters: .object([
                    "type": .string("object"),
                    "required": .array([.string("path")]),
                    "properties": .object([
                        "path": .object(pathSchema)
                    ]),
                ])
            )
        )
    }

    // MARK: - computePrefixHash

    @Test func staticPrefixCacheHintIncludesToolSchemaPayload() {
        let manifest = PromptManifest(sections: [
            .static(id: "platform", label: "Platform", content: "You are Osaurus.")
        ])
        let compact = fixtureTool(description: "Mutates context.")
        let full = fixtureTool(
            description: "Mutates context after validating the target path and replacement body.",
            parameterDescription: "Repository-relative path to mutate."
        )

        #expect(
            manifest.staticPrefixHash(tools: [compact])
                != manifest.staticPrefixHash(tools: [full])
        )
    }

    // MARK: - Canonical payload memoization (APPLE-MACOS-1QA)

    @Test func cachedCanonicalPayloadMatchesUncachedComputation() {
        let tool = fixtureTool(
            description: "Mutates context after validating the target path and replacement body.",
            parameterDescription: "Repository-relative path to mutate."
        )
        let first = tool.canonicalHashPayload()
        let second = tool.canonicalHashPayload()
        #expect(first == tool.computeCanonicalHashPayload())
        #expect(second == first)
    }

    @Test func canonicalPayloadCacheMissesOnSchemaChange() {
        let compact = fixtureTool(description: "Mutates context.")
        let full = fixtureTool(
            description: "Mutates context.",
            parameterDescription: "Repository-relative path to mutate."
        )
        _ = compact.canonicalHashPayload()
        #expect(full.canonicalHashPayload() == full.computeCanonicalHashPayload())
        #expect(full.canonicalHashPayload() != compact.canonicalHashPayload())
    }

    @Test func prefixHashChangesWhenSchemaChangesAfterWarmCache() {
        let manifest = PromptManifest(sections: [
            .static(id: "platform", label: "Platform", content: "You are Osaurus.")
        ])
        let before = fixtureTool(description: "Mutates context.")
        let after = fixtureTool(
            description: "Mutates context.",
            parameterDescription: "Repository-relative path to mutate."
        )
        let warmBefore = manifest.staticPrefixHash(tools: [before])
        _ = manifest.staticPrefixHash(tools: [before])
        #expect(manifest.staticPrefixHash(tools: [after]) != warmBefore)
        #expect(manifest.staticPrefixHash(tools: [before]) == warmBefore)
    }

    @Test func canonicalPayloadCacheKeyIncludesFullSchemaNotJustName() {
        let cache = ToolCanonicalPayloadCache()
        let a = Tool(
            type: "function",
            function: ToolFunction(
                name: "same_name",
                description: "Same.",
                parameters: .object(["type": .string("object"), "required": .array([.string("a")])])
            )
        )
        let b = Tool(
            type: "function",
            function: ToolFunction(
                name: "same_name",
                description: "Same.",
                parameters: .object(["type": .string("object"), "required": .array([.string("b")])])
            )
        )
        cache.store(Data("a".utf8), for: a)
        #expect(cache.payload(for: a) == Data("a".utf8))
        #expect(cache.payload(for: b) == nil)
    }

    @Test func canonicalPayloadCacheIsBounded() {
        let cache = ToolCanonicalPayloadCache()
        for i in 0..<(ToolCanonicalPayloadCache.maxEntries + 10) {
            let tool = Tool(
                type: "function",
                function: ToolFunction(name: "tool_\(i)", description: nil, parameters: nil)
            )
            cache.store(Data([UInt8(i % 256)]), for: tool)
        }
        #expect(cache.count <= ToolCanonicalPayloadCache.maxEntries)
    }

    // MARK: - SSE writeRole prefix_hash

    @Test func sseWriteRoleIncludesPrefixHash() async throws {
        let channel = EmbeddedChannel()
        let writer = SSEResponseWriter()
        let ctx = try channel.testContext()

        writer.writeHeaders(ctx, extraHeaders: nil)
        writer.writeRole(
            "assistant",
            model: "test-model",
            responseId: "resp-1",
            created: 0,
            prefixHash: "abc123deadbeef00",
            context: ctx
        )

        // Skip the head part
        _ = try channel.readOutbound(as: HTTPServerResponsePart.self)

        // Read the role chunk body
        guard let bodyPart = try channel.readOutbound(as: HTTPServerResponsePart.self) else {
            #expect(Bool(false), "expected body part for role chunk")
            return
        }
        if case .body(let ioData) = bodyPart {
            switch ioData {
            case .byteBuffer(var buffer):
                let text = buffer.readString(length: buffer.readableBytes) ?? ""
                #expect(text.contains("\"prefix_hash\""))
                #expect(text.contains("abc123deadbeef00"))
            default:
                #expect(Bool(false), "expected byteBuffer")
            }
        } else {
            #expect(Bool(false), "expected body part")
        }
    }

    @Test func sseWriteRoleOmitsPrefixHashWhenNil() async throws {
        let channel = EmbeddedChannel()
        let writer = SSEResponseWriter()
        let ctx = try channel.testContext()

        writer.writeHeaders(ctx, extraHeaders: nil)
        writer.writeRole(
            "assistant",
            model: "test-model",
            responseId: "resp-2",
            created: 0,
            prefixHash: nil,
            context: ctx
        )

        _ = try channel.readOutbound(as: HTTPServerResponsePart.self)

        guard let bodyPart = try channel.readOutbound(as: HTTPServerResponsePart.self) else {
            #expect(Bool(false), "expected body part for role chunk")
            return
        }
        if case .body(let ioData) = bodyPart {
            switch ioData {
            case .byteBuffer(var buffer):
                let text = buffer.readString(length: buffer.readableBytes) ?? ""
                // When nil, prefix_hash should either be absent or encoded as null
                let hasNonNullHash = text.contains("\"prefix_hash\"") && !text.contains("\"prefix_hash\":null")
                #expect(!hasNonNullHash, "prefix_hash should be absent or null when nil")
            default:
                #expect(Bool(false), "expected byteBuffer")
            }
        } else {
            #expect(Bool(false), "expected body part")
        }
    }

    @Test func sseContentChunkDoesNotIncludePrefixHash() async throws {
        let channel = EmbeddedChannel()
        let writer = SSEResponseWriter()
        let ctx = try channel.testContext()

        writer.writeHeaders(ctx, extraHeaders: nil)
        writer.writeContent(
            "Hello",
            model: "test-model",
            responseId: "resp-3",
            created: 0,
            context: ctx
        )

        _ = try channel.readOutbound(as: HTTPServerResponsePart.self)

        guard let bodyPart = try channel.readOutbound(as: HTTPServerResponsePart.self) else {
            #expect(Bool(false), "expected body part for content chunk")
            return
        }
        if case .body(let ioData) = bodyPart {
            switch ioData {
            case .byteBuffer(var buffer):
                let text = buffer.readString(length: buffer.readableBytes) ?? ""
                // Content chunks should not have a non-null prefix_hash
                let hasNonNullHash = text.contains("\"prefix_hash\"") && !text.contains("\"prefix_hash\":null")
                #expect(!hasNonNullHash)
            default:
                #expect(Bool(false), "expected byteBuffer")
            }
        } else {
            #expect(Bool(false), "expected body part")
        }
    }
}
