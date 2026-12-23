//
//  OfficeDeck.swift
//  osaurus
//
//  What `powerpoint_create` builds: a list of slides, each with a layout
//  and its content. The model picks a layout and supplies words, numbers
//  and pictures; `OfficeDeckBuilder` does the design. When the model
//  leaves `layout` out, it is inferred from the content (a chart → chart
//  slide, items with values → big numbers, …), so even a bare list of
//  titles and bullets comes out as a designed deck.
//

import Foundation

struct OfficeSlide: Equatable {
    enum Layout: String, CaseIterable {
        case cover, section, bullets, cards, stats, process, agenda, quote, table, chart, image, closing
        case twoColumns = "two_columns"
        case imageText = "image_text"

        static let summary =
            "cover (title slide), section (chapter divider), bullets (title + points, optional picture on the right), two_columns (2–3 side-by-side boxes, e.g. comparisons or pros/cons), cards (2–8 boxes with icon, title and short text), stats (1–8 big numbers with labels), process (2–6 steps on a line), agenda (numbered list of topics), quote (a big quotation), table, chart (native chart, optional key points beside it), image (full-screen picture with title), image_text (picture on the left, text on the right), closing (final thank-you / contacts slide)"
    }

    struct Item: Equatable {
        var title: String
        var text: String?
        var value: String?
        var icon: String?
    }

    struct Column: Equatable {
        var title: String
        var text: String?
        var bullets: [Bullet]
        var icon: String?
    }

    struct Bullet: Equatable {
        var level: Int
        var text: String
    }

    struct Table: Equatable {
        var headers: [String]
        var rows: [[String]]
    }

    var layout: Layout
    var title: String
    var subtitle: String?
    var text: String?
    var bullets: [Bullet] = []
    var image: OfficeImage?
    var imageDescription: String?
    var icon: String?
    var items: [Item] = []
    var columns: [Column] = []
    var quote: String?
    var author: String?
    var table: Table?
    var chart: OfficeChart?
    var notes: String?
}

struct OfficeDeck: Equatable {
    var theme: OfficeTheme
    var footer: String?
    var slides: [OfficeSlide]

    static let maxSlides = 200

    // MARK: From tool arguments

    static let slideKeys = [
        "layout", "title", "subtitle", "text", "bullets", "image", "icon", "items", "columns", "quote", "author",
        "table", "chart", "notes",
    ]

    /// Parses `slides`; bad images and unknown icons become warnings.
    static func parse(
        slides raw: [Any], theme: OfficeTheme, footer: String?, loadImage: OfficeImageLoader
    ) throws -> (OfficeDeck, [String]) {
        var warnings: [String] = []
        var slides: [OfficeSlide] = []
        guard raw.count <= maxSlides else {
            throw OfficeContentError("A presentation takes at most \(maxSlides) slides.", field: "slides")
        }
        for (index, element) in raw.enumerated() {
            let field = "slides[\(index)]"
            guard let dict = element as? [String: Any] else {
                throw OfficeContentError("`\(field)` must be an object with at least a `title`.", field: "slides")
            }
            var slide = OfficeSlide(layout: .bullets, title: string(dict["title"]) ?? "")
            slide.subtitle = string(dict["subtitle"])
            slide.text = string(dict["text"])
            slide.bullets = bullets(dict["bullets"])
            slide.quote = string(dict["quote"])
            slide.author = string(dict["author"])
            slide.notes = string(dict["notes"])
            if let name = string(dict["icon"]) {
                if let icon = OfficeIcons.resolve(name) { slide.icon = icon } else {
                    warnings.append("Icon \"\(name)\" on slide \(index + 1) doesn't exist; left out.")
                }
            }
            if let path = string(dict["image"]) {
                switch loadImage(path) {
                case .success(let image):
                    slide.image = image
                    slide.imageDescription = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                case .failure(let error):
                    warnings.append("Slide \(index + 1): \(error.message) The slide was made without the picture.")
                }
            }
            if let rawItems = dict["items"] as? [Any] {
                for (i, rawItem) in rawItems.enumerated() {
                    if let s = rawItem as? String {
                        slide.items.append(OfficeSlide.Item(title: s))
                        continue
                    }
                    guard let item = rawItem as? [String: Any] else {
                        throw OfficeContentError(
                            "`\(field).items[\(i)]` must be {\"title\": ..., \"text\": ..., \"value\": ..., \"icon\": ...}.",
                            field: "slides")
                    }
                    var icon: String?
                    if let name = string(item["icon"]) {
                        icon = OfficeIcons.resolve(name)
                        if icon == nil { warnings.append("Icon \"\(name)\" on slide \(index + 1) doesn't exist; left out.") }
                    }
                    slide.items.append(
                        OfficeSlide.Item(
                            title: string(item["title"]) ?? string(item["label"]) ?? "", text: string(item["text"]),
                            value: string(item["value"]), icon: icon))
                }
            }
            if let rawColumns = dict["columns"] as? [Any] {
                for (i, rawColumn) in rawColumns.enumerated() {
                    guard let column = rawColumn as? [String: Any] else {
                        throw OfficeContentError(
                            "`\(field).columns[\(i)]` must be {\"title\": ..., \"bullets\": [...]}.", field: "slides")
                    }
                    var icon: String?
                    if let name = string(column["icon"]) {
                        icon = OfficeIcons.resolve(name)
                        if icon == nil { warnings.append("Icon \"\(name)\" on slide \(index + 1) doesn't exist; left out.") }
                    }
                    slide.columns.append(
                        OfficeSlide.Column(
                            title: string(column["title"]) ?? "", text: string(column["text"]),
                            bullets: bullets(column["bullets"]), icon: icon))
                }
            }
            if let table = dict["table"] as? [String: Any] {
                let headers = (table["headers"] as? [Any])?.map(cell) ?? []
                let rows = (table["rows"] as? [Any])?.compactMap { ($0 as? [Any])?.map(cell) } ?? []
                if !headers.isEmpty || !rows.isEmpty {
                    slide.table = OfficeSlide.Table(headers: headers, rows: Array(rows.prefix(30)))
                }
            } else if let rows = dict["table"] as? [Any] {
                let all = rows.compactMap { ($0 as? [Any])?.map(cell) }
                if let first = all.first { slide.table = OfficeSlide.Table(headers: first, rows: Array(all.dropFirst().prefix(30))) }
            }
            if let chart = dict["chart"], !(chart is NSNull) {
                do {
                    slide.chart = try OfficeChart.parse(chart, field: "\(field).chart")
                } catch let error as OfficeContentError {
                    throw OfficeContentError(error.message, field: "slides", expected: error.expected)
                }
            }
            let requested = string(dict["layout"])
            slide.layout = layout(requested, for: slide, index: index, count: raw.count)
            if let requested, OfficeSlide.Layout(rawValue: normalizedLayout(requested)) == nil,
                aliases[normalizedLayout(requested)] == nil
            {
                warnings.append(
                    "Slide \(index + 1): layout \"\(requested)\" doesn't exist; used \"\(slide.layout.rawValue)\".")
            }
            if slide.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, slide.layout != .quote {
                warnings.append(
                    "Slide \(index + 1) (\(slide.layout.rawValue)) has no `title`, so its heading is empty. "
                        + "Give every slide a short `title`.")
            }
            slides.append(slide)
        }
        guard !slides.isEmpty else {
            throw OfficeContentError("`slides` is empty.", field: "slides")
        }
        return (OfficeDeck(theme: theme, footer: footer, slides: slides), warnings)
    }

    /// Where a misplaced `powerpoint_create` key belongs, appended to the
    /// shared schema validator's rejection (`slides[2]: Unexpected property
    /// `categories``). Guidance only: the call stays rejected. Observed live
    /// (qwen3.5 9B on Ollama): chart data and layout names sent as slide keys,
    /// then the model dropped slides after each bare "Allowed: …" rejection.
    static func argumentHint(_ field: String) -> String? {
        // Only a slide's own keys (`slides[2].categories`), not deeper ones.
        let parts = field.split(separator: ".").map(String.init)
        guard parts.count == 2, parts[0].hasPrefix("slides[") else { return nil }
        let key = parts[1]
        if ["chart", "categories", "series", "values", "show_values", "number_format"].contains(key) {
            return "`\(key)` goes inside the slide's `chart` object, and `layout` is the plain string \"chart\": "
                + chartSlideExample
        }
        if key == "layout" {
            return "`layout` is a plain string, one of: "
                + OfficeSlide.Layout.allCases.map(\.rawValue).joined(separator: ", ")
                + ". The slide's content goes in its own keys (`items`, `chart`, `bullets`, …)."
        }
        // Real slide keys that share a name with a layout or alias.
        guard !["title", "columns", "table", "quote", "image", "chart"].contains(key) else { return nil }
        let normalized = normalizedLayout(key)
        guard let layout = OfficeSlide.Layout(rawValue: normalized) ?? aliases[normalized] else { return nil }
        let name = layout.rawValue
        let example: String
        switch layout {
        case .stats:
            example = "{\"layout\": \"stats\", \"title\": \"Numeri chiave\", \"items\": [{\"value\": \"+24%\", \"title\": \"Ricavi\"}]}"
        case .cards, .process, .agenda:
            example = "{\"layout\": \"\(name)\", \"title\": \"…\", \"items\": [{\"title\": \"…\", \"text\": \"…\"}]}"
        case .twoColumns:
            example = "{\"layout\": \"two_columns\", \"title\": \"…\", \"columns\": [{\"title\": \"…\", \"bullets\": [\"…\"]}]}"
        case .table:
            example = "{\"layout\": \"table\", \"title\": \"…\", \"table\": {\"headers\": [\"…\"], \"rows\": [[\"…\"]]}}"
        case .chart:
            example = chartSlideExample
        case .quote:
            example = "{\"layout\": \"quote\", \"quote\": \"…\", \"author\": \"…\"}"
        case .image, .imageText:
            example = "{\"layout\": \"\(name)\", \"title\": \"…\", \"image\": \"~/Pictures/foto.jpg\"}"
        case .cover, .section, .closing:
            example = "{\"layout\": \"\(name)\", \"title\": \"…\", \"subtitle\": \"…\"}"
        case .bullets:
            example = "{\"layout\": \"bullets\", \"title\": \"…\", \"bullets\": [\"…\"]}"
        }
        return "`\(key)` is a layout, not a key: send \"layout\": \"\(name)\" with its content, e.g. \(example)"
    }

    static let chartSlideExample =
        "{\"layout\": \"chart\", \"title\": \"Ricavi per anno\", \"chart\": {\"type\": \"column\", "
        + "\"categories\": [\"2025\", \"2026\"], \"series\": [{\"name\": \"Ricavi\", \"values\": [120, 150]}]}}"

    private static let aliases: [String: OfficeSlide.Layout] = [
        "title": .cover, "copertina": .cover, "titolo": .cover, "sezione": .section, "divider": .section,
        "elenco": .bullets, "list": .bullets, "content": .bullets, "contenuto": .bullets, "colonne": .twoColumns,
        "due_colonne": .twoColumns, "comparison": .twoColumns, "confronto": .twoColumns, "columns": .twoColumns,
        "griglia": .cards, "grid": .cards, "features": .cards, "numeri": .stats, "kpi": .stats, "metrics": .stats,
        "big_numbers": .stats, "processo": .process, "timeline": .process, "steps": .process, "fasi": .process,
        "indice": .agenda, "sommario": .agenda, "citazione": .quote, "tabella": .table, "grafico": .chart,
        "immagine": .image, "foto": .image, "photo": .image, "picture": .image, "immagine_testo": .imageText,
        "image_left": .imageText, "fine": .closing, "end": .closing, "grazie": .closing, "thanks": .closing,
        "conclusione": .closing,
    ]

    private static func normalizedLayout(_ raw: String) -> String {
        raw.lowercased().trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
    }

    static func layout(_ requested: String?, for slide: OfficeSlide, index: Int, count: Int) -> OfficeSlide.Layout {
        var chosen: OfficeSlide.Layout?
        if let requested {
            let key = normalizedLayout(requested)
            chosen = OfficeSlide.Layout(rawValue: key) ?? aliases[key]
        }
        // A requested layout that has nothing to show falls back to one that fits the content.
        if let layout = chosen {
            switch layout {
            case .chart where slide.chart == nil, .table where slide.table == nil,
                .image where slide.image == nil, .imageText where slide.image == nil,
                .twoColumns where slide.columns.isEmpty && slide.items.isEmpty,
                .stats where slide.items.isEmpty, .cards where slide.items.isEmpty,
                .process where slide.items.isEmpty && slide.bullets.isEmpty:
                chosen = nil
            default:
                return layout
            }
        }
        if slide.chart != nil { return .chart }
        if slide.table != nil { return .table }
        if slide.quote != nil { return .quote }
        if !slide.columns.isEmpty { return .twoColumns }
        if !slide.items.isEmpty {
            return slide.items.contains(where: { $0.value != nil }) ? .stats : .cards
        }
        if index == 0 && count > 1 && slide.bullets.count <= 1 { return .cover }
        if slide.image != nil && slide.bullets.isEmpty && slide.text == nil { return .image }
        return .bullets
    }

    private static func string(_ any: Any?) -> String? {
        guard let any, !(any is NSNull) else { return nil }
        let s: String
        if let str = any as? String { s = str } else if let n = any as? NSNumber { s = n.stringValue } else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func cell(_ any: Any) -> String {
        if let s = any as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = any as? NSNumber { return n.stringValue }
        if any is NSNull { return "" }
        return "\(any)"
    }

    private static func bullets(_ any: Any?) -> [OfficeSlide.Bullet] {
        guard let list = any as? [Any] else {
            if let s = any as? String {
                return s.split(separator: "\n").compactMap { bullet(String($0)) }
            }
            return []
        }
        // A line break inside one entry is a new point: PowerPoint draws the
        // bullet only on the paragraph's first line otherwise.
        return list.compactMap { $0 as? String }
            .flatMap { $0.split(separator: "\n").map(String.init) }
            .compactMap(bullet)
    }

    private static func bullet(_ raw: String) -> OfficeSlide.Bullet? {
        let indent = raw.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) }
        var text = raw.trimmingCharacters(in: .whitespaces)
        for marker in ["- ", "* ", "• ", "– "] where text.hasPrefix(marker) {
            text = String(text.dropFirst(marker.count))
        }
        text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return OfficeSlide.Bullet(level: min(2, indent / 2), text: text)
    }

    // MARK: From Markdown

    /// Markdown where every `#` / `##` heading starts a slide.
    static func fromMarkdown(
        _ markdown: String, theme: OfficeTheme, footer: String?, fallbackTitle: String, loadImage: OfficeImageLoader
    ) -> (OfficeDeck, [String]) {
        var warnings: [String] = []
        var slides: [OfficeSlide] = []
        var current: OfficeSlide?
        func finish() {
            guard var slide = current else { return }
            slide.layout = layout(nil, for: slide, index: slides.count, count: 2)
            slides.append(slide)
            current = nil
        }
        for block in OfficeMarkdown.parse(markdown) {
            if case .heading(let level, let text) = block, level <= 2 {
                finish()
                current = OfficeSlide(layout: .bullets, title: OfficeMarkdown.plain(text))
                continue
            }
            if current == nil { current = OfficeSlide(layout: .bullets, title: fallbackTitle) }
            switch block {
            case .heading(_, let text):
                current?.bullets.append(.init(level: 0, text: "**\(text)**"))
            case .paragraph(let text):
                if current?.bullets.isEmpty == true && current?.text == nil {
                    current?.text = text
                } else {
                    current?.bullets.append(.init(level: 0, text: text))
                }
            case .list(let items, _):
                current?.bullets += items.map { .init(level: min(2, $0.level), text: $0.text) }
            case .quote(let text), .callout(_, let text):
                if current?.bullets.isEmpty == true && current?.quote == nil {
                    current?.quote = text
                } else {
                    current?.bullets.append(.init(level: 0, text: text))
                }
            case .code(let text):
                current?.bullets += text.split(separator: "\n").map { .init(level: 0, text: String($0)) }
            case .table(let header, _, let rows):
                current?.table = OfficeSlide.Table(headers: header, rows: rows)
            case .image(_, let path):
                switch loadImage(path) {
                case .success(let image): current?.image = image
                case .failure(let error): warnings.append(error.message)
                }
            case .fenced(let kind, let body):
                if kind == "chart", let data = body.data(using: .utf8),
                    let json = try? JSONSerialization.jsonObject(with: data)
                {
                    current?.chart = try? OfficeChart.parse(json, field: "chart")
                } else if kind == "stats", let data = body.data(using: .utf8),
                    let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
                {
                    current?.items = list.map {
                        OfficeSlide.Item(
                            title: ($0["label"] as? String) ?? ($0["title"] as? String) ?? "",
                            text: $0["text"] as? String, value: ($0["value"] as? String) ?? ($0["value"] as? NSNumber)?.stringValue)
                    }
                }
            case .rule, .pageBreak:
                break
            }
        }
        finish()
        if slides.isEmpty { slides = [OfficeSlide(layout: .cover, title: fallbackTitle)] }
        if slides.count > 1, slides[0].layout == .bullets || slides[0].layout == .cover, slides[0].bullets.count <= 1,
            slides[0].chart == nil, slides[0].table == nil
        {
            slides[0].layout = .cover
            if slides[0].subtitle == nil {
                slides[0].subtitle = slides[0].text ?? slides[0].bullets.first?.text
                slides[0].text = nil
                slides[0].bullets = []
            }
        }
        return (OfficeDeck(theme: theme, footer: footer, slides: Array(slides.prefix(maxSlides))), warnings)
    }
}
