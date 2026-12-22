//
//  SubagentSession.swift
//  OsaurusCore — Subagent framework
//
//  The shared host every nested subagent funnels through. Generalized from
//  computer_use's scaffolding so spawn / image / computer_use
//  share ONE lifecycle:
//
//    recursion guard → scope ids → resolve model → permission → register
//      feed + interrupt → per-launcher admission → run kind → normalize to a
//      compact ToolEnvelope → defer cleanup → telemetry
//
//  The host is driven entirely through `any SubagentKind`, which is also the
//  deterministic test seam: a scripted kind exercises the full control flow
//  model-free (no tokens) in CI.
//

import Foundation
import os

private let subagentLog = Logger(subsystem: "ai.osaurus", category: "Subagent")

/// Lightweight run-outcome telemetry for the subagent family. Kept as a log
/// hook so the host stays dependency-free; richer `FeatureTelemetry` rows are
/// emitted by individual kinds where they already exist (computer_use).
enum SubagentTelemetry {
    /// Some delegated surfaces report completion counts but no prompt count.
    /// Keep absent measurements distinct from a measured zero in diagnostics.
    static func usageDescription(_ usage: [String: Any]?) -> String {
        guard let usage else { return "" }
        let prompt = (usage["prompt_tokens"] as? Int).map(String.init) ?? "unknown"
        let completion = (usage["completion_tokens"] as? Int).map(String.init) ?? "unknown"
        var description = " promptTokens=\(prompt) completionTokens=\(completion)"
        if let tps = usage["tokens_per_second"] as? Double {
            description += String(format: " tokPerSec=%.1f", tps)
        }
        return description
    }

    static func record(
        kindId: String,
        success: Bool,
        elapsed: TimeInterval,
        usage: [String: Any]? = nil
    ) {
        let extra = usageDescription(usage)
        subagentLog.info(
            "subagent run kind=\(kindId, privacy: .public) success=\(success, privacy: .public) elapsed=\(elapsed, format: .fixed(precision: 2), privacy: .public)s\(extra, privacy: .public)"
        )
    }
}

/// A subagent run after target resolution and permission, but before
/// admission or model execution.
struct PreparedSubagentRun: Sendable {
    let kind: any SubagentKind
    let tool: String
    let scope: SubagentScope
    let resolved: ResolvedModel
}

enum SubagentPreparationResult: Sendable {
    case ready(PreparedSubagentRun)
    /// Already-normalized ToolEnvelope JSON.
    case failure(String)
}

/// Presentation/interrupt plumbing for one prepared run. Normal single-worker
/// calls let the host create and register these values; a caller that owns
/// the visible row supplies an unregistered feed and its own interrupt token.
struct SubagentRunPresentation: Sendable {
    let feed: SubagentFeed
    let interrupt: InterruptToken
    let registerWithUI: Bool
    let finishFeed: Bool

    init(
        feed: SubagentFeed,
        interrupt: InterruptToken,
        registerWithUI: Bool,
        finishFeed: Bool = true
    ) {
        self.feed = feed
        self.interrupt = interrupt
        self.registerWithUI = registerWithUI
        self.finishFeed = finishFeed
    }
}

public enum SubagentSession {
    /// Active-kind recursion guard. Set while ANY subagent kind runs so a
    /// nested subagent call refuses (generalizes the per-tool delegation
    /// guards into one guard for the whole family). Carries the running kind's
    /// id for the message.
    @TaskLocal public static var activeKindId: String?

    /// True when a subagent kind is currently running on this task tree.
    public static var isActive: Bool { activeKindId != nil }

    /// Run any subagent kind end to end and return a canonical envelope.
    public static func run(_ kind: any SubagentKind, tool: String) async -> String {
        switch await prepare(kind, tool: tool) {
        case .failure(let envelope):
            return envelope
        case .ready(let prepared):
            return await runPrepared(prepared)
        }
    }

    /// Resolve and authorize a kind without admitting it.
    static func prepare(
        _ kind: any SubagentKind,
        tool: String,
        scope explicitScope: SubagentScope? = nil,
        interrupt: InterruptToken? = nil
    ) async -> SubagentPreparationResult {
        func cancellationEnvelope(_ message: String) -> String {
            let userInterrupted = interrupt?.isInterrupted == true
            return ToolEnvelope.failure(
                kind: userInterrupted ? .userDenied : .executionError,
                message:
                    userInterrupted
                    ? "Run was stopped by the user. \(message)"
                    : message,
                tool: tool,
                retryable: false,
                metadata: ["cancelled": true]
            )
        }
        if interrupt?.isInterrupted == true || Task.isCancelled {
            return .failure(
                cancellationEnvelope(
                    "Target preparation did not complete."
                )
            )
        }

        // One recursion guard for the whole subagent family: a running
        // subagent (of any kind) cannot start another.
        if let active = activeKindId {
            return .failure(ToolEnvelope.failure(
                kind: .rejected,
                message:
                    "\(tool) cannot be called from inside a running subagent (\(active)). "
                    + "Finish the current subagent and return its result first.",
                tool: tool,
                retryable: false,
                metadata: ["recursion": true]
            ))
        }

        let scope = explicitScope ?? SubagentScope.current()

        let resolved: ResolvedModel
        let resolution = OwnedSubagentOperation {
            try await kind.resolveModel(scope)
        }
        do {
            resolved = try await resolution.value(
                cancellationRequested: { interrupt?.isInterrupted == true }
            )
        } catch is CancellationError {
            return .failure(
                cancellationEnvelope(
                    "Target resolution did not complete."
                )
            )
        } catch {
            return .failure(envelope(for: error, tool: tool))
        }
        if interrupt?.isInterrupted == true || Task.isCancelled {
            return .failure(
                cancellationEnvelope(
                    "Target resolution did not complete."
                )
            )
        }

        // Permission (policy gate / interactive prompt / rich gate). Own and
        // drain the operation exactly like target resolution so a visible Stop
        // during an AppKit prompt cancels/dismisses it instead of leaving an
        // unowned continuation behind.
        let permissionOperation = OwnedSubagentOperation {
            await kind.permission(scope, resolved)
        }
        let decision: SubagentDecision
        do {
            decision = try await permissionOperation.value(
                cancellationRequested: { interrupt?.isInterrupted == true }
            )
        } catch {
            return .failure(
                cancellationEnvelope(
                    "Target authorization did not complete."
                )
            )
        }
        switch decision {
        case .allow:
            break
        case .denied(let reason):
            return .failure(
                ToolEnvelope.failure(
                    kind: .rejected,
                    message: reason,
                    tool: tool,
                    retryable: false,
                    metadata: [SubagentFailureReason.envelopeKey: SubagentFailureReason.policyDenied.rawValue]
                )
            )
        case .userDenied(let reason):
            return .failure(ToolEnvelope.failure(
                kind: .userDenied,
                message: reason,
                tool: tool,
                retryable: false,
                metadata: [SubagentFailureReason.envelopeKey: SubagentFailureReason.approvalDeclined.rawValue]
            ))
        case .unavailable(let reason):
            return .failure(ToolEnvelope.failure(
                kind: .unavailable,
                message: reason,
                tool: tool,
                retryable: true
            ))
        }
        if interrupt?.isInterrupted == true || Task.isCancelled {
            return .failure(
                cancellationEnvelope(
                    "Target authorization did not complete."
                )
            )
        }

        // An interactive permission panel is an asynchronous authority
        // boundary. Kinds backed by mutable allow-lists/settings can re-read
        // those values here, still before admission.
        let revalidation = OwnedSubagentOperation {
            try await kind.revalidateAfterPermission(
                scope,
                approved: resolved
            )
        }
        let revalidated: ResolvedModel
        do {
            revalidated = try await revalidation.value(
                cancellationRequested: { interrupt?.isInterrupted == true }
            )
        } catch is CancellationError {
            return .failure(
                cancellationEnvelope(
                    "Post-authorization validation did not complete."
                )
            )
        } catch {
            return .failure(envelope(for: error, tool: tool))
        }
        if interrupt?.isInterrupted == true || Task.isCancelled {
            return .failure(
                cancellationEnvelope(
                    "Post-authorization validation did not complete."
                )
            )
        }

        return .ready(
            PreparedSubagentRun(
                kind: kind,
                tool: tool,
                scope: scope,
                resolved: revalidated
            )
        )
    }

    /// Execute a previously resolved/authorized run.
    static func runPrepared(
        _ prepared: PreparedSubagentRun,
        presentation suppliedPresentation: SubagentRunPresentation? = nil,
        admissionController: SubagentAdmission = .shared
    ) async -> String {
        let host = {
            await runPreparedHost(
                prepared,
                presentation: suppliedPresentation,
                admissionController: admissionController
            )
        }
        guard activeKindId == nil else { return await host() }
        let taskId = SubagentTaskRecorder.record(
            title: prepared.kind.feedTitle, scope: prepared.scope, model: prepared.resolved.name)
        let envelope = await ChatExecutionContext.$currentTaskId.withValue(taskId) { await host() }
        let interrupted = Task.isCancelled || suppliedPresentation?.interrupt.isInterrupted == true
        SubagentTaskRecorder.recordFinished(taskId, envelope: envelope, interrupted: interrupted)
        return envelope
    }

    private static func runPreparedHost(
        _ prepared: PreparedSubagentRun,
        presentation suppliedPresentation: SubagentRunPresentation?,
        admissionController: SubagentAdmission
    ) async -> String {
        if let active = activeKindId {
            return ToolEnvelope.failure(
                kind: .rejected,
                message:
                    "\(prepared.tool) cannot be called from inside a running subagent (\(active)). "
                    + "Finish the current subagent and return its result first.",
                tool: prepared.tool,
                retryable: false,
                metadata: ["recursion": true]
            )
        }

        let presentation =
            suppliedPresentation
            ?? SubagentRunPresentation(
                feed: SubagentFeed(
                    toolCallId: prepared.scope.toolCallId,
                    kindId: prepared.kind.capability.id,
                    title: prepared.kind.feedTitle,
                    agentId: prepared.scope.agentId,
                    parentSessionId: prepared.scope.sessionId
                ),
                interrupt: InterruptToken(),
                registerWithUI: true
            )
        let feed = presentation.feed
        let interrupt = presentation.interrupt

        if presentation.registerWithUI {
            SubagentFeedRegistry.shared.register(feed)
            SubagentInterruptCenter.shared.register(interrupt, for: prepared.scope.toolCallId)
        }
        defer {
            if presentation.registerWithUI {
                SubagentInterruptCenter.shared.unregister(prepared.scope.toolCallId)
                SubagentFeedRegistry.shared.unregister(toolCallId: prepared.scope.toolCallId)
            }
        }

        func failed(_ envelope: String) -> String {
            if presentation.finishFeed {
                feed.finish(success: false, summary: ToolEnvelope.failureMessage(envelope))
            }
            return envelope
        }

        /// Re-read the run's authority and Stop state. Checked before waiting
        /// for a slot and again once it is held: a launcher disablement,
        /// target edit, permission revocation, or pool change during the wait
        /// must not execute stale prepared authority. Returns the failure
        /// envelope, or nil to proceed.
        func refusalBeforeExecution() async -> String? {
            do {
                try await prepared.kind.validateExecutionAuthority(
                    prepared.scope,
                    resolved: prepared.resolved
                )
            } catch {
                return envelope(for: error, tool: prepared.tool)
            }
            guard interrupt.isInterrupted || Task.isCancelled else { return nil }
            return ToolEnvelope.failure(
                kind: interrupt.isInterrupted ? .userDenied : .executionError,
                message: interrupt.isInterrupted
                    ? "Run was stopped by the user before execution began."
                    : "Run was cancelled before execution began.",
                tool: prepared.tool,
                retryable: false,
                metadata: ["cancelled": true]
            )
        }

        if let refusal = await refusalBeforeExecution() { return failed(refusal) }

        // Process-wide admission: the TaskLocal guard above only covers one
        // task tree; parallel tool calls can reach here concurrently.
        let launcher = prepared.scope.agentId
        let capacity = await SpawnFanOutPolicy.effectiveMaxParallel(scope: prepared.scope)
        switch await admissionController.admit(
            launcher,
            capacity: capacity,
            onWait: { [feed] active in feed.emitPhase("waiting for a slot", detail: active) },
            cancellationRequested: { interrupt.isInterrupted }
        ) {
        case .admitted:
            break
        case .timedOut(let active):
            return failed(
                ToolEnvelope.failure(
                    kind: .unavailable,
                    message:
                        "\(prepared.tool) is waiting on \(active) that did not finish in time. "
                        + "Retry when the running subagent completes.",
                    tool: prepared.tool,
                    retryable: true,
                    metadata: ["admission": "timeout"]
                ))
        case .cancelled:
            return failed(
                ToolEnvelope.failure(
                    kind: .userDenied,
                    message: "Run stopped by the user while waiting for another subagent to finish.",
                    tool: prepared.tool,
                    retryable: false,
                    metadata: [SubagentFailureReason.envelopeKey: SubagentFailureReason.userStopped.rawValue]
                ))
        }

        if let refusal = await refusalBeforeExecution() {
            await admissionController.release(launcher)
            return failed(refusal)
        }

        let started = Date()
        do {
            // Run under the recursion guard. Bind the prepared child scope
            // explicitly: siblings have distinct tool-call ids even when one
            // visible parent call owns the feed.
            let result = try await withScope(prepared.scope, kindId: prepared.kind.capability.id) {
                try await prepared.kind.run(
                    prepared.scope,
                    prepared.resolved,
                    feed: feed,
                    interrupt: interrupt
                )
            }
            await admissionController.release(launcher)
            if presentation.finishFeed {
                feed.finish(success: true, summary: result.summary ?? "")
            }
            SubagentTelemetry.record(
                kindId: prepared.kind.capability.id,
                success: true,
                elapsed: Date().timeIntervalSince(started),
                usage: result.payload["usage"] as? [String: Any]
            )
            return ToolEnvelope.success(tool: prepared.tool, result: result.payload)
        } catch {
            await admissionController.release(launcher)
            SubagentTelemetry.record(
                kindId: prepared.kind.capability.id,
                success: false,
                elapsed: Date().timeIntervalSince(started)
            )
            guard error is CancellationError else {
                return failed(envelope(for: error, tool: prepared.tool))
            }
            return failed(
                ToolEnvelope.failure(
                    kind: interrupt.isInterrupted ? .userDenied : .executionError,
                    message:
                        interrupt.isInterrupted
                        ? "Run was stopped by the user."
                        : "Run was cancelled.",
                    tool: prepared.tool,
                    retryable: false,
                    metadata: ["cancelled": true]
                ))
        }
    }

    /// Publish the child's scope to everything its run calls.
    private static func withScope<Value: Sendable>(
        _ scope: SubagentScope,
        kindId: String,
        _ body: () async throws -> Value
    ) async rethrows -> Value {
        try await ChatExecutionContext.$currentSessionId.withValue(scope.sessionId) {
            try await ChatExecutionContext.$currentAgentId.withValue(scope.agentId) {
                try await ChatExecutionContext.$currentReasoningEffort.withValue(scope.reasoningEffort) {
                    try await ChatExecutionContext.$currentEnableThinking.withValue(scope.enableThinking) {
                        try await ChatExecutionContext.$currentToolCallId.withValue(scope.toolCallId) {
                            try await ChatExecutionContext.$workflowGrantedToolNames.withValue(
                                scope.workflowGrantedToolNames
                            ) {
                                try await SubagentSession.$activeKindId.withValue(kindId) {
                                    try await body()
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Map a thrown error to the canonical failure envelope. `SubagentError`
    /// carries its own kind/retryable; a provider or route failure takes
    /// `retryable` from `WorkflowFailure.routeFailure`, so a deterministic
    /// HTTP 4xx rejection is not offered to the model as worth retrying;
    /// anything else falls back to `ToolEnvelope.fromError`. Inside a
    /// workflow run the envelope also carries the error's classification
    /// (`cause_*`), which the step records in place of the envelope's
    /// generic kind.
    static func envelope(for error: Error, tool: String) -> String {
        if let se = error as? SubagentError { return se.envelope(tool: tool) }
        let envelope: String
        if let metadata = ChatRunOutcome.envelopeMetadata(for: error) {
            envelope = ToolEnvelope.failure(
                kind: .executionError, message: WorkflowFailure.message(error), tool: tool,
                retryable: WorkflowFailure.classify(error).retryable, metadata: metadata)
        } else if let route = WorkflowFailure.routeFailure(error) {
            envelope = ToolEnvelope.failure(
                kind: .executionError, message: WorkflowFailure.message(error), tool: tool,
                retryable: route.retryable)
        } else {
            envelope = ToolEnvelope.fromError(error, tool: tool)
        }
        guard ChatExecutionContext.currentWorkflowRunId != nil else { return envelope }
        return WorkflowFailure.attachingCause(of: error, to: envelope)
    }
}
