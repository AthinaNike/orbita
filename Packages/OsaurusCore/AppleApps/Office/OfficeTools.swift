//
//  OfficeTools.swift
//  osaurus
//
//  ORBITA's "Documenti ed email" tools (per-agent opt-in via
//  `AppleApp.office`): create Word / PowerPoint / PDF files, edit PDFs
//  (info, merge, split, rotate, fill forms, add text, watermark) and write
//  an email with attachments through Mail.
//
//  Everything runs on this Mac with the frameworks already in the app
//  (the `file_write` document emitters, PDFKit, AppleScript for Mail): no
//  Python, no network, no credentials. New files go to
//  `OfficeFiles.outputRoot` (`~/Documents/ORBITA`) and an input file is
//  never overwritten: every edit writes a new PDF next to the others.
//
//  `email_compose` opens a draft in Mail by default. `send: true` always
//  shows the approval card with the full draft (recipients, subject, body,
//  attachments), every call; "Allow for this conversation" never covers it.
//

import Foundation
import PDFKit

enum OfficeToolFactory {
    static func makeTools(mail: MailServicing = AppleScriptMailService()) -> [OsaurusTool] {
        [
            WordCreateTool(),
            PowerPointCreateTool(),
            PDFCreateTool(),
            PDFInfoTool(),
            PDFMergeTool(),
            PDFSplitTool(),
            PDFRotateTool(),
            PDFFillFormTool(),
            PDFAddTextTool(),
            PDFWatermarkTool(),
            EmailComposeTool(service: mail),
        ] + OfficeReadEditTools.makeTools()
    }

    static var fileNameSchema: JSONValue {
        AppleSchema.string(
            "Name of the new file, without folder (e.g. \"Relazione marzo 2026\"). It is saved in \(OfficeFiles.outputRootDisplay); an existing file is never overwritten."
        )
    }

    static var outputNameSchema: JSONValue {
        AppleSchema.string(
            "Name for the edited copy (optional). Defaults to the input name plus a suffix, saved in \(OfficeFiles.outputRootDisplay). The input file is never changed."
        )
    }

    static var pdfInputSchema: JSONValue {
        AppleSchema.string(
            "The PDF to read: a file name inside \(OfficeFiles.outputRootDisplay) (as returned by another office tool) or a full path in the user's home such as \"~/Downloads/modulo.pdf\"."
        )
    }
}

// MARK: - Shared helpers

/// Base for the document tools: no macOS permission needed.
class OfficeDocumentTool: AppleToolBase, @unchecked Sendable {
    init(name: String, description: String, parameters: JSONValue?, isWrite: Bool) {
        super.init(
            app: .office, name: name, description: description, parameters: parameters, isWrite: isWrite,
            requirements: []
        )
    }

    /// These tools only ever add new files to `OfficeFiles.outputRoot`
    /// (never overwrite, move or delete), so they run without a card.
    /// The user can still set any of them to Ask or Deny under Tools.
    override var defaultPermissionPolicy: ToolPermissionPolicy { .auto }

    /// Writes `content` through the same emitters `file_write` uses.
    func writeDocument(target: FileWriteDocumentRouting.Target, content: String, fileName: String) async throws
        -> [String: Any]
    {
        let url = try OfficeFiles.outputURL(name: fileName, ext: target.rawValue)
        let plan: FileWriteDocumentRouting.Plan
        do {
            plan = try FileWriteDocumentRouting.plan(target: target, content: content, filename: url.lastPathComponent)
        } catch let error as FileWriteDocumentRouting.RoutingError {
            throw AppleToolError.invalidArgs(
                error.localizedDescription, field: "content", expected: target.contentHint)
        }
        let written: FileWriteDocumentRouting.Written
        do {
            written = try await FileWriteDocumentRouting.write(plan, to: url)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw AppleToolError.execution("Couldn't write \(url.lastPathComponent): \(error.localizedDescription)")
        }
        var payload = OfficeFiles.describe(url)
        payload["format"] = target.rawValue
        for (key, value) in plan.summary where key != "input" { payload[key] = value }
        for (key, value) in written.extra { payload[key] = value }
        return payload
    }

    func openPDF(_ args: [String: Any], key: String = "file") throws -> (URL, PDFDocument) {
        let raw = try AppleArgs.requiredString(args, key, expected: "a PDF file")
        let url = try OfficeFiles.inputURL(raw, field: key, allowedExtensions: ["pdf"])
        guard let document = PDFDocument(url: url) else {
            throw AppleToolError.invalidArgs("`\(raw)` isn't a readable PDF; it may be damaged.", field: key)
        }
        guard !document.isLocked else {
            throw AppleToolError.invalidArgs("`\(raw)` is password-protected; it can't be edited here.", field: key)
        }
        return (url, document)
    }

    /// Runs one `PDFEditor` operation (the engine behind `file_edit` for
    /// PDFs) on `input` and saves the result as a new file.
    func editPDF(
        _ args: [String: Any], operation: [String: Any], suffix: String
    ) throws -> AppleToolPayload {
        let raw = try AppleArgs.requiredString(args, "file", expected: "a PDF file")
        let input = try OfficeFiles.inputURL(raw, field: "file", allowedExtensions: ["pdf"])
        let data: Data
        do { data = try Data(contentsOf: input) } catch {
            throw AppleToolError.execution("Couldn't read `\(raw)`: \(error.localizedDescription)")
        }
        let editor: PDFEditor
        do {
            editor = try PDFEditor(data: data) { path in
                try OfficeFiles.inputURL(path, field: "files", allowedExtensions: ["pdf"])
            }
            try editor.apply(DocumentOperation(index: 0, raw: operation))
        } catch let error as DocumentEditError {
            throw AppleToolError.invalidArgs(Self.plain(error.message))
        }
        let output = try saveOutput(args, input: input, suffix: suffix) { url in
            try editor.data().write(to: url, options: .atomic)
        }
        var payload = OfficeFiles.describe(output)
        payload["source"] = input.path
        payload["pages"] = editor.pageCount
        payload["changes"] = editor.summaries
        return AppleToolPayload(payload, warnings: editor.warnings.filter { !$0.contains("re-saved as a whole") })
    }

    /// Resolves the output name (`file_name` or a derived one) and writes.
    func saveOutput(_ args: [String: Any], input: URL, suffix: String, write: (URL) throws -> Void) throws -> URL {
        let name = try AppleArgs.string(args, "file_name") ?? OfficeFiles.derivedName(from: input, suffix: suffix)
        let url = try OfficeFiles.outputURL(name: name, ext: "pdf")
        do { try write(url) } catch let error as AppleToolError {
            throw error
        } catch let error as DocumentEditError {
            throw AppleToolError.execution(error.message)
        } catch {
            throw AppleToolError.execution("Couldn't save \(url.lastPathComponent): \(error.localizedDescription)")
        }
        return url
    }

    /// `PDFEditor` messages name `file_edit`'s `operations[0]`; drop that
    /// prefix so they read as this tool's own.
    static func plain(_ message: String) -> String {
        guard message.hasPrefix("`operations[0]`"), let close = message.range(of: "): ") else { return message }
        return String(message[close.upperBound...])
    }

    /// 1-based page list → 0-based indices, checked against `count`.
    static func pageIndices(_ pages: [Int]?, count: Int, field: String = "pages") throws -> [Int]? {
        guard let pages, !pages.isEmpty else { return nil }
        for page in pages where page < 1 || page > count {
            throw AppleToolError.invalidArgs(
                "Page \(page) doesn't exist (the PDF has \(count) page\(count == 1 ? "" : "s")).", field: field,
                expected: "page numbers from 1 to \(count)")
        }
        return Array(Set(pages)).sorted().map { $0 - 1 }
    }

    static func intArray(_ args: [String: Any], _ key: String) throws -> [Int]? {
        guard let raw = args[key], !(raw is NSNull) else { return nil }
        if let single = DocumentOperation.coerceInt(raw) { return [single] }
        guard let list = raw as? [Any] else {
            throw AppleToolError.invalidArgs("`\(key)` must be an array of page numbers.", field: key)
        }
        return try list.map {
            guard let n = DocumentOperation.coerceInt($0) else {
                throw AppleToolError.invalidArgs("`\(key)` must contain only whole page numbers.", field: key)
            }
            return n
        }
    }
}

// MARK: - Create

final class WordCreateTool: OfficeDocumentTool, @unchecked Sendable {
    init() {
        super.init(
            name: "word_create",
            description:
                "Create a Word document (.docx) from Markdown: # headings, paragraphs, **bold**, *italic*, lists, tables, quotes. Returns the saved path; tell the user where it is.",
            parameters: AppleSchema.object(
                [
                    "file_name": OfficeToolFactory.fileNameSchema,
                    "content": AppleSchema.string("The whole document in Markdown (or HTML)."),
                ],
                required: ["file_name", "content"]
            ),
            isWrite: true
        )
    }

    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        let name = try AppleArgs.requiredString(args, "file_name", expected: "a file name")
        let content = try AppleArgs.requiredString(args, "content", expected: "Markdown text")
        return AppleToolPayload(try await writeDocument(target: .docx, content: content, fileName: name))
    }
}

final class PowerPointCreateTool: OfficeDocumentTool, @unchecked Sendable {
    init() {
        super.init(
            name: "powerpoint_create",
            description:
                "Create a PowerPoint presentation (.pptx). Pass `slides` (title + bullet points each), or `content` in Markdown where every # / ## heading starts a new slide and the lines below are its bullets.",
            parameters: AppleSchema.object(
                [
                    "file_name": OfficeToolFactory.fileNameSchema,
                    "slides": .object([
                        "type": .string("array"),
                        "description": .string("The slides in order. Use this or `content`."),
                        "items": AppleSchema.nested(
                            "One slide.",
                            [
                                "title": AppleSchema.string("Slide title."),
                                "bullets": AppleSchema.stringArray(
                                    "Bullet points; start one with two spaces for a sub-point."),
                            ],
                            required: ["title"]
                        ),
                    ]),
                    "content": AppleSchema.string("Markdown alternative to `slides`: each # or ## heading starts a slide."),
                ],
                required: ["file_name"]
            ),
            isWrite: true
        )
    }

    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        let name = try AppleArgs.requiredString(args, "file_name", expected: "a file name")
        var markdown = try AppleArgs.string(args, "content") ?? ""
        if let slides = args["slides"] as? [Any], !slides.isEmpty {
            markdown = try Self.markdown(fromSlides: slides)
        }
        guard !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AppleToolError.invalidArgs(
                "Pass `slides` (each with a `title` and `bullets`) or Markdown `content`.", field: "slides",
                expected: "[{\"title\": \"Introduzione\", \"bullets\": [\"Punto 1\", \"Punto 2\"]}]")
        }
        return AppleToolPayload(try await writeDocument(target: .pptx, content: markdown, fileName: name))
    }

    static func markdown(fromSlides slides: [Any]) throws -> String {
        var out: [String] = []
        for (index, raw) in slides.enumerated() {
            guard let slide = raw as? [String: Any] else {
                throw AppleToolError.invalidArgs(
                    "`slides[\(index)]` must be an object with `title` and `bullets`.", field: "slides")
            }
            let title = ((slide["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            out.append("## " + (title.isEmpty ? "Slide \(index + 1)" : title))
            let bullets = (slide["bullets"] as? [Any])?.compactMap { $0 as? String } ?? []
            for bullet in bullets {
                let indent = bullet.prefix { $0 == " " }.count >= 2 ? "  " : ""
                let text = bullet.trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { continue }
                out.append("\(indent)- \(text)")
            }
            out.append("")
        }
        return out.joined(separator: "\n")
    }
}

final class PDFCreateTool: OfficeDocumentTool, @unchecked Sendable {
    init() {
        super.init(
            name: "pdf_create",
            description:
                "Create a new PDF from Markdown (headings, paragraphs, lists, tables). To change an existing PDF use the other pdf_* tools.",
            parameters: AppleSchema.object(
                [
                    "file_name": OfficeToolFactory.fileNameSchema,
                    "content": AppleSchema.string("The whole document in Markdown (or HTML)."),
                ],
                required: ["file_name", "content"]
            ),
            isWrite: true
        )
    }

    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        let name = try AppleArgs.requiredString(args, "file_name", expected: "a file name")
        let content = try AppleArgs.requiredString(args, "content", expected: "Markdown text")
        return AppleToolPayload(try await writeDocument(target: .pdf, content: content, fileName: name))
    }
}

// MARK: - Read

final class PDFInfoTool: OfficeDocumentTool, @unchecked Sendable {
    init() {
        super.init(
            name: "pdf_info",
            description:
                "Look inside a PDF before editing it: page count, page sizes, the start of its text, and every fillable form field (name, type, page, current value, options). Use the field names with pdf_fill_form.",
            parameters: AppleSchema.object(["file": OfficeToolFactory.pdfInputSchema], required: ["file"]),
            isWrite: false
        )
    }

    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        let (url, document) = try openPDF(args)
        let data = (try? Data(contentsOf: url)) ?? Data()
        let fields = (try? PDFEditor(data: data) { _ in url }.formFields()) ?? []
        var sizes: [String] = []
        for index in 0..<min(document.pageCount, 50) {
            guard let page = document.page(at: index) else { continue }
            let box = page.bounds(for: .cropBox)
            sizes.append("\(Int(box.width.rounded()))×\(Int(box.height.rounded())) pt, rotation \(page.rotation)°")
        }
        let text = (document.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var payload = OfficeFiles.describe(url)
        payload["pages"] = document.pageCount
        payload["page_sizes"] = sizes
        payload["text_preview"] = String(text.prefix(1_500))
        payload["has_text"] = !text.isEmpty
        payload["form_fields"] = fields
        return AppleToolPayload(
            payload,
            warnings: text.isEmpty ? ["This PDF has no text layer (probably a scan): its words can't be read or highlighted."] : nil
        )
    }
}

// MARK: - Edit

final class PDFMergeTool: OfficeDocumentTool, @unchecked Sendable {
    init() {
        super.init(
            name: "pdf_merge",
            description: "Join several PDFs into one new PDF, in the order given.",
            parameters: AppleSchema.object(
                [
                    "files": AppleSchema.stringArray(
                        "The PDFs to join, in order (at least two): names inside \(OfficeFiles.outputRootDisplay) or full paths in the user's home."
                    ),
                    "file_name": OfficeToolFactory.fileNameSchema,
                ],
                required: ["files", "file_name"]
            ),
            isWrite: true
        )
    }

    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        let paths = try AppleArgs.stringArray(args, "files") ?? []
        guard paths.count >= 2 else {
            throw AppleToolError.invalidArgs(
                "`files` needs at least two PDFs to join.", field: "files", expected: "two or more PDF paths")
        }
        let urls = try paths.map { try OfficeFiles.inputURL($0, field: "files", allowedExtensions: ["pdf"]) }
        let merged = PDFDocument()
        var perFile: [[String: Any]] = []
        for (path, url) in zip(paths, urls) {
            guard let document = PDFDocument(url: url) else {
                throw AppleToolError.invalidArgs("`\(path)` isn't a readable PDF.", field: "files")
            }
            guard !document.isLocked else {
                throw AppleToolError.invalidArgs("`\(path)` is password-protected.", field: "files")
            }
            for index in 0..<document.pageCount {
                guard let page = document.page(at: index)?.copy() as? PDFPage else { continue }
                merged.insert(page, at: merged.pageCount)
            }
            perFile.append(["file": url.lastPathComponent, "pages": document.pageCount])
        }
        let name = try AppleArgs.requiredString(args, "file_name", expected: "a file name")
        let output = try OfficeFiles.outputURL(name: name, ext: "pdf")
        guard merged.write(to: output) else {
            throw AppleToolError.execution("Couldn't save \(output.lastPathComponent).")
        }
        var payload = OfficeFiles.describe(output)
        payload["pages"] = merged.pageCount
        payload["sources"] = perFile
        return AppleToolPayload(payload)
    }
}

final class PDFSplitTool: OfficeDocumentTool, @unchecked Sendable {
    init() {
        super.init(
            name: "pdf_split",
            description:
                "Split a PDF into several new PDFs. With `ranges` (e.g. [\"1-3\", \"4\", \"5-\"]) each range becomes one file; without it, every page becomes its own file. The original is not changed.",
            parameters: AppleSchema.object(
                [
                    "file": OfficeToolFactory.pdfInputSchema,
                    "ranges": AppleSchema.stringArray(
                        "Page ranges, one new file each: \"2\", \"1-3\", \"5-\" (to the end). Omit to split into single pages."),
                    "file_name": AppleSchema.string(
                        "Base name for the new files (optional); each gets \" - pagine 1-3\" and so on appended."),
                ],
                required: ["file"]
            ),
            isWrite: true
        )
    }

    static let maxOutputs = 200

    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        let (input, document) = try openPDF(args)
        let count = document.pageCount
        let rawRanges = try AppleArgs.stringArray(args, "ranges") ?? []
        let ranges: [ClosedRange<Int>]
        if rawRanges.isEmpty {
            ranges = (1...max(count, 1)).map { $0...$0 }
        } else {
            ranges = try rawRanges.map { try Self.parse($0, count: count) }
        }
        guard ranges.count <= Self.maxOutputs else {
            throw AppleToolError.invalidArgs(
                "That would make \(ranges.count) files; the limit is \(Self.maxOutputs). Pass `ranges` to group pages.",
                field: "ranges")
        }
        let base = try AppleArgs.string(args, "file_name") ?? input.deletingPathExtension().lastPathComponent
        var files: [[String: Any]] = []
        for range in ranges {
            let part = PDFDocument()
            for number in range {
                guard let page = document.page(at: number - 1)?.copy() as? PDFPage else { continue }
                part.insert(page, at: part.pageCount)
            }
            let label = range.count == 1 ? "pagina \(range.lowerBound)" : "pagine \(range.lowerBound)-\(range.upperBound)"
            let url = try OfficeFiles.outputURL(name: "\(base) - \(label)", ext: "pdf")
            guard part.write(to: url) else {
                throw AppleToolError.execution("Couldn't save \(url.lastPathComponent).")
            }
            var entry = OfficeFiles.describe(url)
            entry["pages"] = "\(range.lowerBound)-\(range.upperBound)"
            files.append(entry)
        }
        return AppleToolPayload(["source": input.path, "files": files, "count": files.count])
    }

    static func parse(_ raw: String, count: Int) throws -> ClosedRange<Int> {
        let text = raw.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "–", with: "-")
        let parts = text.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        let lower: Int?
        let upper: Int?
        switch parts.count {
        case 1:
            lower = Int(parts[0])
            upper = lower
        case 2:
            lower = parts[0].isEmpty ? 1 : Int(parts[0])
            upper = parts[1].isEmpty ? count : Int(parts[1])
        default:
            lower = nil
            upper = nil
        }
        guard let lower, let upper, lower >= 1, upper <= count, lower <= upper else {
            throw AppleToolError.invalidArgs(
                "`\(raw)` isn't a valid page range for a \(count)-page PDF.", field: "ranges",
                expected: "\"2\", \"1-3\" or \"5-\" with pages from 1 to \(count)")
        }
        return lower...upper
    }
}

final class PDFRotateTool: OfficeDocumentTool, @unchecked Sendable {
    init() {
        super.init(
            name: "pdf_rotate",
            description: "Rotate pages of a PDF clockwise and save the result as a new PDF.",
            parameters: AppleSchema.object(
                [
                    "file": OfficeToolFactory.pdfInputSchema,
                    "degrees": AppleSchema.integer("Clockwise rotation: 90, 180 or 270 (-90 turns counter-clockwise)."),
                    "pages": AppleSchema.integerArray("Pages to rotate, from 1. Omit to rotate every page."),
                    "file_name": OfficeToolFactory.outputNameSchema,
                ],
                required: ["file", "degrees"]
            ),
            isWrite: true
        )
    }

    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        var operation: [String: Any] = ["op": "rotate_pages", "degrees": try AppleArgs.int(args, "degrees") ?? 90]
        if let pages = try Self.intArray(args, "pages") { operation["pages"] = pages }
        return try editPDF(args, operation: operation, suffix: "ruotato")
    }
}

final class PDFFillFormTool: OfficeDocumentTool, @unchecked Sendable {
    init() {
        super.init(
            name: "pdf_fill_form",
            description:
                "Fill the form fields of a PDF and save a filled copy. Call pdf_info first to get the exact field names, types and options.",
            parameters: AppleSchema.object(
                [
                    "file": OfficeToolFactory.pdfInputSchema,
                    "fields": .object([
                        "type": .string("object"),
                        "description": .string(
                            "Field name → value, e.g. {\"Nome\": \"Veronica\", \"Privacy\": true}. Checkboxes take true/false; radio and list fields take one of their options."
                        ),
                        "additionalProperties": .object([
                            "description": .string("The field's value: text, a number, or true/false for a checkbox.")
                        ]),
                    ]),
                    "file_name": OfficeToolFactory.outputNameSchema,
                ],
                required: ["file", "fields"]
            ),
            isWrite: true
        )
    }

    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        guard let fields = try AppleArgs.object(args, "fields"), !fields.isEmpty else {
            throw AppleToolError.invalidArgs(
                "`fields` must map field names to values.", field: "fields",
                expected: "{\"Nome\": \"Veronica\", \"Privacy\": true}")
        }
        return try editPDF(args, operation: ["op": "fill_form", "fields": fields], suffix: "compilato")
    }
}

final class PDFAddTextTool: OfficeDocumentTool, @unchecked Sendable {
    init() {
        super.init(
            name: "pdf_add_text",
            description:
                "Write text onto a page of a PDF (a note, a date, a value next to a printed label) and save a new PDF. x/y are points from the page's bottom-left corner; without them the text goes at the top-left.",
            parameters: AppleSchema.object(
                [
                    "file": OfficeToolFactory.pdfInputSchema,
                    "text": AppleSchema.string("The text; use \\n for more lines."),
                    "page": AppleSchema.integer("Page number, from 1."),
                    "x": AppleSchema.integer("Points from the left edge (default 36)."),
                    "y": AppleSchema.integer("Points from the bottom edge to the top of the text (default: near the top)."),
                    "size": AppleSchema.integer("Font size in points, 4–144 (default 12)."),
                    "file_name": OfficeToolFactory.outputNameSchema,
                ],
                required: ["file", "text", "page"]
            ),
            isWrite: true
        )
    }

    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        var operation: [String: Any] = [
            "op": "add_text",
            "text": try AppleArgs.requiredString(args, "text", expected: "the text to add"),
            "page": try AppleArgs.int(args, "page") ?? 1,
        ]
        for key in ["x", "y", "size"] {
            if let value = try AppleArgs.int(args, key) { operation[key] = value }
        }
        return try editPDF(args, operation: operation, suffix: "con testo")
    }
}

final class PDFWatermarkTool: OfficeDocumentTool, @unchecked Sendable {
    init() {
        super.init(
            name: "pdf_watermark",
            description:
                "Stamp a large diagonal watermark text (e.g. \"BOZZA\", \"RISERVATO\", \"COPIA\") across the pages of a PDF and save a new PDF. Filled form fields stay visible but are no longer editable in the copy.",
            parameters: AppleSchema.object(
                [
                    "file": OfficeToolFactory.pdfInputSchema,
                    "text": AppleSchema.string("The watermark text."),
                    "opacity": AppleSchema.number("0.05 (faint) to 1 (solid); default 0.18."),
                    "size": AppleSchema.integer("Font size in points; omit to fit the page diagonal."),
                    "pages": AppleSchema.integerArray("Pages to stamp, from 1. Omit for every page."),
                    "file_name": OfficeToolFactory.outputNameSchema,
                ],
                required: ["file", "text"]
            ),
            isWrite: true
        )
    }

    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        let (input, document) = try openPDF(args)
        let text = try AppleArgs.requiredString(args, "text", expected: "the watermark text")
        var options = PDFWatermarker.Options(text: String(text.prefix(80)))
        if let opacity = try AppleArgs.double(args, "opacity") {
            options.opacity = CGFloat(min(1, max(0.05, opacity)))
        }
        if let size = try AppleArgs.int(args, "size") {
            guard (6...400).contains(size) else {
                throw AppleToolError.invalidArgs("`size` must be between 6 and 400 points.", field: "size")
            }
            options.fontSize = CGFloat(size)
        }
        if let indices = try Self.pageIndices(try Self.intArray(args, "pages"), count: document.pageCount) {
            options.pages = Set(indices)
        }
        let data = try PDFWatermarker.watermark(document, options: options)
        let output = try saveOutput(args, input: input, suffix: "filigrana") { url in
            try data.write(to: url, options: .atomic)
        }
        var payload = OfficeFiles.describe(output)
        payload["source"] = input.path
        payload["pages"] = document.pageCount
        payload["stamped_pages"] = options.pages?.count ?? document.pageCount
        return AppleToolPayload(payload)
    }
}

// MARK: - Email

final class EmailComposeTool: AppleToolBase, ArgumentAwarePerCallApprovalTool, @unchecked Sendable {
    private let service: MailServicing

    init(service: MailServicing) {
        self.service = service
        super.init(
            app: .office, name: "email_compose",
            description:
                "Write an email in Mail, with attachments (e.g. files made by word_create / pdf_*). Default `send: false` opens it as a draft in Mail for the user to check. Before `send: true`, show the user the complete draft in chat (to, cc, subject, full body, attachments) and get a clear yes; the send then still asks for approval.",
            parameters: AppleSchema.object(
                [
                    "to": AppleSchema.stringArray("Recipient email addresses."),
                    "cc": AppleSchema.stringArray("CC addresses."),
                    "bcc": AppleSchema.stringArray("BCC addresses."),
                    "subject": AppleSchema.string("Subject line."),
                    "body": AppleSchema.string("Plain-text body."),
                    "attachments": AppleSchema.stringArray(
                        "Files to attach: names inside \(OfficeFiles.outputRootDisplay) (as returned by the office tools) or full paths in the user's home."
                    ),
                    "send": AppleSchema.boolean("Send now (default false = open the draft in Mail)."),
                ],
                required: ["to", "subject", "body"]
            ),
            isWrite: true,
            requirements: [.automationMail]
        )
    }

    static let maxAttachmentBytes = 25 * 1024 * 1024

    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        let to = try MailToolFactory.addresses(args, "to")
        guard !to.isEmpty else {
            throw AppleToolError.invalidArgs(
                "`to` must contain at least one address.", field: "to", expected: "an array of email addresses")
        }
        let cc = try MailToolFactory.addresses(args, "cc")
        let bcc = try MailToolFactory.addresses(args, "bcc")
        for address in to + cc + bcc where !Self.looksLikeAddress(address) {
            throw AppleToolError.invalidArgs(
                "`\(address)` doesn't look like an email address.", field: "to", expected: "name@example.com")
        }
        let attachments = try (AppleArgs.stringArray(args, "attachments") ?? []).map {
            try OfficeFiles.inputURL($0, field: "attachments")
        }
        let total = attachments.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        guard total <= Self.maxAttachmentBytes else {
            throw AppleToolError.invalidArgs(
                "The attachments add up to \(total / 1_048_576) MB; most mail servers refuse more than 25 MB.",
                field: "attachments")
        }
        let draft = MailDraft(
            to: to, cc: cc, bcc: bcc,
            subject: try AppleArgs.requiredString(args, "subject", expected: "a subject"),
            body: try AppleArgs.string(args, "body") ?? "",
            send: try AppleArgs.bool(args, "send") ?? false,
            attachments: attachments.map(\.path)
        )
        let result = try await service.compose(draft)
        return AppleToolPayload([
            "sent": result.sent, "draft_open_in_mail": !result.sent, "subject": result.subject,
            "to": to, "cc": cc, "bcc": bcc, "attachments": attachments.map(\.lastPathComponent),
        ])
    }

    static func looksLikeAddress(_ address: String) -> Bool {
        let parts = address.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".") && !address.contains(" ")
    }

    func requiresApprovalEveryCall(argumentsJSON: String) -> Bool { MailSendApproval.sends(argumentsJSON: argumentsJSON) }
}
