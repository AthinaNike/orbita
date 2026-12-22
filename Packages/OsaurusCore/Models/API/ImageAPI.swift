//
//  ImageAPI.swift
//  osaurus
//
//  HTTP DTOs for the OpenAI-compatible `/v1/images/generations` and
//  `/v1/videos/*` surfaces. Request DTOs decode the wire body;
//  response/event DTOs encode it.
//

import Foundation

// MARK: - Requests

struct MediaTargetRequestDTO: Decodable, Sendable {
    let backend: String
    let provider_id: UUID?
    let model: String

    func target() -> MediaModelTarget? {
        let value = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        switch backend {
        case "remote_provider":
            guard let provider_id else { return nil }
            return MediaModelTarget(backend: .remoteProvider(provider_id), modelID: value)
        default:
            return nil
        }
    }
}

struct ImageGenerationRequestDTO: Decodable, Sendable {
    /// Optional: when omitted/empty the handler falls back to the configured
    /// default target (Settings → Model Defaults), matching
    /// the agent `image` tool's default-resolution behavior.
    let model: String?
    let target: MediaTargetRequestDTO?
    let prompt: String
    let negative_prompt: String?
    let n: Int?
    let size: String?
    let width: Int?
    let height: Int?
    let steps: Int?
    let guidance: Double?
    let seed: UInt64?
    let response_format: String?  // "url" | "b64_json"
    let output_format: String?  // "png" | "jpeg" | "webp"
    let stream: Bool?
    let aspect_ratio: String?
    let resolution: String?
    let quality: String?
    let allow_remote_media_spend: Bool?
}

struct VideoGenerationRequestDTO: Decodable {
    let target: MediaTargetRequestDTO
    let prompt: String
    let negative_prompt: String?
    let source_image: String?
    let duration: String
    let aspect_ratio: String?
    let resolution: String?
    let audio: Bool?
    let quote_token: String?
    let allow_remote_media_spend: Bool?
    var width: Int? = nil
    var height: Int? = nil
    var frame_count: Int? = nil
    var fps: Int? = nil
    var steps: Int? = nil
    var guidance: Float? = nil
    var seed: UInt64? = nil

    func request() -> MediaVideoGenerationRequest? {
        guard let target = target.target() else { return nil }
        let source = source_image.flatMap(HTTPHandler.decodeImageInputWithMIME)
        if source_image != nil, source == nil { return nil }
        return MediaVideoGenerationRequest(
            target: target,
            prompt: prompt,
            negativePrompt: negative_prompt,
            sourceImage: source?.data,
            sourceImageMIMEType: source?.mimeType,
            duration: duration,
            aspectRatio: aspect_ratio,
            resolution: resolution,
            audio: audio, width: width, height: height, frameCount: frame_count,
            fps: fps, steps: steps, guidance: guidance, seed: seed
        )
    }
}

struct VideoQuoteResponseDTO: Encodable {
    let quote_usd: Double
    let quote_token: String
    let expires_at: String
}

struct VideoResultResponseDTO: Encodable {
    let created: Int
    let url: String
    let mime_type: String
    let model: String
}

struct VideoJobResponseDTO: Encodable {
    let id: String
    let status: String
    let model: String
    let kind: String
    let quote_usd: Double?
    let url: String?
    let error: String?
    let effective_parameters: VideoEffectiveParameters?

    init(_ job: DurableMediaJob) {
        id = job.id.uuidString.lowercased()
        status = job.state.rawValue
        model = job.modelID
        kind = job.kind.rawValue
        quote_usd = job.quoteUSD
        url =
            job.outputURL == nil
            ? nil
            : "/v1/videos/jobs/\(job.id.uuidString.lowercased())/content"
        error = job.errorMessage
        effective_parameters = job.effectiveVideo
    }
}

// MARK: - Non-streaming result

struct ImageResultDTO: Encodable {
    let url: String?
    let b64_json: String?
    let seed: UInt64
}

struct ImagesResponseDTO: Encodable {
    let created: Int
    let data: [ImageResultDTO]
}

// MARK: - Streaming (SSE) event

/// One SSE `data:` payload. A single struct with optional fields — the
/// synthesized encoder omits nil keys, so each event type only carries the
/// fields the spec lists for it (`completed`, `error`, `cancelled`).
struct ImageStreamEventDTO: Encodable {
    let type: String
    var job_id: String? = nil
    var model: String? = nil
    var images: [ImageResultDTO]? = nil
    var message: String? = nil
}
