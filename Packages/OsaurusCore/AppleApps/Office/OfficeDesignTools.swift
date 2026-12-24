//
//  OfficeDesignTools.swift
//  osaurus
//
//  `word_create` and `powerpoint_create`: designed Word documents and
//  presentations. The model supplies content and picks layouts; the look
//  (theme colours and fonts, shapes, icons, tables, charts) comes from
//  `OfficeDocxBuilder` / `OfficeDeckBuilder`, so even a small local model
//  gets a professional file. Style preferences reach the file through the
//  `theme` argument, which the Ufficio agent fills from the user's
//  instructions.
//

import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Shared schema and helpers

enum OfficeDesignSchema {
    static var theme: JSONValue {
        AppleSchema.nested(
            "Look of the file (optional; leave out for the default sober, neutral style). Fill it whenever the user, or your instructions, name a style, colours or fonts, and use the same values for every file in the conversation.",
            [
                "preset": AppleSchema.string(
                    "Base style: \(OfficeTheme.presetSummary).", enum: OfficeTheme.presetNames),
                "primary_color": AppleSchema.string("Main colour as #RRGGBB (covers, headings, table headers, first chart series)."),
                "accent_color": AppleSchema.string("Highlight colour as #RRGGBB (thin bars, big numbers, bullets)."),
                "background_color": AppleSchema.string("Slide background as #RRGGBB (presentations only; Word pages stay white)."),
                "text_color": AppleSchema.string("Body text colour as #RRGGBB."),
                "heading_font": AppleSchema.string("Font for titles, e.g. \"Georgia\" or \"Avenir Next\"."),
                "body_font": AppleSchema.string("Font for body text, e.g. \"Helvetica Neue\"."),
            ]
        )
    }

    static func stringMatrix(_ description: String) -> JSONValue {
        .object([
            "type": .string("array"),
            "description": .string(description),
            "items": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
        ])
    }

    static func numberArray(_ description: String) -> JSONValue {
        .object([
            "type": .string("array"),
            "description": .string(description),
            "items": .object(["type": .string("number")]),
        ])
    }

    static var chart: JSONValue {
        AppleSchema.nested(
            "A native, editable chart.",
            [
                "type": AppleSchema.string(
                    "Chart type: column (vertical bars), bar (horizontal), line, area, pie, doughnut, stacked_column, stacked_bar.",
                    enum: OfficeChart.Kind.allCases.map(\.rawValue)),
                "title": AppleSchema.string("Title above the chart (optional)."),
                "categories": AppleSchema.stringArray("Labels along the axis or slice names, e.g. [\"2024\", \"2025\"]."),
                "series": .object([
                    "type": .string("array"),
                    "description": .string("One or more data series; each has as many values as there are categories. Pie and doughnut use the first series."),
                    "items": AppleSchema.nested(
                        "One series.",
                        [
                            "name": AppleSchema.string("Series name shown in the legend."),
                            "values": numberArray("Numbers, one per category."),
                        ],
                        required: ["values"]),
                ]),
                "show_values": AppleSchema.boolean("Print the values on the chart (default: yes for one series and for pies)."),
                "number_format": AppleSchema.string("Excel number format for values, e.g. \"0%\", \"#,##0\", \"#,##0 €\" (optional)."),
            ],
            required: ["categories", "series"]
        )
    }

    /// Resolves a picture the model named; converts HEIC / TIFF / GIF /
    /// WebP and very large photos to JPEG with ImageIO.
    static func loadImage(_ raw: String) -> Result<OfficeImage, OfficeContentError> {
        let url: URL
        do {
            url = try OfficeFiles.inputURL(
                raw, field: "image",
                allowedExtensions: ["png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "gif", "webp", "bmp"])
        } catch let error as AppleToolError {
            return .failure(OfficeContentError(error.message))
        } catch {
            return .failure(OfficeContentError("Couldn't open the picture `\(raw)`."))
        }
        guard let data = try? Data(contentsOf: url) else {
            return .failure(OfficeContentError("Couldn't read the picture `\(raw)`."))
        }
        if data.count <= 6 * 1024 * 1024, let image = OfficeImage(data: data),
            max(image.pixelWidth, image.pixelHeight) <= 4000
        {
            return .success(image)
        }
        guard let converted = reencode(data), let image = OfficeImage(data: converted) else {
            return .failure(OfficeContentError("`\(raw)` isn't a picture ORBITA can read (use PNG, JPEG or HEIC)."))
        }
        return .success(image)
    }

    private static func reencode(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2400,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    static func invalid(_ error: OfficeContentError) -> AppleToolError {
        .invalidArgs(error.message, field: error.field, expected: error.expected)
    }

    static func optionalString(_ args: [String: Any], _ key: String) -> String? {
        guard let value = args[key] as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Writes `data` to a fresh file in the ORBITA folder.
    static func save(_ data: Data, name: String, ext: String) throws -> URL {
        let url = try OfficeFiles.outputURL(name: name, ext: ext)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw AppleToolError.execution("Couldn't write \(url.lastPathComponent): \(error.localizedDescription)")
        }
        return url
    }

    /// `slides` / `theme` sent as a JSON string by some models.
    static func decodedJSON(_ raw: Any?) -> Any? {
        if let string = raw as? String, let data = string.data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: data)
        {
            return json
        }
        return raw
    }
}

// MARK: - Word

final class WordCreateTool: OfficeDocumentTool, @unchecked Sendable {
    init() {
        super.init(
            name: "word_create",
            description:
                "Create a designed Word document (.docx) from Markdown. The layout is automatic and professional (styled headings, tables with a coloured header row, header and page numbers). "
                + "Markdown: # / ## / ### headings, paragraphs, **bold**, *italic*, lists, | tables |, > quotes, [links](https://…). "
                + "Extras for richer documents: `> [!NOTE]`, `> [!TIP]`, `> [!IMPORTANT]` or `> [!WARNING]` on the first line of a quote makes a coloured box; "
                + "`![caption](~/Pictures/photo.jpg)` inserts a local picture; a fenced ```chart block with JSON {\"type\": \"column\", \"categories\": [...], \"series\": [{\"name\": ..., \"values\": [...]}]} inserts a native chart; "
                + "a fenced ```stats block with [{\"value\": \"+24%\", \"label\": \"Ricavi\", \"text\": \"vs 2025\"}] shows key figures in a row; `<!-- pagebreak -->` starts a new page. "
                + "Use `cover` for a title page and `table_of_contents` for documents with many sections. Returns the saved path; tell the user where it is.",
            parameters: AppleSchema.object(
                [
                    "file_name": OfficeToolFactory.fileNameSchema,
                    "content": AppleSchema.string(
                        "The whole document in Markdown (with the extras above). Without `cover`, a single leading # heading becomes the document title."
                    ),
                    "theme": OfficeDesignSchema.theme,
                    "cover": AppleSchema.nested(
                        "Title page (optional, recommended for reports, proposals and anything formal).",
                        [
                            "title": AppleSchema.string("Document title."),
                            "subtitle": AppleSchema.string("One line under the title."),
                            "author": AppleSchema.string("Author or team."),
                            "date": AppleSchema.string("Date as it should appear, e.g. \"Marzo 2026\"."),
                            "organization": AppleSchema.string("Company or organisation, shown small above the title."),
                        ],
                        required: ["title"]
                    ),
                    "table_of_contents": AppleSchema.boolean("Add a table of contents after the cover (default false)."),
                    "header_text": AppleSchema.string("Text at the top of every page (default: the document title)."),
                    "footer_text": AppleSchema.string("Text at the bottom left of every page, e.g. \"Riservato\" (optional)."),
                    "page_numbers": AppleSchema.boolean("Page numbers at the bottom right (default true)."),
                ],
                required: ["file_name", "content"]
            ),
            isWrite: true
        )
    }

    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        let name = try AppleArgs.requiredString(args, "file_name", expected: "a file name")
        let content = try AppleArgs.requiredString(args, "content", expected: "Markdown text")
        let fileTitle = URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent
        do {
            let theme = try OfficeTheme.resolve(OfficeDesignSchema.decodedJSON(args["theme"]))
            var cover: OfficeDocumentSpec.Cover?
            if let raw = OfficeDesignSchema.decodedJSON(args["cover"]) as? [String: Any] {
                let title = OfficeDesignSchema.optionalString(raw, "title") ?? fileTitle
                cover = .init(
                    title: title, subtitle: OfficeDesignSchema.optionalString(raw, "subtitle"),
                    author: OfficeDesignSchema.optionalString(raw, "author"),
                    date: OfficeDesignSchema.optionalString(raw, "date"),
                    organization: OfficeDesignSchema.optionalString(raw, "organization"))
            }
            let spec = OfficeDocumentSpec(
                theme: theme, title: fileTitle, cover: cover,
                tableOfContents: (try AppleArgs.bool(args, "table_of_contents")) ?? false,
                headerText: OfficeDesignSchema.optionalString(args, "header_text"),
                footerText: OfficeDesignSchema.optionalString(args, "footer_text"),
                pageNumbers: (try AppleArgs.bool(args, "page_numbers")) ?? true,
                markdown: content)
            let output = try OfficeDocxBuilder.build(spec, loadImage: OfficeDesignSchema.loadImage)
            let url = try OfficeDesignSchema.save(output.data, name: name, ext: "docx")
            var payload = OfficeFiles.describe(url)
            payload["format"] = "docx"
            payload["characters"] = content.count
            payload["theme"] = theme.name
            payload["headings"] = output.headings
            payload["tables"] = output.tables
            payload["images"] = output.images
            payload["charts"] = output.charts
            return AppleToolPayload(payload, warnings: output.warnings)
        } catch let error as OfficeContentError {
            throw OfficeDesignSchema.invalid(error)
        }
    }
}

// MARK: - PowerPoint

final class PowerPointCreateTool: OfficeDocumentTool, @unchecked Sendable {
    init() {
        super.init(
            name: "powerpoint_create",
            description:
                "Create a designed PowerPoint presentation (.pptx, 16:9) that opens in PowerPoint and Keynote. For each slide pick a `layout` and fill only the fields that layout uses; colours, shapes, icons and font sizes are automatic. "
                + "Layouts: \(OfficeSlide.Layout.summary). "
                + "A good deck starts with cover, uses section slides between parts, varies layouts (cards, stats, process, chart, table instead of only bullets) and ends with closing. "
                + "Keep text short: at most 6 bullets per slide, about 12 words each; put details in `notes`. "
                + "Icons (for `icon` fields): \(OfficeIcons.names.joined(separator: ", ")). "
                + "`image` takes a picture on this Mac (PNG, JPEG or HEIC), e.g. \"~/Pictures/team.jpg\". Returns the saved path; tell the user where it is.",
            parameters: AppleSchema.object(
                [
                    "file_name": OfficeToolFactory.fileNameSchema,
                    "slides": .object([
                        "type": .string("array"),
                        "description": .string("The slides in order."),
                        "items": AppleSchema.nested(
                            "One slide.",
                            [
                                "layout": AppleSchema.string(
                                    "Slide design (optional: inferred from the content when left out).",
                                    enum: OfficeSlide.Layout.allCases.map(\.rawValue)),
                                "title": AppleSchema.string("Slide title (short). Every slide needs one, except quote."),
                                "subtitle": AppleSchema.string("Line under the title (cover, section, closing; optional elsewhere)."),
                                "text": AppleSchema.string("A short paragraph (intro, takeaway or caption)."),
                                "bullets": AppleSchema.stringArray(
                                    "Bullet points (bullets, chart, image_text, agenda, process); start one with two spaces for a sub-point."),
                                "image": AppleSchema.string("A picture on this Mac (cover, bullets, image, image_text)."),
                                "icon": AppleSchema.string("An icon name from the list (section, bullets)."),
                                "items": .object([
                                    "type": .string("array"),
                                    "description": .string(
                                        "Boxes for cards (2–8: title + text + icon), stats (1–8: value + title + optional text), process (2–6 steps) or agenda (topics)."),
                                    "items": AppleSchema.nested(
                                        "One box, figure or step.",
                                        [
                                            "title": AppleSchema.string("Heading or label."),
                                            "text": AppleSchema.string("One or two short sentences."),
                                            "value": AppleSchema.string("The big number for stats, e.g. \"+24%\" or \"€ 4,2 M\"."),
                                            "icon": AppleSchema.string("An icon name from the list."),
                                        ]),
                                ]),
                                "columns": .object([
                                    "type": .string("array"),
                                    "description": .string("two_columns: 2 or 3 boxes side by side (comparisons, pros and cons, before/after)."),
                                    "items": AppleSchema.nested(
                                        "One column.",
                                        [
                                            "title": AppleSchema.string("Column heading."),
                                            "text": AppleSchema.string("A short paragraph."),
                                            "bullets": AppleSchema.stringArray("Bullet points."),
                                            "icon": AppleSchema.string("An icon name from the list."),
                                        ]),
                                ]),
                                "quote": AppleSchema.string("quote: the quotation."),
                                "author": AppleSchema.string("quote: who said it; cover: author and date line."),
                                "table": AppleSchema.nested(
                                    "table: up to about 8 rows and 6 columns.",
                                    [
                                        "headers": AppleSchema.stringArray("Column headings."),
                                        "rows": OfficeDesignSchema.stringMatrix("Rows of cells, as text."),
                                    ]),
                                "chart": OfficeDesignSchema.chart,
                                "notes": AppleSchema.string("Speaker notes: what to say on this slide."),
                            ]
                        ),
                    ]),
                    "content": AppleSchema.string(
                        "Markdown alternative to `slides`: each # or ## heading starts a slide. Prefer `slides` for a better design."),
                    "theme": OfficeDesignSchema.theme,
                    "footer": AppleSchema.string("Small text at the bottom of every slide, e.g. the project or company name (optional)."),
                ],
                required: ["file_name"]
            ),
            isWrite: true
        )
    }

    override func argumentHint(_ property: String) -> String? {
        OfficeDeck.argumentHint(property)
    }

    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        let name = try AppleArgs.requiredString(args, "file_name", expected: "a file name")
        let fileTitle = URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent
        do {
            let theme = try OfficeTheme.resolve(OfficeDesignSchema.decodedJSON(args["theme"]))
            let footer = OfficeDesignSchema.optionalString(args, "footer")
            let deck: OfficeDeck
            let warnings: [String]
            if let slides = OfficeDesignSchema.decodedJSON(args["slides"]) as? [Any], !slides.isEmpty {
                let parsed = try OfficeDeck.parse(
                    slides: slides, theme: theme, footer: footer, loadImage: OfficeDesignSchema.loadImage)
                deck = parsed.0
                warnings = parsed.1
            } else if let markdown = OfficeDesignSchema.optionalString(args, "content") {
                let parsed = OfficeDeck.fromMarkdown(
                    markdown, theme: theme, footer: footer, fallbackTitle: fileTitle,
                    loadImage: OfficeDesignSchema.loadImage)
                deck = parsed.0
                warnings = parsed.1
            } else {
                throw AppleToolError.invalidArgs(
                    "Pass `slides` (each with a `layout`, a `title` and its content) or Markdown `content`.", field: "slides",
                    expected: "[{\"layout\": \"cover\", \"title\": \"Piano 2026\", \"subtitle\": \"Team marketing\"}, {\"title\": \"Obiettivi\", \"bullets\": [\"Punto 1\", \"Punto 2\"]}]")
            }
            let data = try OfficeDeckBuilder.build(deck, title: deck.slides.first?.title ?? fileTitle)
            let url = try OfficeDesignSchema.save(data, name: name, ext: "pptx")
            var payload = OfficeFiles.describe(url)
            payload["format"] = "pptx"
            payload["theme"] = theme.name
            payload["slides"] = deck.slides.count
            payload["slide_titles"] = deck.slides.prefix(30).map(\.title)
            payload["layouts"] = deck.slides.prefix(30).map(\.layout.rawValue)
            return AppleToolPayload(payload, warnings: warnings)
        } catch let error as OfficeContentError {
            throw OfficeDesignSchema.invalid(error)
        }
    }
}
