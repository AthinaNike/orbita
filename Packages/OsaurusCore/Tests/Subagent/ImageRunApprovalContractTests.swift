import Foundation
import Testing

@testable import OsaurusCore

@MainActor
private final class ImageRunApprovalProbe {
    var count = 0
    var commits = 0
    var ids: [UUID] = []
    var resolution: ToolPermissionPromptService.PromptResolution = .allowForRun
    var offers: [Bool] = []
    var presenter: ToolPermissionPromptService.TestPresenter {
        { [self] id, _, _ in
            Task { @MainActor in
                count += 1
                ids.append(id)
                offers.append(ToolPermissionPromptService.remotePrompts.first { $0.id == id }?.offersRunLease == true)
                ToolPermissionPromptService.resolveForTesting(id: id, outcome: resolution)
            }
        }
    }
}

@MainActor
@Suite("Image run approval contract", .serialized, .timeLimit(.minutes(1)), .toolPermissionPromptQueue)
struct ImageRunApprovalContractTests {
    @Test("Caller-owned approval commits once before returning")
    func approvalCommitsOnce() async throws {
        let probe = ImageRunApprovalProbe()
        probe.resolution = .alwaysAllow
        let registryBefore = ToolRegistry.shared.configuredPolicy(for: "image")
        let outcome = await ToolPermissionPromptService.$presentationOverrideForTests.withValue(probe.presenter) {
            await ToolPermissionPromptService.requestPolicyApprovalOutcome(
                toolName: "image",
                description: "Create an image",
                argumentsJSON: "{}",
                commitApproval: { _ in probe.commits += 1 }
            )
        }
        #expect(outcome == .alwaysAllow)
        #expect(probe.commits == 1)
        let id = try #require(probe.ids.first)
        ToolPermissionPromptService.resolveForTesting(id: id, outcome: .alwaysAllow)
        #expect(probe.commits == 1)
        #expect(ToolRegistry.shared.configuredPolicy(for: "image") == registryBefore)
    }

    @Test("Headless caller-owned approval cannot commit a grant")
    func headlessApprovalCannotCommit() async {
        let probe = ImageRunApprovalProbe()
        let outcome = await ToolPermissionPromptService.requestPolicyApprovalOutcome(
            toolName: "image",
            description: "Create an image",
            argumentsJSON: "{}",
            offersRunLease: true,
            commitApproval: { _ in probe.commits += 1 }
        )
        #expect(outcome == .denied)
        #expect(probe.commits == 0)
    }

}
