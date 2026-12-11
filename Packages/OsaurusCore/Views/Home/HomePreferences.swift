//
//  HomePreferences.swift
//  osaurus
//
//  What Home shows, saved on this Mac. One shared instance, so every
//  window's Home follows a change at once.
//

import Combine
import Foundation

@MainActor
final class HomePreferences: ObservableObject {
    static let shared = HomePreferences()

    /// The sections that can be turned off, in page order. Needs you is
    /// always on.
    enum Section: String, CaseIterable, Identifiable {
        case startHere, lessons, board, fromTeam

        var id: String { rawValue }
        /// Also the section's settings search id.
        var key: String { "home.section.\(rawValue)" }
    }

    /// Where the retired "When Osaurus opens" choice was saved. Launch now
    /// always opens on Home.
    static let retiredLaunchSurfaceKey = "home.launchSurface"

    @Published private(set) var hidden: Set<Section>

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hidden = Set(
            Section.allCases.filter {
                (defaults.object(forKey: $0.key) as? Bool).map { !$0 } ?? Self.hiddenByDefault.contains($0)
            })
        defaults.removeObject(forKey: Self.retiredLaunchSurfaceKey)
    }

    func isShown(_ section: Section) -> Bool { !hidden.contains(section) }

    func setShown(_ section: Section, _ shown: Bool) {
        defaults.set(shown, forKey: section.key)
        if shown { hidden.remove(section) } else { hidden.insert(section) }
    }

    /// ORBITA's Home leads with its HUD. The Osaurus tutorials (Start here,
    /// Lessons) and the Osaurus team's news, which is fetched from
    /// osaurus.ai, start off; Customize turns them on.
    static let hiddenByDefault: Set<Section> = [.startHere, .lessons, .fromTeam]

    /// Back to the default sections.
    func reset() {
        for section in Section.allCases { defaults.removeObject(forKey: section.key) }
        hidden = Self.hiddenByDefault
    }

    /// Whether the first window opens on Home: only on a cold launch the
    /// person started, never one that showed onboarding (whose end lands on
    /// Home by itself).
    static func opensHomeAtLaunch(isColdStart: Bool, onboardingShown: Bool) -> Bool {
        isColdStart && !onboardingShown
    }
}
