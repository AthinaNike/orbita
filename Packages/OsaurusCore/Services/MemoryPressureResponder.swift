//
//  MemoryPressureResponder.swift
//  osaurus
//
//  Responds to macOS memory-pressure events by proactively freeing app-side
//  caches (warning) and unloading idle voice models (critical), instead of
//  relying solely on NSCache's passive eviction.
//
//  It only frees what is rebuilt or reloaded on next use, and logs every
//  action so the behavior is observable.
//

import Foundation
import os

public final class MemoryPressureResponder: @unchecked Sendable {
    public static let shared = MemoryPressureResponder()

    private static let log = Logger(subsystem: "com.dinoki.osaurus", category: "MemoryPressure")

    private let queue = DispatchQueue(label: "com.dinoki.osaurus.memory-pressure", qos: .utility)
    private var source: DispatchSourceMemoryPressure?

    public enum Level: Int, Sendable {
        case normal
        case warning
        case critical
    }

    private let levelLock = OSAllocatedUnfairLock(initialState: Level.normal)

    /// The last level macOS reported. Starts at `.normal`.
    public var currentLevel: Level { levelLock.withLock { $0 } }

    private init() {}

    /// Install the memory-pressure handler. Idempotent; called once at launch.
    public func start() {
        queue.sync {
            guard source == nil else { return }
            let src = DispatchSource.makeMemoryPressureSource(
                eventMask: [.normal, .warning, .critical],
                queue: queue
            )
            src.setEventHandler { [weak self] in
                guard let self, let source = self.source else { return }
                let event = source.data
                if event.contains(.critical) {
                    self.levelLock.withLock { $0 = .critical }
                    Self.log.warning("critical memory pressure — freeing caches and idle voice models")
                    self.respondToWarning()
                    self.respondToCritical()
                } else if event.contains(.warning) {
                    self.levelLock.withLock { $0 = .warning }
                    Self.log.info("memory pressure warning — freeing app caches")
                    self.respondToWarning()
                } else if event.contains(.normal) {
                    self.levelLock.withLock { $0 = .normal }
                    Self.log.info("memory pressure back to normal")
                }
            }
            src.activate()
            source = src
        }
    }

    public func stop() {
        queue.sync {
            source?.cancel()
            source = nil
        }
    }

    /// Warning tier: drop reconstructible UI caches. Everything here is
    /// re-derived lazily on next use; nothing user-visible is lost.
    private func respondToWarning() {
        ThreadCache.shared.clear()
        ChatImageCache.shared.removeAll()
        LaTeXRenderer.shared.clearCache()
        SymbolImageCache.clear()
        NativeHeaderView.clearMonogramCache()
        AvatarBitmapRenderer.shared.removeAll()
        clearCodeHighlightCache()
        WorkflowMediaThumbnailCache.removeAll()
        OsaurusDatabaseHandle.releaseCachedPages()
    }

    /// Critical tier: additionally release idle voice models.
    private func respondToCritical() {
        Task { @MainActor in
            SpeechService.shared.unloadIfIdle()
            TTSService.shared.unloadIfIdle()
        }
    }
}
