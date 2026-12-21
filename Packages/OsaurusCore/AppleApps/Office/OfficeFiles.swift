//
//  OfficeFiles.swift
//  osaurus
//
//  Where the `AppleApp.office` tools read and write. Every file they make
//  lands in one folder, `~/Documents/ORBITA` (override with
//  `ORBITA_DOCUMENTS_DIR`, used by tests), and an existing file is never
//  overwritten: a clash gets ` (2)`, ` (3)`, … Inputs (a PDF to edit, an
//  email attachment) may be a path relative to that folder or an absolute /
//  `~/` path inside the user's home, never inside a hidden folder
//  (`~/.ssh`, `~/.orbita`, …).
//

import Foundation

enum OfficeFiles {
    static let outputFolderName = "ORBITA"

    /// Test-only root, scoped to the current task. Tests use this instead of
    /// setting `ORBITA_DOCUMENTS_DIR`: the environment is process-wide, so a
    /// suite changing it raced with suites that render tool descriptions
    /// (which name this folder) and broke their byte-stability checks.
    @TaskLocal static var rootOverride: URL?

    /// The folder every office tool writes into.
    static var outputRoot: URL {
        if let rootOverride { return rootOverride }
        if let override = ProcessInfo.processInfo.environment["ORBITA_DOCUMENTS_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        }
        return homeDirectory
            .appendingPathComponent("Documents", isDirectory: true)
            .appendingPathComponent(outputFolderName, isDirectory: true)
    }

    static var homeDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
    }

    /// Shown to the model in every tool description.
    static var outputRootDisplay: String {
        let path = outputRoot.path
        let home = homeDirectory.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    // MARK: - Output

    /// A fresh file URL for `name` inside `outputRoot`. `name` may carry
    /// subfolders (`Fatture/2026/gennaio`) but no `..`, no hidden component
    /// and no absolute path. The extension is forced to `ext`.
    static func outputURL(name rawName: String, ext: String, root: URL = outputRoot) throws -> URL {
        var name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.lowercased().hasSuffix("." + ext.lowercased()) { name = String(name.dropLast(ext.count + 1)) }
        let components = name.split(separator: "/", omittingEmptySubsequences: true).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard !name.isEmpty, !components.isEmpty, !name.hasPrefix("/"), !name.hasPrefix("~") else {
            throw AppleToolError.invalidArgs(
                "`file_name` must be a plain file name such as \"Relazione 2026\" (it is saved in \(outputRootDisplay)).",
                field: "file_name", expected: "a file name without folders outside \(outputRootDisplay)"
            )
        }
        for component in components {
            guard !component.isEmpty, component != "..", component != ".", !component.hasPrefix("."),
                !component.contains(":")
            else {
                throw AppleToolError.invalidArgs(
                    "`file_name` may not contain `..`, `:` or hidden folders. Got `\(rawName)`.",
                    field: "file_name", expected: "a file name such as \"Relazione 2026\""
                )
            }
        }
        var folder = root
        for component in components.dropLast() { folder.appendPathComponent(component, isDirectory: true) }
        let base = components.last!
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var candidate = folder.appendingPathComponent(base).appendingPathExtension(ext)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) (\(counter))").appendingPathExtension(ext)
            counter += 1
        }
        return candidate
    }

    /// Default output name for an edit of `input`: `<input> - <suffix>`.
    static func derivedName(from input: URL, suffix: String) -> String {
        "\(input.deletingPathExtension().lastPathComponent) - \(suffix)"
    }

    // MARK: - Input

    /// Resolve a file the model names (a PDF to edit, an attachment).
    static func inputURL(
        _ raw: String, field: String, allowedExtensions: Set<String>? = nil, root: URL = outputRoot,
        home: URL = homeDirectory
    ) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AppleToolError.invalidArgs("`\(field)` must not be empty.", field: field, expected: "a file path")
        }
        let url: URL
        if trimmed.hasPrefix("/") {
            url = URL(fileURLWithPath: trimmed)
        } else if trimmed.hasPrefix("~/") {
            url = home.appendingPathComponent(String(trimmed.dropFirst(2)))
        } else {
            url = root.appendingPathComponent(trimmed)
        }
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        let homePath = home.resolvingSymlinksInPath().path
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        let path = resolved.path
        let inHome = path.hasPrefix(homePath + "/")
        let inRoot = path.hasPrefix(rootPath + "/")
        guard inHome || inRoot else {
            throw AppleToolError.invalidArgs(
                "`\(field)` must be a file in your home folder (or a name inside \(outputRootDisplay)). Got `\(raw)`.",
                field: field, expected: "a path such as \"~/Downloads/modulo.pdf\""
            )
        }
        let base = inRoot ? rootPath : homePath
        let relative = path.dropFirst(base.count + 1).split(separator: "/")
        guard !relative.contains(where: { $0.hasPrefix(".") }) else {
            throw AppleToolError.invalidArgs(
                "`\(field)` points inside a hidden folder, which the office tools never read. Got `\(raw)`.",
                field: field, expected: "a file outside hidden folders"
            )
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw AppleToolError.notFound(
                "No file at `\(raw)`. Files made by these tools are in \(outputRootDisplay); pass that name or a full path."
            )
        }
        if let allowedExtensions, !allowedExtensions.contains(resolved.pathExtension.lowercased()) {
            throw AppleToolError.invalidArgs(
                "`\(field)` must be a \(allowedExtensions.sorted().map { ".\($0)" }.joined(separator: " / ")) file. Got `\(raw)`.",
                field: field, expected: allowedExtensions.sorted().map { ".\($0)" }.joined(separator: " / ")
            )
        }
        return resolved
    }

    /// Payload fields describing a written file.
    static func describe(_ url: URL) -> [String: Any] {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        let home = homeDirectory.path
        let display = url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path
        return ["path": url.path, "display_path": display, "file_name": url.lastPathComponent, "bytes": size]
    }
}
