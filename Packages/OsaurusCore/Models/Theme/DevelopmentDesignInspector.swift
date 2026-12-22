import AppKit
import Foundation
import SwiftUI

/// Stable no-op facade in normal builds. The implementation and its resources
/// exist only when the package is explicitly built for design inspection.
public enum DevelopmentDesignInspector {
    public static var isAvailable: Bool {
        false
    }
    /// Called before AppDelegate or any app singleton is initialized.
    public static func prepareProcess() {
    }
    @MainActor public static func show() {
    }
}
