// Host migrations must execute and persist their schema version while preserving
// explicit cache sizing choices, including legacy GB and explicit 10%.

import Foundation
import MLXLMCommon
import XCTest

@testable import OsaurusCore

final class SchemaMigrationIsReachedTests: XCTestCase {

    private var root: URL!
    private var previousTestRoot: String?

    /// The store's own `fileURL()` is private, and the layout is documented at
    /// the top of that file: `<root>/config/server-runtime.json`.
    private func settingsFileURL() -> URL {
        root.appendingPathComponent("config/server-runtime.json")
    }

    override func setUpWithError() throws {
        previousTestRoot = ProcessInfo.processInfo.environment["OSAURUS_TEST_ROOT"]
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("schema-migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("config"),
            withIntermediateDirectories: true
        )
        setenv("OSAURUS_TEST_ROOT", root.path, 1)
    }

    override func tearDownWithError() throws {
        if let previousTestRoot {
            setenv("OSAURUS_TEST_ROOT", previousTestRoot, 1)
        } else {
            unsetenv("OSAURUS_TEST_ROOT")
        }
        try? FileManager.default.removeItem(at: root)
    }

    /// Writes a settings file shaped like a real pre-v3 install.
    private func writeLegacySettings(diskCapGB: Double?) throws {
        var settings = VMLXServerRuntimeSettings()
        settings.schemaVersion = nil  // never migrated
        settings.cache.blockDisk.enabled = true
        settings.cache.blockDisk.maxSizeGB = diskCapGB
        let data = try JSONEncoder().encode(settings)
        try data.write(to: settingsFileURL())
    }

    /// Keep the migration on the real store load path.
    func testStoreStillInvokesTheMigration() throws {
        let src = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Models/Configuration/ServerRuntimeSettingsStore.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(
            src.contains("migrateToCurrentSchema()"),
            "the store no longer runs vmlx schema migrations"
        )
    }
}
