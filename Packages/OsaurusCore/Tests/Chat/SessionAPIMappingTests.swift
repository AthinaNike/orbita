//
//  SessionAPIMappingTests.swift
//  OsaurusCoreTests
//
//  Mapping the Mac's stored chat sessions onto the JSON the Osaurus Connect
//  phone reads (`GET /sessions`, `GET /sessions/{id}`).
//

import Foundation
import Testing

@testable import OsaurusCore

struct SessionAPIMappingTests {
    @Test func queryItemsParsesFiltersAndDecodesPercentEscapes() {
        let items = HTTPHandler.queryItems(from: "/sessions?agent_id=ABC&limit=25&title=hello%20there")
        #expect(items["agent_id"] == "ABC")
        #expect(items["limit"] == "25")
        #expect(items["title"] == "hello there")
        #expect(HTTPHandler.queryItems(from: "/sessions").isEmpty)
    }

    @Test func toolResultTurnsAreFoldedAway() {
        let turn = ChatTurnData(role: .tool, content: "raw result", toolCallId: "call-1")
        #expect(HTTPHandler.turn(for: turn) == nil)
    }

    @Test func summaryCarriesTheHistoryListFields() {
        let session = ChatSessionData(
            title: "Bitcoin price",
            selectedModel: "qwen3",
            turns: [],
            pinned: true
        )
        let dto = HTTPHandler.summary(for: session)
        #expect(dto.id == session.id.uuidString)
        #expect(dto.title == "Bitcoin price")
        #expect(dto.selected_model == "qwen3")
        #expect(dto.pinned)
        #expect(!dto.archived)
        #expect(dto.source == "chat")
    }
}
