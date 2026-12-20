//
//  MailTools.swift
//  osaurus
//
//  Built-in `mail_*` tools (per-agent opt-in via `AppleApp.mail`).
//

import Foundation

enum MailToolFactory {
    static func makeTools(service: MailServicing = AppleScriptMailService()) -> [OsaurusTool] {
        [
            MailMailboxesTool(service: service),
            MailListTool(service: service),
            MailReadTool(service: service),
            MailSearchTool(service: service),
            MailComposeTool(service: service),
            MailReplyTool(service: service),
            MailMoveTool(service: service),
            MailSetStatusTool(service: service),
            MailThreadTool(service: service),
            MailSaveAttachmentsTool(service: service),
        ]
    }

    static let mailboxPathSchema = AppleSchema.string(
        "Mailbox path exactly as returned by mail_mailboxes (`Account/Mailbox[/Sub]`; On My Mac mailboxes are `Local/Mailbox`), or INBOX / Drafts / Sent / Trash / Junk for the unified mailboxes. Defaults to the unified INBOX."
    )
    static let idSchema = AppleSchema.string("Message `id` from mail_list / mail_search / mail_read.")

    static func addresses(_ args: [String: Any], _ key: String) throws -> [String] {
        if let list = try AppleArgs.stringArray(args, key) { return list }
        return []
    }
}

final class MailMailboxesTool: AppleToolBase, @unchecked Sendable {
    private let service: MailServicing
    init(service: MailServicing) {
        self.service = service
        super.init(
            app: .mail, name: "mail_mailboxes",
            description: "List every account's mailboxes (nested folders included, plus On My Mac under `Local/`) with unread counts. The `path` values are what mail_list / mail_move / mail_read accept as `mailbox_path`.",
            parameters: AppleSchema.object([:]), isWrite: false
        )
    }
    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        let boxes = try await service.mailboxes()
        try await MailAccountCheck.throwIfNoAccount(boxes, service: service)
        return AppleToolPayload(["mailboxes": boxes, "count": boxes.count])
    }
}

final class MailListTool: AppleToolBase, @unchecked Sendable {
    private let service: MailServicing
    static let defaultLimit = 20
    init(service: MailServicing) {
        self.service = service
        super.init(
            app: .mail, name: "mail_list",
            description: "List the newest messages (newest first) in a mailbox — headers only: id, subject, sender, dates, read/flagged. Filters apply to the whole mailbox: `matched` counts every message that passed, `scanned` every message checked. Use mail_read for the body.",
            parameters: AppleSchema.object([
                "mailbox_path": MailToolFactory.mailboxPathSchema,
                "unread_only": AppleSchema.boolean("Only unread messages (default false)."),
                "since": AppleSchema.date("Only messages received after this date/time."),
                "limit": AppleSchema.limit(default: Self.defaultLimit, max: 200),
            ]),
            isWrite: false
        )
    }
    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        var query = MailQuery()
        query.mailboxPath = try AppleArgs.string(args, "mailbox_path")
        query.unreadOnly = try AppleArgs.bool(args, "unread_only") ?? false
        query.since = try AppleArgs.date(args, "since")?.date
        query.limit = try AppleArgs.limit(args, default: Self.defaultLimit, max: 200)
        let listing = try await service.list(query)
        try await MailAccountCheck.throwIfNoAccount(listing.messages, service: service)
        return AppleToolPayload(
            listing.payload(limit: query.limit).merging(["mailbox_path": query.mailboxPath ?? "INBOX"]) { a, _ in a })
    }
}

final class MailReadTool: AppleToolBase, @unchecked Sendable {
    private let service: MailServicing
    init(service: MailServicing) {
        self.service = service
        super.init(
            app: .mail, name: "mail_read",
            description: "Read one message in full by `id`: recipients, dates, status, plain-text body, attachment names. Pass the `mailbox_path` from the listing: ids not listed in this session are looked up among the newest 2,000 messages of that mailbox (default INBOX).",
            parameters: AppleSchema.object(
                ["id": MailToolFactory.idSchema, "mailbox_path": MailToolFactory.mailboxPathSchema],
                required: ["id"]
            ),
            isWrite: false
        )
    }
    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        let id = try AppleArgs.requiredString(args, "id", expected: "a message id")
        let path = try AppleArgs.string(args, "mailbox_path")
        return AppleToolPayload(["message": try await service.read(id: id, mailboxPath: path)])
    }
}

final class MailSearchTool: AppleToolBase, @unchecked Sendable {
    private let service: MailServicing
    static let defaultLimit = 20
    init(service: MailServicing) {
        self.service = service
        super.init(
            app: .mail, name: "mail_search",
            description: "Search every message in a mailbox by subject and/or sender (case-insensitive substring; message bodies and recipients are not searched). Newest first; `matched` counts every hit. Defaults to the unified INBOX.",
            parameters: AppleSchema.object(
                [
                    "query": AppleSchema.string("Text to match."),
                    "field": AppleSchema.string("Which header to match (default any = subject or sender).", enum: ["any", "subject", "sender"]),
                    "mailbox_path": MailToolFactory.mailboxPathSchema,
                    "limit": AppleSchema.limit(default: Self.defaultLimit, max: 200),
                ],
                required: ["query"]
            ),
            isWrite: false
        )
    }
    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        let text = try AppleArgs.requiredString(args, "query", expected: "search text")
        let fieldRaw = try AppleArgs.enumeration(args, "field", allowed: ["any", "subject", "sender"], default: "any") ?? "any"
        var query = MailSearchQuery(text: text)
        query.field = MailSearchQuery.Field(rawValue: fieldRaw) ?? .any
        query.mailboxPath = try AppleArgs.string(args, "mailbox_path")
        query.limit = try AppleArgs.limit(args, default: Self.defaultLimit, max: 200)
        let listing = try await service.search(query)
        try await MailAccountCheck.throwIfNoAccount(listing.messages, service: service)
        return AppleToolPayload(
            listing.payload(limit: query.limit).merging([
                "query": text, "field": fieldRaw, "mailbox_path": query.mailboxPath ?? "INBOX",
            ]) { a, _ in a })
    }
}

final class MailComposeTool: AppleToolBase, ArgumentAwarePerCallApprovalTool, @unchecked Sendable {
    private let service: MailServicing
    init(service: MailServicing) {
        self.service = service
        super.init(
            app: .mail, name: "mail_compose",
            description: "Compose a new email. By default it opens as a draft in Mail for the user to review (`send: false`); set `send: true` only after the user confirmed the exact recipients and text.",
            parameters: AppleSchema.object(
                [
                    "to": AppleSchema.stringArray("Recipient email addresses."),
                    "cc": AppleSchema.stringArray("CC addresses."),
                    "bcc": AppleSchema.stringArray("BCC addresses."),
                    "subject": AppleSchema.string("Subject line."),
                    "body": AppleSchema.string("Plain-text body."),
                    "send": AppleSchema.boolean("Send immediately (default false = leave as an open draft)."),
                ],
                required: ["to", "subject", "body"]
            ),
            isWrite: true
        )
    }
    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        let to = try MailToolFactory.addresses(args, "to")
        guard !to.isEmpty else {
            throw AppleToolError.invalidArgs("`to` must contain at least one address.", field: "to", expected: "an array of email addresses")
        }
        let draft = MailDraft(
            to: to, cc: try MailToolFactory.addresses(args, "cc"), bcc: try MailToolFactory.addresses(args, "bcc"),
            subject: try AppleArgs.requiredString(args, "subject", expected: "a subject"),
            body: try AppleArgs.string(args, "body") ?? "",
            send: try AppleArgs.bool(args, "send") ?? false
        )
        let result = try await service.compose(draft)
        return AppleToolPayload([
            "sent": result.sent, "draft_open_in_mail": !result.sent, "subject": result.subject,
            "to": draft.to, "cc": draft.cc, "bcc": draft.bcc,
        ])
    }
}

final class MailReplyTool: AppleToolBase, ArgumentAwarePerCallApprovalTool, @unchecked Sendable {
    private let service: MailServicing
    init(service: MailServicing) {
        self.service = service
        super.init(
            app: .mail, name: "mail_reply",
            description: "Reply to a message by `id`. Your `body` is placed above the quoted original. Defaults to an open draft (`send: false`); `reply_all` includes every original recipient.",
            parameters: AppleSchema.object(
                [
                    "id": MailToolFactory.idSchema,
                    "mailbox_path": MailToolFactory.mailboxPathSchema,
                    "body": AppleSchema.string("Reply text."),
                    "reply_all": AppleSchema.boolean("Reply to all recipients (default false)."),
                    "send": AppleSchema.boolean("Send immediately (default false = open draft)."),
                ],
                required: ["id", "body"]
            ),
            isWrite: true
        )
    }
    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        let id = try AppleArgs.requiredString(args, "id", expected: "a message id")
        let path = try AppleArgs.string(args, "mailbox_path")
        let body = try AppleArgs.requiredString(args, "body", expected: "reply text")
        let replyAll = try AppleArgs.bool(args, "reply_all") ?? false
        let send = try AppleArgs.bool(args, "send") ?? false
        let result = try await service.reply(id: id, mailboxPath: path, body: body, replyAll: replyAll, send: send)
        return AppleToolPayload([
            "sent": result.sent, "draft_open_in_mail": !result.sent, "subject": result.subject, "reply_all": replyAll, "id": id,
        ])
    }
}

final class MailMoveTool: AppleToolBase, @unchecked Sendable {
    private let service: MailServicing
    init(service: MailServicing) {
        self.service = service
        super.init(
            app: .mail, name: "mail_move",
            description: "Move a message by `id` to another mailbox. `to_mailbox_path` is a path from mail_mailboxes (for example `Account/Archive`) or the unified Trash / Junk.",
            parameters: AppleSchema.object(
                [
                    "id": MailToolFactory.idSchema,
                    "mailbox_path": MailToolFactory.mailboxPathSchema,
                    "to_mailbox_path": AppleSchema.string("Destination mailbox path from mail_mailboxes (e.g. `Account/Archive`), or Trash / Junk."),
                ],
                required: ["id", "to_mailbox_path"]
            ),
            isWrite: true
        )
    }
    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        let id = try AppleArgs.requiredString(args, "id", expected: "a message id")
        let path = try AppleArgs.string(args, "mailbox_path")
        let dest = try AppleArgs.requiredString(args, "to_mailbox_path", expected: "a mailbox path")
        let moved = try await service.move(id: id, mailboxPath: path, to: dest)
        return AppleToolPayload(["message": moved, "moved": true, "to_mailbox_path": moved.mailboxPath])
    }
}

final class MailSetStatusTool: AppleToolBase, @unchecked Sendable {
    private let service: MailServicing
    init(service: MailServicing) {
        self.service = service
        super.init(
            app: .mail, name: "mail_set_status",
            description: "Mark a message read/unread, flagged/unflagged, or junk/not junk. Only the flags you pass change.",
            parameters: AppleSchema.object(
                [
                    "id": MailToolFactory.idSchema,
                    "mailbox_path": MailToolFactory.mailboxPathSchema,
                    "read": AppleSchema.boolean("Read status."),
                    "flagged": AppleSchema.boolean("Flagged status."),
                    "junk": AppleSchema.boolean("Junk status."),
                ],
                required: ["id"]
            ),
            isWrite: true
        )
    }
    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        let id = try AppleArgs.requiredString(args, "id", expected: "a message id")
        let path = try AppleArgs.string(args, "mailbox_path")
        let patch = MailStatusPatch(
            read: try AppleArgs.bool(args, "read"), flagged: try AppleArgs.bool(args, "flagged"), junk: try AppleArgs.bool(args, "junk")
        )
        guard patch.read != nil || patch.flagged != nil || patch.junk != nil else {
            throw AppleToolError.invalidArgs("Pass at least one of `read`, `flagged`, `junk`.")
        }
        let message = try await service.setStatus(id: id, mailboxPath: path, patch: patch)
        return AppleToolPayload(["message": message, "updated": true])
    }
}

final class MailThreadTool: AppleToolBase, @unchecked Sendable {
    private let service: MailServicing
    static let defaultLimit = 20
    init(service: MailServicing) {
        self.service = service
        super.init(
            app: .mail, name: "mail_thread",
            description: "Return the conversation around a message: messages in the same mailbox whose subject matches after stripping Re:/Fwd:, oldest first.",
            parameters: AppleSchema.object(
                [
                    "id": MailToolFactory.idSchema,
                    "mailbox_path": MailToolFactory.mailboxPathSchema,
                    "limit": AppleSchema.limit(default: Self.defaultLimit, max: 100),
                ],
                required: ["id"]
            ),
            isWrite: false
        )
    }
    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        let id = try AppleArgs.requiredString(args, "id", expected: "a message id")
        let path = try AppleArgs.string(args, "mailbox_path")
        let limit = try AppleArgs.limit(args, default: Self.defaultLimit, max: 100)
        let listing = try await service.thread(id: id, mailboxPath: path, limit: limit)
        return AppleToolPayload(listing.payload(limit: limit).merging(["root_id": id]) { a, _ in a })
    }
}

// MARK: - Per-call approval for sends

/// `send: true` on `mail_compose` / `mail_reply` turns a draft into an
/// outgoing email, which must show its approval card every time (no run
/// lease, no "Always Allow"). Drafts stay pre-grantable.
enum MailSendApproval {
    static func sends(argumentsJSON: String) -> Bool {
        guard let data = argumentsJSON.data(using: .utf8),
            let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        return (try? AppleArgs.bool(dict, "send")) ?? false
    }
}

extension MailComposeTool {
    func requiresApprovalEveryCall(argumentsJSON: String) -> Bool { MailSendApproval.sends(argumentsJSON: argumentsJSON) }
}

extension MailReplyTool {
    func requiresApprovalEveryCall(argumentsJSON: String) -> Bool { MailSendApproval.sends(argumentsJSON: argumentsJSON) }
}

// MARK: - Attachments (ORBITA)

/// Saves a message's attachments as new files in the ORBITA documents
/// folder (`OfficeFiles.outputRoot/Allegati`), so the office tools
/// (`document_read`, `document_edit`, `pdf_*`) can open them. Never
/// overwrites: a clash gets ` (2)`, ` (3)`, … Only adds files, so it runs
/// without a card like the other document tools.
final class MailSaveAttachmentsTool: AppleToolBase, @unchecked Sendable {
    private let service: MailServicing
    static let subfolder = "Allegati"

    init(service: MailServicing) {
        self.service = service
        super.init(
            app: .mail, name: "mail_save_attachments",
            description: "Save the attachments of one message (by `id`) as files in \(OfficeFiles.outputRootDisplay)/\(Self.subfolder), to open them afterwards with document_read, document_edit or the pdf_* tools. Pass `names` (from mail_read) to save only some; existing files are never overwritten. Returns each saved file's path.",
            parameters: AppleSchema.object(
                [
                    "id": MailToolFactory.idSchema,
                    "mailbox_path": MailToolFactory.mailboxPathSchema,
                    "names": AppleSchema.stringArray("Attachment names to save, as listed by mail_read. Omit to save them all."),
                ],
                required: ["id"]
            ),
            isWrite: true
        )
    }

    override var defaultPermissionPolicy: ToolPermissionPolicy { .auto }

    override func run(args: [String: Any]) async throws -> AppleToolPayload {
        let id = try AppleArgs.requiredString(args, "id", expected: "a message id")
        let path = try AppleArgs.string(args, "mailbox_path")
        let wanted = try AppleArgs.stringArray(args, "names") ?? []
        let message = try await service.read(id: id, mailboxPath: path)
        guard !message.attachments.isEmpty else {
            throw AppleToolError.notFound("The message \"\(message.subject)\" has no attachments.")
        }
        let chosen = try Self.select(message.attachments, names: wanted)

        var targets: [MailAttachmentSaveTarget] = []
        var urls: [URL] = []
        for (position, attachment) in chosen {
            let (stem, ext) = Self.fileName(for: attachment.name, position: position)
            let url = try OfficeFiles.outputURL(name: "\(Self.subfolder)/\(stem)", ext: ext)
            // Reserve the name so two attachments called the same don't collide.
            FileManager.default.createFile(atPath: url.path, contents: nil)
            urls.append(url)
            targets.append(MailAttachmentSaveTarget(position: position, path: url.path))
        }

        let errors: [String?]
        do {
            for url in urls { try? FileManager.default.removeItem(at: url) }
            errors = try await service.saveAttachments(id: id, mailboxPath: path, targets: targets)
        } catch {
            for url in urls { try? FileManager.default.removeItem(at: url) }
            throw error
        }

        var saved: [[String: Any]] = []
        var failed: [[String: Any]] = []
        for (index, (_, attachment)) in chosen.enumerated() {
            let url = urls[index]
            let error = index < errors.count ? errors[index] : "No result from Mail."
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            if error == nil, FileManager.default.fileExists(atPath: url.path), size > 0 {
                var entry = OfficeFiles.describe(url)
                entry["attachment"] = attachment.name
                saved.append(entry)
            } else {
                try? FileManager.default.removeItem(at: url)
                failed.append(["attachment": attachment.name, "error": error ?? "Mail saved an empty file."])
            }
        }
        guard !saved.isEmpty else {
            let reason = failed.compactMap { $0["error"] as? String }.first ?? "unknown error"
            throw AppleToolError.execution(
                "Mail couldn't save the attachments (\(reason)). If they aren't downloaded yet, open the message in Mail once and try again.")
        }
        var payload: [String: Any] = ["subject": message.subject, "saved": saved, "count": saved.count]
        if !failed.isEmpty { payload["failed"] = failed }
        return AppleToolPayload(
            payload,
            warnings: failed.isEmpty ? nil : ["\(failed.count) attachment(s) couldn't be saved; see `failed`."])
    }

    /// The attachments to save with their 1-based positions. Unknown names
    /// are an argument error that lists the real ones.
    static func select(_ attachments: [MailAttachmentInfo], names: [String]) throws -> [(Int, MailAttachmentInfo)] {
        let all = attachments.enumerated().map { ($0.offset + 1, $0.element) }
        guard !names.isEmpty else { return all }
        var out: [(Int, MailAttachmentInfo)] = []
        for name in names {
            let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let matches = all.filter { $0.1.name.lowercased() == key }
            guard !matches.isEmpty else {
                throw AppleToolError.invalidArgs(
                    "The message has no attachment called `\(name)`.", field: "names",
                    expected: "names from: " + attachments.map(\.name).joined(separator: ", "))
            }
            for match in matches where !out.contains(where: { $0.0 == match.0 }) { out.append(match) }
        }
        return out
    }

    /// A safe stem and extension for `OfficeFiles.outputURL`: no `/`, `:`
    /// or leading dots; `bin` when the attachment has no extension.
    static func fileName(for raw: String, position: Int) -> (stem: String, ext: String) {
        var name = raw.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") { name.removeFirst() }
        let url = URL(fileURLWithPath: name)
        var ext = url.pathExtension
        var stem = ext.isEmpty ? name : url.deletingPathExtension().lastPathComponent
        if ext.isEmpty || ext.count > 10 || ext.contains(" ") {
            ext = "bin"
            stem = name
        }
        if stem.trimmingCharacters(in: .whitespaces).isEmpty { stem = "Allegato \(position)" }
        return (stem, ext)
    }
}
