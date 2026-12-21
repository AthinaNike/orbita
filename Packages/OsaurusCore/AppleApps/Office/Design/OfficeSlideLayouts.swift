//
//  OfficeSlideLayouts.swift
//  osaurus
//
//  The designed slide layouts. Positions are in inches on a 13.333 × 7.5
//  slide; font sizes are chosen per slide so the text fits its box.
//

import Foundation

enum SlideLayouts {
    typealias P = SlideCanvas.Paragraph
    static let W = OfficeDeckBuilder.slideWidth
    static let H = OfficeDeckBuilder.slideHeight
    static let M = OfficeDeckBuilder.margin
    static let contentBottom = 6.75

    static func render(_ slide: OfficeSlide, on c: inout SlideCanvas, sectionNumber: Int) {
        switch slide.layout {
        case .cover: cover(slide, &c, closing: false)
        case .closing: cover(slide, &c, closing: true)
        case .section: section(slide, &c, number: sectionNumber)
        case .bullets: bullets(slide, &c)
        case .twoColumns: columns(slide, &c)
        case .cards: cards(slide, &c)
        case .stats: stats(slide, &c)
        case .process: process(slide, &c)
        case .agenda: agenda(slide, &c)
        case .quote: quote(slide, &c)
        case .table: table(slide, &c)
        case .chart: chart(slide, &c)
        case .image: image(slide, &c)
        case .imageText: imageText(slide, &c)
        }
    }

    // MARK: Shared pieces

    /// Title, accent bar and optional subtitle; returns where content starts.
    @discardableResult
    static func header(_ slide: OfficeSlide, _ c: inout SlideCanvas, x: Double = M, width: Double = W - 2 * M) -> Double {
        let t = c.theme
        let title = slide.title.isEmpty ? " " : slide.title
        let size = OfficeTextFit.size([.init(text: title, spaceBefore: 0)], width: width, height: 0.95, range: 20...30)
        c.text(
            [P(text: title, size: size, color: t.heading, bold: true, font: t.headingFont, lineSpacing: 92)],
            x: x, y: 0.42, w: width, h: 0.98, anchor: "b", placeholder: "title", name: "Titolo")
        c.shape("rect", x: x, y: 1.48, w: 0.6, h: 0.06, fill: t.accent, name: "Barra")
        if let subtitle = slide.subtitle {
            c.text([P(text: subtitle, size: 15, color: t.muted)], x: x, y: 1.64, w: width, h: 0.42, name: "Sottotitolo")
            return 2.3
        }
        return 1.9
    }

    static func footer(_ c: inout SlideCanvas, light: Bool = false) {
        let t = c.theme
        let color = light ? t.onPrimaryMuted : t.muted
        if let footer = c.footer {
            c.text([P(text: footer, size: 10, color: color, markdown: false)], x: M, y: 6.98, w: 9, h: 0.3, anchor: "ctr", name: "Piè di pagina")
        }
        c.text(
            [P(text: "\(c.slideNumber)", size: 10, color: color, align: "r", field: "slidenum")],
            x: W - M - 1, y: 6.98, w: 1, h: 0.3, anchor: "ctr", name: "Numero")
    }

    static func bulletParagraphs(
        _ bullets: [OfficeSlide.Bullet], intro: String?, size: Double, theme t: OfficeTheme, color: String? = nil
    ) -> [P] {
        var out: [P] = []
        if let intro {
            for (i, line) in intro.components(separatedBy: "\n").enumerated() where !line.trimmingCharacters(in: .whitespaces).isEmpty {
                out.append(P(text: line, size: size, color: color ?? t.text, spaceBefore: i == 0 ? 0 : size * 0.5, lineSpacing: 112))
            }
        }
        for b in bullets {
            let sub = b.level > 0
            out.append(
                P(
                    text: b.text, size: sub ? size * 0.85 : size, color: sub ? t.muted : (color ?? t.text),
                    bullet: sub ? "–" : "●", bulletColor: sub ? t.muted : t.accent, level: b.level,
                    spaceBefore: out.isEmpty ? 0 : (sub ? size * 0.3 : size * 0.65), lineSpacing: 110))
        }
        return out
    }

    static func fitLines(_ bullets: [OfficeSlide.Bullet], intro: String?) -> [OfficeTextFit.Line] {
        var lines: [OfficeTextFit.Line] = []
        if let intro { lines.append(.init(text: OfficeMarkdown.plain(intro), spaceBefore: 0)) }
        lines += bullets.map {
            .init(text: OfficeMarkdown.plain($0.text), indent: 0.35 + Double($0.level) * 0.32, spaceBefore: 0.65, scale: $0.level > 0 ? 0.85 : 1)
        }
        return lines
    }

    // MARK: Cover / closing

    static func cover(_ slide: OfficeSlide, _ c: inout SlideCanvas, closing: Bool) {
        let t = c.theme
        c.useTitleLayout = true
        c.background = t.primary
        var textWidth = 8.4
        if let image = slide.image, !closing {
            c.picture(image, x: 7.55, y: 0, w: W - 7.55, h: H, description: slide.imageDescription)
            c.shape("rect", x: 7.45, y: 0, w: 0.1, h: H, fill: t.accent, name: "Filo")
            textWidth = 6.2
        } else {
            // Decorative geometry, quiet: two discs and a ring in the accent colour.
            c.shape("ellipse", x: 9.3, y: -1.7, w: 6.4, h: 6.4, fill: t.accent, alpha: 16, name: "Decoro")
            c.shape("ellipse", x: 11.2, y: 4.5, w: 2.8, h: 2.8, fill: nil, line: t.accent, lineWidth: 1.5, lineAlpha: 55, name: "Decoro")
            c.shape("ellipse", x: 8.6, y: 5.95, w: 0.34, h: 0.34, fill: t.accent, name: "Decoro")
        }
        let title = slide.title.isEmpty ? (closing ? "Grazie" : " ") : slide.title
        let titleSize = OfficeTextFit.size(
            [.init(text: title, spaceBefore: 0)], width: textWidth, height: 2.0, range: 28...(closing ? 48 : 44))
        let top = closing ? 2.6 : 2.35
        c.shape("rect", x: 0.8, y: top - 0.3, w: 0.8, h: 0.08, fill: t.accent, name: "Barra")
        c.text(
            [P(text: title, size: titleSize, color: t.onPrimary, bold: true, font: t.headingFont, lineSpacing: 92)],
            x: 0.8, y: top, w: textWidth, h: 2.05, anchor: "t", placeholder: "ctrTitle", name: "Titolo")
        let estimated = OfficeTextFit.height([.init(text: title, spaceBefore: 0)], width: textWidth, size: titleSize, lineSpacing: 0.92 * 1.18)
        let subY = top + min(2.05, estimated) + 0.25
        if let subtitle = slide.subtitle ?? slide.text {
            let size = OfficeTextFit.size([.init(text: subtitle, spaceBefore: 0)], width: textWidth, height: 1.1, range: 14...22)
            c.text(
                [P(text: subtitle, size: size, color: t.onPrimaryMuted, lineSpacing: 110)],
                x: 0.8, y: subY, w: textWidth, h: 1.2, placeholder: "subTitle", name: "Sottotitolo")
        }
        var detail = [slide.author, slide.bullets.isEmpty ? nil : slide.bullets.map(\.text).joined(separator: "  ·  ")]
            .compactMap { $0 }.joined(separator: "  ·  ")
        if detail.isEmpty, let footer = c.footer { detail = footer }
        if !detail.isEmpty {
            c.text([P(text: detail, size: 13, color: t.onPrimaryMuted)], x: 0.8, y: 6.45, w: textWidth, h: 0.45, anchor: "b", name: "Dettagli")
        }
    }

    // MARK: Section

    static func section(_ slide: OfficeSlide, _ c: inout SlideCanvas, number: Int) {
        let t = c.theme
        c.shape("rect", x: 0, y: 0, w: 4.3, h: H, fill: t.primary, name: "Pannello")
        c.shape("ellipse", x: -1.4, y: 4.6, w: 4.2, h: 4.2, fill: t.accent, alpha: 14, name: "Decoro")
        if let icon = slide.icon {
            c.icon(icon, x: 0.9, y: 2.45, size: 1.3, color: t.onPrimary)
        } else {
            c.text(
                [P(text: String(format: "%02d", number), size: 88, color: t.onPrimary, bold: true, font: t.headingFont, markdown: false)],
                x: 0.8, y: 2.2, w: 3.2, h: 1.8, anchor: "ctr", name: "Numero sezione")
        }
        c.shape("rect", x: 0.9, y: 4.15, w: 0.7, h: 0.07, fill: t.accent, name: "Barra")
        let title = slide.title.isEmpty ? " " : slide.title
        let size = OfficeTextFit.size([.init(text: title, spaceBefore: 0)], width: 7.6, height: 1.9, range: 26...40)
        c.text(
            [P(text: title, size: size, color: t.heading, bold: true, font: t.headingFont, lineSpacing: 95)],
            x: 5.0, y: 1.5, w: 7.6, h: 2.6, anchor: "b", placeholder: "title", name: "Titolo")
        if let subtitle = slide.subtitle ?? slide.text {
            c.text([P(text: subtitle, size: 18, color: t.muted, lineSpacing: 112)], x: 5.0, y: 4.35, w: 7.4, h: 1.6, name: "Sottotitolo")
        }
    }

    // MARK: Bullets

    static func bullets(_ slide: OfficeSlide, _ c: inout SlideCanvas) {
        let t = c.theme
        let top = header(slide, &c)
        var width = W - 2 * M
        let height = contentBottom - top
        if let image = slide.image {
            width = 6.7
            c.picture(image, x: 7.75, y: top, w: W - M - 7.75, h: height, geometry: "rect", description: slide.imageDescription)
        } else if let icon = slide.icon {
            width = 8.9
            c.shape("ellipse", x: 10.1, y: top + 0.4, w: 2.4, h: 2.4, fill: t.surface, name: "Cerchio")
            c.icon(icon, x: 10.65, y: top + 0.95, size: 1.3, color: t.mark)
        } else {
            width = min(width, 11.4)
        }
        let lines = fitLines(slide.bullets, intro: slide.text)
        let size = OfficeTextFit.size(lines, width: width, height: height, range: 13...22)
        c.text(bulletParagraphs(slide.bullets, intro: slide.text, size: size, theme: t), x: M, y: top, w: width, h: height, name: "Contenuto")
        footer(&c)
    }

    // MARK: Columns

    static func columns(_ slide: OfficeSlide, _ c: inout SlideCanvas) {
        let t = c.theme
        var columns = slide.columns
        if columns.isEmpty {
            columns = slide.items.map { .init(title: $0.title, text: $0.text ?? $0.value, bullets: [], icon: $0.icon) }
        }
        columns = Array(columns.prefix(3))
        let top = header(slide, &c) + 0.05
        let gap = 0.35
        let n = Double(columns.count)
        let w = (W - 2 * M - gap * (n - 1)) / n
        let h = contentBottom - top
        for (i, column) in columns.enumerated() {
            let x = M + Double(i) * (w + gap)
            c.shape("rect", x: x, y: top, w: w, h: h, fill: t.surface, name: "Riquadro")
            c.shape("rect", x: x, y: top, w: w, h: 0.07, fill: i == 0 ? t.mark : t.accent, name: "Filo")
            var y = top + 0.35
            if let icon = column.icon {
                c.icon(icon, x: x + 0.35, y: y, size: 0.5, color: t.mark)
                y += 0.7
            }
            let titleSize = OfficeTextFit.size([.init(text: column.title, spaceBefore: 0)], width: w - 0.7, height: 0.8, range: 15...20)
            c.text([P(text: column.title, size: titleSize, color: t.heading, bold: true, font: t.headingFont)], x: x + 0.35, y: y, w: w - 0.7, h: 0.8, anchor: "t", name: "Titolo colonna")
            let titleHeight = min(0.8, OfficeTextFit.height([.init(text: column.title, spaceBefore: 0)], width: w - 0.7, size: titleSize))
            y += titleHeight + 0.2
            let bodyHeight = top + h - y - 0.3
            let lines = fitLines(column.bullets, intro: column.text)
            let size = OfficeTextFit.size(lines, width: w - 0.7, height: bodyHeight, range: 11...17)
            c.text(bulletParagraphs(column.bullets, intro: column.text, size: size, theme: t), x: x + 0.35, y: y, w: w - 0.7, h: bodyHeight, name: "Testo colonna")
        }
        footer(&c)
    }

    // MARK: Cards

    static func cards(_ slide: OfficeSlide, _ c: inout SlideCanvas) {
        let t = c.theme
        let items = Array(slide.items.prefix(8))
        var top = header(slide, &c) + 0.05
        if let text = slide.text {
            c.text([P(text: text, size: 15, color: t.muted, lineSpacing: 110)], x: M, y: top - 0.1, w: W - 2 * M, h: 0.6, name: "Introduzione")
            top += 0.6
        }
        let perRow = items.count <= 4 ? items.count : (items.count <= 6 ? 3 : 4)
        let rows = (items.count + perRow - 1) / perRow
        let gap = 0.3
        let w = (W - 2 * M - gap * Double(perRow - 1)) / Double(perRow)
        let available = (contentBottom - top - gap * Double(rows - 1)) / Double(rows)
        // Cards as tall as their longest text needs (never taller than the room).
        let needed = items.map { item -> Double in
            let inner = w - 0.6
            let titleH = OfficeTextFit.height([.init(text: item.title, spaceBefore: 0)], width: inner, size: 17)
            let bodyH = (item.text ?? item.value).map {
                OfficeTextFit.height([.init(text: OfficeMarkdown.plain($0), spaceBefore: 0)], width: inner, size: 14, lineSpacing: 1.3)
            } ?? 0
            return 0.3 + 0.66 + 0.22 + titleH + 0.15 + bodyH + 0.4
        }.max() ?? available
        let h = min(available, max(2.3, needed))
        if h < available { top += (available - h) * Double(rows) / 2 * 0.6 }
        let compact = h < 2.2
        for (i, item) in items.enumerated() {
            let row = i / perRow, col = i % perRow
            let x = M + Double(col) * (w + gap)
            let y = top + Double(row) * (h + gap)
            c.shape("rect", x: x, y: y, w: w, h: h, fill: t.surface, name: "Scheda")
            let badge = compact ? 0.5 : 0.66
            let pad = 0.3
            c.shape("ellipse", x: x + pad, y: y + pad, w: badge, h: badge, fill: i % 2 == 0 ? t.primary : t.accent, name: "Distintivo")
            if let icon = item.icon {
                let s = badge * 0.56
                c.icon(icon, x: x + pad + (badge - s) / 2, y: y + pad + (badge - s) / 2, size: s, color: t.onPrimary)
            } else {
                c.text(
                    [P(text: "\(i + 1)", size: compact ? 14 : 17, color: t.onPrimary, bold: true, font: t.headingFont, align: "ctr", markdown: false)],
                    x: x + pad, y: y + pad, w: badge, h: badge, anchor: "ctr", name: "Numero")
            }
            let textTop = y + pad + badge + (compact ? 0.12 : 0.22)
            let innerW = w - 2 * pad
            let titleSize = OfficeTextFit.size([.init(text: item.title, spaceBefore: 0)], width: innerW, height: compact ? 0.5 : 0.75, range: 13...18)
            let titleH = min(compact ? 0.55 : 0.8, OfficeTextFit.height([.init(text: item.title, spaceBefore: 0)], width: innerW, size: titleSize) + 0.05)
            c.text([P(text: item.title, size: titleSize, color: t.heading, bold: true, font: t.headingFont)], x: x + pad, y: textTop, w: innerW, h: titleH, name: "Titolo scheda")
            if let text = item.text ?? item.value {
                let bodyTop = textTop + titleH + 0.08
                let bodyH = y + h - pad + 0.1 - bodyTop
                let size = OfficeTextFit.size([.init(text: OfficeMarkdown.plain(text), spaceBefore: 0)], width: innerW, height: bodyH, range: 10...15)
                c.text([P(text: text, size: size, color: t.muted, lineSpacing: 110)], x: x + pad, y: bodyTop, w: innerW, h: max(0.3, bodyH), name: "Testo scheda")
            }
        }
        footer(&c)
    }

    // MARK: Stats

    static func stats(_ slide: OfficeSlide, _ c: inout SlideCanvas) {
        let t = c.theme
        let items = Array(slide.items.prefix(8))
        let top = header(slide, &c) + 0.2
        let perRow = items.count <= 4 ? items.count : (items.count + 1) / 2
        let rows = (items.count + perRow - 1) / perRow
        let bottom = slide.text == nil ? contentBottom : 5.75
        let gap = 0.3
        let w = (W - 2 * M - gap * Double(perRow - 1)) / Double(perRow)
        let h = (bottom - top - gap * Double(rows - 1)) / Double(rows)
        let longest = items.map { ($0.value ?? "").count }.max() ?? 1
        let valueSize = min(rows == 1 ? 60 : 40, max(26, OfficeTextFit.size([.init(text: String(repeating: "0", count: max(1, longest)), spaceBefore: 0)], width: w - 0.3, height: 1.2, range: 26...60)))
        for (i, item) in items.enumerated() {
            let row = i / perRow, col = i % perRow
            let x = M + Double(col) * (w + gap)
            let y = top + Double(row) * (h + gap)
            if col > 0 {
                c.line(x1: x - gap / 2, y1: y + 0.15, x2: x - gap / 2, y2: y + h - 0.15, color: t.line, width: 1)
            }
            var cy = y + 0.1
            if let icon = item.icon {
                c.icon(icon, x: x + 0.15, y: cy, size: 0.45, color: t.accent)
                cy += 0.6
            }
            let valueH = valueSize / 72 * 1.25
            c.text(
                [P(text: item.value ?? "—", size: valueSize, color: t.heading, bold: true, font: t.headingFont, lineSpacing: 90, markdown: false)],
                x: x + 0.15, y: cy, w: w - 0.3, h: valueH, anchor: "b", name: "Valore")
            cy += valueH + 0.1
            c.shape("rect", x: x + 0.15, y: cy, w: 0.45, h: 0.05, fill: t.accent, name: "Barra")
            cy += 0.2
            c.text([P(text: item.title, size: rows == 1 ? 17 : 15, color: t.text, bold: true)], x: x + 0.15, y: cy, w: w - 0.3, h: 0.6, name: "Etichetta")
            if let text = item.text {
                let bodyTop = cy + 0.55
                let bodyH = y + h - bodyTop
                let size = OfficeTextFit.size([.init(text: OfficeMarkdown.plain(text), spaceBefore: 0)], width: w - 0.3, height: bodyH, range: 10...14)
                c.text([P(text: text, size: size, color: t.muted, lineSpacing: 110)], x: x + 0.15, y: bodyTop, w: w - 0.3, h: max(0.3, bodyH), name: "Descrizione")
            }
        }
        if let text = slide.text {
            c.shape("rect", x: M, y: 5.95, w: W - 2 * M, h: 0.75, fill: t.surface, name: "Fascia")
            c.shape("rect", x: M, y: 5.95, w: 0.07, h: 0.75, fill: t.accent, name: "Filo")
            let size = OfficeTextFit.size([.init(text: OfficeMarkdown.plain(text), spaceBefore: 0)], width: W - 2 * M - 0.6, height: 0.6, range: 11...16)
            c.text([P(text: text, size: size, color: t.text)], x: M + 0.3, y: 5.95, w: W - 2 * M - 0.6, h: 0.75, anchor: "ctr", name: "Sintesi")
        }
        footer(&c)
    }

    // MARK: Process

    static func process(_ slide: OfficeSlide, _ c: inout SlideCanvas) {
        let t = c.theme
        var items = slide.items
        if items.isEmpty { items = slide.bullets.filter { $0.level == 0 }.map { .init(title: $0.text) } }
        items = Array(items.prefix(6))
        let top = header(slide, &c)
        let n = items.count
        let colW = (W - 2 * M) / Double(max(1, n))
        let circle = 0.82
        // Centre the row of steps in the room left under the title.
        let longest = items.map { OfficeMarkdown.plain($0.text ?? $0.value ?? "").count }.max() ?? 0
        let colEstimate = (W - 2 * M) / Double(max(1, items.count)) - 0.25
        let textH = longest == 0 ? 0 : OfficeTextFit.height([.init(text: String(repeating: "x", count: longest), spaceBefore: 0)], width: colEstimate, size: 14)
        let blockH = circle + 0.3 + 0.9 + textH
        let lineY = top + max(0.4, (contentBottom - top - blockH) / 2) + circle / 2
        if n > 1 {
            c.line(x1: M + colW / 2, y1: lineY, x2: M + colW * (Double(n) - 0.5), y2: lineY, color: t.line, width: 2.25)
        }
        for (i, item) in items.enumerated() {
            let cx = M + colW * (Double(i) + 0.5)
            c.shape("ellipse", x: cx - circle / 2 - 0.08, y: lineY - circle / 2 - 0.08, w: circle + 0.16, h: circle + 0.16, fill: t.background, name: "Alone")
            c.shape("ellipse", x: cx - circle / 2, y: lineY - circle / 2, w: circle, h: circle, fill: i == n - 1 ? t.accent : t.primary, name: "Passo")
            if let icon = item.icon {
                c.icon(icon, x: cx - 0.22, y: lineY - 0.22, size: 0.44, color: t.onPrimary)
            } else {
                c.text(
                    [P(text: "\(i + 1)", size: 20, color: t.onPrimary, bold: true, font: t.headingFont, align: "ctr", markdown: false)],
                    x: cx - circle / 2, y: lineY - circle / 2, w: circle, h: circle, anchor: "ctr", name: "Numero")
            }
            let boxW = colW - 0.25
            let titleTop = lineY + circle / 2 + 0.3
            let titleSize = OfficeTextFit.size([.init(text: item.title, spaceBefore: 0)], width: boxW, height: 0.85, range: 13...18)
            c.text([P(text: item.title, size: titleSize, color: t.heading, bold: true, font: t.headingFont, align: "ctr")], x: cx - boxW / 2, y: titleTop, w: boxW, h: 0.85, name: "Titolo passo")
            if let text = item.text ?? item.value {
                let bodyTop = titleTop + 0.9
                let bodyH = contentBottom - bodyTop
                let size = OfficeTextFit.size([.init(text: OfficeMarkdown.plain(text), spaceBefore: 0)], width: boxW, height: bodyH, range: 10...15)
                c.text([P(text: text, size: size, color: t.muted, align: "ctr", lineSpacing: 110)], x: cx - boxW / 2, y: bodyTop, w: boxW, h: bodyH, name: "Testo passo")
            }
        }
        footer(&c)
    }

    // MARK: Agenda

    static func agenda(_ slide: OfficeSlide, _ c: inout SlideCanvas) {
        let t = c.theme
        var items = slide.items
        if items.isEmpty { items = slide.bullets.filter { $0.level == 0 }.map { .init(title: $0.text) } }
        items = Array(items.prefix(10))
        let top = header(slide, &c) + 0.05
        let twoColumns = items.count > 5
        let perColumn = twoColumns ? (items.count + 1) / 2 : items.count
        let colW = twoColumns ? (W - 2 * M - 0.5) / 2 : W - 2 * M
        let rowH = min(0.95, (contentBottom - top) / Double(max(1, perColumn)))
        for (i, item) in items.enumerated() {
            let col = i / perColumn, row = i % perColumn
            let x = M + Double(col) * (colW + 0.5)
            let y = top + Double(row) * rowH
            c.text(
                [P(text: String(format: "%02d", i + 1), size: min(26, rowH * 30), color: t.accent, bold: true, font: t.headingFont, markdown: false)],
                x: x, y: y, w: 0.9, h: rowH - 0.1, anchor: "ctr", name: "Numero")
            var paragraphs = [P(text: item.title, size: min(20, rowH * 22), color: t.text, bold: item.text != nil)]
            if let text = item.text {
                paragraphs.append(P(text: text, size: min(14, rowH * 15), color: t.muted, spaceBefore: 2))
            }
            c.text(paragraphs, x: x + 1.0, y: y, w: colW - 1.0, h: rowH - 0.1, anchor: "ctr", name: "Voce")
            if row < perColumn - 1 && i < items.count - 1 {
                c.line(x1: x + 1.0, y1: y + rowH - 0.05, x2: x + colW, y2: y + rowH - 0.05, color: t.line, width: 0.75)
            }
        }
        footer(&c)
    }

    // MARK: Quote

    static func quote(_ slide: OfficeSlide, _ c: inout SlideCanvas) {
        let t = c.theme
        c.background = t.surface
        let quote = slide.quote ?? slide.text ?? slide.title
        c.shape("rect", x: 0, y: 0, w: 0.18, h: H, fill: t.primary, name: "Filo")
        c.text(
            [P(text: "\u{201C}", size: 180, color: t.accent, bold: true, font: "Georgia", markdown: false)],
            x: 0.9, y: 0.3, w: 2, h: 2.2, anchor: "t", name: "Virgolette")
        let size = OfficeTextFit.size([.init(text: OfficeMarkdown.plain(quote), spaceBefore: 0)], width: 10.2, height: 3.3, range: 20...34)
        c.text(
            [P(text: quote, size: size, color: t.heading, italic: true, font: t.headingFont, lineSpacing: 112)],
            x: 1.7, y: 1.9, w: 10.2, h: 3.4, anchor: "ctr", placeholder: slide.quote == nil ? "title" : nil, name: "Citazione")
        if let author = slide.author ?? (slide.quote != nil && !slide.title.isEmpty ? slide.title : nil) {
            c.shape("rect", x: 1.7, y: 5.65, w: 0.6, h: 0.06, fill: t.accent, name: "Barra")
            var paragraphs = [P(text: author, size: 17, color: t.text, bold: true)]
            if let role = slide.subtitle { paragraphs.append(P(text: role, size: 14, color: t.muted, spaceBefore: 2)) }
            c.text(paragraphs, x: 1.7, y: 5.85, w: 10, h: 0.8, name: "Autore")
        }
        footer(&c)
    }

    // MARK: Table

    static func table(_ slide: OfficeSlide, _ c: inout SlideCanvas) {
        guard let table = slide.table else { return bullets(slide, &c) }
        let t = c.theme
        let top = header(slide, &c) + 0.05
        let noteH = slide.text == nil ? 0.0 : 0.7
        c.table(table, x: M, y: top, w: W - 2 * M, maxHeight: contentBottom - top - noteH)
        if let text = slide.text {
            c.text([P(text: text, size: 13, color: t.muted, italic: true)], x: M, y: contentBottom - 0.55, w: W - 2 * M, h: 0.5, anchor: "b", name: "Nota")
        }
        footer(&c)
    }

    // MARK: Chart

    static func chart(_ slide: OfficeSlide, _ c: inout SlideCanvas) {
        guard let chart = slide.chart else { return bullets(slide, &c) }
        let t = c.theme
        let top = header(slide, &c)
        let hasSide = !slide.bullets.isEmpty || slide.text != nil
        let chartW = hasSide ? 7.9 : W - 2 * M
        c.chart(chart, x: M - 0.1, y: top, w: chartW, h: contentBottom - top)
        if hasSide {
            let x = M + chartW + 0.3
            let w = W - M - x
            c.shape("rect", x: x, y: top, w: w, h: contentBottom - top, fill: t.surface, name: "Riquadro")
            c.shape("rect", x: x, y: top, w: 0.07, h: contentBottom - top, fill: t.accent, name: "Filo")
            let lines = fitLines(slide.bullets, intro: slide.text)
            let size = OfficeTextFit.size(lines, width: w - 0.7, height: contentBottom - top - 0.6, range: 11...17)
            c.text(bulletParagraphs(slide.bullets, intro: slide.text, size: size, theme: t), x: x + 0.38, y: top + 0.3, w: w - 0.7, h: contentBottom - top - 0.6, anchor: "ctr", name: "Punti chiave")
        }
        footer(&c)
    }

    // MARK: Pictures

    static func image(_ slide: OfficeSlide, _ c: inout SlideCanvas) {
        guard let image = slide.image else { return bullets(slide, &c) }
        let t = c.theme
        c.picture(image, x: 0, y: 0, w: W, h: H, description: slide.imageDescription)
        guard !slide.title.isEmpty || slide.subtitle != nil else { return }
        c.shape("rect", x: 0, y: 5.25, w: W, h: H - 5.25, fill: "000000", alpha: 55, name: "Velo")
        c.shape("rect", x: M, y: 5.6, w: 0.6, h: 0.06, fill: t.accent, name: "Barra")
        c.text(
            [P(text: slide.title, size: 30, color: "FFFFFF", bold: true, font: t.headingFont)],
            x: M, y: 5.72, w: W - 2 * M, h: 0.7, anchor: "t", placeholder: "title", name: "Titolo")
        if let subtitle = slide.subtitle ?? slide.text {
            c.text([P(text: subtitle, size: 16, color: "E6E6E6")], x: M, y: 6.45, w: W - 2 * M, h: 0.6, name: "Didascalia")
        }
    }

    static func imageText(_ slide: OfficeSlide, _ c: inout SlideCanvas) {
        guard let image = slide.image else { return bullets(slide, &c) }
        let t = c.theme
        let split = 5.9
        c.picture(image, x: 0, y: 0, w: split, h: H, description: slide.imageDescription)
        let x = split + 0.65
        let w = W - x - M
        let title = slide.title.isEmpty ? " " : slide.title
        let size = OfficeTextFit.size([.init(text: title, spaceBefore: 0)], width: w, height: 1.5, range: 22...32)
        c.text(
            [P(text: title, size: size, color: t.heading, bold: true, font: t.headingFont, lineSpacing: 92)],
            x: x, y: 0.6, w: w, h: 1.55, anchor: "b", placeholder: "title", name: "Titolo")
        c.shape("rect", x: x, y: 2.3, w: 0.6, h: 0.06, fill: t.accent, name: "Barra")
        var top = 2.6
        if let subtitle = slide.subtitle {
            c.text([P(text: subtitle, size: 15, color: t.muted)], x: x, y: 2.5, w: w, h: 0.45, name: "Sottotitolo")
            top = 3.05
        }
        let lines = fitLines(slide.bullets, intro: slide.text)
        let bodySize = OfficeTextFit.size(lines, width: w, height: contentBottom - top, range: 12...20)
        c.text(bulletParagraphs(slide.bullets, intro: slide.text, size: bodySize, theme: t), x: x, y: top, w: w, h: contentBottom - top, name: "Contenuto")
        footer(&c)
    }
}
