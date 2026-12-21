//
//  MailSaveAttachmentsTests.swift
//  OsaurusCoreTests — AppleApps
//
//  `mail_save_attachments` (ORBITA): attachment selection, safe file
//  names, the script it sends to Mail, and saving into the ORBITA folder
//  with a fake Mail. Plus the one-time "Ufficio gets Mail" upgrade rule.
//

import Foundation
import Testing

@testable import OsaurusCore

private final class AttachmentMailService: MailServicing, @unchecked Sendable {
    let attachments: [MailAttachmentInfo]
    let failPositions: Set<Int>
    private(set) var targets: [MailAttachmentSaveTarget] = []

    init(attachments: [MailAttachmentInfo], failPositions: Set<Int> = []) {
        self.attachments = attachments
        self.failPositions = failPositions
    }

    func mailboxes() async throws -> [MailboxInfo] { [] }
    func list(_ query: MailQuery) async throws -> MailListing { MailListing() }
    func search(_ query: MailSearchQuery) async throws -> MailListing { MailListing() }
    func read(id: String, mailboxPath: String?) async throws -> MailMessageContent {
        MailMessageContent(
            id: id, subject: "Fattura", sender: "a@example.com", to: [], cc: [], replyTo: nil, dateReceived: nil,
            dateSent: nil, isRead: true, isFlagged: false, isJunk: false, mailboxPath: "INBOX", content: "",
            attachments: attachments)
    }
    func compose(_ draft: MailDraft) async throws -> (sent: Bool, subject: String) { (false, "") }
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
    func saveAttachments(id: String, mailboxPath: String?, targets: [MailAttachmentSaveTarget]) async throws
        -> [String?]
    {
        self.targets = targets
        return targets.map { target in
            if failPositions.contains(target.position) { return "not downloaded" }
            FileManager.default.createFile(atPath: target.path, contents: Data("contenuto \(target.position)".utf8))
            return nil
        }
    }
}

private func envelope(_ raw: String) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
}

private func info(_ name: String) -> MailAttachmentInfo { MailAttachmentInfo(name: name, sizeBytes: 10, mimeType: nil) }

// Part of the serialized "Office tools" suite, like the other tests that
// write into a temporary `OfficeFiles.rootOverride`.
extension OfficeToolsRunTests {
    private func withMailRoot(_ body: (URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-mail-att-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await OfficeFiles.$rootOverride.withValue(root) { try await body(root) }
    }

    @Test("saves every attachment into Allegati without overwriting, with Mail positions")
    func savesAll() async throws {
        try await withMailRoot { root in
            let service = AttachmentMailService(attachments: [info("fattura.pdf"), info("fattura.pdf"), info("note")])
            let tool = MailSaveAttachmentsTool(service: service)
            let env = try envelope(await tool.execute(argumentsJSON: #"{"id":"<abc@x>"}"#))
            #expect(env["ok"] as? Bool == true, "\(env)")
            let result = try #require(env["result"] as? [String: Any])
            let saved = try #require(result["saved"] as? [[String: Any]])
            #expect(saved.compactMap { $0["file_name"] as? String } == ["fattura.pdf", "fattura (2).pdf", "note.bin"])
            #expect(service.targets.map(\.position) == [1, 2, 3])
            let folder = root.appendingPathComponent("Allegati")
            #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("fattura (2).pdf").path))
        }
    }

    @Test("`names` picks attachments; unknown names list the real ones; failures are reported and cleaned up")
    func namesAndFailures() async throws {
        try await withMailRoot { root in
            let service = AttachmentMailService(attachments: [info("a.docx"), info("b.xlsx")], failPositions: [2])
            let tool = MailSaveAttachmentsTool(service: service)

            let bad = try envelope(await tool.execute(argumentsJSON: #"{"id":"x","names":["c.pdf"]}"#))
            #expect(bad["kind"] as? String == "invalid_args")
            #expect((bad["expected"] as? String)?.contains("a.docx") == true)

            let env = try envelope(await tool.execute(argumentsJSON: #"{"id":"x","names":["B.XLSX","a.docx"]}"#))
            #expect(env["ok"] as? Bool == true)
            let result = try #require(env["result"] as? [String: Any])
            #expect((result["saved"] as? [[String: Any]])?.count == 1)
            #expect((result["failed"] as? [[String: Any]])?.first?["attachment"] as? String == "b.xlsx")
            let files = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Allegati").path)
            #expect(files == ["a.docx"], "the failed one leaves no empty file: \(files)")
        }
    }

    @Test("a message without attachments is not found")
    func noAttachments() async throws {
        try await withMailRoot { _ in
            let tool = MailSaveAttachmentsTool(service: AttachmentMailService(attachments: []))
            let env = try envelope(await tool.execute(argumentsJSON: #"{"id":"x"}"#))
            #expect(env["kind"] as? String == "not_found")
        }
    }

    @Test("file names are made safe for the ORBITA folder")
    func safeNames() {
        func name(_ raw: String, _ position: Int = 1) -> String {
            let parts = MailSaveAttachmentsTool.fileName(for: raw, position: position)
            return parts.stem + "." + parts.ext
        }
        #expect(name("Contratto.PDF") == "Contratto.PDF")
        #expect(!name("../.ssh/key").contains("/"))
        #expect(name(".nascosto.txt") == "nascosto.txt")
        #expect(name("a:b.docx") == "a-b.docx")
        #expect(name("", 3) == "Allegato 3.bin")
    }

    @Test("the script saves by position with escaped paths and the results parse back")
    func script() {
        let script = MailScripts.saveAttachments(
            resolve: "set msg to message 1 of inbox",
            targets: [MailAttachmentSaveTarget(position: 2, path: "/Users/v/Documents/ORBITA/Allegati/a \"b\".pdf")])
        #expect(script.contains("save (item 2 of atts) in (POSIX file \"/Users/v/Documents/ORBITA/Allegati/a \\\"b\\\".pdf\")"))
        #expect(MailScripts.parseSaveResults("ok\u{1E}err:boom", count: 3) == [nil, "boom", "Mail returned no result for this attachment."])
    }

    @Test("Ufficio gets Mail once, only when the office group is on and Mail is off")
    func ufficioUpgradeRule() {
        #expect(OfficeAgentMailUpgrade.upgradedApps([.office]) == [.office, .mail])
        #expect(OfficeAgentMailUpgrade.upgradedApps([.office, .mail]) == nil)
        #expect(OfficeAgentMailUpgrade.upgradedApps([]) == nil)
        #expect(MailSaveAttachmentsTool(service: AttachmentMailService(attachments: [])).defaultPermissionPolicy == .auto)
    }
}
