//
//  ModelDefaultsView.swift
//  osaurus
//
//  Models → Model Defaults: every "which model does Osaurus use for X"
//  choice on one page, plus the speech models, which run inside the app.
//  Each agent can still override its own chat model and subagent models.
//

import SwiftUI

struct ModelDefaultsView: View {
    @Environment(\.theme) private var theme
    @StateObject private var subagentEditor = SubagentConfigurationEditorModel()

    var body: some View {
        SettingsPage {
            SettingsPageHeader(
                title: "Model Defaults",
                subtitle: "Which model ORBITA uses for each kind of job. Agents can override these."
            )
        } content: {
            textGroup
            ImageVideoDefaultModelsGroup(editor: subagentEditor)
            ComputerUseDefaultModelGroup(editor: subagentEditor)
            SpeechDefaultModelGroup()
        }
        .onAppear { subagentEditor.reload() }
    }

    private var textGroup: some View {
        VStack(alignment: .leading, spacing: theme.space.s8) {
            SettingsSectionHeader(title: "Text")
            SettingsGroup {
                SettingsRow(
                    title: "Core Model",
                    description:
                        "Lightweight model for memory consolidation, chat titles, follow-up suggestions and transcription cleanup. Unset uses your active chat model.",
                    anchorId: "settings.general.coreModel"
                ) {
                    ChatModelRolePicker(
                        providerKeyPath: \.coreModelProvider,
                        nameKeyPath: \.coreModelName,
                        fallbackLabel: "Use chat model (default)",
                        explainsUnavailable: true
                    )
                }
                SettingsRow(
                    title: "Compaction Model",
                    description:
                        "Summarizes older messages when a conversation nears the context limit. Unset uses the chat's current model.",
                    anchorId: "settings.chat.compactionModel"
                ) {
                    ChatModelRolePicker(
                        providerKeyPath: \.compactionModelProvider,
                        nameKeyPath: \.compactionModelName,
                        fallbackLabel: "Use chat model (default)"
                    )
                }
            }
            SettingsGroupFooter("Each agent picks its own chat model in its settings.")
        }
    }
}

// MARK: - Computer Use

/// App-wide Computer Use model, stored in
/// `subagentModelOverrides["computer_use"]`. An agent's own Computer Use model
/// wins; unset falls back to the agent's chat model. An assigned model that is
/// missing is shown as unavailable and the run reports it, never swaps it.
private struct ComputerUseDefaultModelGroup: View {
    @Environment(\.theme) private var theme
    @ObservedObject var editor: SubagentConfigurationEditorModel
    @ObservedObject private var pickerCache = ModelPickerItemCache.shared

    private static let kindId = SubagentCapabilityRegistry.computerUse.id

    var body: some View {
        let candidates = pickerCache.chatModelCandidates
        let current = selection.wrappedValue
        let isUnavailable =
            pickerCache.isLoaded && current.map { id in !candidates.contains { $0.id == id } } ?? false
        VStack(alignment: .leading, spacing: theme.space.s8) {
            SettingsSectionHeader(title: "Computer Use")
            SettingsGroup {
                SettingsRow(
                    title: "Computer Use Model",
                    description: isUnavailable
                        ? "This model isn't connected, so Computer Use won't run until you connect its provider or pick another."
                        : "Operates apps when an agent uses Computer Use. Unset uses the agent's chat model. Each agent can override it.",
                    anchorId: "modelDefaults.computerUse"
                ) {
                    ModelSearchablePicker(
                        items: candidates,
                        selection: selection,
                        noneTitle: L("Use chat model (default)"),
                        label: { id in
                            candidates.first { $0.id == id }?.displayName ?? L("\(id) (unavailable)")
                        },
                        style: .compact
                    )
                }
            }
        }
    }

    private var selection: Binding<String?> {
        Binding(
            get: { editor.configuration.subagentModelOverrides[Self.kindId] },
            set: { newValue in
                let trimmed = newValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                if let trimmed, !trimmed.isEmpty {
                    editor.configuration.subagentModelOverrides[Self.kindId] = trimmed
                } else {
                    editor.configuration.subagentModelOverrides.removeValue(forKey: Self.kindId)
                }
            }
        )
    }
}

// MARK: - Speech

/// The speech-to-text models: download one, then choose which one voice uses.
/// They run inside the app, so they are not Ollama or LM Studio models.
private struct SpeechDefaultModelGroup: View {
    @Environment(\.theme) private var theme
    @ObservedObject private var modelManager = SpeechModelManager.shared

    private var installed: [SpeechModel] {
        modelManager.availableModels.filter { modelManager.effectiveDownloadState(for: $0) == .completed }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space.s8) {
            SettingsSectionHeader(title: "Speech")
            SettingsGroup {
                SettingsRow(
                    title: "Speech-to-Text Model",
                    description: installed.isEmpty
                        ? "Download a speech model below to choose one."
                        : "Used for voice input, Transcription Mode and Wake Word.",
                    anchorId: "modelDefaults.speech"
                ) {
                    if !installed.isEmpty {
                        SettingsMenuPicker(
                            selection: Binding(
                                get: { modelManager.selectedModelId ?? "" },
                                set: { if !$0.isEmpty { modelManager.setDefaultModel($0) } }
                            )
                        ) {
                            if modelManager.selectedModelId == nil {
                                Text("None", bundle: .module).tag("")
                            }
                            ForEach(installed) { model in
                                Text(verbatim: model.name).tag(model.id)
                            }
                        }
                    }
                }
                ForEach(modelManager.availableModels) { model in
                    SettingsRow(
                        title: model.name,
                        description: "\(model.description) \(model.size)",
                        verbatimTitle: true,
                        verbatimDescription: true
                    ) {
                        downloadControl(for: model)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func downloadControl(for model: SpeechModel) -> some View {
        switch modelManager.effectiveDownloadState(for: model) {
        case .notStarted:
            SettingsButton(.secondary, "Download") { modelManager.downloadModel(model) }
        case .downloading:
            HStack(spacing: theme.space.s8) {
                SettingsSpinner()
                SettingsButton(.tertiary, "Cancel") { modelManager.cancelDownload(model.id) }
            }
        case .completed:
            StatusChip(L("Downloaded"), tone: .success, icon: "checkmark.circle.fill")
        case .failed(let error):
            HStack(spacing: theme.space.s8) {
                StatusChip(L("Download failed"), tone: .error, icon: "exclamationmark.triangle.fill")
                    .help(error)
                SettingsButton(.secondary, "Retry") { modelManager.downloadModel(model) }
            }
        }
    }
}
