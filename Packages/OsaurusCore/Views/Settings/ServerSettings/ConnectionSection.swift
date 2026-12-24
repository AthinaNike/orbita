//
//  ConnectionSection.swift
//  osaurus
//
//  Listening port + LAN exposure + CORS. Edits the parent's draft of
//  `ServerConfiguration`.
//

import SwiftUI

struct ConnectionSection: View {
    @Binding var draft: ServerConfiguration

    @State private var portText: String = ""
    @State private var corsText: String = ""
    @State private var initialized: Bool = false

    var body: some View {
        ServerSettingsCard(
            section: .connection,
            blurb: "Where ORBITA listens for client requests. Changes restart the server."
        ) {
            SettingsStepperRow(
                label: "Listening Port",
                help: "ORBITA uses 1338. Ollama itself listens on 11434.",
                text: $portText,
                range: 1 ... 65535,
                step: 1,
                defaultValue: 1338
            )
            .onChange(of: portText) { _, _ in commitPort() }

            SettingsToggle(
                title: "Expose to Network",
                description:
                    "Off binds to 127.0.0.1 (this Mac only). On binds to 0.0.0.0 so phones, iPads, and other devices on your network can connect. While on, apps on this Mac need an access key too; the orbita command asks you to allow it instead.",
                isOn: $draft.exposeToNetwork
            )

            SettingsTextFieldRow(
                label: "Allowed Origins (CORS)",
                text: $corsText,
                placeholder: "https://app.example.com, https://other.example.com",
                help:
                    "Browser apps only. Loopback is always allowed. Use * to allow any origin; comma-separated otherwise.",
                monospaced: true
            )
            .onChange(of: corsText) { _, _ in commitCors() }

        }
        .onAppear {
            guard !initialized else { return }
            initialized = true
            syncPortFromDraft()
            syncCorsFromDraft()
        }
        .onChange(of: draft.port) { _, _ in syncPortFromDraft() }
        .onChange(of: draft.allowedOrigins) { _, _ in syncCorsFromDraft() }
    }

    private func syncPortFromDraft() {
        let desired = String(draft.port)
        if portText != desired { portText = desired }
    }

    private func syncCorsFromDraft() {
        let desired = draft.allowedOrigins.joined(separator: ", ")
        if corsText != desired { corsText = desired }
    }

    private func commitPort() {
        let trimmed = portText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = Int(trimmed), (1 ..< 65536).contains(parsed) else { return }
        if draft.port != parsed { draft.port = parsed }
    }

    private func commitCors() {
        let parsed: [String] =
            corsText
            .split(separator: ",")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if draft.allowedOrigins != parsed { draft.allowedOrigins = parsed }
    }
}
