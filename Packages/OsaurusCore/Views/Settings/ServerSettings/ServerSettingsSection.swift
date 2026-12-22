//
//  ServerSettingsSection.swift
//  osaurus
//
//  Anchor + grouping model for the Server → Settings sidebar
//  navigation. Each case is the `.id(...)` of one section card in
//  `ServerSettingsTabContent`; the sidebar uses these to render the
//  left rail and to drive `ScrollViewReader.scrollTo(...)`.
//

import SwiftUI

/// One anchor row in the Server → Settings sidebar. Order of the
/// `allCases` array is also the visual order in the panel (sidebar +
/// scroll content), so keep new cases inserted in the position they
/// should render.
enum ServerSettingsSection: String, CaseIterable, Hashable, Identifiable {
    case connection
    case globalProxy
    case authentication
    case context
    case requestLimits

    var id: String { rawValue }

    /// User-facing row title.
    var title: String {
        switch self {
        case .connection: return L("Connection")
        case .globalProxy: return L("Global Proxy")
        case .authentication: return L("Authentication")
        case .context: return L("Context Window")
        case .requestLimits: return L("Request Limits")
        }
    }

    /// SF Symbol used for the sidebar row icon.
    var icon: String {
        switch self {
        case .connection: return "network"
        case .globalProxy: return "shield.lefthalf.filled"
        case .authentication: return "key.horizontal"
        case .context: return "text.alignleft"
        case .requestLimits: return "shield.lefthalf.filled"
        }
    }

    var group: ServerSettingsSectionGroup {
        switch self {
        case .connection, .globalProxy, .authentication:
            return .server
        case .context, .requestLimits:
            return .limits
        }
    }
}

/// Sidebar group header. Order here drives the visual order of groups
/// in the sidebar; sections inside a group preserve `ServerSettingsSection.allCases` order.
enum ServerSettingsSectionGroup: String, CaseIterable, Hashable {
    case server
    case limits

    var title: String {
        switch self {
        case .server: return L("Server")
        case .limits: return L("Limits")
        }
    }

    /// Sections in this group, preserving `ServerSettingsSection.allCases` order.
    var sections: [ServerSettingsSection] {
        ServerSettingsSection.allCases.filter { $0.group == self }
    }
}
