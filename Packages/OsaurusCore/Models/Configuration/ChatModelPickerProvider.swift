//
//  ChatModelPickerProvider.swift
//  osaurus
//
//  Provider-column projection for the chat picker. Input is the real picker
//  cache (already scoped to available connections), never a provider catalog.
//

import Foundation

@MainActor
struct ChatModelPickerProvider: Identifiable, Equatable {
    enum Kind: Equatable {
        case local
        case connected
        case harness(HarnessKind)
    }

    let id: String
    let title: String
    let kind: Kind
    /// Selectable models for this provider.
    let models: [ModelPickerItem]
    /// Rows for a harness runtime column; empty for model providers.
    var harnessOptions: [ChatHarnessPickerOption] = []
    /// A Claude Code column whose CLI isn't signed in: picking a row signs
    /// in first.
    var needsSignIn = false
    var isActive: Bool { !models.isEmpty || !harnessOptions.isEmpty }
    var isLocal: Bool { kind == .local }
    var isHarness: Bool {
        if case .harness = kind { return true }
        return false
    }
    var rowCount: Int { models.count + harnessOptions.count + (needsSignIn ? 1 : 0) }

    /// One column per registered harness runtime. `current` is the agent's
    /// runtime and Claude Code model, so a full model id the agent runs on
    /// still has a row to mark.
    ///
    /// With `availability`, a Claude Code column shows only once its CLI is
    /// known to be installed, except for the agent's current runtime, which
    /// always keeps its column so the choice stays visible and reversible.
    /// Nil skips that filter.
    static func harnessProviders(
        runtimes: [HarnessRuntime],
        current: (runtimeId: UUID, claudeModel: String)? = nil,
        availability: [UUID: HarnessRuntimeAvailability.State]? = nil
    ) -> [ChatModelPickerProvider] {
        runtimes.compactMap { runtime in
            let isCurrent = current?.runtimeId == runtime.id
            let state = availability?[runtime.id]
            if runtime.kind == .claudeCode, availability != nil, !isCurrent,
                state == nil || state == .notInstalled
            {
                return nil
            }
            let claudeModel = isCurrent ? current?.claudeModel : nil
            return ChatModelPickerProvider(
                id: "harness-\(runtime.id.uuidString)",
                title: runtime.displayName,
                kind: .harness(runtime.kind),
                models: [],
                harnessOptions: ChatHarnessPickerOption.options(for: runtime, currentClaudeModel: claudeModel),
                needsSignIn: runtime.kind == .claudeCode && state == .needsSignIn
            )
        }
    }

    /// Pure grouping: does not connect providers, select models, or persist
    /// anything. Harness columns follow the model providers, ahead of an
    /// inactive Local column.
    static func groups(
        from items: [ModelPickerItem],
        harnesses: [ChatModelPickerProvider] = []
    ) -> [ChatModelPickerProvider] {
        var foundation: [ModelPickerItem] = []
        var local: [ModelPickerItem] = []
        var connectedModels: [String: [ModelPickerItem]] = [:]
        var connectedOrder: [(id: String, title: String)] = []

        for item in items {
            guard item.isMLXFormat, !item.isRetiredBundle else { continue }
            switch item.source {
            case .foundation:
                foundation.append(item)
            case .local:
                // The live cache already excludes encoders; retain that
                // admission rule if another chat host supplies its own items.
                guard !item.isEmbedding else { continue }
                local.append(item)
            case .imageGeneration:
                guard item.imageReady else { continue }
                local.append(item)
            case .remote:
                // Provider UUIDs keep same-named connections distinct.
                let key = item.source.uniqueKey
                if connectedModels[key] == nil {
                    connectedOrder.append((key, item.source.displayName))
                }
                connectedModels[key, default: []].append(item)
            }
        }

        let localProvider = ChatModelPickerProvider(
            id: "local",
            title: "Local",
            kind: .local,
            models: foundation + sorted(local)
        )
        let connected = connectedOrder.map { entry in
            ChatModelPickerProvider(
                id: entry.id,
                title: entry.title,
                kind: .connected,
                models: sorted(connectedModels[entry.id] ?? [])
            )
        }
        return localProvider.isActive
            ? [localProvider] + connected + harnesses
            : connected + harnesses + [localProvider]
    }

    private static nonisolated func sorted(_ models: [ModelPickerItem]) -> [ModelPickerItem] {
        models.sorted {
            if $0.displayName == $1.displayName { return $0.id < $1.id }
            return $0.displayName < $1.displayName
        }
    }
}
