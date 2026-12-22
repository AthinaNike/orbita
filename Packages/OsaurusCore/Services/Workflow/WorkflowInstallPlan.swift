//
//  WorkflowInstallPlan.swift
//  osaurus
//
//  What installing a workflow takes on this Mac, split into what ORBITA
//  can do by itself (set up the sandbox, install the packages its steps
//  use) and what only the person can answer (a model, a
//  key, a folder, which agent a step asks). The guided installer, its toast and
//  the Installing row on Home all take their words from here.
//
//  Pure core (`make`) so tests need no live services.
//

import Foundation

struct WorkflowInstallPlan: Equatable, Sendable {

    enum Work: Codable, Equatable, Sendable {
        /// The sandbox that shell, Python and package steps run in.
        case sandbox
        /// Packages installed into the workflow's own sandbox environment.
        case packages([WorkflowDependency])
    }

    struct Item: Codable, Equatable, Sendable, Identifiable {
        var id: String
        var work: Work
        /// Plain words: "Tools its steps use".
        var title: String
        /// The technical name, shown under Details.
        var detail: String
        /// What the installer says while it works on this.
        var activity: String
        /// The `SetupItem.id`s this clears once done.
        var covers: [String]
    }

    /// Everything `make` reads from the machine, injectable for tests.
    struct Inputs {
        var sandboxStatus: ContainerStatus = .running
        var dependencyStatus: (WorkflowDependency) -> WorkflowDependencyStatus = { _ in .installed }
    }

    /// Done by ORBITA when the person presses Install, in order.
    var items: [Item]
    /// What only the person can answer, in report order.
    var questions: [SetupItem]
    var needsNothing: Bool { items.isEmpty && questions.isEmpty }

    /// The setup steps the questions fall on, in the rail wizard's order.
    func questionSteps() -> [WorkflowSetupWizardView.Step] {
        let report = SetupReport(subjectId: UUID(), items: questions)
        let order: [WorkflowSetupWizardView.Step] = [
            .models, .secrets, .folders, .apps, .agents, .tools, .dependencies, .permissions,
        ]
        return order.filter { !$0.items(in: report).isEmpty }
    }

    // MARK: - Building

    static func make(template: Template, report: SetupReport, inputs: Inputs) -> WorkflowInstallPlan {
        var items: [Item] = []
        var covered = Set<String>()
        let blocking = report.blocking

        let sandboxIssues = blocking.filter { $0.kind == .dependency && $0.value == "sandbox" }
        if !sandboxIssues.isEmpty, inputs.sandboxStatus == .notProvisioned {
            items.append(
                Item(
                    id: "sandbox", work: .sandbox, title: L("A safe place to run its steps"),
                    detail: L("Sets up the Sandbox"), activity: L("Setting up a safe place to run its steps"),
                    covers: sandboxIssues.map(\.id)))
            covered.formUnion(sandboxIssues.map(\.id))
        }

        let packages = template.requirements.dependencies.filter {
            let status = inputs.dependencyStatus($0)
            return status == .notInstalled || status == .stale
        }
        if !packages.isEmpty {
            let ids = Set(packages.map(\.id))
            let issues = blocking.filter { $0.kind == .dependency && ids.contains($0.value) }
            items.append(
                Item(
                    id: "packages", work: .packages(packages), title: L("Tools its steps use"),
                    detail: packages.map { "\($0.manager.rawValue): \($0.packages.joined(separator: ", "))" }
                        .joined(separator: " · "),
                    activity: L("Installing the tools its steps use"), covers: issues.map(\.id)))
            covered.formUnion(issues.map(\.id))
        }

        // A key the install may skip is still asked: the installer is where
        // the person would expect to give it.
        let questions = report.items.filter { item in
            !covered.contains(item.id) && (item.isBlocking || item.isMissingKey)
        }
        return WorkflowInstallPlan(items: items, questions: questions)
    }

    // MARK: - Live

    /// `make` against this Mac.
    @MainActor
    static func live(template: Template, report: SetupReport) -> WorkflowInstallPlan {
        let environment = WorkflowSandboxEnvironment.shared
        let inputs = Inputs(
            sandboxStatus: SandboxManager.State.shared.status,
            dependencyStatus: { environment.status(of: $0, environmentID: template.id) })
        return make(template: template, report: report, inputs: inputs)
    }
}
