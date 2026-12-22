//
//  WorkflowModelSourceRow.swift
//  osaurus
//
//  In a model slot's card, when no connected provider has its suggested
//  model: one way to get it without leaving setup. A cloud model's provider
//  connects in a sheet; anything else is added in Ollama or LM Studio.
//

import SwiftUI

struct WorkflowModelSourceRow: View {
    @Environment(\.theme) private var theme

    let plan: WorkflowModelResolution.Plan
    /// The slot falls back to the default model until this one is here;
    /// false when the workflow requires this model.
    let fallsBack: Bool
    /// False when no default model is set, so nothing stands in.
    var hasDefault = true
    /// Leaves setup for another tab. Nil hides those actions.
    let onLeave: ((ManagementTab) -> Void)?

    @State private var connecting: ProviderPreset?

    var body: some View {
        switch plan {
        case .none, .ready:
            EmptyView()
        case .connectProvider(let preset, let model):
            row(
                icon: "cloud",
                text: (fallsBack
                    ? L("Suggests \(model), which runs on \(preset.name). Connect \(preset.name) to use it.")
                    : L("Requires \(model), which runs on \(preset.name). Connect \(preset.name) to use it."))
                    + fallbackNote
            ) {
                button(L("Connect \(preset.name)"), icon: "link", primary: true) { connecting = preset }
            }
            .sheet(
                isPresented: Binding(get: { connecting != nil }, set: { if !$0 { connecting = nil } })
            ) {
                RemoteProviderEditSheet(provider: nil, initialPreset: connecting) { provider, apiKey, oauthTokens in
                    RemoteProviderManager.shared.addProvider(provider, apiKey: apiKey, oauthTokens: oauthTokens)
                    Task { @MainActor in
                        // The model is pickable only once the provider's
                        // catalog is fetched and the picker cache rebuilt;
                        // setup refreshes when the cache changes.
                        await RemoteProviderManager.shared.refreshConnectedProviders()
                        await ModelPickerItemCache.shared.buildModelPickerItems()
                    }
                }
                .environment(\.theme, theme)
            }
        case .unavailable(let id):
            row(
                icon: "questionmark.circle",
                text: fallsBack
                    ? L("Suggests \(id), which isn't on this Mac. Pick a model above, or add it in Ollama or LM Studio.") + fallbackNote
                    : L("Requires \(id), which isn't on this Mac. Add it in Ollama or LM Studio.")
            ) {
                if let onLeave {
                    button(L("Open Providers"), icon: "arrow.up.right", primary: false) { onLeave(.providers) }
                }
            }
        }
    }

    private var fallbackNote: String {
        guard fallsBack else { return "" }
        return " "
            + (hasDefault
                ? L("Until then it uses your default model.")
                : L("No default model is set either, so choose one above until then."))
    }

    // MARK: - Parts

    private func row<Trailing: View>(
        icon: String, text: String, @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: theme.space.s8) {
            Image(systemName: icon)
                .glyphSize(.caption)
                .foregroundColor(theme.status.info.foreground)
            Text(verbatim: text)
                .font(SettingsFont.rowDescription)
                .foregroundColor(theme.text.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: 120, alignment: .leading)
                .layoutPriority(1)
            Spacer(minLength: theme.space.s8)
            trailing()
        }
    }

    private func button(_ title: String, icon: String, primary: Bool, action: @escaping () -> Void) -> some View {
        SettingsButton(primary ? .primary : .secondary, title, icon: icon, size: .compact, verbatim: true, action: action)
            .fixedSize()
    }
}

extension WorkflowModelResolution.Plan {
    /// Whether a source row has something to offer for this plan.
    var offersSource: Bool {
        switch self {
        case .none, .ready: return false
        default: return true
        }
    }
}

/// Under a setup's model slots: where to get a model none of them offers.
struct WorkflowModelSourcesLine: View {
    @Environment(\.theme) private var theme
    let onLeave: (ManagementTab) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: theme.space.s8) {
                prompt
                Spacer(minLength: theme.space.s8)
                buttons
            }
            VStack(alignment: .leading, spacing: theme.space.s8) {
                prompt
                HStack(spacing: theme.space.s8) { buttons }
            }
        }
    }

    private var prompt: some View {
        Text("Need a different model?", bundle: .module)
            .textStyle(.caption)
            .foregroundColor(theme.text.tertiary)
            .fixedSize()
    }

    private var buttons: some View {
        SettingsButton(.secondary, "Add a Provider", icon: "cloud", size: .compact) { onLeave(.providers) }
            .fixedSize()
    }
}
