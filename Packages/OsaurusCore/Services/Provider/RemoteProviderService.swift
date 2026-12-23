// || thinkingConfig != nil
//  RemoteProviderService.swift
//  osaurus
//
//  Service for proxying requests to remote OpenAI-compatible API providers.
//

import CryptoKit
import Foundation
import os

/// Logger for the reasoning round-trip. Emitted at `.debug`, so it's quiet by
/// default; stream it with
/// `log stream --debug --predicate 'subsystem == "ai.osaurus" AND category == "reasoning"'`.
private let reasoningLogger = Logger(subsystem: "ai.osaurus", category: "reasoning")
private let wirePairingLogger = Logger(subsystem: "ai.osaurus", category: "wire-pairing")

/// Errors specific to remote provider operations
public enum RemoteProviderServiceError: LocalizedError {
    case invalidURL
    case notConnected
    case requestFailed(String)
    case requestFailedWithDiagnostics(String, ProviderReplayDiagnosticBundle)
    case invalidResponse
    case streamingError(String)
    case noModelsAvailable
    /// Provider replied 429 (or 503 with a retry hint). `retryAfter` is the
    /// parsed `Retry-After` header in seconds when present.
    case rateLimited(retryAfter: TimeInterval?, statusCode: Int)
    /// The request carries an input the provider's wire format cannot
    /// express (e.g. audio/video parts on an Anthropic/Gemini route).
    /// Rejecting loudly beats silently dropping the user's attachment.
    case unsupportedParameter(String)
    /// The configured base URL answered an MCP `initialize` handshake like an
    /// MCP server — the user pasted an MCP endpoint (e.g. runalyze.com/mcp)
    /// into the API provider form. Typed so the edit sheet can offer a
    /// redirect to Tools > Connections instead of a dead-end failure badge.
    case mcpEndpointDetected
    /// The provider was reconnected or disconnected (its URLSession torn
    /// down) while this request waited, e.g. on a privacy review. Typed so
    /// the person sees what happened instead of a bare CancellationError.
    case sessionReplaced
    /// A caller that needs the whole answer (`requireCompleteOutput`) got a
    /// reply the provider cut at the output budget (`finish_reason: length`).
    case outputTruncated(finishReason: String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return L("Invalid provider URL configuration")
        case .notConnected:
            return L("Provider is not connected")
        case .requestFailed(let message):
            return L("Request failed: \(ProviderDiagnosticRedactor.safe(message, maxLength: 500))")
        case .requestFailedWithDiagnostics(let message, let diagnostics):
            return L(
                "Request failed: \(ProviderDiagnosticRedactor.safe(message, maxLength: 500)). Redacted request evidence: \(diagnostics.summary)"
            )
        case .invalidResponse:
            return L("Invalid response from provider")
        case .streamingError(let message):
            // Redact here (not in the associated value) so upstream error
            // bodies surfaced mid-stream can't leak keys/tokens into the UI
            // or logs, while `isTransientStreamRetryable` still matches on
            // the raw sentinel text.
            return L("Streaming error: \(ProviderDiagnosticRedactor.safe(message, maxLength: 500))")
        case .noModelsAvailable:
            return L("No models available from provider")
        case .rateLimited(let retryAfter, let statusCode):
            let condition =
                statusCode == 503
                ? L("The provider is temporarily unavailable (HTTP 503).")
                : L("The provider rate-limited this request (HTTP \(statusCode)).")
            if let retryAfter, retryAfter > 0 {
                return condition + " " + L("Retry in about \(Int(retryAfter.rounded(.up)))s.")
            }
            return condition + " " + L("Retry shortly.")
        case .unsupportedParameter(let message):
            return L("\(message)")
        case .mcpEndpointDetected:
            return RemoteProviderMCPDetection.guidance()
        case .sessionReplaced:
            return L("The model provider reconnected while this message was waiting. Send it again.")
        case .outputTruncated:
            return L("The model stopped at its output limit before finishing the reply.")
        }
    }

    var isTransientStreamRetryable: Bool {
        guard case .streamingError(let message) = self else { return false }
        return message.contains("mid-argument")
            || message.contains("arguments were complete")
    }

    public var replayDiagnostics: ProviderReplayDiagnosticBundle? {
        guard case .requestFailedWithDiagnostics(_, let diagnostics) = self else { return nil }
        return diagnostics
    }

    func attachingReplayDiagnostics(_ diagnostics: ProviderReplayDiagnosticBundle) -> RemoteProviderServiceError {
        switch self {
        case .requestFailed(let message):
            return .requestFailedWithDiagnostics(
                ProviderDiagnosticRedactor.safe(message, maxLength: 500),
                diagnostics
            )
        case .invalidResponse:
            return .requestFailedWithDiagnostics("Invalid response from provider", diagnostics)
        case .requestFailedWithDiagnostics:
            return self
        case .invalidURL, .notConnected, .streamingError, .noModelsAvailable, .rateLimited,
            .unsupportedParameter, .mcpEndpointDetected, .sessionReplaced, .outputTruncated:
            return self
        }
    }

    /// Typed rate-limit mapping for an HTTP response: 429 always qualifies;
    /// 503 qualifies only when the server sent a `Retry-After` hint (a plain
    /// 503 stays a `requestFailed` so real outages read as failures, not
    /// throttles). Returns nil for every other status.
    static func rateLimited(from httpResponse: HTTPURLResponse) -> RemoteProviderServiceError? {
        let retryAfter = parseRetryAfterSeconds(
            httpResponse.value(forHTTPHeaderField: "Retry-After")
        )
        switch httpResponse.statusCode {
        case 429:
            return .rateLimited(retryAfter: retryAfter, statusCode: 429)
        case 503 where retryAfter != nil:
            return .rateLimited(retryAfter: retryAfter, statusCode: 503)
        default:
            return nil
        }
    }

    /// Parse a `Retry-After` header value: either delta-seconds ("120") or an
    /// HTTP-date. Returns nil when absent/unparseable or non-positive.
    static func parseRetryAfterSeconds(_ headerValue: String?) -> TimeInterval? {
        guard let raw = headerValue?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else {
            return nil
        }
        if let seconds = TimeInterval(raw) {
            return seconds > 0 ? seconds : nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let date = formatter.date(from: raw) {
            let delta = date.timeIntervalSinceNow
            return delta > 0 ? delta : nil
        }
        return nil
    }
}

/// Service that proxies requests to a remote OpenAI-compatible API provider
public actor RemoteProviderService: ToolCapableService, ResponsesGenerationService {

    public let provider: RemoteProvider
    private let cachedHeaders: [String: String]
    private let providerPrefix: String
    private var availableModels: [String]
    private var session: URLSession
    private var cachedOAuthTokens: RemoteProviderOAuthTokens?
    /// Stable provider-compatible UUIDv7 per Osaurus conversation. GPT-5.6's
    /// Responses Lite path uses this value consistently for `session-id`,
    /// `x-session-affinity`, and `prompt_cache_key`.
    private var codexResponsesLiteSessionIds: [String: String] = [:]
    private var codexResponsesLiteSessionOrder: [String] = []

    /// Session lifecycle guard closing the invalidate-vs-task-creation race.
    /// Calling `bytes(for:)`/`data(for:)` on a session that has already had
    /// `invalidateAndCancel()` called raises an uncatchable Obj-C
    /// `NSInvalidArgumentException` from
    /// `-[__NSURLSessionLocal taskForClassInfo:]`. Swift `try`/`catch` does
    /// not catch Obj-C exceptions, so the exception unwinds straight into
    /// `_objc_terminate` and `abort()`s the entire process (in production:
    /// whenever a provider is disabled/updated during active generation; in
    /// CI: whole xctest bundles die).
    ///
    /// The guard makes the two operations mutually exclusive rather than
    /// merely unlikely to collide:
    /// - Every session task-creation call is bracketed by
    ///   `beginSessionRequest()` / `endSessionRequest()`. `begin` atomically
    ///   refuses (returns false) once invalidation has been requested.
    /// - `invalidateSession()` atomically marks the session invalidated; if
    ///   requests are in flight it *defers* the actual
    ///   `invalidateAndCancel()` to the last `endSessionRequest()`, so the
    ///   session can never be invalidated under a concurrent `bytes(for:)`.
    ///
    /// Iterating an already-connected `AsyncBytes` stream after invalidation
    /// is safe — it throws a catchable `URLError.cancelled` — so only the
    /// task-creation windows need bracketing, and a deferred
    /// `invalidateAndCancel()` still tears down connected streams promptly.
    private struct SessionLifecycle {
        var invalidationRequested = false
        var inFlightRequests = 0
        /// The session to invalidate once `inFlightRequests` drains to zero.
        var deferredInvalidation: URLSession?
    }
    private nonisolated let sessionLifecycle = OSAllocatedUnfairLock<SessionLifecycle>(
        initialState: SessionLifecycle()
    )

    nonisolated public var id: String {
        "remote-\(provider.id.uuidString)"
    }

    /// Lock-backed sync read of the session-invalidated flag. Safe to call
    /// from any thread / actor / Task without awaiting the actor.
    nonisolated public var isSessionInvalidated: Bool {
        sessionLifecycle.withLock { $0.invalidationRequested }
    }

    /// Open a task-creation window on the session. Returns `false` when
    /// invalidation has been requested — the caller must throw
    /// `RemoteProviderServiceError.sessionReplaced` instead of touching the session. Every successful
    /// `begin` MUST be paired with exactly one `endSessionRequest()`.
    nonisolated func beginSessionRequest() -> Bool {
        sessionLifecycle.withLock { state in
            guard !state.invalidationRequested else { return false }
            state.inFlightRequests += 1
            return true
        }
    }

    /// Close a task-creation window. Runs a deferred `invalidateAndCancel()`
    /// if `invalidateSession()` was requested while this request was in
    /// flight and this was the last one out.
    nonisolated func endSessionRequest() {
        let deferred: URLSession? = sessionLifecycle.withLock { state in
            state.inFlightRequests -= 1
            guard state.invalidationRequested, state.inFlightRequests == 0,
                let session = state.deferredInvalidation
            else { return nil }
            state.deferredInvalidation = nil
            return session
        }
        deferred?.invalidateAndCancel()
    }

    public init(
        provider: RemoteProvider,
        models: [String],
        resolvedHeaders: [String: String],
        cachedOAuthTokens: RemoteProviderOAuthTokens? = nil,
        urlSession: URLSession? = nil
    ) {
        self.provider = provider
        self.cachedHeaders = resolvedHeaders
        self.cachedOAuthTokens = cachedOAuthTokens
        self.availableModels = models
        // Create a unique prefix for model names (lowercase, sanitized)
        self.providerPrefix = provider.name
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: "/", with: "-")

        let config = URLSessionConfiguration.default
        // Request timeout must be generous: thinking models can pause for minutes
        // between tokens. The app-level streamInactivityTimeout handles stall detection.
        // When the user opts into no-timeout mode, limits are lifted to the 24h hard
        // ceiling (see RemoteProvider.unboundedTimeout) so long-running turns are
        // never interrupted but a dead socket can't pin a task forever.
        if provider.disableTimeout {
            config.timeoutIntervalForRequest = RemoteProvider.unboundedTimeout
            config.timeoutIntervalForResource = RemoteProvider.unboundedTimeout
        } else {
            config.timeoutIntervalForRequest = max(provider.timeout, 300)
            config.timeoutIntervalForResource = max(provider.timeout * 2, 600)
        }
        self.session = urlSession ?? GlobalProxySettings.makeSession(base: config)
    }

    /// Minimum timeout for image generation models (5 minutes).
    private static let imageModelMinTimeout: TimeInterval = 300

    /// Returns `true` when the model name indicates an image-generation-capable model.
    fileprivate static func isImageCapableModel(_ modelName: String) -> Bool {
        GeminiImageModels.isImageModel(modelName)
    }

    /// Thin delegates over `RemoteReasoningPolicy`, which is the single source of
    /// truth for remote reasoning behavior. Kept on the service so existing call
    /// sites and pinned tests continue to work unchanged.
    static func allowsChatCompletionsReasoningObject(
        providerType: RemoteProviderType,
        host: String
    ) -> Bool {
        RemoteReasoningPolicy.resolve(providerType: providerType, host: host, model: "")
            .allowsReasoningObject
    }

    static func chatCompletionsReasoningEffort(
        providerType: RemoteProviderType,
        host: String,
        effort: String?
    ) -> String? {
        RemoteReasoningPolicy.acceptedEffort(providerType: providerType, host: host, effort: effort)
    }

    /// Whether the target provider requires `reasoning_content` to be echoed
    /// back on assistant messages in multi-round conversations (DeepSeek). See
    /// `RemoteReasoningPolicy.Outbound` for the full rationale.
    static func echoesReasoningContent(
        providerType: RemoteProviderType,
        host: String,
        model: String
    ) -> Bool {
        RemoteReasoningPolicy.resolve(providerType: providerType, host: host, model: model)
            .outbound == .echoField
    }

    static func dsv4RemoteEffort(
        host: String,
        model: String,
        effort: String?
    ) -> (effort: String?, thinking: ThinkingConfig?) {
        RemoteReasoningPolicy.dsv4Effort(host: host, model: model, effort: effort)
    }

    static func remoteChatReasoningControls(
        providerType: RemoteProviderType,
        host: String,
        model: String,
        effort: String?
    ) -> (effort: String?, thinking: ThinkingConfig?) {
        RemoteReasoningPolicy.resolve(providerType: providerType, host: host, model: model)
            .controls(effort: effort)
    }

    static func effectiveRequestProviderType(
        configuredProviderType: RemoteProviderType,
        request: RemoteChatRequest
    ) -> RemoteProviderType {
        guard configuredProviderType == .azureOpenAI else {
            return configuredProviderType
        }

        if request.reasoning_effort != nil || request.tools?.isEmpty == false {
            return .openResponses
        }

        return configuredProviderType
    }

    /// Inactivity timeout for streaming: if no bytes arrive within this interval,
    /// assume the provider has stalled and end the stream. Floor of 120s accommodates
    /// thinking models that pause between tokens during reasoning.
    private var streamInactivityTimeout: TimeInterval {
        provider.disableTimeout ? RemoteProvider.unboundedTimeout : max(provider.timeout, 120)
    }

    /// Invalidate the URLSession to release its strong delegate reference.
    /// Must be called before discarding this service instance to avoid leaking.
    ///
    /// Marks the session invalidated BEFORE any teardown so concurrent
    /// producers observe it (`isSessionInvalidated` / a refused
    /// `beginSessionRequest()`) and bail out with `.sessionReplaced`
    /// instead of calling `bytes(for:)` on an invalidated session and
    /// triggering the uncatchable Obj-C `NSException` abort. When a
    /// task-creation window is currently open, the actual
    /// `invalidateAndCancel()` is deferred to the closing
    /// `endSessionRequest()` — draining in-flight requests instead of
    /// invalidating under them. See the `SessionLifecycle` doc comment for
    /// the full hazard description.
    public func invalidateSession() {
        let currentSession = session
        let invalidateNow: Bool = sessionLifecycle.withLock { state in
            guard !state.invalidationRequested else { return false }
            state.invalidationRequested = true
            print(
                "[Osaurus] Remote Provider '\(self.provider.name)': session invalidated with \(state.inFlightRequests) request(s) in flight; requests that have not started will fail with sessionReplaced"
            )
            if state.inFlightRequests == 0 { return true }
            state.deferredInvalidation = currentSession
            return false
        }
        if invalidateNow {
            currentSession.invalidateAndCancel()
        }
    }

    /// `session.data(for:)` bracketed by the session-lifecycle guard, so a
    /// concurrent `invalidateSession()` can never run `invalidateAndCancel()`
    /// under the task-creation call (uncatchable Obj-C exception — see
    /// `SessionLifecycle`).
    private func trackedData(for request: URLRequest) async throws -> (Data, URLResponse) {
        guard beginSessionRequest() else { throw RemoteProviderServiceError.sessionReplaced }
        defer { endSessionRequest() }
        return try await session.data(for: request)
    }

    /// Update available models (called when connection refreshes)
    public func updateModels(_ models: [String]) {
        self.availableModels = models
    }

    func codexMessagesForCurrentCapabilities(
        _ messages: [ChatMessage],
        modelId: String
    ) -> [ChatMessage] {
        guard
            let metadata = OpenAICodexOAuthService.modelMetadata(forSlug: modelId),
            !metadata.supportsImageInput
        else { return messages }
        return Self.messagesFlatteningRejectedImageInput(
            messages,
            routeName: "ChatGPT OAuth catalog"
        )
    }

    /// Get the prefixed model names for this provider
    public func getPrefixedModels() -> [String] {
        availableModels.map { "\(providerPrefix)/\($0)" }
    }

    /// Get the raw model names without prefix
    public func getRawModels() -> [String] {
        availableModels
    }

    // MARK: - ModelService Protocol

    nonisolated public func isAvailable() -> Bool {
        return provider.enabled
    }

    nonisolated public func handles(requestedModel: String?) -> Bool {
        guard let model = requestedModel?.trimmingCharacters(in: .whitespacesAndNewlines),
            !model.isEmpty
        else {
            return false
        }

        // Spawn-only ids carry the immutable provider UUID. This is the exact
        // route when two connected providers have identical display names and
        // model slugs; ordinary chat ids keep using the name prefix below.
        if let spawn = SpawnRemoteModelIdentity.parse(model) {
            return spawn.providerId == provider.id
        }

        // Check if model starts with our provider prefix
        let prefix = provider.name
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: "/", with: "-")

        return model.lowercased().hasPrefix(prefix + "/")
    }

    /// Extract the actual upstream model slug without the chat-picker or
    /// spawn-only route prefix. Internal so routing tests can prove the exact
    /// provider id is not leaked onto the wire.
    func extractModelName(_ requestedModel: String?) -> String? {
        guard let model = requestedModel?.trimmingCharacters(in: .whitespacesAndNewlines),
            !model.isEmpty
        else {
            return nil
        }

        if let spawn = SpawnRemoteModelIdentity.parse(model) {
            return spawn.providerId == provider.id ? spawn.modelId : nil
        }

        // Remove provider prefix if present
        if model.lowercased().hasPrefix(providerPrefix + "/") {
            let startIndex = model.index(model.startIndex, offsetBy: providerPrefix.count + 1)
            return String(model[startIndex...])
        }

        return model
    }

    /// Privacy Filter preflight shared by every cloud-bound entrypoint
    /// (`generateOneShot`, `streamDeltas`, `respondWithTools`,
    /// `streamWithTools`). Wraps the pipeline call so the four call
    /// sites stay one-liners and the cancel translation lives in one
    /// place. Returns the (possibly scrubbed) messages plus the
    /// redaction map needed for inbound unscrubbing — `nil` when the
    /// filter is disabled, the engine is unloaded, or the provider
    /// override is off (all handled in `applyOutbound`).
    ///
    /// `PrivacyFilterPipelineError.reviewCanceled` is rethrown as
    /// `CancellationError` so the chat layer can apply uniform
    /// cancel UX (remove turns, restore draft) without caring whether
    /// the cancel came from the review sheet or from `Task.cancel()`.
    private func applyPrivacyOutbound(
        messages: [ChatMessage],
        parameters: GenerationParameters
    ) async throws -> (messages: [ChatMessage], map: RedactionMap?) {
        do {
            let scrubbed = try await PrivacyFilterPipeline.applyOutboundDetailed(
                messages: messages,
                sessionId: parameters.sessionId,
                providerId: provider.id,
                requestSource: parameters.requestSource,
                reviewMode: parameters.privacyReviewMode
            )
            // Every remote request funnels through here, so this is the one
            // place attached images get sized for the wire (oversized Retina
            // captures → relay/provider 413, mislabeled containers → 400).
            // The local model path never enters this service and keeps
            // full-resolution input.
            //
            // Tell the Insights wire probe (when one is attached) whether
            // the filter ran and how many distinct items it redacted, so
            // the activity row can say "privacy filter: N redacted" next
            // to the bytes that left the Mac.
            if let probe = WireTransportProbe.current {
                if scrubbed.filterApplied, let map = scrubbed.map {
                    let redacted = await map.snapshot().count
                    probe.recordPrivacyFilter(applied: true, redactedCount: redacted)
                } else {
                    probe.recordPrivacyFilter(applied: false, redactedCount: 0)
                }
            }
            return (RemoteImagePayloadPolicy.prepared(scrubbed.messages), scrubbed.map)
        } catch PrivacyFilterPipelineError.reviewCanceled {
            throw CancellationError()
        }
    }

    /// Drain a delta stream into a single visible-text string, dropping the
    /// `\u{FFFE}` hint sentinels (billing/reasoning/tool/prefill/stats) that the
    /// streaming path interleaves with model text. The one-shot entrypoint uses
    /// this for the streaming-only Osaurus agent + router providers so sentinels
    /// never leak into the returned text (e.g. the distill JSON). A single
    /// `StreamingToolHint.isSentinel` check covers every variant — they share
    /// the sentinel prefix.
    static func collectVisibleText(
        from stream: AsyncThrowingStream<String, Error>
    ) async throws -> String {
        var result = ""
        for try await chunk in stream {
            if let stats = StreamingStatsHint.decode(chunk) {
                WireTransportProbe.current?.recordCompletion(
                    finishReason: stats.stopReason, outputTokens: stats.tokenCount)
                continue
            }
            if StreamingToolHint.isSentinel(chunk) { continue }
            result += chunk
        }
        return result
    }

    /// Providers whose backend only serves streaming responses, so one-shot
    /// requests must stream and collect the visible text:
    /// the ChatGPT/Codex sign-in backend rejects `stream:false` outright with
    ///   HTTP 400 `{"detail":"Stream must be set to true"}`.
    static func oneShotRequiresStreaming(
        providerType: RemoteProviderType,
        authType: RemoteProviderAuthType
    ) -> Bool {
        switch providerType {
        case .openAICodex:
            return true
        default:
            return authType == .openAICodexOAuth
        }
    }

    func generateOneShot(
        messages: [ChatMessage],
        parameters: GenerationParameters,
        requestedModel: String?
    ) async throws -> String {
        if parameters.responseSchema != nil,
            case .unsupported(let reason) = StructuredOutputCapability.support(
                for: requestedModel ?? "", providerType: provider.providerType,
                foundationAvailable: false)
        {
            throw StructuredOutputError.unsupportedModel(model: requestedModel ?? provider.name, reason: reason)
        }
        if Self.oneShotRequiresStreaming(
            providerType: provider.providerType,
            authType: provider.authType
        ) {
            let stream = try await streamDeltas(
                messages: messages,
                parameters: parameters,
                requestedModel: requestedModel,
                stopSequences: []
            )
            return try await Self.collectVisibleText(from: stream)
        }

        guard let modelName = extractModelName(requestedModel) else {
            throw RemoteProviderServiceError.noModelsAvailable
        }

        // Privacy Filter preflight — see `applyPrivacyOutbound` for
        // the no-op / cancel semantics. Map is nil when filtering
        // didn't run; downstream paths short-circuit cheaply on nil.
        let (scrubbedMessages, redactionMap) = try await applyPrivacyOutbound(
            messages: messages,
            parameters: parameters
        )

        let request = buildChatRequest(
            messages: scrubbedMessages,
            parameters: parameters,
            model: modelName,
            stream: false,
            tools: nil,
            toolChoice: nil
        )

        try await refreshCodexOAuthIfNeeded()
        try await refreshXAIOAuthIfNeeded()
        let (data, response) = try await trackedData(for: try await buildURLRequest(for: request))
        WireTransportProbe.current?.replaceResponseBody(data)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw RemoteProviderServiceError.invalidResponse
        }

        if httpResponse.statusCode >= 400 {
            if let rateLimited = RemoteProviderServiceError.rateLimited(from: httpResponse) { throw rateLimited }
            let errorMessage =
                String(data: data, encoding: .utf8) ?? "Unknown error"
            throw RemoteProviderServiceError.requestFailed("HTTP \(httpResponse.statusCode): \(errorMessage)")
        }
        WireTransportProbe.current?.recordCompletion(
            finishReason: Self.oneShotFinishReason(data), outputTokens: Self.oneShotOutputTokens(data))

        let responseProviderType = Self.effectiveRequestProviderType(
            configuredProviderType: provider.providerType,
            request: request
        )
        let (content, _) = try Self.parseResponse(data, providerType: responseProviderType)
        try Self.validateCompleteOutput(data, required: parameters.requireCompleteOutput)
        let (unscrubbedContent, _) = await PrivacyFilterPipeline.unscrubInbound(
            content: content,
            toolCalls: nil,
            map: redactionMap
        )
        return unscrubbedContent ?? ""
    }

    /// `finish_reason` of a non-streamed chat-completions reply (Anthropic's
    /// `stop_reason` for completeness); nil when the body has neither.
    static func oneShotFinishReason(_ data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let choices = root["choices"] as? [[String: Any]],
            let reason = choices.first?["finish_reason"] as? String
        {
            return reason
        }
        if let reason = root["stop_reason"] as? String { return reason }
        if let candidates = root["candidates"] as? [[String: Any]],
            let reason = candidates.first?["finishReason"] as? String
        {
            return reason
        }
        // Responses can contain visible text while still being explicitly incomplete.
        if root["status"] as? String == "incomplete" { return "incomplete" }
        return nil
    }

    /// Provider-reported completion tokens of a non-streamed reply, reasoning
    /// included: OpenAI `usage.completion_tokens`, Anthropic / Responses
    /// `usage.output_tokens`, Gemini candidates plus thoughts.
    static func oneShotOutputTokens(_ data: Data) -> Int? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let usage = root["usage"] as? [String: Any] {
            if let tokens = usage["completion_tokens"] as? Int { return tokens }
            if let tokens = usage["output_tokens"] as? Int { return tokens }
        }
        if let metadata = root["usageMetadata"] as? [String: Any],
            let candidates = metadata["candidatesTokenCount"] as? Int
        {
            return candidates + (metadata["thoughtsTokenCount"] as? Int ?? 0)
        }
        return nil
    }

    static func validateCompleteOutput(_ data: Data, required: Bool) throws {
        guard required, let reason = oneShotFinishReason(data), isIncompleteFinishReason(reason) else { return }
        throw RemoteProviderServiceError.outputTruncated(finishReason: reason)
    }

    private static func isIncompleteFinishReason(_ reason: String) -> Bool {
        ["length", "max_tokens", "incomplete"].contains(reason.lowercased())
    }

    func streamDeltas(
        messages: [ChatMessage],
        parameters: GenerationParameters,
        requestedModel: String?,
        stopSequences: [String]
    ) async throws -> AsyncThrowingStream<String, Error> {
        guard let modelName = extractModelName(requestedModel) else {
            throw RemoteProviderServiceError.noModelsAvailable
        }

        // Privacy Filter preflight — outbound scrub, capture map for
        // the streaming unscrubber wrap below.
        let (scrubbedMessages, redactionMap) = try await applyPrivacyOutbound(
            messages: messages,
            parameters: parameters
        )

        // Gemini image models don't support streamGenerateContent; fall back to generateContent.
        if provider.providerType == .gemini && Self.isImageCapableModel(modelName) {
            let inner = try await geminiImageGenerateContent(
                messages: scrubbedMessages,
                parameters: parameters,
                model: modelName,
                stopSequences: stopSequences,
                tools: nil,
                toolChoice: nil
            )
            return PrivacyFilterPipeline.wrapInboundStream(inner, map: redactionMap)
        }

        let inner: AsyncThrowingStream<String, Error>
        do {
            inner = try await _streamRemote(
                modelName: modelName,
                messages: scrubbedMessages,
                parameters: parameters,
                stopSequences: stopSequences,
                tools: nil,
                toolChoice: nil
            )
        }
        return PrivacyFilterPipeline.wrapInboundStream(inner, map: redactionMap)
    }

    /// Canonical remote entry. Native Responses remains native through the
    /// authenticated SSE parser; other configured protocols use their named
    /// compatibility adapter, never an automatic replay after output.
    func streamResponses(
        messages: [ChatMessage], parameters: GenerationParameters,
        stopSequences: [String], tools: [Tool], toolChoice: ToolChoiceOption?, requestedModel: String?
    ) async throws -> AsyncThrowingStream<ResponsesGenerationEvent, Error> {
        guard let modelName = extractModelName(requestedModel) else { throw RemoteProviderServiceError.noModelsAvailable }
        let responsesNative = provider.providerType == .openResponses || provider.providerType == .openAICodex
        let native = responsesNative || provider.providerType == .anthropic
        if !responsesNative { try RemoteResponsesCapabilityFallback.validatePortableOptions(parameters.responsesProviderOptions, providerType: provider.providerType) }
        let (prepared, map) = try await applyPrivacyOutbound(messages: messages, parameters: parameters)
        if !native, provider.providerType == .gemini, Self.isImageCapableModel(modelName) {
            let legacy = try await geminiImageGenerateContent(messages: prepared, parameters: parameters,
                model: modelName, stopSequences: stopSequences, tools: tools.isEmpty ? nil : tools, toolChoice: toolChoice)
            return ResponsesGenerationStream.compatibility(PrivacyFilterPipeline.wrapInboundStream(legacy, map: map))
        }
        let pair = AsyncThrowingStream<ResponsesGenerationEvent, Error>.makeStream()
        let nativeStream: (any RemoteNativeStreamConsumer)?
        if responsesNative { nativeStream = RemoteResponsesNativeStream { pair.continuation.yield($0) } }
        else if provider.providerType == .anthropic { nativeStream = RemoteAnthropicNativeStream { pair.continuation.yield($0) } }
        else { nativeStream = nil }
        let legacy: AsyncThrowingStream<String, Error>
        do {
            legacy = try await _streamRemote(modelName: modelName, messages: prepared, parameters: parameters,
                stopSequences: stopSequences, tools: tools.isEmpty ? nil : tools, toolChoice: toolChoice,
                nativeResponses: nativeStream)
        }
        let task = Task {
            do {
                // Native parser emits directly. In an explicit compatibility
                // route the older provider boundary is decoded once here.
                let compatible = ResponsesGenerationStream.compatibility(legacy)
                for try await event in compatible {
                    try Task.checkCancellation()
                    if nativeStream?.observed != true { pair.continuation.yield(event) }
                }
                if let nativeStream, nativeStream.observed {
                    guard nativeStream.completed else { throw ResponsesGenerationResult.CollectionError.missingCompletion }
                    pair.continuation.yield(.compatibilityStreamClosed)
                }
                pair.continuation.finish()
            } catch { pair.continuation.finish(throwing: error) }
        }
        pair.continuation.onTermination = { _ in task.cancel() }
        return RemoteResponsesPrivacyStream.wrap(pair.stream, map: map)
    }

    // MARK: - ToolCapableService Protocol

    func respondWithTools(
        messages: [ChatMessage],
        parameters: GenerationParameters,
        stopSequences: [String],
        tools: [Tool],
        toolChoice: ToolChoiceOption?,
        requestedModel: String?
    ) async throws -> String {

        guard let modelName = extractModelName(requestedModel) else {
            throw RemoteProviderServiceError.noModelsAvailable
        }

        // Privacy Filter preflight (tool-capable one-shot).
        let (scrubbedMessages, redactionMap) = try await applyPrivacyOutbound(
            messages: messages,
            parameters: parameters
        )

        var request = buildChatRequest(
            messages: scrubbedMessages,
            parameters: parameters,
            model: modelName,
            stream: false,
            tools: tools.isEmpty ? nil : tools,
            toolChoice: toolChoice
        )

        if !stopSequences.isEmpty {
            request.stop = stopSequences
        }

        try await refreshCodexOAuthIfNeeded()
        try await refreshXAIOAuthIfNeeded()
        let (data, response) = try await trackedData(for: try await buildURLRequest(for: request))
        WireTransportProbe.current?.replaceResponseBody(data)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw RemoteProviderServiceError.invalidResponse
        }

        if httpResponse.statusCode >= 400 {
            if let rateLimited = RemoteProviderServiceError.rateLimited(from: httpResponse) { throw rateLimited }
            let errorMessage =
                String(data: data, encoding: .utf8) ?? "Unknown error"
            throw RemoteProviderServiceError.requestFailed("HTTP \(httpResponse.statusCode): \(errorMessage)")
        }

        let responseProviderType = Self.effectiveRequestProviderType(
            configuredProviderType: provider.providerType,
            request: request
        )
        let (content, toolCalls) = try Self.parseResponse(data, providerType: responseProviderType)
        let (unscrubbedContent, unscrubbedToolCalls) = await PrivacyFilterPipeline.unscrubInbound(
            content: content,
            toolCalls: toolCalls,
            map: redactionMap
        )

        // Check for tool calls — dispatch the whole (possibly parallel) batch.
        if let toolCalls = unscrubbedToolCalls, !toolCalls.isEmpty {
            let invocations = toolCalls.map { call in
                ServiceToolInvocation(
                    toolName: call.function.name,
                    jsonArguments: call.function.arguments,
                    toolCallId: call.id,
                    geminiThoughtSignature: call.geminiThoughtSignature
                )
            }
            throw Self.toolInvocationFinishError(invocations)
        }

        return unscrubbedContent ?? ""
    }

    func streamWithTools(
        messages: [ChatMessage],
        parameters: GenerationParameters,
        stopSequences: [String],
        tools: [Tool],
        toolChoice: ToolChoiceOption?,
        requestedModel: String?
    ) async throws -> AsyncThrowingStream<String, Error> {

        guard let modelName = extractModelName(requestedModel) else {
            throw RemoteProviderServiceError.noModelsAvailable
        }

        // Privacy Filter preflight (tool-capable streaming).
        let (scrubbedMessages, redactionMap) = try await applyPrivacyOutbound(
            messages: messages,
            parameters: parameters
        )

        // Gemini image models don't support streamGenerateContent; fall back to generateContent.
        if provider.providerType == .gemini && Self.isImageCapableModel(modelName) {
            let inner = try await geminiImageGenerateContent(
                messages: scrubbedMessages,
                parameters: parameters,
                model: modelName,
                stopSequences: stopSequences,
                tools: tools.isEmpty ? nil : tools,
                toolChoice: toolChoice
            )
            return PrivacyFilterPipeline.wrapInboundStream(inner, map: redactionMap)
        }

        let inner: AsyncThrowingStream<String, Error>
        do {
            inner = try await _streamRemote(
                modelName: modelName,
                messages: scrubbedMessages,
                parameters: parameters,
                stopSequences: stopSequences,
                tools: tools.isEmpty ? nil : tools,
                toolChoice: toolChoice
            )
        }
        return PrivacyFilterPipeline.wrapInboundStream(inner, map: redactionMap)
    }

    // MARK: - Private Helpers

    typealias SSELineParser = OpenAICompatibleStreamFramer.SSELineParser

    @inline(__always)
    static func processSSELine(_ line: Data, into eventData: inout String) {
        OpenAICompatibleStreamFramer.processLine(line, into: &eventData)
    }

    @inline(__always)
    static func processSSELine(_ line: Data, providerType: RemoteProviderType, into eventData: inout String) {
        OpenAICompatibleStreamFramer.processLine(
            line,
            options: openAICompatibleFramingOptions(for: providerType),
            into: &eventData
        )
    }

    private static func openAICompatibleFramingOptions(
        for providerType: RemoteProviderType
    ) -> OpenAICompatibleStreamFramer.Options {
        .strict
    }

    /// Wraps `URLSession.AsyncBytes` in an `AsyncThrowingStream<Data, Error>`
    /// that batches per-byte arrivals into chunks at line boundaries (or 4 KB).
    /// The producer task pumps the upstream iterator without ever being
    /// cancelled per-byte — only when the consumer terminates the returned
    /// stream — which avoids the iterator-corruption mode where racing
    /// `iterator.next()` against a sleep would leave the underlying URLSession
    /// task in a half-cancelled state and silently truncate the stream.
    /// Idempotent connect-phase retry. Wraps `URLSession.bytes(for:)` so
    /// transient TCP / DNS / TLS failures and 5xx-without-body upstream
    /// hiccups don't surface as fatal errors before the consumer has
    /// seen any bytes. Once the response head arrives (or we've tried
    /// `maxAttempts` times) we hand the result back to the caller and
    /// retry never happens again — by design, mid-stream errors are not
    /// retried because the consumer has already begun seeing tokens.
    ///
    /// Backoff: 200ms, 800ms (exponential, capped). Total wall time at
    /// `maxAttempts = 3` is therefore ≤ ~1s of added latency on success.
    ///
    /// `isCancelled` is consulted after every backoff sleep AND before
    /// each `bytes(for:)` retry. The owning `RemoteProviderService` passes
    /// a closure backed by `isSessionInvalidated`; if `invalidateSession()`
    /// fires while we are sleeping in the retry window, the next
    /// `bytes(for:)` call would raise an uncatchable Obj-C `NSException`
    /// from `-[__NSURLSessionLocal taskForClassInfo:]` and `abort()` the
    /// xctest process. See the long doc comment on
    /// `RemoteProviderService.sessionInvalidatedFlag` for the full
    /// hazard. The default (`{ false }`) preserves the previous behaviour
    /// for any caller that owns its session lifetime explicitly and does
    /// not invalidate concurrently.
    static func connectWithRetry(
        session: URLSession,
        urlRequest: URLRequest,
        maxAttempts: Int = 3,
        isCancelled: @Sendable () -> Bool = { false }
    ) async throws -> (URLSession.AsyncBytes, URLResponse) {
        var lastError: Error?
        for attempt in 0 ..< maxAttempts {
            if attempt > 0 {
                let delayMs: UInt64 = attempt == 1 ? 200_000_000 : 800_000_000
                try? await Task.sleep(nanoseconds: delayMs)
                if Task.isCancelled || isCancelled() {
                    throw lastError ?? CancellationError()
                }
            }
            if Task.isCancelled || isCancelled() {
                throw lastError ?? CancellationError()
            }
            do {
                return try await session.bytes(for: urlRequest)
            } catch {
                if Task.isCancelled || isCancelled() { throw error }
                lastError = error
                // Only retry on classic transient categories. Auth /
                // bad-request type errors are not retried.
                guard Self.isRetryableConnectError(error) else { throw error }
            }
        }
        throw lastError ?? RemoteProviderServiceError.invalidResponse
    }

    /// Heuristic: classify a URLError as a connect-phase transient. We
    /// retry the connection on these and treat everything else as
    /// terminal. Errors on auth / DNS-permanent / cancelled fall through
    /// to the caller untouched.
    private static func isRetryableConnectError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut, .cannotFindHost, .cannotConnectToHost,
            .networkConnectionLost, .dnsLookupFailed, .notConnectedToInternet,
            .secureConnectionFailed, .serverCertificateUntrusted,
            .resourceUnavailable:
            return true
        default:
            return false
        }
    }

    /// Bridges `URLSession.AsyncBytes` into line/4KB-batched `Data` chunks,
    /// with an optional built-in inactivity watchdog.
    ///
    /// The watchdog is ONE long-lived task per stream that sleeps until a
    /// deadline and re-arms whenever a chunk is delivered — replacing the
    /// previous per-chunk `ThrowingTaskGroup` race, which spawned and
    /// cancelled two child tasks for every chunk on the streaming hot path.
    /// On inactivity it finishes the stream cleanly (the consumer sees `nil`,
    /// exactly the old timeout contract) and cancels the pump so the byte
    /// iteration stops.
    static func makeChunkStream(
        from bytes: URLSession.AsyncBytes,
        inactivityTimeout: TimeInterval? = nil
    ) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream<Data, Error> { continuation in
            let lastActivity = OSAllocatedUnfairLock<ContinuousClock.Instant>(
                initialState: ContinuousClock.now
            )
            let pumpTask = Task {
                // Accumulate into a plain byte array (cheaper per-byte append
                // than `Data`) and materialize one `Data` per flushed chunk.
                var buffer = [UInt8]()
                buffer.reserveCapacity(4096)
                do {
                    for try await byte in bytes {
                        buffer.append(byte)
                        // Flush at line boundaries (LF) or when the buffer fills,
                        // so consumers see chunks promptly without per-byte awakens.
                        if byte == 0x0A || buffer.count >= 4096 {
                            // Cancellation check only at flush boundaries: the
                            // per-byte check was pure hot-path overhead, and a
                            // cancelled stream's socket is torn down via
                            // `LiveURLSessionTaskBox` anyway, which ends this
                            // byte iteration promptly.
                            if Task.isCancelled { break }
                            lastActivity.withLock { $0 = ContinuousClock.now }
                            continuation.yield(Data(buffer))
                            buffer.removeAll(keepingCapacity: true)
                        }
                    }
                    if !buffer.isEmpty { continuation.yield(Data(buffer)) }
                    continuation.finish()
                } catch {
                    if !buffer.isEmpty { continuation.yield(Data(buffer)) }
                    continuation.finish(throwing: error)
                }
            }
            let watchdogTask: Task<Void, Never>? = inactivityTimeout.map { timeoutSeconds in
                let timeout = Duration.seconds(timeoutSeconds)
                return Task {
                    let clock = ContinuousClock()
                    while !Task.isCancelled {
                        let deadline = lastActivity.withLock { $0 }.advanced(by: timeout)
                        if ContinuousClock.now >= deadline {
                            // No bytes within the window: end the stream the
                            // same way natural EOF does and stop the pump.
                            continuation.finish()
                            pumpTask.cancel()
                            return
                        }
                        // Sleep to the current deadline; if a chunk arrives
                        // meanwhile the next loop pass re-arms to the newer one.
                        try? await clock.sleep(until: deadline)
                    }
                }
            }
            continuation.onTermination = { _ in
                pumpTask.cancel()
                watchdogTask?.cancel()
            }
        }
    }

    /// Mutable holder for an `AsyncThrowingStream<Data, Error>` iterator so it
    /// can be passed into escaping closures (which cannot capture `inout`
    /// parameters directly). Safe because the consumer is single-threaded.
    final class ChunkIteratorRef: @unchecked Sendable {
        private var iterator: AsyncThrowingStream<Data, Error>.AsyncIterator
        init(_ iterator: AsyncThrowingStream<Data, Error>.AsyncIterator) {
            self.iterator = iterator
        }
        func next() async throws -> Data? { try await iterator.next() }
    }

    /// Thread-safe one-shot holder for the live `URLSessionTask` backing a
    /// streaming response. The stream's `onTermination` (which fires on user
    /// stop, window close, or any consumer teardown — possibly off the producer
    /// thread) cancels the task directly so the socket closes *immediately*,
    /// rather than waiting for the cooperative chunk-stream → pump-task unwind.
    /// Prompt socket close is what lets the server cancel its generation.
    final class LiveURLSessionTaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionTask?
        private var cancellationRequested = false

        func store(_ task: URLSessionTask?) {
            lock.lock()
            if cancellationRequested {
                lock.unlock()
                // Termination can beat URLSession task creation. Preserve that
                // cancellation across the race instead of publishing a live
                // socket after the consumer has already gone away.
                task?.cancel()
                return
            }
            self.task = task
            lock.unlock()
        }

        func cancel() {
            lock.lock()
            cancellationRequested = true
            let t = task
            task = nil
            lock.unlock()
            t?.cancel()
        }
    }

    /// Try to decode `jsonData` as a server-side error payload. Some providers
    /// stream a structured error event rather than closing the connection with
    /// a non-2xx HTTP status — without this check the parse failure was
    /// silently logged and the stream appeared to "end" with no diagnosis.
    static func tryDecodeStreamError(
        _ jsonData: Data,
        providerType: RemoteProviderType,
        decoder: JSONDecoder = JSONDecoder()
    ) -> String? {

        // Generic OpenAI-compatible error envelope: {"error":{"message":"..."}}
        if let openAIError = try? decoder.decode(OpenAIError.self, from: jsonData) {
            return openAIError.error.message
        }
        switch providerType {
        case .anthropic:
            // Anthropic mid-stream error: {"type":"error","error":{"type":"...","message":"..."}}
            if let anthropicError = try? decoder.decode(AnthropicStreamErrorEvent.self, from: jsonData) {
                return anthropicError.error.message
            }
        case .gemini:
            // Gemini error: {"error":{"code":...,"message":"...","status":"..."}}
            if let geminiError = try? decoder.decode(GeminiErrorResponse.self, from: jsonData) {
                return geminiError.error.message
            }
        default:
            break
        }
        return nil
    }

    private static func sortedKeys(_ object: [String: Any]) -> String {
        "[" + object.keys.sorted().joined(separator: ",") + "]"
    }

    // MARK: - Streaming Pipeline Shared Helpers

    /// Mutable state carried across SSE events for one provider stream.
    /// Bundling the accumulators here keeps the per-provider event handlers'
    /// signatures tractable and lets `_streamRemote` share a single dispatch
    /// loop between `streamDeltas` (no tools) and `streamWithTools` (tools).
    struct StreamingState {
        typealias ToolSlot = (id: String?, name: String?, args: String, thoughtSignature: String?)

        var accumulatedToolCalls: [Int: ToolSlot] = [:]
        var nextFallbackToolCallIndex: Int = 0
        var toolCallIdToIndex: [String: Int] = [:]
        /// Last slot we resolved for a tool-call delta. When a continuation
        /// chunk arrives with no `index` and no `id` (some OpenAI-compatible
        /// providers only send `index` on the first chunk), prefer appending
        /// to this slot rather than allocating a new one — matches the
        /// original `?? 0` behaviour for single-call streams while still
        /// keeping parallel calls (with explicit indices) separate.
        var lastTouchedToolSlot: Int?
        var lastFinishReason: String?
        /// Internal one-shot contract; independent of optional provider usage frames.
        var requireCompleteOutput = false

        /// Set once a reasoning item with non-empty `encrypted_content` has
        /// been yielded from the streaming `output_item.done` path, so the
        /// `response.completed` fallback doesn't re-emit the same blob.
        var didCaptureReasoning: Bool = false
        /// Canonical item JSON already emitted through
        /// `StreamingResponsesOutputItemHint`, used to dedupe the
        /// `response.completed` fallback against `output_item.done`.
        var capturedResponsesOutputItemFingerprints: Set<String> = []
        var capturedResponsesOutputItemIDs: Set<String> = []

        /// Yielded text content. Only used when `trackContent` is `true`
        /// (streamWithTools, for the inline tool-call detection fallback).
        var accumulatedContent: String = ""
        var yieldedTextCount: Int = 0
        var yieldedTextBytes: Int = 0
        var yieldedReasoningCount: Int = 0
        /// Responses safety refusal text is accumulated on its dedicated rail
        /// and surfaced as an actionable terminal error, never as a silent
        /// empty completion or ordinary assistant answer.
        var accumulatedRefusal: String = ""

        /// Non-nil only for providers that inline reasoning as `<think>` in the
        /// content rail (MiniMax). When set, content deltas are split so the
        /// think block lands on the reasoning channel instead of leaking.
        var thinkSplitter: InlineThinkSplitter?

        /// Provider-reported token usage from the streaming `usage` chunk
        /// (OpenAI `stream_options.include_usage`). Captured as it streams and
        /// surfaced once at the finish boundary (`dispatchFinal`) as a
        /// `StreamingStatsHint`, so remote runs report real completion-token
        /// counts the same way local vmlx runs do (the chat tok/s display still
        /// comes from the rolling observer, never this). `nil` until a usage
        /// object arrives, so providers that don't send one emit no hint.
        var providerUsage: Usage?
        var providerCachedInputTokens: Int?

        let stopSequences: [String]
        let trackContent: Bool

        /// One decoder reused for every SSE event in this stream. `JSONDecoder`
        /// construction is per-event overhead on the hot path (multiple
        /// speculative decodes per event across the error/summary/chunk
        /// envelopes); the state is owned by a single producer task, so
        /// reuse is safe.
        let decoder = JSONDecoder()

        /// Append yielded text to `accumulatedContent` if the caller cares
        /// about the inline-tool-detection fallback.
        @inline(__always)
        mutating func recordYield(_ text: String) {
            guard !text.isEmpty else { return }
            yieldedTextCount += 1
            yieldedTextBytes += text.utf8.count
            if trackContent { accumulatedContent += text }
        }

        /// Record the latest non-nil provider `usage`. OpenAI sends `usage:null`
        /// on every chunk except the dedicated final one, so this no-ops until
        /// the real totals arrive; if a provider sends cumulative usage on each
        /// chunk, the last (complete) value wins. Never emits a hint itself —
        /// that happens once at `dispatchFinal`.
        @inline(__always)
        mutating func captureProviderUsage(_ usage: Usage?) {
            guard let usage else { return }
            providerUsage = usage
            // Chat Completions prompt-cache split (OpenAI, Azure, OpenRouter,
            // xAI). Only adopt a real value: a usage chunk without details
            // must not erase a count captured by a provider-specific path.
            if let cached = usage.cachedPromptTokens {
                providerCachedInputTokens = cached
            }
        }
    }

    /// Outcome of processing one parsed SSE event.
    enum StreamEventOutcome {
        /// Event was handled (possibly yielded text or tool-call hints) — keep iterating.
        case `continue`
        /// Stream finished normally (provider sent a "done" marker without a tool call).
        case finishNormal
        /// Provider signalled one or more (parallel) tool calls ready to dispatch.
        case finishWithToolCall([ServiceToolInvocation])
        /// Provider sent a structured error mid-stream.
        case finishWithError(Error)
    }

    /// Resolution of any tool-call(s) accumulated at a final dispatch site.
    enum AccumulatedToolCallResult {
        case none
        case ready([ServiceToolInvocation])
        case truncated(Error)
    }

    /// Finish a stream by throwing the resolved tool call(s) in the shape the
    /// consumers expect: a bare `ServiceToolInvocation` for a single call
    /// (long-standing contract), `ServiceToolInvocations` for a parallel
    /// batch — matching the local vmlx path (`ModelRuntime.throwIfTools`), so
    /// the agent loop dispatches every call instead of dropping all but the
    /// first.
    static func toolInvocationFinishError(_ invocations: [ServiceToolInvocation]) -> Error {
        if invocations.count == 1, let only = invocations.first {
            return only
        }
        return ServiceToolInvocations(invocations: invocations)
    }

    /// Inspect any tool-call accumulated by the provider event handler and
    /// classify it for the dispatch site. Used at every "finish" boundary
    /// (`[DONE]`, `STOP`/`MAX_TOKENS`, `message_stop`, `response.completed`,
    /// OpenAI `finish_reason`, and the post-loop drain) so a single call site
    /// honours `wasRepaired` consistently — repaired args mean truncation, not
    /// a successful call to lock into history.
    /// `emptyArgsAreComplete`: pass `true` when the provider DECLARED this
    /// finish (Anthropic `message_stop`, Gemini `STOP`, Responses
    /// `response.completed`, OpenAI `finish_reason=tool_calls`) — there a
    /// zero-byte argument slot is a real no-argument call. Leave `false` for
    /// abrupt ends (stream cut without a finish reason), where zero bytes
    /// means truncation and the call must be quarantined.
    static func resolveAccumulatedToolCall(
        from accumulated: [Int: StreamingState.ToolSlot],
        finishMarker: String,
        emptyArgsAreComplete: Bool = false
    ) -> AccumulatedToolCallResult {
        OpenAICompatibleToolCallAccumulator.resolveAccumulatedToolCall(
            from: accumulated,
            finishMarker: finishMarker,
            emptyArgsAreComplete: emptyArgsAreComplete
        )
    }

    /// A provider output cap is never a valid tool-call finish. Arguments can
    /// be syntactically valid at the cut point (or still completely buffered
    /// upstream), so JSON repair alone cannot identify this truncation.
    static func outputLimitToolCallError(
        from accumulated: [Int: StreamingState.ToolSlot],
        finishMarker: String
    ) -> RemoteProviderServiceError {
        let calls = accumulated.values.filter { $0.name != nil }
        let names = calls.compactMap(\.name).joined(separator: "', '")
        let receivedBytes = calls.reduce(0) { $0 + $1.args.utf8.count }
        let label = names.isEmpty ? "tool call" : "tool call '\(names)'"
        print(
            "[Osaurus] Discarding output-limited \(label): "
                + "received \(receivedBytes) argument bytes (\(finishMarker))"
        )
        return .streamingError(
            "Provider reached the output token limit while generating \(label) "
                + "arguments (\(finishMarker), received \(receivedBytes) bytes). "
                + "Increase the agent's Max Tokens setting and retry."
        )
    }

    /// Process one fully-framed SSE event payload. Returns `true` when the
    /// outer loop should terminate (event signalled finish, tool call, or
    /// error), `false` to keep iterating. Inlined into `_streamRemote`'s
    /// loop so each provider event yields straight to the consumer without
    /// hopping through an intermediate AsyncStream.
    static func processEventPayload(
        _ dataContent: String,
        state: inout StreamingState,
        providerType: RemoteProviderType,
        tools: [Tool],
        continuation: AsyncThrowingStream<String, Error>.Continuation
    ) -> Bool {

        if dataContent.trimmingCharacters(in: .whitespaces) == "[DONE]" {
            dispatchFinal(
                state: state,
                tools: tools,
                finishMarker: "[DONE]",
                continuation: continuation
            )
            return true
        }

        guard let jsonData = dataContent.data(using: .utf8) else { return false }

        let outcome = handleStreamEvent(
            jsonData: jsonData,
            providerType: providerType,
            state: &state,
            yield: { continuation.yield($0) }
        )

        switch outcome {
        case .continue:
            return false
        case .finishNormal:
            dispatchFinal(
                state: state,
                tools: tools,
                finishMarker: "finishNormal",
                continuation: continuation
            )
            return true
        case .finishWithToolCall(let invocations):
            continuation.finish(throwing: Self.toolInvocationFinishError(invocations))
            return true
        case .finishWithError(let error):
            continuation.finish(throwing: error)
            return true
        }
    }

    /// Per-event dispatcher. Decodes the JSON payload for the active provider
    /// type and updates the streaming state, yielding any text deltas via the
    /// callback. Handles structured server-side error envelopes too.
    static func handleStreamEvent(
        jsonData: Data,
        providerType: RemoteProviderType,
        state: inout StreamingState,
        yield: (String) -> Void
    ) -> StreamEventOutcome {
        if let errorMessage = tryDecodeStreamError(
            jsonData,
            providerType: providerType,
            decoder: state.decoder
        ) {
            return .finishWithError(RemoteProviderServiceError.requestFailed(errorMessage))
        }

        do {
            switch providerType {
            case .gemini:
                return try handleGeminiEvent(jsonData, state: &state, yield: yield)
            case .anthropic:
                return try handleAnthropicEvent(jsonData, state: &state, yield: yield)
            case .openResponses, .openAICodex:
                return try handleOpenResponsesEvent(jsonData, state: &state, yield: yield)
            case .openaiLegacy, .azureOpenAI:
                return try OpenAICompatibleStreamParser.handleEvent(
                    jsonData: jsonData,
                    options: openAICompatibleParserOptions(for: providerType),
                    state: &state,
                    yield: yield
                )
            }
        } catch {
            // Fatal only while tool arguments are accumulating: an undecodable
            // event there can hide truncated arguments, and dispatching a
            // partial call is worse than failing the turn. Outside that window
            // an unrecognized chunk shape (e.g. a delta-less finish or
            // keep-alive frame from an OpenAI-compatible provider) is skipped,
            // matching pre-0.22.8 behavior; the finish boundary still closes
            // the stream normally.
            guard !state.accumulatedToolCalls.isEmpty else {
                print(
                    "[Osaurus] Warning: Skipping unparseable provider SSE event: "
                        + "\(error.localizedDescription) (\(jsonData.count) bytes)"
                )
                return .continue
            }
            // Console-only payload prefix: without it an "invalid streaming
            // event" report gives no way to identify the offending frame shape.
            let payloadPrefix = String(decoding: jsonData.prefix(200), as: UTF8.self)
            print(
                "[Osaurus] Failed to parse provider SSE event while receiving tool arguments: "
                    + "\(error.localizedDescription) (\(jsonData.count) bytes) "
                    + "payloadPrefix=\(payloadPrefix)"
            )
            return .finishWithError(
                RemoteProviderServiceError.streamingError(
                    "Provider emitted an invalid streaming event while receiving tool arguments "
                        + "(\(jsonData.count) bytes). The response may have been truncated in transit."
                )
            )
        }
    }

    private static func openAICompatibleParserOptions(
        for providerType: RemoteProviderType
    ) -> OpenAICompatibleStreamParser.Options {
        var options: OpenAICompatibleStreamParser.Options =
            .strict
        // Defer a tool-call finish to the stream's end ONLY for upstreams we
        // requested `usage` from, so the trailing usage chunk is captured and
        // surfaced as completion-token telemetry before the call dispatches.
        options.deferToolCallDispatchUntilUsage = requestsStreamUsageOptions(providerType: providerType)
        return options
    }

    /// OpenAI Chat-Completions upstreams that honor `stream_options.include_usage`
    /// and emit a final `usage` chunk we can surface as completion-token
    /// telemetry. Scoped to the genuinely OpenAI-compatible `/chat/completions`
    /// targets (xAI/Grok, OpenAI-compatible third parties, Azure OpenAI).
    /// Anthropic, Gemini, the Responses API, and Codex use different request and
    /// usage shapes — all excluded here so only the proven-compatible path
    /// changes its outbound request and dispatch timing.
    static func requestsStreamUsageOptions(providerType: RemoteProviderType) -> Bool {
        switch providerType {
        case .openaiLegacy, .azureOpenAI:
            return true
        case .anthropic, .gemini, .openResponses, .openAICodex:
            return false
        }
    }

    /// Whether the target accepts OpenAI's `prompt_cache_key` body field —
    /// a session-scoped routing hint that improves upstream prompt-cache hit
    /// rates for multi-turn conversations (OpenAI already auto-caches
    /// >=1024-token prefixes; the key routes same-session requests to the
    /// same cache shard). Allowlisted targets only — third-party
    /// OpenAI-compat schemas can be strict about unknown fields, and Gemini/Anthropic have
    /// their own caching (implicit / `cache_control`):
    /// - Genuine OpenAI hosts on the Chat Completions / Responses wires.
    /// - Azure OpenAI Foundry: same OpenAI request schema.
    /// - OpenRouter: forwards `prompt_cache_key` to OpenAI-backed models and
    ///   ignores it elsewhere.
    /// Whether a Responses request should ask for `reasoning.summary` even
    /// when no effort was picked. Without it the Responses API returns only
    /// encrypted reasoning and the reasoning panel stays empty at the model's
    /// default effort. ChatGPT/Codex follows the live catalog's
    /// `supports_reasoning_summaries`; the official API covers its reasoning
    /// model families. Custom hosts never get it.
    static func requestsReasoningSummary(providerType: RemoteProviderType, host: String, model: String) -> Bool {
        switch providerType {
        case .openAICodex:
            return OpenAICodexOAuthService.modelMetadata(forSlug: model)?.supportsReasoningSummaries
                ?? OpenAIReasoningProfile.matches(modelId: model)
        case .openResponses:
            let normalizedHost = host.lowercased()
            // `gpt-5-chat-latest` and friends share the prefix but don't reason.
            return (normalizedHost == "api.openai.com" || normalizedHost.hasSuffix(".openai.com"))
                && OpenAIReasoningProfile.matches(modelId: model)
                && !model.lowercased().contains("-chat")
        default:
            return false
        }
    }

    static func supportsPromptCacheKey(providerType: RemoteProviderType, host: String) -> Bool {
        switch providerType {
        case .azureOpenAI:
            return true
        case .openaiLegacy, .openResponses:
            let normalizedHost = host.lowercased()
            return normalizedHost == "api.openai.com" || normalizedHost.hasSuffix(".openai.com")
                || Self.isOpenRouterHost(normalizedHost)
        case .anthropic, .gemini, .openAICodex:
            return false
        }
    }

    /// OpenAI rejects a longer `prompt_cache_key` with HTTP 400.
    static let promptCacheKeyMaxLength = 64

    /// Wire value for `prompt_cache_key`. Stable per conversation so every
    /// turn (and every agent-loop tool round) of one session hashes to the
    /// same upstream cache shard. OpenAI caps the key at
    /// `promptCacheKeyMaxLength` characters and stricter hosts accept
    /// only `[A-Za-z0-9._:-]`. A chat UUID fits as `osaurus-session-<uuid>`;
    /// worker ids such as `handoff-configurator_handoff-<uuid>` (contains
    /// `_`, 81 characters with the prefix) or `spawn-<uuid>-<uuid>` do not,
    /// so they send a digest of the id instead.
    static func promptCacheKey(forSession sessionId: String) -> String {
        let key = "osaurus-session-\(sessionId)"
        if isValidPromptCacheKey(key) { return key }
        return "osaurus-session-" + promptCacheKeyDigest(sessionId)
    }

    /// Codex's `prompt_cache_key` is the bare session id, as codex-rs sends
    /// it, under the same length and charset limits as `promptCacheKey`.
    static func codexPromptCacheKey(forSession sessionId: String) -> String {
        isValidPromptCacheKey(sessionId) ? sessionId : promptCacheKey(forSession: sessionId)
    }

    static func isValidPromptCacheKey(_ key: String) -> Bool {
        guard !key.isEmpty, key.utf8.count <= promptCacheKeyMaxLength else { return false }
        return key.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "A") ... UInt8(ascii: "Z"), UInt8(ascii: "a") ... UInt8(ascii: "z"),
                UInt8(ascii: "0") ... UInt8(ascii: "9"), UInt8(ascii: "."), UInt8(ascii: ":"), UInt8(ascii: "-"):
                return true
            default:
                return false
            }
        }
    }

    /// First 32 hex characters of SHA-256(`sessionId`).
    private static func promptCacheKeyDigest(_ sessionId: String) -> String {
        let hex = SHA256.hash(data: Data(sessionId.utf8)).map { String(format: "%02x", $0) }.joined()
        return String(hex.prefix(32))
    }

    /// OpenRouter-hosted endpoints (`openrouter.ai` and subdomains).
    static func isOpenRouterHost(_ host: String) -> Bool {
        let normalizedHost = host.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return normalizedHost == OpenRouterOAuthService.Attribution.host
            || normalizedHost.hasSuffix("." + OpenRouterOAuthService.Attribution.host)
    }

    /// OpenCode-hosted endpoints (`opencode.ai` and subdomains). Any provider
    /// type qualifies: users point an OpenAI-compatible or Anthropic provider
    /// at OpenCode's gateway.
    static func isOpenCodeHost(_ host: String) -> Bool {
        let normalizedHost = host.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return normalizedHost == "opencode.ai" || normalizedHost.hasSuffix(".opencode.ai")
    }

    /// Session affinity header required by OpenCode Go. Callers merge this
    /// underneath user-supplied custom headers so an explicit override wins.
    static func opencodeSessionHeaders(sessionId: String) -> [String: String] {
        ["x-opencode-session": sessionId]
    }

    static func remoteChatMaxTokens(
        providerType: RemoteProviderType,
        parameters: GenerationParameters
    ) -> Int? {
        // Anthropic's Messages API requires an explicit output cap. Preserve
        // ChatEngine's resolved implicit budget instead of falling through to a smaller transport-local
        // fallback (Anthropic previously dropped 16K to 4K).
        if providerType == .anthropic {
            return parameters.maxTokens
        }
        return parameters.maxTokensExplicit ? parameters.maxTokens : nil
    }

    /// Share of the context window an implicit Anthropic cap may plan on;
    /// the prompt estimate is a `chars / 4` heuristic, and Anthropic rejects
    /// a request whose prompt plus `max_tokens` exceeds the window.
    static let anthropicImplicitWindowShare = 0.85

    /// The output cap for a native Anthropic request that set none: the
    /// model's own maximum from the Models API, as far as the context window
    /// leaves room for the prompt. Never below `resolved`, the chat-wide
    /// implicit budget, and unchanged when the Models API publishes no limit.
    static func anthropicImplicitMaxTokens(
        resolved: Int, modelMaxTokens: Int?, contextWindow: Int?, estimatedPromptTokens: Int
    ) -> Int {
        guard let modelMaxTokens, modelMaxTokens > resolved, let contextWindow, contextWindow > 0 else {
            return resolved
        }
        let room = Int(Double(contextWindow) * anthropicImplicitWindowShare) - estimatedPromptTokens
        return max(resolved, min(modelMaxTokens, room))
    }

    /// Apply stop-sequence truncation to a text delta. Returns `(maybeTruncated, hitStop)`:
    /// when `hitStop` is true the caller should yield `maybeTruncated` and finish.
    @inline(__always)
    private static func applyStopSequences(
        _ text: String,
        stopSequences: [String]
    ) -> (text: String, hitStop: Bool) {
        guard !stopSequences.isEmpty else { return (text, false) }
        for seq in stopSequences {
            if let range = text.range(of: seq) {
                return (String(text[..<range.lowerBound]), true)
            }
        }
        return (text, false)
    }

    // MARK: - Per-Provider Event Handlers

    private static func handleGeminiEvent(
        _ jsonData: Data,
        state: inout StreamingState,
        yield: (String) -> Void
    ) throws -> StreamEventOutcome {
        let chunk = try state.decoder.decode(GeminiGenerateContentResponse.self, from: jsonData)
        captureGeminiUsage(chunk.usageMetadata, state: &state)

        if let parts = chunk.candidates?.first?.content?.parts {
            for part in parts {
                if part.thought == true {
                    if case .text(let thoughtText) = part.content, !thoughtText.isEmpty {
                        yield(StreamingReasoningHint.encode(thoughtText))
                    }
                    continue
                }

                switch part.content {
                case .text(let text):
                    if state.accumulatedToolCalls.isEmpty, !text.isEmpty {
                        let output = encodeTextWithSignature(text, signature: part.thoughtSignature)
                        let (truncated, hitStop) = applyStopSequences(
                            output,
                            stopSequences: state.stopSequences
                        )
                        state.recordYield(truncated)
                        yield(truncated)
                        if hitStop { return .finishNormal }
                    }
                case .functionCall(let funcCall):
                    let idx = state.accumulatedToolCalls.count
                    let argsString = geminiArgsJSON(from: funcCall.args)
                    state.accumulatedToolCalls[idx] = (
                        id: geminiToolCallId(),
                        name: funcCall.name,
                        args: argsString,
                        thoughtSignature: funcCall.thoughtSignature
                    )
                    print("[Osaurus] Gemini tool call detected: index=\(idx), name=\(funcCall.name)")
                    yield(StreamingToolHint.encode(funcCall.name))
                    yield(StreamingToolHint.encodeArgs(argsString))
                case .inlineData(let imageData):
                    if state.accumulatedToolCalls.isEmpty {
                        yield(imageMarkdown(imageData, thoughtSignature: part.thoughtSignature))
                    }
                case .functionResponse:
                    break
                }
            }
        }

        if let finishReason = chunk.candidates?.first?.finishReason {
            // Same normalization as the Anthropic path: downstream consumers
            // speak OpenAI `finish_reason` vocabulary.
            switch finishReason {
            case "STOP":
                state.lastFinishReason = "stop"
            case "MAX_TOKENS":
                state.lastFinishReason = "length"
            default:
                state.lastFinishReason = finishReason
            }
            if finishReason == "SAFETY" {
                return .finishWithError(
                    RemoteProviderServiceError.requestFailed("Content blocked by safety settings.")
                )
            }
            if finishReason == "STOP" || finishReason == "MAX_TOKENS" {
                switch resolveAccumulatedToolCall(
                    from: state.accumulatedToolCalls,
                    finishMarker: "gemini=\(finishReason)",
                    // Only a clean STOP proves the call was fully delivered;
                    // MAX_TOKENS may have cut the arguments.
                    emptyArgsAreComplete: finishReason == "STOP"
                ) {
                case .none: return .finishNormal
                case .ready(let inv): return .finishWithToolCall(inv)
                case .truncated(let err): return .finishWithError(err)
                }
            }
        }

        return .continue
    }

    private static func handleAnthropicEvent(
        _ jsonData: Data,
        state: inout StreamingState,
        yield: (String) -> Void
    ) throws -> StreamEventOutcome {
        let event = try state.decoder.decode(AnthropicSSEEvent.self, from: jsonData)

        switch event.type {
        case "message_start":
            // Prompt-caching telemetry: `message_start` carries the request's
            // usage split. Log the cache read/write counts so the win from the
            // top-level `cache_control` in `toAnthropicRequest()` is observable
            // per turn (cache reads bill 0.1x input; writes 1.25x).
            let startEvent = try state.decoder.decode(MessageStartEvent.self, from: jsonData)
            let usage = startEvent.message.usage
            debugLog(
                "[Cache][Anthropic] input=\(usage.input_tokens)"
                    + " cacheRead=\(usage.cache_read_input_tokens ?? 0)"
                    + " cacheWrite=\(usage.cache_creation_input_tokens ?? 0)"
            )
            // Seed provider usage with the prompt side; `message_delta`
            // fills in the completion side. Without this capture the
            // Anthropic path never emitted a `StreamingStatsHint`, so
            // completion tokens fell back to estimates and the provider's
            // stop reason never reached the HTTP `finish_reason`.
            // Anthropic's `input_tokens` EXCLUDES the cache buckets; the
            // prompt the user is billed for is the sum of all three.
            let accounting = Self.anthropicInputAccounting(usage)
            state.captureProviderUsage(
                Usage(
                    prompt_tokens: accounting.totalInputTokens,
                    completion_tokens: 0,
                    total_tokens: accounting.totalInputTokens
                )
            )
            state.providerCachedInputTokens = accounting.cacheReadTokens

        case "content_block_delta":
            let deltaEvent = try state.decoder.decode(ContentBlockDeltaEvent.self, from: jsonData)
            if case .textDelta(let textDelta) = deltaEvent.delta {
                let (truncated, hitStop) = applyStopSequences(
                    textDelta.text,
                    stopSequences: state.stopSequences
                )
                state.recordYield(truncated)
                yield(truncated)
                if hitStop { return .finishNormal }
            } else if case .inputJsonDelta(let jsonDelta) = deltaEvent.delta {
                let idx = deltaEvent.index
                var current =
                    state.accumulatedToolCalls[idx] ?? (
                        id: nil, name: nil, args: "", thoughtSignature: nil
                    )
                current.args += jsonDelta.partial_json
                state.accumulatedToolCalls[idx] = current
                yield(StreamingToolHint.encodeArgs(jsonDelta.partial_json))
            } else if case .thinkingDelta(let thinkingDelta) = deltaEvent.delta, !thinkingDelta.thinking.isEmpty {
                // Summarized thinking goes to the Think panel, not the answer.
                yield(StreamingReasoningHint.encode(thinkingDelta.thinking))
            }

        case "content_block_start":
            let startEvent = try state.decoder.decode(ContentBlockStartEvent.self, from: jsonData)
            if case .toolUse(let toolBlock) = startEvent.content_block {
                let idx = startEvent.index
                let initialArgs: String
                if toolBlock.input.isEmpty {
                    initialArgs = ""
                } else {
                    let input = toolBlock.input.mapValues(\.value)
                    let data = try JSONSerialization.data(
                        withJSONObject: input,
                        options: .osaurusCanonical
                    )
                    initialArgs = String(decoding: data, as: UTF8.self)
                }
                state.accumulatedToolCalls[idx] = (
                    id: toolBlock.id,
                    name: toolBlock.name,
                    args: initialArgs,
                    thoughtSignature: nil
                )
                print("[Osaurus] Anthropic tool call detected: index=\(idx), name=\(toolBlock.name)")
                yield(StreamingToolHint.encode(toolBlock.name))
                if !initialArgs.isEmpty {
                    yield(StreamingToolHint.encodeArgs(initialArgs))
                }
            }

        case "message_delta":
            let deltaEvent = try state.decoder.decode(MessageDeltaEvent.self, from: jsonData)
            // Complete the usage pair started at `message_start` so
            // `dispatchFinal` emits a stats hint with the REAL output
            // token count (Anthropic reports it on this event).
            let promptTokens = state.providerUsage?.prompt_tokens ?? 0
            state.captureProviderUsage(
                Usage(
                    prompt_tokens: promptTokens,
                    completion_tokens: deltaEvent.usage.output_tokens,
                    total_tokens: promptTokens + deltaEvent.usage.output_tokens
                )
            )
            if let stopReason = deltaEvent.delta.stop_reason {
                // Normalize the Anthropic stop vocabulary to the OpenAI
                // `finish_reason` contract every downstream consumer expects
                // (`InferenceLog.FinishReason`, the HTTP chat writer, the
                // Anthropic-compat writer which maps back `length` →
                // `max_tokens`). Storing the raw value made a truncated
                // Anthropic turn report `finish_reason: "stop"`.
                switch stopReason {
                case "end_turn", "stop_sequence", "pause_turn":
                    state.lastFinishReason = "stop"
                case "max_tokens":
                    state.lastFinishReason = "length"
                case "tool_use":
                    state.lastFinishReason = "tool_calls"
                default:
                    state.lastFinishReason = stopReason
                }
                // Anthropic safety refusal (`stop_reason: "refusal"`): the
                // API blocks the whole turn with ZERO content blocks, so
                // without this the caller sees a silent empty completion.
                // Surface the structured `stop_details.explanation` as a
                // stream error so the agent loop / chat reports the refusal
                // honestly instead of an empty reply.
                if stopReason == "refusal" {
                    let explanation =
                        (try? state.decoder.decode(
                            AnthropicRefusalDeltaEvent.self,
                            from: jsonData
                        ))?.delta.stop_details?.explanation
                    return .finishWithError(
                        RemoteProviderServiceError.requestFailed(
                            "Anthropic refused this request (stop_reason=refusal): "
                                + (explanation
                                    ?? "no explanation provided by the provider")
                        )
                    )
                }
            }

        case "message_stop":
            if state.lastFinishReason == "length", !state.accumulatedToolCalls.isEmpty {
                return .finishWithError(
                    outputLimitToolCallError(
                        from: state.accumulatedToolCalls,
                        finishMarker: "anthropic stop_reason=max_tokens"
                    )
                )
            }
            switch resolveAccumulatedToolCall(
                from: state.accumulatedToolCalls,
                finishMarker: "anthropic message_stop",
                // Anthropic represents a no-input tool_use with zero
                // input_json_delta events; message_stop declares the turn
                // complete (max_tokens was handled above).
                emptyArgsAreComplete: true
            ) {
            case .none: return .finishNormal
            case .ready(let inv): return .finishWithToolCall(inv)
            case .truncated(let err): return .finishWithError(err)
            }

        default:
            break
        }
        return .continue
    }

    static func handleOpenResponsesEvent(
        _ jsonData: Data,
        state: inout StreamingState,
        yield: (String) -> Void
    ) throws -> StreamEventOutcome {
        guard let event = try? state.decoder.decode(OpenResponsesSSEEvent.self, from: jsonData) else {
            return .continue
        }

        switch event.type {
        case "response.output_text.delta":
            if let deltaEvent = try? state.decoder.decode(OutputTextDeltaEvent.self, from: jsonData) {
                let (truncated, hitStop) = applyStopSequences(
                    deltaEvent.delta,
                    stopSequences: state.stopSequences
                )
                state.recordYield(truncated)
                yield(truncated)
                if hitStop { return .finishNormal }
            }

        case "response.reasoning_summary_text.delta":
            // Visible reasoning for the Responses path. Parsed untyped (read
            // only `delta`) because OpenAI omits fields the typed event marks
            // required (e.g. `sequence_number`), which would make a strict
            // decode throw and silently drop the summary. Routed through the
            // same reasoning sentinel as `reasoning_content` so ChatView
            // places it in the Think panel.
            if let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                let delta = root["delta"] as? String, !delta.isEmpty
            {
                yield(StreamingReasoningHint.encode(delta))
            }

        case "response.refusal.delta":
            if let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                let delta = root["delta"] as? String
            {
                state.accumulatedRefusal += delta
            }

        case "response.refusal.done":
            if let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                let refusal = root["refusal"] as? String, !refusal.isEmpty
            {
                state.accumulatedRefusal = refusal
            }
            return .finishWithError(
                RemoteProviderServiceError.requestFailed(
                    "OpenAI refused this request: "
                        + (state.accumulatedRefusal.isEmpty
                            ? "no explanation provided by the provider"
                            : state.accumulatedRefusal)
                )
            )

        case "response.output_item.added":
            if let addedEvent = try? state.decoder.decode(OutputItemAddedEvent.self, from: jsonData),
                case .functionCall(let funcCall) = addedEvent.item
            {
                let idx = addedEvent.output_index
                state.accumulatedToolCalls[idx] = (
                    id: funcCall.call_id, name: funcCall.name, args: "", thoughtSignature: nil
                )
                print("[Osaurus] Open Responses tool call detected: index=\(idx), name=\(funcCall.name)")
                yield(StreamingToolHint.encode(funcCall.name))
            }

        case "response.function_call_arguments.delta":
            if let deltaEvent = try? state.decoder.decode(
                FunctionCallArgumentsDeltaEvent.self,
                from: jsonData
            ) {
                let idx = deltaEvent.output_index
                var current =
                    state.accumulatedToolCalls[idx] ?? (
                        id: deltaEvent.call_id, name: nil, args: "", thoughtSignature: nil
                    )
                current.args += deltaEvent.delta
                state.accumulatedToolCalls[idx] = current
                yield(StreamingToolHint.encodeArgs(deltaEvent.delta))
            }

        case "response.function_call_arguments.done":
            // Authoritative complete arguments — overwrite accumulated deltas.
            if let doneEvent = try? state.decoder.decode(
                FunctionCallArgumentsDoneEvent.self,
                from: jsonData
            ) {
                let idx = doneEvent.output_index
                var current =
                    state.accumulatedToolCalls[idx] ?? (
                        id: doneEvent.call_id, name: nil, args: "", thoughtSignature: nil
                    )
                current.args = doneEvent.arguments
                state.accumulatedToolCalls[idx] = current
            }

        case "response.output_item.done":
            // Preserve every completed provider-native Item as generic JSON.
            // This happens before typed decoding so new/unknown item kinds and
            // assistant `phase` cannot be lost by an older local schema.
            if let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                let item = root["item"]
            {
                captureResponseOutputItem(item, state: &state, yield: yield)
            }

            // Capture the encrypted reasoning item untyped. The typed
            // `OpenResponsesReasoningItem` requires `status`/`summary`, which
            // gpt-5.5/Codex omits on the reasoning item, so a typed decode
            // throws and silently drops the blob. The client re-emits it next
            // turn for chain continuity (store:false + include.encrypted_content).
            if !state.didCaptureReasoning,
                let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                let item = root["item"] as? [String: Any],
                (item["type"] as? String) == "reasoning",
                let id = item["id"] as? String, !id.isEmpty,
                let encrypted = item["encrypted_content"] as? String, !encrypted.isEmpty
            {
                state.didCaptureReasoning = true
                reasoningLogger.debug(
                    "captured reasoning from output_item.done bytes=\(encrypted.count, privacy: .public)"
                )
                yield(StreamingReasoningItemHint.encode(id: id, encryptedContent: encrypted))
            }

            // Final confirmed item — extract args from the completed function_call
            // when no `.delta` events landed first (common for short calls).
            if let doneEvent = try? state.decoder.decode(OutputItemDoneEvent.self, from: jsonData) {
                switch doneEvent.item {
                case .functionCall(let funcCall):
                    let idx = doneEvent.output_index
                    var current =
                        state.accumulatedToolCalls[idx] ?? (
                            id: funcCall.call_id, name: funcCall.name, args: "", thoughtSignature: nil
                        )
                    if current.args.isEmpty { current.args = funcCall.arguments }
                    state.accumulatedToolCalls[idx] = current
                case .reasoning, .message, .raw:
                    break
                }
            }

        case "response.completed":
            state.lastFinishReason = "completed"
            captureOpenResponsesUsage(jsonData, state: &state)
            captureResponseOutputItemsFromCompleted(
                jsonData,
                state: &state,
                yield: yield
            )
            if state.accumulatedRefusal.isEmpty {
                state.accumulatedRefusal = openResponsesRefusal(from: jsonData) ?? ""
            }
            if !state.accumulatedRefusal.isEmpty {
                return .finishWithError(
                    RemoteProviderServiceError.requestFailed(
                        "OpenAI refused this request: \(state.accumulatedRefusal)"
                    )
                )
            }
            // Defensive fallback: some providers attach
            // `reasoning.encrypted_content` only to the final `response.output`
            // array rather than a streaming `output_item.done`. No-op when we
            // already captured it mid-stream (gpt-5.5/Codex).
            if !state.didCaptureReasoning {
                captureReasoningFromCompleted(jsonData, yield: yield)
            }
            switch resolveAccumulatedToolCall(
                from: state.accumulatedToolCalls,
                finishMarker: "response.completed",
                // response.completed is the Responses API's declared finish.
                emptyArgsAreComplete: true
            ) {
            case .none: return .finishNormal
            case .ready(let inv): return .finishWithToolCall(inv)
            case .truncated(let err): return .finishWithError(err)
            }

        case "response.failed", "error":
            let message =
                openResponsesErrorMessage(from: jsonData)
                ?? "The provider terminated the Responses stream without an error message."
            return .finishWithError(
                RemoteProviderServiceError.requestFailed(
                    "OpenAI Responses stream failed: \(message)"
                )
            )

        case "response.incomplete":
            state.lastFinishReason = "length"
            captureOpenResponsesUsage(jsonData, state: &state)
            if !state.accumulatedToolCalls.isEmpty {
                return .finishWithError(
                    outputLimitToolCallError(
                        from: state.accumulatedToolCalls,
                        finishMarker: "response.incomplete"
                    )
                )
            }
            return .finishNormal

        default:
            break
        }
        return .continue
    }

    private static func captureResponseOutputItem(
        _ item: Any,
        state: inout StreamingState,
        yield: (String) -> Void
    ) {
        if let object = item as? [String: Any],
            let id = object["id"] as? String, !id.isEmpty,
            !state.capturedResponsesOutputItemIDs.insert(id).inserted
        {
            return
        }
        guard JSONSerialization.isValidJSONObject(item),
            let data = try? JSONSerialization.data(
                withJSONObject: item,
                options: .osaurusCanonical
            )
        else { return }
        let fingerprint = String(decoding: data, as: UTF8.self)
        guard state.capturedResponsesOutputItemFingerprints.insert(fingerprint).inserted,
            let value = try? JSONDecoder().decode(JSONValue.self, from: data)
        else { return }
        yield(StreamingResponsesOutputItemHint.encode(value))
    }

    private static func captureResponseOutputItemsFromCompleted(
        _ jsonData: Data,
        state: inout StreamingState,
        yield: (String) -> Void
    ) {
        guard let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
            let response = root["response"] as? [String: Any],
            let output = response["output"] as? [Any]
        else { return }
        for (index, item) in output.enumerated() {
            captureResponseOutputItem(item, state: &state, yield: yield)
            guard let object = item as? [String: Any],
                (object["type"] as? String) == "function_call",
                let callId = object["call_id"] as? String,
                let name = object["name"] as? String
            else { continue }
            let arguments = object["arguments"] as? String ?? ""
            state.accumulatedToolCalls[index] = (
                id: callId,
                name: name,
                args: arguments,
                thoughtSignature: nil
            )
        }
    }

    private static func openResponsesErrorMessage(from jsonData: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            return nil
        }
        if let message = root["message"] as? String, !message.isEmpty { return message }
        if let error = root["error"] as? [String: Any],
            let message = error["message"] as? String, !message.isEmpty
        {
            return message
        }
        if let response = root["response"] as? [String: Any],
            let error = response["error"] as? [String: Any],
            let message = error["message"] as? String, !message.isEmpty
        {
            return message
        }
        return nil
    }

    private static func openResponsesRefusal(from jsonData: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
            let response = root["response"] as? [String: Any],
            let output = response["output"] as? [[String: Any]]
        else { return nil }
        for item in output {
            guard let content = item["content"] as? [[String: Any]] else { continue }
            for part in content where (part["type"] as? String) == "refusal" {
                if let refusal = part["refusal"] as? String, !refusal.isEmpty {
                    return refusal
                }
            }
        }
        return nil
    }

    /// Anthropic reports the prompt in three disjoint buckets: `input_tokens`
    /// (uncached, billed 1x), `cache_read_input_tokens` (0.1x) and
    /// `cache_creation_input_tokens` (1.25x / 2x). The total prompt size is
    /// their sum; `input_tokens` alone under-reports once `cache_control` is
    /// in play. Negative / missing buckets count as zero.
    static func anthropicInputAccounting(_ usage: AnthropicUsage) -> (
        totalInputTokens: Int, cacheReadTokens: Int, cacheWriteTokens: Int
    ) {
        let uncached = max(0, usage.input_tokens)
        let read = max(0, usage.cache_read_input_tokens ?? 0)
        let write = max(0, usage.cache_creation_input_tokens ?? 0)
        return (uncached + read + write, read, write)
    }

    /// Gemini streams `usageMetadata` on (most) chunks with cumulative prompt
    /// counts; `candidatesTokenCount` is final on the last chunk. Adopt the
    /// latest values so `dispatchFinal` emits a stats hint with the real
    /// prompt / completion / cached counts. Chunks without usage are ignored.
    static func captureGeminiUsage(_ metadata: GeminiUsageMetadata?, state: inout StreamingState) {
        guard let metadata,
            metadata.promptTokenCount != nil || metadata.candidatesTokenCount != nil
        else { return }
        let promptTokens = max(0, metadata.promptTokenCount ?? 0)
        let completionTokens = max(0, metadata.candidatesTokenCount ?? 0)
        state.captureProviderUsage(
            Usage(
                prompt_tokens: promptTokens,
                completion_tokens: completionTokens,
                total_tokens: metadata.totalTokenCount ?? (promptTokens + completionTokens)
            )
        )
        if let cached = metadata.cachedContentTokenCount {
            state.providerCachedInputTokens = min(max(0, cached), promptTokens)
        }
    }

    private static func captureOpenResponsesUsage(
        _ jsonData: Data,
        state: inout StreamingState
    ) {
        guard let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
            let response = root["response"] as? [String: Any],
            let usage = response["usage"] as? [String: Any],
            let inputTokens = usage["input_tokens"] as? Int,
            let outputTokens = usage["output_tokens"] as? Int
        else { return }
        let totalTokens = usage["total_tokens"] as? Int ?? inputTokens + outputTokens
        state.providerUsage = Usage(
            prompt_tokens: inputTokens,
            completion_tokens: outputTokens,
            total_tokens: totalTokens
        )
        if let details = usage["input_tokens_details"] as? [String: Any] {
            state.providerCachedInputTokens = details["cached_tokens"] as? Int
        }
    }

    /// Fallback reasoning capture from a `response.completed` payload. Parsed
    /// untyped so an unknown sibling output-item type can't make a strict
    /// `OpenResponsesResponse` decode throw and drop the reasoning blob.
    /// Yields a `StreamingReasoningItemHint` for each reasoning item carrying
    /// a non-empty `encrypted_content` and a usable id.
    private static func captureReasoningFromCompleted(
        _ jsonData: Data,
        yield: (String) -> Void
    ) {
        guard
            let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
            let response = root["response"] as? [String: Any],
            let output = response["output"] as? [[String: Any]]
        else { return }

        for item in output where (item["type"] as? String) == "reasoning" {
            guard let id = item["id"] as? String, !id.isEmpty,
                let encrypted = item["encrypted_content"] as? String, !encrypted.isEmpty
            else { continue }
            reasoningLogger.debug(
                "captured reasoning from response.completed bytes=\(encrypted.count, privacy: .public)"
            )
            yield(StreamingReasoningItemHint.encode(id: id, encryptedContent: encrypted))
        }
    }

    static func handleOpenAIEvent(
        _ jsonData: Data,
        state: inout StreamingState,
        yield: (String) -> Void
    ) throws -> StreamEventOutcome {
        try OpenAICompatibleStreamParser.handleEvent(
            jsonData: jsonData,
            options: .strict,
            state: &state,
            yield: yield
        )
    }

    static func handleLenientOpenAIEvent(
        _ jsonData: Data,
        state: inout StreamingState,
        yield: (String) -> Void
    ) throws -> StreamEventOutcome {
        try OpenAICompatibleStreamParser.handleEvent(
            jsonData: jsonData,
            options: .routerCompatible,
            state: &state,
            yield: yield
        )
    }

    /// Final dispatch site: drains any tool call still in-flight after the
    /// stream loop ends, then falls back to inline tool-call detection in
    /// accumulated text content (for Llama-style providers that embed tool
    /// calls in plain text rather than the structured field).
    static func dispatchFinal(
        state: StreamingState,
        tools: [Tool],
        finishMarker: String,
        continuation: AsyncThrowingStream<String, Error>.Continuation
    ) {
        // Enforce before finalizing any visible summary, even when no usage frame was sent.
        if state.requireCompleteOutput, let reason = state.lastFinishReason,
            isIncompleteFinishReason(reason)
        {
            continuation.finish(throwing: RemoteProviderServiceError.outputTruncated(finishReason: reason))
            return
        }
        if state.requireCompleteOutput, finishMarker == "stream-end", state.lastFinishReason == nil {
            continuation.finish(
                throwing: RemoteProviderServiceError.streamingError(
                    "The provider closed its stream before sending a completion marker."))
            return
        }
        // Drain any think-splitter tail (a partial tag that never completed, or
        // an unclosed `<think>` block) before the stream finishes.
        if var splitter = state.thinkSplitter {
            for segment in splitter.flush() {
                switch segment {
                case .reasoning(let reasoning):
                    if !reasoning.isEmpty { continuation.yield(StreamingReasoningHint.encode(reasoning)) }
                case .content(let visible):
                    if !visible.isEmpty { continuation.yield(visible) }
                }
            }
        }

        // Surface provider-reported usage (OpenAI `stream_options.include_usage`)
        // as an end-of-stream stats hint, mirroring the local vmlx
        // `.completionInfo` path so the eval harness and chat token count see
        // real remote completion tokens (previously remote runs reported 0).
        // Yield BEFORE resolving the tool/text outcome so the hint reaches the
        // consumer even when the stream finishes-by-throw with a tool call. The
        // tok/s field is provider-supplied when present, else 0 — the chat UI
        // derives its visible tok/s from a rolling observer (it only reads this
        // hint's token count + stop reason), and the eval skips a 0 tps for its
        // decode-speed average while still counting the tokens. `stopReason`
        // carries the provider's real `finish_reason` (`stop`/`length`/
        // `tool_calls`) for HTTP writers that map it back to a `usage` frame.
        if let usage = state.providerUsage {
            continuation.yield(
                StreamingStatsHint.encode(
                    tokenCount: usage.completion_tokens,
                    tokensPerSecond: usage.tokens_per_second ?? 0,
                    stopReason: state.lastFinishReason,
                    inputTokenCount: usage.prompt_tokens,
                    cachedInputTokenCount: state.providerCachedInputTokens
                )
            )
        }

        if state.lastFinishReason == "length", !state.accumulatedToolCalls.isEmpty {
            continuation.finish(
                throwing: outputLimitToolCallError(
                    from: state.accumulatedToolCalls,
                    finishMarker: finishMarker
                )
            )
            return
        }

        switch resolveAccumulatedToolCall(
            from: state.accumulatedToolCalls,
            finishMarker: finishMarker,
            // The drain path runs for both declared and abrupt ends. A prior
            // `finish_reason=tool_calls` (deferred dispatch for usage-enabled
            // upstreams) proves the provider finished the call cleanly; a
            // stream that just stopped without one keeps the truncation
            // quarantine for zero-byte argument slots.
            emptyArgsAreComplete: state.lastFinishReason == "tool_calls"
        ) {
        case .ready(let invocations):
            print(
                "[Osaurus] Stream ended: emitting \(invocations.count) tool call(s) "
                    + "'\(invocations.map(\.toolName).joined(separator: "', '"))' "
                    + "(finish_reason: \(state.lastFinishReason ?? "none"))"
            )
            continuation.finish(throwing: Self.toolInvocationFinishError(invocations))

        case .truncated(let error):
            continuation.finish(throwing: error)

        case .none:
            // Llama-style fallback: search yielded text for an inline tool call.
            if state.trackContent, !state.accumulatedContent.isEmpty, !tools.isEmpty,
                let (name, args) = RemoteToolDetection.detectInlineToolCall(
                    in: state.accumulatedContent,
                    tools: tools
                )
            {
                print("[Osaurus] Fallback: detected inline tool call '\(name)' in text")
                continuation.finish(
                    throwing: ServiceToolInvocation(
                        toolName: name,
                        jsonArguments: args,
                        toolCallId: nil
                    )
                )
                return
            }
            continuation.finish()
        }
    }

    /// Shared streaming pipeline backing both `streamDeltas` and
    /// `streamWithTools`. Build the request, consume framed SSE events, and
    /// dispatch them through the per-provider handlers.
    private func _streamRemote(
        modelName: String,
        messages: [ChatMessage],
        parameters: GenerationParameters,
        stopSequences: [String],
        tools: [Tool]?,
        toolChoice: ToolChoiceOption?,
        nativeResponses: (any RemoteNativeStreamConsumer)? = nil
    ) async throws -> AsyncThrowingStream<String, Error> {
        var request = buildChatRequest(
            messages: messages,
            parameters: parameters,
            model: modelName,
            stream: true,
            tools: tools,
            toolChoice: toolChoice
        )
        if !stopSequences.isEmpty { request.stop = stopSequences }

        try await refreshCodexOAuthIfNeeded()
        try await refreshXAIOAuthIfNeeded()
        let initialURLRequest = try await buildURLRequest(for: request)
        let configuredType = provider.providerType
        let capabilityFallback: (@Sendable () async throws -> URLRequest)?
        if configuredType == .openResponses {
            let fallbackRequest = request
            capabilityFallback = { @Sendable [weak self, fallbackRequest] in
                guard let self else { throw CancellationError() }
                try RemoteResponsesCapabilityFallback.validatePortableOptions(parameters.responsesProviderOptions)
                var fallback = fallbackRequest
                fallback.streamOptions = StreamOptions(include_usage: true)
                return try await self.buildURLRequest(for: fallback, providerTypeOverride: .openaiLegacy)
            }
        } else {
            capabilityFallback = nil
        }
        let currentSession = self.session
        let initialProviderType = Self.effectiveRequestProviderType(
            configuredProviderType: self.provider.providerType,
            request: request
        )
        let inactivityTimeout = self.streamInactivityTimeout
        let toolList = tools ?? []
        // Only the with-tools path needs accumulated text for the inline
        // tool-call fallback; streamDeltas has no tools, so skip the
        // memory cost of growing a 100% unused buffer.
        let trackContent = !toolList.isEmpty

        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()

        // The producer runs DETACHED from this actor: a `Task {}` here would
        // inherit the actor's isolation, serializing every chunk of every
        // concurrent stream to this provider through one executor. All state
        // the producer needs is captured explicitly below; the only `self`
        // touches are the lock-backed nonisolated `isSessionInvalidated` and
        // the immutable `provider` let. `Task.detached` does not inherit
        // task-locals, so snapshot the probe here (one read on producer
        // entry, no per-chunk task-local touch).
        let probe = WireTransportProbe.current

        // Holds the connected URLSession task so stream teardown can close the
        // socket immediately (see `LiveURLSessionTaskBox`). A prompt close
        // lets the server stop generating.
        let liveTaskBox = LiveURLSessionTaskBox()

        let producerTask = Task.detached {
            var urlRequest = initialURLRequest
            var providerType = initialProviderType
            var usedCapabilityFallback = false
            var state = StreamingState(stopSequences: stopSequences, trackContent: trackContent)
            state.requireCompleteOutput = parameters.requireCompleteOutput
            do {
                // Idempotent connect-phase retry: only retries the
                // `bytes(for:)` call (no stream data has been delivered
                // upstream yet, so retrying is safe). Once we start
                // iterating bytes / dispatching SSE chunks we never
                // retry — the consumer has already begun seeing output.
                //
                // The `isCancelled` closure is the dominant CI-flake
                // mitigation: between retry attempts (200ms / 800ms
                // sleeps) the owning service's `invalidateSession()` may
                // fire from a sibling test's teardown, after which any
                // further `bytes(for:)` call on this session raises an
                // uncatchable Obj-C `NSException` and `abort()`s the
                // entire xctest process. See the doc comment on
                // `sessionInvalidatedFlag`.
                var connectedBytes: URLSession.AsyncBytes? = nil
                var attempt = 0
                connectLoop: while true {
                    attempt += 1

                    // Bracket the task-creation window (secure handshake +
                    // connect) with the session-lifecycle guard: a concurrent
                    // `invalidateSession()` either refuses this `begin` (we
                    // bail with `.sessionReplaced`) or defers its
                    // `invalidateAndCancel()` until the matching `end`, so
                    // the session can never be invalidated mid-`bytes(for:)`.
                    guard self.beginSessionRequest() else { throw RemoteProviderServiceError.sessionReplaced }
                    let bytes: URLSession.AsyncBytes
                    let response: URLResponse
                    do {
                        var outboundRequest = urlRequest
                        (bytes, response) = try await Self.connectWithRetry(
                            session: currentSession,
                            urlRequest: outboundRequest,
                            isCancelled: { [weak self] in
                                self?.isSessionInvalidated ?? true
                            }
                        )
                    } catch {
                        self.endSessionRequest()
                        throw error
                    }
                    self.endSessionRequest()

                    guard let httpResponse = response as? HTTPURLResponse else {
                        continuation.finish(throwing: RemoteProviderServiceError.invalidResponse)
                        return
                    }
                    // The model is loaded now, so Ollama can say which context
                    // it really runs with.
                    if httpResponse.statusCode < 400, OllamaModelCatalog.isLocalOllama(self.provider) {
                        let ollama = self.provider
                        Task.detached(priority: .utility) {
                            await OllamaModelCatalog.refreshRunningContext(for: ollama)
                        }
                    }
                    if httpResponse.statusCode >= 400 {
                        var errorData = Data()
                        for try await byte in bytes {
                            errorData.append(byte)
                        }
                        probe?.recordAttempt(request: urlRequest, statusCode: httpResponse.statusCode, accepted: false)
                        if !usedCapabilityFallback, providerType == .openResponses,
                            let capabilityFallback,
                            RemoteResponsesCapabilityFallback.isUnsupportedEndpoint(status: httpResponse.statusCode,
                                body: errorData, endpoint: urlRequest.url)
                        {
                            urlRequest = try await capabilityFallback()
                            providerType = .openaiLegacy
                            usedCapabilityFallback = true
                            continue connectLoop
                        }
                        if let rateLimited = RemoteProviderServiceError.rateLimited(from: httpResponse) {
                            continuation.finish(throwing: rateLimited)
                            return
                        }
                        let errorMessage =
                            Self.extractErrorMessage(
                                from: errorData,
                                statusCode: httpResponse.statusCode
                            )
                        continuation.finish(
                            throwing: RemoteProviderServiceError.requestFailed(
                                "HTTP \(httpResponse.statusCode): \(errorMessage)"
                            )
                        )
                        return
                    }


                    probe?.recordAttempt(request: urlRequest, statusCode: httpResponse.statusCode, accepted: true)
                    connectedBytes = bytes
                    // Expose the live task so `onTermination` can hard-cancel
                    // it (closes the socket) the instant the consumer stops.
                    liveTaskBox.store(bytes.task)
                    break connectLoop
                }

                guard let bytes = connectedBytes else {
                    continuation.finish(throwing: RemoteProviderServiceError.invalidResponse)
                    return
                }

                // MiniMax-style providers inline reasoning as <think> in the
                // content rail; install the splitter so it routes to the Think
                // panel instead of leaking the tags into the visible message.
                if RemoteReasoningPolicy.resolve(
                    providerType: self.provider.providerType,
                    host: self.provider.host,
                    model: modelName
                ).inbound == .inlineThink {
                    state.thinkSplitter = InlineThinkSplitter()
                }

                // Inlined SSE event loop. Each yield from a per-provider
                // handler reaches the consumer in the same task hop as the
                // chunk arrival — no intermediate AsyncStream layer.
                var sseEventData = ""
                var lineParser = SSELineParser()
                // Inactivity is enforced by the chunk stream's built-in
                // watchdog (single deadline-reset task; see `makeChunkStream`)
                // — a timeout surfaces here as a clean `nil`, identical to
                // natural EOF, so the loop below needs no per-chunk race.
                let chunkStream = Self.makeChunkStream(
                    from: bytes,
                    inactivityTimeout: inactivityTimeout
                )
                let chunkIter = ChunkIteratorRef(chunkStream.makeAsyncIterator())

                chunkLoop: while true {
                    if Task.isCancelled {
                        continuation.finish()
                        return
                    }

                    let chunk = try await chunkIter.next()

                    if let chunk = chunk {
                        lineParser.append(chunk)
                        // Wire-verification tap. Capture the raw
                        // pre-unscrub bytes before they're parsed
                        // into SSE events. We tap inside the
                        // stream loop (not at the bytes(for:) site)
                        // so the inactivity timeout / cancel paths
                        // still get their last delivered chunk in
                        // the snapshot. No-op when no probe is set.
                        probe?.appendResponseChunk(chunk)
                    } else {
                        // Flush any unterminated trailing bytes as a final line.
                        lineParser.flushPending()
                    }

                    while let lineBytes = lineParser.nextLine() {
                        if !lineBytes.isEmpty {
                            Self.processSSELine(lineBytes, providerType: providerType, into: &sseEventData)
                            continue
                        }
                        // Blank line — SSE event boundary, dispatch payload.
                        guard !sseEventData.isEmpty else { continue }
                        let dataContent = sseEventData
                        sseEventData = ""
                        if let nativeResponses, providerType == .openResponses || providerType == .openAICodex || providerType == .anthropic {
                            if try nativeResponses.consume(dataContent) { continuation.finish(); return }
                            continue
                        }
                        if Self.processEventPayload(
                            dataContent,
                            state: &state,
                            providerType: providerType,
                            tools: toolList,
                            continuation: continuation
                        ) {
                            return
                        }
                    }

                    if chunk == nil {
                        // Process any final unterminated event payload before exiting.
                        if !sseEventData.isEmpty {
                            let dataContent = sseEventData
                            sseEventData = ""
                            if let nativeResponses, providerType == .openResponses || providerType == .openAICodex || providerType == .anthropic {
                                if try nativeResponses.consume(dataContent) { continuation.finish(); return }
                            } else if Self.processEventPayload(
                                dataContent,
                                state: &state,
                                providerType: providerType,
                                tools: toolList,
                                continuation: continuation
                            ) {
                                return
                            }
                        }
                        break chunkLoop
                    }
                }

                if let nativeResponses, providerType == .openResponses || providerType == .openAICodex || providerType == .anthropic {
                    guard nativeResponses.completed else { throw ResponsesGenerationResult.CollectionError.missingCompletion }
                    continuation.finish()
                    return
                }
                // Stream ended naturally without a finish marker.
                Self.dispatchFinal(
                    state: state,
                    tools: toolList,
                    finishMarker: "stream-end",
                    continuation: continuation
                )
            } catch {
                if Task.isCancelled {
                    continuation.finish()
                } else {
                    continuation.finish(throwing: error)
                }
            }
        }

        continuation.onTermination = { @Sendable _ in
            // Cancel the producer first so its `catch` sees `Task.isCancelled`
            // and finishes cleanly (no spurious URLError surfaced on user
            // stop), then force the socket closed. The explicit task cancel is
            // belt-and-suspenders over the cooperative chunk-stream unwind: it
            // guarantees a prompt FIN so a Mode 2 peer aborts the remote run
            // instead of finishing it after the client has walked away.
            producerTask.cancel()
            liveTaskBox.cancel()
        }
        return stream
    }

    /// Serialise Gemini's `functionCall.args` (`[String: AnyCodableValue]`)
    /// into a compact JSON string. Centralised because the same five-line
    /// extraction repeats at every Gemini parse site (the two SSE
    /// producers and the one-shot response parser).
    private static func geminiArgsJSON(from args: [String: AnyCodableValue]?) -> String {
        let dict = (args ?? [:]).mapValues { $0.value }
        // Sorted keys: replayed verbatim into the next turn's
        // `tool_calls[].function.arguments`. See `JSONDeterminism.swift`.
        if let data = try? JSONSerialization.data(withJSONObject: dict, options: .osaurusCanonical),
            let s = String(data: data, encoding: .utf8)
        {
            return s
        }
        return "{}"
    }

    /// Synthetic tool-call id Gemini doesn't provide one for. Same shape
    /// (`gemini-XXXXXXXX`) as the inline call sites used to construct.
    private static func geminiToolCallId() -> String {
        "gemini-\(UUID().uuidString.prefix(8))"
    }

    /// Build a chat completion request structure.
    ///
    /// `internal` (not `private`) so tests can assert the wire shape.
    func buildChatRequest(
        messages: [ChatMessage],
        parameters: GenerationParameters,
        model: String,
        stream: Bool,
        tools: [Tool]?,
        toolChoice: ToolChoiceOption?
    ) -> RemoteChatRequest {
        let resolvedPort =
            provider.baseURL?.port ?? provider.port ?? RemoteReasoningPolicy.parsedPort(fromHost: provider.host)
        let reasoningPolicy = RemoteReasoningPolicy.resolve(
            providerType: provider.providerType,
            host: provider.host,
            model: model,
            port: resolvedPort
        )
        let (requestedEffort, effortThinking) = reasoningPolicy.controls(
            effort: parameters.modelOptions["reasoningEffort"]?.stringValue
        )
        // "Reasoning off" (`disableThinking == true`, or a none/off effort) and
        // explicit "Reasoning on" (`disableThinking == false` on Ollama / DeepSeek)
        // must reach the wire in the form this host reads (#3036, #3657).
        let disableThinkingState = RemoteReasoningPolicy.requestsThinkingDisableState(parameters.modelOptions)
        let toggleControls = reasoningPolicy.reasoningToggleControls(
            disableThinking: disableThinkingState,
            hasExplicitEffort: requestedEffort != nil
        )
        let effortValue = toggleControls.effort ?? requestedEffort
        let thinking = effortThinking ?? toggleControls.thinking
        var maxTokens = Self.remoteChatMaxTokens(providerType: provider.providerType, parameters: parameters)
        if provider.providerType == .anthropic, !parameters.maxTokensExplicit, let resolved = maxTokens,
            let info = AnthropicModelCatalog.info(providerId: provider.id, modelId: model)
        {
            let toolTokens = tools.flatMap { try? JSONEncoder().encode($0) }.map { $0.count / TokenEstimator.charsPerToken } ?? 0
            maxTokens = Self.anthropicImplicitMaxTokens(
                resolved: resolved, modelMaxTokens: info.max_tokens, contextWindow: info.max_input_tokens,
                estimatedPromptTokens: ContextBudgetManager.estimateTokens(for: messages) + toolTokens)
        }
        // Native Anthropic: the provider's Models API contract decides the
        // `thinking` / `output_config.effort` fields (see
        // `AnthropicReasoningContract`). Read the raw picker value because the
        // generic effort translation strips the Off (`none`) id.
        let anthropicCapabilities =
            provider.providerType == .anthropic
            ? AnthropicModelCatalog.info(providerId: provider.id, modelId: model)?.capabilities : nil
        let anthropicReasoning: AnthropicReasoningContract.WireControls? =
            provider.providerType == .anthropic
            ? AnthropicReasoningContract.wireControls(
                capabilities: anthropicCapabilities,
                effort: RemoteReasoningPolicy.requestsReasoningOff(parameters.modelOptions)
                    ? AnthropicReasoningContract.offLevelId
                    : parameters.modelOptions["reasoningEffort"]?.stringValue,
                maxTokens: maxTokens ?? RemoteChatRequest.anthropicFallbackMaxTokens,
                explicitBudget: parameters.reasoningBudgetTokens,
                enableThinkingExplicit: disableThinkingState == false
            )
            : nil
        // DeepSeek thinking mode rejects forced tool choices (HTTP 400
        // "Thinking mode does not support this tool_choice"); downgrade
        // `.required`/`.function` to `.auto` there. See
        // `RemoteReasoningPolicy.sanitizedToolChoice`.
        let wireToolChoice = parameters.responsesProviderOptions?.toolChoice.map(RemoteResponsesCapabilityFallback.portableChoice)
            ?? reasoningPolicy.sanitizedToolChoice(
                toolChoice,
                thinking: thinking,
                manualAnthropicThinking: anthropicReasoning?.isManualThinking == true
            )
        if let toolChoice, wireToolChoice != toolChoice {
            debugLog(
                "[RemoteProviderService] tool_choice \(toolChoice) downgraded to "
                    + "\(String(describing: wireToolChoice)) for provider "
                    + "host=\(provider.host) model=\(model)"
            )
        }
        let allowsReasoningObject =
            Self.allowsChatCompletionsReasoningObject(
                providerType: provider.providerType,
                host: provider.host
            )
        let isReasoningModel = OpenAIReasoningProfile.matches(modelId: model)
        let reasoningSuppressesSamplers =
            isReasoningModel
            && !(effortValue == "none" && ModelPickerItem.officialOpenAIAcceptsNoneEffort(modelId: model))

        // Strict wire targets get sanitized tool parameters; Osaurus still
        // validates calls locally against the original full schema.
        let wireTools: [Tool]?
        if let tools,
            Self.enforcesTopLevelParameterSchemaRestrictions(
                providerType: provider.providerType,
                host: provider.host
            )
        {
            wireTools = tools.map(Self.strippingRestrictedTopLevelSchemaKeys)
        } else {
            wireTools = tools
        }

        var request = RemoteChatRequest(
            model: model,
            messages: messages,
            // Reasoning models (o1, gpt-5) forbid temperature/top_p when reasoning is active as inferred from
            // https://community.openai.com/t/gpt-5-nano-accepted-parameters/1355086/2
            temperature: (reasoningSuppressesSamplers ? nil : parameters.temperature),
            max_completion_tokens: maxTokens,
            stream: stream,
            top_p: (reasoningSuppressesSamplers ? nil : parameters.topPOverride),
            // Forward the raw OpenAI penalties — most upstream OpenAI-
            // compatible providers accept these natively, and stripping
            // them silently was a previous gap that surprised clients.
            frequency_penalty: (reasoningSuppressesSamplers ? nil : parameters.frequencyPenalty),
            presence_penalty: (reasoningSuppressesSamplers ? nil : parameters.presencePenalty),
            stop: nil,
            tools: wireTools,
            tool_choice: wireToolChoice,
            reasoning_effort: effortValue,
            reasoning: (allowsReasoningObject ? effortValue.map { ReasoningConfig(effort: $0) } : nil),
            thinking: thinking,
            modelOptions: parameters.modelOptions,
            veniceParameters: buildVeniceParameters(from: parameters.modelOptions)
        )
        request.anthropicReasoning = anthropicReasoning
        request.anthropicAcceptsSamplerKnobs =
            provider.providerType == .anthropic
            ? AnthropicReasoningContract.acceptsSamplerKnobs(anthropicCapabilities) : nil
        request.requestsReasoningSummary =
            Self.requestsReasoningSummary(providerType: provider.providerType, host: provider.host, model: model)


        // Ask OpenAI Chat-Completions upstreams to emit a final `usage` chunk so
        // the streaming path can report real completion tokens (the parser
        // captures it; `dispatchFinal` surfaces it as a stats hint). Only for
        // streaming requests to providers we know honor it — the non-streaming
        // path already gets `usage` in its single JSON response, and other
        // provider shapes (router/Anthropic/Gemini/Responses) are excluded.
        if stream, Self.requestsStreamUsageOptions(providerType: provider.providerType) {
            request.streamOptions = StreamOptions(include_usage: true)
        }
        // Local-only key used to keep Codex Responses Lite affinity stable
        // across every turn in the same Osaurus conversation. The actual wire
        // value is a provider-compatible UUIDv7 generated by the service.
        if provider.providerType == .openAICodex,
            let sessionId = parameters.sessionId, !sessionId.isEmpty
        {
            request.codexSessionKey = sessionId
        }
        // OpenCode (Zen / Go) rejects requests without `x-opencode-session`
        // with HTTP 400 "cannot be routed efficiently". Keep the key
        // conversation-scoped so every turn lands on the same upstream shard.
        if Self.isOpenCodeHost(provider.host),
            let sessionId = parameters.sessionId, !sessionId.isEmpty
        {
            request.opencodeSessionKey = sessionId
        }
        // Session-scoped prompt-cache routing hint for OpenAI-keyed caches
        // (genuine OpenAI, Azure, OpenRouter).
        // The chat surface already threads a stable per-conversation
        // `session_id`; scoping the key to it keeps one conversation's turns
        // (including agent-loop tool rounds) on one cache shard without
        // coupling unrelated sessions.
        if let sessionId = parameters.sessionId, !sessionId.isEmpty,
            Self.supportsPromptCacheKey(providerType: provider.providerType, host: provider.host)
        {
            request.promptCacheKey = Self.promptCacheKey(forSession: sessionId)
        }
        // OpenRouter sticky routing: pin the conversation to one upstream
        // replica so its passthrough prompt cache can hit turn-over-turn.
        if provider.providerType == .openaiLegacy, Self.isOpenRouterHost(provider.host),
            let sessionId = parameters.sessionId, !sessionId.isEmpty
        {
            request.openRouterSessionId = sessionId
        }
        // Parameter fidelity: forward the caller's deterministic seed and JSON
        // mode instead of silently dropping them. Standard OpenAI fields on
        // the chat-completions wire; Gemini remaps them in `toGeminiRequest`;
        // Anthropic has no json_object equivalent — its `output_config.format`
        // requires a strict json_schema, which schema-free json_object mode
        // can't provide (documented in docs/REMOTE_PROVIDERS.md). A
        // `responseSchema` (workflow nodes) maps onto every wire, Anthropic
        // included.
        // Canonical signed Int seeds use a UInt64 bit pattern in the local
        // sampler. Recover that same signed value on remote wires (including -1).
        let gatesOpenAISamplerExtensions =
            (provider.providerType == .openaiLegacy
                || provider.providerType == .openResponses
                || provider.providerType == .azureOpenAI)
            && !RemoteReasoningPolicy.supportsExtendedOpenAISamplers(
                providerType: provider.providerType,
                host: provider.host
            )
        request.seed = parameters.seed.map { Int(truncatingIfNeeded: $0) }
        request.repetition_penalty = gatesOpenAISamplerExtensions ? nil : parameters.repetitionPenalty
        if let schema = parameters.responseSchema {
            request.response_format = .jsonSchema(schema)
        } else if let format = parameters.responsesProviderOptions?.text?.format {
            request.response_format = ResponseFormat(type: format.type, json_schema: format.schema.map {
                ResponseJSONSchema(name: format.name ?? "", description: format.description, schema: $0, strict: format.strict)
            })
        } else if parameters.jsonMode {
            request.response_format = ResponseFormat(type: "json_object")
        }
        request.responsesProviderOptions = parameters.responsesProviderOptions
        request.top_k = gatesOpenAISamplerExtensions ? nil : parameters.topKOverride
        request.min_p = gatesOpenAISamplerExtensions ? nil : parameters.minPOverride
        var kwargs = toggleControls.templateKwargs?.mapValues(JSONValue.bool) ?? [:]
        kwargs.merge(parameters.templateKwargs ?? [:]) { _, explicit in explicit }
        // Match local dispatch precedence when both representations exist.
        if let disabled = parameters.modelOptions["disableThinking"]?.boolValue {
            for key in ["enable_thinking", "thinking"] where kwargs[key] != nil {
                kwargs[key] = .bool(!disabled)
            }
        }
        if kwargs["reasoning_effort"] != nil, let effortValue {
            kwargs["reasoning_effort"] = .string(effortValue)
        }
        request.chat_template_kwargs = (gatesOpenAISamplerExtensions || kwargs.isEmpty) ? nil : kwargs
        return request
    }

    /// Extract Venice-specific parameters from model options when the provider is Venice AI.
    /// Returns nil for non-Venice providers or when all values are defaults.
    private func buildVeniceParameters(from options: [String: ModelOptionValue]) -> VeniceParameters? {
        guard provider.host.contains("venice.ai") else { return nil }

        let webSearch = options["enableWebSearch"]?.stringValue
        let disableThinking = options["disableThinking"]?.boolValue
        let includeSystemPrompt = options["includeVeniceSystemPrompt"]?.boolValue

        let hasNonDefaults =
            (webSearch != nil && webSearch != "off")
            || disableThinking != nil
            || includeSystemPrompt == false
        guard hasNonDefaults else { return nil }

        return VeniceParameters(
            enable_web_search: (webSearch != nil && webSearch != "off") ? webSearch : nil,
            disable_thinking: disableThinking,
            include_venice_system_prompt: includeSystemPrompt == false ? false : nil
        )
    }

    /// The sign-in session the current request uses: the agent's own, else
    /// the provider's default. Nil is the primary sign-in, whose tokens are
    /// `cachedOAuthTokens`.
    private func oauthSession() -> UUID? {
        SignInSessionResolver.currentSession(for: .modelProvider(provider.id))?.keychainSession
    }

    /// Other sessions are read from the Keychain on every request, so a
    /// session signed in again is picked up without rebuilding the service.
    private func oauthTokens(session: UUID?) async -> RemoteProviderOAuthTokens? {
        guard let session else { return cachedOAuthTokens }
        let providerId = provider.id
        return await RemoteProviderKeychain.runOffCooperativeExecutor {
            RemoteProviderKeychain.getOAuthTokens(for: providerId, session: session)
        }
    }

    private func storeOAuthTokens(_ tokens: RemoteProviderOAuthTokens, session: UUID?) async {
        let providerId = provider.id
        guard let session else {
            cachedOAuthTokens = tokens
            await RemoteProviderKeychain.saveOAuthTokensOffMainActor(tokens, for: providerId)
            return
        }
        _ = await RemoteProviderKeychain.runOffCooperativeExecutor {
            RemoteProviderKeychain.saveOAuthTokens(tokens, for: providerId, session: session)
        }
    }

    private func refreshCodexOAuthIfNeeded() async throws {
        guard provider.authType == .openAICodexOAuth else { return }
        let session = oauthSession()
        guard let tokens = await oauthTokens(session: session) else {
            throw OpenAICodexOAuthError.missingSignInTokens
        }
        guard tokens.isExpired else { return }

        let refreshed: RemoteProviderOAuthTokens
        do {
            refreshed = try await OpenAICodexOAuthService.refresh(tokens)
        } catch {
            notifyManagerIfPermanentOAuthFailure(error, session: session)
            throw error
        }
        await storeOAuthTokens(refreshed, session: session)
    }

    /// A mid-chat token refresh that fails with a *permanent* auth error
    /// (`invalid_grant` / 401) means every future request is doomed until the
    /// user signs in again. Tell the manager so it clears the dead tokens and
    /// flips the durable `requiresAuth` state, rather than leaving a
    /// connected-looking provider that errors on every turn. Another
    /// session only loses its own tokens; the provider stays connected.
    private func notifyManagerIfPermanentOAuthFailure(_ error: Error, session: UUID?) {
        guard RemoteProviderManager.isPermanentOAuthFailure(error) else { return }
        let providerId = provider.id
        guard let session else {
            Task { @MainActor in
                RemoteProviderManager.shared.handlePermanentOAuthFailure(providerId: providerId)
            }
            return
        }
        _ = RemoteProviderKeychain.deleteOAuthTokens(for: providerId, session: session)
        Task { @MainActor in
            NotificationCenter.default.post(name: .signInSessionsDidChange, object: nil)
        }
    }

    private func codexOAuthHeaders() async throws -> [String: String] {
        guard let tokens = await oauthTokens(session: oauthSession()) else {
            throw OpenAICodexOAuthError.missingSignInTokens
        }
        // The Codex backend routes some models (e.g. gpt-5.6-luna) by
        // originator + User-Agent identity; without a Codex CLI-style user
        // agent the request resolves to a missing internal engine and fails
        // with HTTP 404 "Model not found" (openai/codex#31967).
        return [
            "Authorization": "Bearer \(tokens.accessToken)",
            "chatgpt-account-id": tokens.accountId,
            "OpenAI-Beta": "responses=experimental",
            "originator": "codex_cli_rs",
            "User-Agent": OpenAICodexOAuthService.codexUserAgent(),
        ]
    }

    /// Identity and affinity headers required by Codex Responses Lite.
    /// `version` and the internal Lite marker match the pinned codex-rs wire
    /// contract. Legacy Codex models must not receive these headers.
    static func codexResponsesLiteHeaders(sessionId: String) -> [String: String] {
        [
            "session-id": sessionId,
            "x-session-affinity": sessionId,
            "version": OpenAICodexOAuthService.activeClientVersion,
            "x-openai-internal-codex-responses-lite": "true",
        ]
    }

    private func codexResponsesLiteSessionId(for sourceKey: String?) -> String {
        affinitySessionId(for: sourceKey)
    }

    private func opencodeSessionId(for sourceKey: String?) -> String {
        affinitySessionId(for: sourceKey)
    }

    /// Stable per-conversation wire id for provider affinity headers. Keys
    /// without a source conversation get a fresh id per request.
    private func affinitySessionId(for sourceKey: String?) -> String {
        let key: String
        if let sourceKey, !sourceKey.isEmpty {
            key = sourceKey
        } else {
            key = "request-\(UUID().uuidString)"
        }
        if let existing = codexResponsesLiteSessionIds[key] {
            return existing
        }
        // Bound provider-lifetime state without disturbing active/recent chats.
        if codexResponsesLiteSessionIds.count >= 1_024,
            let oldest = codexResponsesLiteSessionOrder.first
        {
            codexResponsesLiteSessionIds.removeValue(forKey: oldest)
            codexResponsesLiteSessionOrder.removeFirst()
        }
        let generated = Self.makeUUIDv7()
        codexResponsesLiteSessionIds[key] = generated
        codexResponsesLiteSessionOrder.append(key)
        return generated
    }

    /// UUIDv7 layout: 48-bit Unix epoch milliseconds, version nibble 7, and
    /// RFC 4122 variant bits. Codex uses UUIDv7 thread/session identifiers.
    static func makeUUIDv7(now: Date = Date(), randomUUID: UUID = UUID()) -> String {
        var bytes = withUnsafeBytes(of: randomUUID.uuid) { Array($0) }
        let milliseconds = UInt64(max(0, now.timeIntervalSince1970 * 1_000))
        bytes[0] = UInt8((milliseconds >> 40) & 0xff)
        bytes[1] = UInt8((milliseconds >> 32) & 0xff)
        bytes[2] = UInt8((milliseconds >> 24) & 0xff)
        bytes[3] = UInt8((milliseconds >> 16) & 0xff)
        bytes[4] = UInt8((milliseconds >> 8) & 0xff)
        bytes[5] = UInt8(milliseconds & 0xff)
        bytes[6] = (bytes[6] & 0x0f) | 0x70
        bytes[8] = (bytes[8] & 0x3f) | 0x80

        let hex = bytes.map { String(format: "%02x", $0) }
        return [
            hex[0...3].joined(),
            hex[4...5].joined(),
            hex[6...7].joined(),
            hex[8...9].joined(),
            hex[10...15].joined(),
        ].joined(separator: "-")
    }

    private func refreshXAIOAuthIfNeeded() async throws {
        guard provider.authType == .xaiOAuth else { return }
        let session = oauthSession()
        guard let tokens = await oauthTokens(session: session) else {
            throw XAIOAuthError.missingSignInTokens
        }
        guard tokens.isExpired else { return }

        let refreshed: RemoteProviderOAuthTokens
        do {
            refreshed = try await XAIOAuthService.refresh(tokens)
        } catch {
            notifyManagerIfPermanentOAuthFailure(error, session: session)
            throw error
        }
        await storeOAuthTokens(refreshed, session: session)
    }

    private func xaiOAuthHeaders() async throws -> [String: String] {
        guard let tokens = await oauthTokens(session: oauthSession()) else {
            throw XAIOAuthError.missingSignInTokens
        }
        return [
            "Authorization": "Bearer \(tokens.accessToken)"
        ]
    }

    /// Non-streaming `generateContent` fallback for Gemini image models (Nano Banana).
    /// Image models don't support `streamGenerateContent`, so this wraps the
    /// single-shot response in an `AsyncThrowingStream` for the streaming callers.
    private func geminiImageGenerateContent(
        messages: [ChatMessage],
        parameters: GenerationParameters,
        model: String,
        stopSequences: [String],
        tools: [Tool]?,
        toolChoice: ToolChoiceOption?
    ) async throws -> AsyncThrowingStream<String, Error> {
        var request = buildChatRequest(
            messages: messages,
            parameters: parameters,
            model: model,
            stream: false,
            tools: tools,
            toolChoice: toolChoice
        )

        if !stopSequences.isEmpty {
            request.stop = stopSequences
        }

        let urlRequest = try await buildURLRequest(for: request)
        let currentSession = self.session

        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()

        let probe = WireTransportProbe.current

        let producerTask = Task {
            do {
                guard self.beginSessionRequest() else { throw RemoteProviderServiceError.sessionReplaced }
                let data: Data
                let response: URLResponse
                do {
                    (data, response) = try await currentSession.data(for: urlRequest)
                } catch {
                    self.endSessionRequest()
                    throw error
                }
                self.endSessionRequest()
                probe?.replaceResponseBody(data)

                guard let httpResponse = response as? HTTPURLResponse else {
                    continuation.finish(throwing: RemoteProviderServiceError.invalidResponse)
                    return
                }

                if httpResponse.statusCode >= 400 {
                    let errorMessage = String(data: data, encoding: .utf8) ?? "Unknown error"
                    continuation.finish(
                        throwing: RemoteProviderServiceError.requestFailed(
                            "HTTP \(httpResponse.statusCode): \(errorMessage)"
                        )
                    )
                    return
                }

                let geminiResponse = try JSONDecoder().decode(
                    GeminiGenerateContentResponse.self,
                    from: data
                )

                if let parts = geminiResponse.candidates?.first?.content?.parts {
                    var pendingToolCalls: [ServiceToolInvocation] = []

                    for part in parts {
                        if part.thought == true {
                            if case .text(let thoughtText) = part.content, !thoughtText.isEmpty {
                                continuation.yield(StreamingReasoningHint.encode(thoughtText))
                            }
                            continue
                        }

                        switch part.content {
                        case .text(let text):
                            if !text.isEmpty {
                                continuation.yield(Self.encodeTextWithSignature(text, signature: part.thoughtSignature))
                            }
                        case .inlineData(let imageData):
                            continuation.yield(Self.imageMarkdown(imageData, thoughtSignature: part.thoughtSignature))
                        case .functionCall(let funcCall):
                            // Gemini can return several functionCall parts in
                            // one candidate (parallel calling) — keep them all.
                            pendingToolCalls.append(
                                ServiceToolInvocation(
                                    toolName: funcCall.name,
                                    jsonArguments: Self.geminiArgsJSON(from: funcCall.args),
                                    toolCallId: Self.geminiToolCallId(),
                                    geminiThoughtSignature: funcCall.thoughtSignature
                                )
                            )
                        case .functionResponse:
                            break
                        }
                    }

                    if !pendingToolCalls.isEmpty {
                        continuation.finish(throwing: Self.toolInvocationFinishError(pendingToolCalls))
                        return
                    }
                }

                continuation.finish()
            } catch {
                if Task.isCancelled {
                    continuation.finish()
                } else {
                    continuation.finish(throwing: error)
                }
            }
        }

        continuation.onTermination = { @Sendable _ in
            producerTask.cancel()
        }

        return stream
    }

    /// Build a URLRequest for the chat completions endpoint.
    ///
    /// `internal` (not `private`) so tests can assert it directly.
    func buildURLRequest(for request: RemoteChatRequest, providerTypeOverride: RemoteProviderType? = nil) async throws -> URLRequest {
        let url: URL
        let requestProviderType = providerTypeOverride ?? Self.effectiveRequestProviderType(
            configuredProviderType: provider.providerType,
            request: request
        )
        try request.validateSamplingExtensions(for: requestProviderType)
        if requestProviderType != .openResponses && requestProviderType != .openAICodex {
            try RemoteResponsesCapabilityFallback.validatePortableOptions(request.responsesProviderOptions, providerType: requestProviderType)
        }
        let usesCodexResponsesLite =
            requestProviderType == .openAICodex
            && OpenAICodexOAuthService.usesResponsesLite(modelId: request.model)
        let codexSessionId: String?
        if requestProviderType == .openAICodex {
            codexSessionId = self.codexResponsesLiteSessionId(for: request.codexSessionKey)
        } else {
            codexSessionId = nil
        }
        let opencodeSessionId: String? =
            Self.isOpenCodeHost(provider.host)
            ? self.opencodeSessionId(for: request.opencodeSessionKey) : nil


        if requestProviderType == .gemini {
            // Gemini uses model-in-URL pattern: /models/{model}:generateContent or :streamGenerateContent
            let action = request.stream ? "streamGenerateContent" : "generateContent"
            // Validate the model segment before interpolating into the
            // URL path. Previously a model name with spaces (e.g. the user
            // typing "gemini 3.1 flash lite preview" as the model ID) flowed
            // unsanitized into URL construction, and `URL(string:)` on
            // the final string would return nil → the caller saw an
            // opaque "invalidURL" throw. We explicitly surface the
            // validation error so the user sees *which* character is
            // rejected. See issue #858.
            //
            // Allowed chars cover:
            // - standard model IDs: `gemini-3.8-flash`, `gemini-nano-banana-2.1`
            // - tuned models: `tunedModels/my-tuned-model`
            // - Google's path-parent syntax: `models/foo/bar` (rare)
            // Disallowed: whitespace, colons (reserved for the action
            // suffix we append), `?` / `&` (query markers), other
            // URL-unsafe chars that would silently corrupt the path.
            let trimmedModel = request.model.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedModel.isEmpty {
                throw RemoteProviderServiceError.requestFailed(
                    "Gemini model name is empty. Set a model ID like 'gemini-3.8-flash' in provider settings."
                )
            }
            let allowed = CharacterSet(
                charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._/"
            )
            if trimmedModel.unicodeScalars.contains(where: { !allowed.contains($0) }) {
                throw RemoteProviderServiceError.requestFailed(
                    "Invalid Gemini model name '\(trimmedModel)': only letters, digits, '-', '_', '.', and '/' are allowed. Check provider settings."
                )
            }
            // `/` is allowed for legitimate parents (`tunedModels/…`,
            // `models/…`), but a `..` segment would walk out of the
            // `/models/` base and hit an unintended endpoint. Reject any
            // relative-traversal segment explicitly.
            let modelSegments = trimmedModel.split(separator: "/", omittingEmptySubsequences: false)
            if modelSegments.contains("..") || modelSegments.contains(".") {
                throw RemoteProviderServiceError.requestFailed(
                    "Invalid Gemini model name '\(trimmedModel)': path traversal segments ('.'/'..') are not allowed. Check provider settings."
                )
            }
            let endpoint = "/models/\(trimmedModel):\(action)"
            guard let geminiURL = provider.url(for: endpoint) else {
                throw RemoteProviderServiceError.invalidURL
            }
            if request.stream {
                // Append ?alt=sse for SSE-formatted streaming
                guard var components = URLComponents(url: geminiURL, resolvingAgainstBaseURL: false) else {
                    throw RemoteProviderServiceError.invalidURL
                }
                components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: "alt", value: "sse")]
                guard let sseURL = components.url else {
                    throw RemoteProviderServiceError.invalidURL
                }
                url = sseURL
            } else {
                url = geminiURL
            }
        } else {
            let endpoint = requestProviderType.chatEndpoint
            guard let standardURL = provider.url(for: endpoint) else {
                throw RemoteProviderServiceError.invalidURL
            }
            url = standardURL
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")

        if Self.isImageCapableModel(request.model) {
            urlRequest.timeoutInterval =
                provider.disableTimeout
                ? RemoteProvider.unboundedTimeout
                : max(provider.timeout, Self.imageModelMinTimeout)
        }

        // Set Accept header based on streaming mode
        if request.stream {
            urlRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        } else {
            urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        }

        var headers: [String: String]
        if provider.authType == .openAICodexOAuth {
            let oauthHeaders = try await codexOAuthHeaders()
            if usesCodexResponsesLite, let codexSessionId {
                headers = oauthHeaders.merging(
                    Self.codexResponsesLiteHeaders(sessionId: codexSessionId)
                ) { _, lite in lite }
            } else {
                headers = oauthHeaders
            }
        } else if provider.authType == .xaiOAuth {
            // Merge the refreshed Bearer over the cached headers so any
            // user-supplied custom headers still apply.
            headers = cachedHeaders.merging(try await xaiOAuthHeaders()) { _, new in new }
        } else {
            // Headers are resolved once at service creation time (on @MainActor)
            // to avoid Keychain access issues from the actor's background executor.
            headers = cachedHeaders
        }
        if let opencodeSessionId {
            // User-supplied custom headers keep precedence (case-insensitive).
            let alreadySet = headers.keys.contains {
                $0.caseInsensitiveCompare("x-opencode-session") == .orderedSame
            }
            if !alreadySet {
                headers.merge(Self.opencodeSessionHeaders(sessionId: opencodeSessionId)) { existing, _ in existing }
            }
        }
        for (key, value) in headers where Self.isSafeHeader(name: key, value: value) {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }

        // Canonical (sorted-keys) encoder. Remote prompt-prefix caches
        // (ds4, vLLM, sglang, Anthropic prompt cache, ...) hash the
        // rendered prompt — including inlined tool schemas — byte for
        // byte; see `JSONDeterminism.swift` / `docs/JSON_DETERMINISM.md`.
        // Compact output: sorted keys are what cache determinism needs;
        // pretty-printing only inflated every request body (up to ~30% on
        // tool-heavy payloads) for zero wire benefit.
        let encoder = JSONEncoder.osaurusCanonical(prettyPrinted: false)

        if (requestProviderType == .anthropic || requestProviderType == .gemini
            || requestProviderType == .openAICodex),
            request.chat_template_kwargs?.isEmpty == false
        {
            throw RemoteProviderServiceError.unsupportedParameter(
                "This provider protocol cannot represent chat_template_kwargs. Use an OpenAI-compatible or compatible Responses endpoint."
            )
        }
        if (requestProviderType == .anthropic || requestProviderType == .gemini), request.min_p != nil {
            throw RemoteProviderServiceError.unsupportedParameter("This provider protocol cannot represent min_p.")
        }
        if requestProviderType == .openAICodex, request.top_k != nil || request.min_p != nil {
            throw RemoteProviderServiceError.unsupportedParameter("This provider protocol cannot represent top_k or min_p.")
        }
        var bodyData: Data
        switch requestProviderType {
        case .anthropic:
            try Self.rejectDroppedMediaInputs(in: request.messages, wireName: "Anthropic")
            let anthropicRequest = request.toAnthropicRequest()
            bodyData = try encoder.encode(anthropicRequest)
        case .openResponses:
            var outbound = request
            outbound.messages = ToolResultMediaBridge.hoistingToolImagesToUserMessages(outbound.messages)
            var openResponsesRequest = try outbound.toOpenResponsesRequest()
            if !RemoteReasoningPolicy.supportsExtendedOpenAISamplers(
                providerType: requestProviderType,
                host: provider.host
            ) {
                openResponsesRequest.top_k = nil
                openResponsesRequest.min_p = nil
                openResponsesRequest.seed = nil
                openResponsesRequest.repetition_penalty = nil
                openResponsesRequest.chat_template_kwargs = nil
            }
            bodyData = try encoder.encode(openResponsesRequest)
        case .openAICodex:
            var outbound = request
            outbound.messages = codexMessagesForCurrentCapabilities(
                ToolResultMediaBridge.hoistingToolImagesToUserMessages(outbound.messages),
                modelId: outbound.model
            )
            bodyData = try outbound.toCodexOpenResponsesRequest().toCodexOAuthPayloadData(
                sessionId: codexSessionId,
                usesResponsesLite: usesCodexResponsesLite
            )
        case .gemini:
            try Self.rejectDroppedMediaInputs(in: request.messages, wireName: "Gemini")
            var outbound = request
            // functionResponse parts are text-only; tool images ride in a
            // following user turn as inline data.
            outbound.messages = ToolResultMediaBridge.hoistingToolImagesToUserMessages(outbound.messages)
            let geminiRequest = outbound.toGeminiRequest()
            bodyData = try encoder.encode(geminiRequest)
        case .openaiLegacy, .azureOpenAI:
            // OpenAI-compat wire. RemoteReasoningPolicy decides how prior-turn
            // reasoning is re-sent: strip (default), keep `reasoning_content`
            // (DeepSeek), or fold it back into `<think>` content (MiniMax).
            var outbound = request
            // Chat Completions rejects image parts on the tool role: hoist
            // tool-result images into a following user message.
            outbound.messages = ToolResultMediaBridge.hoistingToolImagesToUserMessages(outbound.messages)
            let reasoningPolicy = RemoteReasoningPolicy.resolve(
                providerType: requestProviderType,
                host: provider.host,
                model: request.model,
                port: provider.baseURL?.port ?? provider.port
            )
            outbound.messages = reasoningPolicy.transformOutbound(outbound.messages)
            if reasoningPolicy.outbound == .echoCurrentRunAsReasoning {
                encoder.userInfo[.reasoningAsOllamaField] = true
            }
            // Plain OpenAI-compat upstreams enforce tool pairing both ways
            // ("an assistant message with tool_calls must be followed by
            // tool messages" and "a tool message must follow tool_calls").
            // Collapse same-id duplicates, then drop any orphaned half-pair
            // so a trimmed/over-budget history can't 400 — same backstop the
            // router, Anthropic, and Gemini paths already run.
            outbound.messages = Self.enforcingToolUseResultPairing(
                Self.mergingDuplicateToolResults(outbound.messages),
                provider: String(describing: requestProviderType)
            )
            bodyData = try encoder.encode(outbound)
        }
        // Authored `properties` order for tools that declare one (the
        // canonical encoder alphabetized them); still deterministic, and it
        // runs before the router signer hashes the body.
        bodyData = ToolWirePropertyOrder.apply(to: bodyData)
        urlRequest.httpBody = bodyData
        // Wire-verification capture: record the post-scrub bytes
        // BEFORE we hand them to URLSession. Idempotent inside the
        // probe (only the first write wins) so request retries
        // don't stomp the original snapshot. No-op when no probe
        // is set (every non-chatUI path).
        WireTransportProbe.current?.recordRequestBody(bodyData, endpointURL: urlRequest.url)
        return urlRequest
    }

    /// Returns a copy of `messages` with `reasoning_content` cleared.
    /// Delegates to `RemoteReasoningPolicy` (the single source of truth).
    static func strippingReasoningContent(
        from messages: [ChatMessage]
    ) -> [ChatMessage] {
        RemoteReasoningPolicy.strippingReasoning(messages)
    }

    /// Collapse consecutive `tool` messages that share a `tool_call_id` into a
    /// single message. Anthropic — and the Osaurus Router fan-out to Claude —
    /// reject more than one `tool_result` per `tool_use_id` ("each tool_use
    /// must have a single result"). Osaurus intentionally emits extra same-id
    /// `tool` turns to carry transient `[System Notice]` feedback (KV-cache
    /// stable; see `AgentToolLoop.appendingTransientNotices`), so the duplicates
    /// are merged here at the remote wire boundary — concatenating their text so
    /// the model still reads the notice — and never in local history.
    ///
    /// The Anthropic and Gemini wire converters translate only text and image
    /// content parts; audio (`input_audio`) and video (`video_url`) parts have
    /// no mapping and were previously dropped without a trace — the model
    /// answered as if the attachment never existed. Reject with a typed error
    /// instead so the caller learns the modality is unsupported on this route.
    static func rejectDroppedMediaInputs(in messages: [ChatMessage], wireName: String) throws {
        for message in messages {
            guard let parts = message.contentParts else { continue }
            for part in parts {
                switch part {
                case .audioInput:
                    throw RemoteProviderServiceError.unsupportedParameter(
                        "Audio input is not supported on the \(wireName) provider route. Remove the audio attachment or use a provider/model that accepts audio."
                    )
                case .videoUrl:
                    throw RemoteProviderServiceError.unsupportedParameter(
                        "Video input is not supported on the \(wireName) provider route. Remove the video attachment or use a provider/model that accepts video."
                    )
                case .text, .imageUrl:
                    continue
                }
            }
        }
    }

    /// Only adjacent same-id results within one run of consecutive `tool`
    /// messages merge; distinct ids in a parallel batch stay separate and the
    /// order is preserved, so Anthropic's "result immediately follows the
    /// tool_use" ordering is never disturbed.
    static func mergingDuplicateToolResults(_ messages: [ChatMessage]) -> [ChatMessage] {
        var result: [ChatMessage] = []
        result.reserveCapacity(messages.count)
        // Output index of each tool result seen in the CURRENT consecutive run,
        // keyed by tool_call_id. Cleared whenever a non-tool message (or a tool
        // message with no id) breaks the run.
        var indexByCallId: [String: Int] = [:]

        for message in messages {
            guard message.role.lowercased() == "tool",
                let callId = message.tool_call_id
            else {
                indexByCallId.removeAll(keepingCapacity: true)
                result.append(message)
                continue
            }

            if let existingIndex = indexByCallId[callId] {
                let base = result[existingIndex]
                result[existingIndex] = ChatMessage(
                    role: base.role,
                    content: concatenatedToolContent(base.content, message.content),
                    tool_calls: base.tool_calls,
                    tool_call_id: base.tool_call_id,
                    reasoning_content: base.reasoning_content,
                    reasoning_item_id: base.reasoning_item_id,
                    reasoning_encrypted: base.reasoning_encrypted,
                    responses_output_items: base.responses_output_items,
                    anthropic_thinking_blocks: base.anthropic_thinking_blocks
                )
            } else {
                indexByCallId[callId] = result.count
                result.append(message)
            }
        }
        return result
    }

    private static func concatenatedToolContent(_ first: String?, _ second: String?) -> String? {
        switch (first, second) {
        case let (first?, second?):
            if first.isEmpty { return second }
            if second.isEmpty { return first }
            return first + "\n\n" + second
        case let (first?, nil):
            return first
        case let (nil, second?):
            return second
        case (nil, nil):
            return nil
        }
    }

    /// True when `text` has at least one non-whitespace character. Anthropic
    /// rejects content blocks that are empty OR whitespace-only ("text content
    /// blocks must contain non-whitespace text"), so the assistant text block
    /// and the empty-`tool_result` placeholder gate on this rather than
    /// `isEmpty` alone — a lone `" "` would still trip the 400.
    static func hasMeaningfulText(_ text: String?) -> Bool {
        guard let text else { return false }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Translate an OpenAI-style `image_url` value (a `data:` URI or a plain
    /// http(s) URL) into an Anthropic image content block. Returns nil for
    /// malformed URIs so a bad part degrades to "image omitted" rather than a
    /// provider 400.
    static func anthropicImageBlock(fromImageUrl url: String) -> AnthropicImageBlock? {
        if url.hasPrefix("data:") {
            let afterScheme = url.dropFirst("data:".count)
            guard let commaIndex = afterScheme.firstIndex(of: ",") else { return nil }
            // Header is e.g. "image/png;base64".
            let header = afterScheme[..<commaIndex]
            let mediaType = header.split(separator: ";").first.map(String.init) ?? "image/png"
            let base64 = String(afterScheme[afterScheme.index(after: commaIndex)...])
            guard !base64.isEmpty else { return nil }
            return AnthropicImageBlock(
                type: "image",
                source: .init(type: "base64", media_type: mediaType, data: base64, url: nil)
            )
        }
        if url.hasPrefix("http://") || url.hasPrefix("https://") {
            return AnthropicImageBlock(
                type: "image",
                source: .init(type: "url", media_type: nil, data: nil, url: url)
            )
        }
        return nil
    }

    /// The non-whitespace placeholder a truthful empty/nil tool result rides
    /// as. Anthropic and OpenAI Responses both reject empty/whitespace-only
    /// tool output, yet the result must still be emitted to keep its
    /// `tool_use`/`function_call` paired — so an empty result carries this
    /// marker rather than being dropped or fabricated.
    static let emptyToolResultMarker = "(no output)"

    /// Wire text for a tool result: the content when it carries non-whitespace
    /// text, else `emptyToolResultMarker`. Centralizes the empty → marker rule
    /// the Anthropic and Responses encoders share.
    static func toolResultText(_ content: String?) -> String {
        guard hasMeaningfulText(content), let content else { return emptyToolResultMarker }
        return content
    }

    /// Enforce Anthropic's "every `tool_use` is immediately answered by a
    /// matching `tool_result`" invariant at the wire boundary. History
    /// trimming (`ContextBudgetManager`) is the root-cause fix, but a full
    /// context window can still hand us a half-pair; emitting it trips the
    /// HTTP 400 "tool_use ids were found without tool_result blocks
    /// immediately after". This single forward pass repairs orphans by
    /// TRUTHFUL REMOVAL — never by synthesizing tool output (see AGENTS.md):
    ///
    /// - For an `assistant` turn with `tool_calls`, only the calls whose id
    ///   has a matching `tool` result in the immediately-following run of
    ///   tool messages survive; the assistant is re-emitted with exactly
    ///   those calls. If none survive, the assistant is kept only when it
    ///   still carries visible text (tool_calls dropped), else removed.
    /// - A `tool` result whose id isn't claimed by the preceding assistant's
    ///   surviving calls is dropped (orphan result).
    /// - Parallel-tool batches and message order are preserved. Run
    ///   `mergingDuplicateToolResults` FIRST so notice-ride duplicates are
    ///   collapsed into the real result before pairing is judged.
    static func enforcingToolUseResultPairing(
        _ messages: [ChatMessage],
        provider: String = "remote"
    ) -> [ChatMessage] {
        // Re-wrap an assistant turn with a new content/tool_calls pair while
        // carrying its reasoning fields through unchanged.
        func reassembledAssistant(
            _ source: ChatMessage,
            content: String?,
            toolCalls: [ToolCall]?
        ) -> ChatMessage {
            ChatMessage(
                role: source.role,
                content: content,
                tool_calls: toolCalls,
                tool_call_id: source.tool_call_id,
                reasoning_content: source.reasoning_content,
                reasoning_item_id: source.reasoning_item_id,
                reasoning_encrypted: source.reasoning_encrypted,
                responses_output_items: source.responses_output_items,
                anthropic_thinking_blocks: source.anthropic_thinking_blocks
            )
        }

        var result: [ChatMessage] = []
        result.reserveCapacity(messages.count)
        // Diagnostics: count truthful removals so a full-context 400 leaves a
        // breadcrumb in the log instead of a silent repair.
        var droppedToolUse = 0
        var droppedToolResult = 0

        var index = 0
        while index < messages.count {
            let message = messages[index]
            let role = message.role.lowercased()

            // Only an assistant turn that actually requested tools opens a
            // tool_use/tool_result run; everything else is judged on its own.
            guard role == "assistant", let toolCalls = message.tool_calls, !toolCalls.isEmpty else {
                // A `tool` result with no preceding tool_use to claim it is an
                // orphan (its assistant was trimmed away) — drop it. Anything
                // else passes through untouched.
                if role != "tool" {
                    result.append(message)
                } else {
                    droppedToolResult += 1
                }
                index += 1
                continue
            }

            // A TRAILING assistant tool-call turn has no results yet because
            // they simply haven't been appended — it's the latest turn, not a
            // trimmed-away middle orphan (the reported 400 was messages.78 of
            // 128k, deep in the middle). Keep it verbatim: dropping it would
            // discard the model's pending tool request and break the
            // established "keep trailing assistant tool_call turn" contract.
            if index == messages.count - 1 {
                result.append(message)
                break
            }

            // Gather the contiguous run of tool results answering this turn,
            // recording which tool_call_ids actually came back.
            var runEnd = index + 1
            var answeredCallIds = Set<String>()
            while runEnd < messages.count, messages[runEnd].role.lowercased() == "tool" {
                if let callId = messages[runEnd].tool_call_id {
                    answeredCallIds.insert(callId)
                }
                runEnd += 1
            }

            let keptCalls = toolCalls.filter { answeredCallIds.contains($0.id) }
            let keptCallIds = Set(keptCalls.map(\.id))
            droppedToolUse += toolCalls.count - keptCalls.count

            if keptCalls.count == toolCalls.count {
                // Every call is answered — keep the turn (and its carriers) verbatim.
                result.append(message)
            } else if !keptCalls.isEmpty {
                result.append(reassembledAssistant(message, content: message.content, toolCalls: keptCalls))
            } else if let content = message.content, hasMeaningfulText(content) {
                // No call survived but the turn still said something — keep the
                // text, drop the now-unanswerable tool_calls. Whitespace-only
                // content counts as nothing (Anthropic rejects it), so such a
                // turn falls through and is dropped entirely below.
                result.append(reassembledAssistant(message, content: content, toolCalls: nil))
            }
            // else: empty assistant with no surviving calls — drop entirely.

            // Re-emit the run's results in order, keeping only those that
            // answer a surviving call (drops orphan results in the batch).
            for resultIndex in (index + 1) ..< runEnd {
                let toolMessage = messages[resultIndex]
                if let callId = toolMessage.tool_call_id, keptCallIds.contains(callId) {
                    result.append(toolMessage)
                } else {
                    droppedToolResult += 1
                }
            }

            index = runEnd
        }

        if droppedToolUse > 0 || droppedToolResult > 0 {
            wirePairingLogger.warning(
                """
                Repaired tool_use/tool_result pairing before \(provider, privacy: .public) encode: \
                dropped \(droppedToolUse, privacy: .public) orphan tool_use, \
                \(droppedToolResult, privacy: .public) orphan tool_result (truthful removal)
                """
            )
        }
        return result
    }

    /// Once a route has explicitly rejected image-bearing user content for a
    /// model, collapse those historical turns to text on later requests. The
    /// visible notice makes the removal truthful while preserving the user's
    /// text and all non-user protocol messages exactly.
    static func messagesFlatteningRejectedImageInput(
        _ messages: [ChatMessage],
        routeName: String
    ) -> [ChatMessage] {
        messages.map { message in
            guard message.role.lowercased() == "user", !message.imageUrls.isEmpty else {
                return message
            }
            let notice = "[Osaurus: image removed — rejected by \(routeName)]"
            let base = hasMeaningfulText(message.content) ? (message.content ?? "") : ""
            let flattened = base.isEmpty ? notice : base + "\n\n" + notice
            return ChatMessage(
                role: message.role,
                content: flattened,
                tool_calls: message.tool_calls,
                tool_call_id: message.tool_call_id,
                reasoning_content: message.reasoning_content,
                reasoning_item_id: message.reasoning_item_id,
                reasoning_encrypted: message.reasoning_encrypted
            )
        }
    }

    /// "1 image", "2 images and 1 audio attachment" — compact removal summary
    /// for the wire notice and log line.
    private static func removedMediaSummary(_ kinds: [String]) -> String {
        var counts: [String: Int] = [:]
        for kind in kinds { counts[kind, default: 0] += 1 }
        let parts = counts.sorted { $0.key < $1.key }.map { kind, count in
            "\(count) \(kind) attachment\(count == 1 ? "" : "s")"
        }
        return parts.joined(separator: " and ")
    }

    /// Parse response based on provider type
    static func parseResponse(
        _ data: Data,
        providerType: RemoteProviderType
    ) throws -> (content: String?, toolCalls: [ToolCall]?) {
        switch providerType {
        case .anthropic:
            let response = try JSONDecoder().decode(AnthropicMessagesResponse.self, from: data)
            // Same prompt-caching telemetry as the streaming `message_start`
            // handler, for the non-streaming path.
            debugLog(
                "[Cache][Anthropic] input=\(response.usage.input_tokens)"
                    + " cacheRead=\(response.usage.cache_read_input_tokens ?? 0)"
                    + " cacheWrite=\(response.usage.cache_creation_input_tokens ?? 0)"
            )
            var textContent = ""
            var toolCalls: [ToolCall] = []

            for block in response.content {
                switch block {
                case .text(_, let text):
                    textContent += text
                case .thinking, .redactedThinking:
                    continue
                case .toolUse(_, let id, let name, let input):
                    // Sorted keys: replayed into next-turn
                    // `tool_calls[].function.arguments`.
                    let argsData = try? JSONSerialization.data(
                        withJSONObject: input.mapValues { $0.value },
                        options: .osaurusCanonical
                    )
                    let argsString = argsData.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                    toolCalls.append(
                        ToolCall(
                            id: id,
                            type: "function",
                            function: ToolCallFunction(name: name, arguments: argsString)
                        )
                    )
                }
            }

            return (textContent.isEmpty ? nil : textContent, toolCalls.isEmpty ? nil : toolCalls)

        case .openaiLegacy, .azureOpenAI:
            return try Self.parseOpenAICompatibleChatCompletion(data)

        case .openResponses, .openAICodex:
            let response = try JSONDecoder().decode(OpenResponsesResponse.self, from: data)
            if response.status == .failed {
                throw RemoteProviderServiceError.requestFailed(
                    "OpenAI Responses request failed: "
                        + (response.error?.message
                            ?? "no error message was provided")
                )
            }
            var textContent = ""
            var toolCalls: [ToolCall] = []

            for item in response.output {
                switch item {
                case .message(let message):
                    for content in message.content {
                        switch content {
                        case .outputText(let text):
                            textContent += text.text
                        case .refusal(let refusal):
                            throw RemoteProviderServiceError.requestFailed(
                                "OpenAI refused this request: \(refusal.refusal)"
                            )
                        }
                    }
                case .functionCall(let funcCall):
                    toolCalls.append(
                        ToolCall(
                            id: funcCall.call_id,
                            type: "function",
                            function: ToolCallFunction(name: funcCall.name, arguments: funcCall.arguments)
                        )
                    )
                case .raw:
                    // The original provider JSON is retained by the native
                    // output-Item hint; no invented visible text projection.
                    continue
                case .reasoning:
                    // Reasoning summary text is forwarded via
                    // `StreamingReasoningHint` on the streaming path; in
                    // the non-streaming aggregation we drop it (no
                    // `reasoning_content` field on `ChatMessage`).
                    continue
                }
            }

            return (textContent.isEmpty ? nil : textContent, toolCalls.isEmpty ? nil : toolCalls)

        case .gemini:
            let response = try JSONDecoder().decode(GeminiGenerateContentResponse.self, from: data)
            var textContent = ""
            var toolCalls: [ToolCall] = []

            if let parts = response.candidates?.first?.content?.parts {
                for part in parts {
                    if part.thought == true { continue }

                    switch part.content {
                    case .text(let text):
                        textContent += Self.encodeTextWithSignature(text, signature: part.thoughtSignature)
                    case .functionCall(let funcCall):
                        toolCalls.append(
                            ToolCall(
                                id: Self.geminiToolCallId(),
                                type: "function",
                                function: ToolCallFunction(
                                    name: funcCall.name,
                                    arguments: Self.geminiArgsJSON(from: funcCall.args)
                                ),
                                geminiThoughtSignature: funcCall.thoughtSignature
                            )
                        )
                    case .inlineData(let imageData):
                        textContent += Self.imageMarkdown(imageData, thoughtSignature: part.thoughtSignature)
                    case .functionResponse:
                        break  // Not expected in responses from model
                    }
                }
            }

            return (textContent.isEmpty ? nil : textContent, toolCalls.isEmpty ? nil : toolCalls)

        }
    }

    static func parseOpenAICompatibleChatCompletion(
        _ data: Data
    ) throws -> (content: String?, toolCalls: [ToolCall]?) {
        let response = try JSONDecoder().decode(ChatCompletionResponse.self, from: data)
        let message = response.choices.first?.message
        return (message?.content, message?.tool_calls)
    }

    // MARK: - Thought-Signature Round-Trip Helpers

    /// Embed a thought-signature in text via invisible ZWS delimiters: `\u{200B}ts:SIG\u{200B}`.
    static func encodeTextWithSignature(_ text: String, signature: String?) -> String {
        guard let sig = signature else { return text }
        return "\u{200B}ts:\(sig)\u{200B}" + text
    }

    /// Build markdown for an inline image, embedding the thought-signature in the alt text.
    ///
    /// Both SVG and raster inline parts are persisted to `OsaurusPaths.generatedImages()`
    /// so Chat never streams or stores multi-megabyte base64 strings inside `turn.content`:
    /// - For `image/svg+xml` (returned by Nano Banana 3 `SVG_LAYERING` alongside a flattened
    ///   PNG preview), macOS `NSImage(data:)` cannot decode SVG data URIs, so emit a clickable
    ///   file link (falling back to a fenced `svg` block if persistence fails).
    /// - For raster images (`image/png`, `image/jpeg`, `image/webp`), persist to disk and emit
    ///   a compact `![image|ts:...](file:///...)` image line that `NativeMarkdownView` loads off
    ///   the main thread and `extractInlineImages` round-trips back into `GeminiInlineData`.
    static func imageMarkdown(_ data: GeminiInlineData, thoughtSignature: String?) -> String {
        let lowerMime = data.mimeType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowerMime.hasPrefix("image/svg+xml") {
            let prefix = thoughtSignature.map { "\u{200B}ts:\($0)\u{200B}" } ?? ""
            if let svgBytes = Data(base64Encoded: data.data, options: .ignoreUnknownCharacters), !svgBytes.isEmpty {
                let directory = OsaurusPaths.generatedImages()
                let filename = "gemini-layered-\(UUID().uuidString.lowercased()).svg"
                let fileURL = directory.appendingPathComponent(filename)
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try svgBytes.write(to: fileURL, options: .atomic)
                    return "\n\n\(prefix)[Download Layered SVG (\(filename))](\(fileURL.absoluteString))\n\n"
                } catch {
                    if let svgText = String(data: svgBytes, encoding: .utf8), !svgText.isEmpty {
                        return "\n\n\(prefix)```svg\n\(svgText)\n```\n\n"
                    }
                }
            }
            return ""
        }
        let alt = thoughtSignature.map { "image|ts:\($0)" } ?? "image"
        if let imageBytes = Data(base64Encoded: data.data, options: .ignoreUnknownCharacters), !imageBytes.isEmpty {
            let fileExtension: String = {
                if let detected = try? MediaFileValidation.detectImageFormat(imageBytes) {
                    return detected.rawValue
                }
                if lowerMime.contains("jpeg") || lowerMime.contains("jpg") { return "jpg" }
                if lowerMime.contains("webp") { return "webp" }
                return "png"
            }()
            let directory = OsaurusPaths.generatedImages()
            let filename = "gemini-\(UUID().uuidString.lowercased()).\(fileExtension)"
            let fileURL = directory.appendingPathComponent(filename)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try imageBytes.write(to: fileURL, options: .atomic)
                return "\n\n![\(alt)](\(fileURL.absoluteString))\n\n"
            } catch {
                // Fall back to inline data URI only if disk persistence fails.
            }
        }
        return "\n\n![\(alt)](data:\(data.mimeType);base64,\(data.data))\n\n"
    }

    /// Strip a ZWS-delimited thought-signature marker from the start of a text segment.
    private static func stripTextSignature(_ text: String) -> (text: String, thoughtSignature: String?) {
        let prefix = "\u{200B}ts:"
        guard text.hasPrefix(prefix) else { return (text, nil) }
        let rest = text.dropFirst(prefix.count)
        guard let end = rest.firstIndex(of: "\u{200B}") else { return (text, nil) }
        return (String(rest[rest.index(after: end)...]), String(rest[rest.startIndex ..< end]))
    }

    /// Infer an image MIME type for a local persisted file when re-encoding into `GeminiInlineData`.
    private static func inferImageMimeType(for fileURL: URL, bytes: Data) -> String {
        if let detected = try? MediaFileValidation.detectImageFormat(bytes) {
            return "image/\(detected.rawValue)"
        }
        switch fileURL.pathExtension.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        default: return "image/png"
        }
    }

    /// Split assistant text into `GeminiPart` array, converting both persisted local
    /// `file://` images and legacy `data:` URI images to `inlineData` parts and
    /// recovering thought-signatures from both image alt-text markers (`image|ts:SIG`)
    /// and text ZWS markers.
    static func extractInlineImages(from text: String) -> [GeminiPart] {
        let pattern = #"!\[([^\]]*)\]\(([^)]+)\)"#
        let nsText = text as NSString
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            let (cleaned, sig) = stripTextSignature(text)
            return [GeminiPart(content: .text(cleaned), thoughtSignature: sig)]
        }

        let allMatches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        var resolvedMatches: [(range: NSRange, inlineData: GeminiInlineData, sig: String?)] = []
        for match in allMatches {
            guard let altRange = Range(match.range(at: 1), in: text),
                let urlRange = Range(match.range(at: 2), in: text)
            else { continue }

            let altText = String(text[altRange])
            let urlString = String(text[urlRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            let sig: String? =
                altText.hasPrefix("image|ts:")
                ? String(altText.dropFirst("image|ts:".count)) : nil

            if urlString.hasPrefix("data:"),
                let markerRange = urlString.range(of: ";base64,")
            {
                let mimeType = String(urlString[urlString.index(urlString.startIndex, offsetBy: 5) ..< markerRange.lowerBound])
                let b64 = String(urlString[markerRange.upperBound...])
                guard !mimeType.isEmpty, !b64.isEmpty else { continue }
                resolvedMatches.append((
                    range: match.range,
                    inlineData: GeminiInlineData(mimeType: mimeType, data: b64),
                    sig: sig
                ))
            } else if urlString.hasPrefix("file://"),
                let fileURL = URL(string: urlString),
                fileURL.isFileURL,
                let bytes = try? Data(contentsOf: fileURL),
                !bytes.isEmpty
            {
                let mimeType = inferImageMimeType(for: fileURL, bytes: bytes)
                resolvedMatches.append((
                    range: match.range,
                    inlineData: GeminiInlineData(mimeType: mimeType, data: bytes.base64EncodedString()),
                    sig: sig
                ))
            }
        }

        guard !resolvedMatches.isEmpty else {
            let (cleaned, sig) = stripTextSignature(text)
            return [GeminiPart(content: .text(cleaned), thoughtSignature: sig)]
        }

        var parts: [GeminiPart] = []
        var lastEnd = 0

        for entry in resolvedMatches {
            let matchRange = entry.range
            if matchRange.location > lastEnd {
                let before = nsText.substring(with: NSRange(location: lastEnd, length: matchRange.location - lastEnd))
                let (cleaned, sig) = stripTextSignature(before)
                if !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    parts.append(GeminiPart(content: .text(cleaned), thoughtSignature: sig))
                }
            }

            parts.append(
                GeminiPart(
                    content: .inlineData(entry.inlineData),
                    thoughtSignature: entry.sig
                )
            )
            lastEnd = matchRange.location + matchRange.length
        }

        if lastEnd < nsText.length {
            let after = nsText.substring(from: lastEnd)
            let (cleaned, sig) = stripTextSignature(after)
            if !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                parts.append(GeminiPart(content: .text(cleaned), thoughtSignature: sig))
            }
        }

        return parts.isEmpty ? [.text(text)] : parts
    }
}

// MARK: - Helper for Anthropic SSE Event Type Detection

/// Simple struct to decode Anthropic SSE event type
private struct AnthropicSSEEvent: Decodable {
    let type: String
}

/// Decodes the `stop_details` payload of an Anthropic `message_delta`
/// carrying `stop_reason: "refusal"` — the shared `MessageDeltaEvent`
/// model is also used by the server-side Anthropic-compat writer, so the
/// refusal-only field stays in this private decode-side shape.
private struct AnthropicRefusalDeltaEvent: Decodable {
    let delta: Delta

    struct Delta: Decodable {
        let stop_details: StopDetails?

        struct StopDetails: Decodable {
            let explanation: String?
        }
    }
}

/// Decodes an Anthropic mid-stream `error` event payload, e.g.
/// `{"type":"error","error":{"type":"overloaded_error","message":"..."}}`.
struct AnthropicStreamErrorEvent: Decodable {
    let type: String
    let error: ErrorDetail

    struct ErrorDetail: Decodable {
        let type: String
        let message: String
    }
}

// MARK: - Helper for Open Responses SSE Event Type Detection

/// Simple struct to decode Open Responses SSE event type
private struct OpenResponsesSSEEvent: Decodable {
    let type: String
}

// MARK: - Request/Response Models for Remote Provider

/// Reasoning configuration for OpenAI reasoning models (o-series, gpt-5+).
struct ReasoningConfig: Encodable {
    let effort: String
}

/// DeepSeek's thinking-mode toggle. Sent as a top-level `thinking` object
/// with `type` of `"enabled"` or `"disabled"`. DeepSeek's public chat API
/// does NOT accept `reasoning_effort: "instruct"` (only `high`/`max` plus
/// the deprecated `low`/`medium`/`xhigh` aliases), so we translate the
/// local DSV4 `instruct` mode into `thinking.type == "disabled"`.
struct ThinkingConfig: Encodable, Equatable {
    let type: String
}

// Venice-specific parameters injected into the request body for Venice AI providers.
// See https://docs.venice.ai/api-reference/api-spec
// Nil values intentionally omit provider-specific flags from the encoded JSON.
// swiftlint:disable discouraged_optional_boolean
struct VeniceParameters: Encodable {
    var enable_web_search: String?
    var disable_thinking: Bool?
    var include_venice_system_prompt: Bool?
}
// swiftlint:enable discouraged_optional_boolean

/// Chat request structure for remote providers (matches OpenAI format)
struct RemoteChatRequest: Encodable {
    let model: String
    /// `var` so the transport layer can strip `reasoning_content` from
    /// assistant messages for providers that don't expect it (see
    /// `echoesReasoningContent`).
    var messages: [ChatMessage]
    let temperature: Float?
    /// Canonical token-cap field. Named after OpenAI's newer parameter; the
    /// on-the-wire key is chosen in `encode(to:)` based on the model — see
    /// the block below for the Mistral / OpenAI-compat rationale.
    let max_completion_tokens: Int?
    let stream: Bool
    let top_p: Float?
    let frequency_penalty: Float?
    let presence_penalty: Float?
    var stop: [String]?
    let tools: [Tool]?
    let tool_choice: ToolChoiceOption?
    let reasoning_effort: String?
    let reasoning: ReasoningConfig?
    /// DeepSeek-only thinking-mode toggle (see `ThinkingConfig`). Encoded
    /// only when non-nil so other OpenAI-compat providers never see an
    /// unknown `thinking` field (which 422s on strict schemas).
    let thinking: ThinkingConfig?
    let modelOptions: [String: ModelOptionValue]
    let veniceParameters: VeniceParameters?
    /// `{"enable_thinking": false}` for self-hosted OpenAI-compatible servers
    /// (vLLM, SGLang, llama.cpp, LM Studio) whose reasoning switch lives in
    /// the chat template. Only set when reasoning is explicitly turned off
    /// and the host is not a strict hosted schema (see
    /// `RemoteReasoningPolicy.reasoningOffControls`).
    var chat_template_kwargs: [String: JSONValue]? = nil
    var top_k: Int? = nil
    var min_p: Float? = nil
    var repetition_penalty: Float? = nil
    /// OpenAI `stream_options`. Set (in `buildChatRequest`) only for *streaming*
    /// requests to OpenAI Chat-Completions upstreams that honor it (see
    /// `requestsStreamUsageOptions`), so the provider emits a final `usage`
    /// chunk we surface as completion-token telemetry (`include_usage`). Encoded
    /// only when non-nil, so every other provider/path keeps its exact current
    /// wire bytes (the non-streaming path and Anthropic/Gemini/Responses, which
    /// build their own bodies, never set it).
    var streamOptions: StreamOptions? = nil
    /// OpenAI `prompt_cache_key`: session-scoped routing hint that improves
    /// upstream prompt-cache hit rates (OpenAI auto-caches >=1024-token
    /// prefixes; the key routes same-session requests to the same cache
    /// shard). Set (in `buildChatRequest`) only for the allowlisted targets in
    /// `supportsPromptCacheKey` — genuine OpenAI hosts, Azure and OpenRouter — so strict third-party OpenAI-compat schemas
    /// never see an unknown field. Encoded only when non-nil.
    var promptCacheKey: String? = nil
    /// OpenAI deterministic-sampling `seed`. Forwarded from the caller's
    /// request on OpenAI-compatible chat-completions wires (standard field,
    /// unknown-but-ignored elsewhere); Gemini maps it into
    /// `generationConfig.seed` in `toGeminiRequest`. Unsupported protocols
    /// reject an explicit seed before HTTP. Encoded only when non-nil.
    var seed: Int? = nil
    /// OpenAI `response_format` (JSON mode). Set only for
    /// `{type: json_object}` requests; Gemini maps it to
    /// `generationConfig.responseMimeType` in `toGeminiRequest`. Anthropic
    /// has no equivalent, so it is omitted there. Encoded only when non-nil.
    var response_format: ResponseFormat? = nil
    /// Local-only source conversation key for Codex Responses Lite affinity.
    /// Intentionally absent from `CodingKeys`.
    var codexSessionKey: String? = nil
    /// OpenRouter only: the conversation id sent as `session_id` on
    /// `/chat/completions` so OpenRouter keeps every turn of one conversation
    /// on the same upstream provider replica (sticky routing) — a prerequisite
    /// for its passthrough prompt caching to hit. Only set for OpenRouter
    /// hosts (see `buildChatRequest`), so no other upstream sees the field.
    var openRouterSessionId: String? = nil
    /// Local-only source conversation key for OpenCode session affinity
    /// (`x-opencode-session`). Intentionally absent from `CodingKeys`.
    var opencodeSessionKey: String? = nil
    /// Responses-native options are encoded only by the Responses builder.
    var responsesProviderOptions: ResponsesProviderOptions? = nil
    /// Native Anthropic `thinking` / `output_config.effort`, resolved from the
    /// provider's Models API capabilities in `buildChatRequest`. Encoded only
    /// by `toAnthropicRequest`; absent from `CodingKeys`.
    var anthropicReasoning: AnthropicReasoningContract.WireControls? = nil
    /// Native Anthropic sampler-knob support from the Models API catalog
    /// (`AnthropicReasoningContract.acceptsSamplerKnobs`). Nil when the model
    /// is uncatalogued; absent from `CodingKeys`.
    var anthropicAcceptsSamplerKnobs: Bool? = nil
    /// Responses-only: send `reasoning.summary` even without an effort. Set
    /// by `buildChatRequest`; absent from `CodingKeys`.
    var requestsReasoningSummary: Bool = false

    /// `max_tokens` sent to the Messages API when the caller set no cap.
    static let anthropicFallbackMaxTokens = 4096

    enum CodingKeys: String, CodingKey {
        case openRouterSessionId = "session_id"
        case model, messages, temperature, max_completion_tokens, max_tokens, stream
        case top_p, top_k, min_p, repetition_penalty, frequency_penalty, presence_penalty, stop, tools, tool_choice
        case reasoning_effort
        case reasoning
        case thinking
        case veniceParameters = "venice_parameters"
        case chat_template_kwargs
        case streamOptions = "stream_options"
        case promptCacheKey = "prompt_cache_key"
        case seed
        case response_format
        case metadata, parallel_tool_calls
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(model, forKey: .model)
        // OpenRouter sticky routing. Only set for OpenRouter hosts.
        if let openRouterSessionId, !openRouterSessionId.isEmpty {
            try container.encode(openRouterSessionId, forKey: .openRouterSessionId)
        }
        try container.encode(messages, forKey: .messages)
        try container.encodeIfPresent(responsesProviderOptions?.metadata, forKey: .metadata)
        try container.encodeIfPresent(responsesProviderOptions?.parallelToolCalls, forKey: .parallel_tool_calls)
        try container.encodeIfPresent(temperature, forKey: .temperature)

        // OpenAI-compatible endpoints disagree on the token-cap key:
        //   - OpenAI's o1/o3/o4/gpt-5 reasoning models REQUIRE
        //     `max_completion_tokens` and reject `max_tokens`.
        //   - Mistral, OpenRouter, DeepSeek, Groq, Azure, and most other
        //     "OpenAI-compatible" schemas are strict and reject
        //     `max_completion_tokens` with a 422 (issue #556).
        //   - OpenAI's own non-reasoning models accept BOTH names.
        // Emit the widely-accepted `max_tokens` by default and only switch
        // to `max_completion_tokens` for reasoning-model IDs, which are
        // identified by prefix and don't collide with third-party
        // provider naming.
        if OpenAIReasoningProfile.matches(modelId: model) {
            try container.encodeIfPresent(
                max_completion_tokens,
                forKey: .max_completion_tokens
            )
        } else {
            try container.encodeIfPresent(max_completion_tokens, forKey: .max_tokens)
        }

        try container.encode(stream, forKey: .stream)
        try container.encodeIfPresent(top_p, forKey: .top_p)
        try container.encodeIfPresent(top_k, forKey: .top_k)
        try container.encodeIfPresent(min_p, forKey: .min_p)
        try container.encodeIfPresent(repetition_penalty, forKey: .repetition_penalty)
        try container.encodeIfPresent(frequency_penalty, forKey: .frequency_penalty)
        try container.encodeIfPresent(presence_penalty, forKey: .presence_penalty)
        let bareOSeries =
            model.lowercased().split(separator: "/").last.map(String.init) ?? model.lowercased()
        let omitsOSeriesStop =
            bareOSeries.hasPrefix("o1") || bareOSeries.hasPrefix("o3") || bareOSeries.hasPrefix("o4")
        if !omitsOSeriesStop {
            try container.encodeIfPresent(stop, forKey: .stop)
        }
        try container.encodeIfPresent(tools, forKey: .tools)
        try container.encodeIfPresent(tool_choice, forKey: .tool_choice)
        try container.encodeIfPresent(reasoning_effort, forKey: .reasoning_effort)
        try container.encodeIfPresent(reasoning, forKey: .reasoning)
        try container.encodeIfPresent(thinking, forKey: .thinking)
        try container.encodeIfPresent(veniceParameters, forKey: .veniceParameters)
        try container.encodeIfPresent(chat_template_kwargs, forKey: .chat_template_kwargs)
        try container.encodeIfPresent(streamOptions, forKey: .streamOptions)
        try container.encodeIfPresent(promptCacheKey, forKey: .promptCacheKey)
        try container.encodeIfPresent(seed, forKey: .seed)
        try container.encodeIfPresent(response_format, forKey: .response_format)
        // `modelOptions` is intentionally not in `CodingKeys` — it stays
        // in-process for model-specific feature flags.
    }

    /// Convert to Anthropic Messages API request format
    func toAnthropicRequest() -> AnthropicMessagesRequest {
        var systemContent: AnthropicSystemContent?
        var anthropicMessages: [AnthropicMessage] = []

        // Collect consecutive tool_result blocks to batch them into a single user message
        // Anthropic requires all tool_results for a tool_use to be in the immediately following user message
        var pendingToolResults: [AnthropicContentBlock] = []

        // Helper to flush pending tool results into a single user message
        func flushToolResults() {
            if !pendingToolResults.isEmpty {
                anthropicMessages.append(
                    AnthropicMessage(
                        role: "user",
                        content: .blocks(pendingToolResults)
                    )
                )
                pendingToolResults = []
            }
        }

        // Collapse same-id tool results so each tool_use_id yields exactly one
        // tool_result block (Anthropic rejects duplicates), THEN drop any
        // tool_use left without its tool_result (or vice-versa) so a trimmed
        // half-pair can't trip the "tool_use ids ... without tool_result"
        // 400. Pairing runs after the merge so a notice-ride duplicate is
        // folded into the real result before the pairing check.
        let pairedMessages = RemoteProviderService.enforcingToolUseResultPairing(
            RemoteProviderService.mergingDuplicateToolResults(messages),
            provider: "anthropic"
        )
        // A signed thinking block is bound to the exact content before it.
        // Older user messages are rewritten between turns (session state rides
        // only the latest one; windowing and summaries drop or replace turns),
        // so blocks from earlier exchanges fail with a prefix-mismatch 400.
        // Anthropic only requires them within the current tool-use loop.
        let currentExchangeStart = pairedMessages.lastIndex { $0.role == "user" } ?? -1
        for (index, msg) in pairedMessages.enumerated() {
            switch msg.role {
            case "system":
                // Flush any pending tool results before system message
                flushToolResults()
                // Collect system messages
                if let content = msg.content {
                    systemContent = .text(content)
                }

            case "user":
                // Flush any pending tool results before user message
                flushToolResults()
                // Convert user messages, translating any OpenAI-style
                // image_url content parts into Anthropic image blocks.
                // Reading only the flat `content` string silently dropped
                // attached images — and dropped the whole message when the
                // user sent an image with no accompanying text.
                var userBlocks: [AnthropicContentBlock] = msg.imageUrls.compactMap { url in
                    RemoteProviderService.anthropicImageBlock(fromImageUrl: url).map { .image($0) }
                }
                if let content = msg.content, RemoteProviderService.hasMeaningfulText(content) {
                    userBlocks.append(.text(AnthropicTextBlock(text: content)))
                }
                if userBlocks.count == 1, case .text(let textBlock) = userBlocks[0] {
                    anthropicMessages.append(
                        AnthropicMessage(role: "user", content: .text(textBlock.text))
                    )
                } else if !userBlocks.isEmpty {
                    anthropicMessages.append(
                        AnthropicMessage(role: "user", content: .blocks(userBlocks))
                    )
                }

            case "assistant":
                // Flush any pending tool results before assistant message
                flushToolResults()
                // Convert assistant messages, including tool calls
                var blocks: [AnthropicContentBlock] = []
                let replayedThinking = index > currentExchangeStart ? msg.anthropic_thinking_blocks ?? [] : []
                for raw in replayedThinking {
                    let data = try? JSONEncoder.osaurusCanonical().encode(raw)
                    if let data, let block = try? JSONDecoder().decode(AnthropicContentBlock.self, from: data) {
                        switch block {
                        case .thinking, .redactedThinking: blocks.append(block)
                        default: break
                        }
                    }
                }

                if let content = msg.content, RemoteProviderService.hasMeaningfulText(content) {
                    blocks.append(.text(AnthropicTextBlock(text: content)))
                }

                if let toolCalls = msg.tool_calls {
                    for toolCall in toolCalls {
                        var input: [String: AnyCodableValue] = [:]

                        if let argsData = toolCall.function.arguments.data(using: .utf8),
                            let argsDict = try? JSONSerialization.jsonObject(with: argsData) as? [String: Any]
                        {
                            input = argsDict.mapValues { AnyCodableValue($0) }
                        }

                        blocks.append(
                            .toolUse(
                                AnthropicToolUseBlock(
                                    id: toolCall.id,
                                    name: toolCall.function.name,
                                    input: input
                                )
                            )
                        )
                    }
                }

                if !blocks.isEmpty {
                    anthropicMessages.append(
                        AnthropicMessage(
                            role: "assistant",
                            content: .blocks(blocks)
                        )
                    )
                }

            case "tool":
                // Collect tool results - they will be batched into a single user message
                // when we encounter a non-tool message or reach the end.
                //
                // ALWAYS emit when a tool_call_id is present, even for nil/empty
                // content: silently skipping it would orphan the matching
                // tool_use and trip the Anthropic 400. `toolResultText` supplies
                // a non-whitespace marker for an empty result.
                if let toolCallId = msg.tool_call_id {
                    let resultText = RemoteProviderService.toolResultText(msg.content)
                    // Tool results that carry images (`file_read` on a
                    // picture) become `[text, image...]` blocks — the
                    // Messages API accepts image blocks inside tool_result.
                    let imageBlocks: [AnthropicContentBlock] = msg.imageUrls.compactMap { url in
                        RemoteProviderService.anthropicImageBlock(fromImageUrl: url).map { .image($0) }
                    }
                    let content: AnthropicToolResultContent
                    if imageBlocks.isEmpty {
                        content = .text(resultText)
                    } else {
                        content = .blocks([.text(AnthropicTextBlock(text: resultText))] + imageBlocks)
                    }
                    pendingToolResults.append(
                        .toolResult(
                            AnthropicToolResultBlock(
                                type: "tool_result",
                                tool_use_id: toolCallId,
                                content: content,
                                is_error: nil
                            )
                        )
                    )
                }
            default:
                // Flush any pending tool results before unknown message type
                flushToolResults()
            }
        }

        // Flush any remaining tool results at the end
        flushToolResults()

        // Convert tools
        let emptySchema: JSONValue = .object(["type": .string("object"), "properties": .object([:])])
        var anthropicTools: [AnthropicTool]?
        if let tools = tools {
            anthropicTools = tools.map { tool in
                AnthropicTool(
                    name: tool.function.name,
                    description: tool.function.description,
                    input_schema: tool.function.parameters?.withEmptyPropertiesIfMissing ?? emptySchema,
                    // GA Anthropic contract: stream large parameter values as
                    // generated so file-write calls do not sit entirely in an
                    // upstream buffer until the value closes.
                    eager_input_streaming: stream ? true : nil
                )
            }
        }

        // Convert tool choice
        var anthropicToolChoice: AnthropicToolChoice?
        if let choice = tool_choice {
            switch choice {
            case .auto:
                anthropicToolChoice = .auto
            case .none:
                anthropicToolChoice = AnthropicToolChoice.none
            case .required:
                anthropicToolChoice = .any
            case .function(let fn):
                anthropicToolChoice = .tool(name: fn.function.name)
            }
        }

        // The newer Claude generations reject sampler knobs outright — HTTP 400
        // "`temperature` is deprecated for this model." — even with thinking
        // off. Omit them so the model runs on its native defaults instead of
        // failing the whole request. Catalogued models answer from their
        // Models API capabilities; the prefix list covers uncatalogued ones
        // (proxies, requests before discovery). Older dated snapshots
        // (claude-sonnet-4-5, claude-haiku-4-5, …) still accept the knobs.
        let bareModel =
            model.lowercased().split(separator: "/").last.map(String.init)
            ?? model.lowercased()
        let knobDeprecatingClaudePrefixes = [
            "claude-fable", "claude-mythos",
            "claude-opus-4-6", "claude-opus-4-7", "claude-opus-4-8",
            "claude-sonnet-4-6",
            // Observed live 2026-07-09 (req_011CcscQwssbYSF8ZBJ8Awdp): HTTP 400
            // "`temperature` is deprecated for this model." on claude-sonnet-5.
            "claude-sonnet-5",
            // claude-opus-5 (released 2026-07-24) is an adaptive-thinking
            // model of the same generation as sonnet-5 / fable-5 and shares
            // their sampler-knob deprecation (confirmed live, as is haiku-5-5).
            "claude-opus-5",
            "claude-haiku-5",
        ]
        // Thinking is incompatible with temperature/top_k changes on every
        // Claude model, so an active thinking config drops the knobs too.
        let thinkingActive = ["adaptive", "enabled"].contains(anthropicReasoning?.thinking?.type ?? "")
        let deprecatesSamplerKnobs =
            thinkingActive
            || anthropicAcceptsSamplerKnobs.map { !$0 }
                ?? knobDeprecatingClaudePrefixes.contains { bareModel.hasPrefix($0) }

        let outputFormat = response_format?.json_schema.map {
            AnthropicOutputFormat(type: "json_schema", schema: $0.schema)
        }
        let effort = anthropicReasoning?.effort
        let outputConfig =
            effort == nil && outputFormat == nil ? nil : AnthropicOutputConfig(effort: effort, format: outputFormat)

        let effectiveTemperature = deprecatesSamplerKnobs ? nil : temperature.map { Double($0) }
        let effectiveTopP = (deprecatesSamplerKnobs || effectiveTemperature != nil) ? nil : top_p.map { Double($0) }

        return AnthropicMessagesRequest(
            model: model,
            max_tokens: max_completion_tokens ?? Self.anthropicFallbackMaxTokens,
            system: systemContent,
            messages: anthropicMessages,
            stream: stream,
            temperature: effectiveTemperature,
            top_p: effectiveTopP,
            top_k: deprecatesSamplerKnobs ? nil : top_k,
            stop_sequences: stop,
            tools: anthropicTools,
            tool_choice: anthropicToolChoice,
            metadata: nil,
            // Top-level automatic prompt caching: Anthropic puts the cache
            // breakpoint on the last cacheable block and advances it as the
            // conversation grows, so multi-turn sessions re-read the whole
            // prefix at 0.1x input price instead of re-paying full rate every
            // turn. Safe to send unconditionally — the canonical JSON encoder
            // already guarantees byte-stable prefixes across turns, and
            // requests below the model's minimum cacheable length are simply
            // processed uncached. TTL: 1h after a human turn (gap likely),
            // 5m after a tool result (tight loop) — see `forConversation`.
            cache_control: AnthropicCacheControl.forConversation(lastMessageRole: messages.last?.role),
            thinking: anthropicReasoning?.thinking,
            output_config: outputConfig
        )
    }

    /// Convert to Gemini GenerateContent API request format
    func toGeminiRequest() -> GeminiGenerateContentRequest {
        var geminiContents: [GeminiContent] = []
        var systemInstruction: GeminiContent?

        // Collect consecutive function responses to batch them
        var pendingFunctionResponses: [GeminiPart] = []

        // Helper to flush pending function responses into a user content
        func flushFunctionResponses() {
            if !pendingFunctionResponses.isEmpty {
                geminiContents.append(GeminiContent(role: "user", parts: pendingFunctionResponses))
                pendingFunctionResponses = []
            }
        }

        // Collapse same-id tool results so a repeated tool_call_id maps to a
        // single functionResponse instead of duplicates, then drop any
        // orphaned tool_use/tool_result half-pair for parity with the
        // Anthropic path (Gemini likewise requires functionResponse to follow
        // functionCall).
        for msg in RemoteProviderService.enforcingToolUseResultPairing(
            RemoteProviderService.mergingDuplicateToolResults(messages),
            provider: "gemini"
        ) {
            switch msg.role {
            case "system":
                // System messages become systemInstruction
                if let content = msg.content {
                    systemInstruction = GeminiContent(parts: [.text(content)])
                }

            case "user":
                flushFunctionResponses()
                var userParts: [GeminiPart] = []

                // Add text content
                if let content = msg.content, !content.isEmpty {
                    userParts.append(.text(content))
                }

                // Add image content from contentParts
                if let parts = msg.contentParts {
                    for part in parts {
                        if case .imageUrl(let url, _) = part {
                            // Parse data URLs: "data:<mimeType>;base64,<data>"
                            if url.hasPrefix("data:"),
                                let semicolonIdx = url.firstIndex(of: ";"),
                                let commaIdx = url.firstIndex(of: ",")
                            {
                                let mimeType = String(url[url.index(url.startIndex, offsetBy: 5) ..< semicolonIdx])
                                let base64Data = String(url[url.index(after: commaIdx)...])
                                userParts.append(
                                    .inlineData(GeminiInlineData(mimeType: mimeType, data: base64Data))
                                )
                            }
                        }
                    }
                }

                if !userParts.isEmpty {
                    geminiContents.append(GeminiContent(role: "user", parts: userParts))
                }

            case "assistant":
                flushFunctionResponses()
                var parts: [GeminiPart] = []

                if let content = msg.content, !content.isEmpty {
                    // Split text and embedded data-URI images into separate parts
                    // so the Gemini API receives images as inlineData (not markdown text)
                    let extracted = RemoteProviderService.extractInlineImages(from: content)
                    parts.append(contentsOf: extracted)
                }

                if let toolCalls = msg.tool_calls {
                    for toolCall in toolCalls {
                        var args: [String: AnyCodableValue] = [:]
                        if let argsData = toolCall.function.arguments.data(using: .utf8),
                            let argsDict = try? JSONSerialization.jsonObject(with: argsData) as? [String: Any]
                        {
                            args = argsDict.mapValues { AnyCodableValue($0) }
                        }
                        parts.append(
                            .functionCall(
                                GeminiFunctionCall(
                                    name: toolCall.function.name,
                                    args: args,
                                    thoughtSignature: toolCall.geminiThoughtSignature
                                )
                            )
                        )
                    }
                }

                if !parts.isEmpty {
                    geminiContents.append(GeminiContent(role: "model", parts: parts))
                }

            case "tool":
                // Tool results become functionResponse parts in a user message
                if let content = msg.content {
                    // Use the tool_call_id to find the function name, or use a placeholder
                    let funcName = msg.tool_call_id ?? "function"
                    var responseData: [String: AnyCodableValue] = [:]

                    // Try to parse the content as JSON first
                    if let data = content.data(using: .utf8),
                        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                    {
                        responseData = json.mapValues { AnyCodableValue($0) }
                    } else {
                        responseData["result"] = AnyCodableValue(content)
                    }

                    pendingFunctionResponses.append(
                        .functionResponse(GeminiFunctionResponse(name: funcName, response: responseData))
                    )
                }

            default:
                flushFunctionResponses()
                if let content = msg.content {
                    geminiContents.append(GeminiContent(role: "user", parts: [.text(content)]))
                }
            }
        }

        // Flush any remaining function responses
        flushFunctionResponses()

        let isImageCapable = RemoteProviderService.isImageCapableModel(model)
        let isNanoBanana3 = GeminiNanoBanana3ImageProfile.matches(modelId: model)

        // Convert tools. Nano Banana 3 rejects custom `functionDeclarations`
        // (and toolConfig) with HTTP 400 INVALID_ARGUMENT, so omit them there.
        var geminiTools: [GeminiTool]?
        if !isNanoBanana3, let tools = tools, !tools.isEmpty {
            let declarations = tools.map { tool in
                GeminiFunctionDeclaration(
                    name: tool.function.name,
                    description: tool.function.description,
                    parameters: Self.geminiCompatibleToolParameters(tool.function.parameters)
                )
            }
            geminiTools = [GeminiTool(functionDeclarations: declarations)]
        }

        // Convert tool choice
        var toolConfig: GeminiToolConfig?
        if !isNanoBanana3, let choice = tool_choice {
            let mode: String
            switch choice {
            case .auto:
                mode = "AUTO"
            case .none:
                mode = "NONE"
            case .required, .function:
                mode = "ANY"
            }
            toolConfig = GeminiToolConfig(
                functionCallingConfig: GeminiFunctionCallingConfig(mode: mode)
            )
        }

        // Build generation config, using the model profile for image-capable models
        let responseModalities: [String]? = {
            guard isImageCapable else { return nil }
            if modelOptions["outputType"]?.stringValue == "imageOnly" {
                return ["IMAGE"]
            }
            return ["TEXT", "IMAGE"]
        }()

        let imageConfig: GeminiImageConfig? = {
            guard isImageCapable else { return nil }
            let ratio = modelOptions["aspectRatio"]?.stringValue
            let size = modelOptions["imageSize"]?.stringValue
            let effectiveRatio = (ratio == "auto") ? nil : ratio
            let effectiveSize = (size == "auto") ? nil : size
            let effectiveTask = isNanoBanana3
                ? GeminiNanoBanana3ImageProfile.wireTask(for: modelOptions["imageTask"]?.stringValue)
                : nil
            let rawBackground = isNanoBanana3
                ? GeminiNanoBanana3ImageProfile.wireBackground(for: modelOptions["imageBackground"]?.stringValue)
                : nil
            // Documented Nano Banana 3 constraint: `background: "TRANSPARENT"`
            // cannot be combined with `task: "SVG_LAYERING"`.
            // Note: Gemini Developer API `v1beta` `ImageConfig` does not have
            // `imageOutputOptions`; leaving output MIME unset returns `image/png`
            // automatically when `background == "TRANSPARENT"`.
            let effectiveBackground =
                (effectiveTask == "SVG_LAYERING" && rawBackground == "TRANSPARENT")
                ? nil : rawBackground
            guard
                effectiveRatio != nil || effectiveSize != nil
                    || effectiveBackground != nil || effectiveTask != nil
            else { return nil }
            return GeminiImageConfig(
                aspectRatio: effectiveRatio,
                imageSize: effectiveSize,
                background: effectiveBackground,
                task: effectiveTask
            )
        }()

        // Map OpenAI parameter-fidelity fields into Gemini's generationConfig:
        // `seed` carries over directly; JSON mode becomes `responseMimeType`.
        // Nano Banana 3 rejects temperature, topP, topK, seed, and structured
        // outputs with HTTP 400 INVALID_ARGUMENT (and Google's docs warn that
        // maxOutputTokens does not cap image tokens and can break image calls).
        let effectiveTemperature: Double? = isNanoBanana3 ? nil : temperature.map { Double($0) }
        let effectiveMaxOutputTokens: Int? = isNanoBanana3 ? nil : max_completion_tokens
        let effectiveTopP: Double? = isNanoBanana3 ? nil : top_p.map { Double($0) }
        let effectiveTopK: Int? = isNanoBanana3 ? nil : top_k
        let effectiveSeed: Int? = isNanoBanana3 ? nil : seed
        let jsonSchema = isNanoBanana3 ? nil : response_format?.json_schema?.schema
        let jsonMimeType: String? =
            (!isNanoBanana3 && (response_format?.type == "json_object" || jsonSchema != nil))
            ? "application/json" : nil
        // The picker's effort becomes Gemini's native thinking control:
        // `thinkingLevel` on Gemini 3 / Nano Banana 3, `thinkingBudget` on 2.5.
        let thinkingConfig: GeminiThinkingConfig? = {
            if isNanoBanana3 {
                let rawEffort = reasoning_effort ?? modelOptions["reasoningEffort"]?.stringValue
                return GeminiNanoBanana3ImageProfile.wireThinkingLevel(for: rawEffort).map {
                    GeminiThinkingConfig(thinkingLevel: $0)
                }
            }
            return GeminiReasoningContract.thinkingConfig(
                forModelId: model,
                effort: reasoning_effort
            )
        }()
        var generationConfig: GeminiGenerationConfig?
        if effectiveTemperature != nil || effectiveMaxOutputTokens != nil || effectiveTopP != nil
            || effectiveTopK != nil || stop != nil || responseModalities != nil || imageConfig != nil
            || effectiveSeed != nil || jsonMimeType != nil || thinkingConfig != nil
        {
            generationConfig = GeminiGenerationConfig(
                temperature: effectiveTemperature,
                maxOutputTokens: effectiveMaxOutputTokens,
                topP: effectiveTopP,
                topK: effectiveTopK,
                stopSequences: stop,
                responseModalities: responseModalities,
                imageConfig: imageConfig,
                seed: effectiveSeed,
                responseMimeType: jsonMimeType,
                responseJsonSchema: jsonSchema,
                thinkingConfig: thinkingConfig
            )
        }

        return GeminiGenerateContentRequest(
            contents: geminiContents,
            tools: geminiTools,
            toolConfig: toolConfig,
            systemInstruction: systemInstruction,
            generationConfig: generationConfig,
            safetySettings: nil
        )
    }

    private static func geminiCompatibleToolParameters(_ parameters: JSONValue?) -> JSONValue? {
        parameters.map(geminiCompatibleSchema)
    }

    /// JSON Schema keywords Gemini's OpenAPI 3.0 validator either rejects (HTTP
    /// 400) or silently ignores. Stripped before send so MCP tool schemas don't
    /// poison the request.
    ///
    /// Allowlist (kept, for reference): `type`, `description`, `enum`, `format`,
    /// `items`, `properties`, `required`, `propertyOrdering`, `nullable`,
    /// `anyOf`, `minimum`, `maximum`, `minItems`, `maxItems`.
    private static let geminiUnsupportedSchemaKeys: Set<String> = [
        // Rejected outright
        "additionalProperties",
        "$ref", "$defs", "$schema", "$id", "definitions",
        "const", "oneOf", "allOf", "not", "if", "then", "else",
        "patternProperties", "propertyNames",
        "contentEncoding", "contentMediaType",
        // Silently ignored — drop to keep payload small and intent clear
        "default", "examples", "title", "readOnly", "writeOnly",
        "pattern", "multipleOf", "uniqueItems",
        "exclusiveMinimum", "exclusiveMaximum",
        "minLength", "maxLength",
    ]

    /// Single funnel for everything Gemini needs done to OpenAI/MCP tool schemas
    /// before they go out on the wire. Recurses children bottom-up, then applies
    /// node-level fixups in a fixed order: union normalization runs before object
    /// inference (so the type check sees a scalar), inference runs before
    /// non-object stripping, and required-filtering runs last on whatever type
    /// survived.
    private static func geminiCompatibleSchema(_ value: JSONValue) -> JSONValue {
        switch value {
        case .object(let object):
            var sanitized: [String: JSONValue] = [:]
            for (key, child) in object where !geminiUnsupportedSchemaKeys.contains(key) {
                sanitized[key] = geminiCompatibleSchema(child)
            }

            normalizeNullableTypeUnion(&sanitized)
            inferObjectTypeIfPropertiesPresent(&sanitized)
            stripObjectShapeFromNonObjectTypes(&sanitized)
            filterRequiredAgainstProperties(&sanitized)

            return .object(sanitized)
        case .array(let array):
            return .array(array.map(geminiCompatibleSchema))
        case .string, .number, .bool, .null:
            return value
        }
    }

    /// `type: ["string", "null"]` → `type: "string"` + `nullable: true`. Gemini
    /// rejects array-typed unions but accepts the OpenAPI 3.0 `nullable` boolean.
    /// Bails on multi-type unions (`["string","number","null"]`) — no lossless
    /// translation exists.
    private static func normalizeNullableTypeUnion(_ object: inout [String: JSONValue]) {
        guard case .array(let entries) = object["type"] else { return }

        var hasNull = false
        var scalar: String?
        for entry in entries {
            guard case .string(let s) = entry else { return }
            if s == "null" {
                hasNull = true
            } else if scalar == nil {
                scalar = s
            } else {
                return
            }
        }

        guard hasNull, let scalar else { return }
        object["type"] = .string(scalar)
        object["nullable"] = .bool(true)
    }

    /// Notion-style MCP nested schemas carry `properties`/`required` without an
    /// explicit `type`. Gemini then complains the keys are "only allowed for
    /// OBJECT type". See opencode PR #13150.
    private static func inferObjectTypeIfPropertiesPresent(_ object: inout [String: JSONValue]) {
        guard object["type"] == nil else { return }
        if object["properties"] != nil || object["required"] != nil {
            object["type"] = .string("object")
        }
    }

    /// `properties` and `required` are only valid on object types — Gemini
    /// rejects them on `string`, `array`, etc. See opencode PR #11888.
    private static func stripObjectShapeFromNonObjectTypes(_ object: inout [String: JSONValue]) {
        guard case .string(let typeString) = object["type"], typeString.lowercased() != "object" else {
            return
        }
        object["properties"] = nil
        object["required"] = nil
    }

    /// Direct fix for `required[i]: property is not defined` (opencode #3140):
    /// drop entries that don't reference a declared property. Empty result drops
    /// the key entirely so we don't emit a redundant empty array.
    private static func filterRequiredAgainstProperties(_ object: inout [String: JSONValue]) {
        guard case .array(let required) = object["required"] else { return }

        let declared: Set<String> = {
            guard case .object(let properties) = object["properties"] else { return [] }
            return Set(properties.keys)
        }()

        let filtered = required.filter { entry in
            guard case .string(let name) = entry else { return false }
            return declared.contains(name)
        }

        guard filtered.count < required.count else { return }
        object["required"] = filtered.isEmpty ? nil : .array(filtered)
    }

    /// Stable provider item id derived from a logical call/prefix identity.
    /// Random ids make an otherwise byte-identical conversation miss remote
    /// prompt caches on every retry and follow-up.
    static func stableResponsesItemID(prefix: String, source: String) -> String {
        let digest = SHA256.hash(data: Data(source.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return prefix + String(hex.prefix(32))
    }

    /// OpenAI strict function schemas require every object property to be
    /// listed in `required` and `additionalProperties` to be false, recursively.
    /// Return false for incomplete schemas so the request explicitly chooses
    /// best-effort validation rather than claiming a contract it cannot honor.
    static func isStrictResponsesToolSchema(_ schema: JSONValue?) -> Bool {
        guard let schema else { return false }

        func isStrict(_ value: JSONValue) -> Bool {
            guard case .object(let object) = value else { return true }

            let isObjectType: Bool = {
                guard case .string(let type) = object["type"] else { return false }
                return type == "object"
            }()
            if isObjectType || object["properties"] != nil {
                guard case .bool(false) = object["additionalProperties"] else {
                    return false
                }
                let properties: [String: JSONValue]
                if case .object(let declared) = object["properties"] {
                    properties = declared
                } else {
                    properties = [:]
                }
                let requiredValues: [JSONValue]
                if case .array(let declared) = object["required"] {
                    requiredValues = declared
                } else {
                    requiredValues = []
                }
                let required = Set(requiredValues.compactMap { value -> String? in
                    guard case .string(let name) = value else { return nil }
                    return name
                })
                guard required == Set(properties.keys),
                    properties.values.allSatisfy(isStrict)
                else { return false }
            }

            if let items = object["items"], !isStrict(items) { return false }
            for key in ["anyOf", "oneOf", "allOf"] {
                if case .array(let alternatives) = object[key],
                    !alternatives.allSatisfy(isStrict)
                {
                    return false
                }
            }
            return true
        }

        guard case .object(let root) = schema,
            case .string("object") = root["type"]
        else { return false }
        return isStrict(schema)
    }

    /// Reject options that the selected protocol cannot carry before HTTP.
    /// Compatible Chat/Responses endpoints receive the explicit extensions.
    func validateSamplingExtensions(for providerType: RemoteProviderType) throws {
        if let reason = RequestValidator.repetitionPenaltyReason(repetition_penalty) {
            throw RemoteProviderServiceError.unsupportedParameter(reason)
        }
        var unsupported: [String] = []
        if providerType == .anthropic || providerType == .openAICodex {
            if seed != nil { unsupported.append("seed") }
        }
        if providerType == .anthropic || providerType == .gemini || providerType == .openAICodex {
            if repetition_penalty != nil { unsupported.append("repetition_penalty") }
        }
        if !unsupported.isEmpty {
            throw RemoteProviderServiceError.unsupportedParameter(
                "This provider protocol cannot represent: \(unsupported.joined(separator: ", ")).")
        }
    }

    /// Convert to Open Responses API request format
    func toOpenResponsesRequest(alwaysUseInputItems: Bool = false) throws -> OpenResponsesRequest {
        try validateSamplingExtensions(for: .openResponses)
        var unsupported: [String] = []
        if stop?.isEmpty == false { unsupported.append("stop") }
        if frequency_penalty != nil { unsupported.append("frequency_penalty") }
        if presence_penalty != nil { unsupported.append("presence_penalty") }
        guard unsupported.isEmpty else {
            throw RemoteProviderServiceError.unsupportedParameter(
                "The Responses protocol does not represent these request options: \(unsupported.joined(separator: ", "))."
            )
        }
        var inputItems: [OpenResponsesInputItem] = []
        var instructions: String?

        // Responses pairs function_call <-> function_call_output by call_id; an
        // unmatched item 400s ("No tool call found for function call output" /
        // "No tool output found for function call"). Collapse same-id duplicates
        // then drop orphaned half-pairs first, mirroring the Anthropic, Gemini,
        // and OpenAI-compat paths.
        let pairedMessages = RemoteProviderService.enforcingToolUseResultPairing(
            RemoteProviderService.mergingDuplicateToolResults(messages),
            provider: "openResponses"
        )
        for msg in pairedMessages {
            switch msg.role {
            case "system":
                // System messages become instructions
                if let content = msg.content {
                    if let existing = instructions {
                        instructions = existing + "\n" + content
                    } else {
                        instructions = content
                    }
                }

            case "developer":
                if let content = msg.content {
                    inputItems.append(
                        .message(
                            OpenResponsesMessageItem(
                                role: "developer",
                                content: .text(content)
                            )
                        )
                    )
                }

            case "user":
                let firstPreparedItem = inputItems.count
                // User messages become message input items. Image content
                // parts translate to `input_image` parts (the Responses API
                // accepts data URIs in `image_url`). Preserve each image's
                // requested `detail`; silently dropping audio/video would lie
                // about what the model received, so reject those modalities.
                var mediaParts: [OpenResponsesContentPart] = []
                if let parts = msg.contentParts {
                    for part in parts {
                        switch part {
                        case .text:
                            continue
                        case .imageUrl(let url, let detail):
                            mediaParts.append(
                                .inputImage(
                                    OpenResponsesInputImagePart(
                                        imageUrl: url,
                                        detail: detail
                                    )
                                )
                            )
                        case .audioInput:
                            throw RemoteProviderServiceError.unsupportedParameter(
                                "OpenAI Responses audio input is not implemented by this client. Remove the audio attachment and retry."
                            )
                        case .videoUrl:
                            throw RemoteProviderServiceError.unsupportedParameter(
                                "OpenAI Responses video input is not supported. Remove the video attachment and retry."
                            )
                        }
                    }
                }
                if mediaParts.isEmpty {
                    if let content = msg.content {
                        let msgContent = OpenResponsesMessageContent.text(content)
                        inputItems.append(.message(OpenResponsesMessageItem(role: "user", content: msgContent)))
                    }
                } else {
                    var parts: [OpenResponsesContentPart] = []
                    if let content = msg.content, RemoteProviderService.hasMeaningfulText(content) {
                        parts.append(.inputText(OpenResponsesInputTextPart(text: content)))
                    }
                    parts.append(contentsOf: mediaParts)
                    inputItems.append(
                        .message(OpenResponsesMessageItem(role: "user", content: .parts(parts)))
                    )
                }

                if inputItems.count > firstPreparedItem,
                    let preserved = msg.responses_output_items?.first,
                    case .object(var fields) = preserved,
                    fields["type"] == .string("message") || fields["type"] == nil,
                    let rendered = try? JSONEncoder.osaurusCanonical().encode(inputItems[firstPreparedItem]),
                    case .object(let prepared) = try? JSONDecoder().decode(JSONValue.self, from: rendered)
                {
                    // The original JSON contributes identity/future metadata;
                    // the privacy/media pipeline owns the actual payload.
                    fields["type"] = .string("message")
                    fields["role"] = .string("user")
                    fields["content"] = prepared["content"]
                    inputItems[firstPreparedItem] = .raw(.object(fields))
                }

            case "assistant":
                // Prefer the provider-authored output Items when available.
                // This is the only lossless way to retain assistant phase,
                // item ids, and item types across a stateless follow-up.
                if let nativeItems = msg.responses_output_items, !nativeItems.isEmpty {
                    inputItems.append(contentsOf: nativeItems.map(OpenResponsesInputItem.raw))
                    continue
                }
                if let toolCalls = msg.tool_calls, !toolCalls.isEmpty {
                    // Emit any text content first
                    if let content = msg.content, !content.isEmpty {
                        let msgContent = OpenResponsesMessageContent.text(content)
                        inputItems.append(.message(OpenResponsesMessageItem(role: "assistant", content: msgContent)))
                    }
                    // Re-emit the captured reasoning item immediately before its
                    // function_call(s) so a reasoning model resumes its chain
                    // instead of re-deriving it. Only populated on the Responses
                    // path (store:false + include reasoning.encrypted_content).
                    if let itemId = msg.reasoning_item_id, let encrypted = msg.reasoning_encrypted {
                        inputItems.append(
                            .reasoning(
                                OpenResponsesReasoningInputItem(
                                    id: itemId,
                                    encryptedContent: encrypted
                                )
                            )
                        )
                    }
                    // Each tool call becomes a function_call input item so the following
                    // function_call_output items have a matching call_id to reference.
                    for tc in toolCalls {
                        let itemId = Self.stableResponsesItemID(
                            prefix: "fc_",
                            source: tc.id
                        )
                        inputItems.append(
                            .functionCall(
                                OpenResponsesFunctionCall(
                                    id: itemId,
                                    status: .completed,
                                    callId: tc.id,
                                    name: tc.function.name,
                                    arguments: tc.function.arguments
                                )
                            )
                        )
                    }
                } else if let content = msg.content {
                    // Re-emit the captured reasoning item before the assistant
                    // text message too (not only before function_calls), so a
                    // reasoning model resumes its chain on plain-answer turns.
                    if let itemId = msg.reasoning_item_id, let encrypted = msg.reasoning_encrypted {
                        inputItems.append(
                            .reasoning(
                                OpenResponsesReasoningInputItem(
                                    id: itemId,
                                    encryptedContent: encrypted
                                )
                            )
                        )
                    }
                    let msgContent = OpenResponsesMessageContent.text(content)
                    inputItems.append(.message(OpenResponsesMessageItem(role: "assistant", content: msgContent)))
                }

            case "tool":
                // Tool results become function_call_output items. ALWAYS emit
                // when a call_id is present — skipping a nil/empty result would
                // re-orphan its function_call. `toolResultText` supplies a
                // non-whitespace marker for an empty result.
                if let toolCallId = msg.tool_call_id {
                    let output = RemoteProviderService.toolResultText(msg.content)
                    inputItems.append(
                        .functionCallOutput(
                            OpenResponsesFunctionCallOutputItem(
                                callId: toolCallId,
                                output: output
                            )
                        )
                    )
                }

            default:
                // Unknown role - treat as user message
                if let content = msg.content {
                    let msgContent = OpenResponsesMessageContent.text(content)
                    inputItems.append(.message(OpenResponsesMessageItem(role: "user", content: msgContent)))
                }
            }
        }

        // Convert tools
        var openResponsesTools: [OpenResponsesTool]?
        if let tools = tools {
            openResponsesTools = tools.map { tool in
                OpenResponsesTool(
                    name: tool.function.name,
                    description: tool.function.description,
                    parameters: tool.function.parameters,
                    // An explicit caller opt-out wins; an explicit opt-in is
                    // still gated on the schema so we never claim a strict
                    // contract the provider would reject.
                    strict: tool.function.strict == false
                        ? false
                        : Self.isStrictResponsesToolSchema(
                            tool.function.parameters
                        )
                )
            }
        }

        // Convert tool choice
        var openResponsesToolChoice: OpenResponsesToolChoice?
        if let choice = tool_choice {
            switch choice {
            case .auto:
                openResponsesToolChoice = .auto
            case .none:
                openResponsesToolChoice = OpenResponsesToolChoice.none
            case .required:
                openResponsesToolChoice = .required
            case .function(let fn):
                openResponsesToolChoice = .function(name: fn.function.name)
            }
        }

        // Determine input format. The shorthand only applies to plain-text
        // content: flattening a parts message through `plainText` would strip
        // its input_image parts.
        let input: OpenResponsesInput
        if !alwaysUseInputItems, inputItems.count == 1, case .message(let msg) = inputItems[0],
            msg.role == "user", case .text(let text) = msg.content
        {
            // Single text-only user message - use text shorthand
            input = .text(text)
        } else {
            input = .items(inputItems)
        }

        // A summary-only config leaves effort to the server default.
        let reasoning: OpenResponsesReasoningConfig? =
            if let reasoning_effort {
                OpenResponsesReasoningConfig(effort: reasoning_effort, summary: "auto")
            } else if requestsReasoningSummary {
                OpenResponsesReasoningConfig(effort: nil, summary: "auto")
            } else {
                nil
            }
        let isReasoningModel = OpenAIReasoningProfile.matches(modelId: model)
        let effectiveResponsesEffort = (responsesProviderOptions?.reasoning ?? reasoning)?.effort?.lowercased()
        let reasoningSuppressesSamplers =
            isReasoningModel
            && !(effectiveResponsesEffort == "none" && ModelPickerItem.officialOpenAIAcceptsNoneEffort(modelId: model))
        let responseText: OpenResponsesTextConfig? = {
            if let spec = response_format?.json_schema {
                return OpenResponsesTextConfig(
                    format: OpenResponsesTextFormat(
                        type: "json_schema", name: spec.name, schema: spec.schema, strict: spec.strict))
            }
            if response_format?.type == "json_object" {
                return OpenResponsesTextConfig(format: OpenResponsesTextFormat(type: "json_object"))
            }
            return nil
        }()

        var result = OpenResponsesRequest(
            model: model,
            input: input,
            stream: stream,
            tools: responsesProviderOptions?.tools ?? openResponsesTools,
            tool_choice: responsesProviderOptions?.toolChoice ?? openResponsesToolChoice,
            temperature: reasoningSuppressesSamplers ? nil : temperature,
            max_output_tokens: max_completion_tokens,
            top_p: reasoningSuppressesSamplers ? nil : top_p,
            instructions: instructions,
            previous_response_id: nil,
            metadata: responsesProviderOptions?.metadata,
            reasoning: responsesProviderOptions?.reasoning ?? reasoning,
            store: responsesProviderOptions?.store ?? false,
            include: responsesProviderOptions?.include ?? ["reasoning.encrypted_content"],
            parallel_tool_calls: responsesProviderOptions?.parallelToolCalls
                ?? ((responsesProviderOptions?.tools ?? openResponsesTools)?.isEmpty == false ? true : nil),
            prompt_cache_key: promptCacheKey,
            text: responsesProviderOptions?.text ?? responseText
        )
        result.top_k = top_k
        result.min_p = min_p
        result.seed = seed
        result.repetition_penalty = repetition_penalty
        result.chat_template_kwargs = chat_template_kwargs
        return result
    }

    func toCodexOpenResponsesRequest() throws -> OpenResponsesRequest {
        try validateSamplingExtensions(for: .openAICodex)
        guard chat_template_kwargs?.isEmpty != false, top_k == nil, min_p == nil else {
            throw RemoteProviderServiceError.unsupportedParameter(
                "Codex does not represent chat_template_kwargs, top_k or min_p."
            )
        }
        return try toOpenResponsesRequest(alwaysUseInputItems: true)
    }
}

extension OpenResponsesRequest {
    func toCodexOAuthPayloadData(
        sessionId: String?,
        usesResponsesLite: Bool
    ) throws -> Data {
        let encoded = try JSONEncoder.osaurusCanonical().encode(self)
        guard var object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
            return encoded
        }

        object["store"] = false
        object["include"] = ["reasoning.encrypted_content"]
        object.removeValue(forKey: "max_output_tokens")

        if let sessionId {
            object["prompt_cache_key"] = RemoteProviderService.codexPromptCacheKey(forSession: sessionId)
            let turnMetadata = try JSONSerialization.data(
                withJSONObject: [
                    "session_id": sessionId,
                    "thread_id": sessionId,
                    "request_kind": "turn",
                ],
                options: .osaurusCanonical
            )
            var clientMetadata = object["client_metadata"] as? [String: Any] ?? [:]
            clientMetadata["x-codex-turn-metadata"] = String(
                decoding: turnMetadata,
                as: UTF8.self
            )
            object["client_metadata"] = clientMetadata
        }

        if var reasoning = object["reasoning"] as? [String: Any] {
            reasoning["context"] = "all_turns"
            object["reasoning"] = reasoning
        }

        if usesResponsesLite {
            guard let sessionId else {
                throw EncodingError.invalidValue(
                    "missing session id",
                    .init(
                        codingPath: [],
                        debugDescription: "Codex Responses Lite requires a stable session id"
                    )
                )
            }
            guard var input = object["input"] as? [Any] else {
                throw EncodingError.invalidValue(
                    object["input"] as Any,
                    .init(
                        codingPath: [],
                        debugDescription: "Codex Responses Lite requires an input-item array"
                    )
                )
            }

            // Responses Lite carries tool declarations and base instructions
            // as developer input items rather than top-level fields. Tools
            // nested inside a namespace stay type-tagged: codex-rs serializes
            // `ResponsesApiNamespaceTool` with `tag = "type"`, and the backend
            // 400s on `input[0].tools[0].tools[0].type` when it is missing.
            let functionTools = (object["tools"] as? [[String: Any]] ?? []).map { tool in
                var nested = tool
                nested["type"] = "function"
                return nested
            }
            let tools: [Any] =
                functionTools.isEmpty
                ? []
                : [
                    [
                        "type": "namespace",
                        "name": "functions",
                        "description": "",
                        "tools": functionTools,
                    ] as [String: Any]
                ]
            let toolsData = try JSONSerialization.data(
                withJSONObject: tools,
                options: .osaurusCanonical
            )
            let additionalToolsID = RemoteChatRequest.stableResponsesItemID(
                prefix: "at_",
                source: sessionId + "|additional-tools|"
                    + String(decoding: toolsData, as: UTF8.self)
            )
            var prefix: [Any] = [
                [
                    "id": additionalToolsID,
                    "type": "additional_tools",
                    "role": "developer",
                    "tools": tools,
                ] as [String: Any]
            ]
            if let instructions = object["instructions"] as? String, !instructions.isEmpty {
                prefix.append([
                    "id": RemoteChatRequest.stableResponsesItemID(
                        prefix: "msg_",
                        source: sessionId + "|instructions|" + instructions
                    ),
                    "type": "message",
                    "role": "developer",
                    "content": [
                        [
                            "type": "input_text",
                            "text": instructions,
                        ]
                    ],
                    "internal_chat_message_metadata_passthrough": [
                        "content_item_kinds": ["model.base_instructions"]
                    ],
                ] as [String: Any])
            }
            input.insert(contentsOf: prefix, at: 0)
            object["input"] = Self.strippingImageDetail(from: input)
            object.removeValue(forKey: "tools")
            object.removeValue(forKey: "instructions")

            object["tool_choice"] = "auto"
            object["parallel_tool_calls"] = false

            var reasoning = object["reasoning"] as? [String: Any] ?? [:]
            reasoning["context"] = "all_turns"
            object["reasoning"] = reasoning
        }

        return try JSONSerialization.data(withJSONObject: object, options: .osaurusCanonical)
    }

    /// Responses Lite does not accept the public Responses API's image
    /// `detail` hint. Remove it recursively from input images, including tool
    /// outputs, while preserving all other content fields.
    private static func strippingImageDetail(from value: Any) -> Any {
        if let array = value as? [Any] {
            return array.map(Self.strippingImageDetail)
        }
        guard var dictionary = value as? [String: Any] else {
            return value
        }
        if dictionary["type"] as? String == "input_image" {
            dictionary.removeValue(forKey: "detail")
        }
        for (key, nested) in dictionary {
            dictionary[key] = Self.strippingImageDetail(from: nested)
        }
        return dictionary
    }
}

// MARK: - Top-level parameter schema sanitization

extension RemoteProviderService {
    /// Whether the provider route needs the tool schema narrowed for wire
    /// compatibility. This is not local validation weakening: Osaurus still
    /// validates tool calls against the original schema. The narrowed copy is
    /// only what we advertise to remote providers that reject restricted
    /// top-level JSON Schema keys.
    ///
    /// OpenAI's official API 400s with `invalid_function_parameters` on
    /// top-level `oneOf`/`anyOf`/`allOf`/`enum`/`const`/`not` (nested uses are
    /// accepted); Azure OpenAI runs the same validator, and Anthropic's
    /// Messages API rejects top-level `oneOf`/`allOf`/`anyOf` on
    /// `input_schema`. Osaurus Router is a provider-agnostic fan-out boundary,
    /// so it uses the strict wire subset regardless of the current model's
    /// upstream.
    static func enforcesTopLevelParameterSchemaRestrictions(
        providerType: RemoteProviderType,
        host: String
    ) -> Bool {
        switch providerType {
        case .azureOpenAI, .openAICodex, .anthropic: return true
        default: break
        }
        let normalizedHost = host.lowercased()
        return normalizedHost == "api.openai.com" || normalizedHost.hasSuffix(".openai.com")
    }

    /// JSON Schema combinators the providers above forbid at the top level
    /// of a function's `parameters` object.
    private static let restrictedTopLevelSchemaKeys: Set<String> = [
        "oneOf", "anyOf", "allOf", "enum", "const", "not",
    ]

    /// Strip only the top-level offenders; everything nested is preserved.
    /// Osaurus's own preflight still validates tool arguments against the
    /// full schema, so the constraint is enforced locally — it's just not
    /// advertised to a provider that would reject the request outright.
    static func strippingRestrictedTopLevelSchemaKeys(_ tool: Tool) -> Tool {
        guard case .object(let object)? = tool.function.parameters else { return tool }
        let sanitized = object.filter { !restrictedTopLevelSchemaKeys.contains($0.key) }
        guard sanitized.count != object.count else { return tool }
        return Tool(
            type: tool.type,
            function: ToolFunction(
                name: tool.function.name,
                description: tool.function.description,
                parameters: .object(sanitized),
                strict: tool.function.strict
            )
        )
    }
}

// MARK: - Static Factory for Creating Services

extension RemoteProviderService {
    /// Fetch models from a remote provider and create a service instance
    public static func fetchModels(from provider: RemoteProvider) async throws -> [String] {
        if provider.providerType == .openAICodex {
            guard var tokens = await provider.getOAuthTokensOffMainActor() else {
                throw OpenAICodexOAuthError.missingSignInTokens
            }
            if tokens.isExpired {
                let refreshed = try await OpenAICodexOAuthService.refresh(tokens)
                _ = await RemoteProviderKeychain.saveOAuthTokensOffMainActor(refreshed, for: provider.id)
                tokens = refreshed
            }
            return await OpenAICodexOAuthService.availableModels(for: tokens)
        }

        // xAI (Grok) OAuth tokens are denied access to the `/models` endpoint
        // (HTTP 403), so — like Codex — surface the built-in catalog instead of
        // a live query. Chat completions still authorize with the Bearer token.
        if provider.authType == .xaiOAuth {
            return XAIOAuthService.supportedModels
        }

        if provider.providerType == .anthropic {
            guard let baseURL = provider.url(for: "/models") else {
                throw RemoteProviderServiceError.invalidURL
            }
            return try await fetchAnthropicModels(
                baseURL: baseURL,
                headers: await provider.resolvedHeadersOffMainActor(),
                timeout: min(provider.timeout, 30)
            )
        }

        // Gemini uses a different models response format
        if provider.providerType == .gemini {
            return try await fetchGeminiModels(from: provider)
        }



        if isFireworksProvider(provider) {
            return try await fetchFireworksModels(from: provider)
        }

        if isVeniceProvider(provider) {
            return try await fetchVeniceModelsDiscovery(from: provider).chatModelIDs
        }

        return try await fetchOpenAICompatibleModels(from: provider)
    }

    static func isVeniceProvider(_ provider: RemoteProvider) -> Bool {
        provider.host.lowercased() == "api.venice.ai"
    }

    /// Venice's OpenAI-compatible `/models` response also includes billable
    /// image/video entries. Decode those into a separate media catalog and
    /// return only `type=text` ids to chat/spawn consumers.
    static func fetchVeniceModelsDiscovery(
        from provider: RemoteProvider
    ) async throws -> VeniceModelDiscovery {
        guard let url = provider.url(for: "/models?type=all") else {
            throw RemoteProviderServiceError.invalidURL
        }
        let request = modelDiscoveryRequest(
            url: url,
            headers: await provider.resolvedHeadersOffMainActor(),
            timeout: provider.timeout
        )
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await GlobalProxySettings.sharedSession().data(for: request)
        } catch {
            throw RemoteProviderServiceError.requestFailed(
                "Network error: \(ProviderDiagnosticRedactor.safe(error.localizedDescription, maxLength: 240))"
            )
        }
        guard let http = response as? HTTPURLResponse else {
            throw RemoteProviderServiceError.invalidResponse
        }
        if let rateLimited = RemoteProviderServiceError.rateLimited(from: http) {
            throw rateLimited
        }
        guard http.statusCode < 400 else {
            throw RemoteProviderServiceError.requestFailed(
                extractErrorMessage(from: data, statusCode: http.statusCode)
            )
        }
        do {
            return try VeniceModelDiscovery.decode(
                data,
                providerID: provider.id,
                providerName: provider.name
            )
        } catch {
            throw RemoteProviderServiceError.requestFailed(
                "Invalid Venice /models response: \(ProviderDiagnosticRedactor.safe(error.localizedDescription, maxLength: 240))"
            )
        }
    }

    /// Fetch models from an OpenAI-compatible `/models` endpoint.
    static func fetchOpenAICompatibleModels(from provider: RemoteProvider) async throws -> [String] {
        try await fetchOpenAICompatibleModelsDiscovery(from: provider).models
    }

    /// Per-model context windows advertised by an OpenAI-compatible `/models`
    /// endpoint, alongside the discovered ids. Servers outside the strict
    /// OpenAI schema commonly report the window under a vendor key (vLLM's
    /// `max_model_len`, OpenRouter/LM Studio's `context_length`, llama.cpp's
    /// `max_context_length`, gateway-style `context_window`, DeepInfra's nested
    /// `metadata.context_length`); honoring it
    /// keeps the chat budget from collapsing to the 128k unknown-metadata
    /// fallback.
    struct OpenAICompatibleModelDiscovery: Sendable {
        let models: [String]
        /// Model id -> advertised context window in tokens. Only ids whose
        /// entry carried a positive window appear here.
        let contextLengths: [String: Int]
    }

    /// Like `fetchModels(from:)` but also surfaces per-model context windows
    /// when the provider's `/models` route is the OpenAI-compatible one.
    /// Every other provider family keeps its existing discovery path and
    /// returns an empty context map.
    public static func fetchModelsDiscovery(
        from provider: RemoteProvider
    ) async throws -> (models: [String], contextLengths: [String: Int]) {
        // Mirror `fetchModels`' routing: only requests that would fall through
        // to the OpenAI-compatible endpoint take the discovery variant.
        if isOpenAICompatibleModelDiscoveryProvider(provider.providerType),
            provider.authType != .xaiOAuth,
            !isFireworksProvider(provider),
            !isVeniceProvider(provider)
        {
            let discovery = try await fetchOpenAICompatibleModelsDiscovery(from: provider)
            if RemoteReasoningPolicy.isOllamaProvider(provider) {
                await OllamaModelCatalog.fetchAndStoreCapabilities(for: provider, models: discovery.models)
            }
            return (discovery.models, discovery.contextLengths)
        }
        // ChatGPT/Codex sign-in models expose their real per-model window via
        // the same catalog `fetchModels` already queries. `fetchModels` populates
        // `lastDiscoverySummary` as a side effect, so read the windows back from
        // there rather than fetching the catalog twice.
        if provider.providerType == .openAICodex {
            let models = try await fetchModels(from: provider)
            return (models, OpenAICodexOAuthService.lastContextWindows)
        }
        // Anthropic's Models API publishes per-model thinking/effort
        // capabilities and `max_input_tokens`; keep both for the picker and
        // the request builder instead of falling back to 128k / no reasoning.
        if provider.providerType == .anthropic {
            guard let baseURL = provider.url(for: "/models") else {
                throw RemoteProviderServiceError.invalidURL
            }
            let infos = try await fetchAnthropicModelInfos(
                baseURL: baseURL,
                headers: await provider.resolvedHeadersOffMainActor(),
                timeout: min(provider.timeout, 30)
            )
            AnthropicModelCatalog.replace(providerId: provider.id, models: infos)
            return (infos.map(\.id), AnthropicModelCatalog.contextLengths(of: infos))
        }
        // Grok/SuperGrok sign-in models have no live catalog to read windows
        // from (the OAuth token 403s on `/models`), so surface the
        // documented windows alongside the built-in model catalog instead.
        // If the user has also configured a separate xAI provider with an
        // API key, that route isn't 403'd — its live discovery is preferred
        // per model over the hardcoded table.
        if provider.authType == .xaiOAuth {
            let models = try await fetchModels(from: provider)
            let contextLengths = await xaiContextWindows(preferringLiveOver: provider)
            return (models, contextLengths)
        }
        return (try await fetchModels(from: provider), [:])
    }

    /// Merges `XAIOAuthService.contextWindows` with live-discovered windows
    /// from any other connected xAI provider on the same host authenticated
    /// via API key rather than OAuth. The API-key route can reach `/models`,
    /// so its per-model windows — being current rather than a point-in-time
    /// docs.x.ai snapshot — take priority where available.
    @MainActor
    private static func xaiContextWindows(preferringLiveOver oauthProvider: RemoteProvider) -> [String: Int] {
        var windows = XAIOAuthService.contextWindows
        let manager = RemoteProviderManager.shared
        let liveProviders = manager.configuration.providers.filter { candidate in
            candidate.id != oauthProvider.id
                && candidate.authType != .xaiOAuth
                && candidate.host.caseInsensitiveCompare(oauthProvider.host) == .orderedSame
                && (manager.providerStates[candidate.id]?.isConnected ?? false)
        }
        for candidate in liveProviders {
            for model in windows.keys {
                if let liveWindow = manager.customProviderContextLength(
                    providerId: candidate.id, unprefixedModelId: model
                ) {
                    windows[model] = liveWindow
                }
            }
        }
        return windows
    }

    static func fetchOpenAICompatibleModelsDiscovery(
        from provider: RemoteProvider
    ) async throws -> OpenAICompatibleModelDiscovery {
        // OpenAI-compatible providers use /models endpoint
        guard let url = provider.url(for: "/models") else {
            throw RemoteProviderServiceError.invalidURL
        }

        let request = modelDiscoveryRequest(
            url: url,
            headers: await provider.resolvedHeadersOffMainActor(),
            timeout: provider.timeout
        )

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await GlobalProxySettings.sharedSession().data(for: request)
        } catch {
            let diagnostics = ProviderReplayDiagnosticBundle(
                phase: "model_discovery",
                request: request,
                transportError: error,
                configuredSecretHeaderKeys: provider.secretHeaderKeys
            )
            throw RemoteProviderServiceError.requestFailedWithDiagnostics(
                "Network error: \(ProviderDiagnosticRedactor.safe(error.localizedDescription, maxLength: 240))",
                diagnostics
            )
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            let diagnostics = ProviderReplayDiagnosticBundle(
                phase: "model_discovery",
                request: request,
                configuredSecretHeaderKeys: provider.secretHeaderKeys
            )
            throw RemoteProviderServiceError.invalidResponse.attachingReplayDiagnostics(diagnostics)
        }

        let diagnostics = ProviderReplayDiagnosticBundle(
            phase: "model_discovery",
            request: request,
            response: httpResponse,
            responseData: data,
            configuredSecretHeaderKeys: provider.secretHeaderKeys
        )
        // Typed rate-limit/unavailable before the generic decode path so the
        // connect phase can honor Retry-After with a bounded retry. Model
        // discovery is an idempotent GET, so a plain 503 (no Retry-After) is
        // also safe to classify as retryable here — unlike the chat path,
        // where only explicit throttle responses are typed.
        if let rateLimited = RemoteProviderServiceError.rateLimited(from: httpResponse) {
            throw rateLimited
        }
        if httpResponse.statusCode == 503 {
            throw RemoteProviderServiceError.rateLimited(retryAfter: nil, statusCode: 503)
        }
        do {
            return try decodeOpenAICompatibleModelsDiscovery(
                data: data,
                statusCode: httpResponse.statusCode,
                provider: provider
            )
        } catch let error as RemoteProviderServiceError {
            if httpResponse.statusCode >= 400,
                let refined = await refineMCPServerMisconfiguration(for: provider)
            {
                throw refined.attachingReplayDiagnostics(diagnostics)
            }
            throw error.attachingReplayDiagnostics(diagnostics)
        } catch {
            throw RemoteProviderServiceError.requestFailedWithDiagnostics(
                "Invalid /models response: \(ProviderDiagnosticRedactor.safe(error.localizedDescription, maxLength: 240))",
                diagnostics
            )
        }
    }

    static func decodeOpenAICompatibleModelsResponse(
        data: Data,
        statusCode: Int,
        provider: RemoteProvider
    ) throws -> [String] {
        try decodeOpenAICompatibleModelsDiscovery(
            data: data,
            statusCode: statusCode,
            provider: provider
        ).models
    }

    /// One entry of an OpenAI-compatible `/models` list, keeping the vendor
    /// context-window keys the shared serving struct (`OpenAIModel`) has no
    /// business encoding back out.
    private struct OpenAICompatibleModelEntry: Decodable {
        let id: String
        let maxModelLen: Int?
        let contextLength: Int?
        let maxContextLength: Int?
        let contextWindow: Int?
        let metadataContextLength: Int?

        private enum CodingKeys: String, CodingKey {
            case id
            case maxModelLen = "max_model_len"
            case contextLength = "context_length"
            case maxContextLength = "max_context_length"
            case contextWindow = "context_window"
            case metadata
        }

        private enum MetadataCodingKeys: String, CodingKey {
            case contextLength = "context_length"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            // These keys were ignored entirely before context discovery; an
            // off-spec value (float, numeric string) must degrade to nil, not
            // fail the whole `/models` decode for the provider.
            maxModelLen = Self.lenientInt(container, .maxModelLen)
            contextLength = Self.lenientInt(container, .contextLength)
            maxContextLength = Self.lenientInt(container, .maxContextLength)
            contextWindow = Self.lenientInt(container, .contextWindow)
            // DeepInfra nests the window one level down, under `metadata`.
            // Other servers use that key for anything (null, a string, an
            // unrelated object), so a non-object value just means no window.
            if let metadata = try? container.nestedContainer(
                keyedBy: MetadataCodingKeys.self,
                forKey: .metadata
            ) {
                metadataContextLength = Self.lenientInt(metadata, .contextLength)
            } else {
                metadataContextLength = nil
            }
        }

        private static func lenientInt<Key: CodingKey>(
            _ container: KeyedDecodingContainer<Key>, _ key: Key
        ) -> Int? {
            if let int = try? container.decode(Int.self, forKey: key) { return int }
            if let double = try? container.decode(Double.self, forKey: key), double.isFinite {
                return Int(exactly: double.rounded())
            }
            if let string = try? container.decode(String.self, forKey: key) {
                return Int(string.trimmingCharacters(in: .whitespaces))
            }
            return nil
        }

        /// First positive vendor-reported window, in the order the keys are
        /// most specific: vLLM, then OpenRouter/LM Studio, then llama.cpp,
        /// then gateway-style `context_window`, then DeepInfra's nested
        /// `metadata.context_length`.
        var advertisedContextLength: Int? {
            [maxModelLen, contextLength, maxContextLength, contextWindow, metadataContextLength]
                .compactMap { $0 }
                .first { $0 > 0 }
        }
    }

    private struct OpenAICompatibleModelList: Decodable {
        let data: [OpenAICompatibleModelEntry]

        private enum CodingKeys: String, CodingKey {
            case data
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // A missing `data` key means the response isn't OpenAI-shaped at
            // all and must stay a decode failure — it's what routes off-schema
            // servers to the manual-model fallback. But `"data": null` is a
            // server with zero models: Ollama serializes an empty catalog
            // that way (Go marshals a nil slice as null), and that's a valid,
            // empty list rather than an error.
            guard container.contains(.data) else {
                throw DecodingError.keyNotFound(
                    CodingKeys.data,
                    DecodingError.Context(
                        codingPath: container.codingPath,
                        debugDescription: "No 'data' key in /models response"
                    )
                )
            }
            data =
                try container.decodeIfPresent([OpenAICompatibleModelEntry].self, forKey: .data)
                ?? []
        }
    }

    static func decodeOpenAICompatibleModelsDiscovery(
        data: Data,
        statusCode: Int,
        provider: RemoteProvider
    ) throws -> OpenAICompatibleModelDiscovery {
        if statusCode >= 400 {
            let errorMessage = extractErrorMessage(from: data, statusCode: statusCode)
            if canUseManualModelDiscoveryFallback(for: provider, statusCode: statusCode),
                let fallbackModels = manualModelDiscoveryFallback(for: provider)
            {
                return OpenAICompatibleModelDiscovery(models: fallbackModels, contextLengths: [:])
            }
            throw RemoteProviderServiceError.requestFailed(errorMessage)
        }

        do {
            let modelsResponse = try JSONDecoder().decode(OpenAICompatibleModelList.self, from: data)
            let entries = modelsResponse.data
            var contextLengths: [String: Int] = [:]
            for entry in entries {
                if let contextLength = entry.advertisedContextLength {
                    contextLengths[entry.id] = contextLength
                }
            }
            return OpenAICompatibleModelDiscovery(
                models: entries.map { $0.id },
                contextLengths: contextLengths
            )
        } catch {
            if let fallbackModels = manualModelDiscoveryFallback(for: provider) {
                return OpenAICompatibleModelDiscovery(models: fallbackModels, contextLengths: [:])
            }
            throw error
        }
    }

    /// After model discovery fails with an HTTP error on an OpenAI-compatible
    /// provider, probe the base URL with an MCP `initialize` handshake. Users
    /// sometimes paste an MCP endpoint (e.g. https://runalyze.com/mcp) into
    /// the API provider form; `<base>/models` then 404s with an unhelpful
    /// "Not Found". When the base URL answers like an MCP server, replace the
    /// generic failure with guidance pointing at Tools > Connections. Returns
    /// nil (keep the original error) for other provider types, on any
    /// transport failure, or when the response doesn't look like MCP.
    static func refineMCPServerMisconfiguration(
        for provider: RemoteProvider,
        headers: [String: String]? = nil
    ) async -> RemoteProviderServiceError? {
        guard provider.providerType == .openaiLegacy || provider.providerType == .openResponses,
            let url = provider.baseURL
        else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        // Bounded tighter than discovery: a streamable HTTP server may hold
        // the SSE response open, and this probe only refines an error message.
        request.timeoutInterval = min(modelDiscoveryTimeout(provider.timeout), 10)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        // `headers` lets the connect-test path pass its already-resolved
        // header set (the test API key never reaches the Keychain).
        let resolved: [String: String]
        if let headers {
            resolved = headers
        } else {
            resolved = await provider.resolvedHeadersOffMainActor()
        }
        for (key, value) in resolved where isSafeHeader(name: key, value: value) {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.httpBody = MCPAuthFailureProbe.handshakeBody()
        guard
            let (data, response) = try? await GlobalProxySettings.sharedSession().data(for: request),
            let http = response as? HTTPURLResponse,
            RemoteProviderMCPDetection.looksLikeMCPServer(response: http, body: data)
        else { return nil }
        return .mcpEndpointDetected
    }

    /// Builds a bounded `/models` request so provider connect tests do not hang
    /// longer than the user-configured discovery timeout.
    static func modelDiscoveryRequest(
        url: URL,
        headers: [String: String],
        timeout: TimeInterval
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = modelDiscoveryTimeout(timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        for (key, value) in headers where isSafeHeader(name: key, value: value) {
            request.setValue(value, forHTTPHeaderField: key)
        }

        return request
    }

    /// Reject header names/values that contain characters Foundation's
    /// `URLRequest.setValue(_:forHTTPHeaderField:)` can choke on — CR/LF (the
    /// classic header-injection / request-splitting vector) and other control
    /// characters. Applied as defense-in-depth at the wire boundary so a
    /// malformed custom header (from config or a paste) is dropped rather than
    /// crashing the request or smuggling an extra header line upstream. An
    /// empty name is also rejected.
    static func isSafeHeader(name: String, value: String) -> Bool {
        if name.isEmpty { return false }
        let hasControl: (String) -> Bool = { text in
            text.unicodeScalars.contains { scalar in
                // Disallow C0 controls (incl. CR, LF, tab) and DEL.
                scalar.value < 0x20 || scalar.value == 0x7F
            }
        }
        return !hasControl(name) && !hasControl(value)
    }

    static func modelDiscoveryTimeout(_ timeout: TimeInterval) -> TimeInterval {
        guard timeout.isFinite else { return 30 }
        return min(max(timeout, 1), 30)
    }

    private static func canUseManualModelDiscoveryFallback(
        for provider: RemoteProvider,
        statusCode: Int
    ) -> Bool {
        guard isOpenAICompatibleModelDiscoveryProvider(provider.providerType) else {
            return false
        }

        switch statusCode {
        case 400, 404, 405, 406, 410, 415, 422, 501:
            return true
        default:
            return false
        }
    }

    private static func manualModelDiscoveryFallback(for provider: RemoteProvider) -> [String]? {
        guard isOpenAICompatibleModelDiscoveryProvider(provider.providerType) else {
            return nil
        }

        let manualModels = provider.mergedModelIds(discovered: [])
        return manualModels.isEmpty ? nil : manualModels
    }

    private static func isOpenAICompatibleModelDiscoveryProvider(_ providerType: RemoteProviderType) -> Bool {
        switch providerType {
        case .openaiLegacy, .openResponses, .azureOpenAI:
            return true
        case .anthropic, .openAICodex, .gemini:
            return false
        }
    }

    /// Fetch models from Gemini API (different response format from OpenAI)
    private static func fetchGeminiModels(from provider: RemoteProvider) async throws -> [String] {
        guard let url = provider.url(for: "/models") else {
            throw RemoteProviderServiceError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        // Add provider headers (includes x-goog-api-key)
        for (key, value) in await provider.resolvedHeadersOffMainActor() {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = min(provider.timeout, 30)
        // One-shot session with a custom timeout (can't use the shared
        // default-config session). Invalidate so it doesn't leak.
        let session = GlobalProxySettings.makeSession(base: config)
        defer { session.finishTasksAndInvalidate() }

        let (data, response) = try await session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw RemoteProviderServiceError.invalidResponse
        }

        if httpResponse.statusCode >= 400 {
            let errorMessage = extractErrorMessage(from: data, statusCode: httpResponse.statusCode)
            throw RemoteProviderServiceError.requestFailed(errorMessage)
        }

        // Parse Gemini models response
        let modelsResponse = try JSONDecoder().decode(GeminiModelsResponse.self, from: data)

        // Filter to models that support generateContent and strip "models/" prefix
        let models = (modelsResponse.models ?? [])
            .filter { model in
                guard let methods = model.supportedGenerationMethods else { return false }
                return methods.contains("generateContent")
            }
            .map { $0.modelId }

        guard !models.isEmpty else {
            throw RemoteProviderServiceError.noModelsAvailable
        }

        return models
    }

    /// Fetch all model ids from the Anthropic `/v1/models` endpoint, handling pagination.
    ///
    /// Shared between `fetchModels(from:)` and `RemoteProviderManager.testAnthropicConnection`.
    static func fetchAnthropicModels(
        baseURL: URL,
        headers: [String: String],
        timeout: TimeInterval = 30
    ) async throws -> [String] {
        try await fetchAnthropicModelInfos(baseURL: baseURL, headers: headers, timeout: timeout).map(\.id)
    }

    /// Like `fetchAnthropicModels` but keeps each entry's capability, context,
    /// and lifecycle metadata.
    static func fetchAnthropicModelInfos(
        baseURL: URL,
        headers: [String: String],
        timeout: TimeInterval = 30
    ) async throws -> [AnthropicModelInfo] {
        var allModels: [AnthropicModelInfo] = []
        var afterId: String?

        while true {
            guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
                throw RemoteProviderServiceError.invalidURL
            }
            var queryItems = [URLQueryItem(name: "limit", value: "1000")]
            if let afterId = afterId {
                queryItems.append(URLQueryItem(name: "after_id", value: afterId))
            }
            components.queryItems = queryItems

            guard let url = components.url else {
                throw RemoteProviderServiceError.invalidURL
            }

            let request = modelDiscoveryRequest(url: url, headers: headers, timeout: timeout)

            let (data, response) = try await GlobalProxySettings.sharedSession().data(for: request)

            guard let httpResponse = response as? HTTPURLResponse else {
                throw RemoteProviderServiceError.invalidResponse
            }

            if httpResponse.statusCode >= 400 {
                let errorMessage = extractErrorMessage(from: data, statusCode: httpResponse.statusCode)
                throw RemoteProviderServiceError.requestFailed(errorMessage)
            }

            let modelsResponse = try JSONDecoder().decode(AnthropicModelsResponse.self, from: data)
            allModels.append(contentsOf: modelsResponse.data)

            if modelsResponse.has_more, let lastId = modelsResponse.last_id {
                afterId = lastId
            } else {
                break
            }
        }

        return allModels
    }

    /// Fireworks' OpenAI-compatible `/inference/v1/models` only lists the
    /// account's default/deployed serverless models (a handful), not the full
    /// serverless catalog. Detect Fireworks by host so discovery can augment
    /// the standard `/models` result with the public catalog.
    static func isFireworksProvider(_ provider: RemoteProvider) -> Bool {
        guard isOpenAICompatibleModelDiscoveryProvider(provider.providerType) else { return false }
        // `host` may embed a path (e.g. "api.fireworks.ai/inference").
        let host = provider.host.lowercased()
            .split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true)
            .first.map(String.init) ?? ""
        return host == "fireworks.ai" || host.hasSuffix(".fireworks.ai")
    }

    /// Standard `/models` discovery plus the Fireworks serverless catalog.
    /// `/models` stays authoritative for the account's own deployments and
    /// fine-tunes; the catalog is best-effort — on any failure the `/models`
    /// result is returned unchanged so Fireworks behaves no worse than before.
    static func fetchFireworksModels(from provider: RemoteProvider) async throws -> [String] {
        let discovered = try await fetchOpenAICompatibleModels(from: provider)
        do {
            let catalog = try await fetchFireworksCatalogModels(
                headers: await provider.resolvedHeadersOffMainActor(),
                timeout: provider.timeout
            )
            return mergeFireworksModelIds(discovered: discovered, catalog: catalog)
        } catch {
            print(
                "[Osaurus] Fireworks catalog discovery failed, using /models result only: \(ProviderDiagnosticRedactor.safe(error.localizedDescription, maxLength: 240))"
            )
            return discovered
        }
    }

    private static let fireworksCatalogURL = "https://api.fireworks.ai/v1/accounts/fireworks/models"
    private static let fireworksCatalogMaxPages = 25

    /// `/models` results first (the account's own deployments), then catalog
    /// entries, case-insensitively deduplicated.
    static func mergeFireworksModelIds(discovered: [String], catalog: [String]) -> [String] {
        var seen = Set<String>()
        var merged: [String] = []
        for id in discovered + catalog {
            let key = id.lowercased()
            guard !key.isEmpty, !seen.contains(key) else { continue }
            seen.insert(key)
            merged.append(id)
        }
        return merged
    }

    /// Page through the Fireworks gateway catalog and return serverless,
    /// chat-capable model resource names (`accounts/fireworks/models/...`),
    /// which the OpenAI-compatible inference endpoints accept as model ids.
    static func fetchFireworksCatalogModels(
        headers: [String: String],
        timeout: TimeInterval,
        transport: (@MainActor (URLRequest) async throws -> (Data, URLResponse))? = nil
    ) async throws -> [String] {
        var allModels: [String] = []
        var pageToken: String?

        for _ in 0..<fireworksCatalogMaxPages {
            guard var components = URLComponents(string: fireworksCatalogURL) else {
                throw RemoteProviderServiceError.invalidURL
            }
            var queryItems = [URLQueryItem(name: "pageSize", value: "200")]
            if let pageToken {
                queryItems.append(URLQueryItem(name: "pageToken", value: pageToken))
            }
            components.queryItems = queryItems

            guard let url = components.url else {
                throw RemoteProviderServiceError.invalidURL
            }

            let request = modelDiscoveryRequest(url: url, headers: headers, timeout: timeout)
            let data: Data
            let response: URLResponse
            if let transport {
                (data, response) = try await transport(request)
            } else {
                (data, response) = try await GlobalProxySettings.sharedSession().data(for: request)
            }

            guard let httpResponse = response as? HTTPURLResponse else {
                throw RemoteProviderServiceError.invalidResponse
            }
            if httpResponse.statusCode >= 400 {
                let errorMessage = extractErrorMessage(from: data, statusCode: httpResponse.statusCode)
                throw RemoteProviderServiceError.requestFailed(errorMessage)
            }

            let page = try decodeFireworksCatalogPage(data: data)
            allModels.append(contentsOf: page.models)

            guard let next = page.nextPageToken, !next.isEmpty else { break }
            pageToken = next
        }

        return allModels
    }

    static func decodeFireworksCatalogPage(
        data: Data
    ) throws -> (models: [String], nextPageToken: String?) {
        let page = try JSONDecoder().decode(FireworksModelsPage.self, from: data)
        let models = (page.models ?? [])
            .filter { $0.isServerlessChatModel }
            .map { $0.name }
        return (models, page.nextPageToken)
    }

    /// Extract a human-readable error message from API error response data
    static func extractErrorMessage(from data: Data, statusCode: Int) -> String {
        // Try to parse as JSON error response (OpenAI/xAI format)
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            // OpenAI/xAI format: {"error": {"message": "...", "type": "...", "code": "..."}}
            if let error = json["error"] as? [String: Any] {
                if var message = error["message"] as? String {
                    // OpenRouter wraps the upstream reason in `metadata.raw`
                    // behind a generic "Provider returned error" (#3051).
                    if let upstream = openRouterUpstreamMessage(error) {
                        message = "\(message): \(upstream)"
                    }
                    if let friendly = friendlyUpstreamRejection(message) {
                        return friendly
                    }
                    // Include error code if available for more context
                    if let code = error["code"] as? String {
                        return "\(message) (code: \(code))"
                    }
                    if let code = error["code"] as? Int {
                        return "\(message) (code: \(code))"
                    }
                    return message
                }
            }
            // Alternative format: {"message": "..."}
            if let message = json["message"] as? String {
                return message
            }
            // Alternative format: {"detail": "..."}
            if let detail = json["detail"] as? String {
                return detail
            }
        }

        // Fallback to raw string if JSON parsing fails
        if let rawMessage = String(data: data, encoding: .utf8), !rawMessage.isEmpty {
            // Truncate very long error messages
            let truncated = rawMessage.count > 200 ? String(rawMessage.prefix(200)) + "..." : rawMessage
            return "HTTP \(statusCode): \(truncated)"
        }

        return "HTTP \(statusCode): Unknown error"
    }

    /// The upstream provider's message from an OpenRouter error's
    /// `metadata.raw`, which is usually a JSON string with its own `message`
    /// (or `error.message`) but can be plain text.
    static func openRouterUpstreamMessage(_ error: [String: Any]) -> String? {
        guard let metadata = error["metadata"] as? [String: Any],
            let raw = metadata["raw"] as? String,
            !raw.isEmpty
        else { return nil }
        if let inner = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] {
            if let message = inner["message"] as? String { return message }
            if let nested = inner["error"] as? [String: Any],
                let message = nested["message"] as? String
            {
                return message
            }
        }
        return raw.count > 300 ? String(raw.prefix(300)) + "..." : raw
    }

    static func isUserMediaContentShapeRejection(_ data: Data) -> Bool {
        isUserMediaContentShapeRejection(String(decoding: data, as: UTF8.self))
    }

    static func isUserMediaContentShapeRejection(_ message: String) -> Bool {
        message.lowercased().contains("user message content must be a string")
    }

    /// Rewrite known upstream-adapter rejections into actionable copy. Some
    /// non-vision upstream adapters reject array-form user content
    /// with a terse protocol message that means nothing to a user staring at
    /// a chat bubble — translate it to what actually happened and how to
    /// recover. Returns nil for everything else (message passes through).
    static func friendlyUpstreamRejection(_ message: String) -> String? {
        if isUserMediaContentShapeRejection(message) {
            return
                "This model rejected multimodal message content. Remove the attachment and retry, or switch to a model that supports that media type."
        }
        return nil
    }
}
