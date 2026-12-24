//
//  MediaNodeExecutor.swift
//  osaurus
//
//  Media steps. Resolves the step's model (family or id, among the models
//  of the connected providers), renders its parameters (values, bindings,
//  and the node input's overrides), runs the job through the same
//  coordinator the chat's `image` and `video` tools use, and saves what it
//  made into the run's files with the settings that made each one. Every
//  job is billable, so it asks, unless the agent's image or video
//  permission is Always Allow.
//

import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What a media step calls out to; tests swap it.
struct MediaNodeRuntime: Sendable {
    var candidates: @Sendable () async -> [MediaModelCandidate]
    var preferredModel: @Sendable (MediaAction) -> String?
    var generateRemoteImage: @Sendable (MediaImageGenerationRequest) async throws -> [GeneratedMedia]
    var quoteVideo: @Sendable (MediaVideoGenerationRequest) async throws -> MediaVideoQuote
    var generateVideo:
        @Sendable (MediaVideoGenerationRequest, MediaVideoQuote, @escaping @Sendable (MediaGenerationEvent) -> Void)
            async throws -> GeneratedMedia
    /// Whether a billable provider job may go ahead: the agent's policy,
    /// else the person's answer.
    var approveRemote:
        @Sendable (_ tool: String, _ caller: WorkflowCaller, _ argumentsJSON: String) async -> MediaRemoteApproval

    static let live = MediaNodeRuntime(
        candidates: { await MediaModelResolver.loadedLiveCandidates() },
        preferredModel: { MediaModelResolver.configuredDefault(for: $0) },
        generateRemoteImage: { try await MediaGenerationCoordinator.shared.generateImage($0) },
        quoteVideo: { try await MediaGenerationCoordinator.shared.quoteVideo($0) },
        generateVideo: { request, quote, progress in
            try await MediaGenerationCoordinator.shared.generateVideo(request, approvedQuote: quote, progress: progress)
        },
        approveRemote: { tool, caller, arguments in await liveApproveRemote(tool: tool, caller: caller, arguments: arguments) }
    )

    private static func liveApproveRemote(tool: String, caller: WorkflowCaller, arguments: String) async
        -> MediaRemoteApproval
    {
        let agentID = caller.agentID ?? Agent.defaultId
        let settings = await MainActor.run { AgentManager.shared.agent(for: agentID)?.settings }
        let capability = tool == "video" ? SubagentCapabilityRegistry.video : SubagentCapabilityRegistry.image
        let policy = SubagentToolVisibility.effectivePermission(
            capabilityId: capability.id, isDefault: agentID == Agent.defaultId,
            config: SubagentConfigurationStore.snapshot(), settings: settings)
        return await decide(policy: policy, caller: caller) {
            await ToolPermissionPromptService.requestApproval(
                toolName: tool,
                description: L("A workflow step wants to run a billable \(tool) job on a connected provider."),
                argumentsJSON: arguments)
        }
    }

    /// The prompt has no timeout, so a run nobody is watching must not
    /// reach it.
    static func decide(
        policy: SubagentPermissionPolicy, caller: WorkflowCaller, ask: () async -> Bool
    ) async -> MediaRemoteApproval {
        switch policy {
        case .deny: return .denied
        case .alwaysAllow: return .approved
        case .ask:
            guard WorkflowFolderGrantCoordinator.canAsk(caller) else { return .nobodyToAsk }
            return await ask() ? .approved : .denied
        }
    }
}

enum MediaRemoteApproval: Equatable, Sendable {
    case approved
    case denied
    /// The policy is Ask, but no one can answer for this caller.
    case nobodyToAsk
}

/// The parameters one run of a media step uses, after bindings and
/// overrides.
struct ResolvedMediaParameters: Equatable, Sendable {
    var prompt: String
    var negativePrompt: String?
    var sources: [String]
    var width: Int?
    var height: Int?
    var steps: Int?
    var guidance: Double?
    var seed: UInt64
    var seedMode: MediaSeedMode
    var count: Int
    var format: ImageOutputFormat
    var scale: Int
    var duration: String?
    var resolution: String?
    var aspectRatio: String?
    var audio: Bool?
    var background: String? = nil
    var task: String? = nil
    var thinkingLevel: String? = nil
}

enum MediaNodeExecutor {

    nonisolated(unsafe) static var runtime: MediaNodeRuntime = .live

    static func run(spec: MediaSpec, context: WorkflowNodeContext) async throws -> WorkflowNodeOutcome {
        let runtime = Self.runtime
        let started = Date()
        let params = try resolveParameters(spec, context: context)
        let candidates = await runtime.candidates()
        let model: MediaModelCandidate
        switch MediaModelResolver.resolve(
            spec.model, action: spec.action, candidates: candidates, preferred: runtime.preferredModel(spec.action))
        {
        case .success(let hit): model = hit
        case .failure(let failure): throw failure
        }

        var logs = [L("Model: \(model.displayName) (\(model.media.providerName))")]
        logs.append(describe(params, action: spec.action))

        let sourceURLs = try resolveSources(
            params.sources, action: spec.action,
            maxSources: model.media.constraints.maxSourceImages ?? MediaSpec.maximumSources, context: context)
        let produced = try await runRemote(
            spec: spec, params: params, model: model, sources: sourceURLs, context: context, runtime: runtime,
            logs: &logs)

        let saved = try save(produced, spec: spec, params: params, model: model, context: context)
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        let took = WorkflowStepRisk.duration(elapsed).replacingOccurrences(of: "~", with: "")
        logs.append(
            saved.isEmpty
                ? L("Nothing was made.")
                : saved.count == 1 ? L("Made 1 file in \(took).") : L("Made \(saved.count) files in \(took).")
        )
        let images = saved.filter { !$0.isVideo }.map(\.outputValue)
        let videos = saved.filter(\.isVideo).map(\.outputValue)
        let output: JSONValue = .object([
            "images": .array(images),
            "videos": .array(videos),
            "model": .string(model.displayName),
            "backend": .string("remote"),
            "count": .number(Double(saved.count)),
            "duration_ms": .number(Double(elapsed)),
        ])
        return WorkflowNodeOutcome(
            output: output, model: model.displayName, logs: logs, artifacts: saved.map(\.artifact))
    }

    // MARK: - Parameters

    /// The step's parameters for this run: an input override wins over the
    /// spec, a binding renders against the run, and the seed follows the
    /// seed mode (`increment` adds the map item's index).
    static func resolveParameters(_ spec: MediaSpec, context: WorkflowNodeContext) throws -> ResolvedMediaParameters {
        let ctx = context.bindings
        let overrides = context.input.objectValue ?? [:]
        func text(_ key: String, _ template: String?) -> String? {
            if let o = overrides[key] { return BindingRenderer.textValue(o).trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOrNil }
            return template.map { BindingRenderer.renderText($0, in: ctx).trimmingCharacters(in: .whitespacesAndNewlines) }?.nonEmptyOrNil
        }
        func scalar<T: MediaScalar>(_ key: String, _ value: MediaValue<T>?) throws -> T? {
            if let o = overrides[key] {
                guard let v = T(json: o) else {
                    throw WorkflowNodeError.unsupported(L("Media input `\(key)` is \(BindingRenderer.textValue(o)), which is not a valid value."))
                }
                return v
            }
            guard let value else { return nil }
            guard let v = value.resolve(in: ctx) else {
                throw WorkflowNodeError.unsupported(
                    L("Media `\(key)` binds \(value.binding ?? ""), which rendered to nothing usable."))
            }
            return v
        }

        let mode =
            overrides["seed_mode"]?.stringValue.flatMap(MediaSeedMode.init(rawValue:))
            ?? (spec.seedMode == nil && overrides["seed"] != nil ? .fixed : spec.effectiveSeedMode)
        let baseSeed = try scalar("seed", spec.seed)
        let seed: UInt64
        switch mode {
        case .random: seed = UInt64.random(in: 0...UInt64(UInt32.max))
        case .fixed: seed = UInt64(max(0, baseSeed ?? Int.random(in: 0...Int(UInt32.max))))
        case .increment: seed = UInt64(max(0, baseSeed ?? 0)) &+ UInt64(max(0, ctx.index ?? 0))
        }
        let format = overrides["format"]?.stringValue.flatMap(ImageOutputFormat.init(rawValue:)) ?? spec.format ?? .png

        let params = ResolvedMediaParameters(
            prompt: text("prompt", spec.prompt) ?? "",
            negativePrompt: text("negative_prompt", spec.negativePrompt),
            sources: MediaSourceList.paths(spec.sources, overrides: context.input, in: ctx),
            width: try scalar("width", spec.width),
            height: try scalar("height", spec.height),
            steps: try scalar("steps", spec.steps),
            guidance: try scalar("guidance", spec.guidance),
            seed: seed,
            seedMode: mode,
            count: min(MediaSpec.maximumCount, max(1, try scalar("count", spec.count) ?? 1)),
            format: format,
            scale: try scalar("scale", spec.scale) ?? 2,
            duration: text("duration", spec.duration),
            resolution: text("resolution", spec.resolution),
            aspectRatio: text("aspect_ratio", spec.aspectRatio),
            audio: try scalar("audio", spec.audio),
            background: text("background", spec.background),
            task: text("task", spec.task),
            thinkingLevel: text("thinking_level", spec.thinkingLevel))
        if spec.action.usesPrompt, params.prompt.isEmpty {
            throw WorkflowNodeError.unsupported(L("The media prompt rendered empty."))
        }
        if spec.action.usesSources, params.sources.isEmpty {
            throw WorkflowNodeError.unsupported(L("The media step has no source image: `sources` rendered empty."))
        }
        if spec.action == .upscale, !MediaSpec.upscaleScales.contains(params.scale) {
            throw WorkflowNodeError.unsupported(L("Upscale `scale` is \(params.scale); it must be 2 or 4."))
        }
        return params
    }

    static func describe(_ p: ResolvedMediaParameters, action: MediaAction) -> String {
        var parts = [L("seed \(p.seed) (\(p.seedMode.rawValue))")]
        if let w = p.width, let h = p.height { parts.append("\(w)×\(h)") }
        if let s = p.steps { parts.append(L("\(s) steps")) }
        if let g = p.guidance { parts.append(L("guidance \(BindingRenderer.textValue(.number(g)))")) }
        if action == .generate, p.count > 1 { parts.append(L("\(p.count) images")) }
        if let v = p.background { parts.append(L("background \(v)")) }
        if let v = p.task { parts.append(L("task \(v)")) }
        if let v = p.thinkingLevel { parts.append(L("thinking \(v)")) }
        if action == .upscale { parts.append(p.resolution ?? "\(p.scale)×") }
        if action == .video, let d = p.duration { parts.append(d.hasSuffix("s") ? d : L("\(d)s")) }
        return parts.joined(separator: " · ")
    }

    /// Each source as a file inside the run's folders or this workflow's
    /// earlier files.
    static func resolveSources(
        _ paths: [String], action: MediaAction, maxSources: Int = MediaSpec.maximumSources, context: WorkflowNodeContext
    ) throws -> [URL] {
        guard action.usesSources || action == .video else { return [] }
        let scope = WorkflowFileScope(context: context)
        return try paths.prefix(max(1, maxSources)).map { path in
            switch scope.resolve(path) {
            case .success(let url): return url
            case .failure(.notFound(let p)):
                throw WorkflowNodeError.unsupported(L("The source image does not exist: \(p)"))
            case .failure(.outside(let p)):
                throw WorkflowNodeError.unsupported(L("The source image is outside this run's folders: \(p)"))
            }
        }
    }

    struct Produced {
        var url: URL
        var seed: UInt64?
        var mimeType: String?
    }

    static func videoProgress(_ event: MediaGenerationEvent) -> WorkflowNodeProgress? {
        switch event {
        case .queued: return WorkflowNodeProgress(fraction: nil, detail: L("Queued"))
        case .running(let fraction, let eta):
            var detail = L("Generating video")
            if let eta { detail += " · " + L("~\(Int(eta.rounded()))s left") }
            return WorkflowNodeProgress(fraction: fraction, detail: detail)
        default: return nil
        }
    }

    // MARK: - Remote

    private static func runRemote(
        spec: MediaSpec, params: ResolvedMediaParameters, model: MediaModelCandidate, sources: [URL],
        context: WorkflowNodeContext, runtime: MediaNodeRuntime, logs: inout [String]
    ) async throws -> [Produced] {
        let media = model.media
        let c = media.constraints
        var approval: [String: JSONValue] = [
            "workflow": .string(context.workflowName), "step": .string(context.node.name),
            "model": .string(media.displayName), "provider": .string(media.providerName),
            "prompt": .string(params.prompt),
        ]
        switch spec.action {
        case .generate:
            let pixel = c.aspectRatios.isEmpty && c.resolutions.isEmpty
            if !pixel, params.width != nil || params.height != nil {
                logs.append(L("\(media.displayName) sizes images by aspect ratio and resolution, so width and height were not sent."))
            }
            let usesSamplerControls =
                c.defaultSteps != nil || c.maxSteps != nil || (c.backgrounds.isEmpty && c.tasks.isEmpty)
            let request = MediaImageGenerationRequest(
                target: media.target, prompt: params.prompt, negativePrompt: params.negativePrompt,
                width: pixel ? params.width : nil, height: pixel ? params.height : nil,
                aspectRatio: params.aspectRatio ?? c.defaultAspectRatio ?? c.aspectRatios.first,
                resolution: params.resolution ?? c.defaultResolution ?? c.resolutions.first,
                quality: c.defaultQuality ?? c.qualities.first,
                background: params.background ?? c.defaultBackground,
                task: params.task,
                thinkingLevel: params.thinkingLevel ?? c.defaultThinkingLevel,
                steps: c.defaultSteps == nil && c.maxSteps == nil ? nil : params.steps,
                guidance: usesSamplerControls ? params.guidance : nil,
                seed: usesSamplerControls ? Int(exactly: params.seed) : nil,
                count: params.count, format: params.format)
            approval["count"] = .number(Double(params.count))
            if let minimum = media.pricing?.minimumUSD { approval["estimated_minimum_usd"] = .number(minimum * Double(params.count)) }
            try requireApproval(
                await runtime.approveRemote("image", context.caller, JSONValue.object(approval).compactJSONString),
                tool: "image")
            let made = try await runtime.generateRemoteImage(request)
            if let cost = made.compactMap(\.settledCostUSD).reduce(nil, { ($0 ?? 0) + $1 }) {
                logs.append(L("Provider charged \(USDPriceText.format(cost))."))
            }
            return made.map { Produced(url: $0.url, seed: nil, mimeType: $0.mimeType) }
        case .edit:
            guard c.supportsImageEdit else {
                throw WorkflowNodeError.unsupported(
                    L("\(media.displayName) does not support remote image editing."))
            }
            let sourceImages: [MediaSourceImage] = try sources.map { url in
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                let mime = SharedArtifact.mimeType(from: url.lastPathComponent)
                return MediaSourceImage(data: data, mimeType: mime)
            }
            let request = MediaImageGenerationRequest(
                target: media.target, prompt: params.prompt, negativePrompt: params.negativePrompt,
                aspectRatio: params.aspectRatio ?? c.defaultAspectRatio,
                resolution: params.resolution ?? c.defaultResolution ?? c.resolutions.first,
                quality: c.defaultQuality ?? c.qualities.first,
                background: params.background ?? c.defaultBackground,
                task: params.task,
                thinkingLevel: params.thinkingLevel ?? c.defaultThinkingLevel,
                sourceImages: sourceImages,
                count: 1, format: params.format)
            approval["source_count"] = .number(Double(sourceImages.count))
            if let minimum = media.pricing?.minimumUSD { approval["estimated_minimum_usd"] = .number(minimum) }
            try requireApproval(
                await runtime.approveRemote("image", context.caller, JSONValue.object(approval).compactJSONString),
                tool: "image")
            let made = try await runtime.generateRemoteImage(request)
            if let cost = made.compactMap(\.settledCostUSD).reduce(nil, { ($0 ?? 0) + $1 }) {
                logs.append(L("Provider charged \(USDPriceText.format(cost))."))
            }
            return made.map { Produced(url: $0.url, seed: nil, mimeType: $0.mimeType) }
        case .upscale:
            guard c.supportsUpscale else {
                throw WorkflowNodeError.unsupported(
                    L("\(media.displayName) does not support remote image upscaling."))
            }
            let sourceImages: [MediaSourceImage] = try sources.prefix(1).map { url in
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                let mime = SharedArtifact.mimeType(from: url.lastPathComponent)
                return MediaSourceImage(data: data, mimeType: mime)
            }
            let resolvedResolution =
                params.resolution
                ?? (params.scale >= 4 ? "4K" : "2K")
            let request = MediaImageGenerationRequest(
                target: media.target, prompt: params.prompt,
                resolution: resolvedResolution,
                task: "UPSCALE",
                sourceImages: sourceImages,
                count: 1, format: params.format)
            approval["resolution"] = .string(resolvedResolution)
            if let minimum = media.pricing?.minimumUSD { approval["estimated_minimum_usd"] = .number(minimum) }
            try requireApproval(
                await runtime.approveRemote("image", context.caller, JSONValue.object(approval).compactJSONString),
                tool: "image")
            let made = try await runtime.generateRemoteImage(request)
            if let cost = made.compactMap(\.settledCostUSD).reduce(nil, { ($0 ?? 0) + $1 }) {
                logs.append(L("Provider charged \(USDPriceText.format(cost))."))
            }
            return made.map { Produced(url: $0.url, seed: nil, mimeType: $0.mimeType) }
        case .video:
            if let duration = params.duration, !c.durations.isEmpty, !c.durations.contains(duration) {
                throw WorkflowNodeError.unsupported(
                    L("\(media.displayName) takes durations \(c.durations.joined(separator: ", ")), not \(duration)."))
            }
            let source = try sources.first.map { url -> (Data, String) in
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                let mime = SharedArtifact.mimeType(from: url.lastPathComponent)
                return (data, mime)
            }
            let request = MediaVideoGenerationRequest(
                target: media.target, prompt: params.prompt, negativePrompt: params.negativePrompt,
                sourceImage: source?.0, sourceImageMIMEType: source?.1,
                duration: params.duration ?? c.durations.first ?? "5",
                aspectRatio: params.aspectRatio ?? c.defaultAspectRatio,
                resolution: params.resolution ?? c.defaultResolution, audio: params.audio)
            let quote = try await runtime.quoteVideo(request)
            approval["quote_usd"] = .number(quote.usd)
            logs.append(L("Quoted \(USDPriceText.format(quote.usd))."))
            try requireApproval(
                await runtime.approveRemote("video", context.caller, JSONValue.object(approval).compactJSONString),
                tool: "video")
            let onProgress = context.onProgress
            let video = try await runtime.generateVideo(request, quote) { event in
                if case .queued = event {
                    onProgress?(WorkflowNodeProgress(fraction: nil, detail: L("Queued at the provider")))
                } else if let progress = Self.videoProgress(event) {
                    onProgress?(progress)
                }
            }
            return [Produced(url: video.url, seed: nil, mimeType: video.mimeType)]
        }
    }

    private static func requireApproval(_ approval: MediaRemoteApproval, tool: String) throws {
        switch approval {
        case .approved: return
        case .denied:
            throw WorkflowNodeError.unsupported(
                tool == "video"
                    ? L("The quoted video job was not approved.") : L("The billable image job was not approved."))
        case .nobodyToAsk:
            throw WorkflowNodeError.unsupported(
                tool == "video"
                    ? L("Nobody is watching this run to approve a billable video job. Set the agent's Video permission to Always Allow to make videos in unattended runs.")
                    : L("Nobody is watching this run to approve a billable image job. Set the agent's Image permission to Always Allow to use a provider in unattended runs."))
        }
    }

    // MARK: - Saving

    struct Saved {
        var artifact: WorkflowArtifact
        var outputValue: JSONValue
        var isVideo: Bool
    }

    /// Copies each file into the run's files (PNG gets the settings in its
    /// text chunks, like other image tools write), and describes it.
    static func save(
        _ produced: [Produced], spec: MediaSpec, params: ResolvedMediaParameters, model: MediaModelCandidate,
        context: WorkflowNodeContext
    ) throws -> [Saved] {
        let dir = OsaurusPaths.workflowRunArtifacts(workflowID: context.workflowID, runID: context.runID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stepID = context.node.id.hasSuffix(".item") ? String(context.node.id.dropLast(".item".count)) : context.node.id
        let itemTag = context.bindings.index.map { "-\($0 + 1)" } ?? ""
        let tag = String(UUID().uuidString.prefix(6)).lowercased()

        return try produced.enumerated().map { offset, item in
            let ext = item.url.pathExtension.isEmpty ? params.format.rawValue : item.url.pathExtension.lowercased()
            let seedTag = item.seed.map { "-s\($0)" } ?? ""
            let filename = "\(stepID)\(itemTag)-\(offset + 1)\(seedTag)-\(tag).\(ext)"
            let dest = dir.appendingPathComponent(filename)
            var metadata = settings(spec: spec, params: params, model: model, seed: item.seed)
            metadata["node_id"] = .string(stepID)
            if let index = context.bindings.index { metadata["item_index"] = .number(Double(index)) }
            let mime = item.mimeType ?? SharedArtifact.mimeType(from: filename)
            let isVideo = mime.hasPrefix("video/")
            let isSVG = mime == "image/svg+xml" || ext == "svg"
            let size = (isVideo || isSVG) ? nil : pixelSize(item.url)
            if let (w, h) = size {
                metadata["width"] = .number(Double(w))
                metadata["height"] = .number(Double(h))
            }
            if ext == "png", !isVideo, !isSVG {
                if !writePNG(from: item.url, to: dest, metadata: metadata) {
                    try copyReplacing(item.url, to: dest)
                }
            } else {
                try copyReplacing(item.url, to: dest)
            }
            discardOriginal(item.url)
            let bytes = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            var value: [String: JSONValue] = [
                "path": .string(dest.path), "url": .string(dest.absoluteString),
            ]
            if isVideo {
                value["mime_type"] = .string(mime)
            } else {
                if let seed = item.seed { value["seed"] = .number(Double(seed)) }
                if let (w, h) = size {
                    value["width"] = .number(Double(w))
                    value["height"] = .number(Double(h))
                }
                value["format"] = .string(ext)
                if isSVG { value["mime_type"] = .string(mime) }
            }
            let artifact = WorkflowArtifact(
                source: .generated, nodeID: stepID, filename: filename, mimeType: mime, path: dest.path,
                fileSize: bytes, description: params.prompt.isEmpty ? nil : String(params.prompt.prefix(200)),
                metadata: metadata)
            return Saved(artifact: artifact, outputValue: .object(value), isVideo: isVideo)
        }
    }

    /// The settings that made one file, as the step asked for them.
    static func settings(
        spec: MediaSpec, params: ResolvedMediaParameters, model: MediaModelCandidate, seed: UInt64?
    ) -> [String: JSONValue] {
        var m: [String: JSONValue] = [
            "action": .string(spec.action.rawValue),
            "model": .string(model.displayName),
            "model_id": .string(model.target.modelID),
            "backend": .string("remote"),
            "seed_mode": .string(params.seedMode.rawValue),
            "format": .string(params.format.rawValue),
            "parameters": .string("requested"),
        ]
        if !params.prompt.isEmpty { m["prompt"] = .string(params.prompt) }
        if let v = params.negativePrompt { m["negative_prompt"] = .string(v) }
        if let v = seed { m["seed"] = .number(Double(v)) }
        if let v = params.steps ?? model.media.constraints.defaultSteps { m["steps"] = .number(Double(v)) }
        if let v = params.guidance { m["guidance"] = .number(v) }
        if spec.action == .upscale { m["scale"] = .number(Double(params.scale)) }
        if spec.action == .video {
            if let v = params.duration { m["duration"] = .string(v) }
        }
        if let v = params.resolution { m["resolution"] = .string(v) }
        if let v = params.aspectRatio { m["aspect_ratio"] = .string(v) }
        if let v = params.background { m["background"] = .string(v) }
        if let v = params.task { m["task"] = .string(v) }
        if let v = params.thinkingLevel { m["thinking_level"] = .string(v) }
        if !params.sources.isEmpty { m["sources"] = .array(params.sources.map(JSONValue.string)) }
        return m
    }

    /// The job's own copy in the shared generated-images folder; the run's
    /// copy is the one every output points at. Files elsewhere (a source
    /// the step was handed) are never touched.
    static func discardOriginal(_ url: URL) {
        let folder = OsaurusPaths.generatedImages().standardizedFileURL.resolvingSymlinksInPath().path + "/"
        guard url.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(folder) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private static func copyReplacing(_ from: URL, to dest: URL) throws {
        if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
        try FileManager.default.copyItem(at: from, to: dest)
    }

    /// Re-writes a PNG with the settings in its Description text chunk.
    /// PNG is lossless, so the pixels are unchanged.
    static func writePNG(from source: URL, to dest: URL, metadata: [String: JSONValue]) -> Bool {
        guard let src = CGImageSourceCreateWithURL(source as CFURL, nil),
            let out = CGImageDestinationCreateWithURL(dest as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return false }
        let png: [CFString: Any] = [
            kCGImagePropertyPNGDescription: JSONValue.object(metadata).compactJSONString,
            kCGImagePropertyPNGSoftware: "ORBITA",
            kCGImagePropertyPNGTitle: (metadata["prompt"]?.stringValue).map { String($0.prefix(200)) } ?? "",
        ]
        CGImageDestinationAddImageFromSource(out, src, 0, [kCGImagePropertyPNGDictionary: png] as CFDictionary)
        return CGImageDestinationFinalize(out)
    }

    /// The settings a PNG this step wrote carries, for "reuse settings".
    static func readPNGSettings(_ url: URL) -> [String: JSONValue]? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
            let png = props[kCGImagePropertyPNGDictionary] as? [CFString: Any],
            let text = png[kCGImagePropertyPNGDescription] as? String,
            let data = text.data(using: .utf8),
            let value = try? JSONDecoder().decode(JSONValue.self, from: data)
        else { return nil }
        return value.objectValue
    }

    static func pixelSize(_ url: URL) -> (Int, Int)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
            let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return (w, h)
    }
}
