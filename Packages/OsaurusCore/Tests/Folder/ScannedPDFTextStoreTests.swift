//
//  ScannedPDFTextStoreTests.swift
//  osaurusTests
//
//  ORBITA: scanned PDFs in search. A scan is recognised once and kept across
//  launches, a changed file is read again, PDFs with their own text are never
//  recognised. `FileSearchDocumentsTests` runs macOS's own recogniser on a
//  drawn receipt.
//

import AppKit
import CoreGraphics
import Foundation
import Testing

@testable import OsaurusCore

enum ScanFixture {
    actor Counter {
        private(set) var count = 0
        func add() { count += 1 }
    }

    struct Failure: Error {}

    /// One blank page: PDFKit finds no text in it, as in a scan.
    static func writeBlankPDF(to url: URL) throws {
        try writePDF(to: url) { _ in }
    }

    /// The lines drawn as a picture, so the page has no text layer.
    static func writeScan(of lines: [String], to url: URL) throws {
        let size = CGSize(width: 1190, height: 1684)
        guard
            let bitmap = CGContext(
                data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Failure() }
        bitmap.setFillColor(CGColor(gray: 1, alpha: 1))
        bitmap.fill(CGRect(origin: .zero, size: size))
        draw(lines, fontSize: 36, top: size.height - 200, in: bitmap)
        guard let image = bitmap.makeImage() else { throw Failure() }
        try writePDF(to: url) { $0.draw(image, in: CGRect(x: 0, y: 0, width: 595, height: 842)) }
    }

    static func writeTextPDF(_ text: String, to url: URL) throws {
        try writePDF(to: url) { draw([text], fontSize: 14, top: 700, in: $0) }
    }

    private static func draw(_ lines: [String], fontSize: CGFloat, top: CGFloat, in context: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for (index, line) in lines.enumerated() {
            NSAttributedString(
                string: line,
                attributes: [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: NSColor.black]
            ).draw(at: NSPoint(x: fontSize * 2, y: top - CGFloat(index) * fontSize * 2))
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func writePDF(to url: URL, page: (CGContext) -> Void) throws {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { throw Failure() }
        context.beginPDFPage(nil)
        page(context)
        context.endPDFPage()
        context.closePDF()
    }
}

struct ScannedPDFTextStoreTests {
    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("orbita-scans-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func scanIsReadOnceAndKeptAcrossLaunches() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let pdf = root.appendingPathComponent("scansione.pdf")
        try ScanFixture.writeBlankPDF(to: pdf)
        let file = root.appendingPathComponent("cache/scan-text.json")
        let reads = ScanFixture.Counter()
        let recognize: ScannedPDFTextStore.Recognizer = { _ in
            await reads.add()
            return ScannedPDFText(pages: [["Totale € 282,32"]], totalPages: 1)
        }

        let store = ScannedPDFTextStore(file: file, recognize: recognize)
        #expect(await store.status(of: pdf) == .unread)
        #expect(await store.text(for: pdf)?.pages == [["Totale € 282,32"]])
        _ = await store.text(for: pdf)
        #expect(await reads.count == 1)

        let relaunched = ScannedPDFTextStore(file: file, recognize: recognize)
        #expect(await relaunched.storedText(for: pdf)?.pages == [["Totale € 282,32"]])
        #expect(await reads.count == 1)

        // A changed file is read again.
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: pdf.path)
        #expect(await relaunched.storedText(for: pdf) == nil)
        _ = await relaunched.text(for: pdf)
        #expect(await reads.count == 2)

        // A deleted file leaves no text behind.
        let other = root.appendingPathComponent("altra.pdf")
        try ScanFixture.writeBlankPDF(to: other)
        try FileManager.default.removeItem(at: pdf)
        _ = await relaunched.text(for: other)
        #expect(await relaunched.knownScans().map(\.lastPathComponent) == ["altra.pdf"])
    }

    @Test func failedReadIsNotKept() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let pdf = root.appendingPathComponent("scansione.pdf")
        try ScanFixture.writeBlankPDF(to: pdf)
        let file = root.appendingPathComponent("scan-text.json")
        let store = ScannedPDFTextStore(file: file) { _ in ScannedPDFText(pages: [[]], totalPages: 1) }
        _ = await store.text(for: pdf)
        #expect(await ScannedPDFTextStore(file: file).storedText(for: pdf) == nil)
    }

    @Test func pdfWithTextIsNotAScan() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let pdf = root.appendingPathComponent("lettera.pdf")
        try ScanFixture.writeTextPDF("Gentile cliente", to: pdf)
        let store = ScannedPDFTextStore(file: nil) { _ in nil }
        #expect(await store.status(of: pdf) == .hasText)
        let broken = root.appendingPathComponent("rotto.pdf")
        try Data("x".utf8).write(to: broken)
        #expect(await store.status(of: broken) == .unreadable)
    }

    @Test func extractionWaitsForScansOnlyWhenAsked() async throws {
        DocumentAdaptersBootstrap.registerBuiltIns()
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let pdf = root.appendingPathComponent("scansione.pdf")
        try ScanFixture.writeBlankPDF(to: pdf)
        let store = ScannedPDFTextStore(file: nil) { _ in
            ScannedPDFText(pages: [["Fisioterapia Passo Lieve"], ["€ 282,32"]], totalPages: 30)
        }
        let cache = DocumentTextExtractionCache(scans: store)
        await #expect(throws: DocumentTextExtractionCache.ExtractionError.self) {
            _ = try await cache.units(for: pdf, recognizeScans: false)
        }
        let extracted = try await cache.units(for: pdf)
        #expect(
            extracted.units == [
                DocumentSearchUnit(locator: "page 1, OCR", text: "Fisioterapia Passo Lieve"),
                DocumentSearchUnit(locator: "page 2, OCR", text: "€ 282,32"),
            ])
        #expect(extracted.isPartialScan)
        #expect(try await cache.units(for: pdf, recognizeScans: false).units.count == 2)
    }
}
