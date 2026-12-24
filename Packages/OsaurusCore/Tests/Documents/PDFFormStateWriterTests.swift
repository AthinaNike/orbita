//
//  PDFFormStateWriterTests.swift
//  OsaurusCoreTests
//
//  Button states are written into the saved file itself, so these read the
//  bytes back instead of asking PDFKit.
//

import Foundation
import Testing

@testable import OsaurusCore

struct PDFFormStateWriterTests {
    /// One page with a text field, a checkbox, and a two-option radio group.
    /// `form` is where the AcroForm lives: in the catalog, or as object 20.
    private func file(inlineForm: Bool = true, annots: String = "[10 0 R 11 0 R 13 0 R 14 0 R]") -> Data {
        let form = "<< /Fields [10 0 R 11 0 R 12 0 R] /DA (/Helv 0 Tf \\) 0 g) >>"
        var objects = [
            1: "<< /Type /Catalog /Pages 2 0 R /AcroForm \(inlineForm ? form : "20 0 R") >>",
            2: "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            3: "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Annots \(annots) >>",
            6: "<< /Subtype /Form /BBox [0 0 14 14] /Length 0 >>\nstream\n\nendstream",
            10: "<< /Type /Annot /Subtype /Widget /FT /Tx /T (Name) /V (Ada \\(1\\)) /Rect [90 732 290 750] >>",
            11: "<< /Type /Annot /Subtype /Widget /FT /Btn /T (Agree) /V /Off /AS /Off /Rect [190 696 204 710] /AP << /N << /Yes 6 0 R /Off 6 0 R >> >> >>",
            12: "<< /FT /Btn /Ff 49152 /T (Plan) /V /Off /Kids [13 0 R 14 0 R] >>",
            13: "<< /Type /Annot /Subtype /Widget /Parent 12 0 R /AS /Off /Rect [76 656 90 670] /AP << /N << /Basic 6 0 R /Off 6 0 R >> >> >>",
            14: "<< /Type /Annot /Subtype /Widget /Parent 12 0 R /AS /Off /Rect [156 656 170 670] /AP << /N << /Pro#20Plus 6 0 R /Off 6 0 R >> >> >>",
        ]
        if !inlineForm { objects[20] = form }
        var out = "%PDF-1.6\n"
        var table = "xref\n0 1\n0000000000 65535 f \n"
        for number in objects.keys.sorted() {
            let offset = String(out.utf8.count)
            table += "\(number) 1\n" + String(repeating: "0", count: 10 - offset.count) + offset + " 00000 n \n"
            out += "\(number) 0 obj\n\(objects[number] ?? "")\nendobj\n"
        }
        let start = out.utf8.count
        out += table + "trailer\n<< /Size 21 /Root 1 0 R /ID [<00> <01>] >>\nstartxref\n\(start)\n%%EOF\n"
        return Data(out.utf8)
    }

    /// The last version of an object in the file.
    private func object(_ number: Int, in data: Data) throws -> String {
        let text = String(decoding: data, as: UTF8.self)
        let start = try #require(text.range(of: "\n\(number) 0 obj\n", options: .backwards))
        let end = try #require(text.range(of: "\nendobj", range: start.upperBound..<text.endIndex))
        return String(text[start.upperBound..<end.lowerBound])
    }

    private func button(_ widget: Int, _ name: String, _ isOn: Bool) -> PDFFormStateWriter.ButtonState {
        .init(page: 0, widget: widget, onState: name, isOn: isOn)
    }

    @Test func choicesKeepTheirAppearancesAndSetTheFieldsValue() throws {
        let original = file()
        let saved = try PDFFormStateWriter.apply(
            [button(1, "Yes", true), button(2, "Basic", false), button(3, "Pro Plus", true)],
            widgetCounts: [0: 4], to: original)

        #expect(saved.prefix(original.count) == original, "the saved file is only added to")
        let agree = try object(11, in: saved)
        #expect(agree.contains("/AS /Yes") && agree.contains("/V /Yes"), "\(agree)")
        #expect(agree.contains("/AP << /N << /Yes 6 0 R /Off 6 0 R >> >>"), "\(agree)")
        #expect(try object(13, in: saved).contains("/AS /Off"))
        let pro = try object(14, in: saved)
        #expect(pro.contains("/AS /Pro#20Plus") && !pro.contains("/V "), "\(pro)")
        #expect(try object(12, in: saved).contains("/V /Pro#20Plus"))
        #expect(try object(10, in: saved).contains("(Ada \\(1\\))"))
        let catalog = try object(1, in: saved)
        #expect(catalog.contains("/NeedAppearances true") && catalog.contains("(/Helv 0 Tf \\) 0 g)"), "\(catalog)")
    }

    @Test func aSecondUpdateReadsTheFirst_andClearsTheChoice() throws {
        let first = try PDFFormStateWriter.apply([button(2, "Basic", false), button(3, "Pro Plus", true)], to: file())
        let second = try PDFFormStateWriter.apply([button(2, "Basic", false), button(3, "Pro Plus", false)], to: first)
        #expect(try object(14, in: second).contains("/AS /Off"))
        #expect(try object(12, in: second).contains("/V /Off"))
        #expect(try object(1, in: second).components(separatedBy: "/NeedAppearances").count == 2)
    }

    @Test func aFormInItsOwnObjectIsMarkedThere() throws {
        let saved = try PDFFormStateWriter.apply([], to: file(inlineForm: false))
        #expect(try object(20, in: saved).contains("/NeedAppearances true"))
        #expect(try !object(1, in: saved).contains("NeedAppearances"))
    }

    @Test func aFileThatDoesntMatchIsRefused() {
        #expect(throws: PDFFormStateWriter.Failure.self) {
            try PDFFormStateWriter.apply([button(1, "Yes", true)], widgetCounts: [0: 5], to: file())
        }
        #expect(throws: PDFFormStateWriter.Failure.self) {
            try PDFFormStateWriter.apply([button(9, "Yes", true)], to: file())
        }
        #expect(throws: PDFFormStateWriter.Failure.self) {
            try PDFFormStateWriter.apply([], to: Data("%PDF-1.7\nstartxref\n3\n%%EOF".utf8))
        }
        #expect(throws: PDFFormStateWriter.Failure.self) {
            try PDFFormStateWriter.apply([], to: file().dropLast(20).prefix(300))
        }
    }

    @Test func namesRoundTrip() {
        for name in ["Yes", "Pro Plus", "a/b(c)#", "Sì"] {
            #expect(PDFFormStateWriter.unescapedName(PDFFormStateWriter.escapedName(name)) == name)
        }
    }
}
