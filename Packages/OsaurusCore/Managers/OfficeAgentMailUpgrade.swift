//
//  OfficeAgentMailUpgrade.swift
//  osaurus
//
//  ORBITA: Ufficio reads mail too (list, read, search, threads, save
//  attachments). New installs seed it with the Mail group on
//  (`OfficeAgentSeeder.record`); an Ufficio seeded by 0.3.0 gets Mail
//  added once. It never had it before, so this can't undo a choice of the
//  user, and the flag keeps a later "Mail off" in place.
//

import Foundation

@MainActor
enum OfficeAgentMailUpgrade {
    static let doneKey = "orbita.officeAgentMail.v1"

    static func runIfNeeded(manager: AgentManager, defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: doneKey) else { return }
        defaults.set(true, forKey: doneKey)
        guard var agent = manager.agent(for: OfficeAgentSeeder.agentId) else { return }
        guard let upgraded = upgradedApps(agent.settings.enabledAppleApps) else { return }
        agent.settings.enabledAppleApps = upgraded
        manager.update(agent)
    }

    /// The app set with Mail added, or nil when there is nothing to do
    /// (Mail already on, or the user turned the office group off).
    nonisolated static func upgradedApps(_ apps: Set<AppleApp>) -> Set<AppleApp>? {
        guard apps.contains(.office), !apps.contains(.mail) else { return nil }
        return apps.union([.mail])
    }
}
