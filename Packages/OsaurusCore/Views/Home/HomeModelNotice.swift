//
//  HomeModelNotice.swift
//  osaurus
//
//  Home's one line above Start here when no model can answer yet.
//

import SwiftUI

struct HomeModelNotice: View {
    @Environment(\.theme) private var theme
    @State private var needsModel = false

    var body: some View {
        Group {
            if needsModel {
                notice(
                    symbol: "cpu", text: L("ORBITA needs a model to write its answers. Choose one to get started.")
                ) {
                    SettingsButton(.secondary, "Choose a Model", size: .compact) {
                        LessonRunner.shared.open(lesson: "picking-a-model", source: .notice)
                    }
                }
            }
        }
        .task {
            needsModel = Self.hasNoModel()
            // A model being chosen hides the line.
            while !Task.isCancelled, needsModel {
                try? await Task.sleep(for: .seconds(3))
                needsModel = Self.hasNoModel()
            }
        }
    }

    /// No default model, or one no connected source lists.
    private static func hasNoModel() -> Bool {
        let model = ChatConfigurationStore.load().defaultModel ?? DefaultAgentConfigurationStore.load().defaultModel
        guard let model, !model.isEmpty else { return true }
        let source = ModelPickerItemCache.shared.items.first { $0.id == model }?.source
        return OnboardingBrainState.resolve(source) == .none
    }

    private func notice<Action: View>(symbol: String, text: String, @ViewBuilder action: () -> Action) -> some View {
        HStack(alignment: .center, spacing: theme.space.s12) {
            Image(systemName: symbol)
                .glyphSize(.body, weight: .medium)
                .foregroundStyle(theme.text.secondary)
                .accessibilityHidden(true)
            Text(verbatim: text)
                .font(SettingsFont.body)
                .foregroundStyle(theme.text.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            action()
        }
        .padding(theme.space.s12)
        .settingsChrome(.inset)
        .accessibilityElement(children: .combine)
    }
}
