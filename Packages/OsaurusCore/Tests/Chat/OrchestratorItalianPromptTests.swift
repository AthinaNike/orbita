//
//  OrchestratorItalianPromptTests.swift
//  OsaurusCoreTests
//
//  The Italian VEGA persona and Team section must route exactly like the
//  English ones: the same backticked tool and argument names, in every
//  exposure. Only the prose is translated.
//

import Foundation
import Testing

@testable import OsaurusCore

@Suite(.serialized)
@MainActor
struct OrchestratorItalianPromptTests {

    private static let exposures: [DefaultAgentSystemPromptBuilder.Exposure] = [
        .init(folderBound: false, runWorkflowAvailable: false),
        .init(folderBound: true, runWorkflowAvailable: false),
        .init(folderBound: false, runWorkflowAvailable: true),
        .init(folderBound: false, runWorkflowAvailable: true, ownFolderAgents: ["Coder"]),
        .init(folderBound: false, runWorkflowAvailable: true, ownFolderAgents: ["Coder", "Writer", "Planner"]),
        .full,
    ]

    /// Every backticked token, in order, so a translation cannot drop, add
    /// or rename a tool or argument.
    private static func backticked(_ text: String) -> [String] {
        text.components(separatedBy: "`").enumerated().filter { $0.offset % 2 == 1 }
            .map { $0.element.replacingOccurrences(of: "il messaggio dell'utente", with: "the user's message") }
    }

    @Test
    func italianPersonaNamesTheSameToolsAsEnglish() {
        DefaultAgentSystemPromptBuilder._resetForTests()
        defer { DefaultAgentSystemPromptBuilder._resetForTests() }
        for compact in [false, true] {
            for exposure in Self.exposures {
                let english = DefaultAgentSystemPromptBuilder.render(
                    compact: compact, exposure: exposure, italian: false)
                let italian = DefaultAgentSystemPromptBuilder.render(
                    compact: compact, exposure: exposure, italian: true)
                #expect(italian != english)
                #expect(italian.contains("Sei VEGA"))
                #expect(Self.backticked(italian) == Self.backticked(english), "\(compact) \(exposure)")
                for name in exposure.ownFolderAgents {
                    #expect(italian.contains(name))
                }
            }
        }
        let off = DefaultAgentSystemPromptBuilder.render(toolsAvailable: false, italian: true)
        #expect(off.contains("gli strumenti non sono disponibili"))
        #expect(Self.backticked(off).isEmpty)
    }

    @Test
    func italianTeamSectionKeepsTheSameShape() throws {
        let doc = { (name: String) in
            RoutableWorkflowDoc(id: UUID().uuidString, name: name, summary: "Summary.", kind: .wrapper)
        }
        let workflows = (0 ..< 20).map {
            RoutableWorkflowDoc(id: UUID().uuidString, name: "Flow \($0)", summary: "", kind: .installed)
        }
        for team in [
            OrchestratorTeam(workers: [doc("Research")]),
            OrchestratorTeam(agents: [doc("Planner")], workers: [doc("Research")], workflows: workflows),
        ] {
            let english = try #require(SystemPromptTemplates.orchestratorTeam(team, italian: false))
            let italian = try #require(SystemPromptTemplates.orchestratorTeam(team, italian: true))
            #expect(italian.hasPrefix("## Squadra"))
            #expect(Self.backticked(italian) == Self.backticked(english))
            #expect(italian.components(separatedBy: "\n").count == english.components(separatedBy: "\n").count)
        }
        let none = try #require(SystemPromptTemplates.orchestratorTeam(OrchestratorTeam(workers: [doc("Research")]), italian: true))
        #expect(none.contains("Crea agenti iniziali"))
    }
}
