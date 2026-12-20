//
//  OfficeReadEditTools.swift
//  osaurus
//
//  ORBITA's "Documenti ed email" group can read and change existing
//  Word, PowerPoint, Excel and PDF files without a working folder:
//
//  - `document_read` returns the text (PDF page ranges, OCR for scans) or,
//    with `mode: "structure"`, the numbered paragraphs, tables, slides,
//    shapes, cells, pages and form fields that `document_edit` addresses.
//    It runs the same reader as `file_read` (`FileReadTool.readResolved`).
//  - `document_edit` applies `DocumentEditService` operations (the engine
//    behind `file_edit`) to a COPY saved in `~/Documents/ORBITA`. The
//    input file is never written: the copy is edited, re-opened with the
//    app's own parsers, and discarded if anything fails.
//
//  Inputs follow `OfficeFiles.inputURL` (a name inside the ORBITA folder
//  or a path in the home, never a hidden folder).
//

import Foundation

enum OfficeReadEditTools {
    /// Formats the two tools accept.
    static let extensions: Set<String> = ["docx", "pptx", "xlsx", "pdf"]

    static func makeTools() -> [OsaurusTool] {
        [DocumentReadTool(), DocumentEditTool()]
    }

    static var inputSchema: JSONValue {
        AppleSchema.string(
            "The document: a file name inside \(OfficeFiles.outputRootDisplay) (as returned by another office tool) or a full path in the user's home such as \"~/Downloads/contratto.docx\". Accepts .docx, .pptx, .xlsx and .pdf."
        )
    }

    /// Longest diff returned to the model; the full change list is in `changes`.
    static let diffCharacterLimit = 4_000

    /// Messages from the shared engines name `file_read` / `file_edit`;
    /// rename them so the model calls the tools it actually has.
    static func retarget(_ text: String) -> String {
        text.replacingOccurrences(of: "`file_edit`", with: "`document_edit`")
            .replacingOccurrences(of: "`file_read`", with: "`document_read`")
            .replacingOccurrences(of: "file_edit operations", with: "document_edit operations")
    }

    // MARK: Output schemas

    private typealias S = ToolOutputSchema

    static let outputSchemas: [String: JSONValue] = [
        "document_read": S.object([
            "path": S.string("The document read, with `~` for the home folder."),
            "format": S.string("`docx`, `pptx`, `xlsx` or `pdf`."),
            "text": S.string("The document's text as `<line>|<content>` lines (content mode)."),
            "source": S.string("`extracted_text`, or `ocr_text` for a scanned PDF (content mode)."),
            "total_lines": S.integer("Lines in the whole text (content mode)."),
            "truncated": S.boolean("True when more text follows; continue with `next_start_line`."),
            "next_start_line": S.integer("`start_line` that continues a cut read."),
            "pages": S.value("Page count (content mode) or the pages of a PDF (structure mode)."),
            "note": S.string("How to read the text (pages, OCR)."),
            "operations": S.array(S.string("An operation name."), "Edits `document_edit` accepts for this format (structure mode)."),
            "paragraphs": S.array(S.anyObject("A paragraph: index, text, style."), "Numbered paragraphs of a .docx (structure mode)."),
            "tables": S.array(S.anyObject("A table: index, rows, columns, first_row."), "Tables of a .docx (structure mode)."),
            "slides": S.value("Slide count (content mode) or the slides and their shapes (structure mode)."),
            "sheets": S.array(S.anyObject("A sheet: number, name, used_range, cells."), "Sheets of a .xlsx (structure mode)."),
            "form_fields": S.array(S.anyObject("A form field: name, type, page, value, options."), "Fillable fields of a PDF (structure mode)."),
        ]),
        "document_edit": S.object([
            "path": S.string("Absolute path of the edited copy."),
            "display_path": S.string("The same path with `~` for the home folder; show this to the user."),
            "file_name": S.string("File name with extension."),
            "bytes": S.integer("File size in bytes."),
            "source": S.string("The input document (unchanged)."),
            "format": S.string("`docx`, `pptx`, `xlsx` or `pdf`."),
            "changes": S.array(S.string("What one operation changed."), "Summary of the edit."),
            "diff": S.string("Text diff of the document before and after (may be cut)."),
            "diff_truncated": S.boolean("True when `diff` was cut."),
        ]),
    ]
}

// MARK: - document_read

final class DocumentReadTool: OfficeDocumentTool, @unchecked Sendable {
    init() {
        super.init(
            name: "document_read",
            description:
                "Read an existing Word, PowerPoint, Excel or PDF file anywhere in the user's home, no working folder needed. Default: the full text as numbered lines (PDF scans are OCR'd; `pages` picks a PDF page range). `mode: \"structure\"` lists the numbered paragraphs, tables, slides and shapes, sheets and cells, or pages and form fields that `document_edit` operations use: call it before editing.",
            parameters: AppleSchema.object(
                [
                    "file": OfficeReadEditTools.inputSchema,
                    "mode": AppleSchema.string(
                        "`content` (default) for the text, `structure` for the numbered outline used by `document_edit`.",
                        enum: ["content", "structure"]),
                    "pages": AppleSchema.string(
                        "PDF only: one page or a range, e.g. \"3\" or \"3-5\". Omit for the whole document."),
                    "start_line": AppleSchema.integer(
                        "Optional first line to return (1-based), to continue a long document."),
                    "end_line": AppleSchema.integer("Optional last line to return."),
                ],
                required: ["file"]
            ),
            isWrite: false
        )
    }

    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        let raw = try AppleArgs.requiredString(args, "file", expected: "a .docx, .pptx, .xlsx or .pdf file")
        let url = try OfficeFiles.inputURL(raw, field: "file", allowedExtensions: OfficeReadEditTools.extensions)
        let folder = url.deletingLastPathComponent()
        var readArgs: [String: Any] = [:]
        for key in ["mode", "pages", "start_line", "end_line"] {
            if let value = args[key], !(value is NSNull) { readArgs[key] = value }
        }
        let envelope = try await FileReadTool(rootPath: folder).readResolved(
            fileURL: url,
            relativePath: OfficeFiles.describe(url)["display_path"] as? String ?? url.path,
            isDirectory: false,
            rootPath: folder,
            args: readArgs
        )
        return try Self.payload(fromEnvelope: OfficeReadEditTools.retarget(envelope), field: "file")
    }

    /// Unwraps a `file_read` envelope into this tool's payload, or throws
    /// its failure as an `AppleToolError` with the same kind and field.
    static func payload(fromEnvelope envelope: String, field: String) throws -> AppleToolPayload {
        guard let dict = try? JSONSerialization.jsonObject(with: Data(envelope.utf8)) as? [String: Any] else {
            throw AppleToolError.execution("The document reader returned an unreadable result.")
        }
        if dict["ok"] as? Bool == true {
            return AppleToolPayload(dict["result"], warnings: dict["warnings"] as? [String])
        }
        let message = (dict["message"] as? String) ?? "The document couldn't be read."
        switch dict["kind"] as? String {
        case ToolEnvelope.Kind.invalidArgs.rawValue:
            let badField = (dict["field"] as? String).map { $0 == "path" ? field : $0 }
            throw AppleToolError.invalidArgs(message, field: badField, expected: dict["expected"] as? String)
        case ToolEnvelope.Kind.notFound.rawValue:
            throw AppleToolError.notFound(message)
        default:
            throw AppleToolError.execution(message)
        }
    }
}

// MARK: - document_edit

final class DocumentEditTool: OfficeDocumentTool, @unchecked Sendable {
    init() {
        super.init(
            name: "document_edit",
            description:
                "Change an existing Word, PowerPoint, Excel or PDF file. The original is never modified: the result is a new copy in \(OfficeFiles.outputRootDisplay), checked before saving, and nothing is saved if any operation fails. Call `document_read` with `mode: \"structure\"` first to get paragraph, table, slide, sheet and page numbers. Returns the copy's path and a diff; tell the user the `display_path`.",
            parameters: AppleSchema.object(
                [
                    "file": OfficeReadEditTools.inputSchema,
                    "operations": .object([
                        "type": .string("array"),
                        "description": .string(
                            "Edits applied in order, all or nothing (max \(DocumentEditService.maxOperations)). Each is {\"op\": name, …keys}; numbers are 1-based. "
                                + ".docx: replace_text {old_string, new_string, replace_all?}, insert_paragraph {text, after|before, style?}, delete_paragraph {index}, set_table_cell {table, row, column, text}, append_markdown {markdown}. "
                                + ".pptx: replace_text {old_string, new_string, replace_all?, slide?}, set_slide_text {slide, shape: title|subtitle|body|number, text}, duplicate_slide {slide}, delete_slide {slide}, reorder_slides {order}. "
                                + ".xlsx: set_cells {sheet?, cells: {\"B3\": 42, \"C3\": \"=SUM(B1:B2)\"}}, insert_rows / delete_rows {sheet?, at, count?}, add_sheet {name}, rename_sheet {sheet, name}, delete_sheet {sheet}. "
                                + ".pdf: delete_pages {pages}, reorder_pages {order}, rotate_pages {pages?, degrees}, merge {files}, fill_form {fields}, add_text {page, text, x?, y?}, add_note {page, text}, highlight {text, page?}. "
                                + "Example: [{\"op\": \"replace_text\", \"old_string\": \"2025\", \"new_string\": \"2026\", \"replace_all\": true}]."
                        ),
                        // Free-form on purpose: see `DocumentEditService.operationItemSchema`.
                        "items": DocumentEditService.operationItemSchema,
                    ]),
                    "file_name": OfficeToolFactory.outputNameSchema,
                ],
                required: ["file", "operations"]
            ),
            isWrite: true
        )
    }

    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        let raw = try AppleArgs.requiredString(args, "file", expected: "a .docx, .pptx, .xlsx or .pdf file")
        let input = try OfficeFiles.inputURL(raw, field: "file", allowedExtensions: OfficeReadEditTools.extensions)
        let operations = try Self.operations(args["operations"])
        let ext = input.pathExtension.lowercased()

        let name = try AppleArgs.string(args, "file_name") ?? OfficeFiles.derivedName(from: input, suffix: "modificato")
        let output = try OfficeFiles.outputURL(name: name, ext: ext)
        do {
            try FileManager.default.copyItem(at: input, to: output)
        } catch {
            throw AppleToolError.execution("Couldn't copy `\(raw)` to \(output.lastPathComponent): \(error.localizedDescription)")
        }

        let display = OfficeFiles.describe(output)["display_path"] as? String ?? output.lastPathComponent
        let prepared: DocumentEditService.PreparedEdit
        do {
            prepared = try await DocumentEditService.prepare(
                fileURL: output,
                displayPath: display,
                operations: operations,
                resolvePath: { path in
                    try OfficeFiles.inputURL(path, field: "operations", allowedExtensions: ["pdf"])
                }
            )
            try prepared.commit()
        } catch {
            try? FileManager.default.removeItem(at: output)
            if let error = error as? AppleToolError { throw error }
            if let error = error as? DocumentEditError {
                throw AppleToolError.invalidArgs(
                    OfficeReadEditTools.retarget(error.message) + " Nothing was saved and `\(raw)` is unchanged.",
                    field: "operations")
            }
            throw AppleToolError.execution(
                "The edit failed (\(error.localizedDescription)). Nothing was saved and `\(raw)` is unchanged.")
        }

        var payload = OfficeFiles.describe(output)
        payload["source"] = input.path
        payload["format"] = ext
        payload["changes"] = prepared.summaries
        if let diff = prepared.diffText, !diff.isEmpty {
            let cut = diff.count > OfficeReadEditTools.diffCharacterLimit
            payload["diff"] = cut ? String(diff.prefix(OfficeReadEditTools.diffCharacterLimit)) : diff
            payload["diff_truncated"] = cut || prepared.diffTruncated
        }
        return AppleToolPayload(payload, warnings: prepared.warnings.map(OfficeReadEditTools.retarget))
    }

    /// `operations` as a list of objects. Weak callers sometimes send the
    /// array as a JSON string, or a single object: both are accepted.
    static func operations(_ raw: Any?) throws -> [[String: Any]] {
        var value = raw
        if let text = value as? String,
            let data = text.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
            let decoded = try? JSONSerialization.jsonObject(with: data)
        {
            value = decoded
        }
        if let single = value as? [String: Any] {
            if let nested = single["operations"] { return try operations(nested) }
            value = [single]
        }
        guard let list = value as? [Any], !list.isEmpty else {
            throw AppleToolError.invalidArgs(
                "`operations` must be a non-empty array of edits.", field: "operations",
                expected: "[{\"op\": \"replace_text\", \"old_string\": \"vecchio\", \"new_string\": \"nuovo\"}]")
        }
        return try list.enumerated().map { index, item in
            guard let op = item as? [String: Any] else {
                throw AppleToolError.invalidArgs(
                    "`operations[\(index)]` must be an object like {\"op\": \"replace_text\", …}.", field: "operations")
            }
            return op
        }
    }
}
