//
//  AgentTemplateLibraryTests.swift
//  OsaurusCoreTests
//
//  The Templates page's filter chips and its rows in the settings catalog.
//

import Foundation
import Testing

@testable import OsaurusCore

@MainActor
struct AgentTemplateLibraryTests {

    private let builtIn = AgentTemplate(name: "Cloud Agent", agent: AgentEntry(name: "Cloud Agent"))
    private let saved = AgentTemplate(name: "Inbox Desk", agent: AgentEntry(name: "Inbox Desk"))
    private let draft = AgentTemplate(name: "Scout", agent: AgentEntry(name: "Scout"))

    private var all: [AgentTemplate] { [builtIn, saved, draft] }
    private func isBuiltIn(_ t: AgentTemplate) -> Bool { t.id == builtIn.id }

    private func names(_ filter: AgentTemplateFilter) -> [String] {
        filter.apply(all, isBuiltIn: isBuiltIn).map(\.name)
    }

    @Test
    func filter_narrowsByChip() {
        #expect(names(.all) == ["Cloud Agent", "Inbox Desk", "Scout"])
        #expect(names(.builtIn) == ["Cloud Agent"])
        #expect(names(.yours) == ["Inbox Desk", "Scout"])
    }

    @Test
    func chips_carryLabelsAndHelp() {
        #expect(AgentTemplateFilter.allCases.map(\.label) == ["All", "Built-in", "Yours"])
        #expect(AgentTemplateFilter.allCases.allSatisfy { !$0.help.isEmpty })
    }

    @Test
    func catalog_coversTheNewControls() {
        for id in [
            "agents.templates.share", "agents.templates.shareAfterSave", "agents.templates.filter",
        ] {
            let entry = SettingsSearchIndex.entries.first { $0.id == id }
            #expect(entry?.tab == .agents, "\(id) missing from the catalog")
        }
    }
}
