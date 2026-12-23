import Foundation
import os

/// Thread-safe cache of per-model capabilities discovered from Ollama's
/// `POST /api/show` endpoint (`capabilities: ["completion", "tools", "thinking", "vision"]`)
/// for both the Ollama preset (`localhost:11434/v1`) and custom OpenAI-compatible
/// providers pointing at an Ollama server (e.g. `127.0.0.1:11434/v1`).
enum OllamaModelCatalog {
    private static let box = OSAllocatedUnfairLock<[UUID: [String: Set<String>]]>(initialState: [:])

    static func replace(providerId: UUID, capabilitiesByModel: [String: Set<String>]) {
        let normalized = Dictionary(
            capabilitiesByModel.map { ($0.key.lowercased(), Set($0.value.map { $0.lowercased() })) },
            uniquingKeysWith: { first, _ in first }
        )
        box.withLock { $0[providerId] = normalized }
    }

    static func remove(providerId: UUID) {
        box.withLock { _ = $0.removeValue(forKey: providerId) }
        runningContexts.withLock { _ = $0.removeValue(forKey: providerId) }
    }

    static func removeAll() {
        box.withLock { $0 = [:] }
        runningContexts.withLock { $0 = [:] }
    }

    // MARK: - Context Ollama really runs with

    /// Context length each model was last loaded with, from `GET /api/ps`.
    /// `/v1/models` does not report it and `/api/show` only gives the model's
    /// maximum, not the value set in Ollama.
    private static let runningContexts = OSAllocatedUnfairLock<[UUID: [String: Int]]>(initialState: [:])

    static func recordRunningContexts(providerId: UUID, _ contexts: [String: Int]) {
        let normalized = Dictionary(
            contexts.filter { $0.value > 0 }.map { ($0.key.lowercased(), $0.value) },
            uniquingKeysWith: { first, _ in first }
        )
        guard !normalized.isEmpty else { return }
        runningContexts.withLock { $0[providerId, default: [:]].merge(normalized) { _, new in new } }
    }

    private struct RunningModels: Decodable {
        struct Entry: Decodable {
            let name: String
            let context_length: Int?
        }
        let models: [Entry]?
    }

    static func decodeRunningContexts(_ data: Data) -> [String: Int] {
        guard let decoded = try? JSONDecoder().decode(RunningModels.self, from: data) else { return [:] }
        return Dictionary(
            (decoded.models ?? []).compactMap { entry in entry.context_length.map { (entry.name, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// Best effort: a failure keeps the last known value.
    static func refreshRunningContext(for provider: RemoteProvider, session: URLSession? = nil) async {
        guard let root = ollamaRootURL(for: provider),
            let url = URL(
                string: root.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/api/ps")
        else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        for (key, value) in await provider.resolvedHeadersOffMainActor() {
            request.setValue(value, forHTTPHeaderField: key)
        }
        guard let (data, response) = try? await (session ?? GlobalProxySettings.sharedSession()).data(for: request),
            (response as? HTTPURLResponse)?.statusCode == 200
        else { return }
        recordRunningContexts(providerId: provider.id, decodeRunningContexts(data))
    }

    // MARK: - Models running on this Mac

    static func isLocalOllama(_ provider: RemoteProvider) -> Bool {
        guard RemoteReasoningPolicy.isOllamaProvider(provider) else { return false }
        let host = (provider.baseURL?.host ?? provider.host).lowercased()
        return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
    }

    /// The Ollama provider on this Mac that serves `modelID`, with the
    /// model's own name, or nil for every other model.
    static func localModel(
        forPrefixedModelId modelID: String, providers: [RemoteProvider]
    ) -> (provider: RemoteProvider, model: String)? {
        if let spawn = SpawnRemoteModelIdentity.parse(modelID) {
            guard let provider = providers.first(where: { $0.id == spawn.providerId }), isLocalOllama(provider)
            else { return nil }
            return (provider, spawn.modelId)
        }
        guard let slash = modelID.firstIndex(of: "/") else { return nil }
        let prefix = modelID[..<slash].lowercased()
        let model = String(modelID[modelID.index(after: slash)...])
        guard !model.isEmpty,
            let provider = providers.first(where: {
                RemoteProviderManager.pickerPrefix(for: $0.name) == prefix || providerSlug($0.name) == prefix
                    || $0.name.lowercased() == prefix
            }), isLocalOllama(provider)
        else { return nil }
        return (provider, model)
    }

    static func runningContext(providerId: UUID, model: String) -> Int? {
        let key = model.lowercased()
        return runningContexts.withLock { $0[providerId]?[key] ?? $0[providerId]?[key + ":latest"] }
    }

    /// Tokens a chat with a model on this Mac may use before Ollama risks
    /// running out of GPU memory, whatever context is set in Ollama.
    ///
    /// Measured on an M2 Pro with 16 GB and qwen3.5:9b (Ollama 0.40.25):
    /// three requests of 31-32k tokens all failed at about 28k with a Metal
    /// "Insufficient Memory". Macs with more memory were not measured, so
    /// they get no limit. Context Window Cap replaces this value.
    static let sixteenGBContextLimit = 24_000

    static func memoryContextLimit(
        physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) -> Int? {
        physicalMemory <= 16 * 1_073_741_824 ? sixteenGBContextLimit : nil
    }

    static func capabilities(providerId: UUID, modelId: String) -> Set<String>? {
        let key = modelId.lowercased()
        return box.withLock { $0[providerId]?[key] }
    }

    /// Resolve discovered Ollama `/api/show` capabilities for either a picker-prefixed
    /// remote model ID (`"ollama/qwen3.5:4b"`) or a subagent UUID-backed model ID
    /// (`"remote-provider:<uuid>/qwen4:35b-a3b-nvfp4"`).
    static func capabilities(forPrefixedModelId modelID: String, providers: [RemoteProvider]) -> Set<String>? {
        if let spawn = SpawnRemoteModelIdentity.parse(modelID) {
            return capabilities(providerId: spawn.providerId, modelId: spawn.modelId)
        }
        guard let slash = modelID.firstIndex(of: "/") else { return nil }
        let prefix = modelID[..<slash].lowercased()
        let rawModel = String(modelID[modelID.index(after: slash)...]).lowercased()
        guard !rawModel.isEmpty else { return nil }
        for provider in providers
        where RemoteProviderManager.pickerPrefix(for: provider.name) == prefix
            || providerSlug(provider.name) == prefix
            || provider.name.lowercased() == prefix
        {
            if let caps = box.withLock({ $0[provider.id]?[rawModel] }) {
                return caps
            }
        }
        return nil
    }

    static func providerSlug(_ name: String) -> String {
        let lowered = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var out = ""
        var prevDash = false
        for ch in lowered {
            if ch.isLetter || ch.isNumber {
                out.append(ch)
                prevDash = false
            } else if !prevDash && !out.isEmpty {
                out.append("-")
                prevDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out
    }

    /// Derive the Ollama root URL (stripping trailing `/v1`) when `provider`
    /// points at an Ollama instance.
    static func ollamaRootURL(for provider: RemoteProvider) -> URL? {
        guard RemoteReasoningPolicy.isOllamaProvider(provider),
            let base = provider.baseURL,
            var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        else { return nil }
        var path = components.path
        while path.hasSuffix("/") && path.count > 1 { path.removeLast() }
        if path.lowercased().hasSuffix("/v1") {
            path = String(path.dropLast(3))
        }
        components.path = path.isEmpty ? "" : path
        return components.url
    }

    private struct ShowResponse: Decodable {
        let capabilities: [String]?
    }

    /// Best-effort bounded-concurrency probe of `POST <root>/api/show` for
    /// discovered Ollama models. Never throws or fails model discovery if
    /// `/api/show` is blocked by a reverse proxy or unsupported.
    static func fetchAndStoreCapabilities(
        for provider: RemoteProvider,
        models: [String],
        session: URLSession? = nil
    ) async {
        guard !models.isEmpty, let root = ollamaRootURL(for: provider),
            let showURL = URL(
                string: root.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/api/show")
        else { return }

        let headers = await provider.resolvedHeadersOffMainActor()
        let urlSession = session ?? GlobalProxySettings.sharedSession()
        let batchSize = 8
        var collected: [String: Set<String>] = [:]

        for start in stride(from: 0, to: models.count, by: batchSize) {
            let slice = models[start ..< min(start + batchSize, models.count)]
            await withTaskGroup(of: (String, Set<String>?).self) { group in
                for model in slice {
                    group.addTask {
                        var req = URLRequest(url: showURL)
                        req.httpMethod = "POST"
                        req.timeoutInterval = min(max(provider.timeout, 1.5), 3.0)
                        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
                        guard let body = try? JSONSerialization.data(withJSONObject: ["model": model]) else {
                            return (model, nil)
                        }
                        req.httpBody = body
                        guard let (data, resp) = try? await urlSession.data(for: req),
                            let http = resp as? HTTPURLResponse,
                            (200 ..< 300).contains(http.statusCode),
                            let decoded = try? JSONDecoder().decode(ShowResponse.self, from: data),
                            let caps = decoded.capabilities
                        else {
                            return (model, nil)
                        }
                        return (model, Set(caps.map { $0.lowercased() }))
                    }
                }
                for await (model, caps) in group {
                    if let caps {
                        collected[model.lowercased()] = caps
                    }
                }
            }
        }

        if !collected.isEmpty {
            replace(providerId: provider.id, capabilitiesByModel: collected)
        }
    }
}
