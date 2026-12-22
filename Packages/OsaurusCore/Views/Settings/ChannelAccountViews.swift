//
//  ChannelAccountViews.swift
//  osaurus
//
//  The Email channel's accounts. Each one is its own connection with
//  its own settings, listener and triggers, added and edited through the
//  channel's own setup sheet.
//

import SwiftUI

extension ChannelAccounts {
    /// The add button on a channel's group in Channels.
    static func addTitle(_ kind: AgentChannelKind) -> String {
        L("Add Account")
    }

    /// The add button's tooltip.
    static func addHelp(_ kind: AgentChannelKind) -> String {
        L("Connect another mail account with its own mailboxes and agent")
    }

    /// The Add Channel picker's line for a channel that is already connected.
    static func addAnotherTagline(_ kind: AgentChannelKind) -> String {
        L("Connected — adds another mail account with its own mailboxes and agent")
    }

    /// The remove row's title on an extra account's Connect step.
    static func removeTitle(_ kind: AgentChannelKind) -> String {
        L("Remove this account")
    }

    /// Settings-search anchor for the add button.
    static func addAnchorId(_ kind: AgentChannelKind) -> String {
        "agentChannels.email.addAccount"
    }

    /// The new-account sheet's title.
    static func newTitle(_ kind: AgentChannelKind) -> String {
        L("New Email Account")
    }
}

// MARK: - Creating

@MainActor
enum ChannelAccountCreation {
    enum Failure: LocalizedError {
        case missingMailAccount
        case mailAccountInUse

        var errorDescription: String? {
            switch self {
            case .missingMailAccount: return L("Choose the mail account")
            case .mailAccountInUse: return L("Another Email account already watches this mail account.")
            }
        }
    }

    /// An Email account reading `mailAccountId`. The first one takes the
    /// channel's own id.
    static func addEmail(name: String, mailAccountId: String) throws -> String {
        var configuration = EmailChannelConfigurationStore.load()
        guard configuration.account(connectionId: mailAccountId) == nil else { throw Failure.mailAccountInUse }
        let primary = AgentChannelConnection.nativeEmailConnectionId
        let connectionId =
            configuration.account(channelConnectionId: primary) == nil
            ? primary : ChannelAccounts.connectionId(emailAccount: mailAccountId)
        configuration.accounts.append(
            EmailChannelAccount(connectionId: mailAccountId, channelConnectionId: connectionId, name: name))
        try EmailChannelService.shared.saveConfiguration(configuration)
        return connectionId
    }
}

// MARK: - Name

/// "Name" at the top of an account's Connect step. Saved as the user types.
struct ChannelAccountNameField: View {
    let connectionId: String
    let kind: AgentChannelKind

    @State private var name = ""
    @State private var saveTask: Task<Void, Never>?

    var body: some View {
        SettingsFieldRow(
            label: "Name",
            hint: L("Shown in Channels, routing rules and history."),
            anchorId: "agentChannels.accountName",
            verbatimHint: true
        ) {
            SettingsTextField(placeholder: placeholder, text: $name)
        }
        .onAppear(perform: load)
        .onChange(of: connectionId) { _, _ in load() }
        .onReceive(NotificationCenter.default.publisher(for: .signInSessionsDidChange).receive(on: DispatchQueue.main)) {
            _ in
            if saveTask == nil { load() }
        }
        .onChange(of: name) { _, value in
            saveTask?.cancel()
            saveTask = Task {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                if value != storedName { ChannelAccountNaming.rename(connectionId: connectionId, to: value) }
                saveTask = nil
            }
        }
        .onDisappear {
            saveTask?.cancel()
            if name != storedName { ChannelAccountNaming.rename(connectionId: connectionId, to: name) }
        }
    }

    private var placeholder: String {
        L("e.g. Work mail")
    }

    private var storedName: String {
        guard let account = ChannelAccounts.account(connectionId: connectionId) else { return "" }
        return ChannelAccountNaming.isAutomatic(account.name, kind: kind) ? "" : account.name
    }

    private func load() {
        name = storedName
    }
}

// MARK: - Remove

/// The bottom of an extra account's Connect step: remove it, after a
/// confirmation that names the triggers that go with it.
struct ChannelAccountRemoveSection: View {
    @Environment(\.theme) private var theme

    let connectionId: String
    let kind: AgentChannelKind
    let onRemoved: () -> Void

    @State private var confirming = false

    var body: some View {
        if !ChannelAccounts.isPrimary(connectionId), ChannelAccounts.account(connectionId: connectionId) != nil {
            SettingsRow(
                title: ChannelAccounts.removeTitle(kind),
                anchorId: "agentChannels.removeAccount",
                verbatimTitle: true,
                description: {
                    Text("Its settings, token and listener go away. Messages it already received stay in history.", bundle: .module)
                }
            ) {
                SettingsButton(.secondary, "Remove…", size: .compact) { confirming = true }
            }
            .environment(\.settingsInGroup, true)
            .padding(.top, theme.space.s12)
            .overlay(alignment: .top) {
                ThemeHairlineDivider()
            }
            .themedAlert(
                L("Remove \(ChannelAccounts.displayName(connectionId: connectionId) ?? connectionId)?"),
                isPresented: $confirming,
                message: Self.message(connectionId: connectionId),
                buttons: [
                    .destructive(L("Remove")) {
                        confirming = false
                        ChannelAccountRemoval.removeAccount(connectionId: connectionId)
                        onRemoved()
                    },
                    .cancel(L("Cancel")) { confirming = false },
                ])
        }
    }

    @MainActor
    static func message(connectionId: String) -> String {
        let base = L("Its settings, token and listener are removed. Messages it already received stay in history.")
        let triggers = ChannelAccountRemoval.triggerNames(connectionId: connectionId)
        guard !triggers.isEmpty else { return base }
        return base + " " + L("These triggers are deleted too: \(triggers.joined(separator: ", ")).")
    }
}
