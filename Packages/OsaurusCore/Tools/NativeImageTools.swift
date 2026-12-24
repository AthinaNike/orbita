//
//  NativeImageTools.swift
//  osaurus
//
//  Built-in tool surface for agent-launched image jobs on a connected provider. One `image`
//  tool serves BOTH generation and editing: when `source_paths` is provided the
//  job edits those images, otherwise it generates a fresh one. The thin tool
//  parses + validates arguments and hands a configured `ImageSubagentKind` to
//  the shared `SubagentSession` host (recursion guard, live feed, compact
//  result, telemetry); the kind owns model resolution, permission, and the job.
//

import Foundation

public final class ImageTool: OsaurusTool, @unchecked Sendable {
    public let name = "image"

    /// Shared description (gen + edit), also shown in the permission prompt by
    /// the kind. Used when a ready edit model is installed.
    public static let toolDescription =
        "Create or edit an image with the user's configured image model. To create, call with a "
        + "`prompt`. To edit an existing image, also pass `source_paths` (one to four local image "
        + "paths from prior results or attachments) — that switches the tool into edit mode. The "
        + "result is shown to the user automatically; do NOT call share_artifact on it."

    /// Generation-only description, used when NO ready edit model is installed.
    /// Drops every edit affordance so the schema never offers an edit the
    /// runtime can't perform. Paired with `generationOnlyParameters`.
    public static let generationOnlyToolDescription =
        "Create an image with the user's configured image model: call with a `prompt`. The result is "
        + "shown to the user automatically; do NOT call share_artifact on it."

    public var description: String { Self.toolDescription }

    public let parameters: JSONValue? = .object([
        "type": .string("object"),
        "additionalProperties": .bool(false),
        "properties": .object([
            "prompt": .object([
                "type": .string("string"),
                "description": .string(
                    "What to create, or — when `source_paths` is set — how to transform the source image(s)."
                ),
            ]),
            "source_paths": .object([
                "type": .string("array"),
                "items": .object(["type": .string("string")]),
                "description": .string(
                    "Optional ordered local source image paths from prior results or attachments, within the selected model’s reference limit. "
                        + "Providing this switches the tool into EDIT mode; omit it to generate a new image."
                ),
            ]),
            "model": .object([
                "type": .string("string"),
                "description": .string("Optional configured image model id. Omit to use the default."),
            ]),
            "negative_prompt": .object([
                "type": .string("string"),
                "description": .string("Optional negative prompt."),
            ]),
            "width": .object(["type": .string("integer"), "description": .string("Optional width in pixels.")]),
            "height": .object(["type": .string("integer"), "description": .string("Optional height in pixels.")]),
            "aspect_ratio": .object([
                "type": .string("string"),
                "description": .string("Optional aspect ratio for models (e.g. \"1:1\", \"16:9\", \"9:16\", \"4:3\")."),
            ]),
            "resolution": .object([
                "type": .string("string"),
                "description": .string("Optional output resolution tier for models (e.g. \"1K\", \"2K\", \"4K\", \"8K\")."),
            ]),
            "background": .object([
                "type": .string("string"),
                "enum": .array([.string("auto"), .string("opaque"), .string("transparent")]),
                "description": .string("Optional background mode for models that support transparency."),
            ]),
            "task": .object([
                "type": .string("string"),
                "enum": .array([.string("generate"), .string("upscale"), .string("svg_layering")]),
                "description": .string("Optional task mode (standard generate, upscale, or layered svg_layering)."),
            ]),
            "thinking_level": .object([
                "type": .string("string"),
                "enum": .array([.string("minimal"), .string("medium"), .string("high")]),
                "description": .string("Optional reasoning effort for models that support thinking (e.g. Nano Banana 3)."),
            ]),
            "steps": .object(["type": .string("integer"), "description": .string("Optional denoise step count.")]),
            "guidance": .object(["type": .string("number"), "description": .string("Optional guidance scale.")]),
            "seed": .object(["type": .string("integer"), "description": .string("Optional deterministic seed.")]),
        ]),
        "required": .array([.string("prompt")]),
    ])

    /// Generation-only parameter schema: the full schema minus the edit-only
    /// fields (`source_paths`), with the `prompt` description
    /// narrowed to creation. Selected by `resolveTools` / the agent-run path
    /// when no ready edit model is installed, so the model literally cannot
    /// request an edit (no `source_paths` to set). Kept as a stored literal so
    /// the rendered schema is byte-stable per availability state for KV reuse.
    public static let generationOnlyParameters: JSONValue = .object([
        "type": .string("object"),
        "additionalProperties": .bool(false),
        "properties": .object([
            "prompt": .object([
                "type": .string("string"),
                "description": .string("What to create."),
            ]),
            "model": .object([
                "type": .string("string"),
                "description": .string("Optional configured image model id. Omit to use the default."),
            ]),
            "negative_prompt": .object([
                "type": .string("string"),
                "description": .string("Optional negative prompt."),
            ]),
            "width": .object(["type": .string("integer"), "description": .string("Optional width in pixels.")]),
            "height": .object(["type": .string("integer"), "description": .string("Optional height in pixels.")]),
            "aspect_ratio": .object([
                "type": .string("string"),
                "description": .string("Optional aspect ratio for models (e.g. \"1:1\", \"16:9\", \"9:16\", \"4:3\")."),
            ]),
            "resolution": .object([
                "type": .string("string"),
                "description": .string("Optional output resolution tier for models (e.g. \"1K\", \"2K\", \"4K\", \"8K\")."),
            ]),
            "background": .object([
                "type": .string("string"),
                "enum": .array([.string("auto"), .string("opaque"), .string("transparent")]),
                "description": .string("Optional background mode for models that support transparency."),
            ]),
            "task": .object([
                "type": .string("string"),
                "enum": .array([.string("generate"), .string("upscale"), .string("svg_layering")]),
                "description": .string("Optional task mode (standard generate, upscale, or layered svg_layering)."),
            ]),
            "thinking_level": .object([
                "type": .string("string"),
                "enum": .array([.string("minimal"), .string("medium"), .string("high")]),
                "description": .string("Optional reasoning effort for models that support thinking (e.g. Nano Banana 3)."),
            ]),
            "steps": .object(["type": .string("integer"), "description": .string("Optional denoise step count.")]),
            "guidance": .object(["type": .string("number"), "description": .string("Optional guidance scale.")]),
            "seed": .object(["type": .string("integer"), "description": .string("Optional deterministic seed.")]),
        ]),
        "required": .array([.string("prompt")]),
    ])

    /// The generation-only `image` spec (no edit fields, generation-only
    /// description). The single builder both surfacing paths use to swap the
    /// tool when no ready edit model exists, so the native chat and agent-run
    /// schemas stay in parity. Internal (not `public`) because `Tool` is an
    /// internal type and both call sites live in this module.
    static func generationOnlySpec() -> Tool {
        Tool(
            type: "function",
            function: ToolFunction(
                name: "image",
                description: generationOnlyToolDescription,
                parameters: generationOnlyParameters
            )
        )
    }

    public init() {}

    public var bypassRegistryTimeout: Bool { true }

    public func execute(argumentsJSON: String) async throws -> String {
        let argsReq = requireArgumentsDictionary(argumentsJSON, tool: name)
        guard case .value(let args) = argsReq else { return argsReq.failureEnvelope ?? "" }

        let requestedTask = Self.optionalString(args["task"])?.lowercased()
        let prompt: String
        if requestedTask == "upscale" {
            prompt = Self.optionalString(args["prompt"]) ?? ""
        } else {
            let promptReq = requireString(args, "prompt", expected: "non-empty image prompt", tool: name)
            guard case .value(let requiredPrompt) = promptReq else { return promptReq.failureEnvelope ?? "" }
            prompt = requiredPrompt
        }

        let params = Self.buildParams(args: args, prompt: prompt)
        return await SubagentSession.run(
            ImageSubagentKind(params: params, argumentsJSON: argumentsJSON),
            tool: name
        )
    }

    /// Build the parsed/validated `image` job params from a decoded argument
    /// dictionary. Extracted from `execute` so the `source_paths` → edit routing
    /// and clamping are covered model-free. `source_paths` presence (after
    /// trimming + dropping empties) is the single switch into edit mode.
    static func buildParams(args: [String: Any], prompt: String) -> ImageJobParams {
        let sourcePaths =
            ArgumentCoercion.stringArray(args["source_paths"])?
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty } ?? []

        return ImageJobParams(
            prompt: prompt,
            sourcePaths: sourcePaths,
            model: optionalString(args["model"]),
            negativePrompt: optionalString(args["negative_prompt"]),
            width: ArgumentCoercion.int(args["width"]).map(clampedDimension),
            height: ArgumentCoercion.int(args["height"]).map(clampedDimension),
            aspectRatio: optionalString(args["aspect_ratio"]),
            resolution: optionalString(args["resolution"]),
            background: optionalString(args["background"]),
            task: optionalString(args["task"]),
            thinkingLevel: optionalString(args["thinking_level"]),
            steps: ArgumentCoercion.int(args["steps"]).map { min(50, max(1, $0)) },
            guidance: optionalFloat(args["guidance"]).map { min(20, max(0, $0)) },
            seed: optionalUInt64(args["seed"])
        )
    }

    // MARK: - Argument coercion

    private static func optionalString(_ raw: Any?) -> String? {
        guard let value = raw as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func optionalUInt64(_ raw: Any?) -> UInt64? {
        if let int = ArgumentCoercion.int(raw), int >= 0 {
            return UInt64(int)
        }
        if let string = raw as? String {
            return UInt64(string.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private static func optionalFloat(_ raw: Any?) -> Float? {
        if let float = raw as? Float { return float }
        if let double = raw as? Double { return Float(double) }
        if let number = raw as? NSNumber { return number.floatValue }
        if let string = raw as? String {
            return Float(string.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private static func clampedDimension(_ value: Int) -> Int {
        let bounded = min(4096, max(256, value))
        let rounded = (bounded / 16) * 16
        return max(256, rounded)
    }
}
