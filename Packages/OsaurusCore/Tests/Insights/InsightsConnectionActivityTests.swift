//
//  InsightsConnectionActivityTests.swift
//  osaurusTests
//
//  Pins `RequestLog`'s connection attribution (`RequestConnectionInfo`:
//  provider, transport, mode, and the access key of inbound traffic).
//

import Foundation
import Testing

@testable import OsaurusCore

@MainActor
@Suite("Insights connection activity", .serialized)
struct InsightsConnectionActivityTests {

    // MARK: - RequestConnectionInfo / RequestLog plumbing

    @Test func requestLog_dropsEmptyConnectionInfo() {
        let log = RequestLog(
            source: .chatUI,
            method: "POST",
            path: "/chat/completions",
            statusCode: 200,
            durationMs: 10,
            connection: RequestConnectionInfo()
        )
        // An all-nil connection is normalized to nil so the Insights detail
        // pane doesn't render an empty "Connection" section.
        #expect(log.connection == nil)
    }

    @Test func requestLog_keepsPopulatedConnectionInfo() {
        let providerId = UUID()
        let log = RequestLog(
            source: .chatUI,
            method: "POST",
            path: "/agents/addr/run",
            statusCode: 200,
            durationMs: 10,
            connection: RequestConnectionInfo(
                providerId: providerId,
                remoteEndpoint: "https://relay/agents/addr/run",
                transport: .secureChannel,
                mode: .remoteAgentRun
            )
        )
        #expect(log.connection?.providerId == providerId)
        #expect(log.connection?.mode == .remoteAgentRun)
        #expect(log.connection?.transport == .secureChannel)
    }
}
