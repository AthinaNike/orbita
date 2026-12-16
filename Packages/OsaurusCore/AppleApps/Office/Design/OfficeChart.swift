//
//  OfficeChart.swift
//  osaurus
//
//  Native, editable charts for Word and PowerPoint: a DrawingML chart part
//  styled from the theme, plus the small embedded workbook that holds its
//  data, so "Edit Data" works in Office and Keynote imports the values.
//

import Foundation

struct OfficeChart: Equatable {
    enum Kind: String, CaseIterable {
        case column, bar, line, area, pie, doughnut
        case stackedColumn = "stacked_column"
        case stackedBar = "stacked_bar"
    }

    struct Series: Equatable {
        var name: String
        var values: [Double?]
    }

    var kind: Kind
    var title: String?
    var categories: [String]
    var series: [Series]
    var showValues: Bool
    /// Excel number format for values and labels (`0%`, `#,##0 €`, …).
    var numberFormat: String?

    static let maxCategories = 60
    static let maxSeries = 12

    static var schemaKeys: [String] { ["type", "title", "categories", "series", "show_values", "number_format"] }

    // MARK: Parse

    static func parse(_ raw: Any?, field: String) throws -> OfficeChart {
        guard let dict = raw as? [String: Any] else {
            throw OfficeContentError(
                "`\(field)` must be an object with `type`, `categories` and `series`.", field: field,
                expected: example)
        }
        let typeName = ((dict["type"] as? String) ?? "column").lowercased().replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        let aliases: [String: Kind] = [
            "colonne": .column, "istogramma": .column, "barre": .bar, "linea": .line, "linee": .line,
            "torta": .pie, "ciambella": .doughnut, "donut": .doughnut, "area": .area, "aree": .area,
            "stacked": .stackedColumn, "colonne_impilate": .stackedColumn, "barre_impilate": .stackedBar,
        ]
        guard let kind = Kind(rawValue: typeName) ?? aliases[typeName] else {
            throw OfficeContentError(
                "Unknown chart type \"\(typeName)\".", field: "\(field).type",
                expected: Kind.allCases.map(\.rawValue).joined(separator: ", "))
        }
        let categories = (dict["categories"] as? [Any])?.map { stringValue($0) } ?? []
        var series: [Series] = []
        if let rawSeries = dict["series"] as? [Any] {
            for (index, item) in rawSeries.enumerated() {
                guard let s = item as? [String: Any] else {
                    throw OfficeContentError(
                        "`\(field).series[\(index)]` must be {\"name\": ..., \"values\": [...]}.",
                        field: "\(field).series", expected: example)
                }
                let values = (s["values"] as? [Any] ?? []).map { number($0) }
                let name = (s["name"] as? String).map { $0.trimmingCharacters(in: .whitespaces) }
                series.append(Series(name: name?.isEmpty == false ? name! : "Serie \(index + 1)", values: values))
            }
        } else if let values = dict["values"] as? [Any] {
            series = [Series(name: (dict["title"] as? String) ?? "Valori", values: values.map { number($0) })]
        }
        guard !series.isEmpty, series.contains(where: { $0.values.contains { $0 != nil } }) else {
            throw OfficeContentError(
                "`\(field).series` needs at least one series with numeric `values`.", field: "\(field).series",
                expected: example)
        }
        let length = max(categories.count, series.map(\.values.count).max() ?? 0)
        guard length > 0, length <= maxCategories else {
            throw OfficeContentError(
                "A chart takes 1–\(maxCategories) categories (got \(length)).", field: "\(field).categories")
        }
        guard series.count <= maxSeries else {
            throw OfficeContentError("A chart takes at most \(maxSeries) series.", field: "\(field).series")
        }
        var cats = categories
        while cats.count < length { cats.append("\(cats.count + 1)") }
        for i in series.indices {
            series[i].values = Array(series[i].values.prefix(length))
            while series[i].values.count < length { series[i].values.append(nil) }
        }
        if kind == .pie || kind == .doughnut { series = [series[0]] }
        let title = (dict["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let format = (dict["number_format"] as? String)?.trimmingCharacters(in: .whitespaces)
        return OfficeChart(
            kind: kind, title: title?.isEmpty == false ? title : nil, categories: cats, series: series,
            showValues: (dict["show_values"] as? Bool) ?? (kind == .pie || kind == .doughnut || series.count == 1),
            numberFormat: format?.isEmpty == false ? format : nil)
    }

    static let example =
        "{\"type\": \"column\", \"categories\": [\"2024\", \"2025\"], \"series\": [{\"name\": \"Ricavi\", \"values\": [120, 150]}]}"

    private static func stringValue(_ any: Any) -> String {
        if let s = any as? String { return s }
        if let n = any as? NSNumber { return n.stringValue }
        return "\(any)"
    }

    private static func number(_ any: Any) -> Double? {
        if let n = any as? NSNumber, !(any is Bool) { return n.doubleValue }
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        if var s = any as? String {
            s = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: "")
                .replacingOccurrences(of: "€", with: "").replacingOccurrences(of: "$", with: "")
                .trimmingCharacters(in: .whitespaces)
            // Italian "1.234,5" and plain "1234.5" both work.
            if s.contains(",") {
                s = s.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
            }
            return Double(s)
        }
        return nil
    }

    // MARK: Chart part

    static let cNS = "http://schemas.openxmlformats.org/drawingml/2006/chart"
    static let aNS = "http://schemas.openxmlformats.org/drawingml/2006/main"
    static let rNS = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    /// The `c:chartSpace` part. `workbookRelId` points at the embedded
    /// workbook in the chart's own relationships.
    func chartXML(theme: OfficeTheme, workbookRelId: String, scale: Double = 1) -> String {
        let font = OfficeXML.escape(theme.bodyFont)
        func size(_ pt: Double) -> Int { Int((pt * scale * 100).rounded()) }
        func fill(_ hex: String) -> String { "<a:solidFill><a:srgbClr val=\"\(hex)\"/></a:solidFill>" }
        func txPr(_ pt: Double, color: String, bold: Bool = false) -> String {
            "<c:txPr><a:bodyPr/><a:lstStyle/><a:p><a:pPr><a:defRPr sz=\"\(size(pt))\" b=\"\(bold ? 1 : 0)\">\(fill(color))"
                + "<a:latin typeface=\"\(font)\"/><a:cs typeface=\"\(font)\"/></a:defRPr></a:pPr><a:endParaRPr lang=\"it-IT\"/></a:p></c:txPr>"
        }
        let format = OfficeXML.escape(numberFormat ?? "General")
        let isPie = kind == .pie || kind == .doughnut
        let n = categories.count

        func ref(_ column: Int, from: Int, to: Int) -> String {
            let col = Self.columnName(column)
            return from == to ? "Sheet1!$\(col)$\(from)" : "Sheet1!$\(col)$\(from):$\(col)$\(to)"
        }
        let catXML =
            "<c:cat><c:strRef><c:f>\(ref(0, from: 2, to: n + 1))</c:f><c:strCache><c:ptCount val=\"\(n)\"/>"
            + categories.enumerated().map { "<c:pt idx=\"\($0.offset)\"><c:v>\(OfficeXML.escape($0.element))</c:v></c:pt>" }.joined()
            + "</c:strCache></c:strRef></c:cat>"

        func dLbls(position: String?) -> String {
            guard showValues else { return "" }
            let pos = position.map { "<c:dLblPos val=\"\($0)\"/>" } ?? ""
            let labelColor = isPie ? "FFFFFF" : theme.text
            return "<c:dLbls><c:numFmt formatCode=\"\(isPie && numberFormat == nil ? "0%" : format)\" sourceLinked=\"0\"/>"
                + "<c:spPr><a:noFill/><a:ln><a:noFill/></a:ln></c:spPr>\(txPr(isPie ? 12 : 10, color: labelColor, bold: isPie))\(pos)"
                + "<c:showLegendKey val=\"0\"/><c:showVal val=\"\(isPie && numberFormat == nil ? 0 : 1)\"/><c:showCatName val=\"0\"/>"
                + "<c:showSerName val=\"0\"/><c:showPercent val=\"\(isPie && numberFormat == nil ? 1 : 0)\"/><c:showBubbleSize val=\"0\"/>"
                + "\(isPie ? "<c:showLeaderLines val=\"0\"/>" : "")</c:dLbls>"
        }

        var seriesXML = ""
        for (index, s) in series.enumerated() {
            let color = theme.chartColor(index)
            let tx =
                "<c:tx><c:strRef><c:f>\(ref(index + 1, from: 1, to: 1))</c:f><c:strCache><c:ptCount val=\"1\"/>"
                + "<c:pt idx=\"0\"><c:v>\(OfficeXML.escape(s.name))</c:v></c:pt></c:strCache></c:strRef></c:tx>"
            let points = s.values.enumerated().compactMap { i, v in
                v.map { "<c:pt idx=\"\(i)\"><c:v>\(Self.format($0))</c:v></c:pt>" }
            }.joined()
            let val =
                "<c:val><c:numRef><c:f>\(ref(index + 1, from: 2, to: n + 1))</c:f><c:numCache><c:formatCode>\(format)</c:formatCode>"
                + "<c:ptCount val=\"\(n)\"/>\(points)</c:numCache></c:numRef></c:val>"
            var ser = "<c:ser><c:idx val=\"\(index)\"/><c:order val=\"\(index)\"/>\(tx)"
            switch kind {
            case .column, .bar, .stackedColumn, .stackedBar:
                ser += "<c:spPr>\(fill(color))<a:ln><a:noFill/></a:ln></c:spPr><c:invertIfNegative val=\"0\"/>"
                let stacked = kind == .stackedBar || kind == .stackedColumn
                ser += dLbls(position: stacked ? "ctr" : "outEnd")
            case .line:
                ser += "<c:spPr><a:ln w=\"\(Int(28575 * scale))\" cap=\"rnd\">\(fill(color))<a:round/></a:ln></c:spPr>"
                ser += "<c:marker><c:symbol val=\"circle\"/><c:size val=\"6\"/><c:spPr>\(fill(color))<a:ln w=\"9525\">\(fill(theme.background))</a:ln></c:spPr></c:marker>"
                ser += dLbls(position: "t")
            case .area:
                ser += "<c:spPr><a:solidFill><a:srgbClr val=\"\(color)\"><a:alpha val=\"\(series.count > 1 ? 70000 : 85000)\"/></a:srgbClr></a:solidFill><a:ln><a:noFill/></a:ln></c:spPr>"
                ser += dLbls(position: nil)
            case .pie, .doughnut:
                ser += "<c:spPr><a:ln w=\"19050\">\(fill(theme.background))</a:ln></c:spPr>"
                for i in 0..<n {
                    ser += "<c:dPt><c:idx val=\"\(i)\"/><c:bubble3D val=\"0\"/><c:spPr>\(fill(theme.chartColor(i)))<a:ln w=\"19050\">\(fill(theme.background))</a:ln></c:spPr></c:dPt>"
                }
                ser += dLbls(position: kind == .pie ? "inEnd" : nil)
            }
            ser += catXML + val
            if kind == .line { ser += "<c:smooth val=\"0\"/>" }
            ser += "</c:ser>"
            seriesXML += ser
        }

        let axes = "<c:axId val=\"500000001\"/><c:axId val=\"500000002\"/>"
        var plot: String
        switch kind {
        case .column, .bar, .stackedColumn, .stackedBar:
            let horizontal = kind == .bar || kind == .stackedBar
            let stacked = kind == .stackedBar || kind == .stackedColumn
            plot = "<c:barChart><c:barDir val=\"\(horizontal ? "bar" : "col")\"/><c:grouping val=\"\(stacked ? "stacked" : "clustered")\"/>"
                + "<c:varyColors val=\"0\"/>\(seriesXML)<c:gapWidth val=\"\(stacked ? 55 : 70)\"/>"
                + (stacked ? "<c:overlap val=\"100\"/>" : "<c:overlap val=\"-10\"/>") + "\(axes)</c:barChart>"
        case .line:
            plot = "<c:lineChart><c:grouping val=\"standard\"/><c:varyColors val=\"0\"/>\(seriesXML)<c:marker val=\"1\"/>\(axes)</c:lineChart>"
        case .area:
            plot = "<c:areaChart><c:grouping val=\"standard\"/><c:varyColors val=\"0\"/>\(seriesXML)\(axes)</c:areaChart>"
        case .pie:
            plot = "<c:pieChart><c:varyColors val=\"1\"/>\(seriesXML)<c:firstSliceAng val=\"0\"/></c:pieChart>"
        case .doughnut:
            plot = "<c:doughnutChart><c:varyColors val=\"1\"/>\(seriesXML)<c:firstSliceAng val=\"0\"/><c:holeSize val=\"58\"/></c:doughnutChart>"
        }
        if !isPie {
            let horizontal = kind == .bar || kind == .stackedBar
            let lineXML = "<c:spPr><a:ln w=\"9525\">\(fill(theme.line))</a:ln></c:spPr>"
            plot +=
                "<c:catAx><c:axId val=\"500000001\"/><c:scaling><c:orientation val=\"\(horizontal ? "maxMin" : "minMax")\"/></c:scaling>"
                + "<c:delete val=\"0\"/><c:axPos val=\"\(horizontal ? "l" : "b")\"/><c:numFmt formatCode=\"General\" sourceLinked=\"1\"/>"
                + "<c:majorTickMark val=\"none\"/><c:minorTickMark val=\"none\"/><c:tickLblPos val=\"low\"/>\(lineXML)"
                + "\(txPr(11, color: theme.muted))<c:crossAx val=\"500000002\"/><c:crosses val=\"autoZero\"/><c:auto val=\"1\"/>"
                + "<c:lblAlgn val=\"ctr\"/><c:lblOffset val=\"100\"/><c:noMultiLvlLbl val=\"0\"/></c:catAx>"
                + "<c:valAx><c:axId val=\"500000002\"/><c:scaling><c:orientation val=\"minMax\"/></c:scaling>"
                + "<c:delete val=\"\(showValues && series.count == 1 && kind != .line && kind != .area ? 1 : 0)\"/>"
                + "<c:axPos val=\"\(horizontal ? "b" : "l")\"/>"
                + "<c:majorGridlines><c:spPr><a:ln w=\"6350\">\(fill(theme.line))<a:prstDash val=\"solid\"/></a:ln></c:spPr></c:majorGridlines>"
                + "<c:numFmt formatCode=\"\(format)\" sourceLinked=\"0\"/><c:majorTickMark val=\"none\"/><c:minorTickMark val=\"none\"/>"
                + "<c:tickLblPos val=\"nextTo\"/><c:spPr><a:ln><a:noFill/></a:ln></c:spPr>\(txPr(10, color: theme.muted))"
                + "<c:crossAx val=\"500000001\"/><c:crosses val=\"\(horizontal ? "max" : "autoZero")\"/><c:crossBetween val=\"between\"/></c:valAx>"
        }

        var chart = ""
        if let title {
            chart +=
                "<c:title><c:tx><c:rich><a:bodyPr/><a:lstStyle/><a:p><a:pPr><a:defRPr sz=\"\(size(14))\" b=\"1\">\(fill(theme.heading))"
                + "<a:latin typeface=\"\(OfficeXML.escape(theme.headingFont))\"/></a:defRPr></a:pPr><a:r><a:rPr lang=\"it-IT\" sz=\"\(size(14))\" b=\"1\">"
                + "\(fill(theme.heading))<a:latin typeface=\"\(OfficeXML.escape(theme.headingFont))\"/></a:rPr><a:t>\(OfficeXML.escape(title))</a:t></a:r></a:p>"
                + "</c:rich></c:tx><c:overlay val=\"0\"/></c:title><c:autoTitleDeleted val=\"0\"/>"
        } else {
            chart += "<c:autoTitleDeleted val=\"1\"/>"
        }
        chart += "<c:plotArea><c:layout/>\(plot)<c:spPr><a:noFill/><a:ln><a:noFill/></a:ln></c:spPr></c:plotArea>"
        if series.count > 1 || isPie {
            chart += "<c:legend><c:legendPos val=\"\(isPie ? "r" : "b")\"/><c:overlay val=\"0\"/>\(txPr(11, color: theme.text))</c:legend>"
        }
        chart += "<c:plotVisOnly val=\"1\"/><c:dispBlanksAs val=\"gap\"/>"

        return OfficeXML.header
            + "<c:chartSpace xmlns:c=\"\(Self.cNS)\" xmlns:a=\"\(Self.aNS)\" xmlns:r=\"\(Self.rNS)\">"
            + "<c:date1904 val=\"0\"/><c:lang val=\"it-IT\"/><c:roundedCorners val=\"0\"/>"
            + "<c:chart>\(chart)</c:chart>"
            + "<c:spPr><a:noFill/><a:ln><a:noFill/></a:ln></c:spPr>\(txPr(11, color: theme.text))"
            + "<c:externalData r:id=\"\(workbookRelId)\"><c:autoUpdate val=\"0\"/></c:externalData>"
            + "</c:chartSpace>"
    }

    static func format(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        return String(value)
    }

    static func columnName(_ index: Int) -> String {
        var n = index + 1
        var name = ""
        while n > 0 {
            let r = (n - 1) % 26
            name = String(UnicodeScalar(65 + r)!) + name
            n = (n - 1) / 26
        }
        return name
    }

    // MARK: Embedded workbook

    /// A minimal .xlsx with the chart's data (A1 empty, series names in
    /// row 1, categories in column A).
    func workbookData() throws -> Data {
        var rows = "<row r=\"1\"><c r=\"A1\" t=\"inlineStr\"><is><t></t></is></c>"
        for (i, s) in series.enumerated() {
            rows += "<c r=\"\(Self.columnName(i + 1))1\" t=\"inlineStr\"><is><t>\(OfficeXML.escape(s.name))</t></is></c>"
        }
        rows += "</row>"
        for (r, category) in categories.enumerated() {
            let row = r + 2
            rows += "<row r=\"\(row)\"><c r=\"A\(row)\" t=\"inlineStr\"><is><t>\(OfficeXML.escape(category))</t></is></c>"
            for (i, s) in series.enumerated() {
                guard let value = s.values[r] else { continue }
                rows += "<c r=\"\(Self.columnName(i + 1))\(row)\"><v>\(Self.format(value))</v></c>"
            }
            rows += "</row>"
        }
        let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let rels = "http://schemas.openxmlformats.org/package/2006/relationships"
        let relBase = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
        var zip = ZipArchiveWriter()
        func add(_ path: String, _ xml: String) throws { try zip.add(path: path, data: Data((OfficeXML.header + xml).utf8)) }
        try add(
            "[Content_Types].xml",
            "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
                + "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
                + "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
                + "<Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/>"
                + "<Override PartName=\"/xl/worksheets/sheet1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
                + "</Types>")
        try add(
            "_rels/.rels",
            "<Relationships xmlns=\"\(rels)\"><Relationship Id=\"rId1\" Type=\"\(relBase)officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>"
        )
        try add(
            "xl/workbook.xml",
            "<workbook xmlns=\"\(main)\" xmlns:r=\"\(Self.rNS)\"><sheets><sheet name=\"Sheet1\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>"
        )
        try add(
            "xl/_rels/workbook.xml.rels",
            "<Relationships xmlns=\"\(rels)\"><Relationship Id=\"rId1\" Type=\"\(relBase)worksheet\" Target=\"worksheets/sheet1.xml\"/></Relationships>"
        )
        try add("xl/worksheets/sheet1.xml", "<worksheet xmlns=\"\(main)\"><sheetData>\(rows)</sheetData></worksheet>")
        return try zip.finalize()
    }
}
