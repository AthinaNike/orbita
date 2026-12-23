import Foundation
import Testing

@testable import OsaurusCore

@MainActor
private final class ImagePermissionPresenter {
    var count = 0
    var ids: [UUID] = []
    var outcome: ToolPermissionPromptService.PromptResolution? = .alwaysAllow
    var presenter: ToolPermissionPromptService.TestPresenter {
        { [self] id, _, _ in
            Task { @MainActor in
                count += 1
                ids.append(id)
                if let outcome {
                    ToolPermissionPromptService.resolveForTesting(id: id, outcome: outcome)
                }
            }
        }
    }
}

@MainActor
@Suite("Image permission uses its owning policy", .serialized, .timeLimit(.minutes(1)), .toolPermissionPromptQueue)
struct ImagePermissionOwnershipRegressionTests {
    private func kind(edit: Bool) -> ImageSubagentKind {
        var args: [String: Any] = ["prompt": "recolor"]
        if edit { args["source_paths"] = ["/missing-not-opened.png"] }
        return ImageSubagentKind(params: ImageTool.buildParams(args: args, prompt: "recolor"), argumentsJSON: "{}")
    }

    private func json<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func restoreRegistry(_ previous: ToolPermissionPolicy?) {
        if let previous {
            ToolRegistry.shared.setPolicy(previous, for: "image")
        } else {
            ToolRegistry.shared.clearPolicy(for: "image")
        }
    }

    @Test("Registry auto never overrides an explicit image Deny", arguments: [false, true])
    func explicitDenyStillWins(edit: Bool) async throws {
        let lease = await acquireSubagentStoreSandbox("image-owner-deny")
        defer { lease.release() }
        let previous = ToolRegistry.shared.configuredPolicy(for: "image")
        defer { restoreRegistry(previous) }
        ToolRegistry.shared.setPolicy(.auto, for: "image")
        var permissions = SubagentPermissionDefaults()
        permissions.setPolicy(.deny, for: SubagentCapabilityRegistry.image.id)
        SubagentConfigurationStore.save(.init(permissionDefaults: permissions))
        let probe = ImagePermissionPresenter()
        let operation = kind(edit: edit)
        let scope = SubagentScope(sessionId: "image-owner-deny", toolCallId: "denied", agentId: Agent.defaultId)
        let runScope = ToolPermissionRunScope()
        runScope.allow("image")
        let decision = await ToolPermissionPromptService.$presentationOverrideForTests.withValue(probe.presenter) {
            await ChatExecutionContext.$toolPermissionRunScope.withValue(runScope) {
                await operation.permission(scope, ResolvedModel(name: "fixture/no-load"))
            }
        }
        try retainImagePermissionObservation(
            "image-deny-owner",
            [
                "edit": edit, "prompts": probe.count,
                "decision": String(describing: decision), "config": try json(SubagentConfigurationStore.snapshot()),
            ]
        )
        if case .denied = decision {} else { Issue.record("Image Deny was bypassed") }
        #expect(probe.count == 0)
    }

    @Test("Allow Once and Deny do not persist an image grant", arguments: [false, true])
    func oneCallDecisionsDoNotPersist(edit: Bool) async throws {
        let lease = await acquireSubagentStoreSandbox("image-owner-once")
        defer { lease.release() }
        let previous = ToolRegistry.shared.configuredPolicy(for: "image")
        defer { restoreRegistry(previous) }
        ToolRegistry.shared.setPolicy(.ask, for: "image")
        SubagentConfigurationStore.save(.init())
        let before = try json(SubagentConfigurationStore.snapshot())
        let probe = ImagePermissionPresenter()
        let operation = kind(edit: edit)
        let scope = SubagentScope(sessionId: "once", toolCallId: "once", agentId: Agent.defaultId)
        let resolved = ResolvedModel(name: "fixture/no-load")
        probe.outcome = .allowOnce
        let first = await ToolPermissionPromptService.$presentationOverrideForTests.withValue(probe.presenter) {
            await operation.permission(scope, resolved)
        }
        probe.outcome = .denied
        let second = await ToolPermissionPromptService.$presentationOverrideForTests.withValue(probe.presenter) {
            await operation.permission(scope, resolved)
        }
        #expect(first == .allow)
        #expect(second != .allow)
        #expect(probe.count == 2)
        #expect(try json(SubagentConfigurationStore.snapshot()) == before)
        #expect(ToolRegistry.shared.configuredPolicy(for: "image") == .ask)
    }

    private func waitUntil(_ predicate: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !predicate(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        try #require(predicate())
    }

    @Test("Cancelling an image approval drains it without a persistent grant", arguments: [false, true])
    func cancelledPromptDoesNotPersist(edit: Bool) async throws {
        let lease = await acquireSubagentStoreSandbox("image-owner-cancel")
        defer { lease.release() }
        SubagentConfigurationStore.save(.init())
        let before = try json(SubagentConfigurationStore.snapshot())
        let registryBefore = ToolRegistry.shared.configuredPolicy(for: "image")
        let probe = ImagePermissionPresenter()
        probe.outcome = nil
        let operation = kind(edit: edit)
        let scope = SubagentScope(sessionId: "cancel", toolCallId: "cancel", agentId: Agent.defaultId)
        let task = Task {
            await ToolPermissionPromptService.$presentationOverrideForTests.withValue(probe.presenter) {
                await operation.permission(scope, ResolvedModel(name: "fixture/no-load"))
            }
        }
        defer { task.cancel() }
        try await waitUntil { probe.count == 1 }
        task.cancel()
        #expect(await task.value != .allow)
        #expect(ToolPermissionPromptService.presentedPromptIDForTesting == nil)
        #expect(try json(SubagentConfigurationStore.snapshot()) == before)
        #expect(ToolRegistry.shared.configuredPolicy(for: "image") == registryBefore)
    }

    @Test("An approval for a deleted launching agent never becomes a default")
    func missingOwnerDoesNotGrantGlobally() async throws {
        let lease = await acquireSubagentStoreSandbox("image-owner-missing")
        defer { lease.release() }
        SubagentConfigurationStore.save(.init())
        let before = try json(SubagentConfigurationStore.snapshot())
        let registryBefore = ToolRegistry.shared.configuredPolicy(for: "image")
        let probe = ImagePermissionPresenter()
        probe.outcome = .allowOnce
        let operation = kind(edit: false)
        let scope = SubagentScope(sessionId: "missing", toolCallId: "missing", agentId: UUID())
        let decision = await ToolPermissionPromptService.$presentationOverrideForTests.withValue(probe.presenter) {
            await operation.permission(scope, ResolvedModel(name: "fixture/no-load"))
        }
        #expect(decision == .allow)
        #expect(probe.count == 1)
        #expect(try json(SubagentConfigurationStore.snapshot()) == before)
        #expect(ToolRegistry.shared.configuredPolicy(for: "image") == registryBefore)
    }

}

private func retainImagePermissionObservation(_ label: String, _ values: [String: Any]) throws {
    guard let root = ProcessInfo.processInfo.environment["OSAURUS_TEST_EVIDENCE_DIR"] else { return }
    let directory = URL(fileURLWithPath: root, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("\(label)-\(UUID().uuidString).json")
    try JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys]).write(to: url)
}
