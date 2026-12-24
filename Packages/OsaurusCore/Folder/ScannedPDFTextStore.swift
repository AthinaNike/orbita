//
//  ScannedPDFTextStore.swift
//  osaurus
//
//  ORBITA: the recognised text of scanned PDFs, kept on this Mac so a scan is
//  read once and then found by every later search. `file_read`, `file_search`
//  and `find_documents` all go through here. An entry is valid only while the
//  file's date and size are unchanged, and entries of deleted files are
//  dropped at the next save. The file sits in ORBITA's own cache folder and
//  follows its encryption setting; deleting it only means reading the scans
//  again.
//

import Foundation
import PDFKit

/// Recognised lines of a scanned PDF, page by page.
struct ScannedPDFText: Codable, Sendable, Equatable {
    /// One element per page read, in order. A page can have no lines.
    let pages: [[String]]
    let totalPages: Int

    var isEmpty: Bool { pages.allSatisfy(\.isEmpty) }
    /// The document is longer than what one read recognises.
    var isPartial: Bool { pages.count < totalPages }
}

actor ScannedPDFTextStore {
    static let shared = ScannedPDFTextStore(
        file: RuntimeEnvironment.isUnderTests
            ? nil : OsaurusPaths.cache().appendingPathComponent("scan-text.json"))

    typealias Recognizer = @Sendable (URL) async -> ScannedPDFText?

    /// Bumped when recognition changes (languages, rendering): older text is
    /// read again instead of being kept with its mistakes.
    static let formatVersion = 1

    private struct Entry: Codable {
        let modified: Date
        let size: Int
        /// nil: the PDF has its own text and needs no recognition.
        let scan: ScannedPDFText?
    }

    private struct Snapshot: Codable {
        let version: Int
        let entries: [String: Entry]
    }

    private let file: URL?
    private let recognize: Recognizer
    private var entries: [String: Entry] = [:]
    private var loaded = false
    private var unsaved = false

    /// `file` nil keeps everything in memory.
    init(file: URL?, recognize: @escaping Recognizer = { await FileReadImageSupport.recognizeScannedPDF(url: $0) }) {
        self.file = file
        self.recognize = recognize
    }

    enum Status: Sendable, Equatable {
        /// The PDF has a text layer: Spotlight and the adapters read it.
        case hasText
        /// A scan whose text is already known.
        case read(ScannedPDFText)
        /// A scan nobody has read yet.
        case unread
        /// PDFKit cannot open it (damaged, or locked with a password).
        case unreadable
    }

    /// What is known about a PDF, opening it only when it is new or changed.
    func status(of url: URL) async -> Status {
        if let entry = validEntry(for: url) {
            guard let scan = entry.scan else { return .hasText }
            return .read(scan)
        }
        let probe = Task.detached(priority: .userInitiated) { Self.hasTextLayer(url) }
        guard let hasText = await probe.value else { return .unreadable }
        guard hasText else { return .unread }
        store(nil, for: url)
        return .hasText
    }

    /// Text already recognised for this version of the file, without any work.
    func storedText(for url: URL) -> ScannedPDFText? {
        validEntry(for: url)?.scan
    }

    /// Every scan already read, wherever it is.
    func knownScans() -> [URL] {
        loadIfNeeded()
        return entries.filter { $0.value.scan != nil }.keys.sorted().map { URL(fileURLWithPath: $0) }
    }

    /// The scan's text, recognised now when it is not stored yet. nil when
    /// the file cannot be read or the task was cancelled half way.
    func text(for url: URL) async -> ScannedPDFText? {
        if let stored = storedText(for: url) { return stored }
        let before = Self.stamp(of: url)
        guard let scan = await recognize(url), !Task.isCancelled else { return nil }
        // A file rewritten while it was being read keeps no text.
        guard before != nil, before == Self.stamp(of: url) else { return scan }
        store(scan, for: url)
        save()
        return scan
    }

    /// Writes what `status` learned. `text` saves by itself.
    func save() {
        guard unsaved, let file else { return }
        entries = entries.filter { FileManager.default.fileExists(atPath: $0.key) }
        // A scan where nothing was recognised is not kept across launches:
        // it may have been a failure of the recogniser, not a blank page.
        let lasting = entries.filter { $0.value.scan?.isEmpty != true }
        do {
            let data = try JSONEncoder().encode(Snapshot(version: Self.formatVersion, entries: lasting))
            try OsaurusPaths.ensureExists(file.deletingLastPathComponent())
            try EncryptedFileStore.writePolicyAware(data, toPlaintextURL: file)
            if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            }
            unsaved = false
        } catch {
            // Only a cache: the text stays in memory and the next save retries.
        }
    }

    // MARK: - Entries

    private struct Stamp: Equatable {
        let modified: Date
        let size: Int
    }

    private static func stamp(of url: URL) -> Stamp? {
        // Attributes, not URL resource values: those are cached on the URL.
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
            let modified = attributes[.modificationDate] as? Date,
            let size = (attributes[.size] as? NSNumber)?.intValue
        else { return nil }
        return Stamp(modified: modified, size: size)
    }

    private static func key(_ url: URL) -> String {
        DocumentSearch.canonicalPath(url.standardizedFileURL.path)
    }

    private func validEntry(for url: URL) -> Entry? {
        loadIfNeeded()
        guard let entry = entries[Self.key(url)], let stamp = Self.stamp(of: url), entry.size == stamp.size,
            // Dates lose a fraction of a microsecond on their way through JSON.
            abs(entry.modified.timeIntervalSince(stamp.modified)) < 0.001
        else { return nil }
        return entry
    }

    private func store(_ scan: ScannedPDFText?, for url: URL) {
        guard let stamp = Self.stamp(of: url) else { return }
        loadIfNeeded()
        entries[Self.key(url)] = Entry(modified: stamp.modified, size: stamp.size, scan: scan)
        unsaved = true
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let file, let data = try? EncryptedFileStore.readPolicyAware(plaintextURL: file),
            let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
            snapshot.version == Self.formatVersion
        else { return }
        entries = snapshot.entries
    }

    /// Whether any page has text of its own, the test `PDFAdapter` uses.
    private static func hasTextLayer(_ url: URL) -> Bool? {
        guard let document = PDFDocument(url: url), !document.isLocked, document.pageCount > 0 else { return nil }
        return (0 ..< document.pageCount).contains { index in
            document.page(at: index)?.string?.contains { !$0.isWhitespace } == true
        }
    }
}
