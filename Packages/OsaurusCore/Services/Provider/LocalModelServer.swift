//
//  LocalModelServer.swift
//  osaurus
//
//  Gets Ollama on this Mac answering before a workflow step calls a model it
//  serves: a run started by a schedule finds nobody there to open it. Opens
//  the Ollama app when it is installed and closed, waits until it answers,
//  and reconnects its provider. Best effort: when it stays down, the step's
//  own call reports why.
//

import AppKit
import Foundation

@MainActor
enum LocalModelServer {
    static let bundleIdentifier = "com.electron.ollama"
    static let startLimit: TimeInterval = 45

    /// What the wait talks to, injectable for tests.
    struct Runtime {
        var answers: (RemoteProvider) async -> Bool
        /// Whether Ollama is running or was opened, so waiting can help.
        var open: () async -> Bool
        var reconnect: (RemoteProvider) async -> Void

        static let live = Runtime(
            answers: { await LocalModelServer.answers($0) },
            open: { await LocalModelServer.open() },
            reconnect: { await LocalModelServer.reconnect($0) })
    }

    static func ensureRunning(forModel model: String) async {
        guard !RuntimeEnvironment.isUnderTests else { return }
        await ensureRunning(forModel: model, limit: startLimit, runtime: .live)
    }

    static func ensureRunning(
        forModel model: String, limit: TimeInterval, poll: Duration = .seconds(1), runtime: Runtime
    ) async {
        guard let provider = RemoteProviderManager.shared.configuredProvider(forModel: model), provider.enabled,
            OllamaModelCatalog.isLocalOllama(provider)
        else { return }
        if await !runtime.answers(provider) {
            guard await runtime.open() else { return }
            let deadline = Date().addingTimeInterval(limit)
            while await !runtime.answers(provider) {
                guard Date() < deadline, !Task.isCancelled else { return }
                try? await Task.sleep(for: poll)
            }
        }
        await runtime.reconnect(provider)
    }

    // MARK: - Live

    private static func answers(_ provider: RemoteProvider) async -> Bool {
        guard let url = OllamaModelCatalog.ollamaRootURL(for: provider)?.appendingPathComponent("api/version")
        else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        guard let (_, response) = try? await GlobalProxySettings.sharedSession().data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    private static func open() async -> Bool {
        let workspace = NSWorkspace.shared
        if workspace.runningApplications.contains(where: { $0.bundleIdentifier == bundleIdentifier }) { return true }
        guard let url = workspace.urlForApplication(withBundleIdentifier: bundleIdentifier) else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        return (try? await workspace.openApplication(at: url, configuration: config)) != nil
    }

    /// Connects the provider when it has no live service. One already
    /// connecting is waited for by the call itself.
    private static func reconnect(_ provider: RemoteProvider) async {
        let manager = RemoteProviderManager.shared
        guard manager.service(for: provider.id) == nil, manager.providerStates[provider.id]?.isConnecting != true
        else { return }
        try? await manager.connect(providerId: provider.id)
    }
}
