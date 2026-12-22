//
//  TemplateImportRouter.swift
//  osaurus
//
//  Brings a template file from outside the app to the import sheet that
//  owns its kind: a workflow to Workflows, an agent to Agents. Entry points
//  are a file opened from Finder (double-click, Open With, a drop on the
//  Dock icon) and a file dropped on the wrong tab's import sheet. Nothing
//  is imported here; the review sheet always shows first.
//

import AppKit
import Foundation

public struct PendingTemplateImport: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let text: String
    public let kind: TemplateKind
    public init(
        text: String, kind: TemplateKind
    ) {
        self.id = UUID()
        self.text = text
        self.kind = kind
    }
}

public enum TemplateImportRouter {
    /// The kind a file's import sheet should open under. Text that does not
    /// parse opens under Workflows, where the sheet shows why.
    static func kind(of text: String) -> TemplateKind {
        (try? Template.parse(text))?.kind ?? .workflow
    }

    static func isTemplateFile(_ url: URL) -> Bool {
        url.isFileURL && url.pathExtension.lowercased() == TemplateFileExport.fileExtension
    }

    /// Opens the import sheet for `text` on the tab that owns its kind.
    @MainActor
    public static func present(text: String) {
        let kind = kind(of: text)
        let state = ManagementStateManager.shared
        AppDelegate.shared?.showManagementWindow(initialTab: kind == .agent ? .agents : .workflows)
        state.pendingTemplateImport = PendingTemplateImport(text: text, kind: kind)
    }

    @MainActor
    public static func open(fileURL url: URL) {
        do {
            present(text: try TemplateFileExport.readFile(url))
        } catch {
            ToastManager.shared.error(
                L("Import"), message: L("Could not read \(url.lastPathComponent): \(error.localizedDescription)"))
        }
    }
}
