//
//  ImageSubagentKind.swift
//  OsaurusCore — Subagent framework
//
//  The image subagent kind that serves the single `image` tool: generate when
//  `source_paths` is empty, edit when it is set. Resolves the configured image
//  model of a connected provider, asks before the billable call, and hands back
//  the compact image payload the inline-render bridge reads.
//
//  Model divergence (deliberate): `image` is the ONE kind that does NOT use the
//  standard per-agent model picker. Its capability sets
//  `supportsModelOverride = false`, so it is NOT a `SubagentModelResolution`
//  client and AgentsView does not render the shared override row for it. It
//  owns a dedicated model system: separate gen vs edit choices with a "first
//  ready" fallback. The chat-driven kinds (computer_use, spawn) instead share
//  `subagentModelOverrides` → `effectiveSubagentModel` → `SubagentModelResolution`.
//

import Foundation

/// Parsed, validated `image` tool arguments. `sourcePaths` non-empty selects
/// edit mode (`source_paths` → edit); empty selects generation.
struct ImageJobParams: Sendable {
    var prompt: String
    var sourcePaths: [String]
    var model: String?
    var negativePrompt: String?
    var width: Int?
    var height: Int?
    var aspectRatio: String? = nil
    var resolution: String? = nil
    var background: String? = nil
    var task: String? = nil
    var thinkingLevel: String? = nil
    var steps: Int?
    var guidance: Float?
    var seed: UInt64?
    /// `source_paths` present → edit an existing image; otherwise generate.
    var isEdit: Bool { !sourcePaths.isEmpty }
}

final class ImageSubagentKind: SubagentKind, @unchecked Sendable {
    let capability = SubagentCapabilityRegistry.image

    private let params: ImageJobParams
    private let argumentsJSON: String
    private var selectedMediaModel: MediaModelInfo?

    init(params: ImageJobParams, argumentsJSON: String) {
        self.params = params
        self.argumentsJSON = argumentsJSON
    }

    var feedTitle: String {
        let trimmed = params.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = params.isEdit ? "image edit" : "image"
        let body = trimmed.count > 72 ? String(trimmed.prefix(72)) + "…" : trimmed
        return body.isEmpty ? prefix : "\(prefix): \(body)"
    }

    // MARK: - Model resolution

    func resolveModel(_ scope: SubagentScope) async throws -> ResolvedModel {
        let config = SubagentConfigurationStore.snapshot()
        // Per-agent image enable + model (no global master switch): Default /
        // main chat → its own image switch + configured model; a custom agent →
        // its own `imageEnabled` toggle + per-agent model, resolved from the
        // launching agent (`scope`). A nil model falls through to the resolver's
        // first-ready-model fallback below.
        let isDefault = scope.agentId == Agent.defaultId
        let settings = await MainActor.run {
            AgentManager.shared.agent(for: scope.agentId)?.settings
        }
        let imageAllowed = SubagentToolVisibility.imageAvailable(
            isDefault: isDefault,
            config: config,
            perAgentEnabled: settings?.imageEnabled ?? false
        )
        guard imageAllowed || scope.isGrantedByWorkflow(capability) else {
            throw SubagentError.denied(
                params.isEdit
                    ? "Image edit is not enabled for this agent."
                    : "Image generation is not enabled for this agent."
            )
        }
        let configured: String?
        let candidates: [ModelPickerItem]
        if params.isEdit {
            configured = SubagentToolVisibility.effectiveImageEditModel(
                isDefault: isDefault, config: config, settings: settings)
            candidates = await MainActor.run { ModelPickerItemCache.shared.items.imageEditDelegateCandidates }
        } else {
            configured =
                (isDefault ? config.defaultImageGenerationTarget : settings?.imageGenerationTarget)?.modelID
            candidates = await MainActor.run {
                ModelPickerItemCache.shared.items.imageGenerationDelegateCandidates
            }
        }
        let selected: ModelPickerItem?
        if let requested = params.model {
            let matches = candidates.filter { $0.matchesMediaModel(requested) }
            selected = matches.count == 1 ? matches[0] : nil
        } else if let configured {
            selected = candidates.first { $0.matchesMediaModel(configured) }
        } else {
            selected = candidates.first
        }
        guard let selected, let media = selected.mediaModel else {
            throw SubagentError.unavailable(
                params.isEdit
                    ? "No configured image editing model is available."
                    : "No configured image generation model is available.")
        }
        if params.isEdit { try validateEditParameters(constraints: media.constraints) }
        selectedMediaModel = media
        return ResolvedModel(name: selected.displayName)
    }

    private func validateEditParameters(constraints: MediaModelConstraints) throws {
        let normalizedTask = params.task?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let allowsSources =
            constraints.supportsImageEdit || (normalizedTask == "upscale" && constraints.supportsUpscale)
        if !allowsSources {
            throw SubagentError.unavailable("The selected image model does not support editing.")
        }
        if let maxSources = constraints.maxSourceImages, params.sourcePaths.count > maxSources {
            throw SubagentError.invalidArgs(
                message: "source_paths exceeds the selected model's limit of \(maxSources) images",
                field: "source_paths"
            )
        }
    }

    static func buildRemoteImageRequest(
        params: ImageJobParams,
        target: MediaModelTarget,
        constraints: MediaModelConstraints,
        sourceImages: [MediaSourceImage] = []
    ) -> MediaImageGenerationRequest {
        let usesPixelDimensions =
            constraints.aspectRatios.isEmpty && constraints.resolutions.isEmpty
        let usesSamplerControls =
            constraints.defaultSteps != nil || constraints.maxSteps != nil
            || (constraints.backgrounds.isEmpty && constraints.tasks.isEmpty)
        return MediaImageGenerationRequest(
            target: target,
            prompt: params.prompt,
            negativePrompt: params.negativePrompt,
            width: usesPixelDimensions ? params.width : nil,
            height: usesPixelDimensions ? params.height : nil,
            aspectRatio: params.aspectRatio ?? constraints.defaultAspectRatio ?? constraints.aspectRatios.first,
            resolution: params.resolution ?? constraints.defaultResolution ?? constraints.resolutions.first,
            quality: constraints.defaultQuality ?? constraints.qualities.first,
            background: params.background ?? constraints.defaultBackground,
            task: params.task,
            thinkingLevel: params.thinkingLevel ?? constraints.defaultThinkingLevel,
            sourceImages: sourceImages,
            steps: constraints.defaultSteps == nil && constraints.maxSteps == nil ? nil : params.steps,
            guidance: usesSamplerControls ? params.guidance.map(Double.init) : nil,
            seed: usesSamplerControls ? params.seed.flatMap { Int(exactly: $0) } : nil,
            // Tool artifact enrichment currently displays one media
            // artifact per call; never bill for hidden variants.
            count: 1,
            format: .png
        )
    }

    // MARK: - Permission

    func permission(_ scope: SubagentScope, _ resolved: ResolvedModel) async -> SubagentDecision {
        let config = SubagentConfigurationStore.snapshot()
        // Default / main chat → global permission map; a custom agent → its own
        // `subagentPermissions`, resolved from the launching agent (`scope`).
        let settings = await MainActor.run {
            AgentManager.shared.agent(for: scope.agentId)?.settings
        }
        let policy = SubagentToolVisibility.effectivePermission(
            capabilityId: capability.id,
            isDefault: scope.agentId == Agent.defaultId,
            config: config,
            settings: settings
        )
        guard policy != .deny else {
            return .denied(
                "\(params.isEdit ? "Image edit" : "Image generation") is denied by this agent's permission settings."
            )
        }
        // Every call is billable and sends the prompt off this Mac, so it asks
        // each time whatever the stored policy.
        var approvalValues: [String: Any] = [
            "resolved_model": resolved.name,
            "backend": selectedMediaModel?.providerName ?? "",
            "billing_notice": "This image is generated by a billable remote provider.",
        ]
        if let privacy = selectedMediaModel?.privacy {
            approvalValues["privacy"] = privacy
        }
        if let minimum = selectedMediaModel?.pricing?.minimumUSD {
            approvalValues["estimated_minimum_usd"] = minimum
        }
        let approved = await ToolPermissionPromptService.requestApproval(
            toolName: "image",
            description:
                "Generate a billable remote image. The provider, privacy policy, and estimated "
                + "minimum price are shown in this approval.",
            argumentsJSON: SubagentApprovalArguments.enrichedJSON(
                from: argumentsJSON,
                values: approvalValues
            )
        )
        return approved ? .allow : .userDenied("User denied billable remote image generation.")
    }

    // MARK: - Run

    func run(
        _ scope: SubagentScope,
        _ resolved: ResolvedModel,
        feed: SubagentFeed,
        interrupt: InterruptToken
    ) async throws -> SubagentResult {
        guard let media = selectedMediaModel else {
            throw SubagentError.unavailable("No configured image model is available.")
        }
        feed.emitPhase(params.isEdit ? "editing" : "generating", detail: resolved.name)
        do {
            let constraints = media.constraints
            let sourceImages: [MediaSourceImage]
            if params.isEdit {
                let maxSources = constraints.maxSourceImages ?? 4
                let rawSources = try Self.loadSourceImages(paths: params.sourcePaths, maxCount: maxSources)
                sourceImages = rawSources.map { data in
                    let format = (try? MediaFileValidation.detectImageFormat(data)) ?? .png
                    return MediaSourceImage(data: data, mimeType: "image/\(format.rawValue)")
                }
            } else {
                sourceImages = []
            }
            let request = Self.buildRemoteImageRequest(
                params: params,
                target: media.target,
                constraints: constraints,
                sourceImages: sourceImages
            )
            let generated = try await MediaGenerationCoordinator.shared.generateImage(request)
            guard let first = generated.first else {
                throw MediaGenerationError.invalidResponse
            }
            let isUpscale = params.task?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "upscale"
            let mode = isUpscale ? "upscale" : (params.isEdit ? "edit" : "generate")
            var payload: [String: Any] = [
                "kind": "generated_media_job",
                "media_type": "image",
                "mode": mode,
                "job_id": first.url.deletingPathExtension().lastPathComponent,
                "model": first.modelID,
                "status": "completed",
                "already_displayed": true,
                "display_note":
                    "The image is already shown to the user; do NOT call share_artifact for it.",
                "images": generated.map {
                    [
                        "path": $0.url.path,
                        "url": $0.url.absoluteString,
                        "mime_type": $0.mimeType,
                    ]
                },
            ]
            if let settledCostUSD = first.settledCostUSD {
                payload["settled_cost_usd"] = settledCostUSD
            }
            let verb = isUpscale ? "Upscaled" : (params.isEdit ? "Edited" : "Generated")
            return SubagentResult(
                payload: payload,
                summary:
                    "\(verb) \(generated.count) image\(generated.count == 1 ? "" : "s") "
                    + "with \(resolved.name)."
            )
        } catch let inputError as NativeImageToolInputError {
            throw SubagentError.invalidArgs(
                message: String(describing: inputError),
                field: "source_paths",
                expected: "existing local image files under 80 MB each"
            )
        } catch {
            throw SubagentError.executionFailed(
                message: error.localizedDescription,
                retryable: error is CancellationError
            )
        }
    }

    // MARK: - Source image loading (edit)

    static func loadSourceImages(paths: [String], maxCount: Int = 4) throws -> [Data] {
        let trimmed = paths.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !trimmed.isEmpty, trimmed.count <= max(1, maxCount) else {
            throw NativeImageToolInputError.invalidSourceCount
        }
        return try trimmed.map { path in
            let url = URL.osaurusImageFileURL(path)
            let ext = url.pathExtension.lowercased()
            guard ["png", "jpg", "jpeg", "webp", "heic"].contains(ext) else {
                throw NativeImageToolInputError.unsupportedExtension(path)
            }
            // A missing file makes `resourceValues` throw NSCocoaErrorDomain 260
            // BEFORE the isRegularFile guard can run — without this mapping a
            // bad source path surfaced as `execution_error` ("the edit
            // subsystem broke") instead of `invalid_args` ("fix your path"),
            // pointing the calling model away from the actual repair.
            let values: URLResourceValues
            do {
                values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            } catch {
                throw NativeImageToolInputError.notAFile(path)
            }
            guard values.isRegularFile == true else {
                throw NativeImageToolInputError.notAFile(path)
            }
            if let size = values.fileSize, size > 80 * 1024 * 1024 {
                throw NativeImageToolInputError.fileTooLarge(path)
            }
            return try Data(contentsOf: url)
        }
    }
}

enum NativeImageToolInputError: Error, CustomStringConvertible {
    case invalidSourceCount
    case unsupportedExtension(String)
    case notAFile(String)
    case fileTooLarge(String)

    var description: String {
        switch self {
        case .invalidSourceCount:
            return "source_paths must contain one to four image paths"
        case .unsupportedExtension(let path):
            return "unsupported source image extension: \(path)"
        case .notAFile(let path):
            return "source image path is not a regular file: \(path)"
        case .fileTooLarge(let path):
            return "source image exceeds 80 MB limit: \(path)"
        }
    }
}

extension URL {
    static func osaurusImageFileURL(_ path: String) -> URL {
        if let url = URL(string: path), url.isFileURL {
            return url
        }
        return URL(fileURLWithPath: path)
    }
}
