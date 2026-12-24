// Copyright © 2026 osaurus.

import Foundation
import Testing

@Suite("Runtime source policy")
struct RuntimePolicySourceTests {
    private static func packageRoot() -> URL {
        let here = URL(fileURLWithPath: #filePath)
        var cursor = here.deletingLastPathComponent()  // Service/
        cursor.deleteLastPathComponent()  // Tests/
        return cursor.deletingLastPathComponent()  // OsaurusCore/
    }

    private static func source(_ relativePath: String) throws -> String {
        let url = packageRoot().appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// The chat loop's tool_choice comes only from `ChatToolChoicePolicy.resolve`.
    private static func chatToolChoiceComesFromPolicy(_ chatView: String) -> Bool {
        chatView.range(
            of: #"let requestedToolChoice =\s*ChatToolChoicePolicy\.resolve\("#,
            options: .regularExpression) != nil
    }

    private static func functionBody(_ signature: String, in source: String) throws -> String {
        let start = try #require(source.range(of: signature))
        let peers = [
            "\n    private func ",
            "\n    private static func ",
            "\n    private nonisolated static func ",
            "\n    @Test",
        ]
        let end =
            peers.compactMap {
                source.range(of: $0, range: start.upperBound ..< source.endIndex)?.lowerBound
            }
            .min() ?? source.endIndex
        return String(source[start.lowerBound ..< end])
    }

    private static func vmlxPinRevision(in source: String) throws -> String {
        let location = try #require(source.range(of: "https://github.com/osaurus-ai/vmlx-swift"))
        let end = source.index(location.lowerBound, offsetBy: 800, limitedBy: source.endIndex) ?? source.endIndex
        let block = String(source[location.lowerBound ..< end])
        let regex = try NSRegularExpression(pattern: #""?revision"?\s*:\s*"([0-9a-f]{40})""#)
        let range = NSRange(block.startIndex ..< block.endIndex, in: block)
        let match = try #require(regex.firstMatch(in: block, range: range))
        let revisionRange = try #require(Range(match.range(at: 1), in: block))
        return String(block[revisionRange])
    }

    private static func swiftFiles(under relativePath: String) throws -> [URL] {
        let root = packageRoot().appendingPathComponent(relativePath)
        guard
            let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: nil
            )
        else {
            return []
        }

        return enumerator.compactMap { item in
            guard let url = item as? URL, url.pathExtension == "swift" else { return nil }
            return url
        }
    }

    @Test("production prompt entry points wait for the initial plugin catalog")
    func promptCompositionWaitsForPluginCatalog() throws {
        let manager = try Self.source("Managers/Plugin/PluginManager.swift")
        #expect(manager.contains("private var isPromptCatalogReady = false"))
        #expect(manager.contains("func ensurePromptCatalogReady() async"))
        #expect(manager.contains("if let task = activeReloadTask"))
        #expect(manager.contains("isPromptCatalogReady = true"))

        for path in [
            "Views/Chat/ChatView.swift",
            "Networking/HTTPHandler.swift",
            "Services/Plugin/PluginHostAPI.swift",
        ] {
            let source = try Self.source(path)
            let readiness = try #require(
                source.range(of: "await PluginManager.shared.ensurePromptCatalogReady()")
            )
            let compose = try #require(
                source.range(
                    of: "SystemPromptComposer.composeChatContext",
                    range: readiness.upperBound ..< source.endIndex
                )
            )
            #expect(
                readiness.lowerBound < compose.lowerBound,
                "\(path) must await plugin readiness before composing a cacheable prompt"
            )
        }
    }

    @Test("Makefile builds through workspace resolver mirrors")
    func makefileUsesWorkspaceResolver() throws {
        let source = try Self.source("../../Makefile")

        #expect(source.contains("WORKSPACE := osaurus.xcworkspace"))
        #expect(source.contains("XCODEBUILD_FLAGS ?="))
        #expect(source.contains("xcodebuild -workspace $(WORKSPACE) -scheme $(SCHEME_CLI)"))
        #expect(source.contains("xcodebuild -workspace $(WORKSPACE) -scheme $(SCHEME_APP)"))
        #expect(source.contains("$(XCODEBUILD_FLAGS)"))
        #expect(
            !source.contains("xcodebuild -project $(PROJECT)"),
            "project-only builds bypass workspace SwiftPM mirrors and can resolve incompatible upstream pins"
        )
    }

    @Test("AppDelegate starts storage-heavy embedding init off the main actor")
    func appDelegateDoesNotBlockServerStartupOnEmbeddingStorageInit() throws {
        let source = try Self.source("AppDelegate.swift")
        let toolIndex = try Self.source("Services/Tool/ToolIndexService.swift")

        #expect(source.contains("let embeddingInitTask = Task.detached(priority: .utility)"))
        #expect(source.contains("await serverController.startServer()"))
        #expect(source.contains("syncFromRegistry(rebuildVectorIndex: false)"))
        #expect(!source.contains("rebuildSearchIndexesInBackground()"))
        #expect(
            source.range(of: "let embeddingInitTask = Task {") == nil,
            "startup memory/vector initialization must not inherit MainActor and block server startup"
        )
        #expect(
            source.range(
                of:
                    "await ToolIndexService.shared.syncFromRegistry()\n            await SkillSearchService.shared.rebuildIndex()"
            ) == nil,
            "startup must not await the full VecturaKit tool/skill/method rebuild before health/API can respond"
        )
        let registerStart = try #require(toolIndex.range(of: "public func onToolRegistered("))
        let registerEnd = try #require(
            toolIndex.range(
                of: "/// Remove a tool from the index when unregistered",
                range: registerStart.upperBound ..< toolIndex.endIndex
            )
        )
        let registerBody = String(toolIndex[registerStart.lowerBound ..< registerEnd.lowerBound])
        #expect(registerBody.contains("ToolDatabase.shared.upsertEntry(entry)"))
        #expect(
            registerBody.contains("ToolSearchService.shared.indexEntry"),
            "live dynamic-tool registration must incrementally update the vector catalog"
        )
        #expect(
            !registerBody.contains("ToolSearchService.shared.initialize")
                && !registerBody.contains("ToolSearchService.shared.rebuildIndex"),
            "live registration may queue/index one entry but must not initialize or rebuild the embedding index"
        )
    }

    @Test("AppDelegate binds HTTP server before Parakeet/CoreML startup")
    func appDelegateStartsServerBeforeSpeechAutoload() throws {
        let source = try Self.source("AppDelegate.swift")
        let serverTask = try #require(source.range(of: "let serverStartupTask = Task { @MainActor in"))
        let serverStart = try #require(source.range(of: "await serverController.startServer()"))
        let storagePrewarm = try #require(source.range(of: "prewarmCurrentKeyOffCooperativeExecutor()"))
        let modelCachePrewarm = try #require(source.range(of: "await ModelPickerItemCache.shared.prewarmModelCache()"))
        let schedulerStart = try #require(source.range(of: "EventManager.shared.start()"))
        let speechAutoload = try #require(source.range(of: "await SpeechService.shared.autoLoadIfNeeded()"))

        #expect(serverTask.lowerBound < modelCachePrewarm.lowerBound)
        #expect(serverStart.lowerBound < schedulerStart.lowerBound)
        #expect(serverStart.lowerBound < speechAutoload.lowerBound)
        #expect(serverStart.lowerBound < storagePrewarm.lowerBound)
        #expect(source.contains("await serverStartupTask.value"))
        #expect(source.contains("MCPProviderManager.shared.connectEnabledProviders()"))
        #expect(source.contains("RemoteProviderManager.shared.connectEnabledProviders()"))
    }

    @Test("AppDelegate does not read the storage key before database opens")
    func appDelegateDoesNotReadStorageKeyBeforeDatabaseOpen() throws {
        let source = try Self.source("AppDelegate.swift")
        let firstDatabaseOpen = try #require(source.range(of: "try MemoryDatabase.shared.open()"))
        let storageGate = try #require(source.range(of: "StorageKeyManager.shared.hasCachedKey"))

        #expect(storageGate.lowerBound < firstDatabaseOpen.lowerBound)
        #expect(!source.contains("try? StorageKeyManager.shared.prewarmCurrentKey()"))
        #expect(source.contains("Task.detached(priority: .utility)"))
        #expect(source.contains("prewarmCurrentKeyOffCooperativeExecutor()"))
    }

    @Test("chat session list does not unlock storage key on init")
    func chatSessionListDoesNotUnlockStorageKeyOnInit() throws {
        let manager = try Self.source("Managers/Chat/ChatSessionsManager.swift")
        let initStart = try #require(manager.range(of: "private init() {"))
        let initEnd = try #require(
            manager.range(of: "    }\n\n    // MARK: - Public API", range: initStart.upperBound ..< manager.endIndex)
        )
        let initBody = String(manager[initStart.lowerBound ..< initEnd.upperBound])
        #expect(!initBody.contains("prewarmCurrentKeyOffCooperativeExecutor()"))

        // Chats live in the local archive (`LocalConversationStore`); its
        // first open reads every file, so it must stay off the main thread.
        let store = try Self.source("Models/Chat/ChatSessionStore.swift")
        #expect(!store.contains("StorageKeyManager"))
        #expect(!store.contains("prewarmCurrentKey()"))
        let ensureOpen = try #require(store.range(of: "private static func ensureOpen() {"))
        let rest = ensureOpen.upperBound ..< store.endIndex
        let mainThread = try #require(
            store.range(of: "if Thread.isMainThread, !RuntimeEnvironment.isUnderTests {", range: rest)
        )
        let background = try #require(
            store.range(of: "preloadInBackground()", range: mainThread.upperBound ..< store.endIndex)
        )
        let synchronous = try #require(store.range(of: "try store.open()", range: rest))
        #expect(background.lowerBound < synchronous.lowerBound)
    }

    @Test("memory ingest fails fast when memory is disabled")
    func memoryIngestFailsFastWhenMemoryDisabled() throws {
        let source = try Self.source("Networking/HTTPHandler.swift")
        let disabledGate = try #require(source.range(of: "guard MemoryConfigurationStore.load().enabled else"))
        let waitForOpen = try #require(source.range(of: "MemoryDatabase.waitForSharedOpen(timeoutSeconds: 8)"))

        #expect(disabledGate.lowerBound < waitForOpen.lowerBound)
        #expect(source.contains(#""error":"memory_disabled""#))
        #expect(source.contains(#"errorMessage: "memory disabled""#))
    }

    @Test("self-scheduled wake-ups start with the event manager, not a second scheduler")
    func selfScheduleRidesOnTheEventManager() throws {
        let source = try Self.source("AppDelegate.swift")
        #expect(source.contains("EventManager.shared.start()"))
        #expect(!source.contains("NextRunScheduler"))
        #expect(!source.contains("storageKeyPrewarmTask"))
    }

    @Test("storage key fails closed instead of minting a replacement over existing encrypted data")
    func storageKeyFailsClosedWhenEncryptedDataExists() throws {
        let source = try Self.source("Identity/StorageKeyManager.swift")

        // The fail-closed guard and its error must exist.
        #expect(source.contains("case keyUnavailableForExistingData"))
        #expect(source.contains("encryptedArtifactsExist()"))

        // The guard must sit *between* a missed key read and the
        // generate-and-persist fallback so a populated install can never re-key
        // itself and orphan the user's encrypted data.
        let readBranch = try #require(source.range(of: "let existing = try readKeychainKey()"))
        let failClosed = try #require(
            source.range(of: "throw StorageKeyError.keyUnavailableForExistingData")
        )
        let generate = try #require(source.range(of: "key = try generateAndPersistKey()"))
        #expect(readBranch.lowerBound < failClosed.lowerBound)
        #expect(failClosed.lowerBound < generate.lowerBound)

        // Existence is judged from files that are actually encrypted across
        // the whole catalog, not from file size (a plaintext store isn't
        // evidence of a key; see StorageEncryptionToggleTests).
        #expect(source.contains("StorageDatabaseCatalog.databaseTargets()"))
        #expect(source.contains("StorageFileFormat.detect(path: path) == .encrypted"))
        #expect(!source.contains("attributesOfItem"))
    }

    @Test("startup avoids storage-key reads and background Keychain queries skip authentication UI")
    func startupAvoidsStorageKeyReadsAndBackgroundKeychainsSkipAuthenticationUI() throws {
        let storageKey = try Self.source("Identity/StorageKeyManager.swift")
        #expect(storageKey.contains("kSecUseAuthenticationUI as String: kSecUseAuthenticationUISkip"))
        #expect(storageKey.contains("cachedReadFailureStatus"))
        #expect(storageKey.contains("errSecInteractionNotAllowed"))
        #expect(storageKey.contains("public var hasCachedKey: Bool"))

        let appDelegate = try Self.source("AppDelegate.swift")
        // The storage key cache is warmed by an explicit prewarm that
        // must stay off the launch-critical main-actor path so a slow
        // Keychain read cannot prevent the local HTTP server from
        // binding.
        #expect(!appDelegate.contains("try? StorageKeyManager.shared.prewarmCurrentKey()"))
        #expect(appDelegate.contains("prewarmCurrentKeyOffCooperativeExecutor()"))
        #expect(appDelegate.contains("Task.detached(priority: .utility)"))
        #expect(appDelegate.contains("Storage-dependent search/index services disabled"))
        #expect(appDelegate.contains("guard StorageKeyManager.shared.hasCachedKey else"))

        let chatSessions = try Self.source("Managers/Chat/ChatSessionsManager.swift")
        #expect(!chatSessions.contains("prewarmCurrentKeyOffCooperativeExecutor()"))

        let apiKeys = try Self.source("Identity/APIKeyManager.swift")
        // The metadata blob now loads through the shared non-interactive store.
        #expect(apiKeys.contains("Keychain.read("))
        #expect(apiKeys.contains("private init() {}"))
        #expect(apiKeys.contains("private func ensureLoadedFromKeychain()"))
        #expect(!apiKeys.contains("private init() {\n        keys = Self.loadFromKeychain()"))

        let masterKey = try Self.source("Identity/MasterKey.swift")
        #expect(masterKey.contains("if context.interactionNotAllowed"))
        #expect(masterKey.contains("query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUISkip"))

        let server = try Self.source("Networking/OsaurusServer.swift")
        #expect(server.contains("context.interactionNotAllowed = true"))
        #expect(server.contains("LazyAPIKeyValidatorSnapshot"))
        #expect(server.contains("apiKeyValidatorProvider: { validatorSnapshot.value() }"))
        #expect(!server.contains("let validator = Self.buildValidator"))

        let managementBadges = try Self.source("Managers/ManagementBadgeStore.swift")
        #expect(!managementBadges.contains("MasterKey.exists()"))
        #expect(managementBadges.contains("startup badges must not trigger"))

        let serverView = try Self.source("Views/Settings/ServerView.swift")
        #expect(!serverView.contains("if OsaurusIdentity.exists()"))
        #expect(!serverView.contains(".onAppear {\n            reloadAccessKeys()"))
        #expect(serverView.contains("reloadAccessKeys(readKeychain: true)"))
    }

    @Test("plugin host inference carries agent memory like HTTP chat")
    func pluginHostInferenceInjectsAgentMemoryPrefix() throws {
        let source = try Self.source("Services/Plugin/PluginHostAPI.swift")

        #expect(source.contains("let memorySection: String?"))
        #expect(source.contains("query: extractLatestUserQuery(from: messages)"))
        #expect(source.contains("messages: messages"))
        #expect(source.contains("memorySection: composed.memorySection"))
        // Memory rides the latest user message via the session-stable frozen
        // prefix path (KV-safe across requests), not a per-request injection
        // that vanishes from the next request's history.
        #expect(source.contains("SystemPromptComposer.applyFrozenMemoryPrefixes("))
        #expect(source.contains("memorySection: ctx.memorySection"))
        #expect(source.contains("frozen: frozenUserPrefixes"))
        #expect(source.contains("recordUserPrefix("))
        #expect(!source.contains("SystemPromptComposer.injectMemoryPrefix("))
    }

    @Test("plugin host inference defaults to a real tool loop")
    func pluginHostInferenceDefaultsToMultiIterationTools() throws {
        let source = try Self.source("Services/Plugin/PluginHostAPI.swift")

        #expect(
            source.contains("private static let defaultMaxIterations = 30"),
            "Plugin complete/complete_stream callers that omit max_iterations must get the same real multi-step budget as HTTP chat; Qwen-style tool/result loops can exceed a tiny default."
        )
        #expect(
            source.contains("private static let maxIterationsCap = 120"),
            "Plugin callers that explicitly request a deeper tool loop need headroom above the default without making the loop unbounded."
        )
        #expect(!source.contains("private static let defaultMaxIterations = 1"))
        #expect(!source.contains("private static let defaultMaxIterations = 8"))

        let chatConfig = try Self.source("Models/Chat/ChatConfiguration.swift")
        #expect(chatConfig.contains("maxToolAttempts: 30"))

        let http = try Self.source("Networking/HTTPHandler.swift")
        #expect(http.contains("await MainActor.run"))
        #expect(http.contains("ChatConfigurationStore.load().maxToolAttempts ?? 30"))
        #expect(http.contains("let maxIterations = max(1, min(configuredMaxToolAttempts, 120))"))
    }

    @Test("raw inference surfaces never write chat history")
    func rawInferenceSurfacesNeverWriteChatHistory() throws {
        let http = try Self.source("Networking/HTTPHandler.swift")
        let start = try #require(http.range(of: "private func handleChatCompletions("))
        let end = try #require(http.range(of: "private func handleChatNDJSON(", range: start.upperBound ..< http.endIndex))
        let chatCompletions = http[start.lowerBound ..< end.lowerBound]
        #expect(!chatCompletions.contains("ChatHistoryWriter"))
        #expect(!chatCompletions.contains("X-Persist"))

        let plugin = try Self.source("Services/Plugin/PluginHostAPI.swift")
        #expect(!plugin.contains("ChatHistoryWriter"))
        #expect(!plugin.contains("persistInference"))
        #expect(!plugin.contains("persistStreamingInference"))
    }

    @Test("chat session manager loads synchronously on init so first read sees populated sessions")
    func chatSessionManagerRefreshDoesNotSynchronouslyOpenHistoryOnInit() throws {
        let source = try Self.source("Managers/Chat/ChatSessionsManager.swift")
        let initStart = try #require(source.range(of: "private init() {"))
        let initEnd = try #require(
            source.range(of: "    }\n\n    // MARK: - Public API", range: initStart.upperBound ..< source.endIndex)
        )
        let initBody = source[initStart.lowerBound ..< initEnd.upperBound]

        // Synchronous load is the contract: `ChatWindowState.init` reads
        // `manager.sessions(for:)` immediately, and the Combine
        // subscription downstream drops its first emission, so any
        // deferred refresh strands the sidebar empty until the user
        // manually triggers a refresh.
        #expect(initBody.contains("sessions = ChatSessionStore.loadAll()"))
        #expect(!initBody.contains("Task { @MainActor [weak self] in"))
        #expect(!initBody.contains("prewarmCurrentKeyOffCooperativeExecutor()"))
    }

    @Test("remote provider autoconnect keeps Keychain reads off MainActor")
    func remoteProviderAutoconnectKeepsKeychainReadsOffMainActor() throws {
        let manager = try Self.source("Managers/RemoteProviderManager.swift")
        let connectStart = try #require(manager.range(of: "public func connect(providerId: UUID) async throws"))
        let disconnectStart = try #require(manager.range(of: "public func disconnect(providerId: UUID)"))
        let connectBody = String(manager[connectStart.lowerBound ..< disconnectStart.lowerBound])

        #expect(!connectBody.contains("provider.getOAuthTokens()"))
        #expect(!connectBody.contains("provider.resolvedHeaders()"))
        #expect(connectBody.contains("await provider.getOAuthTokensOffMainActor()"))
        #expect(connectBody.contains("await provider.resolvedHeadersOffMainActor()"))

        let service = try Self.source("Services/Provider/RemoteProviderService.swift")
        let fetchStart = try #require(
            service.range(of: "public static func fetchModels(from provider: RemoteProvider) async throws")
        )
        let decodeStart = try #require(service.range(of: "static func decodeOpenAICompatibleModelsResponse"))
        let fetchBody = String(service[fetchStart.lowerBound ..< decodeStart.lowerBound])

        #expect(!fetchBody.contains("provider.getOAuthTokens()"))
        #expect(!fetchBody.contains("provider.resolvedHeaders()"))
        #expect(fetchBody.contains("await provider.getOAuthTokensOffMainActor()"))
        #expect(fetchBody.contains("await provider.resolvedHeadersOffMainActor()"))
    }

    @Test("remote model snapshot timeout does not await a cancelled MainActor child")
    func remoteModelSnapshotTimeoutIsUnstructured() throws {
        let source = try Self.source("Networking/HTTPHandler.swift")
        let snapshot = try #require(source.range(of: "remoteOpenAIModelsSnapshot"))
        let show = try #require(source.range(of: "private func handleShowEndpoint"))
        let body = String(source[snapshot.lowerBound ..< show.lowerBound])

        #expect(
            !body.contains("withTaskGroup"),
            "`withTaskGroup` waits for cancelled children at scope exit, so it cannot timeout a MainActor task stuck in Keychain"
        )
        #expect(body.contains("CheckedContinuation"))
    }

    @Test("sandbox prompt lists secret IDs without decrypting secret values")
    func sandboxPromptListsSecretIDsWithoutDecryptingValues() throws {
        let keychain = try Self.source("Services/Keychain/AgentSecretsKeychain.swift")
        #expect(keychain.contains("public static func secretIDs(agentId: UUID) -> [String]"))

        let composer = try Self.source("Services/Chat/SystemPromptComposer.swift")
        let sandboxStart = try #require(
            composer.range(of: "if !effectiveToolsOff, executionMode.usesSandboxTools")
        )
        let sandboxEnd = try #require(
            composer.range(
                of: "} else if !effectiveToolsOff, let folder = executionMode.folderContext",
                range: sandboxStart.upperBound ..< composer.endIndex
            )
        )
        let sandboxBody = String(composer[sandboxStart.lowerBound ..< sandboxEnd.lowerBound])

        #expect(sandboxBody.contains("CredentialResolver.availableKeys(agentId: agentId)"))
        #expect(!sandboxBody.contains("AgentSecretsKeychain.getAllSecrets"))

        let resolver = try Self.source("Services/Credentials/CredentialResolver.swift")
        let namesStart = try #require(resolver.range(of: "public static func availableKeys(agentId: UUID"))
        let namesEnd = try #require(
            resolver.range(of: "public static func sandboxPluginEnvironment(", range: namesStart.upperBound ..< resolver.endIndex)
        )
        let namesBody = String(resolver[namesStart.lowerBound ..< namesEnd.lowerBound])
        #expect(namesBody.contains("AgentSecretsKeychain.secretIDs(agentId: agentId)"))
        #expect(!namesBody.contains("legacyFilteredSecrets"))
        #expect(!namesBody.contains(".value("))
    }

    @Test("background Keychain reads use noninteractive authentication contexts")
    func keychainReadsUseNonInteractiveAuthenticationContexts() throws {
        let helper = try Self.source("Services/Keychain/KeychainQueryHelpers.swift")
        #expect(helper.contains("context.interactionNotAllowed = true"))
        #expect(helper.contains("disablesKeychainForProcess"))

        for path in [
            "Services/Provider/RemoteProviderKeychain.swift",
            "Services/Keychain/AgentSecretsKeychain.swift",
            "Services/Keychain/ToolSecretsKeychain.swift",
            "Services/MCP/MCPProviderKeychain.swift",
        ] {
            let source = try Self.source(path)
            #expect(
                source.contains("if KeychainQueryHelpers.disablesKeychainForProcess")
                    || source.contains("if KeychainQueryHelpers.disablesKeychain(for: service)"),
                "\(path) must skip the Keychain when it is disabled")
            let queryCount =
                source.components(separatedBy: "kSecUseAuthenticationUI as String: kSecUseAuthenticationUISkip").count
                - 1
            let contextCount =
                source.components(
                    separatedBy: "kSecUseAuthenticationContext as String: KeychainQueryHelpers.nonInteractiveContext()"
                ).count - 1
            #expect(contextCount >= queryCount)
        }

        // The shared store performs the actual reads for those wrappers, so it
        // must pair every UI-skip with a non-interactive authentication context.
        let store = try Self.source("Services/Keychain/Keychain.swift")
        let storeQueryCount =
            store.components(separatedBy: "kSecUseAuthenticationUI as String: kSecUseAuthenticationUISkip").count - 1
        let storeContextCount =
            store.components(
                separatedBy: "kSecUseAuthenticationContext as String: KeychainQueryHelpers.nonInteractiveContext()"
            ).count - 1
        #expect(storeQueryCount >= 1)
        #expect(storeContextCount >= storeQueryCount)

        let storageKey = try Self.source("Identity/StorageKeyManager.swift")
        #expect(storageKey.contains("kSecUseAuthenticationUI as String: kSecUseAuthenticationUISkip"))
        #expect(!storageKey.contains("KeychainQueryHelpers.nonInteractiveContext()"))
        #expect(storageKey.contains("if Self.disablesKeychainForProcess { return nil }"))
        #expect(storageKey.contains("if Self.disablesKeychainForProcess { return }"))
    }

    @Test("secret stores route through the shared legacy Keychain helper")
    func keychainWrappersUseSharedHelper() throws {
        // The credential + blob wrappers route every secret through the shared
        // Keychain helper rather than open-coding SecItem queries.
        for path in [
            "Services/Provider/RemoteProviderKeychain.swift",
            "Services/MCP/MCPProviderKeychain.swift",
            "Services/Keychain/ToolSecretsKeychain.swift",
            "Services/Keychain/AgentSecretsKeychain.swift",
            "Identity/APIKeyManager.swift",
            "Identity/WhitelistStore.swift",
            "Identity/RevocationStore.swift",
        ] {
            let source = try Self.source(path)
            #expect(
                source.contains("Keychain."),
                "\(path) must route secrets through the shared Keychain helper"
            )
        }

        // The restricted keychain-access-groups entitlement must stay out of the
        // Developer ID build: it requires a provisioning profile we don't ship,
        // so its presence makes AMFI kill the app at launch.
        let entitlements = try Self.source("../../App/osaurus/osaurus.entitlements")
        #expect(!entitlements.contains("keychain-access-groups"))
    }

    @Test("ServerController relies on NIO bind instead of a startup port probe")
    func serverControllerDoesNotPreflightPortWithNetworkConnection() throws {
        let source = try Self.source("Networking/ServerController.swift")

        #expect(!source.contains("import Network"))
        #expect(!source.contains("NWConnection"))
        #expect(!source.contains("isAnyListenerActive"))
        #expect(source.contains("try await server.start("))
        #expect(
            source.contains("\"Port \\(configuration.port) is already in use. Choose a different port in Settings.\"")
        )
    }

    @Test("HTTP server does not close long local inference for NIO idle timeout")
    func osaurusServerDoesNotInstallNIOIdleTimeoutForInferenceChannels() throws {
        let source = try Self.source("Networking/OsaurusServer.swift")
        let initializerStart = try #require(source.range(of: ".childChannelInitializer { channel in"))
        let initializerEnd = try #require(
            source.range(of: ".childChannelOption", range: initializerStart.upperBound ..< source.endIndex)
        )
        let initializer = String(source[initializerStart.lowerBound ..< initializerEnd.lowerBound])

        #expect(initializer.contains("ConnectionLimitHandler()"))
        #expect(initializer.contains("HTTPHandler("))
        #expect(!initializer.contains("IdleStateHandler("))
        #expect(!initializer.contains("writeTimeout:"))
        #expect(!initializer.contains("allTimeout:"))
        #expect(
            initializer.contains("long local non-streaming"),
            "source comment should preserve why NIO idle timeouts break slow local /v1/chat/completions"
        )
    }

    @Test("Current runtime source comments name consolidated vmlx-swift package")
    func currentRuntimeSourcesDoNotTeachOldPackageGraph() throws {
        for relativePath in [
            "Package.swift",
            "AppDelegate.swift",
        ] {
            let source = try Self.source(relativePath)
            #expect(
                !source.contains("vmlx-swift-lm"),
                "\(relativePath) still names the retired direct inference package"
            )
            #expect(
                !source.contains("mlx-swift-lm"),
                "\(relativePath) still names the retired direct inference package"
            )
        }

        for relativePath in [
            "Models",
            "Services",
            "Utils",
            "Views",
            "Managers",
        ] {
            for url in try Self.swiftFiles(under: relativePath) where !url.path.contains("/.build/") {
                let source = try String(contentsOf: url, encoding: .utf8)
                #expect(
                    !source.contains("vmlx-swift-lm"),
                    "\(url.path) still names the retired direct inference package"
                )
                #expect(
                    !source.contains("mlx-swift-lm"),
                    "\(url.path) still names the retired direct inference package"
                )
            }
        }
    }

    @Test("Osaurus source does not import unvendored tokenizer or template modules")
    func osaurusSourceUsesVMLXPrefixedTokenizerAndTemplateModules() throws {
        let disallowedImports = [
            "import Tokenizers",
            "import Jinja",
            "import Hub",
            "import Transformers",
        ]

        for url in try Self.swiftFiles(under: ".") where !url.path.contains("/.build/") {
            let source = try String(contentsOf: url, encoding: .utf8)
            for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                #expect(
                    !disallowedImports.contains(trimmed),
                    "\(url.path) imports \(trimmed); use the VMLX-prefixed products from vmlx-swift"
                )
            }
        }
    }

    @Test("context pressure never injects the legacy task-abandonment notice")
    func contextPressureDoesNotInjectWrapUp() throws {
        // The old notice made a real bulk-file task stop after its first
        // read. Context pressure belongs to compaction, not an instruction
        // to abandon work, even when history ends in a completed tool batch.
        let chatView = try Self.source("Views/Chat/ChatView.swift")
        let loop = try Self.source("Services/Chat/AgentToolLoop.swift")
        #expect(!chatView.contains("contextNearLimitNotice"))
        #expect(!chatView.contains("tokenBudgetNoticeFired"))
        #expect(!loop.contains("Wrap up the current work and provide a summary."))
    }

    @Test("tool-loop LLM compaction precedes deterministic history trimming")
    func toolLoopCompactionPrecedesTrimming() throws {
        let chatView = try Self.source("Views/Chat/ChatView.swift")
        let start = try #require(chatView.range(of: "buildMessages: { notices in"))
        let hook = String(chatView[start.lowerBound...])
        let compaction = try #require(hook.range(of: "try await self.compactBeforeToolContinuation("))
        let trimming = try #require(hook.range(of: "trimPreservingSystemPrefixReportingOverflow("))
        #expect(compaction.lowerBound < trimming.lowerBound)
    }

    @Test("chat classifies tool rejection as errored cleanup")
    func chatClassifiesToolRejectionAsErroredCleanup() throws {
        let chat = try Self.source("Views/Chat/ChatView.swift")
        let marker = try #require(chat.range(of: "if runResult.exit == .toolRejected"))
        let cleanup = try #require(chat.range(of: "completeRunCleanup()"))
        #expect(marker.lowerBound < cleanup.lowerBound || chat[marker.lowerBound...].contains("lastStreamError"))

        let end =
            chat.range(
                of: "if runResult.exit == .overBudget",
                range: marker.upperBound ..< chat.endIndex
            )?.lowerBound ?? chat.endIndex
        let block = String(chat[marker.lowerBound ..< end])
        #expect(block.contains("lastStreamError = \"Tool call failed.\""))
        #expect(block.contains("hidden completed-transcript warm-up"))
    }

    @Test("iteration-cap wrap-up uses the typed chat stream decoder")
    func iterationCapWrapUpCannotLeakStreamingSentinels() throws {
        let chat = try Self.source("Views/Chat/ChatView.swift")
        // The wrap-up stream lives in the nested `streamToolFreeWrapUp`
        // (shared by the iteration-cap exit and the incomplete-work exits);
        // the block under test runs from that function through the cap
        // branch that calls it.
        let start = try #require(
            chat.range(of: "func streamToolFreeWrapUp(notice: String, emptyText: String, failurePrefix: String) async {")
        )
        let end = try #require(
            chat.range(
                of: "} catch is CancellationError {",
                range: start.upperBound ..< chat.endIndex
            )
        )
        let block = String(chat[start.lowerBound ..< end.lowerBound])

        #expect(block.contains("try await processStreamDeltas("))
        #expect(block.contains("assistantTurn = finalTurn"))
        #expect(block.contains("AgentLoopBudget.appendingTransientNotices("))
        #expect(block.contains("AgentToolLoop.iterationCapWrapUpNotice"))
        #expect(block.contains("if runResult.exit == .iterationCapReached && isRunActive(runId)"))
        #expect(block.contains("tools: nil"))
        #expect(!block.contains("let processor = StreamingDeltaProcessor("))
        #expect(!block.contains("processor.receiveDelta(delta)"))
    }

    @Test("ChatEngine honors tool choice none by bypassing local tool dispatch")
    func chatEngineHonorsToolChoiceNoneBypassingLocalToolDispatch() throws {
        let chatEngine = try Self.source("Services/Chat/ChatEngine.swift")

        #expect(chatEngine.contains("private static func allowsLocalToolDispatch"))
        #expect(chatEngine.contains("if case .some(.none) = toolChoice"))
        #expect(
            chatEngine.contains(
                "if Self.allowsLocalToolDispatch(request.tool_choice),\n                let tools = request.tools"
            ),
            "ChatEngine must not route tool_choice none requests through local streamWithTools just because tool schemas are present."
        )
    }

    /// Background prompt-ranking calls can fall back to the active chat model,
    /// but must not apply a synthetic reasoning mode; runtime/model defaults
    /// remain authoritative unless a caller explicitly supplies model options.
    @Test("Background fallback LLM does not force no-think model options")
    func backgroundFallbackLLMDoesNotForceNoThinkOptions() throws {
        let coreModel = try Self.source("Services/Inference/CoreModelService.swift")

        #expect(
            coreModel.contains("modelOptions: [String: ModelOptionValue]"),
            "CoreModelService.generate must provide an internal per-call modelOptions path so background callers can choose non-thinking rails without exposing internal option types as public API"
        )
        #expect(
            coreModel.contains("modelOptions: modelOptions"),
            "CoreModelService.generate must thread modelOptions into GenerationParameters before routing to MLX/remote services"
        )
        #expect(
            coreModel.contains("modelOptions: [:]"),
            "CoreModelService's public generation path must default to no synthetic model options so model generation_config/runtime defaults remain authoritative"
        )
        #expect(
            !coreModel.contains("modelOptions: [\"reasoningEffort\": .string(\"no_think\")]"),
            "CoreModelService must not force no_think for background calls"
        )
    }

    @Test("Thinking control persists semantic thinking state, not raw inverted booleans")
    func thinkingControlPersistsSemanticThinkingState() throws {
        let floatingInput = try Self.source("Views/Chat/FloatingInputCard.swift")
        let modelPicker = try Self.source("Views/Model/ModelPickerView.swift")

        #expect(
            floatingInput.contains("ModelProfileRegistry.thinkingEnabled("),
            "FloatingInputCard's picker Thinking control must derive the effective semantic thinking state from the registry so inverted options like disableThinking do not flip the wrong way"
        )
        let setter = try Self.functionBody(
            "private func persistThinkingOverride(", in: floatingInput
        )
        #expect(setter.contains("guard selectedModel == model else { return }"))
        #expect(setter.contains("updateChatModelControls {"))
        #expect(setter.contains("$0.enableThinking = enabled"))
        #expect(setter.contains("$0.reasoningEffort = nil"))
        #expect(
            !setter.contains("saveOptions(") && !setter.contains("updateReasoning(")
                && !setter.contains("ServerController."),
            "The picker must store the semantic choice in its conversation, without rewriting model, agent, or Server defaults"
        )
        #expect(
            !floatingInput.contains("inverted == true ?"),
            "Conversation controls store semantic enableThinking; call sites must not re-implement a legacy profile option's inversion"
        )
        #expect(
            !floatingInput.contains("let current = activeModelOptions[id]?.boolValue ?? false"),
            "The Thinking control must not toggle the raw stored bool directly; that reintroduces first-click explicit no-thinking for inverted profiles"
        )
        #expect(
            !floatingInput.contains("thinkingToggleChip"),
            "The ordinary chat footer must not render a second Thinking toggle; the user-facing switch lives in the model picker's Model Options section"
        )
        #expect(
            modelPicker.contains("Text(\"Model Options\", bundle: .module)"),
            "ModelPickerView must visibly label the per-model option section where Thinking is controlled"
        )
        #expect(
            modelPicker.contains("thinkingOptionRow(thinking)"),
            "The model picker must render the semantic Thinking row in Model Options"
        )
        #expect(
            floatingInput.contains("persistThinkingOverride(enabled, for: model)"),
            "The picker Thinking control must use the conversation's semantic setter"
        )
        let saveDefault = try Self.functionBody("private func saveReasoningAsDefault(", in: floatingInput)
        #expect(
            saveDefault.contains("ChatReasoningDefault.save(") && saveDefault.contains("$0.reasoningEffort = nil"),
            "Only the explicit Save as default action writes a lasting reasoning default, then clears the conversation choice it saved"
        )
        #expect(
            floatingInput.contains("DispatchQueue.main.async { saveReasoningAsDefault(for: model) }"),
            "The save action must defer its write past the popover's own update, like the other picker writes"
        )
    }

    @Test("HTTP typed streams preserve usage; legacy boundaries decode stats before filtering sentinels")
    func httpStreamsPreserveStatsHintsBeforeGenericSentinelFilters() throws {
        let handler = try Self.source("Networking/HTTPHandler.swift")
        let compatibility = try Self.source("Services/Inference/ResponsesCompatibilityStream.swift")
        let genericFilter = try #require(compatibility.range(of: "StreamingToolHint.isSentinel(delta)"))
        for decoder in ["StreamingInputTokenHint.decode(delta)", "StreamingStatsHint.decode(delta)"] {
            let decode = try #require(compatibility.range(of: decoder))
            #expect(decode.lowerBound < genericFilter.lowerBound)
        }
        #expect(compatibility.contains("tokenCount: usage.tokenCount"))
        #expect(compatibility.contains("unclosedReasoning: usage.unclosedReasoning"))
        #expect(compatibility.contains("inputTokenCount: usage.inputTokenCount"))
        for signature in [
            "private func handleAgentRunEndpoint(", "private func handleChatCompletions(",
            "private func handleChatNDJSON(", "private func handleOllamaGenerate(",
            "private func handleAnthropicMessagesStreaming(", "private func handleOpenResponsesStreaming(",
        ] {
            let route = try Self.functionBody(signature, in: handler)
            #expect(route.contains("streamResponses(request:"), "\(signature) must use typed inference")
            #expect(route.contains("try accumulator.consume(event)"))
            #expect(route.contains("try accumulator.result()"))
            #expect(route.contains("response.inputTokenCount"))
            #expect(route.contains("response.completion"))
            #expect(!route.contains("StreamingToolHint.isSentinel"), "Typed routes must not reinterpret string sentinels")
        }
    }

    @Test("Agent run endpoint does not stream internal tool sentinels to clients")
    func agentRunEndpointDoesNotStreamInternalToolSentinels() throws {
        let handler = try Self.source("Networking/HTTPHandler.swift")
        guard let start = handler.range(of: "private func handleAgentRunEndpoint("),
            let end = handler.range(
                of: "// MARK: - Dispatch & Task Endpoints",
                range: start.lowerBound ..< handler.endIndex
            )
        else {
            Issue.record("Could not locate handleAgentRunEndpoint in HTTPHandler.swift")
            return
        }

        let agentRun = handler[start.lowerBound ..< end.lowerBound]
        #expect(agentRun.contains("AgentToolLoop.runBatchInParallel"))
        #expect(
            !agentRun.contains("StreamingToolHint.encode(")
                && !agentRun.contains("StreamingToolHint.encodeArgs")
                && !agentRun.contains("StreamingToolHint.encodeDone"),
            "/agents/{id}/run should execute tools server-side and stream only final assistant text, not internal U+FFFE tool sentinels."
        )
        #expect(agentRun.contains("try response.completedAssistantInput()"))
        #expect(agentRun.contains("try batchHistory.begin(assistant)"))
        #expect(agentRun.contains("batchHistory.record(callID: outcome.callId, result: outcome.result)"))
        #expect(agentRun.contains("if let commit = batchHistory.complete([]) { messages.append(contentsOf: commit.messages) }"))
        #expect(agentRun.contains("batchHistory.finish(runExit:"))
        let history = try Self.source("Services/Inference/ResponsesToolBatchHistory.swift")
        #expect(history.contains("var messages: [ChatMessage] { [assistant] + results }"))
        #expect(history.contains("ChatMessage(role: \"tool\", content: results[call.id]"))
    }

    @Test("Agent finalization keeps tool_choice stable post-tool (no prefix-busting downgrade)")
    func agentFinalizationKeepsToolChoiceStablePostTool() throws {
        let handler = try Self.source("Networking/HTTPHandler.swift")
        let chatPolicy = try Self.source("Services/Chat/ChatToolChoicePolicy.swift")
        let agentRun = try Self.functionBody("private func handleAgentRunEndpoint(", in: handler)
        let chatView = try Self.source("Views/Chat/ChatView.swift")

        // The obsolete Gemma-QAT post-tool downgrade (flip auto->none) is gone.
        // It stripped the rendered `<tools>` block from the system prefix on the
        // finalization step, shrinking the prompt below the calling step's
        // prefix and forcing a full KV re-prefill. The upstream prose corruption
        // that motivated it is fixed, so tools stay visible and the prefix stays
        // byte-stable across iterations.
        #expect(
            !chatPolicy.contains("finalizingPostToolChoice"),
            "Post-tool tool_choice downgrade must not be reintroduced; it busts the KV prefix."
        )
        #expect(
            !chatPolicy.contains("gemma-4"),
            "ChatToolChoicePolicy must not special-case Gemma post-tool tool_choice."
        )
        #expect(
            !chatPolicy.contains("ToolChoiceOption.none"),
            "Post-tool finalization must not downgrade tool_choice to .none."
        )

        // Both agent loops reuse the resolved/requested tool_choice every
        // iteration (no post-tool downgrade), so the post-tool prompt extends the
        // calling prompt's KV prefix instead of re-prefilling.
        #expect(!agentRun.contains("finalizingPostToolChoice"))
        #expect(agentRun.contains("iterationReq.toolChoice = resolvedToolChoice"))
        #expect(agentRun.contains("iterationReq.tools = tools.isEmpty ? nil : tools"))
        #expect(!chatView.contains("finalizingPostToolChoice"))
        #expect(Self.chatToolChoiceComesFromPolicy(chatView))
        #expect(chatView.contains("toolChoice: requestedToolChoice"))
    }

    @Test("OpenAI chat completions endpoint does not inject agent context")
    func openAIChatCompletionsEndpointDoesNotInjectAgentContext() throws {
        let handler = try Self.source("Networking/HTTPHandler.swift")
        guard let start = handler.range(of: "private func handleChatCompletions("),
            let end = handler.range(
                of: "private func handleChatNDJSON(",
                range: start.lowerBound ..< handler.endIndex
            )
        else {
            Issue.record("Could not locate handleChatCompletions in HTTPHandler.swift")
            return
        }

        let chatCompletions = handler[start.lowerBound ..< end.lowerBound]
        #expect(chatCompletions.contains("let enrichedReq = req"))
        #expect(chatCompletions.contains("http_context_passthrough_done"))
        #expect(!chatCompletions.contains("enrichWithAgentContext("))
        #expect(!chatCompletions.contains("composeChatContext("))
        #expect(!chatCompletions.contains("injectMemoryPrefix("))
        #expect(!chatCompletions.contains("mergeAgentContextTools("))
    }

    @Test("HTTP agent context uses the native composed toolset without re-injection")
    func httpAgentContextUsesNativeComposedToolset() throws {
        let handler = try Self.source("Networking/HTTPHandler.swift")
        let enrichment = try Self.functionBody(
            "private static func enrichWithAgentContext(",
            in: handler
        )

        #expect(enrichment.contains("SystemPromptComposer.composeChatContext("))
        #expect(enrichment.contains("mergeAgentContextTools(\n            composed.tools,"))
        #expect(!enrichment.contains("visibleDelegationToolNames("))
        #expect(!enrichment.contains("specs(forTools: Array(visibleDelegation))"))
    }

    @Test("Capability controls show readiness; the Orchestrator has no Image toggle")
    func capabilityControlsExposeReadiness() throws {
        let agents = try Self.source("Views/Agent/AgentsView.swift")
        let mainChat = try Self.source("Views/Settings/SubagentSettingsSection.swift")
        let browser = try Self.source("Views/Settings/BrowserSettingsView.swift")

        #expect(agents.contains("private func subagentReadiness("))
        #expect(agents.contains(#"\(callableSubagentCount) \(L("callable"))"#))
        #expect(agents.contains("readiness.statusMessage"))
        // Image is a custom-agent ability only: the Orchestrator's
        // Subagents section offers the allow-list and its readiness, never a
        // media switch.
        #expect(!mainChat.contains("imageDelegationEnabled"))
        #expect(!mainChat.contains("appleScriptDelegationEnabled"))
        #expect(mainChat.contains("mainSpawnReadiness"))
        #expect(browser.contains("CapabilityAgentToggles(\n                flag: .browserUse"))
    }

    @Test("Open Responses endpoint has v1 alias and does not inject agent context")
    func openResponsesEndpointHasV1AliasAndDoesNotInjectAgentContext() throws {
        let handler = try Self.source("Networking/HTTPHandler.swift")
        let serverView = try Self.source("Views/Settings/ServerView.swift")

        #expect(handler.contains(#"path == "/responses" || path == "/v1/responses""#))
        #expect(serverView.contains(#"path: "/v1/responses""#))

        guard let start = handler.range(of: "private func handleOpenResponses("),
            let end = handler.range(
                of: "private func handleOpenResponsesStreaming(",
                range: start.lowerBound ..< handler.endIndex
            )
        else {
            Issue.record("Could not locate handleOpenResponses in HTTPHandler.swift")
            return
        }

        let responses = handler[start.lowerBound ..< end.lowerBound]
        #expect(responses.contains("toResponsesInferenceRequest()"))
        #expect(responses.contains("Self.applyOpenResponsesContext("))
        #expect(!responses.contains("toChatCompletionRequest()"))
        #expect(!responses.contains("enrichWithAgentContext("))
        #expect(!responses.contains("composeChatContext("))
        #expect(!responses.contains("injectMemoryPrefix("))
        #expect(!responses.contains("mergeAgentContextTools("))
    }

    @Test("HTTP channel close cancels per-request streaming tasks")
    func httpChannelCloseCancelsPerRequestStreamingTasks() throws {
        let handler = try Self.source("Networking/HTTPHandler.swift")
        let helper = try Self.source("Networking/HTTPLoopHelpers.swift")
        let chatEngine = try Self.source("Services/Chat/ChatEngine.swift")

        #expect(helper.contains("final class HTTPRequestTaskRegistry"))
        #expect(helper.contains("func cancelAll()"))
        #expect(helper.contains("task.cancel()"))
        #expect(handler.contains("private let requestTasks = HTTPRequestTaskRegistry()"))
        #expect(handler.contains("requestTasks.cancelAll()"))
        #expect(handler.contains("private func runRequestTask("))
        #expect(handler.contains("requestTasks.insert(id: id, task: task)"))
        #expect(handler.contains("defer { requestTasks.remove(id: id) }"))
        #expect(handler.contains("private final class ChannelCloseFutureBox: @unchecked Sendable"))
        #expect(handler.contains("private let channelCloseFuture = ChannelCloseFutureBox()"))
        #expect(handler.contains("channelCloseFuture.set(context.channel.closeFuture)"))
        #expect(handler.contains("channelCloseFuture.snapshot()?.whenComplete { _ in\n            task.cancel()"))
        #expect(handler.contains("func userInboundEventTriggered(context: ChannelHandlerContext, event: Any)"))
        #expect(handler.contains("if case ChannelEvent.inputClosed = event"))
        #expect(handler.contains("context.fireUserInboundEventTriggered(event)"))
        #expect(!handler.contains("intervalNanoseconds: 250_000_000"))
        #expect(handler.contains("let keepaliveTask = Self.startSSEKeepalive("))
        #expect(handler.contains("intervalNanoseconds: UInt64 = 15_000_000_000"))
        #expect(handler.contains("promise.futureResult.whenFailure"))
        #expect(handler.contains("ctx.value.close(promise: nil)"))
        #expect(handler.contains("ctx.value.read()"))
        #expect(handler.contains("let disconnected = SendableBool(false)"))
        #expect(handler.contains("disconnected: disconnected"))
        #expect(handler.contains("disconnected?.value = true"))
        #expect(handler.contains("if disconnected.value { throw CancellationError() }"))
        #expect(
            handler.contains(
                "channelCloseFuture.snapshot()?.whenComplete { _ in\n            task.cancel()"
            ),
            "Disconnect cancellation must stay scoped to the exact route task"
        )
        #expect(
            handler.contains(
                "try Task.checkCancellation()\n                    let response = try await chatEngine.completeResponse(request: ResponsesInferenceRequest(chatCompletion: enrichedReq))"
            )
        )
        #expect(
            handler.contains(
                "let response = try await chatEngine.completeResponse(request: ResponsesInferenceRequest(chatCompletion: enrichedReq))\n                    try Task.checkCancellation()"
            )
        )
        let completionsStart = try #require(handler.range(of: "private func handleChatCompletions("))
        let completionsEnd = try #require(
            handler.range(
                of: "private func handleChatNDJSON(",
                range: completionsStart.upperBound ..< handler.endIndex
            )
        )
        let chatCompletions = String(handler[completionsStart.lowerBound ..< completionsEnd.lowerBound])
        let ndjsonStart = try #require(handler.range(of: "private func handleChatNDJSON("))
        let ndjsonEnd = try #require(
            handler.range(
                of: "private func handleOllamaChatNonStreaming(",
                range: ndjsonStart.upperBound ..< handler.endIndex
            )
        )
        let ndjsonStreaming = String(handler[ndjsonStart.lowerBound ..< ndjsonEnd.lowerBound])
        #expect(
            ndjsonStreaming.contains(
                "try Task.checkCancellation()\n                    if disconnected.value { throw CancellationError() }\n                    try accumulator.consume(event)"
            )
        )
        let anthropicStart = try #require(handler.range(of: "private func handleAnthropicMessagesStreaming("))
        let anthropicEnd = try #require(
            handler.range(
                of: "private func handleAnthropicMessagesNonStreaming(",
                range: anthropicStart.upperBound ..< handler.endIndex
            )
        )
        let anthropicStreaming = String(handler[anthropicStart.lowerBound ..< anthropicEnd.lowerBound])
        #expect(
            anthropicStreaming.contains(
                "try Task.checkCancellation()\n                    if disconnected.value { throw CancellationError() }\n                    try accumulator.consume(event)"
            )
        )
        let responsesStart = try #require(handler.range(of: "private func handleOpenResponsesStreaming("))
        let responsesEnd = try #require(
            handler.range(
                of: "private func handleOpenResponsesNonStreaming(",
                range: responsesStart.upperBound ..< handler.endIndex
            )
        )
        let responsesStreaming = String(handler[responsesStart.lowerBound ..< responsesEnd.lowerBound])
        #expect(
            responsesStreaming.contains(
                "try Task.checkCancellation()\n                    if disconnected.value { throw CancellationError() }\n                    try accumulator.consume(event)"
            )
        )
        let errorStart = try #require(handler.range(of: "func errorCaught"))
        let errorEnd = try #require(
            handler.range(of: "    // MARK: - CORS", range: errorStart.upperBound ..< handler.endIndex)
        )
        let errorCaught = String(handler[errorStart.lowerBound ..< errorEnd.lowerBound])
        #expect(errorCaught.contains("requestTasks.cancelAll()"))
        #expect(
            chatEngine.contains("for try await delta in stream {\n                        try Task.checkCancellation()")
        )
        #expect(chatEngine.contains("for try await delta in stream {\n                try Task.checkCancellation()"))

        #expect(
            !handler.contains("\n        Task(priority: .userInitiated)"),
            "Per-request HTTP work must go through runRequestTask so channelInactive can cancel model loads/generation"
        )
        #expect(handler.components(separatedBy: "runRequestTask(priority: .userInitiated)").count >= 8)
        for signature in [
            "private func handleChatCompletions(", "private func handleChatNDJSON(",
            "private func handleOllamaGenerate(", "private func handleAnthropicMessagesStreaming(",
            "private func handleOpenResponsesStreaming(",
        ] {
            let route = try Self.functionBody(signature, in: handler)
            let dispatch = try #require(route.range(of: ".streamResponses(request:"))
            let cancellation = try #require(route.range(of: "try Task.checkCancellation()"))
            #expect(cancellation.lowerBound < dispatch.lowerBound, "\(signature) must cancel before load/dispatch")
            let normalizedRoute = route.components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
            #expect(normalizedRoute.contains("try Task.checkCancellation()\nif disconnected.value { throw CancellationError() }\ntry accumulator.consume(event)"),
                "\(signature) must cancel before consuming each typed event")
            #expect(!route.contains(".streamChat(request:"))
        }
        let collector = try Self.source("Services/Inference/ResponsesGenerationResult.swift")
        #expect(collector.contains("for try await event in stream {\n            try Task.checkCancellation()"))
    }

    @Test("app termination stops sessions before draining model runtime")
    func appTerminationIsBoundedAndStopsSessionsFirst() throws {
        let appDelegate = try Self.source("AppDelegate.swift")
        let start = try #require(appDelegate.range(of: "public func applicationShouldTerminate"))
        let end = try #require(
            appDelegate.range(
                of: "public func applicationWillTerminate",
                range: start.upperBound ..< appDelegate.endIndex
            )
        )
        let body = String(appDelegate[start.lowerBound ..< end.lowerBound])

        let stopSessions = try #require(body.range(of: "ChatWindowManager.shared.stopAllSessions()"))
        let replyTerminate = try #require(
            body.range(of: "NSApp.reply(toApplicationShouldTerminate: true)")
        )

        #expect(stopSessions.lowerBound < replyTerminate.lowerBound)
        #expect(body.contains("return .terminateLater"))

        // Hang audit: the teardown must be bounded (every step wrapped in a
        // deadline) and must always reply via a watchdog-guarded one-shot so
        // a stuck step can never strand the app in "quitting".
        #expect(
            body.contains("runWithDeadline"),
            "applicationShouldTerminate steps must be bounded by runWithDeadline so a stuck await can't hang quit"
        )
        #expect(
            body.contains("replyToTerminationOnce()"),
            "termination reply must funnel through the watchdog-guarded one-shot"
        )
        #expect(
            body.contains("Quit watchdog fired"),
            "a global quit watchdog must force the termination reply if the teardown chain wedges"
        )

        // Reentrancy guard: a second/racing quit must early-return without
        // spawning a duplicate teardown chain + watchdog.
        #expect(
            body.contains("if isTerminating"),
            "applicationShouldTerminate must guard against re-entry with isTerminating"
        )
        #expect(
            body.contains("isTerminating = true"),
            "applicationShouldTerminate must latch isTerminating on first entry"
        )
        // The only `hasRepliedToTermination = false` allowed is the stored
        // property's default initializer; resetting it on entry would defeat
        // the reentrancy guard, so there must be exactly one occurrence.
        #expect(
            body.components(separatedBy: "hasRepliedToTermination = false").count - 1 == 1,
            "the reply flag must not be reset on entry — that would defeat the reentrancy guard"
        )

        // The must-not-orphan steps (child process / NIO / VM teardown) must
        // run BEFORE the abandonable memory flush, so a watchdog firing only
        // ever cuts the flush.
        let liveExec = try #require(body.range(of: "await LiveExecRegistry.shared.terminateAll()"))
        let ensureShutdown = try #require(body.range(of: "await self.serverController.ensureShutdown()"))
        let flush = try #require(body.range(of: "await MemoryService.shared.flushAllPending"))

        #expect(
            liveExec.lowerBound < flush.lowerBound,
            "orphan-prone child processes must be killed before the abandonable memory flush"
        )

    }

    @Test("NIO server stop reports completion so the group isn't dropped mid-shutdown")
    func nioServerStopReportsCompletion() throws {
        let server = try Self.source("Networking/OsaurusServer.swift")
        // `stop` must return whether the EventLoopGroup actually shut down.
        #expect(
            server.contains("func stop(gracefully: Bool = true) async -> Bool"),
            "OsaurusServer.stop must return whether shutdown completed"
        )

        let controller = try Self.source("Networking/ServerController.swift")
        let start = try #require(controller.range(of: "func ensureShutdown() async"))
        let end = try #require(
            controller.range(of: "init()", range: start.upperBound ..< controller.endIndex)
        )
        let body = String(controller[start.lowerBound ..< end.lowerBound])

        // Quit-path drain must be bounded (`gracefully: false`) so a
        // lingering SSE child channel can't stall quit. Server lifecycles
        // now run on the process-wide shared EventLoopGroup which is never
        // shut down, so there is no mid-shutdown group to keep rooted (the
        // issue #860 "stay rooted on timeout" contract no longer applies)
        // and the actor is always released.
        #expect(
            body.contains("await server.stop(gracefully: false)"),
            "ensureShutdown must run a bounded (non-graceful) NIO drain on the quit path"
        )
        #expect(
            body.contains("serverActor = nil"),
            "ensureShutdown must release the server actor after the bounded drain"
        )
    }

    @Test("startup completion is tied to server bind, not plugin loading")
    func startupCompletionIsTiedToServerBindNotPluginLoading() throws {
        let appDelegate = try Self.source("AppDelegate.swift")
        let launchBody = try Self.functionBody(
            "public func applicationDidFinishLaunching(_ notification: Notification)",
            in: appDelegate
        )
        let observerBody = try Self.functionBody("private func setupObservers()", in: appDelegate)
        let successfulStartBody = try Self.functionBody(
            "private func completeFirstSuccessfulServerStart()",
            in: appDelegate
        )

        let startupCompleteCall = "LaunchGuard.markStartupComplete()"
        let startupCompleteCount = appDelegate.components(separatedBy: startupCompleteCall).count - 1
        #expect(
            startupCompleteCount == 3,
            "startup completion should only be cleared by the test-host branch, handled startup-error branch, and first-successful-server-start hook"
        )

        let serverBind = try #require(launchBody.range(of: "await serverStartupTask.value"))
        let keychainBranch = try #require(launchBody.range(of: "if keychainDisabledTestMode {"))
        let safeModeBranch = try #require(
            launchBody.range(
                of: "} else if !shouldLoadPluginsAtStartup {",
                range: keychainBranch.upperBound ..< launchBody.endIndex
            )
        )
        let keychainStartupComplete = try #require(
            launchBody.range(of: startupCompleteCall, range: keychainBranch.upperBound ..< safeModeBranch.lowerBound)
        )
        let runningCheck = try #require(launchBody.range(of: "if serverController.isRunning {"))
        let completionHook = try #require(launchBody.range(of: "completeFirstSuccessfulServerStart()"))
        let handledStartupErrorComplete = try #require(
            launchBody.range(
                of: "LaunchGuard.markStartupComplete()",
                range: completionHook.upperBound ..< launchBody.endIndex
            )
        )
        let isRunningSink = try #require(observerBody.range(of: "serverController.$isRunning"))
        let runningObserverHook = try #require(
            observerBody.range(of: "if isRunning {\n                    self?.completeFirstSuccessfulServerStart()")
        )
        let configurationSink = try #require(observerBody.range(of: "serverController.$configuration"))
        let successfulBindGuard = try #require(
            successfulStartBody.range(of: "guard serverController.isRunning else { return }")
        )
        let firstSuccessGuard = try #require(
            successfulStartBody.range(of: "guard !hasCompletedFirstServerStartWork else { return }")
        )
        let startupComplete = try #require(successfulStartBody.range(of: startupCompleteCall))
        let pluginLoad = try #require(
            successfulStartBody.range(of: "await PluginManager.shared.ensurePromptCatalogReady()")
        )
        let pluginRepositoryRefresh = try #require(
            successfulStartBody.range(of: "PluginRepositoryService.shared.startBackgroundRefresh()")
        )

        #expect(
            keychainBranch.lowerBound < keychainStartupComplete.lowerBound
                && keychainStartupComplete.lowerBound < safeModeBranch.lowerBound,
            "keychain-disabled test hosts must clear LaunchGuard without requiring a successful local bind"
        )
        #expect(
            serverBind.lowerBound < runningCheck.lowerBound && runningCheck.lowerBound < completionHook.lowerBound,
            "the initial server startup task must feed the first-successful-server-start hook only after checking bind success"
        )
        #expect(
            completionHook.lowerBound < handledStartupErrorComplete.lowerBound,
            "handled startup errors must clear LaunchGuard without running plugin or repository startup work"
        )
        #expect(
            isRunningSink.lowerBound < runningObserverHook.lowerBound
                && runningObserverHook.lowerBound < configurationSink.lowerBound,
            "later successful starts must also feed the first-successful-server-start hook"
        )
        #expect(
            successfulBindGuard.lowerBound < startupComplete.lowerBound,
            "LaunchGuard must mark startup complete only after successful server startup"
        )
        #expect(
            firstSuccessGuard.lowerBound < startupComplete.lowerBound,
            "first-successful-server-start work must be idempotent across initial and later start notifications"
        )
        #expect(
            startupComplete.lowerBound < pluginLoad.lowerBound,
            "plugin loading must start after startup completion"
        )
        #expect(
            startupComplete.lowerBound < pluginRepositoryRefresh.lowerBound,
            "plugin repository refresh must start after startup completion"
        )
    }

    @Test("safe-mode recovery restores all launch-skipped subsystems")
    func safeModeRecoveryRestoresSkippedSubsystems() throws {
        let appDelegate = try Self.source("AppDelegate.swift")
        let observerBody = try Self.functionBody("private func setupSafeModeRecovery()", in: appDelegate)
        let recoveryBody = try Self.functionBody(
            "private func recoverFromSafeMode(recoveredFeatures: LaunchGuard.Feature)",
            in: appDelegate
        )

        #expect(observerBody.contains("LaunchGuard.Feature(rawValue: rawFeatures)"))
        #expect(
            recoveryBody.contains("guard !recoveredFeatures.isEmpty else { return }"),
            "safe-mode recovery must not burn its one-shot guard on a missing or empty recoveredFeatures payload"
        )
        #expect(
            recoveryBody.contains(
                "if recoveredFeatures.contains(.plugins)"
            ) && recoveryBody.contains("await PluginManager.shared.loadAll()")
        )
        #expect(
            recoveryBody.contains(
                "if recoveredFeatures.contains(.plugins)"
            ) && recoveryBody.contains("PluginRepositoryService.shared.startBackgroundRefresh()")
        )
        #expect(
            recoveryBody.contains(
                "if recoveredFeatures.contains(.sandbox)"
            ) && recoveryBody.contains("SandboxToolRegistrar.shared.start()")
        )
        #expect(
            recoveryBody.contains(
                "if recoveredFeatures.contains(.distillation)"
            ) && recoveryBody.contains("await MemoryConsolidator.shared.start()")
                && recoveryBody.contains("await self?.launchEmbeddingInitTask?.value")
        )
        #expect(
            recoveryBody.contains(
                "if recoveredFeatures.contains(.autoModelLoad)"
            ) && recoveryBody.contains("await SpeechService.shared.autoLoadIfNeeded()")
        )
    }

    @Test("live proof keychain-disabled mode keeps app startup off user Keychain")
    func liveProofKeychainDisabledModeKeepsStartupOffUserKeychain() throws {
        let paths = try Self.source("Utils/OsaurusPaths.swift")
        let storage = try Self.source("Identity/StorageKeyManager.swift")
        let appDelegate = try Self.source("AppDelegate.swift")
        let keychainHelper = try Self.source("Services/Keychain/KeychainQueryHelpers.swift")
        let agentSecrets = try Self.source("Services/Keychain/AgentSecretsKeychain.swift")
        let toolSecrets = try Self.source("Services/Keychain/ToolSecretsKeychain.swift")
        let remoteProvider = try Self.source("Services/Provider/RemoteProviderKeychain.swift")
        let mcpProvider = try Self.source("Services/MCP/MCPProviderKeychain.swift")

        #expect(paths.contains("OSAURUS_TEST_ROOT"))
        #expect(storage.contains("OSAURUS_DISABLE_KEYCHAIN_FOR_TESTS"))
        #expect(storage.contains("generateInMemoryKey()"))
        #expect(storage.contains("if Self.disablesKeychainForProcess"))
        #expect(appDelegate.contains("private var keychainDisabledTestMode"))
        #expect(appDelegate.contains("private var keychainDisabledUIPresentationMode"))
        #expect(appDelegate.contains("OSAURUS_KEYCHAIN_FREE_SHOW_UI"))
        #expect(appDelegate.contains("Keychain disabled by OSAURUS_DISABLE_KEYCHAIN_FOR_TESTS=1"))
        #expect(appDelegate.contains("if keychainDisabledTestMode {"))
        // The provider connects stay behind the keychain-disabled gate and
        // run concurrently (one slow MCP server must not delay every model
        // provider).
        let mcpConnect = try #require(
            appDelegate.range(
                of: "async let mcpConnects: Void = MCPProviderManager.shared.connectEnabledProviders()"
            )
        )
        let remoteConnect = try #require(
            appDelegate.range(
                of:
                    "async let remoteConnects: Void =\n                    RemoteProviderManager.shared.connectEnabledProviders()"
            )
        )
        let connectGate = try #require(
            appDelegate.range(
                of:
                    "if !keychainDisabledTestMode {\n                // MCP and remote-provider startup connects run concurrently:"
            )
        )
        #expect(connectGate.lowerBound < mcpConnect.lowerBound)
        #expect(mcpConnect.lowerBound < remoteConnect.lowerBound)
        // Keychain-free launches skip the sandbox unless a live sandbox proof
        // opts in explicitly.
        #expect(
            appDelegate.contains(
                "if (!keychainDisabledTestMode || keychainDisabledSandboxMode) && !LaunchGuard.shouldSkip(.sandbox) {\n            SandboxToolRegistrar.shared.start()"
            )
        )
        #expect(appDelegate.contains(#"environment["OSAURUS_KEYCHAIN_FREE_SANDBOX"] == "1""#))
        #expect(appDelegate.contains("Headless live-proof launches only need the local HTTP server"))
        #expect(appDelegate.contains("keychainDisabledTestMode && !keychainDisabledUIPresentationMode"))
        #expect(keychainHelper.contains("disablesKeychainForProcess"))
        #expect(agentSecrets.contains("if KeychainQueryHelpers.disablesKeychainForProcess { return nil }"))
        #expect(toolSecrets.contains("if KeychainQueryHelpers.disablesKeychainForProcess { return nil }"))
        #expect(remoteProvider.contains("if KeychainQueryHelpers.disablesKeychain(for: service) { return nil }"))
        #expect(mcpProvider.contains("if KeychainQueryHelpers.disablesKeychainForProcess { return nil }"))
    }

    @Test("Chat UI routes parsed reasoning only through the typed reasoning event")
    func chatUIRoutesParsedReasoningOnlyThroughReasoningSentinel() throws {
        let chatView = try Self.source("Views/Chat/ChatView.swift")
        let processor = try Self.source("Utils/StreamingDeltaProcessor.swift")

        let reasoningDecode = try #require(chatView.range(of: "case .reasoningDelta(let reasoning) = event"))
        let receiveReasoning = try #require(chatView.range(of: "processor.receiveReasoning(reasoning)"))
        let contentDelta = try #require(chatView.range(of: "processor.receiveDelta(delta)"))
        #expect(reasoningDecode.lowerBound < receiveReasoning.lowerBound)
        #expect(receiveReasoning.lowerBound < contentDelta.lowerBound)
        #expect(!chatView.contains("processor.receiveDelta(reasoning)"))
        #expect(!chatView.contains("reasoning.contains(\"thought\")"))
        #expect(!chatView.contains("reasoning.contains(\"<|channel>"))

        let receiveStart = try #require(processor.range(of: "func receiveReasoning(_ text: String)"))
        let receiveEnd = try #require(
            processor.range(
                of: "    }\n\n    /// Force-flush",
                range: receiveStart.upperBound ..< processor.endIndex
            )
        )
        let receiveBody = String(processor[receiveStart.lowerBound ..< receiveEnd.upperBound])
        #expect(receiveBody.contains("appendThinking(text)"))
        #expect(!receiveBody.contains("appendContent"))
        #expect(!receiveBody.contains("<think"))
        #expect(!receiveBody.contains("<|channel"))
        #expect(!receiveBody.contains("thought"))
    }

    @Test("ChatEngine stream wrapper does not accumulate reasoning sentinels as visible response text")
    func chatEngineStreamWrapperKeepsReasoningOutOfVisibleAccumulator() throws {
        let chatEngine = try Self.source("Services/Chat/ChatEngine.swift")
        let reasoningDecode = try #require(
            chatEngine.range(of: "if case .reasoning(let reasoning) = event")
        )
        let yieldReasoning = try #require(
            chatEngine.range(
                of: "continuation.yield(element)\n                        continue",
                range: reasoningDecode.upperBound ..< chatEngine.endIndex
            )
        )
        let visibleAppend = try #require(chatEngine.range(of: "responseAccumulator.append(delta)"))
        let textEstimate = try #require(chatEngine.range(of: "let estimated = TokenEstimator.estimate(delta)"))

        #expect(reasoningDecode.lowerBound < yieldReasoning.lowerBound)
        #expect(yieldReasoning.lowerBound < visibleAppend.lowerBound)
        #expect(yieldReasoning.lowerBound < textEstimate.lowerBound)
        #expect(chatEngine.contains("if let text = StreamingReasoningHint.decode(delta) { return .reasoning(text) }"))
        #expect(chatEngine.contains("case .reasoningDelta(let text): return .reasoning(text)"))
        let textGuard = try #require(chatEngine.range(of: "guard case .text(let delta) = event else { continue }"))
        #expect(textGuard.lowerBound < visibleAppend.lowerBound)
    }

    @Test("ChatEngine completeChat preserves reasoning_content before generic sentinel filtering")
    func chatEngineCompleteChatPreservesReasoningContentBeforeSentinelFiltering() throws {
        let chatEngine = try Self.source("Services/Chat/ChatEngine.swift")

        let toolStreamStart = try #require(chatEngine.range(of: "let stream = try await toolSvc.streamWithTools("))
        let toolResponseStart = try #require(
            chatEngine.range(
                of: "let outputTokens = toolStepTokenCount ?? TokenEstimator.estimate(text + reasoning)",
                range: toolStreamStart.upperBound ..< chatEngine.endIndex
            )
        )
        let toolSlice = chatEngine[toolStreamStart.lowerBound ..< toolResponseStart.lowerBound]
        let toolReasoning = try #require(
            toolSlice.range(of: "if let reasoningDelta = StreamingReasoningHint.decode(delta)")
        )
        let toolSentinel = try #require(toolSlice.range(of: "if StreamingToolHint.isSentinel(delta)"))
        #expect(toolReasoning.lowerBound < toolSentinel.lowerBound)

        let plainStreamStart = try #require(chatEngine.range(of: "let stream = try await service.streamDeltas("))
        let plainResponseStart = try #require(
            chatEngine.range(
                of: "let outputTokens = authoritativeOutputTokens",
                range: plainStreamStart.upperBound ..< chatEngine.endIndex
            )
        )
        let plainSlice = chatEngine[plainStreamStart.lowerBound ..< plainResponseStart.lowerBound]
        let plainReasoning = try #require(
            plainSlice.range(of: "if let reasoningDelta = StreamingReasoningHint.decode(delta)")
        )
        let plainSentinel = try #require(plainSlice.range(of: "if StreamingToolHint.isSentinel(delta)"))
        #expect(plainReasoning.lowerBound < plainSentinel.lowerBound)

        #expect(chatEngine.contains("reasoning_content: reasoning.isEmpty ? nil : reasoning"))
    }

    @Test("Settings sidebar keeps bounded navigation rows accessibility-stable")
    func settingsSidebarUsesEagerRowsForAccessibility() throws {
        let sidebar = try Self.source("Views/Management/SidebarNavigation.swift")
        let start = try #require(sidebar.range(of: "var itemList: some View"))
        let end = try #require(
            sidebar.range(of: "func sectionHeader(", range: start.upperBound ..< sidebar.endIndex)
        )
        let itemList = String(sidebar[start.lowerBound ..< end.lowerBound])

        #expect(itemList.contains("VStack("))
        #expect(!itemList.contains("LazyVStack("))
        #expect(itemList.contains("proxy.scrollTo(newValue"))
    }

    @Test("Chat UI sends accumulated history and marks implicit sampling without forcing native MTP")
    func chatUISendsAccumulatedHistoryWithFrozenGenerationControls() throws {
        let chatView = try Self.source("Views/Chat/ChatView.swift")

        let buildMessages = try #require(chatView.range(of: "func buildMessages() -> [ChatMessage]"))
        let streamRequest = try #require(chatView.range(of: "var req = ResponsesInferenceRequest("))

        #expect(
            chatView.contains("for (index, t) in turns.enumerated()"),
            "Chat UI must build requests from accumulated turns, not just the newest user text."
        )
        #expect(
            chatView.contains("if !sys.isEmpty { msgs.append(ChatMessage(role: \"system\", content: sys)) }"),
            "Chat UI request history must retain the composed system/context prefix."
        )
        // Indentation-tolerant regex: the loop body must (a) gate the
        // append on the optional return from `turnToMessage`, and (b)
        // forward the resulting message via `msgs.append(msg)`. Pinning
        // the exact whitespace was fragile — wrapping the surrounding
        // closure in another layer (as Phase A/B did) silently broke
        // the literal even though the contract was preserved.
        let appendRegex = try NSRegularExpression(
            pattern:
                #"if let msg = turnToMessage\(\s*t, isLastTurn: isLastTurn, isLatestUserTurn: t\.id == latestUserTurnId\)\s*\{\s+msgs\.append\(msg\)\s+\}"#
        )
        let appendNSRange = NSRange(chatView.startIndex ..< chatView.endIndex, in: chatView)
        #expect(
            appendRegex.firstMatch(in: chatView, range: appendNSRange) != nil,
            "Every non-empty prior user/assistant/tool turn should be converted into ChatMessage history."
        )
        #expect(buildMessages.lowerBound < streamRequest.lowerBound)
        #expect(
            chatView.contains("temperature: effectiveTemp"),
            "The UI must forward the agent/profile temperature."
        )
        #expect(
            chatView.contains(
                "tools: iterationToolSpecs.isEmpty ? nil : iterationToolSpecs"
            ),
            "Chat UI should send the current run schema, including tools loaded for the next iteration."
        )
        #expect(
            Self.chatToolChoiceComesFromPolicy(chatView)
                && chatView.contains("toolChoice: requestedToolChoice"),
            "Chat UI should route explicit tool-use prompts through the shared policy instead of hard-coding auto for every tool-enabled turn."
        )
        #expect(
            chatView.contains("tools: iterationToolSpecs,")
                && chatView.contains("taskIntent: taskIntent,")
                && chatView.contains("let resolvedTaskIntent = taskIntent ?? ChatTaskIntent(userText: text)")
                && chatView.contains("attempt: attempt"),
            "Chat UI tool-choice policy must see the current iteration tools, this send's original task provenance, and attempt count so host delivery wrappers cannot force a tool call or repeat the first-turn policy."
        )
        #expect(
            chatView.contains("var turnGenerationControls = generationControls")
                && chatView.contains("if !generationControls.hasResolvedReasoning {")
                && chatView.contains("turnGenerationControls = ChatTurnGenerationControls.captureForSend(")
                && chatView.contains("turnGenerationControls.hasResolvedReasoning = true"),
            "Chat UI must freeze prompt-affecting model controls once at send time, after bounded cold-cache recovery, instead of rereading mutable UI state between tool iterations."
        )
        #expect(
            chatView.contains("turnGenerationControls.apply(to: &req)"),
            "Every normal agent-loop reconstruction must carry the turn's explicit Thinking choice."
        )
        #expect(
            chatView.contains("turnGenerationControls.apply(to: &finalReq)"),
            "The post-budget finalizer must carry the same explicit Thinking choice as the tool loop it closes."
        )
    }

    @Test("Tools settings renders runtime-managed folder and sandbox tools")
    func toolsSettingsShowsRuntimeManagedToolRows() throws {
        let toolsView = try Self.source("Views/Plugin/ToolsManagerView.swift")

        #expect(
            toolsView.contains("@State private var runtimeManagedToolEntries"),
            "Tools settings must keep a visible runtime-managed tool snapshot so folder/sandbox chat tools do not look unavailable."
        )
        #expect(
            toolsView.contains("ToolRegistry.shared.runtimeManagedToolNames")
                && toolsView.contains("ToolRegistry.shared.builtInSandboxToolNamesSnapshot"),
            "Tools settings must source runtime-managed and built-in sandbox tools from ToolRegistry, not plugin/provider catalogs."
        )
        #expect(
            toolsView.contains("builtInNativeToolEntries + runtimeManagedToolEntries"),
            "Runtime-managed tools must render inside the Built-in catalog group so chat-visible folder/sandbox tools never look missing."
        )
        #expect(
            toolsView.contains("RuntimeManagedToolEntryRow")
                && toolsView.contains("badge: sourceBadge(for: entry)")
                && toolsView.contains("return L(\"Sandbox\")")
                && toolsView.contains("return L(\"Folder\")"),
            "Runtime-managed tools must be visible as operational rows with concrete Folder/Sandbox origin badges, without pretending they are normal plugin toggle rows."
        )
        #expect(
            toolsView.contains("rowsByName[$0.name]?.source == .sandboxPlugin")
                && toolsView.contains("union(customTools.map(\\.name))"),
            "The All tab must give custom (sandbox-plugin) tools their own group and exclude them from the built-in fallback so every registered tool has exactly one home."
        )
    }

    @Test("Tools settings caps expanded tool groups to avoid eager scroll layout")
    func toolsSettingsCapsExpandedToolGroups() throws {
        let toolsView = try Self.source("Views/Plugin/ToolsManagerView.swift")

        #expect(
            toolsView.contains("let toolGroupRenderCapValue = 20"),
            "Tools settings must keep a shared per-group render cap so large plugin/provider catalogs do not eagerly lay out every row while scrolling."
        )
        #expect(
            toolsView.contains("private func cappedGroup<Row: View>"),
            "Flat built-in/custom tool groups should use the shared capped renderer."
        )
        #expect(
            toolsView.contains("private var visibleTools: [ToolRegistry.ToolEntry]")
                && toolsView.contains("ShowAllToolsButton("),
            "Plugin and connection cards should cap expanded rows and expose an explicit show-all control."
        )
    }

    @Test("SwiftUI previews are gated out of CLI SwiftPM builds")
    func swiftUIPreviewsArePreviewMacroGated() throws {
        var failures: [String] = []

        for url in try Self.swiftFiles(under: "Views") {
            let source = try String(contentsOf: url, encoding: .utf8)
            let lines = source.components(separatedBy: .newlines)
            let previewLines = lines.indices.filter { lines[$0].hasPrefix("#Preview") }
            guard let firstPreviewLine = previewLines.first,
                let lastPreviewLine = previewLines.last
            else {
                continue
            }

            let relativePath = url.path.replacingOccurrences(
                of: Self.packageRoot().path + "/",
                with: ""
            )

            let guardLine = firstPreviewLine > 0 ? lines[firstPreviewLine - 1] : ""
            if guardLine != "#if DEBUG && canImport(PreviewsMacros)" {
                failures.append("\(relativePath): first #Preview is not preceded by the PreviewsMacros gate")
                continue
            }

            var braceDepth = 0
            var sawOpeningBrace = false
            var previewCloseLine: Int?
            for index in lastPreviewLine ..< lines.count {
                for character in lines[index] {
                    switch character {
                    case "{":
                        braceDepth += 1
                        sawOpeningBrace = true
                    case "}":
                        if sawOpeningBrace {
                            braceDepth -= 1
                        }
                    default:
                        break
                    }
                }

                if sawOpeningBrace, braceDepth == 0 {
                    previewCloseLine = index
                    break
                }
            }

            guard let previewCloseLine else {
                failures.append("\(relativePath): last #Preview block did not close")
                continue
            }

            let searchStart = previewCloseLine + 1
            let nextContentLine =
                searchStart < lines.endIndex
                ? lines.indices[searchStart...]
                    .first { !lines[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                : nil
            if nextContentLine == nil || lines[nextContentLine!] != "#endif" {
                failures.append(
                    "\(relativePath): PreviewsMacros gate must close immediately after the last preview block"
                )
            }
        }

        if !failures.isEmpty {
            let message = failures.joined(separator: "\n")
            Issue.record("\(message)")
        }
    }

}
