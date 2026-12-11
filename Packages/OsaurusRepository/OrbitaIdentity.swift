//
//  OrbitaIdentity.swift
//  OsaurusRepository
//
//  ORBITA's own identity, kept apart from an Osaurus installed on the same
//  Mac: bundle id, data folders, URL scheme, default server port and the
//  app/CLI control notifications. Osaurus's values are never read, so ORBITA
//  neither sees nor migrates Osaurus's data.
//

import Foundation

public enum OrbitaIdentity {
    /// The app's bundle identifier (`App/osaurus.xcodeproj`).
    public static let bundleIdentifier = "it.orbita.app"
    /// Data root under the home folder: `~/.orbita`.
    public static let dataFolderName = ".orbita"
    /// Folder of the non-Default Instances: `~/.orbita-instances`.
    public static let instancesFolderName = ".orbita-instances"
    /// Deep-link scheme registered in Info.plist.
    public static let urlScheme = "orbita"
    /// Default local server port (Osaurus uses 1338).
    public static let defaultPort = 1338
    /// Prefix of the distributed notifications the CLI sends the app.
    public static let controlNotificationPrefix = "it.orbita.control"
    /// Shared UserDefaults suite the CLI and app read.
    public static let sharedDefaultsSuite = "group.it.orbita.shared"

    /// The home-folder data root, `~/.orbita`.
    public static func defaultDataRoot(fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser.appendingPathComponent(dataFolderName, isDirectory: true)
    }

    /// True for ORBITA's own scheme. Links in Osaurus's `osaurus://` scheme
    /// are still understood when pasted in, but the system only routes
    /// `orbita://` to this app.
    public static func isAppScheme(_ scheme: String?) -> Bool {
        guard let scheme = scheme?.lowercased() else { return false }
        return scheme == urlScheme || scheme == "osaurus"
    }
}
