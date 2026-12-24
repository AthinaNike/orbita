// Copyright © 2026 osaurus.

import Foundation
import Testing

/// Source-level pins for the shared Spawn editor (Settings → Agents →
/// Delegation and the custom-agent sheet). These guard the simplified delegation
/// surface: one `spawn_agent` tool, agents as the only
/// targets, Always Allow as the local default, and stale pool entries
/// pruned instead of rendered as "Unavailable".
@Suite("Spawn configuration UI source")
struct SpawnConfigurationUISourceTests {
    private static func packageRoot() -> URL {
        let here = URL(fileURLWithPath: #filePath)
        var cursor = here.deletingLastPathComponent()  // Agent/
        cursor.deleteLastPathComponent()  // Tests/
        return cursor.deletingLastPathComponent()  // OsaurusCore/
    }

    private static func source(_ relativePath: String) throws -> String {
        let url = packageRoot().appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test("custom agents and main chat reuse one Spawn editor")
    func sharedEditorIsUsedByBothSurfaces() throws {
        let agents = try Self.source("Views/Agent/AgentsView.swift")
        let settings = try Self.source("Views/Settings/SubagentSettingsSection.swift")
        let editor = try Self.source("Views/Agent/SpawnConfigurationEditor.swift")

        #expect(agents.components(separatedBy: "SpawnConfigurationEditor(").count - 1 == 1)
        #expect(settings.components(separatedBy: "SpawnConfigurationEditor(").count - 1 == 1)
        #expect(settings.contains(#"title: "Subagents""#))
        #expect(settings.contains(#"anchorId: "settings.agents.delegation.mainChat""#))
        // Labels converge on "subagent" / "delegate"; "Spawn" survives only
        // in tool ids.
        #expect(!settings.contains(#"label: "Main Chat Spawn""#))
        #expect(editor.contains(#"Text("Allowed subagents", bundle: .module)"#))
        #expect(editor.contains(#"SettingsFieldLabel("Allowed agents")"#))
        #expect(editor.contains(#"title: "Limits""#))
        #expect(editor.contains(#"title: "Max output tokens per subagent""#))
        #expect(editor.contains(#"title: "Max turns per subagent""#))
        #expect(editor.contains(#"title: "Time limit per subagent (seconds)""#))
        #expect(editor.contains(#"title: "Max subagents at once""#))
        #expect(editor.contains(#"keyPath: \.maxParallelSpawns"#))

        // Bare-model workers and their tool-access switch are gone: the
        // worker IS the agent, with its own tools and Working Folder.
        #expect(!editor.contains(#"SettingsFieldLabel("Allowed models")"#))
        #expect(!editor.contains("maxToolCalls"))
        #expect(!editor.contains("Let model subagents read files"))
        #expect(!editor.contains("SpawnToolAccess"))
        #expect(editor.contains("Agents with their own Working Folder read and write files there."))
        #expect(editor.contains("inherit the Orchestrator's Working Folder for the run"))
    }

    @Test("starter agents and Always Allow are the out-of-the-box path")
    func starterAgentsAndDefaultPermission() throws {
        let editor = try Self.source("Views/Agent/SpawnConfigurationEditor.swift")

        #expect(editor.contains(#".tertiary, "Create starter agents""#))
        #expect(editor.contains("TeamSeeder.createTeam("))
        #expect(editor.contains("Always Allow is the default"))
    }

    @Test("shared global editors use revision-safe three-way store saves")
    func globalEditorsDoNotReplaceStaleSharedSnapshots() throws {
        let paths = [
            "Views/Settings/DelegationSettingsView.swift",
            "Views/ImageGeneration/ImageGenerationView.swift",
        ]

        for path in paths {
            let source = try Self.source(path)
            #expect(source.contains("Baseline"))
            #expect(source.contains("SubagentConfigurationStore.saveEditorSnapshot("))
            #expect(source.contains("loadedBaseline:"))
            #expect(source.contains("SubagentConfiguration.mergingEditorSnapshot("))
            #expect(!source.contains("SubagentConfigurationStore.save(newValue)"))
        }
    }

    @Test("turning custom-agent Spawn off does not erase its configured pool")
    func disabledSpawnKeepsConfiguredPolicyInSavePath() throws {
        let agents = try Self.source("Views/Agent/AgentsView.swift")

        #expect(agents.contains("spawnableAgentIDs: spawnableAgentIDs"))
        #expect(!agents.contains("spawnableModelNames"))
        #expect(!agents.contains("spawnDelegationEnabled ? spawnableAgentIDs : []"))
        #expect(!agents.contains("Persist the allow-lists only while spawn is on"))
    }

    @Test("stale pool entries are pruned, not rendered as Unavailable")
    func staleAgentRowsArePruned() throws {
        let editor = try Self.source("Views/Agent/SpawnConfigurationEditor.swift")

        // Local agents: only ids with a live agent render.
        #expect(
            editor.contains(
                "let selected = spawnableAgentIDs.filter { id in agentCandidates.contains { $0.id == id } }"
            )
        )
        #expect(!editor.contains("Configured agents marked unavailable can still be removed."))
        // The remote-target index survives only for the Advanced
        // model-override picker; the per-model pool is gone.
        #expect(!editor.contains("migrateLegacyRemoteSelections()"))
        #expect(!editor.contains("setModel("))
    }
}
