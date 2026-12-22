//
//  SpawnDescriptors.swift
//  OsaurusCore — Subagent framework
//
//  Rich, render-ready descriptions of an agent's delegation targets, used to
//  build the dynamic `spawn` system-prompt block. The composer resolves the
//  launching agent's spawnable AGENT UUIDs (from
//  `SubagentToolVisibility`) into these descriptors so the prompt can
//  enumerate what `run_workflow` can actually reach — with locality
//  (local/remote), provider, the agent's description, and its working folder
//  — instead of bare names. Pure value types; the `@MainActor` resolver is
//  the only piece that touches live caches.
//

import Foundation

/// One delegation target agent, resolved for the prompt.
public struct SpawnAgentDescriptor: Sendable, Equatable {
    /// Stable execution/authorization identity.
    public let id: UUID
    public let name: String
    /// The agent's own description (trimmed; nil when blank).
    public let description: String?
    /// The agent's effective model id (nil when none resolved).
    public let modelId: String?
    /// Locality of `modelId`: `true` local, `false` remote, nil when unknown
    /// (cold picker cache / model not currently present).
    public let isLocal: Bool?
    /// Remote provider name when the model is remote (nil otherwise).
    public let providerName: String?
    /// The agent's own configured Working Folder (`Agent.workingFolderPath`),
    /// nil when none is set. A delegated child runs as a real chat session
    /// of the target agent; when the agent has its own folder the child
    /// works there, otherwise it inherits the launcher's folder
    /// (`AgentDelegationDispatcher`). Surfaced in the spawn guidance so the
    /// orchestrator knows where a worker's files land.
    public let workingFolderPath: String?

    public init(
        id: UUID,
        name: String,
        description: String?,
        modelId: String?,
        isLocal: Bool?,
        providerName: String?,
        workingFolderPath: String? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.modelId = modelId
        self.isLocal = isLocal
        self.providerName = providerName
        self.workingFolderPath = workingFolderPath?.isEmpty == false ? workingFolderPath : nil
    }
}

/// Request-local execution truth for one configured spawn target. Durable
/// configuration remains untouched so unavailable rows can still be repaired
/// or removed in Settings.
enum SpawnTargetState: Sendable, Equatable {
    case runnable
    case checking
    case disconnected
    case missing
    /// Runs on an external harness, which delegation can't drive.
    case harness
}

struct SpawnAgentTarget: Sendable, Equatable {
    let descriptor: SpawnAgentDescriptor
    let state: SpawnTargetState
}

/// One immutable target view shared by prompt prose and the spawn schema for
/// a request. This prevents provider/model changes between composition phases
/// from producing zombie options or prompt/schema drift.
struct SpawnTargetAvailabilitySnapshot: Sendable, Equatable {
    static let empty = SpawnTargetAvailabilitySnapshot(agentTargets: [])

    let agentTargets: [SpawnAgentTarget]

    init(agentTargets: [SpawnAgentTarget]) {
        self.agentTargets = agentTargets
    }

    var agents: [SpawnAgentDescriptor] {
        agentTargets.compactMap { $0.state == .runnable ? $0.descriptor : nil }
    }

    var runnableAgentIDs: [UUID] { agents.map(\.id) }
    /// Whether delegation has anything to reach.
    var hasRunnableAgentTargets: Bool {
        !runnableAgentIDs.isEmpty
    }
}

/// Resolves configured spawn pools against current execution truth.
public enum SpawnDescriptors {
    struct AgentSource: Sendable, Equatable {
        let id: UUID
        let name: String
        let description: String
        let modelId: String?
        /// The agent's sticky Working Folder path, nil when none is set.
        var workingFolderPath: String? = nil
        var runsOnHarness = false
    }

    /// Resolve a real request against authoritative local installation truth.
    /// Cold discovery suspends off-main instead of blocking the UI or treating
    /// a valid bundle as removed.
    @MainActor
    static func resolveForRequest(
        agentIDs: [UUID],
        launcherModelOverride: String?
    ) async -> SpawnTargetAvailabilitySnapshot {
        let shouldDiscoverLocalModels = requiresLocalDiscovery(
            agentIDs: agentIDs,
            launcherModelOverride: launcherModelOverride
        )
        let localModels =
            shouldDiscoverLocalModels
            ? await ModelManager.discoverLocalModelsOffMain()
            : []
        return resolve(
            agentIDs: agentIDs,
            agentSources: liveAgentSources(),
            localModels: localModels,
            localCatalogIsAuthoritative: !shouldDiscoverLocalModels
                || ModelManager.isLocalModelsCacheWarm,
            pickerItems: ModelPickerItemCache.shared.items,
            connectedRemoteTargets:
                RemoteProviderManager.shared.connectedSpawnModelTargetIndex(),
            remoteProviderNames: Dictionary(
                uniqueKeysWithValues:
                    RemoteProviderManager.shared.configuration.providers.map {
                        ($0.id, $0.name)
                    }
            ),
            foundationAvailable: AppConfiguration.shared.foundationModelAvailable,
            launcherModelOverride: launcherModelOverride
        )
    }

    /// Whether request composition needs authoritative local-install truth.
    /// Each target agent's own effective model can be local; a launcher
    /// override needs the same check.
    static func requiresLocalDiscovery(
        agentIDs: [UUID],
        launcherModelOverride: String?
    ) -> Bool {
        !agentIDs.isEmpty
            || !(launcherModelOverride?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty ?? true)
    }

    /// Synchronous context-budget preview. Cold misses remain `checking` and
    /// are not advertised; the real request above completes discovery.
    @MainActor
    static func resolveForPreview(
        agentIDs: [UUID],
        launcherModelOverride: String?
    ) -> SpawnTargetAvailabilitySnapshot {
        let authoritative = ModelManager.isLocalModelsCacheWarm
        return resolve(
            agentIDs: agentIDs,
            agentSources: liveAgentSources(),
            localModels: ModelManager.localModelsSnapshotNonBlocking(),
            localCatalogIsAuthoritative: authoritative,
            pickerItems: ModelPickerItemCache.shared.items,
            connectedRemoteTargets:
                RemoteProviderManager.shared.connectedSpawnModelTargetIndex(),
            remoteProviderNames: Dictionary(
                uniqueKeysWithValues:
                    RemoteProviderManager.shared.configuration.providers.map {
                        ($0.id, $0.name)
                    }
            ),
            foundationAvailable: AppConfiguration.shared.foundationModelAvailable,
            launcherModelOverride: launcherModelOverride
        )
    }

    /// Compatibility view for callers that only need currently runnable
    /// descriptors. Production request composition uses `resolveForRequest`
    /// so cold local discovery is completed before the schema is frozen.
    @MainActor
    public static func resolve(agentIDs: [UUID]) -> [SpawnAgentDescriptor] {
        resolveForPreview(agentIDs: agentIDs, launcherModelOverride: nil).agents
    }

    /// Pure classification seam used by focused lifecycle tests.
    @MainActor
    static func resolve(
        agentIDs: [UUID],
        agentSources: [AgentSource],
        localModels: [MLXModel],
        localCatalogIsAuthoritative: Bool,
        pickerItems: [ModelPickerItem],
        connectedRemoteTargets: RemoteProviderManager.ConnectedSpawnModelTargetIndex,
        remoteProviderNames: [UUID: String],
        foundationAvailable: Bool,
        launcherModelOverride: String? = nil
    ) -> SpawnTargetAvailabilitySnapshot {
        let agentTargets = agentIDs.map { configuredID -> SpawnAgentTarget in
            guard
                let source = agentSources.first(where: { $0.id == configuredID })
            else {
                return SpawnAgentTarget(
                    descriptor: SpawnAgentDescriptor(
                        id: configuredID,
                        name: configuredID.uuidString,
                        description: nil,
                        modelId: nil,
                        isLocal: nil,
                        providerName: nil
                    ),
                    state: .missing
                )
            }
            let effectiveModel = launcherModelOverride ?? source.modelId
            let modelState = effectiveModel.map {
                resolveModelState(
                    id: $0,
                    localModels: localModels,
                    localCatalogIsAuthoritative: localCatalogIsAuthoritative,
                    connectedRemoteTargets: connectedRemoteTargets,
                    remoteProviderNames: remoteProviderNames,
                    foundationAvailable: foundationAvailable
                )
            }
            let locality = classify(
                modelId: effectiveModel,
                localModels: localModels,
                pickerItems: pickerItems,
                connectedRemoteTargets: connectedRemoteTargets,
                remoteProviderNames: remoteProviderNames,
                foundationAvailable: foundationAvailable
            )
            let description = source.description.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            return SpawnAgentTarget(
                descriptor: SpawnAgentDescriptor(
                    id: source.id,
                    name: source.name,
                    description: description.isEmpty ? nil : description,
                    modelId: locality.normalizedId,
                    isLocal: locality.isLocal,
                    providerName: locality.providerName,
                    workingFolderPath: source.workingFolderPath
                ),
                state: source.runsOnHarness ? .harness : (modelState ?? .missing)
            )
        }

        return SpawnTargetAvailabilitySnapshot(agentTargets: agentTargets)
    }

    /// Execution truth for one model id (an agent's effective model): is it
    /// installed / connected right now, disconnected, missing, or still
    /// being discovered?
    private static func resolveModelState(
        id: String,
        localModels: [MLXModel],
        localCatalogIsAuthoritative: Bool,
        connectedRemoteTargets: RemoteProviderManager.ConnectedSpawnModelTargetIndex,
        remoteProviderNames: [UUID: String],
        foundationAvailable: Bool
    ) -> SpawnTargetState {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == ModelPickerItem.foundation().id {
            return foundationAvailable ? .runnable : .missing
        }
        // Match execution order: an installed local id wins before a legacy
        // remote picker id with the same spelling.
        if ModelManager.matchInstalledMLXModel(named: trimmed, in: localModels) != nil {
            return .runnable
        }
        if connectedRemoteTargets.target(forStoredId: trimmed) != nil {
            return .runnable
        }
        if let parsed = SpawnRemoteModelIdentity.parse(trimmed) {
            return remoteProviderNames[parsed.providerId] == nil ? .missing : .disconnected
        }
        // Legacy remote ids used the provider's picker prefix. Preserve them
        // while disconnected, but never advertise them as runnable.
        let legacyProviders = remoteProviderNames.filter { _, name in
            trimmed.hasPrefix(RemoteProviderManager.pickerPrefix(for: name) + "/")
        }
        if !legacyProviders.isEmpty { return .disconnected }
        return localCatalogIsAuthoritative ? .missing : .checking
    }

    @MainActor
    static func liveAgentSources() -> [AgentSource] {
        // Snapshot the @Published array once so the per-iteration calls to
        // effectiveModel(for:), workingFolder(for:) and effectiveRuntime(for:)
        // do not re-read the property (each read triggers swift_conformsToProtocol checks in the
        // Swift runtime; with many agents this accumulates into a main-thread
        // hang). The Agent-instance overloads accept the already-fetched value
        // directly and bypass the internal agent(for:) lookup entirely.
        let manager = AgentManager.shared
        let agents = manager.agents
        let pickerItems = ModelPickerItemCache.shared.items
        return agents.map { agent in
            return AgentSource(
                id: agent.id,
                name: agent.name,
                description: agent.routingDescription,
                modelId: manager.effectiveModel(for: agent),
                // Same source of truth as the dispatch-folder fallback
                // (`BackgroundTaskManager.resolveDispatchFolder`), so the
                // folder the prompt advertises is the folder the child runs in.
                workingFolderPath: manager.workingFolder(for: agent)?.path,
                runsOnHarness: manager.effectiveRuntime(for: agent).harnessId != nil
            )
        }
    }

    private static func classify(
        modelId: String?,
        localModels: [MLXModel],
        pickerItems: [ModelPickerItem],
        connectedRemoteTargets: RemoteProviderManager.ConnectedSpawnModelTargetIndex,
        remoteProviderNames: [UUID: String],
        foundationAvailable: Bool
    ) -> (isLocal: Bool?, providerName: String?, normalizedId: String?) {
        guard let trimmed = modelId?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty
        else { return (nil, nil, nil) }
        if trimmed == ModelPickerItem.foundation().id {
            return (foundationAvailable ? true : nil, nil, trimmed)
        }
        if ModelManager.matchInstalledMLXModel(named: trimmed, in: localModels) != nil {
            return (true, nil, trimmed)
        }
        if let remote = connectedRemoteTargets.target(forStoredId: trimmed) {
            return (false, remote.providerName, remote.id)
        }
        if let parsed = SpawnRemoteModelIdentity.parse(trimmed) {
            return (false, remoteProviderNames[parsed.providerId], trimmed)
        }
        if let item = pickerItems.first(where: { $0.id == trimmed }) {
            let locality = classify(item: item)
            return (locality.isLocal, locality.providerName, trimmed)
        }
        return (nil, nil, trimmed)
    }

    private static func classify(item: ModelPickerItem) -> (isLocal: Bool?, providerName: String?) {
        switch item.source {
        case .remote(let providerName, _):
            return (false, providerName)
        case .local, .foundation, .imageGeneration:
            return (true, nil)
        }
    }
}
