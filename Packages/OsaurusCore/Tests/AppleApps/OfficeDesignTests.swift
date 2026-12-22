//
//  OfficeDesignTests.swift
//  OsaurusCoreTests — AppleApps
//
//  The designed Word / PowerPoint writers behind `word_create` and
//  `powerpoint_create`: themes, icons, the Markdown they read, layout
//  inference, and the parts each package must contain (charts with their
//  workbook, pictures, notes, header/footer, numbering).
//

import Foundation
import Testing

#if canImport(FoundationXML)
    import FoundationXML
#endif

@testable import OsaurusCore

/// A 1×1 PNG.
let officeTestPNG = Data(
    base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

private func entries(_ data: Data) throws -> [String: Data] {
    var out: [String: Data] = [:]
    for entry in try ZipArchive.entries(in: data) {
        out[entry.name] = try ZipArchive.extract(entry, from: data)
    }
    return out
}

private func text(_ parts: [String: Data], _ name: String) throws -> String {
    String(decoding: try #require(parts[name], "missing \(name)"), as: UTF8.self)
}

private func isWellFormed(_ data: Data) -> Bool {
    let parser = XMLParser(data: data)
    return parser.parse()
}

private func pngLoader(_ path: String) -> Result<OfficeImage, OfficeContentError> {
    path.hasSuffix(".png") ? .success(OfficeImage(data: officeTestPNG)!) : .failure(OfficeContentError("No picture at \(path)."))
}

@Suite("Office design: themes, icons, Markdown")
struct OfficeDesignBasicsTests {
    @Test("presets resolve, the default is sober, overrides apply and bad colours are refused")
    func themes() throws {
        #expect(try OfficeTheme.resolve(nil).name == "sobrio")
        for name in OfficeTheme.presetNames {
            let theme = try #require(OfficeTheme.preset(name))
            #expect(theme.chartColors.count >= 6, "\(name)")
        }
        #expect(try OfficeTheme.resolve(["preset": "notte"]).isDark)

        let custom = try OfficeTheme.resolve([
            "preset": "blu", "primary_color": "#0b3c5d", "accent_color": "e36", "heading_font": "Georgia",
        ])
        #expect(custom.primary == "0B3C5D")
        #expect(custom.accent == "EE3366")
        #expect(custom.headingFont == "Georgia")
        #expect(custom.chartColors.first == "0B3C5D")

        let darkened = try OfficeTheme.resolve(["background_color": "#111111"])
        #expect(darkened.isDark)
        #expect(OfficeColor.luminance(darkened.text) > 0.5, "text turns light on a dark background")

        #expect(throws: OfficeContentError.self) { _ = try OfficeTheme.resolve(["primary_color": "blu scuro"]) }
        #expect(throws: OfficeContentError.self) { _ = try OfficeTheme.resolve(["preset": "fluo"]) }
        #expect(OfficeColor.hex("bordeaux") == "8B1E3F")
    }

    @Test("every bundled icon parses into a custom shape, and aliases resolve")
    func icons() throws {
        #expect(OfficeIcons.names.count >= 70)
        for name in OfficeIcons.names {
            let geometry = try #require(OfficeIcons.customGeometry(name), "\(name)")
            #expect(geometry.contains("<a:moveTo>"), "\(name)")
            #expect(isWellFormed(Data(("<r xmlns:a=\"a\">" + geometry + "</r>").utf8)), "\(name)")
        }
        #expect(OfficeIcons.resolve("Lampadina") == "idea")
        #expect(OfficeIcons.resolve("trend up") == "trend-up")
        #expect(OfficeIcons.resolve("unicorno") == nil)
    }

    @Test("SVG arcs and relative commands become absolute cubics")
    func svgPath() throws {
        let commands = try SVGPath.parse("M2 2h4v4H2z m10 0 a2 2 0 1 1 0 4")
        #expect(commands.first == .move(2, 2))
        #expect(commands.contains(.line(6, 2)))
        #expect(commands.contains(.close))
        #expect(commands.contains(.move(12, 2)), "m is relative to the closed subpath start")
        if case .cubic(_, _, _, _, let x, let y) = commands.last {
            #expect(abs(x - 12) < 0.001 && abs(y - 6) < 0.001)
        } else {
            Issue.record("the arc should end with a cubic")
        }
    }

    @Test("Markdown blocks: callouts, charts, stats, pictures, nested lists, aligned tables")
    func markdown() {
        let blocks = OfficeMarkdown.parse(
            """
            # Titolo
            Testo **forte** e *corsivo*.

            > [!ATTENZIONE]
            > Scadenza domani.

            ```chart
            {"type": "pie", "categories": ["A"], "series": [{"values": [1]}]}
            ```

            ![Il team](~/Pictures/team.png)

            1. Uno
            2. Due
               - sotto
            <!-- pagebreak -->
            | Voce | Importo |
            |:---|---:|
            | Affitto | 1.200 |
            """)
        #expect(blocks.contains(.heading(level: 1, text: "Titolo")))
        #expect(blocks.contains(.callout(kind: "warning", text: "Scadenza domani.")))
        #expect(blocks.contains { if case .fenced("chart", _) = $0 { return true } else { return false } })
        #expect(blocks.contains(.image(alt: "Il team", path: "~/Pictures/team.png")))
        #expect(blocks.contains(.pageBreak))
        #expect(
            blocks.contains(
                .list(
                    items: [
                        .init(level: 0, text: "Uno", ordered: true), .init(level: 0, text: "Due", ordered: true),
                        .init(level: 1, text: "sotto", ordered: false),
                    ], start: 1)))
        #expect(blocks.contains(.table(header: ["Voce", "Importo"], aligns: [.left, .right], rows: [["Affitto", "1.200"]])))

        let runs = OfficeMarkdown.runs("a **b** *c* `d` [e](https://x.it) nome_file")
        #expect(runs.contains { $0.text == "b" && $0.bold })
        #expect(runs.contains { $0.text == "c" && $0.italic })
        #expect(runs.contains { $0.text == "d" && $0.code })
        #expect(runs.contains { $0.text == "e" && $0.link == "https://x.it" })
        #expect(OfficeMarkdown.plain("nome_file_lungo") == "nome_file_lungo")
    }

    @Test("charts parse loosely (Italian numbers, aliases) and refuse empty data")
    func charts() throws {
        let chart = try OfficeChart.parse(
            ["type": "torta", "categories": ["Italia", "Estero"], "series": [["name": "Quota", "values": ["60,5", 39.5]]]],
            field: "chart")
        #expect(chart.kind == .pie)
        #expect(chart.series[0].values == [60.5, 39.5])
        #expect(chart.showValues)
        #expect(throws: OfficeContentError.self) {
            _ = try OfficeChart.parse(["type": "column", "categories": ["a"], "series": []], field: "chart")
        }
        #expect(throws: OfficeContentError.self) {
            _ = try OfficeChart.parse(["type": "radar", "series": [["values": [1]]]], field: "chart")
        }
        let xml = chart.chartXML(theme: .default, workbookRelId: "rId1")
        #expect(isWellFormed(Data(xml.utf8)))
        #expect(xml.contains("<c:pieChart>"))
        let workbook = try entries(try chart.workbookData())
        #expect(try text(workbook, "xl/worksheets/sheet1.xml").contains("Italia"))
    }
}

@Suite("Office design: PowerPoint")
struct OfficeDeckTests {
    private func allLayoutsSlides() -> [Any] {
        [
            ["title": "Piano 2027", "subtitle": "Strategia", "author": "Team", "notes": "Benvenuti"],
            ["layout": "agenda", "title": "Agenda", "items": [["title": "Uno"], ["title": "Due"]]],
            ["layout": "section", "title": "Contesto"],
            ["title": "Punti", "bullets": ["Uno", "  Sotto", "Due"], "image": "foto.png"],
            ["title": "Forze", "items": [["title": "Team", "text": "Esperti", "icon": "team"], ["title": "Tech", "icon": "inesistente"]]],
            ["title": "Numeri", "items": [["value": "+24%", "title": "Ricavi"], ["value": "128", "title": "Clienti"]]],
            ["layout": "process", "title": "Fasi", "items": [["title": "A"], ["title": "B"], ["title": "C"]]],
            ["title": "Confronto", "columns": [["title": "A", "bullets": ["x"]], ["title": "B", "bullets": ["y"]]]],
            ["title": "Budget", "table": ["headers": ["Voce", "Euro"], "rows": [["Affitto", "1.200"]]]],
            ["title": "Ricavi", "chart": ["type": "column", "categories": ["2025", "2026"], "series": [["name": "R", "values": [1, 2]]]]],
            ["quote": "Una frase.", "author": "Qualcuno"],
            ["layout": "image", "title": "Foto", "image": "foto.png"],
            ["layout": "image_text", "title": "Foto e testo", "image": "foto.png", "bullets": ["a"]],
            ["layout": "image", "title": "Foto mancante", "image": "manca.jpg"],
            ["layout": "closing", "title": "Grazie"],
        ]
    }

    @Test("layouts are inferred from content and fall back when their content is missing")
    func inference() throws {
        let (deck, warnings) = try OfficeDeck.parse(
            slides: allLayoutsSlides(), theme: .default, footer: "ORBITA", loadImage: pngLoader)
        #expect(
            deck.slides.map(\.layout) == [
                .cover, .agenda, .section, .bullets, .cards, .stats, .process, .twoColumns, .table, .chart, .quote,
                .image, .imageText, .bullets, .closing,
            ])
        #expect(warnings.contains { $0.contains("inesistente") })
        #expect(warnings.contains { $0.contains("manca.jpg") })
    }

    @Test("a content slide without a title comes back as a warning, a quote does not")
    func missingTitle() throws {
        let (deck, warnings) = try OfficeDeck.parse(
            slides: [
                ["layout": "cover", "title": "Piano 2027"],
                ["layout": "bullets", "bullets": ["Crescita costante"]],
                ["quote": "Una frase.", "author": "Qualcuno"],
            ],
            theme: .default, footer: nil, loadImage: pngLoader)
        #expect(deck.slides.count == 3)
        #expect(warnings.contains { $0.contains("Slide 2 (bullets) has no `title`") })
        #expect(!warnings.contains { $0.contains("Slide 3") })
    }

    @Test("a line break inside a bullet starts a new point")
    func bulletWithLineBreak() throws {
        let (deck, _) = try OfficeDeck.parse(
            slides: [["title": "Punti", "bullets": ["Uno\nDue", "  Sotto"]]],
            theme: .default, footer: nil, loadImage: pngLoader)
        #expect(deck.slides[0].bullets.map(\.text) == ["Uno", "Due", "Sotto"])
        #expect(deck.slides[0].bullets.map(\.level) == [0, 0, 1])
    }

    /// The shapes qwen3.5 9B sent live: rejected by the schema validator,
    /// which now says where the data goes.
    @Test("misplaced slide keys get a hint that says where they belong")
    func misplacedKeyHints() async throws {
        let tool = PowerPointCreateTool()
        let cases: [(String, String, String)] = [
            (#"{"layout":"chart","title":"Ricavi","categories":["2025","2026"]}"#,
             "slides[0].categories", "goes inside the slide's `chart` object"),
            (#"{"layout":"stats","title":"Numeri","stats":[{"value":"+24%","label":"Ricavi"}]}"#,
             "slides[0].stats", "send \"layout\": \"stats\""),
            (#"{"title":"Agenda","agenda":["Uno","Due"]}"#,
             "slides[0].agenda", "send \"layout\": \"agenda\""),
            (#"{"layout":{"type":"chart"},"title":"Ricavi"}"#,
             "slides[0].layout", "`layout` is a plain string"),
        ]
        for (slide, field, hint) in cases {
            let outcome = await ToolRegistry.shared.preflightForTest(
                argumentsJSON: #"{"file_name":"piano","slides":["# + slide + #"]}"#,
                schema: tool.parameters, toolName: tool.name, hint: tool.argumentHint)
            guard case .rejected(let envelope) = outcome else {
                Issue.record("expected a rejection for \(slide), got \(outcome)")
                continue
            }
            #expect(EnvelopeAssertions.failureField(envelope) == field)
            let message = EnvelopeAssertions.failureMessage(envelope) ?? ""
            #expect(message.contains(hint), "\(message)")
        }
        #expect(OfficeDeck.argumentHint("slides[0].items[1].title") == nil)
        #expect(OfficeDeck.argumentHint("slides[0].title") == nil)
        #expect(OfficeDeck.argumentHint("file_name") == nil)
    }

    @Test("the package holds every slide, chart with workbook, picture and note, all well-formed")
    func package() async throws {
        let (deck, _) = try OfficeDeck.parse(slides: allLayoutsSlides(), theme: .default, footer: "ORBITA", loadImage: pngLoader)
        let data = try OfficeDeckBuilder.build(deck, title: "Piano 2027")
        let parts = try entries(data)
        for i in 1...15 { #expect(parts["ppt/slides/slide\(i).xml"] != nil) }
        #expect(parts["ppt/charts/chart1.xml"] != nil)
        #expect(parts["ppt/embeddings/Microsoft_Excel_Worksheet1.xlsx"] != nil)
        #expect(parts["ppt/media/image1.png"] != nil)
        #expect(parts["ppt/notesSlides/notesSlide1.xml"] != nil)
        #expect(parts["ppt/notesMasters/notesMaster1.xml"] != nil)
        for (name, content) in parts where name.hasSuffix(".xml") || name.hasSuffix(".rels") {
            #expect(isWellFormed(content), "\(name) is not well-formed XML")
        }
        let types = try text(parts, "[Content_Types].xml")
        #expect(types.contains("/ppt/charts/chart1.xml"))
        #expect(types.contains("Extension=\"png\""))
        let theme = try text(parts, "ppt/theme/theme1.xml")
        #expect(theme.contains("1F3A5F"), "the theme palette is in the package theme")
        let cover = try text(parts, "ppt/slides/slide1.xml")
        #expect(cover.contains("type=\"ctrTitle\""))
        #expect(cover.contains("Piano 2027"))
        let chartSlide = try text(parts, "ppt/slides/_rels/slide10.xml.rels")
        #expect(chartSlide.contains("../charts/chart1.xml"))
        // The presentation reads back through the regular document adapter.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-deck-\(UUID().uuidString).pptx")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let doc = try await PPTXAdapter().parse(url: url, sizeLimit: 0)
        #expect(doc.textFallback.contains("Piano 2027"))
        #expect(doc.textFallback.contains("Benvenuti"), "speaker notes read back")
    }

    @Test("Markdown content still works and gets a cover and designed slides")
    func markdownDeck() throws {
        let (deck, _) = OfficeDeck.fromMarkdown(
            "# Relazione\nTerzo trimestre\n\n## Risultati\n- Ricavi +12%\n- Margine stabile\n\n## Dati\n| Mese | Euro |\n|---|---|\n| Luglio | 100 |",
            theme: .default, footer: nil, fallbackTitle: "Relazione", loadImage: pngLoader)
        #expect(deck.slides.map(\.layout) == [.cover, .bullets, .table])
        #expect(deck.slides[0].subtitle == "Terzo trimestre")
    }
}

@Suite("Office design: Word")
struct OfficeDocxTests {
    @Test("a full document has styles, cover, contents, header, footer, numbering, chart and picture")
    func fullDocument() async throws {
        let spec = OfficeDocumentSpec(
            theme: try OfficeTheme.resolve(["preset": "salvia"]), title: "Relazione",
            cover: .init(title: "Relazione 2026", subtitle: "Sintesi", author: "Vera", date: "Marzo", organization: "ORBITA"),
            tableOfContents: true, headerText: nil, footerText: "Riservato", pageNumbers: true,
            markdown: """
                ## Sintesi
                Testo con **grassetto** e un [link](https://example.com).

                ```stats
                [{"value": "+24%", "label": "Ricavi"}]
                ```

                > [!TIP]
                > Un consiglio.

                ## Dati
                1. Primo
                2. Secondo

                | Voce | Euro |
                |---|---:|
                | Affitto | 1.200 |

                ```chart
                {"type": "line", "categories": ["T1", "T2"], "series": [{"name": "A", "values": [1, 2]}]}
                ```

                ![Il team](team.png)
                ![Manca](manca.jpg)
                """)
        let output = try OfficeDocxBuilder.build(spec, loadImage: pngLoader)
        #expect(output.headings == 2)
        #expect(output.tables == 1)
        #expect(output.charts == 1)
        #expect(output.images == 1)
        #expect(output.warnings.count == 1)
        let parts = try entries(output.data)
        for name in [
            "word/document.xml", "word/styles.xml", "word/numbering.xml", "word/settings.xml", "word/header1.xml",
            "word/footer1.xml", "word/header2.xml", "word/charts/chart1.xml", "word/embeddings/Microsoft_Excel_Worksheet1.xlsx",
            "word/media/image1.png",
        ] {
            #expect(parts[name] != nil, "missing \(name)")
        }
        for (name, content) in parts where name.hasSuffix(".xml") || name.hasSuffix(".rels") {
            #expect(isWellFormed(content), "\(name) is not well-formed XML")
        }
        let document = try text(parts, "word/document.xml")
        #expect(document.contains("w:val=\"Heading1\""))
        #expect(document.contains("TOC \\o"))
        #expect(document.contains("w:type=\"first\""))
        #expect(document.contains("Relazione 2026"))
        let rels = try text(parts, "word/_rels/document.xml.rels")
        #expect(rels.contains("https://example.com"))
        #expect(try text(parts, "word/settings.xml").contains("updateFields"))
        #expect(try text(parts, "word/footer1.xml").contains("PAGE"))
        // The document reads back through the regular adapter.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-doc-\(UUID().uuidString).docx")
        try output.data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let doc = try await RichDocumentAdapter().parse(url: url, sizeLimit: 0)
        #expect(doc.textFallback.contains("Sintesi"))
    }

    @Test("a lone leading # heading becomes the title and ## sections become Heading 1")
    func headingShift() throws {
        let spec = OfficeDocumentSpec(theme: .default, title: "Nota", markdown: "# Nota\n\n## Parte\n\nTesto.\n\n### Dettaglio\n")
        let parts = try entries(try OfficeDocxBuilder.build(spec, loadImage: pngLoader).data)
        let document = try text(parts, "word/document.xml")
        #expect(document.contains("w:val=\"Title\""))
        #expect(document.contains("w:val=\"Heading1\""))
        #expect(document.contains("w:val=\"Heading2\""))
        #expect(!document.contains("w:val=\"Heading3\""))
        #expect(parts["word/header2.xml"] == nil, "no cover, no blank first page header")
    }

    @Test("a broken chart block is reported against `content`")
    func badChart() {
        let spec = OfficeDocumentSpec(theme: .default, title: "X", markdown: "```chart\n{nope\n```")
        #expect(throws: OfficeContentError.self) { _ = try OfficeDocxBuilder.build(spec, loadImage: pngLoader) }
    }
}

@Suite("Ufficio agent prompt")
@MainActor
struct OfficeAgentPromptTests {
    @Test("the new prompt teaches layouts and themes; only an unedited old prompt is upgraded")
    func upgrade() {
        #expect(OfficeAgentSeeder.systemPrompt.contains("powerpoint_create"))
        #expect(OfficeAgentSeeder.systemPrompt.contains("`theme`"))
        #expect(OfficeAgentSeeder.systemPrompt.contains("Stile della casa"))
        #expect(OfficeAgentSeeder.upgradedPrompt(OfficeAgentSeeder.legacySystemPromptV1) == OfficeAgentSeeder.systemPrompt)
        #expect(OfficeAgentSeeder.upgradedPrompt(OfficeAgentSeeder.legacySystemPromptV1 + "\nUsa sempre il blu.") == nil)
        #expect(OfficeAgentSeeder.upgradedPrompt(OfficeAgentSeeder.systemPrompt) == nil)
    }
}
