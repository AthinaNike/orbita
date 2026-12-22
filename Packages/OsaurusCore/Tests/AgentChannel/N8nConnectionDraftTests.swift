//
//  N8nConnectionDraftTests.swift
//  osaurus
//
//  Tests for the n8n setup sheet's draft model: connection <-> draft round
//  trip, the fields the sheet forces (kind, space) and the
//  Connection Center badge derived from a stored row.
//

import Foundation
import Testing

@testable import OsaurusCore

struct N8nConnectionDraftTests {
    private static let agentId = UUID()
    /// One event answering on `n8n-local`; who answers lives in Events, not the draft.
    private static let listening = EventTestFixtures.listeners(
        agents: [(agentId, [])], kind: .n8n, connectionId: "n8n-local")

    private static func connection() -> AgentChannelConnection {
        AgentChannelConnection(
            id: "n8n-local",
            name: "n8n local",
            kind: .n8n,
            enabled: true,
            supportedActions: [.diagnostics],
            spaceAllowlist: [AgentChannelN8nConfiguration.spaceId],
            inboundAuthorization: AgentChannelInboundAuthorizationPolicy(
                senderAllowlist: ["tpae", "workflow"],
                roomAllowlist: ["n8n-test"],
                allowBotMessages: true
            ),
            n8n: AgentChannelN8nConfiguration(
                inboundVerification: AgentChannelN8nInboundVerification(
                    method: .sharedSecretHeader,
                    headerName: "X-Custom-Secret"
                ),
                secretName: "webhook",
                remoteTransportPolicy: .plaintextAllowed,
                outbound: AgentChannelN8nOutboundConfiguration(
                    webhookURL: "https://n8n.example.com/webhook/reply",
                    signBodies: false
                )
            )
        )
    }

    @Test func connectionRoundTripsThroughTheDraft() {
        let original = Self.connection()
        let draft = N8nConnectionDraft(connection: original)

        #expect(!draft.isNew)
        #expect(draft.originalId == "n8n-local")
        #expect(draft.verificationMethod == .sharedSecretHeader)
        #expect(draft.verificationHeaderName == "X-Custom-Secret")
        #expect(draft.plaintextAllowed)
        // Legacy row without a stored location: plaintext implies LAN.
        #expect(draft.callerLocation == .lan)
        #expect(draft.idWasEdited)
        #expect(draft.conversationAllowlistText == "n8n-test")
        #expect(draft.senderAllowlistText == "tpae\nworkflow")
        #expect(draft.allowBotMessages)
        #expect(draft.outboundWebhookURL == "https://n8n.example.com/webhook/reply")
        #expect(!draft.outboundSignBodies)
        #expect(draft.keychainPluginId == "osaurus.agent-channel.n8n-local")

        let rebuilt = draft.connection()
        #expect(rebuilt.id == original.id)
        #expect(rebuilt.name == original.name)
        #expect(rebuilt.kind == .n8n)
        #expect(rebuilt.spaceAllowlist == [AgentChannelN8nConfiguration.spaceId])
        #expect(rebuilt.inboundAuthorization.senderAllowlist == ["tpae", "workflow"])
        #expect(rebuilt.inboundAuthorization.roomAllowlist == ["n8n-test"])
        #expect(rebuilt.inboundAuthorization.allowBotMessages)
        #expect(rebuilt.n8n?.inboundVerification == original.n8n?.inboundVerification)
        #expect(rebuilt.n8n?.remoteTransportPolicy == .plaintextAllowed)
        // The inferred location is persisted on the next save.
        #expect(rebuilt.n8n?.callerLocation == .lan)
        #expect(rebuilt.n8n?.outbound == original.n8n?.outbound)
    }

    @Test func newDraftBuildsAPollOnlyConnectionWithSafeDefaults() {
        var draft = N8nConnectionDraft()
        draft.id = "  N8N Local  "
        draft.conversationAllowlistText = "n8n-test, ops\n\n"
        draft.senderAllowlistText = "tpae"

        #expect(draft.isNew)
        let built = draft.connection()
        #expect(built.id == AgentChannelConnection.normalizedId("N8N Local"))
        // Empty display name falls back to the id.
        #expect(built.name == built.id)
        #expect(built.enabled)
        #expect(built.supportedActions == [.diagnostics])
        #expect(built.customHTTP == nil)
        #expect(!built.writeEnabled)
        #expect(built.inboundAuthorization.roomAllowlist == ["n8n-test", "ops"])
        #expect(built.n8n?.inboundVerification.method == .hmacSHA256)
        #expect(built.n8n?.inboundVerification.headerName == nil)
        #expect(built.n8n?.remoteTransportPolicy == .secureChannelRequired)
        // No location chosen yet: a new, non-plaintext draft is This Mac.
        #expect(built.n8n?.callerLocation == .thisMac)
        #expect(built.n8n?.outbound.isConfigured == false)
        #expect(built.n8n?.outbound.signBodies == true)
    }

    @Test func callerLocationRoundTripsAndOwnsThePlaintextDecision() throws {
        var draft = N8nConnectionDraft()
        draft.id = "n8n-docker"
        draft.callerLocation = .dockerDesktop
        // The sheet clears this when leaving LAN; the model also refuses to
        // persist plaintext for a non-LAN location.
        draft.plaintextAllowed = true
        let docker = draft.connection()
        #expect(docker.n8n?.callerLocation == .dockerDesktop)
        #expect(docker.n8n?.remoteTransportPolicy == .secureChannelRequired)

        let reopened = N8nConnectionDraft(connection: docker)
        #expect(reopened.callerLocation == .dockerDesktop)
        #expect(!reopened.plaintextAllowed)

        draft.callerLocation = .lan
        let lan = draft.connection()
        #expect(lan.n8n?.callerLocation == .lan)
        #expect(lan.n8n?.remoteTransportPolicy == .plaintextAllowed)

        // Persisted JSON carries the field and older rows decode without it.
        let data = try JSONEncoder().encode(docker)
        let json = String(decoding: data, as: UTF8.self)
        #expect(json.contains("\"callerLocation\":\"docker_desktop\""))
        let legacy = try JSONDecoder().decode(
            AgentChannelN8nConfiguration.self,
            from: Data(#"{"inboundVerification":{"method":"hmac_sha256"},"remoteTransportPolicy":"plaintext_allowed"}"#.utf8)
        )
        #expect(legacy.callerLocation == nil)
        #expect(legacy.effectiveCallerLocation == .lan)
        #expect(AgentChannelN8nConfiguration().effectiveCallerLocation == .thisMac)
        // A location ORBITA no longer offers (hosted n8n through a relay) reads as not chosen.
        let retired = try JSONDecoder().decode(
            AgentChannelN8nConfiguration.self,
            from: Data(#"{"inboundVerification":{"method":"hmac_sha256"},"callerLocation":"remote"}"#.utf8)
        )
        #expect(retired.callerLocation == nil)
    }

    /// A pre-redesign Secure-Channel row could have been This Mac, Docker
    /// or a retired relay setup; the draft must not guess.
    @Test func legacySecureChannelConnectionLeavesTheLocationUnanswered() {
        var stored = Self.connection()
        stored.n8n?.remoteTransportPolicy = .secureChannelRequired
        stored.n8n?.callerLocation = nil

        let draft = N8nConnectionDraft(connection: stored)
        #expect(!draft.isNew)
        #expect(draft.callerLocation == nil)
        #expect(!draft.plaintextAllowed)

        // Plaintext is only ever offered for LAN, so that legacy signal is safe to pre-select.
        var lanLegacy = Self.connection()
        lanLegacy.n8n?.callerLocation = nil
        #expect(lanLegacy.n8n?.remoteTransportPolicy == .plaintextAllowed)
        #expect(N8nConnectionDraft(connection: lanLegacy).callerLocation == .lan)

        // A stored location always wins over inference.
        var docker = Self.connection()
        docker.n8n?.remoteTransportPolicy = .secureChannelRequired
        docker.n8n?.callerLocation = .dockerDesktop
        #expect(N8nConnectionDraft(connection: docker).callerLocation == .dockerDesktop)
    }

    @Test func connectionIdSlugFollowsTheDisplayName() {
        #expect(N8nConnectionSlug.make(from: "Accounting Channel") == "n8n-accounting-channel")
        #expect(N8nConnectionSlug.make(from: "  Café  Ops!!  ") == "n8n-cafe-ops")
        #expect(N8nConnectionSlug.make(from: "n8n-already-prefixed") == "n8n-already-prefixed")
        #expect(N8nConnectionSlug.make(from: "N8N") == "n8n")
        #expect(N8nConnectionSlug.make(from: "") == "")
        #expect(N8nConnectionSlug.make(from: "!!!") == "")
        // Every slug is a valid, already-normalized connection id.
        for name in ["Accounting Channel", "Café Ops", "a__b--c"] {
            let slug = N8nConnectionSlug.make(from: name)
            #expect(AgentChannelConnection.normalizedId(slug) == slug)
        }
        // A fresh draft has an untouched id; a loaded one is considered edited.
        #expect(!N8nConnectionDraft().idWasEdited)
        #expect(N8nConnectionDraft(connection: Self.connection()).idWasEdited)
    }

    @Test func connectionCenterBadgeReflectsAuthorizationDispatchAndPush() {
        var connection = Self.connection()
        #expect(
            AgentChannelConnectionCenterView.customBadge(for: connection, listeners: Self.listening).label
                == "\(L("Header")) · \(L("Enabled (push + poll)"))"
        )

        connection.n8n?.outbound = AgentChannelN8nOutboundConfiguration()
        #expect(
            AgentChannelConnectionCenterView.customBadge(for: connection, listeners: Self.listening).label
                == "\(L("Header")) · \(L("Enabled (poll replies)"))"
        )

        // Empty allowlists are the expected state before the first workflow
        // is approved, so they read as waiting rather than as a warning.
        connection.inboundAuthorization.senderAllowlist = []
        let noSenders = AgentChannelConnectionCenterView.customBadge(for: connection, listeners: Self.listening)
        #expect(noSenders.label == L("Waiting for first workflow"))
        #expect(noSenders.tone == .neutral)

        // A pending first-contact request outranks everything but Disabled.
        let pending = AgentChannelConnectionCenterView.customBadge(for: connection, pendingApprovals: 2, listeners: Self.listening)
        // The view formats `L("\(n) waiting for approval")`; the English render is pinned here.
        #expect(pending.label == "2 waiting for approval")
        #expect(pending.tone == .warning)

        let noAgent = AgentChannelConnectionCenterView.customBadge(for: connection, listeners: ChannelEventListeners())
        #expect(noAgent.label == L("No automation yet"))
        #expect(noAgent.tone == .warning)

        connection.enabled = false
        #expect(AgentChannelConnectionCenterView.customBadge(for: connection, listeners: Self.listening).label == L("Disabled"))
        #expect(
            AgentChannelConnectionCenterView.customBadge(for: connection, pendingApprovals: 1, listeners: Self.listening).label == L("Disabled")
        )
    }

    @Test func connectionCenterBadgeIncludesVerifyModeAndKillSwitch() {
        var hmac = Self.connection()
        hmac.n8n?.inboundVerification = AgentChannelN8nInboundVerification(method: .hmacSHA256)
        #expect(
            AgentChannelConnectionCenterView.n8nBadge(for: hmac, writesEnabled: true, listeners: Self.listening).label
                == "\(L("HMAC")) · \(L("Enabled (push + poll)"))"
        )

        let blocked = AgentChannelConnectionCenterView.n8nBadge(for: hmac, writesEnabled: false, listeners: Self.listening)
        #expect(blocked.label == "\(L("HMAC")) · \(L("Push blocked"))")
        #expect(blocked.tone == .warning)

        hmac.n8n?.outbound = AgentChannelN8nOutboundConfiguration()
        hmac.writeEnabled = false
        #expect(
            AgentChannelConnectionCenterView.n8nBadge(for: hmac, writesEnabled: false, listeners: Self.listening).label
                == "\(L("HMAC")) · \(L("Enabled (poll replies)"))"
        )
    }

    @Test func setupRailIsN8nShapedAndDoesNotReuseDiscordCaptions() {
        let ids = N8nSetupSection.sections.map(\.id)
        // Everything the pairing code needs (id, location, bound agent + relay)
        // precedes Pair; allowlists are filled by first contact in Prove it.
        #expect(ids == ["basics", "location", "reply", "connect", "live"])
        #expect(N8nSetupSection.requiredSectionIds == ["basics", "location", "reply", "connect"])
        #expect(N8nSetupSection.fallbackSectionId == "live")
        #expect(N8nSetupSection.basics.title == L("Name it"))
        #expect(N8nSetupSection.location.title == L("Where is your n8n?"))
        #expect(N8nSetupSection.howOsaurusReplies.title == L("Who answers?"))
        #expect(N8nSetupSection.connect.title == L("Pair"))
        #expect(N8nSetupSection.liveCheck.title == L("Prove it"))
        #expect(N8nSetupSection.connect.caption == L("Pairing code"))
        #expect(N8nSetupSection.location.caption == L("This Mac, Docker or LAN"))
        #expect(N8nSetupSection.liveCheck.caption == L("Approve workflows, verify"))
        // Removed channels' captions must not appear on the n8n rail.
        for section in N8nSetupSection.sections {
            #expect(section.caption != L("Account and access"))
            #expect(section.caption != L("Rooms and people"))
        }
    }

    @Test func callerLocationCopyExplainsTheConsequence() {
        #expect(AgentChannelN8nCallerLocation.allCases.map(\.rawValue) == ["this_mac", "docker_desktop", "lan"])
        #expect(AgentChannelN8nCallerLocation.lan.summary.contains("exposed"))
        #expect(AgentChannelN8nCallerLocation.dockerDesktop.summary.contains("host.docker.internal"))
        #expect(AgentChannelN8nCallerLocation.inferred(plaintextAllowed: true) == .lan)
        #expect(AgentChannelN8nCallerLocation.inferred(plaintextAllowed: false) == .thisMac)
    }

    @Test func catalogTaglineIsN8nShaped() {
        #expect(
            AgentChannelAddCatalog.tagline(for: .n8n)
                == L("Guided setup — n8n HTTP Request in, poll or webhook out")
        )
    }
}
