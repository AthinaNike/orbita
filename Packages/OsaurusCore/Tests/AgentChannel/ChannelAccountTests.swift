//
//  ChannelAccountTests.swift
//  osaurusTests
//
//  One channel connection per account: ids, the derived registry, each
//  account's own settings and service, removal, the one-shot migration of
//  Slack workspaces and Email accounts, and `channels.<p>.accounts[]`.
//

import Foundation
import Testing

@testable import OsaurusCore

@Suite("Channel accounts", .serialized)
struct ChannelAccountTests {

    // MARK: - Ids

    @Test func thePrimaryKeepsTheChannelIdAndExtrasArePrefixed() {
        let primary = SignInSession(service: .channel(.discord), name: "Main", isPrimary: true)
        let extra = SignInSession(service: .channel(.telegram), name: "Support bot")
        #expect(ChannelAccounts.connectionId(botSession: primary) == "discord")
        #expect(ChannelAccounts.connectionId(botSession: extra) == "telegram-\(extra.id.uuidString.lowercased())")
        #expect(ChannelAccounts.connectionId(botSession: SignInSession(service: .channel(.slack), name: "x")) == nil)
        #expect(ChannelAccounts.connectionId(slackTeamId: "T0ACME") == "slack-t0acme")
        #expect(ChannelAccounts.connectionId(emailAccount: " Work-1 ") == "email-work-1")

        #expect(ChannelAccounts.isPrimary("Discord"))
        #expect(!ChannelAccounts.isPrimary("discord-abc"))
        #expect(ChannelAccounts.isReserved("slack-t0acme"))
        #expect(ChannelAccounts.isReserved("email"))
        #expect(!ChannelAccounts.isReserved("imessage-2"), "single-account kinds reserve only their id")
        #expect(!ChannelAccounts.isReserved("ops-webhook"))
    }

    @Test func accountNamesShowTheChannelThenTheAccount() {
        let extra = ChannelAccount(
            kind: .discord, connectionId: "discord-x", name: "Support bot", isPrimary: false, sessionId: nil,
            reference: nil)
        #expect(extra.displayName == "Discord · Support bot")
        let primary = ChannelAccount(
            kind: .slack, connectionId: "slack", name: "Slack", isPrimary: true, sessionId: nil, reference: nil)
        #expect(primary.displayName == "Slack")
    }

    // MARK: - Email accounts

    @Test func theFirstEmailAccountIsEmailAndOthersGetTheirOwnId() {
        let config = EmailChannelConfiguration(accounts: [
            EmailChannelAccount(connectionId: "Work"),
            EmailChannelAccount(connectionId: "home"),
            EmailChannelAccount(connectionId: "Work"),
        ])
        #expect(config.accounts.map(\.channelConnectionId) == ["email", "email-home"])
        #expect(config.account(channelConnectionId: "EMAIL-HOME")?.connectionId == "home")

        // A kept id stays; a duplicate is reassigned.
        let kept = EmailChannelConfiguration(accounts: [
            EmailChannelAccount(connectionId: "a", channelConnectionId: "email-a"),
            EmailChannelAccount(connectionId: "b", channelConnectionId: "email-a"),
        ])
        #expect(kept.accounts.map(\.channelConnectionId) == ["email-a", "email"])
    }

    @Test func aSharedSettingsFileGivesEveryAccountItsOwnCopy() throws {
        let legacy = """
            {"accounts": [{"connectionId": "c1"}, {"connectionId": "c2", "mailboxes": ["Receipts"]}],
             "senderAllowlist": ["Boss@Home.org"], "receiveEnabled": true, "writeEnabled": true,
             "draftUnsentReplies": false, "defaultReadLimit": 40}
            """
        let config = try JSONDecoder().decode(EmailChannelConfiguration.self, from: Data(legacy.utf8))
        #expect(config.accounts.count == 2)
        for account in config.accounts {
            #expect(account.senderAllowlist == ["boss@home.org"])
            #expect(account.receiveEnabled)
            #expect(account.writeEnabled)
            #expect(!account.draftUnsentReplies)
            #expect(account.defaultReadLimit == 40)
        }
        #expect(config.accounts.map(\.channelConnectionId) == ["email", "email-c2"])

        // Saved per account, the old shared keys are gone.
        let encoded = String(data: try JSONEncoder().encode(config), encoding: .utf8) ?? ""
        let reloaded = try JSONDecoder().decode(EmailChannelConfiguration.self, from: Data(encoded.utf8))
        #expect(reloaded == config)
    }

    // MARK: - Migration plan

    private static let slackWithWorkspaces = SlackConnectionConfiguration(
        configuredTeamIds: ["TPRIMARY", "TSECOND"],
        readableChannelIds: ["CPRIMARY"],
        writableChannelIds: ["WPRIMARY"],
        senderAllowlist: ["UPRIMARY"],
        writeEnabled: true,
        workspaceAccounts: [
            SlackWorkspaceAccountConfiguration(
                teamId: "TSECOND", teamName: "Second", readableChannelIds: ["CSECOND"],
                writableChannelIds: ["WSECOND"], senderAllowlist: ["USECOND"], botUserId: "UB2", botId: "BB2")
        ])

    private static let twoMailAccounts = EmailChannelConfiguration(accounts: [
        EmailChannelAccount(connectionId: "c1"), EmailChannelAccount(connectionId: "c2", name: "Home"),
    ])

    private static func trigger(_ name: String, kind: AgentChannelKind, rooms: [String]) -> OsaurusEvent {
        OsaurusEvent(
            name: name,
            source: .channelMessage(ChannelMessageSourceConfig(kind: kind, connectionId: kind.rawValue, roomIds: rooms)),
            action: .agent(AgentEventAction(target: .local(UUID()), instructions: "")))
    }

    @Test func storedRowsOfAMovedAccountFollowIt() throws {
        let store = AgentChannelMessageStore()
        try store.openInMemory()
        defer { store.close() }
        _ = try store.recordMessages([
            AgentChannelStoredMessage(
                connectionId: "slack", roomId: "CPRIMARY", providerMessageId: "1", direction: .inbound, content: "a"),
            AgentChannelStoredMessage(
                connectionId: "slack", roomId: "CSECOND", providerMessageId: "2", direction: .inbound, content: "b"),
            AgentChannelStoredMessage(
                connectionId: "email", roomId: "c2/INBOX", providerMessageId: "3", direction: .inbound, content: "c"),
        ])

        #expect(try store.reassign(from: "slack", to: "slack-tsecond", roomIds: ["CSECOND"]) == 1)
        #expect(try store.reassign(from: "email", to: "email-c2", roomPrefixes: ["c2/"]) == 1)
        #expect(try store.messageCount(connectionId: "slack") == 1)
        #expect(try store.messageCount(connectionId: "slack-tsecond", roomId: "CSECOND") == 1)
        #expect(try store.messageCount(connectionId: "email-c2", roomId: "c2/INBOX") == 1)
        #expect(try store.reassign(from: "slack", to: "slack-tsecond", roomIds: ["CSECOND"]) == 0, "idempotent")
    }

    // MARK: - Bots

    /// Holds the locks every suite that points the channel stores at a temp
    /// directory takes, in the same order.
    private func withIsolatedChannelFiles(_ body: @escaping @MainActor @Sendable (URL) async throws -> Void)
        async throws
    {
        try await StoragePathsTestLock.shared.run {
            try await AgentChannelConfigurationTestLock.shared.run {
                try await Self.inIsolatedChannelFiles(body)
            }
        }
    }

    @MainActor
    private static func inIsolatedChannelFiles(_ body: @MainActor (URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("osaurus-channel-accounts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let previousDiscord = DiscordConnectionConfigurationStore.overrideDirectory
        let previousSlack = SlackConnectionConfigurationStore.overrideDirectory
        DiscordConnectionConfigurationStore.overrideDirectory = directory
        SlackConnectionConfigurationStore.overrideDirectory = directory
        defer {
            DiscordConnectionConfigurationStore.overrideDirectory = previousDiscord
            SlackConnectionConfigurationStore.overrideDirectory = previousSlack
            try? FileManager.default.removeItem(at: directory)
        }
        try await body(directory)
    }

    // MARK: - Slack workspaces

    // MARK: - Declarative accounts[]

    @Test func accountsEntriesAreTargetsWithTheirOwnPath() {
        var extra = ChannelPlatformSection()
        extra.id = "Slack-T0ACME"
        extra.writeEnabled = true
        var primaryAgain = ChannelPlatformSection()
        primaryAgain.id = "slack"
        var slack = ChannelPlatformSection()
        slack.accounts = [extra, primaryAgain, ChannelPlatformSection()]
        var channels = ChannelsSection()
        channels.slack = slack

        let targets = ConfigChannelPlatform.slack.targets(in: channels)
        #expect(targets.map(\.connectionId) == ["slack", "slack-t0acme"])
        #expect(targets.map(\.path) == ["channels.slack", "channels.slack.accounts[Slack-T0ACME]"])
        #expect(targets.map(\.label) == ["slack", "slack slack-t0acme"])
        #expect(targets[1].section.writeEnabled == true)
        #expect(ConfigChannelPlatform.targets(in: nil).isEmpty)
    }

    @Test @MainActor func accountsEntriesAreValidated() {
        var noId = ChannelPlatformSection()
        noId.writeEnabled = true
        var primary = ChannelPlatformSection()
        primary.id = "discord"
        var twice = ChannelPlatformSection()
        twice.id = "discord-abc"
        var withToken = ChannelPlatformSection()
        withToken.id = "discord-abc"
        withToken.accounts = [ChannelPlatformSection()]
        var discord = ChannelPlatformSection()
        discord.accounts = [noId, primary, twice, withToken]
        var imessage = ChannelPlatformSection()
        imessage.accounts = [twice]
        var channels = ChannelsSection()
        channels.discord = discord
        channels.imessage = imessage

        var issues: [String] = []
        ConfigChannelAccounts.validate(channels, into: &issues)
        #expect(issues.contains { $0.hasPrefix("channels.discord.accounts[0].id") })
        #expect(issues.contains { $0.contains("is the primary account") })
        #expect(issues.contains { $0.contains("listed twice") })
        #expect(issues.contains { $0.contains("accounts don't nest") })
        #expect(issues.contains { $0.hasPrefix("channels.imessage.accounts") })

        let unknown = ConfigChannelPlatform.discord.targets(in: channels).first { !$0.isPrimary }
        #expect(unknown.map(ConfigChannelAccounts.isKnown) == false)
        #expect(unknown.map(ConfigChannelAccounts.unknownAccountIssue)?.contains("Settings → Channels") == true)
    }

    @Test @MainActor func aPlanNamingAMissingAccountIsRefused() {
        var account = ChannelPlatformSection()
        account.id = "telegram-\(UUID().uuidString.lowercased())"
        account.writeEnabled = true
        var telegram = ChannelPlatformSection()
        telegram.accounts = [account]
        var channels = ChannelsSection()
        channels.telegram = telegram
        var document = OsaurusConfigDocument()
        document.channels = channels
        #expect(throws: ConfigPlanIssues.self) {
            _ = try ConfigPlanner.plan(document: document, prune: false)
        }
    }
}
