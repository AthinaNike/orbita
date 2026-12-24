//
//  WorkflowInstallCoordinatorTests.swift
//  osaurus
//
//  The background install: sandbox and packages, quiet retries, the check that
//  decides between installing and asking, cancel, and resuming after a
//  relaunch. Every service is faked.
//

import Foundation
import Testing

@testable import OsaurusCore

@MainActor
private final class FakeMachine {

    var log: [String] = []
    var blockers: [SetupItem] = []
    var installedID = UUID()
    var commits = 0
    var provisionError: Error?
    var packageError: Error?
    var now = Date(timeIntervalSince1970: 1_000)

    func environment(storeURL: URL? = nil) -> WorkflowInstallCoordinator.Environment {
        WorkflowInstallCoordinator.Environment(
            provisionSandbox: {
                self.log.append("sandbox")
                if let error = self.provisionError { throw error }
            },
            installPackages: { deps, _ in
                if let error = self.packageError { throw error }
                self.log.append("packages:" + deps.map(\.id).joined(separator: ","))
            },
            check: { subject in SetupReport(subjectId: subject.subjectID, items: self.blockers) },
            commit: { _ in
                self.commits += 1
                return self.installedID
            },
            storeURL: storeURL,
            now: { self.now },
            tickInterval: nil,
            retryDelays: [5, 20])
    }
}

private struct Boom: LocalizedError {
    var errorDescription: String? { "boom" }
}

@MainActor
@Suite(.serialized)
struct WorkflowInstallCoordinatorTests {

    private let subject = WorkflowSetupSubject(
        mode: .install, template: Template(name: "Character Forge", payload: .workflow(WorkflowDefinition())),
        bindings: InstallBindings(), name: "Character Forge")

    private var sandboxItem: WorkflowInstallPlan.Item {
        .init(id: "sandbox", work: .sandbox, title: "Sandbox", detail: "", activity: "Setting up", covers: [])
    }

    private var packagesItem: WorkflowInstallPlan.Item {
        .init(
            id: "packages", work: .packages([WorkflowDependency(manager: .pip, packages: ["yt-dlp"])]), title: "Tools",
            detail: "", activity: "Installing", covers: [])
    }

    /// Lets the coordinator's own tasks run.
    private func settleTasks() async {
        for _ in 0 ..< 10 { await Task.yield() }
    }

    // MARK: - Installing

    @Test
    func aWorkflowWithNothingToDownloadInstallsAtOnce() {
        let machine = FakeMachine()
        let coordinator = WorkflowInstallCoordinator(environment: machine.environment())
        let id = coordinator.start(subject, items: [])
        #expect(coordinator.job(id: id)?.phase == .done(installedID: machine.installedID))
    }

    @Test
    func startingTheSameWorkflowAgainKeepsOneJob() {
        let machine = FakeMachine()
        let coordinator = WorkflowInstallCoordinator(environment: machine.environment())
        let first = coordinator.start(subject, items: [sandboxItem])
        #expect(coordinator.start(subject, items: [sandboxItem]) == first)
        #expect(coordinator.jobs.count == 1)
    }

    @Test
    func aStillBlockedWorkflowWaitsForThePerson() async {
        let machine = FakeMachine()
        machine.blockers = [SetupItem(kind: .folder, severity: .blocking, title: "Output", detail: "", value: "out")]
        let coordinator = WorkflowInstallCoordinator(environment: machine.environment())
        let id = coordinator.start(subject, items: [sandboxItem])
        await settleTasks()
        coordinator.tick()

        #expect(coordinator.job(id: id)?.phase == .needsYou)
        #expect(machine.commits == 0)

        #expect(coordinator.recheck(id)?.hasBlockers == true)
        machine.blockers = []
        coordinator.recheck(id)
        #expect(coordinator.job(id: id)?.phase == .done(installedID: machine.installedID))
    }

    // MARK: - Sandbox and packages

    @Test
    func packagesWaitForTheSandbox() async {
        let machine = FakeMachine()
        let coordinator = WorkflowInstallCoordinator(environment: machine.environment())
        let id = coordinator.start(subject, items: [sandboxItem, packagesItem])
        await settleTasks()

        #expect(machine.log == ["sandbox", "packages:pip"])
        #expect(coordinator.job(id: id)?.phase == .done(installedID: machine.installedID))
    }

    @Test
    func aSandboxThatWillNotStartFailsTheJobAfterRetries() async {
        let machine = FakeMachine()
        machine.provisionError = Boom()
        let coordinator = WorkflowInstallCoordinator(environment: machine.environment())
        let id = coordinator.start(subject, items: [sandboxItem, packagesItem])
        await settleTasks()
        for delay in [5.0, 20.0] {
            machine.now += delay
            coordinator.tick()
            await settleTasks()
        }

        #expect(machine.log == ["sandbox", "sandbox", "sandbox"])
        #expect(coordinator.job(id: id)?.phase == .failed("boom"))
    }

    // MARK: - Relaunch

    @Test
    func aJobResumesAfterARelaunch() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("installs-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        let machine = FakeMachine()
        machine.packageError = Boom()
        let first = WorkflowInstallCoordinator(environment: machine.environment(storeURL: url))
        let id = first.start(subject, items: [sandboxItem, packagesItem])
        await settleTasks()
        #expect(first.job(id: id)?.phase == .running, "the packages wait for a retry")
        #expect(FileManager.default.fileExists(atPath: url.path))

        // A new session picks the job up where it stopped.
        let relaunched = FakeMachine()
        let second = WorkflowInstallCoordinator(environment: relaunched.environment(storeURL: url))
        second.resumeAfterLaunch()
        await settleTasks()
        relaunched.now += 60
        second.tick()
        await settleTasks()

        #expect(relaunched.log == ["packages:pip"], "the sandbox is not set up twice")
        #expect(relaunched.commits == 1)

        let third = WorkflowInstallCoordinator(environment: FakeMachine().environment(storeURL: url))
        third.resumeAfterLaunch()
        #expect(third.jobs.isEmpty, "a finished job is not saved")
    }

}
