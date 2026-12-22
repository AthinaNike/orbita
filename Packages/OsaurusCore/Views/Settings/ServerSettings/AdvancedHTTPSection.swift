//
//  AdvancedHTTPSection.swift
//  osaurus
//
//  Request body limits for the Server → Settings tab. Persisted to
//  `server.json` and enforced by Osaurus's HTTP pipeline (`/v1/...`
//  endpoints and the unauthenticated pairing routes).
//

import SwiftUI

struct AdvancedHTTPSection: View {
    @Binding var draft: ServerConfiguration

    var body: some View {
        ServerSettingsCard(
            section: .requestLimits,
            status: .hostOwned,
            blurb:
                "Hard caps on incoming request bodies. Requests larger than these are rejected with HTTP 413."
        ) {
            OptionalIntField(
                label: "Max Request Body (MB)",
                placeholder: "32",
                help:
                    "Applies to chat / completions / embeddings endpoints. Raise for very long prompts or large file uploads.",
                value: requestBodyBinding,
                clamp: 1 ... 8192
            )
        }
    }

    /// Stored in bytes; surfaced and edited in MB.
    private var requestBodyBinding: Binding<Int?> {
        Binding(
            get: { draft.maxRequestBodyBytes / (1024 * 1024) },
            set: { newValue in
                guard let mb = newValue, mb > 0 else { return }
                draft.maxRequestBodyBytes = mb * 1024 * 1024
            }
        )
    }
}
