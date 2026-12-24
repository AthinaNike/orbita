//
//  ImageComposerSettings.swift
//  osaurus
//
//  The image and video options a person sets in the chat composer.
//

import Foundation

/// User-adjustable image and video settings owned by the chat composer. The
/// connected provider's model decides which of them it accepts.
public struct ImageComposerSettings: Sendable, Codable, Equatable {
    public var negativePrompt: String
    public var steps: Int
    public var guidance: Double
    public var width: Int
    public var height: Int
    public var seed: String
    public var aspectRatio: String?
    public var resolution: String?
    public var quality: String?
    public var background: String?
    public var task: String?
    public var thinkingLevel: String?
    public var duration: String?
    public var audio: Bool?
    public var outputFormat: ImageOutputFormat?
    public var imageCount: Int?

    public init(
        negativePrompt: String = "",
        steps: Int? = nil,
        guidance: Double? = nil,
        width: Int? = nil,
        height: Int? = nil,
        seed: String = "",
        aspectRatio: String? = nil,
        resolution: String? = nil,
        quality: String? = nil,
        background: String? = nil,
        task: String? = nil,
        thinkingLevel: String? = nil,
        duration: String? = nil,
        audio: Bool? = nil,
        outputFormat: ImageOutputFormat? = .png,
        imageCount: Int? = 1
    ) {
        self.negativePrompt = negativePrompt
        self.steps = steps ?? 20
        self.guidance = guidance ?? 3.5
        self.width = width ?? 512
        self.height = height ?? 512
        self.seed = seed
        self.aspectRatio = aspectRatio
        self.resolution = resolution
        self.quality = quality
        self.background = background
        self.task = task
        self.thinkingLevel = thinkingLevel
        self.duration = duration
        self.audio = audio
        self.outputFormat = outputFormat
        self.imageCount = imageCount
    }

    public var normalizedNegativePrompt: String? {
        let trimmed = negativePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public var normalizedSeed: UInt64? {
        let trimmed = seed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return UInt64(trimmed)
    }

    public var clampedSteps: Int {
        min(50, max(1, steps))
    }

    public var clampedWidth: Int {
        Self.clampDimension(width)
    }

    public var clampedHeight: Int {
        Self.clampDimension(height)
    }

    public var clampedGuidance: Float {
        Float(min(20, max(0, guidance)))
    }

    public var effectiveOutputFormat: ImageOutputFormat {
        outputFormat ?? .png
    }

    public var clampedImageCount: Int {
        min(4, max(1, imageCount ?? 1))
    }

    mutating func applyMediaDefaults(_ constraints: MediaModelConstraints) {
        aspectRatio = constraints.defaultAspectRatio ?? constraints.aspectRatios.first
        resolution = constraints.defaultResolution ?? constraints.resolutions.first
        quality = constraints.defaultQuality ?? constraints.qualities.first
        background = constraints.defaultBackground ?? constraints.backgrounds.first
        task = constraints.tasks.first
        thinkingLevel = constraints.defaultThinkingLevel ?? constraints.thinkingLevels.first
        duration = constraints.durations.first
        audio = constraints.audioConfigurable ? constraints.supportsAudio : nil
    }

    private static func clampDimension(_ value: Int) -> Int {
        let bounded = min(4096, max(256, value))
        let rounded = (bounded / 16) * 16
        return max(256, rounded)
    }
}
