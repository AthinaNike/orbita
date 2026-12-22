//
//  ImageOutputFormat.swift
//  osaurus
//

import Foundation

/// Container format of a generated image.
public enum ImageOutputFormat: String, Sendable, Codable, CaseIterable {
    case png
    case jpeg
    case webp
}
