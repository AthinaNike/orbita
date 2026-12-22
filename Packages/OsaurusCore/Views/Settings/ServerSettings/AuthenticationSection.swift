//
//  AuthenticationSection.swift
//  osaurus
//
//  API key callout and the local access-key switch (`LocalAPIKeyPolicy`).
//  Access keys are managed in the Overview tab and stored in the macOS
//  Keychain.
//

import SwiftUI

struct AuthenticationSection: View {
    @Environment(\.theme) private var theme
    @State private var requireLocalKey = LocalAPIKeyPolicy.isEnabled()
    @State private var hasAccessKeys = true

    var body: some View {
        ServerSettingsCard(
            section: .authentication,
            blurb: "Who can call your API."
        ) {
            accessKeyCallout

            SettingsToggle(
                title: L("Require Access Key for Local Admin Routes"),
                description:
                    "Callers on this Mac must send an access key to /sessions, /agents, /attention, /conversations/*, /devices/*, /mcp/*, /admin/config/* and /admin/import/*. Browser pages are refused on these routes unless their origin is listed by name in Allowed Origins (CORS). Siri and Shortcuts keep working. Takes effect on the next request.",
                isOn: $requireLocalKey
            )
            .settingsLandingAnchor("server.localAccessKey")
            .onChange(of: requireLocalKey) { _, newValue in
                LocalAPIKeyPolicy.setEnabled(newValue)
            }

            if requireLocalKey && !hasAccessKeys {
                noAccessKeysWarning
            }

            if requireLocalKey {
                SettingsCallout(
                    icon: "terminal",
                    title: "The orbita Command Asks First",
                    message:
                        "The orbita command does not need a key: the first time it calls these routes, ORBITA asks you to allow it. Revoke that in Server → Overview → Command-Line Tool Access.",
                    tone: .info
                )
            }

        }
        .onAppear {
            requireLocalKey = LocalAPIKeyPolicy.isEnabled()
            hasAccessKeys = !APIKeyManager.shared.listKeys().isEmpty
        }
    }

    private var noAccessKeysWarning: some View {
        HStack(alignment: .top, spacing: theme.space.s8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .glyphSize(.caption)
                .foregroundColor(theme.status.warning.foreground)
            Text(
                "No access keys exist yet, so local tools calling these routes will get 401. Create a key in the Server → Overview tab.",
                bundle: .module
            )
            .font(SettingsFont.rowDescription)
            .foregroundColor(theme.text.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var accessKeyCallout: some View {
        HStack(alignment: .top, spacing: theme.space.s10) {
            Image(systemName: "key.horizontal")
                .glyphSize(.medium, weight: .semibold)
                .foregroundColor(theme.text.link)
                .padding(.top, theme.space.s2)
            SettingsRowText(compact: true) {
                Text("API access keys", bundle: .module)
            } description: {
                Text(
                    "Manage keys in the Server → Overview tab. They are stored in the macOS Keychain and never leave this device.",
                    bundle: .module
                )
                .foregroundColor(theme.text.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(theme.space.s12)
        .settingsChrome(.inset)
    }
}
