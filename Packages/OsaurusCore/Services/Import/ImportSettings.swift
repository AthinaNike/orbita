//
//  ImportSettings.swift
//  osaurus
//
//  Where `PendingImportProcessor` reads and writes the settings a bundle
//  may change (`BundleSetting.all`), through the same stores the Settings
//  controls use.
//

import Foundation
import OsaurusRepository

@MainActor
protocol ImportSettingsAccess: AnyObject {
    func value(of setting: BundleSetting) -> BundleSettingValue
    func set(_ value: BundleSettingValue, for setting: BundleSetting)
    func hasAccessKeys() -> Bool
    /// Runs the parts of `set` that restart the server. Called once the
    /// import has answered, so a live `/admin/import/apply` is not cut off
    /// by its own restart.
    func applyDeferredChanges() async
}

@MainActor
final class LiveImportSettings: ImportSettingsAccess {
    static let shared = LiveImportSettings()

    /// Origins saved to disk but not yet handed to the server.
    private var pendingOrigins: [String]?

    private var allowedOrigins: [String] {
        pendingOrigins ?? ServerController.appShellSettingsForConfigureTool().allowedOrigins
    }

    func value(of setting: BundleSetting) -> BundleSettingValue {
        switch setting.id {
        case .requireLocalAccessKey:
            return .bool(LocalAPIKeyPolicy.isEnabled())
        case .allowedOrigins:
            return .strings(allowedOrigins)
        }
    }

    func set(_ value: BundleSettingValue, for setting: BundleSetting) {
        switch (setting.id, value) {
        case (.requireLocalAccessKey, .bool(let enabled)):
            LocalAPIKeyPolicy.setEnabled(enabled)
        case (.allowedOrigins, .strings(let origins)):
            var configuration = ServerConfigurationStore.load() ?? .default
            configuration.allowedOrigins = origins
            ServerConfigurationStore.save(configuration)
            pendingOrigins = origins
        default:
            assertionFailure("\(setting.key) does not take \(value)")
        }
    }

    func hasAccessKeys() -> Bool {
        !APIKeyManager.shared.listKeys().isEmpty
    }

    func applyDeferredChanges() async {
        guard let origins = pendingOrigins else { return }
        pendingOrigins = nil
        await ServerController.applyServerSettings { $0.allowedOrigins = origins }
    }
}
