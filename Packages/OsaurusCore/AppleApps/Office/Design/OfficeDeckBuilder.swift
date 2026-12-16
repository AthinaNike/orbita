//
//  OfficeDeckBuilder.swift
//  osaurus
//
//  Writes an `OfficeDeck` as a 16:9 .pptx with designed layouts: theme
//  colours and fonts in the package theme (so PowerPoint's own pickers
//  match), real title placeholders (outline view, accessibility), shapes,
//  vector icons, cropped pictures, styled tables, native charts with their
//  data and speaker notes. No template file: every part is generated, and
//  the result opens in PowerPoint, Keynote and LibreOffice.
//

import Foundation

enum OfficeDeckBuilder {
    // Slide size: 13.333 × 7.5 in.
    static let slideWidth = 13.333
    static let slideHeight = 7.5
    static let margin = 0.6

    private static let pNS = "http://schemas.openxmlformats.org/presentationml/2006/main"
    private static let aNS = "http://schemas.openxmlformats.org/drawingml/2006/main"
    private static let rNS = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private static let relsNS = "http://schemas.openxmlformats.org/package/2006/relationships"
    private static let relBase = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
    private static let ctBase = "application/vnd.openxmlformats-officedocument.presentationml."

    // MARK: - Package

    static func build(_ deck: OfficeDeck, title: String) throws -> Data {
        var zip = ZipArchiveWriter()
        func add(_ path: String, _ xml: String) throws {
            try zip.add(path: path, data: Data((OfficeXML.header + xml).utf8))
        }
        let theme = deck.theme
        var media: [(path: String, data: Data)] = []
        var charts: [(index: Int, xml: String, workbook: Data)] = []
        var slideParts: [(xml: String, rels: String, notes: String?)] = []
        var sectionNumber = 0

        for (index, slide) in deck.slides.enumerated() {
            if slide.layout == .section { sectionNumber += 1 }
            var canvas = SlideCanvas(theme: theme, slideNumber: index + 1, footer: deck.footer)
            canvas.mediaOffset = media.count
            canvas.chartOffset = charts.count
            SlideLayouts.render(slide, on: &canvas, sectionNumber: sectionNumber)
            media += canvas.media
            for chart in canvas.charts {
                charts.append((chart.index, chart.chart.chartXML(theme: theme, workbookRelId: "rId1"), try chart.chart.workbookData()))
            }
            let notesTarget = slide.notes.map { _ in "../notesSlides/notesSlide\(index + 1).xml" }
            slideParts.append((canvas.slideXML(), canvas.relsXML(notesTarget: notesTarget), slide.notes))
        }

        let hasNotes = slideParts.contains { $0.notes != nil }
        var overrides = slideParts.indices.map {
            "<Override PartName=\"/ppt/slides/slide\($0 + 1).xml\" ContentType=\"\(ctBase)slide+xml\"/>"
        }.joined()
        overrides += charts.map {
            "<Override PartName=\"/ppt/charts/chart\($0.index).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.drawingml.chart+xml\"/>"
        }.joined()
        for (i, part) in slideParts.enumerated() where part.notes != nil {
            overrides += "<Override PartName=\"/ppt/notesSlides/notesSlide\(i + 1).xml\" ContentType=\"\(ctBase)notesSlide+xml\"/>"
        }
        if hasNotes {
            overrides += "<Override PartName=\"/ppt/notesMasters/notesMaster1.xml\" ContentType=\"\(ctBase)notesMaster+xml\"/>"
            overrides += "<Override PartName=\"/ppt/theme/theme2.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.theme+xml\"/>"
        }
        try add(
            "[Content_Types].xml",
            "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
                + "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
                + "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
                + "<Default Extension=\"png\" ContentType=\"image/png\"/>"
                + "<Default Extension=\"jpeg\" ContentType=\"image/jpeg\"/>"
                + "<Default Extension=\"xlsx\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet\"/>"
                + "<Override PartName=\"/ppt/presentation.xml\" ContentType=\"\(ctBase)presentation.main+xml\"/>"
                + "<Override PartName=\"/ppt/slideMasters/slideMaster1.xml\" ContentType=\"\(ctBase)slideMaster+xml\"/>"
                + "<Override PartName=\"/ppt/slideLayouts/slideLayout1.xml\" ContentType=\"\(ctBase)slideLayout+xml\"/>"
                + "<Override PartName=\"/ppt/slideLayouts/slideLayout2.xml\" ContentType=\"\(ctBase)slideLayout+xml\"/>"
                + "<Override PartName=\"/ppt/theme/theme1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.theme+xml\"/>"
                + "<Override PartName=\"/ppt/presProps.xml\" ContentType=\"\(ctBase)presProps+xml\"/>"
                + "<Override PartName=\"/ppt/tableStyles.xml\" ContentType=\"\(ctBase)tableStyles+xml\"/>"
                + overrides
                + "<Override PartName=\"/docProps/core.xml\" ContentType=\"application/vnd.openxmlformats-package.core-properties+xml\"/>"
                + "<Override PartName=\"/docProps/app.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.extended-properties+xml\"/>"
                + "</Types>")
        try add(
            "_rels/.rels",
            "<Relationships xmlns=\"\(relsNS)\">"
                + "<Relationship Id=\"rId1\" Type=\"\(relBase)officeDocument\" Target=\"ppt/presentation.xml\"/>"
                + "<Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties\" Target=\"docProps/core.xml\"/>"
                + "<Relationship Id=\"rId3\" Type=\"\(relBase)extended-properties\" Target=\"docProps/app.xml\"/>"
                + "</Relationships>")
        try add("docProps/core.xml", corePropertiesXML(title: title))
        try add(
            "docProps/app.xml",
            "<Properties xmlns=\"http://schemas.openxmlformats.org/officeDocument/2006/extended-properties\">"
                + "<Application>ORBITA</Application><PresentationFormat>Widescreen</PresentationFormat><Slides>\(slideParts.count)</Slides></Properties>"
        )

        let slideIds = slideParts.indices.map { "<p:sldId id=\"\(256 + $0)\" r:id=\"rId\(10 + $0)\"/>" }.joined()
        try add(
            "ppt/presentation.xml",
            "<p:presentation xmlns:a=\"\(aNS)\" xmlns:r=\"\(rNS)\" xmlns:p=\"\(pNS)\" saveSubsetFonts=\"1\">"
                + "<p:sldMasterIdLst><p:sldMasterId id=\"2147483648\" r:id=\"rId1\"/></p:sldMasterIdLst>"
                + (hasNotes ? "<p:notesMasterIdLst><p:notesMasterId r:id=\"rId5\"/></p:notesMasterIdLst>" : "")
                + "<p:sldIdLst>\(slideIds)</p:sldIdLst>"
                + "<p:sldSz cx=\"\(OfficeXML.emu(slideWidth))\" cy=\"\(OfficeXML.emu(slideHeight))\"/><p:notesSz cx=\"6858000\" cy=\"9144000\"/>"
                + "</p:presentation>")
        let slideRels = slideParts.indices.map {
            "<Relationship Id=\"rId\(10 + $0)\" Type=\"\(relBase)slide\" Target=\"slides/slide\($0 + 1).xml\"/>"
        }.joined()
        try add(
            "ppt/_rels/presentation.xml.rels",
            "<Relationships xmlns=\"\(relsNS)\">"
                + "<Relationship Id=\"rId1\" Type=\"\(relBase)slideMaster\" Target=\"slideMasters/slideMaster1.xml\"/>"
                + "<Relationship Id=\"rId2\" Type=\"\(relBase)theme\" Target=\"theme/theme1.xml\"/>"
                + "<Relationship Id=\"rId3\" Type=\"\(relBase)presProps\" Target=\"presProps.xml\"/>"
                + "<Relationship Id=\"rId4\" Type=\"\(relBase)tableStyles\" Target=\"tableStyles.xml\"/>"
                + (hasNotes ? "<Relationship Id=\"rId5\" Type=\"\(relBase)notesMaster\" Target=\"notesMasters/notesMaster1.xml\"/>" : "")
                + slideRels
                + "</Relationships>")
        try add("ppt/presProps.xml", "<p:presentationPr xmlns:a=\"\(aNS)\" xmlns:r=\"\(rNS)\" xmlns:p=\"\(pNS)\"/>")
        try add("ppt/tableStyles.xml", "<a:tblStyleLst xmlns:a=\"\(aNS)\" def=\"{5C22544A-7EE6-4342-B048-85BDC9FD1C3A}\"/>")
        try add("ppt/theme/theme1.xml", themeXML(theme))
        try add("ppt/slideMasters/slideMaster1.xml", masterXML(theme))
        try add(
            "ppt/slideMasters/_rels/slideMaster1.xml.rels",
            "<Relationships xmlns=\"\(relsNS)\">"
                + "<Relationship Id=\"rId1\" Type=\"\(relBase)slideLayout\" Target=\"../slideLayouts/slideLayout1.xml\"/>"
                + "<Relationship Id=\"rId2\" Type=\"\(relBase)slideLayout\" Target=\"../slideLayouts/slideLayout2.xml\"/>"
                + "<Relationship Id=\"rId3\" Type=\"\(relBase)theme\" Target=\"../theme/theme1.xml\"/>"
                + "</Relationships>")
        let layoutRels =
            "<Relationships xmlns=\"\(relsNS)\"><Relationship Id=\"rId1\" Type=\"\(relBase)slideMaster\" Target=\"../slideMasters/slideMaster1.xml\"/></Relationships>"
        try add("ppt/slideLayouts/slideLayout1.xml", layoutXML(type: "title", name: "Title Slide"))
        try add("ppt/slideLayouts/_rels/slideLayout1.xml.rels", layoutRels)
        try add("ppt/slideLayouts/slideLayout2.xml", layoutXML(type: "titleOnly", name: "Title Only"))
        try add("ppt/slideLayouts/_rels/slideLayout2.xml.rels", layoutRels)

        for (i, part) in slideParts.enumerated() {
            try add("ppt/slides/slide\(i + 1).xml", part.xml)
            try add("ppt/slides/_rels/slide\(i + 1).xml.rels", part.rels)
            if let notes = part.notes {
                try add("ppt/notesSlides/notesSlide\(i + 1).xml", notesSlideXML(notes))
                try add(
                    "ppt/notesSlides/_rels/notesSlide\(i + 1).xml.rels",
                    "<Relationships xmlns=\"\(relsNS)\">"
                        + "<Relationship Id=\"rId1\" Type=\"\(relBase)notesMaster\" Target=\"../notesMasters/notesMaster1.xml\"/>"
                        + "<Relationship Id=\"rId2\" Type=\"\(relBase)slide\" Target=\"../slides/slide\(i + 1).xml\"/>"
                        + "</Relationships>")
            }
        }
        if hasNotes {
            try add("ppt/notesMasters/notesMaster1.xml", notesMasterXML)
            try add(
                "ppt/notesMasters/_rels/notesMaster1.xml.rels",
                "<Relationships xmlns=\"\(relsNS)\"><Relationship Id=\"rId1\" Type=\"\(relBase)theme\" Target=\"../theme/theme2.xml\"/></Relationships>"
            )
            try add("ppt/theme/theme2.xml", themeXML(theme))
        }
        for item in media {
            try zip.add(path: "ppt/media/\(item.path)", data: item.data, compress: false)
        }
        for chart in charts {
            try add("ppt/charts/chart\(chart.index).xml", String(chart.xml.dropFirst(OfficeXML.header.count)))
            try add(
                "ppt/charts/_rels/chart\(chart.index).xml.rels",
                "<Relationships xmlns=\"\(relsNS)\"><Relationship Id=\"rId1\" Type=\"\(relBase)package\" Target=\"../embeddings/Microsoft_Excel_Worksheet\(chart.index).xlsx\"/></Relationships>"
            )
            try zip.add(path: "ppt/embeddings/Microsoft_Excel_Worksheet\(chart.index).xlsx", data: chart.workbook, compress: false)
        }
        return try zip.finalize()
    }

    static func corePropertiesXML(title: String) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let now = formatter.string(from: Date())
        return "<cp:coreProperties xmlns:cp=\"http://schemas.openxmlformats.org/package/2006/metadata/core-properties\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:dcterms=\"http://purl.org/dc/terms/\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\">"
            + "<dc:title>\(OfficeXML.escape(title))</dc:title><dc:creator>ORBITA</dc:creator>"
            + "<dcterms:created xsi:type=\"dcterms:W3CDTF\">\(now)</dcterms:created><dcterms:modified xsi:type=\"dcterms:W3CDTF\">\(now)</dcterms:modified>"
            + "</cp:coreProperties>"
    }

    // MARK: - Master, layouts, theme

    static let emptyGroup =
        "<p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>"
        + "<p:grpSpPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"0\" cy=\"0\"/><a:chOff x=\"0\" y=\"0\"/><a:chExt cx=\"0\" cy=\"0\"/></a:xfrm></p:grpSpPr>"

    private static func placeholderXML(id: Int, name: String, type: String, idx: Int?, frame: (Double, Double, Double, Double)) -> String {
        let idxAttr = idx.map { " idx=\"\($0)\"" } ?? ""
        return "<p:sp><p:nvSpPr><p:cNvPr id=\"\(id)\" name=\"\(name)\"/><p:cNvSpPr><a:spLocks noGrp=\"1\"/></p:cNvSpPr><p:nvPr><p:ph type=\"\(type)\"\(idxAttr)/></p:nvPr></p:nvSpPr>"
            + "<p:spPr><a:xfrm><a:off x=\"\(OfficeXML.emu(frame.0))\" y=\"\(OfficeXML.emu(frame.1))\"/><a:ext cx=\"\(OfficeXML.emu(frame.2))\" cy=\"\(OfficeXML.emu(frame.3))\"/></a:xfrm></p:spPr>"
            + "<p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:endParaRPr lang=\"it-IT\"/></a:p></p:txBody></p:sp>"
    }

    private static func layoutXML(type: String, name: String) -> String {
        let shapes: String
        if type == "title" {
            shapes = placeholderXML(id: 2, name: "Title 1", type: "ctrTitle", idx: nil, frame: (0.8, 2.5, 9, 1.9))
                + placeholderXML(id: 3, name: "Subtitle 2", type: "subTitle", idx: 1, frame: (0.8, 4.5, 9, 1))
        } else {
            shapes = placeholderXML(id: 2, name: "Title 1", type: "title", idx: nil, frame: (margin, 0.45, 12.1, 0.95))
        }
        return "<p:sldLayout xmlns:a=\"\(aNS)\" xmlns:r=\"\(rNS)\" xmlns:p=\"\(pNS)\" type=\"\(type)\" preserve=\"1\">"
            + "<p:cSld name=\"\(name)\"><p:spTree>\(emptyGroup)\(shapes)</p:spTree></p:cSld>"
            + "<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>"
    }

    private static func masterXML(_ theme: OfficeTheme) -> String {
        let shapes =
            placeholderXML(id: 2, name: "Title Placeholder 1", type: "title", idx: nil, frame: (margin, 0.45, 12.1, 0.95))
            + placeholderXML(id: 3, name: "Text Placeholder 2", type: "body", idx: 1, frame: (margin, 1.85, 12.1, 4.9))
        func level(_ n: Int, size: Int) -> String {
            let margin = 285750 + n * 342900
            return "<a:lvl\(n + 1)pPr marL=\"\(margin)\" indent=\"-285750\" algn=\"l\"><a:lnSpc><a:spcPct val=\"110000\"/></a:lnSpc>"
                + "<a:spcBef><a:spcPts val=\"\(n == 0 ? 1000 : 500)\"/></a:spcBef><a:buClr><a:schemeClr val=\"accent2\"/></a:buClr><a:buFont typeface=\"Arial\"/><a:buChar char=\"•\"/>"
                + "<a:defRPr sz=\"\(size)\" kern=\"1200\"><a:solidFill><a:schemeClr val=\"tx1\"/></a:solidFill><a:latin typeface=\"+mn-lt\"/><a:ea typeface=\"+mn-ea\"/><a:cs typeface=\"+mn-cs\"/></a:defRPr></a:lvl\(n + 1)pPr>"
        }
        let bodyLevels = [2000, 1800, 1600, 1400, 1400].enumerated().map { level($0.offset, size: $0.element) }.joined()
        return "<p:sldMaster xmlns:a=\"\(aNS)\" xmlns:r=\"\(rNS)\" xmlns:p=\"\(pNS)\">"
            + "<p:cSld><p:bg><p:bgPr><a:solidFill><a:srgbClr val=\"\(theme.background)\"/></a:solidFill><a:effectLst/></p:bgPr></p:bg><p:spTree>\(emptyGroup)\(shapes)</p:spTree></p:cSld>"
            + "<p:clrMap bg1=\"lt1\" tx1=\"dk1\" bg2=\"lt2\" tx2=\"dk2\" accent1=\"accent1\" accent2=\"accent2\" accent3=\"accent3\" accent4=\"accent4\" accent5=\"accent5\" accent6=\"accent6\" hlink=\"hlink\" folHlink=\"folHlink\"/>"
            + "<p:sldLayoutIdLst><p:sldLayoutId id=\"2147483649\" r:id=\"rId1\"/><p:sldLayoutId id=\"2147483650\" r:id=\"rId2\"/></p:sldLayoutIdLst>"
            + "<p:txStyles>"
            + "<p:titleStyle><a:lvl1pPr algn=\"l\"><a:lnSpc><a:spcPct val=\"95000\"/></a:lnSpc><a:buNone/><a:defRPr sz=\"3000\" b=\"1\" kern=\"1200\"><a:solidFill><a:schemeClr val=\"tx2\"/></a:solidFill><a:latin typeface=\"+mj-lt\"/><a:ea typeface=\"+mj-ea\"/><a:cs typeface=\"+mj-cs\"/></a:defRPr></a:lvl1pPr></p:titleStyle>"
            + "<p:bodyStyle>\(bodyLevels)</p:bodyStyle>"
            + "<p:otherStyle><a:lvl1pPr><a:defRPr sz=\"1800\" kern=\"1200\"><a:solidFill><a:schemeClr val=\"tx1\"/></a:solidFill><a:latin typeface=\"+mn-lt\"/></a:defRPr></a:lvl1pPr></p:otherStyle>"
            + "</p:txStyles></p:sldMaster>"
    }

    static func themeXML(_ theme: OfficeTheme) -> String {
        func srgb(_ hex: String) -> String { "<a:srgbClr val=\"\(hex)\"/>" }
        let c = theme.chartColors + theme.chartColors
        let colors =
            "<a:dk1>\(srgb(theme.text))</a:dk1><a:lt1>\(srgb(theme.background))</a:lt1>"
            + "<a:dk2>\(srgb(theme.heading))</a:dk2><a:lt2>\(srgb(theme.surface))</a:lt2>"
            + "<a:accent1>\(srgb(theme.primary))</a:accent1><a:accent2>\(srgb(theme.accent))</a:accent2><a:accent3>\(srgb(c[2]))</a:accent3>"
            + "<a:accent4>\(srgb(c[3]))</a:accent4><a:accent5>\(srgb(c[4]))</a:accent5><a:accent6>\(srgb(c[5]))</a:accent6>"
            + "<a:hlink>\(srgb(theme.accent))</a:hlink><a:folHlink>\(srgb(theme.muted))</a:folHlink>"
        let fonts =
            "<a:majorFont><a:latin typeface=\"\(OfficeXML.escape(theme.headingFont))\"/><a:ea typeface=\"\"/><a:cs typeface=\"\"/></a:majorFont>"
            + "<a:minorFont><a:latin typeface=\"\(OfficeXML.escape(theme.bodyFont))\"/><a:ea typeface=\"\"/><a:cs typeface=\"\"/></a:minorFont>"
        let solid = "<a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill>"
        let line = "<a:ln w=\"6350\" cap=\"flat\" cmpd=\"sng\" algn=\"ctr\">\(solid)<a:prstDash val=\"solid\"/><a:miter lim=\"800000\"/></a:ln>"
        let format =
            "<a:fillStyleLst>\(solid)\(solid)\(solid)</a:fillStyleLst>"
            + "<a:lnStyleLst>\(line)\(line)\(line)</a:lnStyleLst>"
            + "<a:effectStyleLst><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle></a:effectStyleLst>"
            + "<a:bgFillStyleLst>\(solid)\(solid)\(solid)</a:bgFillStyleLst>"
        let name = "ORBITA \(theme.name.capitalized)"
        return "<a:theme xmlns:a=\"\(aNS)\" name=\"\(OfficeXML.escape(name))\"><a:themeElements>"
            + "<a:clrScheme name=\"\(OfficeXML.escape(name))\">\(colors)</a:clrScheme>"
            + "<a:fontScheme name=\"\(OfficeXML.escape(name))\">\(fonts)</a:fontScheme>"
            + "<a:fmtScheme name=\"\(OfficeXML.escape(name))\">\(format)</a:fmtScheme>"
            + "</a:themeElements><a:objectDefaults/><a:extraClrSchemeLst/></a:theme>"
    }

    private static var notesMasterXML: String {
        "<p:notesMaster xmlns:a=\"\(aNS)\" xmlns:r=\"\(rNS)\" xmlns:p=\"\(pNS)\"><p:cSld><p:bg><p:bgRef idx=\"1001\"><a:schemeClr val=\"bg1\"/></p:bgRef></p:bg><p:spTree>\(emptyGroup)"
            + "<p:sp><p:nvSpPr><p:cNvPr id=\"2\" name=\"Slide Image Placeholder 1\"/><p:cNvSpPr><a:spLocks noGrp=\"1\" noRot=\"1\" noChangeAspect=\"1\"/></p:cNvSpPr><p:nvPr><p:ph type=\"sldImg\" idx=\"2\"/></p:nvPr></p:nvSpPr>"
            + "<p:spPr><a:xfrm><a:off x=\"685800\" y=\"1143000\"/><a:ext cx=\"5486400\" cy=\"3086100\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom><a:noFill/><a:ln w=\"12700\"><a:solidFill><a:prstClr val=\"black\"/></a:solidFill></a:ln></p:spPr></p:sp>"
            + "<p:sp><p:nvSpPr><p:cNvPr id=\"3\" name=\"Notes Placeholder 2\"/><p:cNvSpPr><a:spLocks noGrp=\"1\"/></p:cNvSpPr><p:nvPr><p:ph type=\"body\" sz=\"quarter\" idx=\"3\"/></p:nvPr></p:nvSpPr>"
            + "<p:spPr><a:xfrm><a:off x=\"685800\" y=\"4400550\"/><a:ext cx=\"5486400\" cy=\"3600450\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></p:spPr>"
            + "<p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:endParaRPr lang=\"it-IT\"/></a:p></p:txBody></p:sp>"
            + "</p:spTree></p:cSld>"
            + "<p:clrMap bg1=\"lt1\" tx1=\"dk1\" bg2=\"lt2\" tx2=\"dk2\" accent1=\"accent1\" accent2=\"accent2\" accent3=\"accent3\" accent4=\"accent4\" accent5=\"accent5\" accent6=\"accent6\" hlink=\"hlink\" folHlink=\"folHlink\"/>"
            + "<p:notesStyle><a:lvl1pPr marL=\"0\" algn=\"l\"><a:defRPr sz=\"1200\" kern=\"1200\"><a:solidFill><a:schemeClr val=\"tx1\"/></a:solidFill><a:latin typeface=\"+mn-lt\"/></a:defRPr></a:lvl1pPr></p:notesStyle>"
            + "</p:notesMaster>"
    }

    private static func notesSlideXML(_ notes: String) -> String {
        let paragraphs = notes.components(separatedBy: "\n").map {
            "<a:p><a:r><a:rPr lang=\"it-IT\" dirty=\"0\"/><a:t>\(OfficeXML.escape(OfficeMarkdown.plain($0)))</a:t></a:r></a:p>"
        }.joined()
        return "<p:notes xmlns:a=\"\(aNS)\" xmlns:r=\"\(rNS)\" xmlns:p=\"\(pNS)\"><p:cSld><p:spTree>\(emptyGroup)"
            + "<p:sp><p:nvSpPr><p:cNvPr id=\"2\" name=\"Slide Image Placeholder 1\"/><p:cNvSpPr><a:spLocks noGrp=\"1\" noRot=\"1\" noChangeAspect=\"1\"/></p:cNvSpPr><p:nvPr><p:ph type=\"sldImg\"/></p:nvPr></p:nvSpPr><p:spPr/></p:sp>"
            + "<p:sp><p:nvSpPr><p:cNvPr id=\"3\" name=\"Notes Placeholder 2\"/><p:cNvSpPr><a:spLocks noGrp=\"1\"/></p:cNvSpPr><p:nvPr><p:ph type=\"body\" idx=\"1\"/></p:nvPr></p:nvSpPr><p:spPr/>"
            + "<p:txBody><a:bodyPr/><a:lstStyle/>\(paragraphs)</p:txBody></p:sp>"
            + "</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:notes>"
    }
}

// MARK: - Canvas

/// One slide being drawn: shapes in z-order, plus the pictures and charts
/// it references.
struct SlideCanvas {
    let theme: OfficeTheme
    let slideNumber: Int
    let footer: String?
    var shapes: String = ""
    var background: String?
    var useTitleLayout = false
    var nextId = 2
    var rels: [(id: String, type: String, target: String)] = []
    var media: [(path: String, data: Data)] = []
    var charts: [(index: Int, chart: OfficeChart)] = []
    var mediaOffset = 0
    var chartOffset = 0

    private static let relBase = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"

    init(theme: OfficeTheme, slideNumber: Int, footer: String?) {
        self.theme = theme
        self.slideNumber = slideNumber
        self.footer = footer
    }

    mutating func id() -> Int {
        defer { nextId += 1 }
        return nextId
    }

    func slideXML() -> String {
        let bg = background.map {
            "<p:bg><p:bgPr><a:solidFill><a:srgbClr val=\"\($0)\"/></a:solidFill><a:effectLst/></p:bgPr></p:bg>"
        } ?? ""
        return "<p:sld xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\">"
            + "<p:cSld>\(bg)<p:spTree>\(OfficeDeckBuilder.emptyGroup)\(shapes)</p:spTree></p:cSld>"
            + "<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>"
    }

    func relsXML(notesTarget: String?) -> String {
        var out = "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        out += "<Relationship Id=\"rId1\" Type=\"\(Self.relBase)slideLayout\" Target=\"../slideLayouts/slideLayout\(useTitleLayout ? 1 : 2).xml\"/>"
        for rel in rels {
            out += "<Relationship Id=\"\(rel.id)\" Type=\"\(Self.relBase)\(rel.type)\" Target=\"\(rel.target)\"/>"
        }
        if let notesTarget {
            out += "<Relationship Id=\"rId\(rels.count + 2)\" Type=\"\(Self.relBase)notesSlide\" Target=\"\(notesTarget)\"/>"
        }
        return out + "</Relationships>"
    }

    // MARK: Text

    struct Paragraph {
        var text: String
        var size: Double
        var color: String
        var bold = false
        var italic = false
        var font: String? = nil
        var align = "l"
        var bullet: String? = nil
        var bulletColor: String? = nil
        var level = 0
        var spaceBefore: Double = 0
        var lineSpacing = 100
        /// Inline Markdown (**bold**, *italic*) in `text`.
        var markdown = true
        var field: String? = nil
    }

    func paragraphXML(_ p: Paragraph) -> String {
        var pPr = "<a:pPr"
        if let _ = p.bullet {
            let indent = OfficeXML.pt(p.size * 0.95 + 4)
            pPr += " marL=\"\(indent + p.level * OfficeXML.emu(0.32))\" indent=\"-\(indent)\""
        } else {
            pPr += " marL=\"0\" indent=\"0\""
        }
        pPr += " algn=\"\(p.align)\"><a:lnSpc><a:spcPct val=\"\(p.lineSpacing * 1000)\"/></a:lnSpc>"
        pPr += "<a:spcBef><a:spcPts val=\"\(Int(p.spaceBefore * 100))\"/></a:spcBef><a:spcAft><a:spcPts val=\"0\"/></a:spcAft>"
        if let bullet = p.bullet {
            pPr += "<a:buClr><a:srgbClr val=\"\(p.bulletColor ?? theme.accent)\"/></a:buClr><a:buSzPct val=\"\(p.level == 0 ? 90000 : 100000)\"/>"
            pPr += "<a:buFont typeface=\"Arial\"/><a:buChar char=\"\(OfficeXML.escape(bullet))\"/>"
        } else {
            pPr += "<a:buNone/>"
        }
        pPr += "</a:pPr>"
        let font = OfficeXML.escape(p.font ?? theme.bodyFont)
        func rPr(bold: Bool, italic: Bool, strike: Bool, code: Bool) -> String {
            let face = code ? "Menlo" : font
            return "<a:rPr lang=\"it-IT\" sz=\"\(Int((p.size * 100).rounded()))\" b=\"\(bold ? 1 : 0)\" i=\"\(italic ? 1 : 0)\""
                + (strike ? " strike=\"sngStrike\"" : "") + " dirty=\"0\">"
                + "<a:solidFill><a:srgbClr val=\"\(p.color)\"/></a:solidFill><a:latin typeface=\"\(face)\"/><a:ea typeface=\"\(face)\"/><a:cs typeface=\"\(face)\"/></a:rPr>"
        }
        var runs = ""
        if let field = p.field {
            runs = "<a:fld id=\"{B6F15528-21DE-4FAA-801E-634DDDAF4B2B}\" type=\"\(field)\">\(rPr(bold: p.bold, italic: p.italic, strike: false, code: false))<a:t>\(OfficeXML.escape(p.text))</a:t></a:fld>"
        } else if p.markdown {
            for run in OfficeMarkdown.runs(p.text) where !run.text.isEmpty {
                runs += "<a:r>\(rPr(bold: p.bold || run.bold, italic: p.italic || run.italic, strike: run.strike, code: run.code))<a:t>\(OfficeXML.escape(run.text))</a:t></a:r>"
            }
        } else {
            runs = "<a:r>\(rPr(bold: p.bold, italic: p.italic, strike: false, code: false))<a:t>\(OfficeXML.escape(p.text))</a:t></a:r>"
        }
        let end = "<a:endParaRPr lang=\"it-IT\" sz=\"\(Int((p.size * 100).rounded()))\" dirty=\"0\"/>"
        return "<a:p>\(pPr)\(runs)\(end)</a:p>"
    }

    private func xfrm(_ x: Double, _ y: Double, _ w: Double, _ h: Double, rotation: Double = 0) -> String {
        let rot = rotation == 0 ? "" : " rot=\"\(Int(rotation * 60000))\""
        return "<a:xfrm\(rot)><a:off x=\"\(OfficeXML.emu(x))\" y=\"\(OfficeXML.emu(y))\"/><a:ext cx=\"\(OfficeXML.emu(max(0.01, w)))\" cy=\"\(OfficeXML.emu(max(0.01, h)))\"/></a:xfrm>"
    }

    /// A text box (or a title placeholder when `placeholder` is set).
    mutating func text(
        _ paragraphs: [Paragraph], x: Double, y: Double, w: Double, h: Double, anchor: String = "t",
        placeholder: String? = nil, name: String = "Testo", inset: Double = 0
    ) {
        guard !paragraphs.isEmpty else { return }
        let id = id()
        let nv: String
        if let placeholder {
            let idx = placeholder == "subTitle" ? " idx=\"1\"" : ""
            nv = "<p:nvSpPr><p:cNvPr id=\"\(id)\" name=\"\(name) \(id)\"/><p:cNvSpPr><a:spLocks noGrp=\"1\"/></p:cNvSpPr><p:nvPr><p:ph type=\"\(placeholder)\"\(idx)/></p:nvPr></p:nvSpPr>"
        } else {
            nv = "<p:nvSpPr><p:cNvPr id=\"\(id)\" name=\"\(name) \(id)\"/><p:cNvSpPr txBox=\"1\"/><p:nvPr/></p:nvSpPr>"
        }
        let ins = OfficeXML.emu(inset)
        shapes += "<p:sp>\(nv)<p:spPr>\(xfrm(x, y, w, h))<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom><a:noFill/></p:spPr>"
            + "<p:txBody><a:bodyPr wrap=\"square\" lIns=\"\(ins)\" tIns=\"\(ins)\" rIns=\"\(ins)\" bIns=\"\(ins)\" anchor=\"\(anchor)\" rtlCol=\"0\"><a:noAutofit/></a:bodyPr><a:lstStyle/>"
            + paragraphs.map(paragraphXML).joined() + "</p:txBody></p:sp>"
    }

    // MARK: Shapes

    /// A filled (or outlined) preset shape. `alpha` in percent.
    mutating func shape(
        _ geometry: String, x: Double, y: Double, w: Double, h: Double, fill: String?, alpha: Int = 100,
        line: String? = nil, lineWidth: Double = 1, lineAlpha: Int = 100, adjust: Int? = nil, rotation: Double = 0,
        name: String = "Forma", text: [Paragraph] = [], anchor: String = "ctr"
    ) {
        let id = id()
        let alphaXML = alpha < 100 ? "<a:alpha val=\"\(alpha * 1000)\"/>" : ""
        let fillXML = fill.map { "<a:solidFill><a:srgbClr val=\"\($0)\">\(alphaXML)</a:srgbClr></a:solidFill>" } ?? "<a:noFill/>"
        let lineAlphaXML = lineAlpha < 100 ? "<a:alpha val=\"\(lineAlpha * 1000)\"/>" : ""
        let lineXML = line.map {
            "<a:ln w=\"\(OfficeXML.pt(lineWidth))\"><a:solidFill><a:srgbClr val=\"\($0)\">\(lineAlphaXML)</a:srgbClr></a:solidFill></a:ln>"
        } ?? "<a:ln><a:noFill/></a:ln>"
        let av = adjust.map { "<a:gd name=\"adj\" fmla=\"val \($0)\"/>" } ?? ""
        var body = ""
        if !text.isEmpty {
            body = "<p:txBody><a:bodyPr wrap=\"square\" lIns=\"0\" tIns=\"0\" rIns=\"0\" bIns=\"0\" anchor=\"\(anchor)\" rtlCol=\"0\"><a:noAutofit/></a:bodyPr><a:lstStyle/>"
                + text.map(paragraphXML).joined() + "</p:txBody>"
        }
        shapes += "<p:sp><p:nvSpPr><p:cNvPr id=\"\(id)\" name=\"\(name) \(id)\"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>"
            + "<p:spPr>\(xfrm(x, y, w, h, rotation: rotation))<a:prstGeom prst=\"\(geometry)\"><a:avLst>\(av)</a:avLst></a:prstGeom>\(fillXML)\(lineXML)</p:spPr>"
            + body + "</p:sp>"
    }

    mutating func line(x1: Double, y1: Double, x2: Double, y2: Double, color: String, width: Double = 1) {
        let id = id()
        let flipH = x2 < x1 ? " flipH=\"1\"" : ""
        let flipV = y2 < y1 ? " flipV=\"1\"" : ""
        let x = min(x1, x2), y = min(y1, y2)
        shapes += "<p:cxnSp><p:nvCxnSpPr><p:cNvPr id=\"\(id)\" name=\"Linea \(id)\"/><p:cNvCxnSpPr/><p:nvPr/></p:nvCxnSpPr>"
            + "<p:spPr><a:xfrm\(flipH)\(flipV)><a:off x=\"\(OfficeXML.emu(x))\" y=\"\(OfficeXML.emu(y))\"/><a:ext cx=\"\(OfficeXML.emu(abs(x2 - x1)))\" cy=\"\(OfficeXML.emu(abs(y2 - y1)))\"/></a:xfrm>"
            + "<a:prstGeom prst=\"line\"><a:avLst/></a:prstGeom><a:ln w=\"\(OfficeXML.pt(width))\"><a:solidFill><a:srgbClr val=\"\(color)\"/></a:solidFill></a:ln></p:spPr></p:cxnSp>"
    }

    /// A vector icon from `OfficeIcons`, filled with `color`.
    mutating func icon(_ name: String, x: Double, y: Double, size: Double, color: String) {
        guard let geometry = OfficeIcons.customGeometry(name) else { return }
        let id = id()
        shapes += "<p:sp><p:nvSpPr><p:cNvPr id=\"\(id)\" name=\"Icona \(OfficeXML.escape(name)) \(id)\"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>"
            + "<p:spPr>\(xfrm(x, y, size, size))\(geometry)<a:solidFill><a:srgbClr val=\"\(color)\"/></a:solidFill><a:ln><a:noFill/></a:ln></p:spPr></p:sp>"
    }

    /// A picture cropped to fill the frame.
    mutating func picture(_ image: OfficeImage, x: Double, y: Double, w: Double, h: Double, geometry: String = "rect", description: String? = nil) {
        let relId = "rId\(rels.count + 2)"
        let file: String
        if let existing = media.firstIndex(where: { $0.data == image.data }) {
            file = media[existing].path
        } else {
            file = "image\(mediaOffset + media.count + 1).\(image.format)"
            media.append((file, image.data))
        }
        rels.append((relId, "image", "../media/\(file)"))
        let crop = image.coverCrop(width: w, height: h)
        let id = id()
        let descr = OfficeXML.escape(description ?? "Immagine")
        shapes += "<p:pic><p:nvPicPr><p:cNvPr id=\"\(id)\" name=\"Immagine \(id)\" descr=\"\(descr)\"/><p:cNvPicPr><a:picLocks noChangeAspect=\"1\"/></p:cNvPicPr><p:nvPr/></p:nvPicPr>"
            + "<p:blipFill><a:blip r:embed=\"\(relId)\"/><a:srcRect l=\"\(crop.l)\" t=\"\(crop.t)\" r=\"\(crop.r)\" b=\"\(crop.b)\"/><a:stretch><a:fillRect/></a:stretch></p:blipFill>"
            + "<p:spPr>\(xfrm(x, y, w, h))<a:prstGeom prst=\"\(geometry)\"><a:avLst/></a:prstGeom></p:spPr></p:pic>"
    }

    mutating func chart(_ chart: OfficeChart, x: Double, y: Double, w: Double, h: Double) {
        let index = chartOffset + charts.count + 1
        let relId = "rId\(rels.count + 2)"
        rels.append((relId, "chart", "../charts/chart\(index).xml"))
        charts.append((index, chart))
        let id = id()
        shapes += "<p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id=\"\(id)\" name=\"Grafico \(id)\"/><p:cNvGraphicFramePr><a:graphicFrameLocks noGrp=\"1\"/></p:cNvGraphicFramePr><p:nvPr/></p:nvGraphicFramePr>"
            + "<p:xfrm><a:off x=\"\(OfficeXML.emu(x))\" y=\"\(OfficeXML.emu(y))\"/><a:ext cx=\"\(OfficeXML.emu(w))\" cy=\"\(OfficeXML.emu(h))\"/></p:xfrm>"
            + "<a:graphic><a:graphicData uri=\"http://schemas.openxmlformats.org/drawingml/2006/chart\"><c:chart xmlns:c=\"http://schemas.openxmlformats.org/drawingml/2006/chart\" r:id=\"\(relId)\"/></a:graphicData></a:graphic></p:graphicFrame>"
    }

    mutating func table(_ table: OfficeSlide.Table, x: Double, y: Double, w: Double, maxHeight: Double) {
        let columns = max(table.headers.count, table.rows.map(\.count).max() ?? 0)
        guard columns > 0 else { return }
        let hasHeader = !table.headers.isEmpty
        let rowCount = table.rows.count + (hasHeader ? 1 : 0)
        let size: Double = rowCount <= 6 ? 14 : rowCount <= 9 ? 12 : rowCount <= 14 ? 11 : 9
        let rowHeight = min(0.55, max(0.3, maxHeight / Double(max(1, rowCount))))
        // Column widths follow the longest text, within limits.
        var weights = (0..<columns).map { c -> Double in
            let lengths = ([table.headers] + table.rows).map { c < $0.count ? OfficeMarkdown.plain($0[c]).count : 0 }
            return Double(min(40, max(6, lengths.max() ?? 6)))
        }
        let total = weights.reduce(0, +)
        weights = weights.map { $0 / total * w }
        let numeric = (0..<columns).map { c in
            table.rows.allSatisfy { c >= $0.count || $0[c].isEmpty || Self.looksNumeric($0[c]) } && !table.rows.isEmpty
        }
        func cell(_ text: String, header: Bool, band: Bool, column: Int) -> String {
            let fill = header ? theme.primary : (band ? theme.surface : theme.background)
            let color = header ? theme.onPrimary : theme.text
            let align = numeric[column] && !header ? "r" : (numeric[column] ? "r" : "l")
            let p = Paragraph(text: text, size: size, color: color, bold: header, align: align)
            let m = OfficeXML.emu(0.12)
            let bottom = header ? "<a:lnB w=\"0\"><a:noFill/></a:lnB>"
                : "<a:lnB w=\"\(OfficeXML.pt(0.75))\"><a:solidFill><a:srgbClr val=\"\(theme.line)\"/></a:solidFill></a:lnB>"
            return "<a:tc><a:txBody><a:bodyPr/><a:lstStyle/>\(paragraphXML(p))</a:txBody>"
                + "<a:tcPr marL=\"\(m)\" marR=\"\(m)\" marT=\"\(OfficeXML.emu(0.06))\" marB=\"\(OfficeXML.emu(0.06))\" anchor=\"ctr\">"
                + "<a:lnL w=\"0\"><a:noFill/></a:lnL><a:lnR w=\"0\"><a:noFill/></a:lnR><a:lnT w=\"0\"><a:noFill/></a:lnT>\(bottom)"
                + "<a:solidFill><a:srgbClr val=\"\(fill)\"/></a:solidFill></a:tcPr></a:tc>"
        }
        var rowsXML = ""
        if hasHeader {
            rowsXML += "<a:tr h=\"\(OfficeXML.emu(rowHeight))\">"
                + (0..<columns).map { cell($0 < table.headers.count ? table.headers[$0] : "", header: true, band: false, column: $0) }.joined()
                + "</a:tr>"
        }
        for (r, row) in table.rows.enumerated() {
            rowsXML += "<a:tr h=\"\(OfficeXML.emu(rowHeight))\">"
                + (0..<columns).map { cell($0 < row.count ? row[$0] : "", header: false, band: r % 2 == 1, column: $0) }.joined()
                + "</a:tr>"
        }
        let grid = weights.map { "<a:gridCol w=\"\(OfficeXML.emu($0))\"/>" }.joined()
        let id = id()
        shapes += "<p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id=\"\(id)\" name=\"Tabella \(id)\"/><p:cNvGraphicFramePr><a:graphicFrameLocks noGrp=\"1\"/></p:cNvGraphicFramePr><p:nvPr/></p:nvGraphicFramePr>"
            + "<p:xfrm><a:off x=\"\(OfficeXML.emu(x))\" y=\"\(OfficeXML.emu(y))\"/><a:ext cx=\"\(OfficeXML.emu(w))\" cy=\"\(OfficeXML.emu(rowHeight * Double(rowCount)))\"/></p:xfrm>"
            + "<a:graphic><a:graphicData uri=\"http://schemas.openxmlformats.org/drawingml/2006/table\"><a:tbl><a:tblPr firstRow=\"\(hasHeader ? 1 : 0)\" bandRow=\"1\"/>"
            + "<a:tblGrid>\(grid)</a:tblGrid>\(rowsXML)</a:tbl></a:graphicData></a:graphic></p:graphicFrame>"
    }

    static func looksNumeric(_ raw: String) -> Bool {
        let s = OfficeMarkdown.plain(raw).trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty, s.count <= 20, s.contains(where: \.isNumber) else { return false }
        return s.allSatisfy { $0.isNumber || " .,%€$+-−–/x×".contains($0) || $0 == "k" || $0 == "M" }
    }
}
