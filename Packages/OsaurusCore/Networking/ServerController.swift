//
//  ServerController.swift
//  osaurus
//
//  Created by Terence on 8/17/25.
//

import Combine
import Darwin
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix

/// Main controller responsible for managing the server lifecycle
@MainActor
final class ServerController: ObservableObject {
    // MARK: - Published Properties

    @Published var isRunning: Bool = false
    @Published var lastErrorMessage: String?
    @Published var serverHealth: ServerHealth = .stopped
    @Published var localNetworkAddress: String = "127.0.0.1"
    @Published var configuration: ServerConfiguration = .default
    @Published var activeRequestCount: Int = 0
    @Published var isRestarting: Bool = false

    // Provide shared access to configuration for non-UI callers
    nonisolated static func sharedConfiguration() async -> ServerConfiguration? {
        await MainActor.run { [weak shared = ServerControllerHolder.shared.controller] in
            shared?.configuration
        }
    }

    /// Applies server settings on behalf of callers without the environment
    /// object (bundle imports). Goes through the live controller when one is
    /// wired, so a port, exposure or CORS change restarts the socket;
    /// otherwise the settings are saved and used at the next start.
    static func applyServerSettings(_ change: (inout ServerConfiguration) -> Void) async {
        guard let controller = ServerControllerHolder.shared.controller else {
            var configuration = ServerConfigurationStore.load() ?? .default
            change(&configuration)
            ServerConfigurationStore.save(configuration)
            return
        }
        var configuration = controller.configuration
        change(&configuration)
        await controller.applyConfiguration(configuration)
    }

    /// Current app-shell configuration for the declarative configure
    /// surface (exporter). Prefers the live controller's
    /// published value.
    static func appShellSettingsForConfigureTool() -> ServerConfiguration {
        ServerControllerHolder.shared.controller?.configuration
            ?? ServerConfigurationStore.load()
            ?? .default
    }

    /// Applies app-shell settings (start at login / hide dock icon) on
    /// behalf of the declarative `osaurus_config` surface, mirroring the
    /// General settings pane: persist, sync the live controller's
    /// published configuration, and (re)register the login item.
    static func applyAppShellSettingsFromConfigureTool(
        startAtLogin: Bool?,
        hideDockIcon: Bool?
    ) {
        let controller = ServerControllerHolder.shared.controller
        var configuration =
            controller?.configuration
            ?? ServerConfigurationStore.load()
            ?? .default
        let previousStartAtLogin = configuration.startAtLogin
        if let startAtLogin { configuration.startAtLogin = startAtLogin }
        if let hideDockIcon { configuration.hideDockIcon = hideDockIcon }
        ServerConfigurationStore.save(configuration)
        controller?.configuration = configuration
        if let startAtLogin, startAtLogin != previousStartAtLogin {
            LoginItemService.shared.applyStartAtLogin(startAtLogin)
        }
    }

    /// Convenience property for accessing port
    var port: Int {
        get { configuration.port }
        set { configuration.port = newValue }
    }

    // MARK: - Private Properties

    private var serverActor: OsaurusServer?

    // Singleton holder to allow async access to the current controller instance when injected as EnvironmentObject
    @MainActor
    private struct ServerControllerHolder {
        static var shared = ServerControllerHolder()
        weak var controller: ServerController?
        private init() {}
    }

    // MARK: - Generation Activity Signals (nonisolated for low overhead cross-actor calls)
    nonisolated static func signalGenerationStart() {
        Task { @MainActor in
            if let controller = ServerControllerHolder.shared.controller {
                controller.activeRequestCount &+= 1
            }
        }
    }

    nonisolated static func signalGenerationEnd() {
        Task { @MainActor in
            if let controller = ServerControllerHolder.shared.controller {
                controller.activeRequestCount = max(0, controller.activeRequestCount - 1)
            }
        }
    }

    // MARK: - Public Methods

    /// Brings the embedded HTTP server up on the live controller instance if it
    /// is not already running. Used by the App Intents surface to provide a
    /// fast, headless server-up path before issuing a localhost request. No-op
    /// when no controller has been wired (e.g. the app has not finished
    /// launching), in which case callers fall back to retry-with-backoff.
    static func ensureRunning() async {
        guard let controller = ServerControllerHolder.shared.controller else { return }
        if !controller.isRunning {
            await controller.startServer()
        }
    }

    /// Why the server isn't taking requests, or nil while it is (or before
    /// a controller is wired, when there is nothing to tell yet).
    static func notRunningReason() -> String? {
        guard let controller = ServerControllerHolder.shared.controller, !controller.isRunning else { return nil }
        return controller.lastErrorMessage ?? L("The server isn't running.")
    }

    /// Starts the server with current configuration
    func startServer() async {
        guard !isRunning else { return }
        guard configuration.isValidPort else {
            lastErrorMessage = "Invalid port: \(configuration.port). Port must be between 1 and 65535."
            serverHealth = .error(lastErrorMessage!)
            return
        }

        serverHealth = .starting

        do {
            let bindHost = configuration.exposeToNetwork ? "0.0.0.0" : "127.0.0.1"
            self.localNetworkAddress =
                configuration.exposeToNetwork ? self.getLocalIPAddress() : "127.0.0.1"

            print("[Osaurus] Starting NIO server on \(bindHost):\(configuration.port)")

            // Ensure any previous instance is shut down
            try await stopServerIfNeeded()

            // A port still held, most often by an Osaurus that is quitting
            // as this one launches, is retried for a few seconds before
            // giving up: otherwise the survivor runs with no server at all.
            var attempt = 1
            var server = OsaurusServer()
            while true {
                do {
                    try await server.start(
                        .init(host: bindHost, port: configuration.port, trustLoopback: !configuration.exposeToNetwork),
                        serverConfiguration: self.configuration
                    )
                    break
                } catch where Self.isAddressInUse(error) && attempt < Self.bindAttempts {
                    attempt += 1
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                    server = OsaurusServer()
                }
            }
            self.serverActor = server

            // Update state
            isRunning = true
            serverHealth = .running
            lastErrorMessage = nil
            print("[Osaurus] NIO server started successfully on port \(configuration.port)")
        } catch {
            handleServerError(error)
        }
    }

    /// Restarts the server to apply configuration changes
    func restartServer() async {
        isRestarting = true
        serverHealth = .restarting
        defer { isRestarting = false }
        if serverActor != nil || isRunning {
            await stopServer()
        }
        await startServer()
    }

    /// Stops the running server
    func stopServer() async {
        // If nothing to stop, return
        guard serverActor != nil else { return }
        if !isRestarting { serverHealth = .stopping }
        print("[Osaurus] Stopping NIO server...")

        isRunning = false

        // Stop the actor-backed server if present. The event-loop group is
        // process-shared (`SharedEventLoopGroups.server`), so stop only
        // closes channels — no thread/descriptor churn on restart.
        if let server = serverActor {
            await server.stop(gracefully: true)
            serverActor = nil
        }

        localNetworkAddress = "127.0.0.1"

        if !isRestarting { serverHealth = .stopped }
        print("[Osaurus] Server stopped successfully")
    }

    /// Ensures the server is properly shut down before app termination
    func ensureShutdown() async {
        HarnessGrantStore.shared.revokeAll()
        guard serverActor != nil else { return }

        print("[Osaurus] Ensuring NIO server shutdown before app termination")
        isRunning = false
        serverHealth = .stopping

        if let server = serverActor {
            // Termination path: bounded (`gracefully: false`) drain so a
            // lingering SSE child channel can't stall quit. The shared
            // event-loop group is never shut down, so there is no
            // mid-shutdown group to keep rooted (issue #860 no longer
            // applies).
            _ = await server.stop(gracefully: false)
            serverActor = nil
        }

        localNetworkAddress = "127.0.0.1"

        print("[Osaurus] Server shutdown completed")
    }

    // Capture singleton pointer on init attach to UI
    init() {
        ServerControllerHolder.shared.controller = self
        if let saved = ServerConfigurationStore.load() {
            self.configuration = saved
        }
    }

    /// Checks if the server is responsive
    func checkServerHealth() async -> Bool {
        guard isRunning else { return false }

        do {
            let url = URL(string: "http://127.0.0.1:\(port)/health")!
            let (_, response) = try await URLSession.shared.data(from: url)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            print("[Osaurus] Health check failed: \(error)")
            return false
        }
    }

    /// Saves the current configuration to disk
    func saveConfiguration() {
        ServerConfigurationStore.save(configuration)
    }

    /// Saves `updated` and restarts a running server when a value the socket
    /// or its middleware captured at start changed: port, network exposure,
    /// allowed origins, or the request body limit. Returns whether it restarted.
    @discardableResult
    func applyConfiguration(_ updated: ServerConfiguration) async -> Bool {
        let previous = configuration
        guard updated != previous else { return false }
        configuration = updated
        saveConfiguration()
        guard isRunning, Self.requiresRestart(from: previous, to: updated) else { return false }
        await restartServer()
        return true
    }

    nonisolated static func requiresRestart(
        from previous: ServerConfiguration,
        to next: ServerConfiguration
    ) -> Bool {
        previous.port != next.port
            || previous.exposeToNetwork != next.exposeToNetwork
            || previous.allowedOrigins != next.allowedOrigins
            || previous.maxRequestBodyBytes != next.maxRequestBodyBytes
    }

    // MARK: - Private Helpers

    /// Handles server startup errors
    private func handleServerError(_ error: Error) {
        print("[Osaurus] Failed to start server: \(error)")
        isRunning = false
        let desc = error.localizedDescription.lowercased()
        if Self.isAddressInUse(error) {
            lastErrorMessage =
                "Port \(configuration.port) is already in use. Choose a different port in Settings."
        } else if desc.contains("permission denied") || desc.contains("eacces") {
            lastErrorMessage = "Permission denied for port \(configuration.port). Use a port above 1024."
        } else {
            lastErrorMessage = error.localizedDescription
        }
        serverHealth = .error(lastErrorMessage ?? error.localizedDescription)
    }

    /// Binds tried, a second apart, while the port is in use.
    private static let bindAttempts = 6

    private static func isAddressInUse(_ error: Error) -> Bool {
        let desc = "\(error) \(error.localizedDescription)".lowercased()
        return desc.contains("address already in use") || desc.contains("eaddrinuse") || desc.contains("errno: 48")
    }

    private func stopServerIfNeeded() async throws {
        if serverActor != nil {
            await stopServer()
        }
    }

    private func getLocalIPAddress() -> String {
        LocalNetworkAddress.primaryIPv4()
    }
}
