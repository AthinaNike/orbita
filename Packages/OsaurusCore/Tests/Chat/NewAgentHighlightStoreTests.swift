//
//  NewAgentHighlightStoreTests.swift
//  osaurusTests
//
//  The chat sidebar marks agents that appeared during this app run until
//  the user opens them once. The store is diff-based over the agent
//  sources; these tests pin the baseline / diff / seen rules on a detached
//  store so no live manager is involved.
//

import Foundation
import Testing

@testable import OsaurusCore

@Suite
struct NewItemTrackerTests {
    @Test("the first observation is the baseline, later arrivals are new")
    func baselineThenDiff() {
        var tracker = NewItemTracker<String>()
        tracker.observe(["a", "b"])
        #expect(tracker.newKeys.isEmpty)

        tracker.observe(["a", "b", "c"])
        #expect(tracker.newKeys == ["c"])

        // Re-publishing the same list changes nothing.
        tracker.observe(["a", "b", "c"])
        #expect(tracker.newKeys == ["c"])
    }

    @Test("a removed item is no longer new, and is not new again if it comes back")
    func removalClearsNew() {
        var tracker = NewItemTracker<String>()
        tracker.observe(["a"])
        tracker.observe(["a", "b"])
        #expect(tracker.newKeys == ["b"])

        tracker.observe(["a"])
        #expect(tracker.newKeys.isEmpty)

        tracker.observe(["a", "b"])
        #expect(tracker.newKeys.isEmpty)
    }

    @Test("treatAllAsNew makes the first observation a change over an empty baseline")
    func treatAllAsNewOnFirstObservation() {
        var tracker = NewItemTracker<String>()
        tracker.observe(["x"], treatAllAsNew: true)
        #expect(tracker.newKeys == ["x"])

        // Only the first observation is affected by the flag.
        tracker.observe(["x", "y"], treatAllAsNew: true)
        #expect(tracker.newKeys == ["x", "y"])
    }

    @Test("markSeen removes one key and keeps the rest")
    func markSeen() {
        var tracker = NewItemTracker<Int>()
        tracker.observe([1])
        tracker.observe([1, 2, 3])
        tracker.markSeen(2)
        #expect(tracker.newKeys == [3])

        // Seen stays seen on later publishes.
        tracker.observe([1, 2, 3])
        #expect(tracker.newKeys == [3])
    }
}

@Suite
@MainActor
struct NewAgentHighlightStoreTests {
    @Test("local agents created after baseline are new until opened")
    func localAgents() {
        let store = NewAgentHighlightStore(detached: ())
        let existing = UUID()
        let created = UUID()

        store.observeLocalAgents([existing])
        #expect(store.newLocalAgentIds.isEmpty)

        store.observeLocalAgents([existing, created])
        #expect(store.isNew(localAgentId: created))
        #expect(!store.isNew(localAgentId: existing))

        store.markSeen(localAgentId: created)
        #expect(!store.isNew(localAgentId: created))
        #expect(store.newLocalAgentIds.isEmpty)
    }

}
