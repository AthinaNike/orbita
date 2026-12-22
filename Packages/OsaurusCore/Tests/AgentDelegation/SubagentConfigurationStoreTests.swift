//
//  SubagentConfigurationStoreTests.swift
//  osaurusTests
//
//  Persistence coverage for the local delegate/image-job settings store.
//

import Foundation
import Testing

@testable import OsaurusCore

@Suite("Agent delegation configuration store", .serialized)
struct SubagentConfigurationStoreTests {
    @Test("missing file snapshots to defaults")
    func missingFileSnapshotsToDefaults() async throws {
        let lease = await acquireSubagentStoreSandbox("agent-delegation-store")
        defer { lease.release() }

        #expect(SubagentConfigurationStore.load() == nil)
        #expect(SubagentConfigurationStore.snapshot() == .default)
    }

    @Test("main-chat spawn policy survives a store reload")
    func mainChatSpawnPolicySurvivesReload() async throws {
        let lease = await acquireSubagentStoreSandbox("main-chat-spawn-policy")
        defer { lease.release() }
        let researcherID = UUID(uuidString: "30000000-0000-4000-8000-000000000001")!
        let coderID = UUID(uuidString: "30000000-0000-4000-8000-000000000002")!

        let config = SubagentConfiguration(
            spawnableAgentIDs: [researcherID, coderID],
            permissionDefaults: SubagentPermissionDefaults(
                policies: [SubagentCapabilityRegistry.spawn.id: .alwaysAllow]
            ),
            budgets: SubagentBudgets(
                maxDelegateTokens: 4096,
                maxDelegateTurns: 4,
                maxElapsedSeconds: 300,
                maxParallelSpawns: 5
            ),
            subagentModelOverrides: [
                SubagentCapabilityRegistry.spawn.id: "local/orchestrator-helper"
            ]
        )

        SubagentConfigurationStore.save(config)
        SubagentConfigurationStore.flushPendingWrites()
        SubagentConfigurationStore.invalidateSnapshot()

        let reloaded = SubagentConfigurationStore.snapshot()
        #expect(reloaded.spawnableAgentIDs == [researcherID, coderID])
        #expect(
            reloaded.permissionDefaults.policy(for: SubagentCapabilityRegistry.spawn.id)
                == .alwaysAllow
        )
        #expect(reloaded.budgets.maxDelegateTokens == 4096)
        #expect(reloaded.budgets.maxDelegateTurns == 4)
        #expect(reloaded.budgets.maxElapsedSeconds == 300)
        #expect(reloaded.budgets.maxParallelSpawns == 5)
        #expect(
            reloaded.subagentModelOverrides[SubagentCapabilityRegistry.spawn.id]
                == "local/orchestrator-helper"
        )
    }

    @Test("shared fan-out changes invalidate every launcher authority")
    func sharedFanOutAdvancesSharedAuthority() async {
        let lease = await acquireSubagentStoreSandbox("shared-spawn-fan-out-authority")
        defer { lease.release() }

        SubagentConfigurationStore.save(.default)
        let before = SubagentConfigurationStore.snapshotWithSpawnAuthorityRevisions()
        SubagentConfigurationStore.mutate { configuration in
            configuration.budgets.maxParallelSpawns =
                before.configuration.budgets.maxParallelSpawns + 1
        }
        let after = SubagentConfigurationStore.snapshotWithSpawnAuthorityRevisions()

        #expect(after.spawnSharedRevision == before.spawnSharedRevision &+ 1)
        #expect(after.spawnDefaultRevision == before.spawnDefaultRevision &+ 1)
    }

    @Test("external notification hydration is a no-op store commit")
    func externalHydrationDoesNotEchoSave() async {
        let lease = await acquireSubagentStoreSandbox(
            "agent-delegation-editor-hydration"
        )
        defer { lease.release() }

        var permissions = SubagentPermissionDefaults()
        permissions.setPolicy(
            .ask,
            for: SubagentCapabilityRegistry.spawn.id
        )
        SubagentConfigurationStore.save(
            SubagentConfiguration(
                permissionDefaults: permissions,
                budgets: SubagentBudgets(maxParallelSpawns: 2)
            )
        )
        let loadedBaseline = SubagentConfigurationStore.snapshot()

        let latest = SubagentConfigurationStore.mutate { live in
            live.permissionDefaults.setPolicy(
                .alwaysAllow,
                for: SubagentCapabilityRegistry.spawn.id
            )
        }
        let reconciled = SubagentConfiguration.mergingEditorSnapshot(
            loadedBaseline,
            loadedBaseline: loadedBaseline,
            live: latest
        )
        #expect(reconciled == latest)

        // SwiftUI's notification assignment triggers its onChange handler.
        // Saving that already-hydrated value against the new baseline must not
        // publish another revision/notification/write.
        let revisionBeforeHydrationSave = SubagentConfigurationStore.revision()
        let canonical = SubagentConfigurationStore.saveEditorSnapshot(
            reconciled,
            loadedBaseline: latest
        )
        #expect(canonical == latest)
        #expect(
            SubagentConfigurationStore.revision()
                == revisionBeforeHydrationSave
        )
    }

    @Test("stale global editor cannot erase concurrent Always Allow")
    func staleEditorPreservesConcurrentAlwaysAllow() async {
        let lease = await acquireSubagentStoreSandbox(
            "agent-delegation-editor-always-allow"
        )
        defer { lease.release() }

        var permissions = SubagentPermissionDefaults()
        permissions.setPolicy(
            .ask,
            for: SubagentCapabilityRegistry.spawn.id
        )
        SubagentConfigurationStore.save(
            SubagentConfiguration(
                permissionDefaults: permissions,
                budgets: SubagentBudgets(maxParallelSpawns: 2)
            )
        )
        let loadedBaseline = SubagentConfigurationStore.snapshot()
        var staleEditor = loadedBaseline
        staleEditor.budgets = SubagentBudgets(maxParallelSpawns: 5)

        SubagentConfigurationStore.mutate { live in
            live.permissionDefaults.setPolicy(
                .alwaysAllow,
                for: SubagentCapabilityRegistry.spawn.id
            )
        }
        let saved = SubagentConfigurationStore.saveEditorSnapshot(
            staleEditor,
            loadedBaseline: loadedBaseline
        )
        #expect(saved.budgets.maxParallelSpawns == 5)
        #expect(
            saved.permissionDefaults.policy(
                for: SubagentCapabilityRegistry.spawn.id
            ) == .alwaysAllow
        )

        SubagentConfigurationStore.flushPendingWrites()
        SubagentConfigurationStore.invalidateSnapshot()
        let reloaded = SubagentConfigurationStore.snapshot()
        #expect(reloaded.budgets.maxParallelSpawns == 5)
        #expect(
            reloaded.permissionDefaults.policy(
                for: SubagentCapabilityRegistry.spawn.id
            ) == .alwaysAllow
        )
    }

    private func makeSandbox() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("osaurus-agent-delegation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

private actor ColdSnapshotStartGate {
    private let expectedArrivals: Int
    private var arrivals = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(expectedArrivals: Int) {
        self.expectedArrivals = expectedArrivals
    }

    func arriveAndWait() async {
        arrivals += 1
        if arrivals == expectedArrivals {
            let pending = waiters
            waiters.removeAll()
            for waiter in pending {
                waiter.resume()
            }
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }
}
