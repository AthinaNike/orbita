//
//  ServerConfiguration.swift
//  osaurus
//
//  Created by Terence on 8/17/25.
//

import Foundation

/// Appearance mode setting for the app
public enum AppearanceMode: String, Codable, CaseIterable, Sendable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    public var displayName: String {
        switch self {
        case .system: return L("System")
        case .light: return L("Light")
        case .dark: return L("Dark")
        }
    }
}

/// Configuration settings for the server
public struct ServerConfiguration: Codable, Equatable, Sendable {
    /// Server port (1-65535)
    public var port: Int

    /// Expose the server to the local network (0.0.0.0) or keep it on localhost (127.0.0.1)
    public var exposeToNetwork: Bool

    /// Start Osaurus automatically at login
    public var startAtLogin: Bool

    /// Hide the dock icon (run as accessory app)
    public var hideDockIcon: Bool

    /// Appearance mode (system, light, or dark)
    public var appearanceMode: AppearanceMode

    /// The active custom theme; nil is the built-in ORBITA theme.
    public var activeThemeId: UUID?

    /// Global UI font scale applied on top of the active theme's font sizes.
    /// 1.0 is the theme's own sizing; clamped to `fontSizeMultiplierRange`.
    public var fontSizeMultiplier: Double

    /// Number of threads for the event loop group
    public let numberOfThreads: Int

    /// Server backlog size
    public let backlog: Int32

    /// List of allowed origins for CORS. Empty disables CORS. Use "*" to allow any origin.
    public var allowedOrigins: [String]

    /// Optional validated proxy endpoint used by outbound URLSession traffic.
    public var globalProxyURL: String?

    /// Maximum HTTP request body size, in bytes, accepted by the public
    /// server before it returns `413 Payload Too Large`. Caps memory
    /// pressure from unauthenticated clients sending oversized bodies.
    /// Default: 32 MiB (generous for multimodal chat completions).
    public var maxRequestBodyBytes: Int


    private enum CodingKeys: String, CodingKey {
        case port
        case exposeToNetwork
        case startAtLogin
        case hideDockIcon
        case appearanceMode
        case activeThemeId
        case fontSizeMultiplier
        case numberOfThreads
        case backlog
        case allowedOrigins
        case globalProxyURL
        case maxRequestBodyBytes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ServerConfiguration.default
        self.port = try container.decodeIfPresent(Int.self, forKey: .port) ?? defaults.port
        self.exposeToNetwork =
            try container.decodeIfPresent(Bool.self, forKey: .exposeToNetwork) ?? defaults.exposeToNetwork
        self.startAtLogin =
            try container.decodeIfPresent(Bool.self, forKey: .startAtLogin) ?? defaults.startAtLogin
        self.hideDockIcon =
            try container.decodeIfPresent(Bool.self, forKey: .hideDockIcon) ?? defaults.hideDockIcon
        self.appearanceMode =
            try container.decodeIfPresent(AppearanceMode.self, forKey: .appearanceMode) ?? defaults.appearanceMode
        self.activeThemeId = try? container.decodeIfPresent(UUID.self, forKey: .activeThemeId)
        self.fontSizeMultiplier = Self.clampedFontSizeMultiplier(
            try container.decodeIfPresent(Double.self, forKey: .fontSizeMultiplier)
                ?? defaults.fontSizeMultiplier
        )
        self.numberOfThreads =
            try container.decodeIfPresent(Int.self, forKey: .numberOfThreads) ?? defaults.numberOfThreads
        self.backlog = try container.decodeIfPresent(Int32.self, forKey: .backlog) ?? defaults.backlog
        self.allowedOrigins =
            try container.decodeIfPresent([String].self, forKey: .allowedOrigins)
            ?? defaults.allowedOrigins
        self.globalProxyURL = try container.decodeIfPresent(String.self, forKey: .globalProxyURL)
        self.maxRequestBodyBytes =
            try container.decodeIfPresent(Int.self, forKey: .maxRequestBodyBytes)
            ?? defaults.maxRequestBodyBytes
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(port, forKey: .port)
        try container.encode(exposeToNetwork, forKey: .exposeToNetwork)
        try container.encode(startAtLogin, forKey: .startAtLogin)
        try container.encode(hideDockIcon, forKey: .hideDockIcon)
        try container.encode(appearanceMode, forKey: .appearanceMode)
        try container.encodeIfPresent(activeThemeId, forKey: .activeThemeId)
        try container.encode(fontSizeMultiplier, forKey: .fontSizeMultiplier)
        try container.encode(numberOfThreads, forKey: .numberOfThreads)
        try container.encode(backlog, forKey: .backlog)
        try container.encode(allowedOrigins, forKey: .allowedOrigins)
        try container.encodeIfPresent(globalProxyURL, forKey: .globalProxyURL)
        try container.encode(maxRequestBodyBytes, forKey: .maxRequestBodyBytes)
    }

    public init(
        port: Int,
        exposeToNetwork: Bool,
        startAtLogin: Bool,
        hideDockIcon: Bool = false,
        appearanceMode: AppearanceMode = .system,
        activeThemeId: UUID? = nil,
        fontSizeMultiplier: Double = 1.0,
        numberOfThreads: Int,
        backlog: Int32,
        allowedOrigins: [String] = [],
        globalProxyURL: String? = nil,
        maxRequestBodyBytes: Int = 32 * 1024 * 1024
    ) {
        self.port = port
        self.exposeToNetwork = exposeToNetwork
        self.startAtLogin = startAtLogin
        self.hideDockIcon = hideDockIcon
        self.appearanceMode = appearanceMode
        self.activeThemeId = activeThemeId
        self.fontSizeMultiplier = Self.clampedFontSizeMultiplier(fontSizeMultiplier)
        self.numberOfThreads = numberOfThreads
        self.backlog = backlog
        self.allowedOrigins = allowedOrigins
        self.globalProxyURL = globalProxyURL
        self.maxRequestBodyBytes = maxRequestBodyBytes
    }

    /// Default configuration
    public static var `default`: ServerConfiguration {
        ServerConfiguration(
            port: 1338,
            exposeToNetwork: false,
            startAtLogin: false,
            hideDockIcon: false,
            appearanceMode: .system,
            numberOfThreads: ProcessInfo.processInfo.activeProcessorCount,
            backlog: 256,
            allowedOrigins: [],
            globalProxyURL: nil,
            maxRequestBodyBytes: 32 * 1024 * 1024
        )
    }

    /// Allowed range for `fontSizeMultiplier`.
    public static let fontSizeMultiplierRange: ClosedRange<Double> = 0.7 ... 1.6

    public static func clampedFontSizeMultiplier(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(max(value, fontSizeMultiplierRange.lowerBound), fontSizeMultiplierRange.upperBound)
    }

    /// Validates if the port is in valid range
    public var isValidPort: Bool {
        (1 ..< 65536).contains(port)
    }
}
