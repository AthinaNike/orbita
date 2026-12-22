//
//  WorkflowModelResolution.swift
//  osaurus
//
//  What it takes to run a template's preferred model on this Mac. A
//  preferred id that does not resolve here is either a cloud model whose
//  provider can be connected, or something the person adds in Ollama or LM
//  Studio. The setup wizard turns each answer into one button next to the
//  slot.
//

import Foundation

enum WorkflowModelResolution {

    enum Plan: Equatable {
        /// The template names no model.
        case none
        /// Resolves here to this id.
        case ready(String)
        /// A cloud model whose provider is not set up here. (A provider that
        /// is set up resolves its prefixed ids even while offline.)
        case connectProvider(ProviderPreset, model: String)
        /// No connected provider offers it.
        case unavailable(String)
    }

    /// The preset whose provider id prefix is `prefix` ("anthropic", "openai").
    static func preset(forPrefix prefix: String) -> ProviderPreset? {
        let wanted = prefix.lowercased()
        return ProviderPreset.allCases.first {
            $0 != .custom && RemoteProviderManager.pickerPrefix(for: $0.name) == wanted
        }
    }

    static func plan(for preferred: String?, catalog: ConfigModelReference.Catalog) -> Plan {
        guard let raw = preferred?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return .none }
        if case .resolved(let id) = ConfigModelReference.resolve(raw, catalog: catalog) { return .ready(id) }
        if let slash = raw.firstIndex(of: "/"), let preset = preset(forPrefix: String(raw[..<slash])) {
            let rest = String(raw[raw.index(after: slash)...])
            if !rest.isEmpty { return .connectProvider(preset, model: rest) }
        }
        return .unavailable(raw)
    }

    @MainActor
    static func livePlan(for preferred: String?) -> Plan {
        plan(for: preferred, catalog: ConfigModelReference.liveCatalog())
    }
}
