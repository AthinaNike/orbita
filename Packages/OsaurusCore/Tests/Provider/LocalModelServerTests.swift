//
//  LocalModelServerTests.swift
//  OsaurusCoreTests
//
//  A workflow step whose model Ollama serves on this Mac waits for Ollama to
//  start, and a Mac without internet still reaches it.
//

import Foundation
import Testing

@testable import OsaurusCore

@Suite(.serialized)
@MainActor
struct LocalModelServerTests {
    private final class Calls {
        var probes = 0
        var opened = 0
        var reconnected = 0
    }

    private func runtime(_ calls: Calls, answersAfter: Int, opens: Bool = true) -> LocalModelServer.Runtime {
        .init(
            answers: { _ in
                calls.probes += 1
                return calls.probes > answersAfter
            },
            open: {
                calls.opened += 1
                return opens
            },
            reconnect: { _ in calls.reconnected += 1 })
    }

    private func withProvider(
        host: String, port: Int?, _ body: @MainActor @Sendable (RemoteProviderManager, RemoteProvider) async -> Void
    ) async {
        await RemoteProviderTestLock.shared.run {
            let manager = RemoteProviderManager.shared
            manager._testRemoveProviders(ids: [])
            let provider = RemoteProvider(name: "wake-test", host: host, port: port)
            _ = manager._testInstallConnectedProvider(provider, discoveredModels: ["m"], installService: true)
            await body(manager, provider)
            manager._testRemoveProviders(ids: [provider.id])
        }
    }

    @Test func closedOllama_isOpenedAndWaitedFor() async {
        await withProvider(host: "localhost", port: 11434) { _, _ in
            let calls = Calls()
            await LocalModelServer.ensureRunning(
                forModel: "wake-test/m", limit: 5, poll: .milliseconds(1), runtime: runtime(calls, answersAfter: 3))
            #expect(calls.opened == 1)
            #expect(calls.reconnected == 1)
        }
    }

    @Test func runningOllama_isNotOpened() async {
        await withProvider(host: "localhost", port: 11434) { _, _ in
            let calls = Calls()
            await LocalModelServer.ensureRunning(
                forModel: "wake-test/m", limit: 5, runtime: runtime(calls, answersAfter: 0))
            #expect(calls.opened == 0)
            #expect(calls.reconnected == 1)
        }
    }

    @Test func ollamaThatCannotOpen_isNotWaitedFor() async {
        await withProvider(host: "localhost", port: 11434) { _, _ in
            let calls = Calls()
            await LocalModelServer.ensureRunning(
                forModel: "wake-test/m", limit: 5, runtime: runtime(calls, answersAfter: 9, opens: false))
            #expect(calls.probes == 1)
            #expect(calls.reconnected == 0)
        }
    }

    @Test func cloudProvider_isLeftAlone() async {
        await withProvider(host: "api.example.invalid", port: nil) { _, _ in
            let calls = Calls()
            await LocalModelServer.ensureRunning(
                forModel: "wake-test/m", limit: 5, runtime: runtime(calls, answersAfter: 0))
            #expect(calls.probes == 0)
        }
    }

    @Test func withoutInternet_modelsOnThisMacStay_andCloudOnesGo() async {
        await withProvider(host: "localhost", port: 11434) { manager, local in
            let cloud = RemoteProvider(name: "wake-cloud", host: "api.example.invalid")
            _ = manager._testInstallConnectedProvider(cloud, discoveredModels: ["c"], installService: true)
            manager.handleNetworkPathUpdate(satisfied: false)
            #expect(manager.isOffline)
            #expect(manager.connectedServices().count == 1)
            #expect(manager.cachedAvailableModels().map(\.providerId) == [local.id])
            #expect(manager.connectedSpawnModelTargetIndex().target(forStoredId: "wake-test/m") != nil)
            #expect(await manager.awaitService(forModel: "wake-test/m", limit: 1) == nil)
            #expect(await manager.awaitService(forModel: "wake-cloud/c", limit: 1)?.reason == .offline)
            manager._testRemoveProviders(ids: [cloud.id])
        }
    }
}
