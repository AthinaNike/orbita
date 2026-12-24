//
//  AgentChannelTransportRuntime.swift
//  osaurus
//
//  Receive transport primitives and the supervisor of the channels that
//  listen for messages.
//

import AppKit
import Foundation
import Network

/// The counts of one receive pass.
struct AgentChannelReceiveBatchSummary: Equatable, Sendable {
    var received: Int
    var stored: Int
    var dispatchAttempted: Int
    var dispatchSuppressed: Int
}

protocol AgentChannelTransportSleeping: Sendable {
    func sleep(for duration: TimeInterval) async throws
}

struct AgentChannelTransportTaskSleeper: AgentChannelTransportSleeping {
    func sleep(for duration: TimeInterval) async throws {
        let clamped = min(max(duration, 0), 3_600)
        guard clamped > 0 else { return }
        try await Task.sleep(nanoseconds: UInt64((clamped * 1_000_000_000).rounded()))
    }
}

actor AgentChannelTransportSupervisor {
    static let shared = AgentChannelTransportSupervisor()

    private let emailRuntime: EmailChannelTransportRuntime
    private var observingSystem = false
    private var pathMonitor: NWPathMonitor?
    /// Interfaces of the last satisfied network path; a change means open
    /// connections are likely dead.
    private var lastSatisfiedPathSignature: String?
    private var listenerRestartTask: Task<Void, Never>?

    init(emailRuntime: EmailChannelTransportRuntime = .shared) {
        self.emailRuntime = emailRuntime
    }

    func startFromLaunch() async {
        observeSystemChanges()
        await emailRuntime.observeChanges()
        await emailRuntime.refresh(atLaunch: true)
    }

    /// Mailbox checks follow `email.json`; saving it or editing an account
    /// also refreshes on its own.
    func refreshEmailRuntime() async {
        await emailRuntime.refresh()
    }

    /// Connections go quiet after sleep or a network switch without
    /// erroring, so listeners restart on wake and whenever the
    /// network comes back on a different interface.
    private func observeSystemChanges() {
        guard !observingSystem else { return }
        observingSystem = true
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: nil
        ) { [weak self] _ in
            Task { await self?.scheduleListenerRestart() }
        }
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            let signature = path.availableInterfaces.map(\.name).sorted().joined(separator: ",")
            Task { await self?.handleNetworkPath(satisfied: satisfied, signature: signature) }
        }
        monitor.start(queue: DispatchQueue(label: "ai.osaurus.channels.pathmonitor"))
    }

    func handleNetworkPath(satisfied: Bool, signature: String) {
        guard satisfied else {
            lastSatisfiedPathSignature = ""
            return
        }
        defer { lastSatisfiedPathSignature = signature }
        guard let previous = lastSatisfiedPathSignature, previous != signature else { return }
        scheduleListenerRestart()
    }

    /// Coalesces bursts of wake and path events into one restart.
    func scheduleListenerRestart(after delay: TimeInterval = 2) {
        listenerRestartTask?.cancel()
        listenerRestartTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.restartNetworkListeners()
        }
    }

    /// Re-checks the mailboxes now rather than after a request timeout.
    func restartNetworkListeners() async {
        await emailRuntime.refresh()
    }

    func stop() async {
        await emailRuntime.stop()
    }
}
