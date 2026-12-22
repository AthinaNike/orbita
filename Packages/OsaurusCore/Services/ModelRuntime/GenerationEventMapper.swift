//
//  GenerationEventMapper.swift
//  osaurus
//
//  Bridge from vmlx-swift `Generation` events to osaurus's typed
//  `ModelRuntimeEvent`. Reasoning stripping, tool-call extraction, AND
//  text-level stop-sequence matching all live inside `BatchEngine.generate`,
//  so this layer is purely a translation step:
//
//    .chunk(text)     -> .tokens(text)         (pure user-visible answer)
//    .reasoning(text) -> .reasoning(text)      (chain-of-thought delta)
//    .prefillProgress -> .prefillProgress(...) (prompt-processing progress)
//    .toolCall(call)  -> .toolInvocation(...)  (parsed tool envelope)
//    .info(info)      -> .completionInfo(...)  (final stats / stopReason)
//
//  Stop sequences are enforced by the library via
//  `GenerateParameters.extraStopStrings` — when one matches, the engine
//  emits the safe prefix as `.chunk`, halts generation, and finishes the
//  stream with `.info(stopReason: .stop)`. Osaurus never inspects chunk
//  text for stop-sequence matches.
//

import Foundation
import MLX
@preconcurrency import MLXLMCommon
import os.log

private let mapperSignposter = OSSignposter(subsystem: "ai.osaurus", category: "Generation")
private let mapperLog = Logger(subsystem: "ai.osaurus", category: "Generation")

enum GenerationEventMapper {

    /// Per-request facts the mapper cannot observe from the event stream
    /// but a handled GPU failure report needs: the decode path the request
    /// was resolved to, and where the model bundle lives. Identifiers only.
    struct FailureRequestContext: Sendable {
        /// `ModelRuntime.describeDraftStrategy` of the request's strategy.
        var decodePath: String? = nil
        /// The native-MTP depth the request asked for, when it is one.
        var configuredDepth: Int? = nil
        /// `HandledGPUFailureReport.volumeKind(of:)` of the bundle directory.
        var modelVolumeKind: String? = nil
        /// Request-correlated disk-fetch figures, if available. A process-wide
        /// latest sample cannot be assigned to this request without identity.
        var diskRestoreSample: (@Sendable () -> (bytes: Int64, ms: Double)?)? = nil

        init(
            decodePath: String? = nil, configuredDepth: Int? = nil,
            modelVolumeKind: String? = nil,
            diskRestoreSample: (@Sendable () -> (bytes: Int64, ms: Double)?)? = nil
        ) {
            self.decodePath = decodePath
            self.configuredDepth = configuredDepth
            self.modelVolumeKind = modelVolumeKind
            self.diskRestoreSample = diskRestoreSample
        }
    }

    // MARK: - Helpers

    /// One log line + one signpost event per completion. Pulled out of
    /// `map` so the per-event switch reads as the wire-format translation
    /// it actually is.
    /// Project vmlx's per-generation MTP stats into the transportable
    /// summary, or nil when native MTP did not produce these tokens.
    /// `acceptedByDepth[n]` counts verify cycles that accepted exactly `n`
    /// draft tokens, so the accepted-token total is Σ n·count.
    private static func mtpSummary(from info: GenerateCompletionInfo) -> MTPStatsSummary? {
        guard let mtp = info.nativeMTPStats else { return nil }
        let accepted = mtp.acceptedByDepth.enumerated().reduce(0) { $0 + $1.offset * $1.element }
        return MTPStatsSummary(
            depth: mtp.depth,
            activeDepth: mtp.activeDepth,
            verifyCalls: mtp.verifyCalls,
            acceptedDraftTokens: accepted,
            bonusTokens: mtp.bonusTokens,
            rejectedTokens: mtp.rejectedTokens,
            arFallbackTokens: mtp.arFallbackTokens,
            adaptiveDownshifts: mtp.adaptiveDownshifts,
            adaptiveFallbackReason: mtp.adaptiveFallbackReason,
            avgCommittedPerVerify: mtp.avgCommittedPerVerify
        )
    }

    private static func logCompletionInfo(_ info: GenerateCompletionInfo) {
        mapperLog.info(
            "[perf] mlxStats promptTokens=\(info.promptTokenCount, privacy: .public) promptTps=\(info.promptTokensPerSecond, privacy: .public) promptMs=\(Int(info.promptTime * 1000), privacy: .public) genTokens=\(info.generationTokenCount, privacy: .public) genTps=\(info.tokensPerSecond, privacy: .public) genMs=\(Int(info.generateTime * 1000), privacy: .public) stop=\(String(describing: info.stopReason), privacy: .public) unclosedReasoning=\(info.unclosedReasoning, privacy: .public)"
        )

        // Whether native MTP actually ran. vmlx populates `nativeMTPStats` ONLY
        // when the native-MTP iterator was the one that produced these tokens;
        // every other path (plain AR, dFlash-2) leaves it nil. Nothing in the
        // app read this field, so a turn that requested MTP and was silently
        // excluded by `canUseNativeMTP` — bounded KV window, media in the
        // input, or any sampler whose logits depend on sampled history — was
        // indistinguishable from one where MTP ran and simply didn't help.
        // Both just showed a tok/s number. That made every MTP measurement
        // unfalsifiable, so it is logged before anything else is measured.
        //
        // `nativeMTP=off` does NOT by itself mean the gate rejected the turn —
        // it means native MTP did not produce these tokens, which also covers
        // "not requested". Distinguishing REQUESTED-but-excluded from
        // not-requested needs the gate itself to report its reason, and the
        // gate lives in vmlx (`GenerateParameters.canUseNativeMTP`). This line
        // makes the effect observable; the reason is still a vmlx-side gap.
        if let mtp = info.nativeMTPStats {
            let accepted = mtp.acceptedByDepth.map(String.init).joined(separator: "/")
            mapperLog.info(
                "[perf] decodePath=nativeMTP depth=\(mtp.depth, privacy: .public) activeDepth=\(mtp.activeDepth, privacy: .public) verifyCalls=\(mtp.verifyCalls, privacy: .public) acceptedByDepth=\(accepted, privacy: .public) avgCommittedPerVerify=\(mtp.avgCommittedPerVerify, privacy: .public) avgAcceptProb=\(mtp.avgAcceptProbability, privacy: .public) bonus=\(mtp.bonusTokens, privacy: .public) rejected=\(mtp.rejectedTokens, privacy: .public) arFallbackTokens=\(mtp.arFallbackTokens, privacy: .public) downshifts=\(mtp.adaptiveDownshifts, privacy: .public) fallbackReason=\(mtp.adaptiveFallbackReason ?? "-", privacy: .public) verifier=\(mtp.verifierMode, privacy: .public) cacheMode=\(mtp.cacheMode, privacy: .public)"
            )
            PrefillDebugLog.shared.log(
                "     STEP-MTP   depth=\(mtp.depth) active=\(mtp.activeDepth) "
                    + "verifyCalls=\(mtp.verifyCalls) acceptedByDepth=\(accepted) "
                    + "avgCommitted=\(String(format: "%.2f", mtp.avgCommittedPerVerify)) "
                    + "avgAcceptProb=\(String(format: "%.3f", mtp.avgAcceptProbability)) "
                    + "arFallback=\(mtp.arFallbackTokens) downshifts=\(mtp.adaptiveDownshifts) "
                    + "fallbackReason=\(mtp.adaptiveFallbackReason ?? "-") "
                    + "verifier=\(mtp.verifierMode) cacheMode=\(mtp.cacheMode)"
            )
        } else {
            // Nil native-MTP statistics cannot distinguish AR from DFlash2.
            mapperLog.info("[perf] nativeMTP=off decodePath=unreported")
            PrefillDebugLog.shared.log("     STEP-MTP   nativeMTP=off decodePath=unreported")
        }

        // Prefill diagnostics: vmlx's actual processed-prompt count + prefill
        // timing for this step, then the cumulative cache counters AFTER it.
        // Compare promptTokens here against the STEP-BEGIN tokenizedPrompt: a
        // smaller value means the KV prefix was reused rather than re-prefilled.
        let promptTokens = info.promptTokenCount
        let promptTps = info.promptTokensPerSecond
        let promptMs = Int(info.promptTime * 1000)
        let genTokens = info.generationTokenCount
        let genTps = info.tokensPerSecond
        // Kernel wire-limit rejections since the previous step (rootless sysctl). Non-zero means the model's
        // GPU working set did not fit macOS's wired-memory budget during this step — the Allosaurus-on-48GB
        // failure (0.2 tok/s with plenty of free RAM and a green pressure graph). See vmlx-swift #608.
        let wireRejections = WireRejectionTracker.delta()
        if let wireRejections, wireRejections > 0 {
            mapperLog.warning(
                "[perf] wire-limit rejections=\(wireRejections, privacy: .public) this step: the model's GPU working set exceeds the macOS wired-memory budget"
            )
        }
        PrefillDebugLog.shared.log(
            "     STEP-STATS promptTokens=\(promptTokens) promptMs=\(promptMs) "
                + "promptTps=\(String(format: "%.1f", promptTps)) genTokens=\(genTokens) "
                + "genTps=\(String(format: "%.1f", genTps)) stop=\(String(describing: info.stopReason)) "
                + "wireRejections=\(wireRejections.map(String.init) ?? "unknown")"
        )
        if PrefillDebugLog.shared.isEnabled {
            Task.detached {
                guard let after = await MLXBatchAdapter.snapshotDiagnostics() else { return }
                PrefillDebugLog.shared.log(
                    "     STEP-END   cacheAfter{prefixHits=\(after.prefixHits) "
                        + "prefixMisses=\(after.prefixMisses) diskL2Hits=\(after.diskL2Hits) "
                        + "diskL2Misses=\(after.diskL2Misses) diskL2Stores=\(after.diskL2Stores)}"
                )
            }
        }
        mapperSignposter.emitEvent(
            "mlxStats",
            id: .exclusive,
            "prompt: \(info.promptTokenCount, privacy: .public) tok \(info.promptTokensPerSecond, privacy: .public) tok/s | gen: \(info.generationTokenCount, privacy: .public) tok \(info.tokensPerSecond, privacy: .public) tok/s"
        )
    }

    private static func openAIStopReason(from stopReason: GenerateStopReason) -> String {
        switch stopReason {
        case .stop:
            return "stop"
        case .length:
            return "length"
        case .cancelled:
            return "cancelled"
        }
    }

    /// Serialize a normalized/coerced tool-argument dictionary while preserving
    /// the top-level key order recorded in `rawJSON` (via vMLX's
    /// `ToolCall.Function`). Nested values stay `.osaurusCanonical`; falls back
    /// to canonical sorted keys whenever the key sets do not match cleanly.
    static func serializeJSONObjectPreservingTopLevelKeyOrder(
        _ dictionary: [String: Any],
        rawJSON: String
    ) -> String? {
        guard JSONSerialization.isValidJSONObject(dictionary) else { return nil }
        if let order = MLXLMCommon.ToolCall.Function(
            name: "",
            arguments: [:],
            rawArgumentsJSON: rawJSON
        ).argumentOrder,
            order.count == dictionary.count,
            Set(order).count == order.count,
            Set(order) == Set(dictionary.keys),
            let members = try? order.map({ key -> String in
                let data = try JSONSerialization.data(
                    withJSONObject: [key: dictionary[key]!],
                    options: .osaurusCanonical
                )
                let object = String(decoding: data, as: UTF8.self)
                return String(object.dropFirst().dropLast())
            })
        {
            return "{" + members.joined(separator: ",") + "}"
        }
        guard let data = try? JSONSerialization.data(withJSONObject: dictionary, options: .osaurusCanonical)
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Convert vmlx's `[String: JSONValue]` argument map to a compact JSON
    /// string suitable for `ModelRuntimeEvent.toolInvocation(argsJSON:)`.
    /// On serialization failure, returns a structured error envelope so the
    /// model and the executor both see something they can react to instead
    /// of silently swallowing the argument set.
    private static func serializeArguments(
        _ arguments: [String: MLXLMCommon.JSONValue],
        rawArgumentsJSON: String?,
        argumentOrder: [String]?,
        toolName: String
    ) -> String {
        // Native parsers can preserve the exact JSON member order emitted by
        // the model. Reuse it only when it still decodes to the same typed
        // values; otherwise fall through to the canonical safe serializer.
        // This keeps DSV4's next-turn DSML history byte-stable without making
        // raw protocol text authoritative for tool execution.
        if let rawArgumentsJSON,
            let rawData = rawArgumentsJSON.data(using: .utf8),
            let decoded = try? JSONDecoder().decode(
                [String: MLXLMCommon.JSONValue].self,
                from: rawData
            ),
            decoded == arguments
        {
            return rawArgumentsJSON
        }

        let anyDict = arguments.mapValues { $0.anyValue }
        // Pre-validate the dictionary: `JSONSerialization.data(...)` raises
        // an Objective-C `NSException` (not a Swift `Error`) when given
        // non-finite Doubles, NaN, or other invalid values — Swift `catch`
        // cannot intercept it and the process aborts. Checking
        // `isValidJSONObject` first ensures we always exit through the
        // structured envelope path instead of crashing the runtime.
        guard JSONSerialization.isValidJSONObject(anyDict) else {
            mapperLog.error(
                "[tools] arguments for \(toolName, privacy: .public) failed JSON validation (non-finite number, unsupported type, or non-string key)"
            )
            return errorEnvelope(toolName: toolName)
        }
        do {
            // XML dialects supply typed values plus emitted parameter order,
            // not raw JSON. Retain that order on the app's JSON-string wire
            // so persisted tool history can reconstruct the native prefix.
            // A stale or incomplete sidecar must never drop arguments.
            if let argumentOrder,
                argumentOrder.count == arguments.count,
                Set(argumentOrder).count == argumentOrder.count,
                Set(argumentOrder) == Set(arguments.keys)
            {
                let members = try argumentOrder.map { key -> String in
                    let data = try JSONSerialization.data(
                        withJSONObject: [key: anyDict[key]!], options: .osaurusCanonical)
                    let object = String(decoding: data, as: UTF8.self)
                    return String(object.dropFirst().dropLast())
                }
                return "{" + members.joined(separator: ",") + "}"
            }
            // Sorted keys: replayed verbatim into the next turn's
            // `tool_calls[].function.arguments`; unstable ordering would
            // invalidate the local KV prefix cache. See
            // `JSONDeterminism.swift`.
            let data = try JSONSerialization.data(withJSONObject: anyDict, options: .osaurusCanonical)
            if let json = String(data: data, encoding: .utf8) {
                return json
            }
            mapperLog.error(
                "[tools] arguments for \(toolName, privacy: .public) serialised to non-UTF8 data"
            )
        } catch {
            mapperLog.error(
                "[tools] failed to serialise arguments for \(toolName, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
        }
        return errorEnvelope(toolName: toolName)
    }

    /// Structured error envelope returned by `serializeArguments` on every
    /// failure path. Wire shape is intentionally a valid JSON object so MCP
    /// (and any other downstream tool runner) can detect the failure by
    /// looking for the `_error` field — `MCPProviderTool` already does so.
    private static func errorEnvelope(toolName: String) -> String {
        "{\"_error\":\"argument_serialization_failed\",\"_tool\":\"\(toolName)\"}"
    }
}


/// Process-wide delta of `vm.add_wire_count_over_global_limit` between generation steps.
enum WireRejectionTracker {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var last: Int?

    /// Rejections since the previous call; `nil` when the counter cannot be read (unknown, never a limit).
    static func delta() -> Int? {
        guard let now = SystemWireBudget.snapshot().wireLimitRejections else { return nil }
        lock.lock(); defer { lock.unlock() }
        defer { last = now }
        guard let last else { return 0 }
        return max(0, now - last)
    }
}
