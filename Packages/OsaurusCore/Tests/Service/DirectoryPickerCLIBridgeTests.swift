import Darwin
import Foundation
import Testing

@testable import OsaurusCore

@Suite("Directory picker CLI bridge")
@MainActor
struct DirectoryPickerCLIBridgeTests {
    private let bookmarkKey = "ModelDirectoryBookmark"
    private let sharedPathKey = "modelsDirectoryPath"

    private struct Fixture {
        let root: URL
        let appDomain: String
        let sharedDomain: String
        let app: UserDefaults
        let shared: UserDefaults

        init() throws {
            let id = UUID().uuidString
            let tempParent = FileManager.default.temporaryDirectory.path
            let physicalParent = try #require(tempParent.withCString { realpath($0, nil) })
            defer { free(physicalParent) }
            root = URL(
                fileURLWithFileSystemRepresentation: physicalParent,
                isDirectory: true,
                relativeTo: nil
            ).appendingPathComponent("directory-cli-\(id)", isDirectory: true)
            let appName = "test.osaurus.directory.app.\(id)"
            let sharedName = "test.osaurus.directory.shared.\(id)"
            appDomain = appName
            sharedDomain = sharedName
            app = try #require(UserDefaults(suiteName: appName))
            shared = try #require(UserDefaults(suiteName: sharedName))
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        func directory(_ name: String) throws -> URL {
            let url = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }

        func cleanup() {
            app.removePersistentDomain(forName: appDomain)
            shared.removePersistentDomain(forName: sharedDomain)
            try? FileManager.default.removeItem(at: root)
        }
    }

    private final class ReloadEvents: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []
        func append(_ value: String) {
            lock.lock()
            values.append(value)
            lock.unlock()
        }
        func snapshot() -> [String] {
            lock.lock()
            defer { lock.unlock() }
            return values
        }
    }

    @Test func nativeControlObserverRoutesModelsReloadWithoutHTTP() throws {
        var root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        root.deleteLastPathComponent()
        root.deleteLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("AppDelegate.swift"), encoding: .utf8)
        #expect(source.contains("selector: #selector(handleModelsReloadCommand(_:))"))
        #expect(source.contains("name: Self.controlModelsReloadNotification"))
        let start = try #require(source.range(of: "@objc private func handleModelsReloadCommand"))
        let end = try #require(source.range(of: "/// Local process notification only", range: start.upperBound..<source.endIndex))
        let handler = String(source[start.lowerBound..<end.lowerBound])
        #expect(handler.contains("Task { @MainActor in"))
        #expect(handler.contains("Self.reloadLocalModelsAfterCLIInstall()"))
        #expect(!handler.contains("HTTP"))
        #expect(!handler.contains("accessKey"))
    }
}
