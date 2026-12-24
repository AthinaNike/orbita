//
//  WorkflowInstallToastsTests.swift
//  osaurus
//
//  The background install's toasts and its row on Workflows Home: one
//  progress toast while the installer is not on screen, gone while it is
//  or once closed, and one toast when the install is ready (which then
//  leaves Home) or stops.
//

import Foundation
import Testing

@testable import OsaurusCore

@MainActor
@Suite(.serialized)
struct WorkflowInstallToastsTests {

    private final class Machine {
        var sandboxFails = false
        var sandboxReady = false
        var packagesReady = false
    }

    private struct Boom: LocalizedError {
        var errorDescription: String? { "The sandbox could not start." }
    }

    private func coordinator(_ machine: Machine) -> WorkflowInstallCoordinator {
        WorkflowInstallCoordinator(
            environment: .init(
                provisionSandbox: {
                    if machine.sandboxFails { throw Boom() }
                    while !machine.sandboxReady { try await Task.sleep(nanoseconds: 2_000_000) }
                },
                installPackages: { _, _ in
                    while !machine.packagesReady { try await Task.sleep(nanoseconds: 2_000_000) }
                },
                check: { SetupReport(subjectId: $0.subjectID, items: []) },
                commit: { _ in UUID() },
                storeURL: nil,
                now: { Date() },
                tickInterval: nil,
                retryDelays: []))
    }

    private let name = "Toast Forge \(UUID().uuidString.prefix(6))"

    private var subject: WorkflowSetupSubject {
        WorkflowSetupSubject(
            mode: .install, template: Template(name: name, payload: .workflow(WorkflowDefinition())),
            bindings: InstallBindings(), name: name)
    }

    private let packagesItem = WorkflowInstallPlan.Item(
        id: "packages", work: .packages([WorkflowDependency(manager: .pip, packages: ["yt-dlp"])]), title: "Tools",
        detail: "", activity: "Installing the tools it uses", covers: [])

    private let sandboxItem = WorkflowInstallPlan.Item(
        id: "sandbox", work: .sandbox, title: "Sandbox", detail: "", activity: "Setting up the sandbox", covers: [])

    private var mine: [Toast] { ToastManager.shared.toasts.filter { $0.title.contains(name) } }

    /// Lets the coordinator's tasks and the toaster's main-queue hop run.
    private func settle() async throws {
        for _ in 0 ..< 10 { await Task.yield() }
        try await Task.sleep(nanoseconds: 50_000_000)
    }

    private func withToasts(_ body: () async throws -> Void) async throws {
        let original = ToastManager.shared.configuration
        var enabled = original
        enabled.enabled = true
        ToastManager.shared.updateConfiguration(enabled)
        defer {
            for toast in mine { ToastManager.shared.dismiss(id: toast.id) }
            ToastManager.shared.updateConfiguration(original)
        }
        try await body()
    }

    @Test
    func aBackgroundInstallShowsOneProgressToastThatFollowsIt() async throws {
        try await withToasts {
            let machine = Machine()
            let coordinator = coordinator(machine)
            let toaster = WorkflowInstallToasts(coordinator: coordinator)
            toaster.start()
            defer { withExtendedLifetime(toaster) {} }
            let id = coordinator.start(subject, items: [sandboxItem, packagesItem])
            coordinator.tick()
            try await settle()

            #expect(mine.count == 1)
            #expect(mine.first?.type == .loading)
            #expect(mine.first?.actionTitle == "Show")
            let first = try #require(mine.first?.progress)

            machine.sandboxReady = true
            coordinator.tick()
            try await settle()
            #expect(mine.count == 1)
            #expect((mine.first?.progress ?? 0) > first)
            #expect(coordinator.job(id: id)?.phase == .running)
        }
    }

    @Test
    func theInstallerOnScreenHidesTheToast() async throws {
        try await withToasts {
            let coordinator = coordinator(Machine())
            let toaster = WorkflowInstallToasts(coordinator: coordinator)
            toaster.start()
            defer { withExtendedLifetime(toaster) {} }
            let subject = subject
            coordinator.setPresented(subject.template.id, true)
            _ = coordinator.start(subject, items: [sandboxItem, packagesItem])
            coordinator.tick()
            try await settle()
            #expect(mine.isEmpty)

            coordinator.setPresented(subject.template.id, false)
            try await settle()
            #expect(mine.count == 1)

            coordinator.setPresented(subject.template.id, true)
            try await settle()
            #expect(mine.isEmpty)
        }
    }

    @Test
    func aClosedProgressToastStaysClosed() async throws {
        try await withToasts {
            let machine = Machine()
            let coordinator = coordinator(machine)
            let toaster = WorkflowInstallToasts(coordinator: coordinator)
            toaster.start()
            defer { withExtendedLifetime(toaster) {} }
            _ = coordinator.start(subject, items: [sandboxItem, packagesItem])
            coordinator.tick()
            try await settle()
            let toast = try #require(mine.first)
            ToastManager.shared.dismiss(id: toast.id, reason: .user)

            machine.sandboxReady = true
            coordinator.tick()
            try await settle()
            #expect(mine.isEmpty)
        }
    }

    @Test
    func aFinishedInstallSaysTryItAndLeavesHome() async throws {
        try await withToasts {
            let machine = Machine()
            let coordinator = coordinator(machine)
            let toaster = WorkflowInstallToasts(coordinator: coordinator)
            toaster.start()
            defer { withExtendedLifetime(toaster) {} }
            let id = coordinator.start(subject, items: [sandboxItem, packagesItem])
            coordinator.tick()
            try await settle()

            machine.sandboxReady = true
            machine.packagesReady = true
            coordinator.tick()
            try await settle()

            #expect(mine.count == 1)
            #expect(mine.first?.type == .success)
            #expect(mine.first?.actionTitle == "Try It")
            #expect(coordinator.job(id: id) == nil)
        }
    }

    @Test
    func aStoppedInstallSaysSoOnce() async throws {
        try await withToasts {
            let machine = Machine()
            machine.sandboxFails = true
            let coordinator = coordinator(machine)
            let toaster = WorkflowInstallToasts(coordinator: coordinator)
            toaster.start()
            defer { withExtendedLifetime(toaster) {} }
            let id = coordinator.start(subject, items: [sandboxItem])
            try await settle()
            coordinator.tick()
            try await settle()
            guard case .failed = coordinator.job(id: id)?.phase else {
                Issue.record("expected the install to stop")
                return
            }
            coordinator.tick()
            try await settle()

            #expect(mine.count == 1)
            #expect(mine.first?.type == .warning)
            #expect(mine.first?.message == "The sandbox could not start.")
        }
    }

    // MARK: - Home

    @Test
    func theHomeRowSaysHowFarAlongItIs() async throws {
        let machine = Machine()
        machine.sandboxReady = true
        let coordinator = coordinator(machine)
        let id = coordinator.start(subject, items: [sandboxItem, packagesItem])
        try await settle()
        coordinator.tick()
        let job = try #require(coordinator.job(id: id))

        #expect(WorkflowsInstalling.status(job.phase) == .running)
        #expect(WorkflowsInstalling.line(job).hasPrefix("50% · Installing the tools it uses"))
        #expect(WorkflowsInstalling.status(.needsYou) == .awaitingUser)
    }

    @Test
    func anInstallInProgressIsNotAFirstRun() {
        #expect(!WorkflowsView.isFirstRun(installed: .shared, drafts: .shared, installing: true))
    }
}
