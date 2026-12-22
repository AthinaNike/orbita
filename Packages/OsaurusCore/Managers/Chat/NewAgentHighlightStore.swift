//
//  NewAgentHighlightStore.swift
//  osaurus
//
//  "This agent is new" state for the chat sidebar. An agent that appears
//  after the app (well, this store) first saw the agent list — created in
//  Settings or onboarding, applied from a config, imported from a bundle,
//  or restored from a backup — is highlighted in the sidebar until
//  the user opens it once. Nothing is persisted: on the next launch every
//  agent is simply an existing agent again.
//
//  Detection is diff-based rather than hooked into each creation path so a
//  new path (or a path that skips `.agentAdded`) can't forget to flag.
//

import Combine
import Foundation

/// Pure "what appeared since the baseline" bookkeeping. The first observation establishes the baseline
/// (those keys are not new); every key that shows up later is new until
/// marked seen.
struct NewItemTracker<Key: Hashable> {
    private(set) var known: Set<Key>?
    private(set) var newKeys: Set<Key> = []

    /// Fold in the current full key set.
    ///
    /// - Parameter treatAllAsNew: when the baseline is not yet established,
    ///   `true` means an earlier (unobserved) load already happened, so
    ///   this emission is a change on top of an empty baseline rather than
    ///   the baseline itself.
    mutating func observe(_ keys: Set<Key>, treatAllAsNew: Bool = false) {
        guard let baseline = known else {
            known = treatAllAsNew ? [] : keys
            if treatAllAsNew { newKeys = keys }
            return
        }
        let appeared = keys.subtracting(baseline)
        newKeys.formUnion(appeared)
        // Something removed can't be new any more; if it comes back with
        // the same key it is a reappearance, not a creation.
        newKeys.formIntersection(keys)
        known = baseline.union(keys)
    }

    mutating func markSeen(_ key: Key) {
        newKeys.remove(key)
    }
}

@MainActor
final class NewAgentHighlightStore: ObservableObject {
    static let shared = NewAgentHighlightStore()

    /// Local agents (`AgentManager.agents`) that appeared after baseline.
    @Published private(set) var newLocalAgentIds: Set<UUID> = []
    private var localTracker = NewItemTracker<UUID>()
    private var cancellables: Set<AnyCancellable> = []

    private init() {
        // `$agents` replays the current list on subscription: that first
        // value is the baseline.
        AgentManager.shared.$agents
            .sink { [weak self] agents in
                self?.observeLocalAgents(Set(agents.map(\.id)))
            }
            .store(in: &cancellables)
    }

    /// Test seam: a store with no live subscriptions.
    init(detached: Void) {}

    // MARK: - Observation (also the test seams)

    func observeLocalAgents(_ ids: Set<UUID>) {
        localTracker.observe(ids)
        publishLocal()
    }

    // MARK: - Queries

    func isNew(localAgentId id: UUID) -> Bool {
        newLocalAgentIds.contains(id)
    }

    // MARK: - Seen

    func markSeen(localAgentId id: UUID) {
        guard newLocalAgentIds.contains(id) else { return }
        localTracker.markSeen(id)
        publishLocal()
    }

    // MARK: - Publish

    private func publishLocal() {
        let next = localTracker.newKeys
        if next != newLocalAgentIds { newLocalAgentIds = next }
    }
}
