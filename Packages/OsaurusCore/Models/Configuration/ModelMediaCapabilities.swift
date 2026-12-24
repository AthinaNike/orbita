// What a chat model accepts as attachments, from provider metadata or the
// external runtime that runs the agent.

import Foundation

public enum ModelMediaCapabilities {

    public enum Modality: String, CaseIterable, Sendable {
        case image
        case video
        case audio

        public var label: String { rawValue }
    }

    public enum ModalityStatus: String, Sendable {
        case supported
        case unsupported
        case unproven
        case disabled

        public var isUsable: Bool {
            self == .supported
        }
    }

    public struct ModalityDescriptor: Equatable, Sendable {
        public let modality: Modality
        public let status: ModalityStatus
        public let reason: String

        public var isUsable: Bool { status.isUsable }

        public var summary: String {
            switch status {
            case .supported:
                return "\(modality.label): supported"
            case .unsupported:
                return "\(modality.label): unsupported"
            case .unproven:
                return "\(modality.label): proof required"
            case .disabled:
                return "\(modality.label): disabled"
            }
        }
    }

    public struct Descriptor: Equatable, Sendable {
        public let modelId: String
        public let capabilities: Capabilities
        public let image: ModalityDescriptor
        public let video: ModalityDescriptor
        public let audio: ModalityDescriptor

        public func descriptor(for modality: Modality) -> ModalityDescriptor {
            switch modality {
            case .image: return image
            case .video: return video
            case .audio: return audio
            }
        }

        public var statusSummary: String {
            [image, video, audio].map(\.summary).joined(separator: "; ")
        }

        public func rejectionMessage(for modality: Modality) -> String {
            let target = descriptor(for: modality)
            if capabilities.anyMedia {
                return "\(target.reason) The current model supports \(capabilities.summary) only."
            }
            return "\(target.reason) The current model is text-only."
        }
    }

    /// Per-modality capability flags for a single model. Drives the
    /// chat composer's drag/drop allowlist + the file-picker's
    /// `allowedContentTypes`.
    public struct Capabilities: Equatable, Sendable {
        public let supportsImage: Bool
        public let supportsVideo: Bool
        public let supportsAudio: Bool

        public static let textOnly = Capabilities(
            supportsImage: false,
            supportsVideo: false,
            supportsAudio: false
        )

        public static let imageOnly = Capabilities(
            supportsImage: true,
            supportsVideo: false,
            supportsAudio: false
        )

        public static let imageVideo = Capabilities(
            supportsImage: true,
            supportsVideo: true,
            supportsAudio: false
        )

        public static let omni = Capabilities(
            supportsImage: true,
            supportsVideo: true,
            supportsAudio: true
        )

        public var anyMedia: Bool {
            supportsImage || supportsVideo || supportsAudio
        }

        public var summary: String {
            var parts: [String] = []
            if supportsImage { parts.append("image") }
            if supportsVideo { parts.append("video") }
            if supportsAudio { parts.append("audio") }
            return parts.isEmpty ? "text-only" : parts.joined(separator: " + ")
        }
    }

    public static func composerCapabilities(
        fallbackSupportsImages: Bool,
        harnessKind: HarnessKind? = nil
    ) -> Capabilities {
        if let harnessKind {
            // Both existing adapters forward HarnessUserMessage.images.
            // An inactive built-in model must not gate that image channel.
            switch harnessKind {
            case .claudeCode, .piRPC: return .imageOnly
            }
        }
        return Capabilities(supportsImage: fallbackSupportsImages, supportsVideo: false, supportsAudio: false)
    }

    public static func composerDescriptor(
        modelId: String?,
        fallbackSupportsImages: Bool,
        harnessKind: HarnessKind? = nil
    ) -> Descriptor {
        let normalized = modelId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let displayId = normalized.isEmpty ? "unspecified model" : normalized
        let capabilities = composerCapabilities(
            fallbackSupportsImages: fallbackSupportsImages,
            harnessKind: harnessKind
        )
        let source = harnessKind != nil ? "external runtime image channel"
            : "provider capability metadata"
        return buildDescriptor(
            modelId: displayId,
            capabilities: capabilities,
            source: source
        )
    }

    struct UnsupportedAttachment: LocalizedError {
        let modality: String
        var errorDescription: String? {
            "The selected model has no verified \(modality) input capability. The attachment was retained; choose a compatible model or remove it before sending."
        }
    }

    static func validateAttachments(_ attachments: [Attachment], capabilities: Capabilities) throws {
        for attachment in attachments {
            switch attachment.kind {
            case .image, .imageRef:
                if !capabilities.supportsImage { throw UnsupportedAttachment(modality: "image") }
            case .video, .videoRef:
                if !capabilities.supportsVideo { throw UnsupportedAttachment(modality: "video") }
            case .audio, .audioRef:
                if !capabilities.supportsAudio { throw UnsupportedAttachment(modality: "audio") }
            case .document, .documentRef: break
            }
        }
    }

    // MARK: - Helpers

    private static func buildDescriptor(
        modelId: String,
        capabilities: Capabilities,
        source: String
    ) -> Descriptor {
        Descriptor(
            modelId: modelId,
            capabilities: capabilities,
            image: ModalityDescriptor(
                modality: .image,
                status: capabilities.supportsImage ? .supported : .unsupported,
                reason: capabilities.supportsImage
                    ? "Image input is enabled by \(source)."
                    : "Image input is not advertised for \(modelId)."
            ),
            video: ModalityDescriptor(
                modality: .video,
                status: capabilities.supportsVideo ? .supported : .unsupported,
                reason: capabilities.supportsVideo
                    ? "Video input is enabled by \(source)."
                    : "Video input is not advertised for \(modelId)."
            ),
            audio: audioDescriptor(
                modelId: modelId,
                capabilities: capabilities,
                source: source
            )
        )
    }

    private static func audioDescriptor(
        modelId: String,
        capabilities: Capabilities,
        source: String
    ) -> ModalityDescriptor {
        if capabilities.supportsAudio {
            return ModalityDescriptor(
                modality: .audio,
                status: .supported,
                reason: "Audio input is enabled by \(source)."
            )
        }
        return ModalityDescriptor(
            modality: .audio, status: .unsupported,
            reason: "Audio input is not advertised by the provider."
        )
    }
}
