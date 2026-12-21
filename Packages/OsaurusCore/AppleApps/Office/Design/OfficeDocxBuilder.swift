//
//  OfficeDocxBuilder.swift
//  osaurus
//
//  Writes a designed Word document from `OfficeMarkdown`: real Word styles
//  (Title, Heading 1–4, Quote, Caption, … so the navigation pane, the
//  table of contents and restyling in Word all work), an optional cover
//  page, header and footer with page numbers, a table of contents, styled
//  tables, coloured note boxes, pictures, native charts and key-figure
//  rows. Every part is generated; the result opens in Word, Pages and
//  LibreOffice.
//

import Foundation

struct OfficeDocumentSpec {
    struct Cover: Equatable {
        var title: String
        var subtitle: String?
        var author: String?
        var date: String?
        var organization: String?
    }

    var theme: OfficeTheme
    /// Shown in the header and saved as the document title.
    var title: String
    var cover: Cover?
    var tableOfContents = false
    var headerText: String?
    var footerText: String?
    var pageNumbers = true
    var markdown: String
}

enum OfficeDocxBuilder {
    struct Output {
        var data: Data
        var warnings: [String]
        var headings: Int
        var tables: Int
        var images: Int
        var charts: Int
    }

    static let coverKeys = ["title", "subtitle", "author", "date", "organization"]

    static func build(_ spec: OfficeDocumentSpec, loadImage: @escaping OfficeImageLoader) throws -> Output {
        var writer = DocxWriter(spec: spec, loadImage: loadImage)
        return try writer.package()
    }
}

/// Twentieths of a point: Word's unit for page geometry and spacing.
private enum Twips {
    static let pageWidth = 11_906  // A4
    static let pageHeight = 16_838
    static let marginX = 1_247  // 2.2 cm
    static let marginY = 1_418  // 2.5 cm
    static let textWidth = pageWidth - 2 * marginX
    static func emu(_ twips: Int) -> Int { twips * 635 }
}

private struct DocxWriter {
    let spec: OfficeDocumentSpec
    let theme: OfficeTheme
    let loadImage: OfficeImageLoader

    var warnings: [String] = []
    var rels: [(id: String, type: String, target: String, external: Bool)] = []
    var media: [(path: String, data: Data)] = []
    var charts: [(index: Int, xml: String, workbook: Data)] = []
    var orderedLists: [Int] = []  // start value per extra numbering instance
    var drawingId = 1
    var bookmarkId = 1
    var headingCount = 0
    var tableCount = 0
    var headings: [(level: Int, text: String, bookmark: String)] = []

    private static let relBase = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"

    init(spec: OfficeDocumentSpec, loadImage: @escaping OfficeImageLoader) {
        self.spec = spec
        self.loadImage = loadImage
        var theme = spec.theme
        // Paper is white: a dark slide theme keeps its colours but prints light.
        if theme.isDark {
            theme.background = "FFFFFF"
            theme.text = "1F2328"
            theme.muted = "5F6670"
            theme.heading = OfficeColor.luminance(theme.primary) < 0.3 ? theme.primary : "1F2328"
            theme.surface = OfficeColor.mix(theme.primary, "FFFFFF", 0.94)
            theme.line = "DFE3E8"
        }
        self.theme = theme
    }

    // MARK: Package

    mutating func package() throws -> OfficeDocxBuilder.Output {
        // Fixed relationships first: styles, numbering, settings, header, footer.
        rels = [
            ("rId1", "styles", "styles.xml", false),
            ("rId2", "numbering", "numbering.xml", false),
            ("rId3", "settings", "settings.xml", false),
        ]
        let hasHeader = spec.headerText != nil || spec.cover != nil || !spec.title.isEmpty
        let hasFooter = spec.pageNumbers || spec.footerText != nil
        if hasHeader { rels.append(("rId4", "header", "header1.xml", false)) }
        if hasFooter { rels.append(("rId5", "footer", "footer1.xml", false)) }
        // The cover page gets an empty header and footer of its own.
        let blankFirst = spec.cover != nil
        if blankFirst {
            rels.append(("rId6", "header", "header2.xml", false))
            rels.append(("rId7", "footer", "footer2.xml", false))
        }

        let body = try bodyXML()
        let sectPr =
            "<w:sectPr>"
            + (hasHeader ? "<w:headerReference w:type=\"default\" r:id=\"rId4\"/>" : "")
            + (blankFirst ? "<w:headerReference w:type=\"first\" r:id=\"rId6\"/>" : "")
            + (hasFooter ? "<w:footerReference w:type=\"default\" r:id=\"rId5\"/>" : "")
            + (blankFirst ? "<w:footerReference w:type=\"first\" r:id=\"rId7\"/>" : "")
            + "<w:pgSz w:w=\"\(Twips.pageWidth)\" w:h=\"\(Twips.pageHeight)\"/>"
            + "<w:pgMar w:top=\"\(Twips.marginY)\" w:right=\"\(Twips.marginX)\" w:bottom=\"\(Twips.marginY)\" w:left=\"\(Twips.marginX)\" w:header=\"709\" w:footer=\"709\" w:gutter=\"0\"/>"
            + "<w:cols w:space=\"708\"/>" + (spec.cover != nil ? "<w:titlePg/>" : "") + "</w:sectPr>"
        let document =
            "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" xmlns:wp=\"http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing\" xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:pic=\"http://schemas.openxmlformats.org/drawingml/2006/picture\">"
            + "<w:body>\(body)\(sectPr)</w:body></w:document>"

        var zip = ZipArchiveWriter()
        func add(_ path: String, _ xml: String) throws { try zip.add(path: path, data: Data((OfficeXML.header + xml).utf8)) }
        let wml = "application/vnd.openxmlformats-officedocument.wordprocessingml."
        var overrides =
            "<Override PartName=\"/word/document.xml\" ContentType=\"\(wml)document.main+xml\"/>"
            + "<Override PartName=\"/word/styles.xml\" ContentType=\"\(wml)styles+xml\"/>"
            + "<Override PartName=\"/word/numbering.xml\" ContentType=\"\(wml)numbering+xml\"/>"
            + "<Override PartName=\"/word/settings.xml\" ContentType=\"\(wml)settings+xml\"/>"
            + "<Override PartName=\"/docProps/core.xml\" ContentType=\"application/vnd.openxmlformats-package.core-properties+xml\"/>"
            + "<Override PartName=\"/docProps/app.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.extended-properties+xml\"/>"
        if hasHeader { overrides += "<Override PartName=\"/word/header1.xml\" ContentType=\"\(wml)header+xml\"/>" }
        if hasFooter { overrides += "<Override PartName=\"/word/footer1.xml\" ContentType=\"\(wml)footer+xml\"/>" }
        if blankFirst {
            overrides += "<Override PartName=\"/word/header2.xml\" ContentType=\"\(wml)header+xml\"/>"
            overrides += "<Override PartName=\"/word/footer2.xml\" ContentType=\"\(wml)footer+xml\"/>"
        }
        for chart in charts {
            overrides += "<Override PartName=\"/word/charts/chart\(chart.index).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.drawingml.chart+xml\"/>"
        }
        try add(
            "[Content_Types].xml",
            "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
                + "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
                + "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
                + "<Default Extension=\"png\" ContentType=\"image/png\"/>"
                + "<Default Extension=\"jpeg\" ContentType=\"image/jpeg\"/>"
                + "<Default Extension=\"xlsx\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet\"/>"
                + overrides + "</Types>")
        try add(
            "_rels/.rels",
            "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
                + "<Relationship Id=\"rId1\" Type=\"\(Self.relBase)officeDocument\" Target=\"word/document.xml\"/>"
                + "<Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties\" Target=\"docProps/core.xml\"/>"
                + "<Relationship Id=\"rId3\" Type=\"\(Self.relBase)extended-properties\" Target=\"docProps/app.xml\"/>"
                + "</Relationships>")
        try add("docProps/core.xml", OfficeDeckBuilder.corePropertiesXML(title: spec.cover?.title ?? spec.title))
        try add(
            "docProps/app.xml",
            "<Properties xmlns=\"http://schemas.openxmlformats.org/officeDocument/2006/extended-properties\"><Application>ORBITA</Application></Properties>"
        )
        try add("word/document.xml", document)
        try add(
            "word/_rels/document.xml.rels",
            "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
                + rels.map {
                    "<Relationship Id=\"\($0.id)\" Type=\"\(Self.relBase)\($0.type)\" Target=\"\(OfficeXML.escape($0.target))\"\($0.external ? " TargetMode=\"External\"" : "")/>"
                }.joined()
                + "</Relationships>")
        try add("word/styles.xml", stylesXML())
        try add("word/numbering.xml", numberingXML())
        try add("word/settings.xml", settingsXML())
        if hasHeader { try add("word/header1.xml", headerXML()) }
        if hasFooter { try add("word/footer1.xml", footerXML()) }
        if blankFirst {
            let w = "xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\""
            try add("word/header2.xml", "<w:hdr \(w)><w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"0\"/></w:pPr></w:p></w:hdr>")
            try add("word/footer2.xml", "<w:ftr \(w)><w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"0\"/></w:pPr></w:p></w:ftr>")
        }
        for item in media { try zip.add(path: "word/media/\(item.path)", data: item.data, compress: false) }
        for chart in charts {
            try add("word/charts/chart\(chart.index).xml", String(chart.xml.dropFirst(OfficeXML.header.count)))
            try add(
                "word/charts/_rels/chart\(chart.index).xml.rels",
                "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"\(Self.relBase)package\" Target=\"../embeddings/Microsoft_Excel_Worksheet\(chart.index).xlsx\"/></Relationships>"
            )
            try zip.add(path: "word/embeddings/Microsoft_Excel_Worksheet\(chart.index).xlsx", data: chart.workbook, compress: false)
        }
        return OfficeDocxBuilder.Output(
            data: try zip.finalize(), warnings: warnings, headings: headingCount, tables: tableCount,
            images: media.count, charts: charts.count)
    }

    mutating func relationship(_ type: String, _ target: String, external: Bool = false) -> String {
        let id = "rId\(rels.count + 10)"
        rels.append((id, type, target, external))
        return id
    }

    // MARK: Body

    mutating func bodyXML() throws -> String {
        var blocks = OfficeMarkdown.parse(spec.markdown)
        var out = ""

        // Heading levels: a lone leading `# Title` becomes the document title
        // and the rest move up one level, so `##` sections read as Heading 1.
        let h1Count = blocks.filter { if case .heading(1, _) = $0 { return true } else { return false } }.count
        var shift = 0
        var leadingTitle: String?
        if case .heading(1, let text)? = blocks.first, h1Count == 1 {
            leadingTitle = text
            blocks.removeFirst()
            shift = 1
        } else if h1Count == 0, blocks.contains(where: { if case .heading = $0 { return true } else { return false } }) {
            shift = (blocks.compactMap { if case .heading(let l, _) = $0 { return l } else { return nil } }.min() ?? 1) - 1
        }
        if let cover = spec.cover, let title = leadingTitle,
            OfficeMarkdown.plain(title).lowercased() == cover.title.lowercased()
        {
            leadingTitle = nil
        }

        // Headings first, for the table of contents.
        for block in blocks {
            guard case .heading(let level, let text) = block else { continue }
            let mapped = max(1, level - shift)
            headings.append((mapped, OfficeMarkdown.plain(text), "_Toc\(String(format: "%06d", headings.count + 1))"))
        }

        if let cover = spec.cover { out += coverXML(cover) }
        if let title = leadingTitle {
            out += paragraph(runs: runsXML(title), style: "Title")
        }
        if spec.tableOfContents && !headings.isEmpty { out += tocXML() }

        var headingIndex = 0
        var previousWasHeading = false
        for block in blocks {
            switch block {
            case .heading(let level, let text):
                let mapped = max(1, level - shift)
                let entry = headings[headingIndex]
                headingIndex += 1
                headingCount += 1
                let id = bookmarkId
                bookmarkId += 1
                out += "<w:p><w:pPr><w:pStyle w:val=\"Heading\(min(4, mapped))\"/></w:pPr>"
                    + "<w:bookmarkStart w:id=\"\(id)\" w:name=\"\(entry.bookmark)\"/>\(runsXML(text))<w:bookmarkEnd w:id=\"\(id)\"/></w:p>"
                previousWasHeading = true
                continue
            case .paragraph(let text):
                out += paragraph(runs: runsXML(text), style: nil)
            case .list(let items, let start):
                out += listXML(items, start: start)
            case .quote(let text):
                for line in text.components(separatedBy: "\n") where !line.isEmpty {
                    out += paragraph(runs: runsXML(line), style: "Quote")
                }
            case .callout(let kind, let text):
                out += calloutXML(kind: kind, text: text)
            case .code(let text):
                let lines = text.components(separatedBy: "\n")
                for (i, line) in lines.enumerated() {
                    let spacing = i == lines.count - 1 ? "<w:spacing w:after=\"200\"/>" : ""
                    out += "<w:p><w:pPr><w:pStyle w:val=\"CodeBlock\"/>\(spacing)</w:pPr>\(textRun(line.isEmpty ? " " : line))</w:p>"
                }
            case .table(let header, let aligns, let rows):
                out += tableXML(header: header, aligns: aligns, rows: rows)
            case .rule:
                out += "<w:p><w:pPr><w:pBdr><w:bottom w:val=\"single\" w:sz=\"6\" w:space=\"1\" w:color=\"\(theme.line)\"/></w:pBdr><w:spacing w:before=\"120\" w:after=\"240\"/></w:pPr></w:p>"
            case .pageBreak:
                out += "<w:p><w:r><w:br w:type=\"page\"/></w:r></w:p>"
            case .image(let alt, let path):
                out += imageXML(alt: alt, path: path)
            case .fenced(let kind, let body):
                out += try fencedXML(kind: kind, body: body)
            }
            previousWasHeading = false
        }
        _ = previousWasHeading
        if out.isEmpty { out = "<w:p/>" }
        return out
    }

    // MARK: Paragraphs and runs

    func paragraph(runs: String, style: String?, extra: String = "") -> String {
        let pPr = (style != nil || !extra.isEmpty) ? "<w:pPr>\(style.map { "<w:pStyle w:val=\"\($0)\"/>" } ?? "")\(extra)</w:pPr>" : ""
        return "<w:p>\(pPr)\(runs)</w:p>"
    }

    func textRun(_ text: String, rPr: String = "") -> String {
        let props = rPr.isEmpty ? "" : "<w:rPr>\(rPr)</w:rPr>"
        return "<w:r>\(props)<w:t xml:space=\"preserve\">\(OfficeXML.escape(text))</w:t></w:r>"
    }

    /// Inline Markdown → runs (and hyperlinks). `base` goes in every run's
    /// properties, in schema order around the run's own toggles.
    mutating func runsXML(_ text: String, bold: Bool = false, color: String? = nil, size: Int? = nil, font: String? = nil) -> String {
        var out = ""
        for run in OfficeMarkdown.runs(text) where !run.text.isEmpty {
            var rPr = ""
            if run.link != nil { rPr += "<w:rStyle w:val=\"Hyperlink\"/>" }
            if run.code {
                rPr += "<w:rFonts w:ascii=\"Menlo\" w:hAnsi=\"Menlo\" w:cs=\"Menlo\"/>"
            } else if let font {
                let f = OfficeXML.escape(font)
                rPr += "<w:rFonts w:ascii=\"\(f)\" w:hAnsi=\"\(f)\" w:cs=\"\(f)\"/>"
            }
            if bold || run.bold { rPr += "<w:b/><w:bCs/>" }
            if run.italic { rPr += "<w:i/><w:iCs/>" }
            if run.strike { rPr += "<w:strike/>" }
            if let color, run.link == nil { rPr += "<w:color w:val=\"\(color)\"/>" }
            if let size { rPr += "<w:sz w:val=\"\(size)\"/><w:szCs w:val=\"\(size)\"/>" }
            if run.code { rPr += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(theme.surface)\"/>" }
            let r = textRun(run.text, rPr: rPr)
            if let link = run.link, let url = URL(string: link), let scheme = url.scheme?.lowercased(),
                ["http", "https", "mailto"].contains(scheme)
            {
                let id = relationship("hyperlink", link, external: true)
                out += "<w:hyperlink r:id=\"\(id)\">\(r)</w:hyperlink>"
            } else {
                out += r
            }
        }
        return out
    }

    // MARK: Cover

    mutating func coverXML(_ cover: OfficeDocumentSpec.Cover) -> String {
        var out = "<w:p><w:pPr><w:spacing w:before=\"3400\" w:after=\"240\"/></w:pPr>"
        if let organization = cover.organization {
            out += textRun(organization.uppercased(), rPr: "<w:b/><w:caps/><w:color w:val=\"\(theme.accent)\"/><w:spacing w:val=\"30\"/><w:sz w:val=\"20\"/>")
        }
        out += "</w:p>"
        // The band: one shaded cell across the page.
        let heading = OfficeXML.escape(theme.headingFont)
        var cell =
            "<w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"240\"/></w:pPr>"
            + textRun("▬▬", rPr: "<w:color w:val=\"\(theme.accent)\"/><w:sz w:val=\"28\"/>") + "</w:p>"
        cell += "<w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"200\" w:line=\"240\" w:lineRule=\"auto\"/></w:pPr>"
            + runsXML(cover.title, bold: true, color: theme.onPrimary, size: 60, font: theme.headingFont) + "</w:p>"
        if let subtitle = cover.subtitle {
            cell += "<w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"0\"/></w:pPr>"
                + runsXML(subtitle, color: theme.onPrimaryMuted, size: 28) + "</w:p>"
        }
        _ = heading
        out +=
            "<w:tbl><w:tblPr><w:tblW w:w=\"5000\" w:type=\"pct\"/><w:tblBorders><w:top w:val=\"nil\"/><w:left w:val=\"nil\"/><w:bottom w:val=\"nil\"/><w:right w:val=\"nil\"/><w:insideH w:val=\"nil\"/><w:insideV w:val=\"nil\"/></w:tblBorders>"
            + "<w:tblLayout w:type=\"fixed\"/><w:tblCellMar><w:top w:w=\"600\" w:type=\"dxa\"/><w:left w:w=\"600\" w:type=\"dxa\"/><w:bottom w:w=\"600\" w:type=\"dxa\"/><w:right w:w=\"600\" w:type=\"dxa\"/></w:tblCellMar><w:tblLook w:val=\"0000\" w:firstRow=\"0\" w:lastRow=\"0\" w:firstColumn=\"0\" w:lastColumn=\"0\" w:noHBand=\"1\" w:noVBand=\"1\"/></w:tblPr>"
            + "<w:tblGrid><w:gridCol w:w=\"\(Twips.textWidth)\"/></w:tblGrid>"
            + "<w:tr><w:trPr><w:trHeight w:val=\"4200\" w:hRule=\"atLeast\"/></w:trPr><w:tc><w:tcPr><w:tcW w:w=\"\(Twips.textWidth)\" w:type=\"dxa\"/><w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(theme.primary)\"/><w:vAlign w:val=\"bottom\"/></w:tcPr>"
            + cell + "</w:tc></w:tr></w:tbl>"
        var details = ""
        if let author = cover.author {
            details += "<w:p><w:pPr><w:spacing w:before=\"480\" w:after=\"40\"/></w:pPr>" + runsXML(author, bold: true, size: 24) + "</w:p>"
        }
        if let date = cover.date {
            details += "<w:p><w:pPr><w:spacing w:before=\"\(cover.author == nil ? 480 : 0)\" w:after=\"0\"/></w:pPr>" + runsXML(date, color: theme.muted, size: 22) + "</w:p>"
        }
        out += details.isEmpty ? "<w:p/>" : details
        out += "<w:p><w:r><w:br w:type=\"page\"/></w:r></w:p>"
        return out
    }

    // MARK: Table of contents

    mutating func tocXML() -> String {
        var out = "<w:p><w:pPr><w:pStyle w:val=\"TOCHeading\"/></w:pPr>\(textRun("Indice"))</w:p>"
        let entries = headings.filter { $0.level <= 3 }
        for (i, entry) in entries.enumerated() {
            var p = "<w:p><w:pPr><w:pStyle w:val=\"TOC\(entry.level)\"/></w:pPr>"
            if i == 0 {
                p += "<w:r><w:fldChar w:fldCharType=\"begin\"/></w:r><w:r><w:instrText xml:space=\"preserve\"> TOC \\o \"1-3\" \\h \\z \\u </w:instrText></w:r><w:r><w:fldChar w:fldCharType=\"separate\"/></w:r>"
            }
            p += "<w:hyperlink w:anchor=\"\(entry.bookmark)\" w:history=\"1\">\(textRun(entry.text))</w:hyperlink>"
            if i == entries.count - 1 { p += "<w:r><w:fldChar w:fldCharType=\"end\"/></w:r>" }
            out += p + "</w:p>"
        }
        out += "<w:p><w:r><w:br w:type=\"page\"/></w:r></w:p>"
        return out
    }

    // MARK: Lists

    mutating func listXML(_ items: [OfficeMarkdown.ListItem], start: Int) -> String {
        var orderedNum: Int?
        var out = ""
        for (i, item) in items.enumerated() {
            let numId: Int
            if item.ordered {
                if orderedNum == nil {
                    orderedLists.append(item.level == 0 ? start : 1)
                    orderedNum = 1 + orderedLists.count
                }
                numId = orderedNum!
            } else {
                numId = 1
            }
            let last = i == items.count - 1
            let spacing = last ? "<w:spacing w:after=\"160\"/>" : ""
            out += "<w:p><w:pPr><w:pStyle w:val=\"ListParagraph\"/><w:numPr><w:ilvl w:val=\"\(item.level)\"/><w:numId w:val=\"\(numId)\"/></w:numPr>\(spacing)</w:pPr>"
                + runsXML(item.text) + "</w:p>"
        }
        return out
    }

    // MARK: Tables

    mutating func tableXML(header: [String], aligns: [OfficeMarkdown.Align], rows: [[String]]) -> String {
        tableCount += 1
        let columns = max(header.count, rows.map(\.count).max() ?? 0)
        guard columns > 0 else { return "" }
        var weights = (0..<columns).map { c -> Double in
            let lengths = ([header] + rows).map { c < $0.count ? OfficeMarkdown.plain($0[c]).count : 0 }
            return Double(min(48, max(5, lengths.max() ?? 5)))
        }
        let total = weights.reduce(0, +)
        weights = weights.map { $0 / total * Double(Twips.textWidth) }
        let widths = weights.map { Int($0.rounded()) }
        let numeric = (0..<columns).map { c in
            !rows.isEmpty && rows.allSatisfy { c >= $0.count || $0[c].isEmpty || SlideCanvas.looksNumeric($0[c]) }
        }
        let small = columns > 5 || rows.count > 15
        let size = small ? 17 : 19
        func align(_ c: Int) -> String {
            if c < aligns.count, aligns[c] != .left { return aligns[c] == .center ? "center" : "right" }
            return numeric[c] ? "right" : "left"
        }
        func row(_ cells: [String], header: Bool, band: Bool) -> String {
            var out = "<w:tr>" + (header ? "<w:trPr><w:tblHeader/></w:trPr>" : "<w:trPr><w:cantSplit/></w:trPr>")
            for c in 0..<columns {
                let text = c < cells.count ? cells[c] : ""
                let fill = header ? theme.primary : (band ? theme.surface : "FFFFFF")
                out += "<w:tc><w:tcPr><w:tcW w:w=\"\(widths[c])\" w:type=\"dxa\"/><w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(fill)\"/><w:vAlign w:val=\"center\"/></w:tcPr>"
                out += "<w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"0\" w:line=\"252\" w:lineRule=\"auto\"/><w:jc w:val=\"\(align(c))\"/></w:pPr>"
                out += runsXML(text, bold: header, color: header ? theme.onPrimary : nil, size: size) + "</w:p></w:tc>"
            }
            return out + "</w:tr>"
        }
        var out =
            "<w:tbl><w:tblPr><w:tblW w:w=\"5000\" w:type=\"pct\"/>"
            + "<w:tblBorders><w:top w:val=\"nil\"/><w:left w:val=\"nil\"/><w:bottom w:val=\"single\" w:sz=\"8\" w:space=\"0\" w:color=\"\(theme.line)\"/><w:right w:val=\"nil\"/>"
            + "<w:insideH w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"\(theme.line)\"/><w:insideV w:val=\"nil\"/></w:tblBorders>"
            + "<w:tblLayout w:type=\"fixed\"/><w:tblCellMar><w:top w:w=\"90\" w:type=\"dxa\"/><w:left w:w=\"130\" w:type=\"dxa\"/><w:bottom w:w=\"90\" w:type=\"dxa\"/><w:right w:w=\"130\" w:type=\"dxa\"/></w:tblCellMar>"
            + "<w:tblLook w:val=\"04A0\" w:firstRow=\"1\" w:lastRow=\"0\" w:firstColumn=\"0\" w:lastColumn=\"0\" w:noHBand=\"0\" w:noVBand=\"1\"/></w:tblPr>"
            + "<w:tblGrid>" + widths.map { "<w:gridCol w:w=\"\($0)\"/>" }.joined() + "</w:tblGrid>"
        if !header.allSatisfy(\.isEmpty) { out += row(header, header: true, band: false) }
        for (i, r) in rows.enumerated() { out += row(r, header: false, band: i % 2 == 1) }
        out += "</w:tbl>"
        // Air after the table.
        out += "<w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"120\"/></w:pPr></w:p>"
        return out
    }

    // MARK: Callouts

    mutating func calloutXML(kind: String, text: String) -> String {
        let (label, color): (String, String)
        switch kind {
        case "tip": (label, color) = ("Suggerimento", "3F7D5C")
        case "important": (label, color) = ("Importante", theme.accent)
        case "warning": (label, color) = ("Attenzione", "B7791F")
        default: (label, color) = ("Nota", theme.mark)
        }
        let fill = OfficeColor.mix(color, "FFFFFF", 0.9)
        var content = "<w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"60\"/></w:pPr>" + runsXML(label, bold: true, color: color, size: 20) + "</w:p>"
        let lines = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        for (i, line) in lines.enumerated() {
            content += "<w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"\(i == lines.count - 1 ? 0 : 80)\"/></w:pPr>" + runsXML(line) + "</w:p>"
        }
        if lines.isEmpty { content += "<w:p/>" }
        return "<w:tbl><w:tblPr><w:tblW w:w=\"5000\" w:type=\"pct\"/><w:tblBorders><w:top w:val=\"nil\"/><w:left w:val=\"single\" w:sz=\"24\" w:space=\"0\" w:color=\"\(color)\"/><w:bottom w:val=\"nil\"/><w:right w:val=\"nil\"/><w:insideH w:val=\"nil\"/><w:insideV w:val=\"nil\"/></w:tblBorders>"
            + "<w:tblLayout w:type=\"fixed\"/><w:tblCellMar><w:top w:w=\"140\" w:type=\"dxa\"/><w:left w:w=\"220\" w:type=\"dxa\"/><w:bottom w:w=\"140\" w:type=\"dxa\"/><w:right w:w=\"220\" w:type=\"dxa\"/></w:tblCellMar><w:tblLook w:val=\"0000\" w:firstRow=\"0\" w:lastRow=\"0\" w:firstColumn=\"0\" w:lastColumn=\"0\" w:noHBand=\"1\" w:noVBand=\"1\"/></w:tblPr>"
            + "<w:tblGrid><w:gridCol w:w=\"\(Twips.textWidth)\"/></w:tblGrid>"
            + "<w:tr><w:trPr><w:cantSplit/></w:trPr><w:tc><w:tcPr><w:tcW w:w=\"\(Twips.textWidth)\" w:type=\"dxa\"/><w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(fill)\"/></w:tcPr>\(content)</w:tc></w:tr></w:tbl>"
            + "<w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"120\"/></w:pPr></w:p>"
    }

    // MARK: Pictures and charts

    mutating func imageXML(alt: String, path: String) -> String {
        let image: OfficeImage
        switch loadImage(path) {
        case .success(let loaded): image = loaded
        case .failure(let error):
            warnings.append("\(error.message) The document was made without that picture.")
            return ""
        }
        let file: String
        if let existing = media.firstIndex(where: { $0.data == image.data }) {
            file = media[existing].path
        } else {
            file = "image\(media.count + 1).\(image.format)"
            media.append((file, image.data))
        }
        let relId = relationship("image", "media/\(file)")
        let maxWidth = Double(Twips.emu(Twips.textWidth))
        let maxHeight = 4.6 * 914_400
        // Small pictures keep their size at 144 dpi; large ones fit the column.
        var width = min(maxWidth, Double(image.pixelWidth) / 144 * 914_400)
        var height = width / image.aspect
        if height > maxHeight { height = maxHeight; width = height * image.aspect }
        let id = drawingId
        drawingId += 1
        let descr = OfficeXML.escape(alt.isEmpty ? URL(fileURLWithPath: path).lastPathComponent : alt)
        let drawing =
            "<w:r><w:drawing><wp:inline distT=\"0\" distB=\"0\" distL=\"0\" distR=\"0\"><wp:extent cx=\"\(Int(width))\" cy=\"\(Int(height))\"/><wp:effectExtent l=\"0\" t=\"0\" r=\"0\" b=\"0\"/>"
            + "<wp:docPr id=\"\(id)\" name=\"Immagine \(id)\" descr=\"\(descr)\"/><wp:cNvGraphicFramePr><a:graphicFrameLocks noChangeAspect=\"1\"/></wp:cNvGraphicFramePr>"
            + "<a:graphic><a:graphicData uri=\"http://schemas.openxmlformats.org/drawingml/2006/picture\"><pic:pic><pic:nvPicPr><pic:cNvPr id=\"\(id)\" name=\"\(OfficeXML.escape(file))\"/><pic:cNvPicPr/></pic:nvPicPr>"
            + "<pic:blipFill><a:blip r:embed=\"\(relId)\"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>"
            + "<pic:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"\(Int(width))\" cy=\"\(Int(height))\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></pic:spPr></pic:pic>"
            + "</a:graphicData></a:graphic></wp:inline></w:drawing></w:r>"
        var out = "<w:p><w:pPr><w:keepNext/><w:spacing w:before=\"120\" w:after=\"\(alt.isEmpty ? 240 : 80)\"/><w:jc w:val=\"center\"/></w:pPr>\(drawing)</w:p>"
        if !alt.isEmpty { out += paragraph(runs: runsXML(alt), style: "Caption") }
        return out
    }

    mutating func fencedXML(kind: String, body: String) throws -> String {
        guard let data = body.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) else {
            throw OfficeContentError(
                "The ```\(kind) block isn't valid JSON.", field: "content",
                expected: kind == "chart" ? OfficeChart.example : "[{\"value\": \"+24%\", \"label\": \"Ricavi\"}]")
        }
        if kind == "chart" {
            let chart = try OfficeChart.parse(json, field: "content (```chart block)")
            return chartXML(chart)
        }
        guard let list = json as? [Any] ?? (json as? [String: Any]).flatMap({ $0["items"] as? [Any] }) else {
            throw OfficeContentError(
                "A ```stats block is a JSON list such as [{\"value\": \"+24%\", \"label\": \"Ricavi\"}].", field: "content")
        }
        let items = list.compactMap { $0 as? [String: Any] }.prefix(5)
        return statsXML(Array(items))
    }

    mutating func chartXML(_ chart: OfficeChart) -> String {
        let index = charts.count + 1
        charts.append((index, chart.chartXML(theme: theme, workbookRelId: "rId1", scale: 0.85), (try? chart.workbookData()) ?? Data()))
        let relId = relationship("chart", "charts/chart\(index).xml")
        let width = Twips.emu(Twips.textWidth)
        let height = chart.kind == .pie || chart.kind == .doughnut ? Int(3.0 * 914_400) : Int(3.3 * 914_400)
        let id = drawingId
        drawingId += 1
        return "<w:p><w:pPr><w:spacing w:before=\"120\" w:after=\"240\"/><w:jc w:val=\"center\"/></w:pPr><w:r><w:drawing><wp:inline distT=\"0\" distB=\"0\" distL=\"0\" distR=\"0\">"
            + "<wp:extent cx=\"\(width)\" cy=\"\(height)\"/><wp:effectExtent l=\"0\" t=\"0\" r=\"0\" b=\"0\"/><wp:docPr id=\"\(id)\" name=\"Grafico \(id)\"/><wp:cNvGraphicFramePr/>"
            + "<a:graphic><a:graphicData uri=\"http://schemas.openxmlformats.org/drawingml/2006/chart\"><c:chart xmlns:c=\"http://schemas.openxmlformats.org/drawingml/2006/chart\" r:id=\"\(relId)\"/></a:graphicData></a:graphic>"
            + "</wp:inline></w:drawing></w:r></w:p>"
    }

    mutating func statsXML(_ items: [[String: Any]]) -> String {
        guard !items.isEmpty else { return "" }
        let width = Twips.textWidth / items.count
        func s(_ any: Any?) -> String? {
            if let str = any as? String, !str.isEmpty { return str }
            if let n = any as? NSNumber { return n.stringValue }
            return nil
        }
        var cells = ""
        for (i, item) in items.enumerated() {
            let left = i == 0 ? "<w:left w:val=\"nil\"/>" : "<w:left w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"\(theme.line)\"/>"
            cells += "<w:tc><w:tcPr><w:tcW w:w=\"\(width)\" w:type=\"dxa\"/><w:tcBorders><w:top w:val=\"nil\"/>\(left)<w:bottom w:val=\"nil\"/><w:right w:val=\"nil\"/></w:tcBorders></w:tcPr>"
            cells += "<w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"40\" w:line=\"240\" w:lineRule=\"auto\"/></w:pPr>"
                + runsXML(s(item["value"]) ?? "—", bold: true, color: theme.heading, size: items.count > 3 ? 40 : 48, font: theme.headingFont) + "</w:p>"
            cells += "<w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"20\"/></w:pPr>"
                + runsXML(s(item["label"]) ?? s(item["title"]) ?? "", bold: true, size: 19) + "</w:p>"
            if let text = s(item["text"]) {
                cells += "<w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"0\"/></w:pPr>" + runsXML(text, color: theme.muted, size: 17) + "</w:p>"
            }
            cells += "</w:tc>"
        }
        return "<w:tbl><w:tblPr><w:tblW w:w=\"5000\" w:type=\"pct\"/><w:tblBorders><w:top w:val=\"single\" w:sz=\"12\" w:space=\"0\" w:color=\"\(theme.accent)\"/><w:left w:val=\"nil\"/><w:bottom w:val=\"nil\"/><w:right w:val=\"nil\"/><w:insideH w:val=\"nil\"/><w:insideV w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"\(theme.line)\"/></w:tblBorders>"
            + "<w:tblLayout w:type=\"fixed\"/><w:tblCellMar><w:top w:w=\"200\" w:type=\"dxa\"/><w:left w:w=\"200\" w:type=\"dxa\"/><w:bottom w:w=\"120\" w:type=\"dxa\"/><w:right w:w=\"200\" w:type=\"dxa\"/></w:tblCellMar><w:tblLook w:val=\"0000\" w:firstRow=\"0\" w:lastRow=\"0\" w:firstColumn=\"0\" w:lastColumn=\"0\" w:noHBand=\"1\" w:noVBand=\"1\"/></w:tblPr>"
            + "<w:tblGrid>" + items.map { _ in "<w:gridCol w:w=\"\(width)\"/>" }.joined() + "</w:tblGrid>"
            + "<w:tr><w:trPr><w:cantSplit/></w:trPr>\(cells)</w:tr></w:tbl>"
            + "<w:p><w:pPr><w:spacing w:before=\"0\" w:after=\"160\"/></w:pPr></w:p>"
    }

    // MARK: Header and footer

    mutating func headerXML() -> String {
        let text = spec.headerText ?? spec.cover?.title ?? spec.title
        return "<w:hdr xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\">"
            + "<w:p><w:pPr><w:pStyle w:val=\"Header\"/><w:jc w:val=\"right\"/></w:pPr>\(textRun(OfficeMarkdown.plain(text)))</w:p></w:hdr>"
    }

    func footerXML() -> String {
        var p = "<w:p><w:pPr><w:pStyle w:val=\"Footer\"/><w:tabs><w:tab w:val=\"right\" w:pos=\"\(Twips.textWidth)\"/></w:tabs></w:pPr>"
        if let footer = spec.footerText { p += textRun(OfficeMarkdown.plain(footer)) }
        if spec.pageNumbers {
            p += "<w:r><w:tab/></w:r>"
                + "<w:r><w:rPr><w:b/><w:color w:val=\"\(theme.heading)\"/></w:rPr><w:fldChar w:fldCharType=\"begin\"/></w:r>"
                + "<w:r><w:rPr><w:b/><w:color w:val=\"\(theme.heading)\"/></w:rPr><w:instrText xml:space=\"preserve\"> PAGE </w:instrText></w:r>"
                + "<w:r><w:rPr><w:b/><w:color w:val=\"\(theme.heading)\"/></w:rPr><w:fldChar w:fldCharType=\"separate\"/></w:r>"
                + "<w:r><w:rPr><w:b/><w:color w:val=\"\(theme.heading)\"/></w:rPr><w:t>1</w:t></w:r>"
                + "<w:r><w:rPr><w:b/><w:color w:val=\"\(theme.heading)\"/></w:rPr><w:fldChar w:fldCharType=\"end\"/></w:r>"
        }
        return "<w:ftr xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\">\(p)</w:p></w:ftr>"
    }

    // MARK: Styles, numbering, settings

    func stylesXML() -> String {
        let body = OfficeXML.escape(theme.bodyFont)
        let head = OfficeXML.escape(theme.headingFont)
        func fonts(_ f: String) -> String { "<w:rFonts w:ascii=\"\(f)\" w:hAnsi=\"\(f)\" w:eastAsia=\"\(f)\" w:cs=\"\(f)\"/>" }
        func style(
            _ id: String, _ name: String, type: String = "paragraph", basedOn: String? = "Normal", next: String? = "Normal",
            pPr: String = "", rPr: String = "", extra: String = ""
        ) -> String {
            "<w:style w:type=\"\(type)\" w:styleId=\"\(id)\"><w:name w:val=\"\(name)\"/>"
                + (basedOn.map { "<w:basedOn w:val=\"\($0)\"/>" } ?? "") + (next.map { "<w:next w:val=\"\($0)\"/>" } ?? "")
                + "<w:uiPriority w:val=\"9\"/><w:qFormat/>\(extra)"
                + (pPr.isEmpty ? "" : "<w:pPr>\(pPr)</w:pPr>") + (rPr.isEmpty ? "" : "<w:rPr>\(rPr)</w:rPr>") + "</w:style>"
        }
        let tocTabs = "<w:tabs><w:tab w:val=\"right\" w:leader=\"dot\" w:pos=\"\(Twips.textWidth)\"/></w:tabs>"
        var styles = ""
        styles += "<w:style w:type=\"paragraph\" w:default=\"1\" w:styleId=\"Normal\"><w:name w:val=\"Normal\"/><w:qFormat/></w:style>"
        styles += "<w:style w:type=\"character\" w:default=\"1\" w:styleId=\"DefaultParagraphFont\"><w:name w:val=\"Default Paragraph Font\"/><w:uiPriority w:val=\"1\"/><w:semiHidden/><w:unhideWhenUsed/></w:style>"
        styles += "<w:style w:type=\"table\" w:default=\"1\" w:styleId=\"TableNormal\"><w:name w:val=\"Normal Table\"/><w:uiPriority w:val=\"99\"/><w:semiHidden/><w:unhideWhenUsed/><w:tblPr><w:tblInd w:w=\"0\" w:type=\"dxa\"/><w:tblCellMar><w:top w:w=\"0\" w:type=\"dxa\"/><w:left w:w=\"108\" w:type=\"dxa\"/><w:bottom w:w=\"0\" w:type=\"dxa\"/><w:right w:w=\"108\" w:type=\"dxa\"/></w:tblCellMar></w:tblPr></w:style>"
        styles += "<w:style w:type=\"numbering\" w:default=\"1\" w:styleId=\"NoList\"><w:name w:val=\"No List\"/><w:uiPriority w:val=\"99\"/><w:semiHidden/><w:unhideWhenUsed/></w:style>"
        styles += style(
            "Title", "Title", pPr: "<w:pBdr><w:bottom w:val=\"single\" w:sz=\"12\" w:space=\"8\" w:color=\"\(theme.accent)\"/></w:pBdr><w:spacing w:before=\"0\" w:after=\"360\" w:line=\"240\" w:lineRule=\"auto\"/><w:contextualSpacing/>",
            rPr: "\(fonts(head))<w:b/><w:bCs/><w:color w:val=\"\(theme.heading)\"/><w:kern w:val=\"28\"/><w:sz w:val=\"56\"/><w:szCs w:val=\"56\"/>")
        styles += style(
            "Subtitle", "Subtitle", pPr: "<w:spacing w:before=\"0\" w:after=\"360\"/>",
            rPr: "<w:color w:val=\"\(theme.muted)\"/><w:sz w:val=\"28\"/><w:szCs w:val=\"28\"/>")
        let headingSpecs: [(Int, Int, Int, Int, String, Bool)] = [
            (1, 36, 480, 160, theme.heading, false), (2, 28, 360, 120, theme.heading, false),
            (3, 24, 280, 80, theme.text, false), (4, 22, 240, 60, theme.muted, true),
        ]
        for (level, size, before, after, color, italic) in headingSpecs {
            let border = level == 1 ? "<w:pBdr><w:bottom w:val=\"single\" w:sz=\"4\" w:space=\"4\" w:color=\"\(theme.line)\"/></w:pBdr>" : ""
            styles += style(
                "Heading\(level)", "heading \(level)",
                pPr: "<w:keepNext/><w:keepLines/>\(border)<w:spacing w:before=\"\(before)\" w:after=\"\(after)\" w:line=\"264\" w:lineRule=\"auto\"/><w:outlineLvl w:val=\"\(level - 1)\"/>",
                rPr: "\(fonts(head))<w:b/><w:bCs/>\(italic ? "<w:i/>" : "")<w:color w:val=\"\(color)\"/><w:sz w:val=\"\(size)\"/><w:szCs w:val=\"\(size)\"/>")
        }
        styles += style(
            "TOCHeading", "TOC Heading", pPr: "<w:keepNext/><w:spacing w:before=\"0\" w:after=\"240\"/>",
            rPr: "\(fonts(head))<w:b/><w:bCs/><w:color w:val=\"\(theme.heading)\"/><w:sz w:val=\"36\"/><w:szCs w:val=\"36\"/>")
        styles += style("TOC1", "toc 1", pPr: "\(tocTabs)<w:spacing w:before=\"160\" w:after=\"60\"/>", rPr: "<w:b/><w:bCs/>")
        styles += style("TOC2", "toc 2", pPr: "\(tocTabs)<w:spacing w:before=\"0\" w:after=\"60\"/><w:ind w:left=\"284\"/>")
        styles += style("TOC3", "toc 3", pPr: "\(tocTabs)<w:spacing w:before=\"0\" w:after=\"60\"/><w:ind w:left=\"567\"/>", rPr: "<w:color w:val=\"\(theme.muted)\"/>")
        styles += style("ListParagraph", "List Paragraph", pPr: "<w:spacing w:before=\"0\" w:after=\"80\"/><w:ind w:left=\"720\"/>")
        styles += style(
            "Quote", "Quote",
            pPr: "<w:pBdr><w:left w:val=\"single\" w:sz=\"18\" w:space=\"12\" w:color=\"\(theme.accent)\"/></w:pBdr><w:spacing w:before=\"120\" w:after=\"120\"/><w:ind w:left=\"340\" w:right=\"340\"/>",
            rPr: "<w:i/><w:iCs/><w:color w:val=\"\(theme.muted)\"/><w:sz w:val=\"23\"/><w:szCs w:val=\"23\"/>")
        styles += style(
            "Caption", "caption", pPr: "<w:spacing w:before=\"0\" w:after=\"280\"/><w:jc w:val=\"center\"/>",
            rPr: "<w:i/><w:iCs/><w:color w:val=\"\(theme.muted)\"/><w:sz w:val=\"18\"/><w:szCs w:val=\"18\"/>")
        styles += style(
            "CodeBlock", "Code Block", pPr: "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(theme.surface)\"/><w:spacing w:before=\"0\" w:after=\"0\" w:line=\"240\" w:lineRule=\"auto\"/><w:ind w:left=\"113\" w:right=\"113\"/>",
            rPr: "\(fonts("Menlo"))<w:sz w:val=\"18\"/><w:szCs w:val=\"18\"/>")
        styles += style(
            "Header", "header", pPr: "<w:pBdr><w:bottom w:val=\"single\" w:sz=\"4\" w:space=\"6\" w:color=\"\(theme.line)\"/></w:pBdr><w:spacing w:before=\"0\" w:after=\"0\"/>",
            rPr: "<w:color w:val=\"\(theme.muted)\"/><w:sz w:val=\"17\"/><w:szCs w:val=\"17\"/>")
        styles += style(
            "Footer", "footer", pPr: "<w:spacing w:before=\"0\" w:after=\"0\"/>",
            rPr: "<w:color w:val=\"\(theme.muted)\"/><w:sz w:val=\"17\"/><w:szCs w:val=\"17\"/>")
        styles += "<w:style w:type=\"character\" w:styleId=\"Hyperlink\"><w:name w:val=\"Hyperlink\"/><w:basedOn w:val=\"DefaultParagraphFont\"/><w:uiPriority w:val=\"99\"/><w:unhideWhenUsed/><w:rPr><w:color w:val=\"\(theme.mark)\"/><w:u w:val=\"single\"/></w:rPr></w:style>"
        return "<w:styles xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\">"
            + "<w:docDefaults><w:rPrDefault><w:rPr>\(fonts(body))<w:color w:val=\"\(theme.text)\"/><w:sz w:val=\"21\"/><w:szCs w:val=\"21\"/><w:lang w:val=\"it-IT\" w:eastAsia=\"en-US\" w:bidi=\"ar-SA\"/></w:rPr></w:rPrDefault>"
            + "<w:pPrDefault><w:pPr><w:spacing w:after=\"140\" w:line=\"288\" w:lineRule=\"auto\"/></w:pPr></w:pPrDefault></w:docDefaults>"
            + styles + "</w:styles>"
    }

    func numberingXML() -> String {
        func level(_ ilvl: Int, format: String, text: String, color: String?, font: String?) -> String {
            let left = 360 + ilvl * 360
            let rPr = (font.map { "<w:rFonts w:ascii=\"\($0)\" w:hAnsi=\"\($0)\" w:hint=\"default\"/>" } ?? "")
                + (color.map { "<w:color w:val=\"\($0)\"/>" } ?? "")
            return "<w:lvl w:ilvl=\"\(ilvl)\"><w:start w:val=\"1\"/><w:numFmt w:val=\"\(format)\"/><w:lvlText w:val=\"\(OfficeXML.escape(text))\"/><w:lvlJc w:val=\"left\"/>"
                + "<w:pPr><w:ind w:left=\"\(left)\" w:hanging=\"284\"/></w:pPr>" + (rPr.isEmpty ? "" : "<w:rPr>\(rPr)</w:rPr>") + "</w:lvl>"
        }
        let bulletChars = ["●", "–", "▪", "●", "–", "▪", "●", "–", "▪"]
        let bullets = (0..<9).map {
            level($0, format: "bullet", text: bulletChars[$0], color: $0 == 0 ? theme.accent : theme.muted, font: "Arial")
        }.joined()
        let formats = ["decimal", "lowerLetter", "lowerRoman", "decimal", "lowerLetter", "lowerRoman", "decimal", "lowerLetter", "lowerRoman"]
        let decimal = (0..<9).map {
            level($0, format: formats[$0], text: "%\($0 + 1).", color: $0 == 0 ? theme.heading : nil, font: nil)
        }.joined()
        var nums = "<w:num w:numId=\"1\"><w:abstractNumId w:val=\"0\"/></w:num>"
        for (i, start) in orderedLists.enumerated() {
            nums += "<w:num w:numId=\"\(i + 2)\"><w:abstractNumId w:val=\"1\"/><w:lvlOverride w:ilvl=\"0\"><w:startOverride w:val=\"\(start)\"/></w:lvlOverride></w:num>"
        }
        return "<w:numbering xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\">"
            + "<w:abstractNum w:abstractNumId=\"0\"><w:multiLevelType w:val=\"hybridMultilevel\"/>\(bullets)</w:abstractNum>"
            + "<w:abstractNum w:abstractNumId=\"1\"><w:multiLevelType w:val=\"hybridMultilevel\"/>\(decimal)</w:abstractNum>"
            + nums + "</w:numbering>"
    }

    func settingsXML() -> String {
        "<w:settings xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\">"
            + "<w:zoom w:percent=\"100\"/><w:defaultTabStop w:val=\"708\"/><w:characterSpacingControl w:val=\"doNotCompress\"/>"
            + (spec.tableOfContents && !headings.isEmpty ? "<w:updateFields w:val=\"true\"/>" : "")
            + "<w:compat><w:compatSetting w:name=\"compatibilityMode\" w:uri=\"http://schemas.microsoft.com/office/word\" w:val=\"15\"/></w:compat>"
            + "</w:settings>"
    }
}
