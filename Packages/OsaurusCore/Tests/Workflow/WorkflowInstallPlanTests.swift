//
//  WorkflowInstallPlanTests.swift
//  osaurus
//
//  What the guided installer does by itself and what it asks.
//

import Foundation
import Testing

@testable import OsaurusCore

struct WorkflowInstallPlanTests {

    private func template(_ edit: (inout TemplateRequirements) -> Void = { _ in }) -> Template {
        var t = Template(name: "Character Forge", payload: .workflow(WorkflowDefinition()))
        edit(&t.requirements)
        return t
    }

    private func item(
        _ kind: TemplateRequirement.Kind, _ value: String, severity: SetupItem.Severity = .blocking,
        hasNoModel: Bool = false, needsMediaModel: Bool = false, isMissingKey: Bool = false
    ) -> SetupItem {
        SetupItem(
            kind: kind, severity: severity, title: value, detail: "", value: value, isMissingKey: isMissingKey,
            hasNoModel: hasNoModel, needsMediaModel: needsMediaModel)
    }

    private func plan(
        _ t: Template, _ items: [SetupItem], bindings: InstallBindings = InstallBindings(),
        inputs: WorkflowInstallPlan.Inputs = .init()
    ) -> WorkflowInstallPlan {
        WorkflowInstallPlan.make(
            template: t, bindings: bindings, report: SetupReport(subjectId: t.id, items: items), inputs: inputs)
    }

    // MARK: - Sandbox and packages

    @Test
    func aSandboxWithNoNetworkIsAskedAbout() {
        let pip = WorkflowDependency(manager: .pip, packages: ["yt-dlp"])
        let t = template { $0.dependencies = [pip] }
        let network = item(.dependency, "sandbox-network")
        var inputs = WorkflowInstallPlan.Inputs()
        inputs.dependencyStatus = { _ in .notInstalled }
        let p = plan(t, [item(.dependency, pip.id), network], inputs: inputs)

        #expect(p.items.map(\.id) == ["packages"])
        #expect(p.questions == [network])
        #expect(p.questionSteps() == [.dependencies])
    }

    @Test
    func aBrokenSandboxIsNotSetUpAgainByItself() {
        let sandbox = item(.dependency, "sandbox")
        var inputs = WorkflowInstallPlan.Inputs()
        inputs.sandboxStatus = .error("disk image missing")
        let p = plan(template(), [sandbox], inputs: inputs)
        #expect(p.items.isEmpty)
        #expect(p.questions == [sandbox])
    }

    // MARK: - Questions and totals

    @Test
    func whatOnlyThePersonCanAnswerIsAskedInRailOrder() {
        let key = item(.secret, "API_KEY", severity: .advisory, isMissingKey: true)
        let folder = item(.folder, "out")
        let agent = item(.agent, "writer")
        let permission = item(.systemPermission, "accessibility")
        let note = item(.mediaModel, "checking", severity: .advisory)
        let p = plan(template(), [permission, agent, note, folder, key])

        #expect(p.questions == [permission, agent, folder, key], "advisory notes are not questions")
        #expect(p.questionSteps() == [.secrets, .folders, .agents, .permissions])
    }

    @Test
    func itemsSurviveAnEncodeRoundTrip() throws {
        let pip = WorkflowDependency(manager: .pip, packages: ["yt-dlp"])
        let items = [
            WorkflowInstallPlan.Item(
                id: "packages", work: .packages([pip]), title: "Tools", detail: "pip: yt-dlp", activity: "", covers: []),
            WorkflowInstallPlan.Item(id: "sandbox", work: .sandbox, title: "Sandbox", detail: "", activity: "", covers: []),
        ]
        let data = try JSONEncoder().encode(items)
        #expect(try JSONDecoder().decode([WorkflowInstallPlan.Item].self, from: data) == items)
    }
}
