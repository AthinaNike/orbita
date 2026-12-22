//
//  EmbeddingService.swift
//  osaurus
//
//  Text embeddings for every semantic index and for the /v1/embeddings
//  (OpenAI) and /api/embed (Ollama) endpoints, from the one model bundled
//  with the app.
//

import Foundation
import VecturaKit
import os

public actor EmbeddingService {
    public static let shared = EmbeddingService()

    /// Name reported in the `model` field of the embeddings APIs and logs.
    public static let modelName = "potion-base-4M"

    /// Repository-style id, also accepted by the embeddings APIs.
    public static let modelId = "minishlab/potion-base-4M"

    /// Vector width, known without loading the model so VecturaKit can open
    /// its indexes at launch.
    public static let embeddingDimension = 128

    /// Vectura directory name each search service stores its index under.
    public static let indexDirectoryName = "vectura"

    enum APIModelError: LocalizedError {
        case unsupportedModel(String)

        var errorDescription: String? {
            switch self {
            case .unsupportedModel(let requested):
                return "Embedding model '\(requested)' is not supported by this endpoint. "
                    + "Use '\(EmbeddingService.modelName)' or '\(EmbeddingService.modelId)', "
                    + "the model built into ORBITA. No embeddings were generated."
            }
        }
    }

    /// The API serves the built-in model only. Reject other identities:
    /// returning one model's vectors for a different requested model silently
    /// corrupts callers' vector indexes.
    nonisolated static func validateAPIModel(_ requested: String) throws {
        let accepted = [modelName, modelId].map { $0.lowercased() }
        guard accepted.contains(requested.lowercased()) else {
            throw APIModelError.unsupportedModel(requested)
        }
    }

    /// Single shared embedder used by all VecturaKit indexes and the embedding API.
    public static let sharedEmbedder = SharedEmbedder()

    private static let logger = Logger(subsystem: "ai.osaurus", category: "EmbeddingService")

    private init() {}

    /// Logs a loud warning when the bundled model is missing (a broken build
    /// or install), so a search doesn't silently build an empty index. A fast
    /// existence probe only.
    public static func ensureModelPresent() {
        if modelDirectory() == nil {
            logger.warning(
                "Embedding model '\(modelName, privacy: .public)' is missing from the OsaurusCore bundle — semantic search will be EMPTY and unreliable. Rebuild/reinstall the app or set OSAURUS_EMBEDDING_MODEL_DIR."
            )
        }
    }

    /// The `OSAURUS_EMBEDDING_MODEL_DIR` override, else the copy shipped in
    /// OsaurusCore's resource bundle. Nil when neither is complete.
    static func modelDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundledDirectory: URL? = Bundle.module.url(forResource: modelName, withExtension: nil)
    ) -> URL? {
        let override = environment["OSAURUS_EMBEDDING_MODEL_DIR"].flatMap {
            $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true)
        }
        return [override, bundledDirectory].compactMap { $0 }.first { directory in
            ["model.safetensors", "tokenizer.json", "config.json"].allSatisfy {
                FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path)
            }
        }
    }

    /// Generate embeddings for one or more texts.
    public func embed(texts: [String]) async throws -> [[Float]] {
        try await Self.sharedEmbedder.embed(texts: texts)
    }
}

/// Loads the bundled model on first use and logs each batch to Insights.
public actor SharedEmbedder: VecturaEmbedder {
    private var embedder: StaticEmbedder?

    init() {}

    public var dimension: Int {
        get async throws { EmbeddingService.embeddingDimension }
    }

    public func embed(texts: [String]) async throws -> [[Float]] {
        let started = Date()
        do {
            let embedder = try loadedEmbedder()
            let result = texts.map(embedder.embed)
            logActivity(texts: texts, dimensions: result.first?.count, started: started, error: nil)
            return result
        } catch {
            logActivity(texts: texts, dimensions: nil, started: started, error: error)
            throw error
        }
    }

    public func embed(text: String) async throws -> [Float] {
        try await embed(texts: [text])[0]
    }

    private func loadedEmbedder() throws -> StaticEmbedder {
        if let embedder { return embedder }
        guard let directory = EmbeddingService.modelDirectory() else { throw StaticEmbedderError.modelNotFound }
        let loaded = try StaticEmbedder(directory: directory)
        embedder = loaded
        return loaded
    }

    /// One Insights `embedding` row per batch (metadata only — never the
    /// texts). Every local embedding — memory recall, tool/skill index,
    /// `/v1/embeddings` — funnels through this actor, so this is the single
    /// place that sees all of them. HTTP requests are skipped: that handler
    /// logs its own row.
    private func logActivity(texts: [String], dimensions: Int?, started: Date, error: Error?) {
        MediaActivityLogger.logEmbedding(
            model: EmbeddingService.modelName,
            textCount: texts.count,
            totalChars: texts.reduce(0) { $0 + $1.count },
            dimensions: dimensions,
            purpose: MediaActivityLogger.embeddingPurpose,
            durationMs: Date().timeIntervalSince(started) * 1000,
            error: error?.localizedDescription
        )
    }
}
