//
//  OfficeReadEditToolsTests.swift
//  OsaurusCoreTests — AppleApps
//
//  `document_read` / `document_edit` in the "Documenti ed email" group:
//  reading text and structure of existing files outside a working folder,
//  editing into a new copy while the original stays byte-identical, and
//  leaving nothing behind when an edit fails.
//

import Foundation
import PDFKit
import Testing

@testable import OsaurusCore

private func envelope(_ raw: String) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
}

private func result(_ raw: String) throws -> [String: Any] {
    let env = try envelope(raw)
    #expect(env["ok"] as? Bool == true, "expected success: \(raw)")
    return try #require(env["result"] as? [String: Any])
}

private func json(_ args: [String: Any]) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: args), as: UTF8.self)
}

// Tests that set `ORBITA_DOCUMENTS_DIR` join the serialized "Office tools"
// suite: the variable is process-wide, so parallel suites would race on it.
extension OfficeToolsRunTests {
    private func withReadEditRoot(_ body: (URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-office-rw-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let previous = ProcessInfo.processInfo.environment["ORBITA_DOCUMENTS_DIR"]
        setenv("ORBITA_DOCUMENTS_DIR", root.path, 1)
        defer {
            if let previous { setenv("ORBITA_DOCUMENTS_DIR", previous, 1) } else { unsetenv("ORBITA_DOCUMENTS_DIR") }
            try? FileManager.default.removeItem(at: root)
        }
        DocumentAdaptersBootstrap.registerBuiltIns()
        try await body(root)
    }

    private func makeWord(named name: String, content: String) async throws -> String {
        let made = try result(
            await WordCreateTool().execute(argumentsJSON: json(["file_name": name, "content": content])))
        return try #require(made["file_name"] as? String)
    }

    @Test("both tools are office tools that run without a card and need no macOS permission")
    func readEditCatalog() {
        let tools = OfficeReadEditTools.makeTools()
        #expect(tools.map(\.name) == ["document_read", "document_edit"])
        for tool in tools {
            let apple = tool as? AppleToolBase
            #expect(apple?.app == .office)
            #expect(apple?.defaultPermissionPolicy == .auto)
            #expect(apple?.requirements.isEmpty == true)
            #expect(apple?.outputSchema != nil, "\(tool.name) publishes an output schema")
            #expect(AppleApp.app(forTool: tool.name) == .office)
        }
    }

    @Test("document_read returns the text and the numbered structure of a .docx")
    func readWord() async throws {
        try await withReadEditRoot { _ in
            let file = try await makeWord(
                named: "Contratto", content: "# Contratto di servizio\n\nIl canone per il 2025 è di 100 euro.\n\nSeconda clausola.")
            let content = try result(await DocumentReadTool().execute(argumentsJSON: json(["file": file])))
            let text = try #require(content["text"] as? String)
            #expect(text.contains("Il canone per il 2025"))
            #expect(content["format"] as? String == "docx")

            let outline = try result(
                await DocumentReadTool().execute(argumentsJSON: json(["file": file, "mode": "structure"])))
            let operations = try #require(outline["operations"] as? [String])
            #expect(operations.contains("replace_text"))
            let paragraphs = try #require(outline["paragraphs"] as? [[String: Any]])
            #expect(paragraphs.contains { ($0["text"] as? String)?.contains("Seconda clausola") == true })
            let raw = try #require(String(data: JSONSerialization.data(withJSONObject: outline), encoding: .utf8))
            #expect(!raw.contains("`file_edit`"), "hints name the tools this agent has")
        }
    }

    @Test("document_edit saves a new copy and never touches the original")
    func editWordIntoCopy() async throws {
        try await withReadEditRoot { root in
            let file = try await makeWord(named: "Offerta", content: "Prezzo valido per il 2025.\n\nFirma.")
            let original = root.appendingPathComponent(file)
            let before = try Data(contentsOf: original)

            let edited = try result(
                await DocumentEditTool().execute(argumentsJSON: json([
                    "file": file,
                    "operations": [["op": "replace_text", "old_string": "2025", "new_string": "2026"]],
                ])))
            #expect(edited["file_name"] as? String == "Offerta - modificato.docx")
            #expect(edited["source"] as? String == original.resolvingSymlinksInPath().path)
            #expect((edited["changes"] as? [String])?.isEmpty == false)
            #expect((edited["diff"] as? String)?.contains("2026") == true)
            #expect(try Data(contentsOf: original) == before, "the input file is unchanged")

            let copy = try #require(edited["file_name"] as? String)
            let reread = try result(await DocumentReadTool().execute(argumentsJSON: json(["file": copy])))
            #expect((reread["text"] as? String)?.contains("Prezzo valido per il 2026") == true)

            // A second edit of the same input never overwrites the first copy.
            let again = try result(
                await DocumentEditTool().execute(argumentsJSON: json([
                    "file": file,
                    "operations": "[{\"op\": \"replace_text\", \"old_string\": \"Firma\", \"new_string\": \"Firmato\"}]",
                ])))
            #expect(again["file_name"] as? String == "Offerta - modificato (2).docx")
        }
    }

    @Test("a failing edit leaves no file behind and reports the operation")
    func failedEditCleansUp() async throws {
        try await withReadEditRoot { root in
            let file = try await makeWord(named: "Lettera", content: "Gentile cliente.")
            let before = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
            let raw = try await DocumentEditTool().execute(argumentsJSON: json([
                "file": file,
                "operations": [["op": "replace_text", "old_string": "testo che non c'è", "new_string": "x"]],
            ]))
            let env = try envelope(raw)
            #expect(env["ok"] as? Bool == false)
            #expect(env["kind"] as? String == "invalid_args")
            #expect(env["field"] as? String == "operations")
            #expect((env["message"] as? String)?.contains("unchanged") == true)
            let after = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
            #expect(after == before, "no copy and no staging file is left: \(after)")
        }
    }

    @Test("PDF pages can be deleted into a copy")
    func editPDF() async throws {
        try await withReadEditRoot { root in
            let document = PDFDocument()
            for index in 0..<3 { document.insert(PDFPage(), at: index) }
            let source = root.appendingPathComponent("Pagine.pdf")
            #expect(document.write(to: source))

            let edited = try result(
                await DocumentEditTool().execute(argumentsJSON: json([
                    "file": "Pagine.pdf", "file_name": "Pagine corte",
                    "operations": [["op": "delete_pages", "pages": [2]]],
                ])))
            let copy = root.appendingPathComponent(try #require(edited["file_name"] as? String))
            #expect(copy.lastPathComponent == "Pagine corte.pdf")
            #expect(PDFDocument(url: copy)?.pageCount == 2)
            #expect(PDFDocument(url: source)?.pageCount == 3)
        }
    }

    @Test("inputs outside the home, in hidden folders or of other types are refused")
    func refusedInputs() async throws {
        try await withReadEditRoot { root in
            FileManager.default.createFile(atPath: root.appendingPathComponent("note.txt").path, contents: Data("x".utf8))
            for file in ["note.txt", "/etc/hosts", "~/.ssh/id_rsa.docx", "manca.docx"] {
                let env = try envelope(await DocumentReadTool().execute(argumentsJSON: json(["file": file])))
                #expect(env["ok"] as? Bool == false, "\(file) must be refused")
            }
            let env = try envelope(
                await DocumentEditTool().execute(argumentsJSON: json(["file": "manca.docx", "operations": []])))
            #expect(env["ok"] as? Bool == false)
        }
    }

    @Test("operations are accepted as an array, a JSON string, a single object or a wrapped list")
    func operationShapes() throws {
        let op: [String: Any] = ["op": "delete_paragraph", "index": 2]
        #expect(try DocumentEditTool.operations([op]).count == 1)
        #expect(try DocumentEditTool.operations("[{\"op\": \"delete_paragraph\", \"index\": 2}]").count == 1)
        #expect(try DocumentEditTool.operations(op).count == 1)
        #expect(try DocumentEditTool.operations(["operations": [op, op]]).count == 2)
        #expect(throws: AppleToolError.self) { _ = try DocumentEditTool.operations([]) }
        #expect(throws: AppleToolError.self) { _ = try DocumentEditTool.operations(["uno"]) }
        #expect(throws: AppleToolError.self) { _ = try DocumentEditTool.operations(nil) }
    }
}
