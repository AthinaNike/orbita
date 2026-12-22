//
//  ChannelAccountTests.swift
//  osaurusTests
//
//  One channel connection per account: ids, the derived registry, each
//  account's own settings and service, removal, the move of stored
//  rows between Email accounts, and `channels.<p>.accounts[]`.
//

import Foundation
import Testing

@testable import OsaurusCore

@Suite("Channel accounts", .serialized)
struct ChannelAccountTests {

    // MARK: - Ids

    @Test func thePrimaryKeepsTheChannelIdAndExtrasArePrefixed() {
        #expect(ChannelAccounts.connectionId(emailAccount: " Work-1 ") == "email-work-1")
        #expect(ChannelAccounts.isPrimary("Email"))
        #expect(!ChannelAccounts.isPrimary("email-abc"))
        #expect(ChannelAccounts.isReserved("email"))
        #expect(ChannelAccounts.isReserved("email-work-1"))
        #expect(!ChannelAccounts.isReserved("ops-webhook"))
    }

    @Test func accountNamesShowTheChannelThenTheAccount() {
        let extra = ChannelAccount(
            kind: .email, connectionId: "email-home", name: "Home", isPrimary: false, reference: nil)
        #expect(extra.displayName == "Email · Home")
        let primary = ChannelAccount(
            kind: .email, connectionId: "email", name: "Email", isPrimary: true, reference: nil)
        #expect(primary.displayName == "Email")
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

    // MARK: - Declarative accounts[]

    @Test func accountsEntriesAreTargetsWithTheirOwnPath() {
        var extra = ChannelPlatformSection()
        extra.id = "Email-Work"
        extra.writeEnabled = true
        var primaryAgain = ChannelPlatformSection()
        primaryAgain.id = "email"
        var email = ChannelPlatformSection()
        email.accounts = [extra, primaryAgain, ChannelPlatformSection()]
        var channels = ChannelsSection()
        channels.email = email

        let targets = ConfigChannelPlatform.email.targets(in: channels)
        #expect(targets.map(\.connectionId) == ["email", "email-work"])
        #expect(targets.map(\.path) == ["channels.email", "channels.email.accounts[Email-Work]"])
        #expect(targets.map(\.label) == ["email", "email email-work"])
        #expect(targets[1].section.writeEnabled == true)
        #expect(ConfigChannelPlatform.targets(in: nil).isEmpty)
    }

    @Test @MainActor func accountsEntriesAreValidated() {
        var noId = ChannelPlatformSection()
        noId.writeEnabled = true
        var primary = ChannelPlatformSection()
        primary.id = "email"
        var twice = ChannelPlatformSection()
        twice.id = "email-abc"
        var nested = ChannelPlatformSection()
        nested.id = "email-abc"
        nested.accounts = [ChannelPlatformSection()]
        var email = ChannelPlatformSection()
        email.accounts = [noId, primary, twice, nested]
        var channels = ChannelsSection()
        channels.email = email

        var issues: [String] = []
        ConfigChannelAccounts.validate(channels, into: &issues)
        #expect(issues.contains { $0.hasPrefix("channels.email.accounts[0].id") })
        #expect(issues.contains { $0.contains("is the primary account") })
        #expect(issues.contains { $0.contains("listed twice") })
        #expect(issues.contains { $0.contains("accounts don't nest") })

        let unknown = ConfigChannelPlatform.email.targets(in: channels).first { !$0.isPrimary }
        #expect(unknown.map(ConfigChannelAccounts.isKnown) == false)
        #expect(unknown.map(ConfigChannelAccounts.unknownAccountIssue)?.contains("no Email account") == true)
    }

    @Test @MainActor func aPlanNamingAMissingAccountIsRefused() {
        var account = ChannelPlatformSection()
        account.id = "email-\(UUID().uuidString.lowercased())"
        account.writeEnabled = true
        var email = ChannelPlatformSection()
        email.accounts = [account]
        var channels = ChannelsSection()
        channels.email = email
        var document = OsaurusConfigDocument()
        document.channels = channels
        #expect(throws: ConfigPlanIssues.self) {
            _ = try ConfigPlanner.plan(document: document, prune: false)
        }
    }
}
