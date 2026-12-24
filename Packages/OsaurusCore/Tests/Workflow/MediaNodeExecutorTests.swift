//
//  MediaNodeExecutorTests.swift
//  OsaurusCoreTests
//
//  Media steps through the real runner against a fake provider: approval
//  before a billable job, video quotes, and the files each step keeps.
//

import Foundation
import Testing

@testable import OsaurusCore

/// What the fake runtime was asked to do.
actor MediaJobLog {
    private(set) var remoteImages: [MediaImageGenerationRequest] = []
    private(set) var videos: [MediaVideoGenerationRequest] = []
    private(set) var approvals: [(tool: String, arguments: String)] = []

    func record(_ r: MediaImageGenerationRequest) { remoteImages.append(r) }
    func record(_ r: MediaVideoGenerationRequest) { videos.append(r) }
    func approval(_ tool: String, _ arguments: String) { approvals.append((tool, arguments)) }
}

@Suite(.serialized)
struct MediaNodeExecutorTests {

    static func runtime(
        _ log: MediaJobLog, candidates: [MediaModelCandidate], approve: MediaRemoteApproval = .approved
    ) -> MediaNodeRuntime {
        let dir = WF.tempDir()
        return MediaNodeRuntime(
            candidates: { candidates },
            preferredModel: { _ in nil },
            generateRemoteImage: { request in
                await log.record(request)
                let url = dir.appendingPathComponent("remote-\(UUID().uuidString).png")
                try MediaFixtures.writePNG(url)
                return [
                    GeneratedMedia(
                        url: url, mimeType: "image/png", modelID: request.target.modelID, kind: .image,
                        settledCostUSD: 0.04)
                ]
            },
            quoteVideo: { _ in MediaVideoQuote(usd: 0.5) },
            generateVideo: { request, _, progress in
                await log.record(request)
                progress(.running(progress: 0.5, etaSeconds: 3))
                let url = dir.appendingPathComponent("clip-\(UUID().uuidString).mp4")
                try Data("not really a movie".utf8).write(to: url)
                return GeneratedMedia(url: url, mimeType: "video/mp4", modelID: request.target.modelID, kind: .textToVideo)
            },
            approveRemote: { tool, _, arguments in
                await log.approval(tool, arguments)
                return approve
            })
    }

    static let executor = ClosureExecutor { ctx, _ in
        guard case .media(let spec) = ctx.node.kind else { return WorkflowNodeOutcome(output: ctx.input) }
        return try await MediaNodeExecutor.run(spec: spec, context: ctx)
    }

    static func run(
        _ def: WorkflowDefinition, input: JSONValue = .object(["subject": .string("fox")]),
        workspace: URL = WF.tempDir(), runtime: MediaNodeRuntime
    ) async -> WorkflowRun {
        MediaNodeExecutor.runtime = runtime
        defer { MediaNodeExecutor.runtime = .live }
        return await runner(def, input: input, workspace: workspace).execute()
    }

    static func runner(
        _ def: WorkflowDefinition, input: JSONValue = .object(["subject": .string("fox")]),
        workspace: URL = WF.tempDir()
    ) -> WorkflowRunner {
        let template = WF.template(def)
        return WorkflowRunner(
            request: WorkflowRunner.Request(
                workflowID: UUID(), workflowName: template.name, template: template, caller: WorkflowCaller(kind: .user),
                input: input, workspace: workspace),
            executor: executor)
    }

    static func one(_ spec: MediaSpec, input: WorkflowBinding = .object([:])) -> WorkflowDefinition {
        MediaFixtures.definition(
            [MediaFixtures.media("gen", spec, input: input)],
            input: WF.object(["subject": WF.string, "seed": WF.number]))
    }

    // MARK: - Provider jobs

    @Test
    func remoteImage_asksFirstAndRunsOnlyWhenApproved() async throws {
        let remote = MediaFixtures.remote("flux-pro")
        let spec = MediaSpec(prompt: "a {{input.subject}}", count: .value(2))

        let denied = MediaJobLog()
        let refused = await Self.run(Self.one(spec), runtime: Self.runtime(denied, candidates: [remote], approve: .denied))
        #expect(refused.status == .failed)
        #expect(refused.error?.reason.contains("not approved") == true)
        #expect(await denied.remoteImages.isEmpty)
        let asked = try #require(await denied.approvals.first)
        #expect(asked.tool == "image")
        #expect(asked.arguments.contains("\"count\":2"))
        #expect(asked.arguments.contains("\"prompt\":\"a fox\""))

        let approved = MediaJobLog()
        let run = await Self.run(Self.one(spec), runtime: Self.runtime(approved, candidates: [remote]))
        #expect(run.status == .completed)
        #expect(await approved.remoteImages.first?.count == 2)
        #expect(run.node("gen")?.output?.value(atPath: "backend") == .string("remote"))
        #expect(run.artifacts.first?.metadata?["backend"] == .string("remote"))
        #expect(run.node("gen")?.logs.contains { $0.contains("Provider charged") } == true)
    }

    /// The job's own copy in generated-images goes once the run has its
    /// copy; a file the step was handed stays.
    @Test
    func save_dropsOnlyTheJobsOwnOriginal() throws {
        let folder = OsaurusPaths.generatedImages()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = try MediaFixtures.writePNG(folder.appendingPathComponent("job-\(UUID().uuidString).png"))
        let handed = try MediaFixtures.writePNG(WF.tempDir().appendingPathComponent("source.png"))
        MediaNodeExecutor.discardOriginal(original)
        MediaNodeExecutor.discardOriginal(handed)
        #expect(!FileManager.default.fileExists(atPath: original.path))
        #expect(FileManager.default.fileExists(atPath: handed.path))
    }

    @Test
    func remote_unattendedRunFailsWithTheFixInsteadOfWaiting() async {
        let remote = MediaFixtures.remote("flux-pro")
        let spec = MediaSpec(prompt: "a {{input.subject}}")
        let log = MediaJobLog()
        let run = await Self.run(
            Self.one(spec), runtime: Self.runtime(log, candidates: [remote], approve: .nobodyToAsk))
        #expect(run.status == .failed)
        #expect(run.error?.reason.contains("Always Allow") == true)
        #expect(await log.remoteImages.isEmpty)
    }

    @Test
    func video_checksTheDurationThenQuotesAndAsks() async throws {
        let remote = MediaFixtures.remote(
            "seedance", kind: .textToVideo, constraints: MediaModelConstraints(durations: ["5", "10"]))
        func spec(_ duration: String) -> MediaSpec {
            MediaSpec(action: .video, prompt: "a {{input.subject}}", duration: duration)
        }
        let log = MediaJobLog()
        let wrong = await Self.run(Self.one(spec("7")), runtime: Self.runtime(log, candidates: [remote]))
        #expect(wrong.status == .failed)
        #expect(wrong.error?.reason.contains("takes durations 5, 10") == true)
        #expect(await log.approvals.isEmpty)

        let run = await Self.run(Self.one(spec("5")), runtime: Self.runtime(log, candidates: [remote]))
        #expect(run.status == .completed)
        let asked = try #require(await log.approvals.first)
        #expect(asked.tool == "video")
        #expect(asked.arguments.contains("\"quote_usd\":0.5"))
        #expect(await log.videos.first?.duration == "5")
        let file = try #require(run.artifacts.first)
        #expect(file.isVideo)
        #expect(run.node("gen")?.output?.value(atPath: "videos.0.mime_type") == .string("video/mp4"))
        #expect(run.node("gen")?.output?.value(atPath: "images") == .array([]))
    }

    @Test
    func remoteNanoBanana3_supportsGenerateEditAndUpscaleInWorkflow() async throws {
        let provider = RemoteProvider(
            name: "Google",
            host: "generativelanguage.googleapis.com",
            basePath: "/v1beta",
            authType: .none,
            providerType: .gemini
        )
        let nb3Info = try #require(
            GeminiMediaCatalog.mediaModels(for: provider, discoveredModelIds: ["gemini-nano-banana-3"]).first
        )
        let nb3 = MediaModelCandidate(
            id: nb3Info.id,
            displayName: nb3Info.displayName,
            ready: true,
            media: nb3Info
        )
        #expect(nb3.supports(.generate))
        #expect(nb3.supports(.edit))
        #expect(nb3.supports(.upscale))
        let summary = nb3.constraintsSummary
        #expect(summary["supports_edit"] == .bool(true))
        #expect(summary["supports_upscale"] == .bool(true))
        #expect(summary["max_sources"] == .number(14))
        #expect(summary["backgrounds"] == .array([.string("auto"), .string("opaque"), .string("transparent")]))
        #expect(summary["thinking_levels"] == .array([.string("minimal"), .string("medium"), .string("high")]))

        let log = MediaJobLog()
        let runtime = Self.runtime(log, candidates: [nb3], approve: .approved)
        let def = MediaFixtures.definition(
            [
                MediaFixtures.media(
                    "gen",
                    MediaSpec(
                        action: .generate,
                        model: MediaModelSelector(id: nb3.id),
                        prompt: "Minimal mascot",
                        resolution: "2K",
                        aspectRatio: "16:9",
                        background: "transparent",
                        thinkingLevel: "high"
                    )
                ),
                MediaFixtures.media(
                    "edit",
                    MediaSpec(
                        action: .edit,
                        model: MediaModelSelector(id: nb3.id),
                        prompt: "Add warm lighting",
                        sources: ["{{nodes.gen.output.images}}"],
                        resolution: "4K",
                        thinkingLevel: "medium"
                    )
                ),
                MediaFixtures.media(
                    "up",
                    MediaSpec(
                        action: .upscale,
                        model: MediaModelSelector(id: nb3.id),
                        sources: ["{{nodes.edit.output.images.0.path}}"],
                        resolution: "8K"
                    )
                ),
            ],
            edges: [WorkflowEdge(from: "gen", to: "edit"), WorkflowEdge(from: "edit", to: "up")]
        )
        let run = await Self.run(def, runtime: runtime)
        #expect(run.status == .completed, "\(run.error?.reason ?? "")")

        let calls = await log.remoteImages
        #expect(calls.count == 3)
        #expect(calls[0].resolution == "2K")
        #expect(calls[0].aspectRatio == "16:9")
        #expect(calls[0].background == "transparent")
        #expect(calls[0].thinkingLevel == "high")
        #expect(calls[0].sourceImages.isEmpty)

        #expect(calls[1].resolution == "4K")
        #expect(calls[1].thinkingLevel == "medium")
        #expect(calls[1].sourceImages.count == 1)

        #expect(calls[2].task == "UPSCALE")
        #expect(calls[2].resolution == "8K")
        #expect(calls[2].sourceImages.count == 1)
    }
}
