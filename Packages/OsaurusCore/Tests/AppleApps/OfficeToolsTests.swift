//
//  OfficeToolsTests.swift
//  OsaurusCoreTests — AppleApps
//
//  ORBITA's "Documenti ed email" tools (`AppleApp.office`): output/input
//  path rules, Word / PowerPoint / PDF creation, the PDF edits, and the
//  email draft/send contract (attachments, per-call approval on send).
//  Files are written to a temporary `ORBITA_DOCUMENTS_DIR`; Mail is faked.
//

import Foundation
import PDFKit
import Testing

@testable import OsaurusCore

private func result(_ raw: String) throws -> [String: Any] {
    let env = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
    #expect(env["ok"] as? Bool == true, "expected success: \(raw)")
    return try #require(env["result"] as? [String: Any])
}

private func failureKind(_ raw: String) throws -> String? {
    let env = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
    #expect(env["ok"] as? Bool == false, "expected failure: \(raw)")
    return env["kind"] as? String
}

private func json(_ args: [String: Any]) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: args), as: UTF8.self)
}

private final class CapturingMailService: MailServicing, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var drafts: [MailDraft] = []

    func mailboxes() async throws -> [MailboxInfo] { [] }
    func list(_ query: MailQuery) async throws -> MailListing { MailListing() }
    func search(_ query: MailSearchQuery) async throws -> MailListing { MailListing() }
    func read(id: String, mailboxPath: String?) async throws -> MailMessageContent {
        throw AppleToolError.notFound("unused")
    }
    func compose(_ draft: MailDraft) async throws -> (sent: Bool, subject: String) {
        lock.withLock { drafts.append(draft) }
        return (draft.send, draft.subject)
    }
    func reply(id: String, mailboxPath: String?, body: String, replyAll: Bool, send: Bool) async throws -> (
        sent: Bool, subject: String
    ) { (false, "") }
    func move(id: String, mailboxPath: String?, to destinationPath: String) async throws -> MailMessageSummary {
        throw AppleToolError.notFound("unused")
    }
    func setStatus(id: String, mailboxPath: String?, patch: MailStatusPatch) async throws -> MailMessageSummary {
        throw AppleToolError.notFound("unused")
    }
    func thread(id: String, mailboxPath: String?, limit: Int) async throws -> MailListing { MailListing() }
    func accountCount() async throws -> Int? { 1 }
}

// MARK: - Paths

@Suite("Office file locations")
struct OfficeFilesTests {
    private func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-office-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("output names stay inside the root, get the extension, and never overwrite")
    func outputNames() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try OfficeFiles.outputURL(name: "Relazione marzo", ext: "docx", root: root)
        #expect(first.lastPathComponent == "Relazione marzo.docx")
        #expect(first.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL)
        FileManager.default.createFile(atPath: first.path, contents: Data("x".utf8))
        let second = try OfficeFiles.outputURL(name: "Relazione marzo.docx", ext: "docx", root: root)
        #expect(second.lastPathComponent == "Relazione marzo (2).docx")
        let nested = try OfficeFiles.outputURL(name: "Fatture/2026/gennaio", ext: "pdf", root: root)
        #expect(nested.path.hasSuffix("Fatture/2026/gennaio.pdf"))

        for bad in ["", "../fuori", "/etc/passwd", "~/x", "a/../../b", ".nascosto", "cartella/.git/x", "a:b"] {
            #expect(throws: AppleToolError.self, "\(bad) should be refused") {
                _ = try OfficeFiles.outputURL(name: bad, ext: "pdf", root: root)
            }
        }
    }

    @Test("inputs must exist inside home or the root, outside hidden folders")
    func inputs() throws {
        let home = try tempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let root = home.appendingPathComponent("Documents/ORBITA")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: root.appendingPathComponent("a.pdf").path, contents: Data("x".utf8))
        FileManager.default.createFile(atPath: home.appendingPathComponent("b.pdf").path, contents: Data("x".utf8))
        FileManager.default.createFile(atPath: home.appendingPathComponent(".ssh/id.pdf").path, contents: Data("x".utf8))

        #expect(try OfficeFiles.inputURL("a.pdf", field: "file", root: root, home: home).lastPathComponent == "a.pdf")
        #expect(try OfficeFiles.inputURL("~/b.pdf", field: "file", root: root, home: home).lastPathComponent == "b.pdf")
        #expect(
            try OfficeFiles.inputURL(home.appendingPathComponent("b.pdf").path, field: "file", root: root, home: home)
                .lastPathComponent == "b.pdf")
        #expect(throws: AppleToolError.self) { _ = try OfficeFiles.inputURL("~/.ssh/id.pdf", field: "file", root: root, home: home) }
        #expect(throws: AppleToolError.self) { _ = try OfficeFiles.inputURL("/etc/hosts", field: "file", root: root, home: home) }
        #expect(throws: AppleToolError.self) { _ = try OfficeFiles.inputURL("manca.pdf", field: "file", root: root, home: home) }
        #expect(throws: AppleToolError.self) {
            _ = try OfficeFiles.inputURL("a.pdf", field: "file", allowedExtensions: ["docx"], root: root, home: home)
        }
    }

    @Test("page ranges, slides and addresses parse as documented")
    func parsing() throws {
        #expect(try PDFSplitTool.parse("2", count: 5) == 2...2)
        #expect(try PDFSplitTool.parse("1-3", count: 5) == 1...3)
        #expect(try PDFSplitTool.parse("4-", count: 5) == 4...5)
        #expect(try PDFSplitTool.parse(" 2 – 3 ", count: 5) == 2...3)
        for bad in ["0", "6", "3-2", "a", "1-2-3"] {
            #expect(throws: AppleToolError.self) { _ = try PDFSplitTool.parse(bad, count: 5) }
        }
        #expect(EmailComposeTool.looksLikeAddress("vera@example.com"))
        #expect(!EmailComposeTool.looksLikeAddress("vera"))
        #expect(!EmailComposeTool.looksLikeAddress("vera @example.com"))
    }
}

// MARK: - Tools end to end

@Suite("Office tools", .serialized)
struct OfficeToolsRunTests {
    private func withRoot(_ body: (URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-office-run-\(UUID().uuidString)")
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

    @Test("every office tool is registered under the office app with the expected approval")
    func catalog() {
        let tools = OfficeToolFactory.makeTools(mail: CapturingMailService())
        #expect(Set(tools.map(\.name)) == AppleApp.office.toolNames)
        for tool in tools {
            let apple = tool as? AppleToolBase
            #expect(apple?.app == .office)
            if tool.name == "email_compose" {
                #expect(apple?.defaultPermissionPolicy == .ask)
                #expect(apple?.requirements == [SystemPermission.automationMail.rawValue])
            } else {
                #expect(apple?.defaultPermissionPolicy == .auto, "\(tool.name) only adds new files")
                #expect(apple?.requirements.isEmpty == true, "\(tool.name) needs no macOS permission")
            }
        }
    }

    @Test("Word, PowerPoint and PDF files are created in the ORBITA folder")
    func create() async throws {
        try await withRoot { root in
            let word = try result(
                await WordCreateTool().execute(argumentsJSON: json([
                    "file_name": "Relazione", "content": "# Titolo\n\nUn paragrafo con **grassetto**.\n\n- uno\n- due",
                ])))
            #expect(word["file_name"] as? String == "Relazione.docx")
            #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("Relazione.docx").path))

            let deck = try result(
                await PowerPointCreateTool().execute(argumentsJSON: json([
                    "file_name": "Presentazione",
                    "slides": [["title": "Uno", "bullets": ["a", "b"]], ["title": "Due", "bullets": ["c"]]],
                ])))
            #expect(deck["slides"] as? Int == 2)

            let pdf = try result(
                await PDFCreateTool().execute(argumentsJSON: json(["file_name": "Nota", "content": "# Nota\n\nTesto."])))
            #expect(pdf["file_name"] as? String == "Nota.pdf")
            #expect((pdf["pages"] as? Int ?? 0) >= 1)

            let again = try result(
                await WordCreateTool().execute(argumentsJSON: json(["file_name": "Relazione", "content": "Altro"])))
            #expect(again["file_name"] as? String == "Relazione (2).docx", "never overwrites")
        }
    }

    @Test("designed decks and documents: layouts, themes, icons, charts, pictures and warnings")
    func designed() async throws {
        try await withRoot { root in
            try officeTestPNG.write(to: root.appendingPathComponent("logo.png"))
            let deck = try result(
                await PowerPointCreateTool().execute(argumentsJSON: json([
                    "file_name": "Piano",
                    "theme": ["preset": "blu", "accent_color": "#E36414"],
                    "footer": "ORBITA",
                    "slides": [
                        ["layout": "cover", "title": "Piano 2027", "subtitle": "Strategia", "image": "logo.png"],
                        ["layout": "cards", "title": "Forze", "items": [["title": "Team", "text": "Esperti", "icon": "team"], ["title": "Idee", "icon": "lampadina"]]],
                        ["layout": "stats", "title": "Numeri", "items": [["value": "+24%", "title": "Ricavi"]]],
                        ["layout": "chart", "title": "Ricavi", "chart": ["type": "doughnut", "categories": ["A", "B"], "series": [["name": "Quota", "values": [60, 40]]]]],
                        ["title": "Senza layout", "bullets": ["uno"], "icon": "drago"],
                        ["layout": "closing", "title": "Grazie"],
                    ],
                ])))
            #expect(deck["slides"] as? Int == 6)
            #expect(deck["theme"] as? String == "blu")
            #expect(deck["layouts"] as? [String] == ["cover", "cards", "stats", "chart", "bullets", "closing"])
            let env = try #require(
                JSONSerialization.jsonObject(with: Data(
                    await PowerPointCreateTool().execute(argumentsJSON: json([
                        "file_name": "Avvisi", "slides": [["title": "X", "icon": "drago", "image": "manca.png"]],
                    ])).utf8)) as? [String: Any])
            #expect(env["ok"] as? Bool == true)
            #expect("\(env)".contains("drago"), "unknown icons are reported, not fatal")

            let bad = try failureKind(
                await PowerPointCreateTool().execute(argumentsJSON: json([
                    "file_name": "Rotto", "slides": [["title": "X", "chart": ["type": "column", "categories": ["a"], "series": [] as [Any]]]],
                ])))
            #expect(bad == "invalid_args")

            let word = try result(
                await WordCreateTool().execute(argumentsJSON: json([
                    "file_name": "Relazione designed",
                    "content": "## Sintesi\n\n```stats\n[{\"value\": \"+24%\", \"label\": \"Ricavi\"}]\n```\n\n![Logo](logo.png)\n\n```chart\n{\"type\": \"bar\", \"categories\": [\"A\"], \"series\": [{\"values\": [1]}]}\n```",
                    "cover": ["title": "Relazione", "author": "Vera"],
                    "table_of_contents": true,
                    "theme": ["preset": "classico"],
                ])))
            #expect(word["charts"] as? Int == 1)
            #expect(word["images"] as? Int == 1)
            #expect(word["theme"] as? String == "classico")
            #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("Relazione designed.docx").path))
        }
    }

    @Test("PDF info, split, merge, rotate, add text and watermark write new files")
    func pdfEdits() async throws {
        try await withRoot { root in
            let longText = (1...3).map { "# Pagina \($0)\n\n" + String(repeating: "Testo di prova. ", count: 400) }
                .joined(separator: "\n\n")
            _ = try result(await PDFCreateTool().execute(argumentsJSON: json(["file_name": "Sorgente", "content": longText])))
            let source = root.appendingPathComponent("Sorgente.pdf")
            let pages = try #require(PDFDocument(url: source)).pageCount
            #expect(pages >= 2)

            let info = try result(await PDFInfoTool().execute(argumentsJSON: json(["file": "Sorgente.pdf"])))
            #expect(info["pages"] as? Int == pages)
            #expect(info["has_text"] as? Bool == true)

            let split = try result(await PDFSplitTool().execute(argumentsJSON: json(["file": "Sorgente.pdf"])))
            #expect(split["count"] as? Int == pages)

            let merged = try result(
                await PDFMergeTool().execute(argumentsJSON: json([
                    "files": ["Sorgente - pagina 1.pdf", "Sorgente - pagina 2.pdf"], "file_name": "Unito",
                ])))
            #expect(merged["pages"] as? Int == 2)

            let rotated = try result(
                await PDFRotateTool().execute(argumentsJSON: json(["file": "Unito.pdf", "degrees": 90, "pages": [1]])))
            let rotatedPath = try #require(rotated["path"] as? String)
            let rotatedDoc = try #require(PDFDocument(url: URL(fileURLWithPath: rotatedPath)))
            #expect(rotatedDoc.page(at: 0)?.rotation == 90)
            #expect(rotatedDoc.page(at: 1)?.rotation == 0)
            #expect(PDFDocument(url: root.appendingPathComponent("Unito.pdf"))?.page(at: 0)?.rotation == 0, "input unchanged")

            let annotated = try result(
                await PDFAddTextTool().execute(argumentsJSON: json([
                    "file": "Unito.pdf", "text": "Visto il 16/12", "page": 1, "x": 50, "y": 100,
                ])))
            #expect((annotated["changes"] as? [String])?.first?.contains("page 1") == true)

            let stamped = try result(
                await PDFWatermarkTool().execute(argumentsJSON: json(["file": rotated["path"] as Any, "text": "BOZZA"])))
            let stampedPath = try #require(stamped["path"] as? String)
            let stampedDoc = try #require(PDFDocument(url: URL(fileURLWithPath: stampedPath)))
            #expect(stampedDoc.pageCount == 2)
            #expect(stampedDoc.string?.contains("BOZZA") == true)
            let firstBounds = try #require(stampedDoc.page(at: 0)).bounds(for: .mediaBox)
            let secondBounds = try #require(stampedDoc.page(at: 1)).bounds(for: .mediaBox)
            #expect(firstBounds.width == secondBounds.height, "the rotated page keeps its landscape orientation")

            #expect(try failureKind(await PDFSplitTool().execute(argumentsJSON: json(["file": "Unito.pdf", "ranges": ["5"]]))) == "invalid_args")
            #expect(try failureKind(await PDFInfoTool().execute(argumentsJSON: json(["file": "~/.ssh/config"]))) != nil)
        }
    }

    @Test("email_compose attaches files, drafts by default and asks every time it sends")
    func email() async throws {
        try await withRoot { root in
            _ = try result(await PDFCreateTool().execute(argumentsJSON: json(["file_name": "Offerta", "content": "Offerta"])))
            let mail = CapturingMailService()
            let tool = EmailComposeTool(service: mail)
            let draftArgs: [String: Any] = [
                "to": ["cliente@example.com"], "subject": "Offerta", "body": "In allegato l'offerta.",
                "attachments": ["Offerta.pdf"],
            ]
            let draft = try result(await tool.execute(argumentsJSON: json(draftArgs)))
            #expect(draft["sent"] as? Bool == false)
            #expect(draft["draft_open_in_mail"] as? Bool == true)
            #expect(draft["attachments"] as? [String] == ["Offerta.pdf"])
            #expect(mail.drafts.first?.attachments == [root.appendingPathComponent("Offerta.pdf").resolvingSymlinksInPath().path])
            #expect(!tool.requiresApprovalEveryCall(argumentsJSON: json(draftArgs)))

            var sendArgs = draftArgs
            sendArgs["send"] = true
            #expect(tool.requiresApprovalEveryCall(argumentsJSON: json(sendArgs)), "a send always shows the card")

            #expect(try failureKind(await tool.execute(argumentsJSON: json(["to": ["non-un-indirizzo"], "subject": "x", "body": "y"]))) == "invalid_args")
            #expect(try failureKind(await tool.execute(argumentsJSON: json(["to": ["a@b.it"], "subject": "x", "body": "y", "attachments": ["manca.pdf"]]))) == "not_found")
            #expect(mail.drafts.count == 1, "invalid calls never reach Mail")
        }
    }
}

// MARK: - Seeded agent

@Suite("Ufficio agent")
@MainActor
struct OfficeAgentSeederTests {
    @Test("the seeded record is a custom agent with the office tools on")
    func record() {
        let agent = OfficeAgentSeeder.record()
        #expect(agent.id == OfficeAgentSeeder.agentId)
        #expect(!agent.isBuiltIn)
        #expect(agent.toolsEnabled)
        #expect(agent.settings.enabledAppleApps == [.office])
        #expect(agent.name == "Ufficio")
        #expect(agent.systemPrompt.contains("send: true"))
        #expect(agent.systemPrompt.contains("conferma"))
    }

    @Test("seeding is skipped under tests and never repeats once flagged")
    func runsOnce() {
        let defaults = UserDefaults(suiteName: "orbita-office-seed-\(UUID().uuidString)")!
        OfficeAgentSeeder.seedIfNeeded(manager: AgentManager.shared, defaults: defaults)
        #expect(!defaults.bool(forKey: OfficeAgentSeeder.seededKey), "tests never write agents")
    }
}
