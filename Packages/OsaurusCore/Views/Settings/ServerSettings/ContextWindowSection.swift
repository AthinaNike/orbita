//
//  ContextWindowSection.swift
//  osaurus
//
//  How much conversation a model may be sent. The model's provider declares
//  the maximum; these two values cover providers that declare none, and let
//  the user lower the window.
//

import SwiftUI

struct ContextWindowSection: View {
    @Binding var metadataFallbackTokens: Int?
    @Binding var contextLengthCap: Int?

    var body: some View {
        ServerSettingsCard(
            section: .context,
            blurb: "How much of a conversation is sent to the model. The model's own maximum always applies."
        ) {
            OptionalIntField(
                label: "Unknown-Model Metadata Fallback (tokens)",
                placeholder: "Default 128 000",
                help: "Used only when a provider does not report the model's maximum. Applies from the next request.",
                value: $metadataFallbackTokens,
                clamp: 2_048 ... 4_194_304
            )
            .settingsLandingAnchor("settings.server.contextMetadataFallback")

            OptionalIntField(
                label: "Context Window Cap (tokens)",
                placeholder: "Blank = follow the model",
                help: "Lowers the window of every model whose maximum is larger. A smaller window answers faster and uses less memory.",
                value: $contextLengthCap,
                clamp: 2_048 ... 4_194_304
            )
            .settingsLandingAnchor("settings.chat.contextLength")
        }
    }
}
