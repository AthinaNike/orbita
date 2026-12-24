//
//  NotificationChannels.swift
//  osaurus
//
//  The delivery side of `AttentionCenter`: one channel per place a person
//  can be reached. Desktop lives in `DesktopNotificationChannel.swift`.
//
//  - In-app: a toast that opens the conversation, plus the Tasks badge.
//

import Foundation
import os

@MainActor
protocol NotificationChannel: AnyObject {
    var id: NotificationChannelID { get }
    /// Static capability: which kinds this channel can carry at all.
    func supports(_ kind: AttentionKind) -> Bool
    /// Runtime gating (focus, missing transport). Called after preferences.
    func shouldDeliver(_ item: AttentionItem) -> Bool
    func deliver(_ item: AttentionItem)
    func retract(_ item: AttentionItem)
}

extension NotificationChannel {
    func supports(_ kind: AttentionKind) -> Bool { true }
    func shouldDeliver(_ item: AttentionItem) -> Bool { true }
}

// MARK: - In-app

@MainActor
final class InAppAttentionChannel: NotificationChannel {
    static let shared = InAppAttentionChannel()

    let id = NotificationChannelID.inApp
    private var toasts: [UUID: UUID] = [:]

    func shouldDeliver(_ item: AttentionItem) -> Bool {
        // The person is already looking at the card.
        if let sessionId = item.sessionId, ChatWindowManager.shared.isSessionFrontmost(sessionId) { return false }
        return true
    }

    func deliver(_ item: AttentionItem) {
        ManagementBadgeStore.shared.refreshNow()
        // The tool permission panel is its own floating window.
        guard item.kind != .toolApproval else { return }
        let action: ToastAction =
            item.sessionId.map { .openChatSession(sessionId: $0, agentId: item.agentId) }
            ?? .openSettings(tab: (item.kind.isBlocking ? ManagementTab.approvals : .insights).rawValue)
        let toast = ToastManager.shared.action(
            item.title,
            message: item.body.isEmpty ? nil : item.body,
            action: action,
            buttonTitle: item.sessionId == nil ? L("Open") : L("Open Chat"),
            timeout: item.kind.isBlocking ? 0 : 8
        )
        toasts[item.id] = toast
        let itemId = item.id
        let blocking = item.kind.isBlocking
        ToastManager.shared.onDismiss(of: toast) { [weak self] reason in
            self?.toasts.removeValue(forKey: itemId)
            // Closing a notice, or opening it, dismisses it everywhere. A
            // notice that only timed out stays on the phone.
            guard !blocking else { return }
            switch reason {
            case .user, .action: AttentionCenter.shared.retract(id: itemId)
            case .expired, .programmatic: break
            }
        }
    }

    func retract(_ item: AttentionItem) {
        if let toast = toasts.removeValue(forKey: item.id) { ToastManager.shared.dismiss(id: toast) }
        ManagementBadgeStore.shared.refreshNow()
    }
}
