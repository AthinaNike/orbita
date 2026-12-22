//
//  AgentChannelLiveProofReadiness.swift
//  osaurus
//
//  Release-proof readiness classification for native Agent Channels.
//

import Foundation

enum AgentChannelLiveProofStatus: String, Equatable, Sendable {
    case ready
    case blocked
}

struct AgentChannelLiveProofReadinessReport: Equatable, Sendable {
    let kind: AgentChannelKind
    let status: AgentChannelLiveProofStatus
    /// Release-proof wording, for diagnostics and the proof harness.
    let blockers: [String]
    /// The same gaps in plain words, naming the on-screen controls. Shown in
    /// the setup sheets.
    let steps: [String]
    let manualProof: [String]
    let notes: [String]

    init(
        kind: AgentChannelKind, status: AgentChannelLiveProofStatus, blockers: [String], steps: [String],
        manualProof: [String], notes: [String]
    ) {
        self.kind = kind
        self.status = status
        self.blockers = blockers
        var seen = Set<String>()
        self.steps = steps.filter { seen.insert($0).inserted }
        self.manualProof = manualProof
        self.notes = notes
    }

    var isReadyForLiveProof: Bool {
        status == .ready
    }
}

enum AgentChannelFeedbackSource: Equatable, Sendable {
    case nativeAgentChannel(AgentChannelKind)
    case legacyTelegramPlugin
    case unknown
}

struct AgentChannelFeedbackRouting: Equatable, Sendable {
    let source: AgentChannelFeedbackSource
    let appliesToNativeChannels: Bool
    let guidance: String
}

enum AgentChannelLiveProofReadiness {
    static func email(_ diagnostics: EmailChannelDiagnostics) -> AgentChannelLiveProofReadinessReport {
        var blockers: [String] = []
        var steps: [String] = []
        var manualProof: [String] = []
        var notes: [String] = diagnostics.notes
        let rooms = nonEmptyEntries(diagnostics.readableRoomIds)
        let senderAllowlist = nonEmptyEntries(diagnostics.senderAllowlist)

        if diagnostics.accountCount == 0 {
            blockers.append("Add a mail account (Mail app or IMAP) in Email settings.")
            steps.append(L("Choose a mail account in Connect."))
        }
        if !diagnostics.receiveEnabled {
            blockers.append("Turn on Receive Mail for local desktop receive proof.")
            steps.append(L("Turn on Receive Mail in Receiving."))
        }
        if rooms.isEmpty {
            blockers.append("Watch at least one mailbox.")
            steps.append(L("Watch at least one mailbox."))
        }
        if senderAllowlist.isEmpty {
            blockers.append("Add at least one allowed sender address or @domain.")
            steps.append(L("Add at least one allowed sender address or @domain in Receiving."))
        }
        if diagnostics.usesMailApp {
            if diagnostics.mailRunning == false {
                blockers.append("Open the Mail app; checks wait while it is closed.")
                steps.append(L("Open the Mail app; Osaurus checks mail only while it is open."))
            }
            if diagnostics.automationDenied {
                blockers.append(
                    "Allow Osaurus to control Mail in System Settings → Privacy & Security → Automation.")
                steps.append(L("Allow Osaurus to control Mail in System Settings → Privacy & Security → Automation."))
            }
        }
        if diagnostics.writeEnabled {
            for account in diagnostics.accountsWithoutSending {
                blockers.append("Add an SMTP server to \(account) or turn sending off.")
                steps.append(L("Add an outgoing (SMTP) server to \(account), or turn off Allow Sending Email."))
            }
        }
        appendDiagnosticFailures(diagnostics.failures, to: &blockers, steps: &steps)

        if diagnostics.writeEnabled {
            manualProof.append("Receive one email from an allowed sender and confirm the reply arrives in the same thread.")
        } else {
            notes.append("Email sending is off; live proof can cover receive and drafts only.")
        }
        manualProof.append("Confirm mail from a sender that is not allowed is recorded as denied, not answered.")
        manualProof.append("Restart Osaurus and confirm no message is answered twice and the position is kept.")

        return AgentChannelLiveProofReadinessReport(
            kind: .email,
            status: blockers.isEmpty ? .ready : .blocked,
            blockers: blockers,
            steps: steps,
            manualProof: manualProof,
            notes: notes
        )
    }

    static func routeFeedback(source: AgentChannelFeedbackSource) -> AgentChannelFeedbackRouting {
        switch source {
        case .nativeAgentChannel(let kind):
            return AgentChannelFeedbackRouting(
                source: source,
                appliesToNativeChannels: true,
                guidance: "Investigate the native \(providerName(kind)) Agent Channel path."
            )
        case .legacyTelegramPlugin:
            return AgentChannelFeedbackRouting(
                source: source,
                appliesToNativeChannels: false,
                guidance: "Investigate the legacy Telegram plugin separately. Do not claim the native Telegram Agent Channel fixed this path until the plugin is tested or a migration is complete."
            )
        case .unknown:
            return AgentChannelFeedbackRouting(
                source: source,
                appliesToNativeChannels: false,
                guidance: "Clarify whether the report came from native Agent Channels or a legacy plugin before assigning it to the channel implementation."
            )
        }
    }

    private static func providerName(_ kind: AgentChannelKind) -> String {
        switch kind {
        case .discord:
            return "Discord"
        case .slack:
            return "Slack"
        case .telegram:
            return "Telegram"
        case .imessage:
            return "iMessage"
        case .whatsapp:
            return "WhatsApp"
        case .email:
            return "Email"
        case .n8n:
            return "n8n"
        case .customHTTP:
            return "Custom HTTP"
        }
    }

    private static func nonEmptyEntries(_ values: [String]) -> [String] {
        values.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private static func appendDiagnosticFailures(
        _ failures: [String], to blockers: inout [String], steps: inout [String]
    ) {
        for failure in failures where !failure.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            blockers.append(failure)
            steps.append(failure)
        }
    }
}
