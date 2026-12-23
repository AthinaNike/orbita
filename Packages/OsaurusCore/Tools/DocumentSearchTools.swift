//
//  DocumentSearchTools.swift
//  osaurus
//
//  ORBITA: `find_documents` and `open_document`, the "where is my file?"
//  pair every custom agent carries. Unlike `file_search` (which only walks
//  the chat's working folder), these search the user's home with Spotlight
//  (`mdfind`), so they work with no folder attached and in milliseconds.
//
//  - `folder` narrows the search to one place ("Documenti", "Download",
//    "~/Documents/Assicurazioni"): a broad search in the whole home drowns
//    the right file in noise, a narrow one finds it.
//  - Results are ranked (all words matched, words in the file name,
//    recency) and carry the modification date, size and a short snippet of
//    the matching text for PDF / Word / PowerPoint / Excel / plain text.
//  - When Spotlight finds nothing, file names are matched with typo and
//    accent tolerance by walking the folder (bounded).
//  - A single result is opened in its default app straight away; with
//    several, the model picks one and calls `open_document`.
//
//  Schemas stay small on purpose: the target local model is a 9B one.
//  Reads stay inside the home folder, never hidden folders or ~/Library
//  (iCloud Drive excepted), the same rule the office tools follow.
//

import Foundation

// MARK: - Shared search engine

enum DocumentSearch {
    /// Test seam: Spotlight. Given a folder and a plain Spotlight query,
    /// returns matching paths. nil means Spotlight is unavailable.
    nonisolated(unsafe) static var spotlight: @Sendable (URL, String) async -> [String]? = runMdfind
    /// Test seam: the extraction cache snippets read through.
    nonisolated(unsafe) static var extractionCache: DocumentTextExtractionCache = .shared
    /// Test seam: the recognised text of scanned PDFs.
    nonisolated(unsafe) static var scanStore: ScannedPDFTextStore = .shared
    /// Test seam: opening a document in its default app.
    nonisolated(unsafe) static var opener: @Sendable (URL) async -> Bool = { await AppleURLOpener.open($0) }

    static var homeDirectory: URL {
        if let override = ProcessInfo.processInfo.environment["ORBITA_SEARCH_HOME"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
                .standardizedFileURL
        }
        return FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
    }

    static let defaultMaxResults = 10
    static let maxMaxResults = 30
    /// Spotlight paths read per query before ranking.
    static let maxSpotlightPaths = 3000
    /// Entries visited by the name-only fallback walk.
    static let maxWalkEntries = 40_000
    /// No new PDF is opened, and no scan recognised, after this long.
    static let maxScanReadingSeconds: TimeInterval = 30
    /// Results that get a text snippet (extraction is the slow part).
    static let maxSnippets = 5

    // MARK: Types

    static let typeExtensions: [String: Set<String>] = [
        "pdf": ["pdf"],
        "word": ["doc", "docx", "pages", "rtf", "odt"],
        "excel": ["xls", "xlsx", "xlsm", "numbers", "csv", "ods"],
        "powerpoint": ["ppt", "pptx", "key", "odp"],
        "image": ["jpg", "jpeg", "png", "heic", "gif", "tif", "tiff", "webp"],
        "text": ["txt", "md", "markdown", "rtf"],
    ]
    static let documentPackageExtensions: Set<String> = ["pages", "numbers", "key", "rtfd"]
    static let typeNames = ["any", "pdf", "word", "excel", "powerpoint", "image", "text"]

    static func kind(forExtension ext: String) -> String {
        for name in ["pdf", "word", "excel", "powerpoint", "image", "text"]
        where typeExtensions[name]?.contains(ext) == true {
            return name
        }
        return ext.isEmpty ? "file" : ext
    }

    /// Accept the Italian names a model may pass for `type`.
    static func normalizeType(_ raw: String?) -> String? {
        guard let raw else { return "any" }
        let key = fold(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        switch key {
        case "", "any", "all", "tutti", "qualsiasi", "documento", "documenti": return "any"
        case "pdf": return "pdf"
        case "word", "doc", "docx", "testo word": return "word"
        case "excel", "xls", "xlsx", "foglio", "fogli di calcolo", "spreadsheet": return "excel"
        case "powerpoint", "ppt", "pptx", "presentazione", "presentation", "keynote": return "powerpoint"
        case "image", "images", "immagine", "immagini", "foto", "photo": return "image"
        case "text", "testo", "txt", "md", "markdown": return "text"
        default: return nil
        }
    }

    // MARK: Folder

    /// Folder aliases the model can pass (Italian and English Finder names).
    static func aliasFolder(_ key: String, home: URL) -> URL? {
        switch key {
        case "", "home", "inizio", "tutto", "tutti", "ovunque", "mac", "~", "~/":
            return home
        case "documenti", "documents", "documento":
            return home.appendingPathComponent("Documents", isDirectory: true)
        case "scrivania", "desktop":
            return home.appendingPathComponent("Desktop", isDirectory: true)
        case "download", "downloads", "scaricati":
            return home.appendingPathComponent("Downloads", isDirectory: true)
        case "icloud", "icloud drive":
            return home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        case "immagini", "pictures", "foto":
            return home.appendingPathComponent("Pictures", isDirectory: true)
        default:
            return nil
        }
    }

    enum FolderError: Error, Equatable {
        case outsideHome
        case hidden
        case notFound
    }

    /// The chat's working folder, when one is attached and inside the home:
    /// the default place to search and the base for relative folder names.
    static func workingFolder(home: URL = homeDirectory) -> URL? {
        guard let root = FolderToolHelpers.resolveRoot(fixed: nil) else { return nil }
        let resolved = root.standardizedFileURL.resolvingSymlinksInPath()
        let homePath = home.resolvingSymlinksInPath().path
        guard canonicalPath(resolved.path) == canonicalPath(homePath)
            || !isExcluded(path: resolved.path, homePath: homePath)
        else { return nil }
        return resolved
    }

    /// Resolve the model's `folder` to a directory inside the home folder.
    /// No `folder` means the working folder (or the whole home without one).
    /// A plain name such as "Assicurazioni" is tried inside the working
    /// folder, then the home, and then looked up by name in every subfolder,
    /// however deep, so the model never has to walk the tree level by level.
    static func resolveFolder(
        _ raw: String?, home: URL = homeDirectory, base: URL? = nil
    ) -> Result<URL, FolderError> {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let folded = fold(trimmed)
        var candidates: [URL] = []
        var byNameUnder: [URL] = []
        if trimmed.isEmpty {
            candidates = [base ?? home]
        } else if let alias = aliasFolder(folded, home: home) {
            candidates = [alias]
        } else if trimmed.hasPrefix("/") {
            candidates = [URL(fileURLWithPath: trimmed, isDirectory: true)]
        } else if trimmed.hasPrefix("~/") {
            candidates = [home.appendingPathComponent(String(trimmed.dropFirst(2)), isDirectory: true)]
        } else {
            // "Documenti/Assicurazioni" → alias for the first component.
            let parts = trimmed.split(separator: "/", maxSplits: 1).map(String.init)
            if parts.count == 2, let aliasBase = aliasFolder(fold(parts[0]), home: home) {
                candidates = [aliasBase.appendingPathComponent(parts[1], isDirectory: true)]
            } else {
                if let base { candidates.append(base.appendingPathComponent(trimmed, isDirectory: true)) }
                candidates.append(home.appendingPathComponent(trimmed, isDirectory: true))
                if !trimmed.contains("/") { byNameUnder = [base, home].compactMap { $0 } }
            }
        }
        let homePath = home.resolvingSymlinksInPath().path
        var firstError: FolderError = .notFound
        for candidate in candidates {
            switch check(candidate, homePath: homePath) {
            case .success(let url): return .success(url)
            case .failure(let error): if error != .notFound, firstError == .notFound { firstError = error }
            }
        }
        if firstError != .notFound { return .failure(firstError) }
        for root in byNameUnder {
            if let found = findFolder(named: folded, under: root, homePath: homePath) { return .success(found) }
        }
        return .failure(.notFound)
    }

    private static func check(_ candidate: URL, homePath: String) -> Result<URL, FolderError> {
        let url = candidate.standardizedFileURL.resolvingSymlinksInPath()
        let path = canonicalPath(url.path)
        let homePath = canonicalPath(homePath)
        guard path == homePath || path.hasPrefix(homePath + "/") else { return .failure(.outsideHome) }
        if path != homePath, isExcluded(path: path, homePath: homePath) { return .failure(.hidden) }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .failure(.notFound)
        }
        return .success(url)
    }

    /// The shallowest subfolder whose name matches `foldedName` (accents and
    /// case ignored), breadth first and bounded.
    static func findFolder(named foldedName: String, under root: URL, homePath: String) -> URL? {
        var queue: [URL] = [root.standardizedFileURL.resolvingSymlinksInPath()]
        var visited = 0
        var index = 0
        while index < queue.count {
            let folder = queue[index]
            index += 1
            guard
                let children = try? FileManager.default.contentsOfDirectory(
                    at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                    options: [.skipsHiddenFiles])
            else { continue }
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                visited += 1
                if visited > maxWalkEntries { return nil }
                let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                guard values?.isDirectory == true, values?.isPackage != true,
                    !isExcluded(path: child.path, homePath: homePath)
                else { continue }
                if fold(child.lastPathComponent) == foldedName { return child }
                queue.append(child)
            }
        }
        return nil
    }

    /// One spelling for paths under macOS's `/private` firmlinks: Foundation
    /// returns `/private/var/…` from directory listings but `/var/…` from
    /// `resolvingSymlinksInPath`, and the two must compare equal.
    static func canonicalPath(_ path: String) -> String {
        for prefix in ["/private/var/", "/private/tmp/", "/private/etc/"] where path.hasPrefix(prefix) {
            return String(path.dropFirst("/private".count))
        }
        return path
    }

    /// Hidden components, `~/Library` (except iCloud Drive) and the inside
    /// of packages such as `.app` are never searched or returned.
    static func isExcluded(path rawPath: String, homePath rawHomePath: String) -> Bool {
        let path = canonicalPath(rawPath)
        let homePath = canonicalPath(rawHomePath)
        guard path.hasPrefix(homePath + "/") else { return true }
        let relative = path.dropFirst(homePath.count + 1)
        let components = relative.split(separator: "/")
        if components.contains(where: { $0.hasPrefix(".") }) { return true }
        if components.first == "Library" {
            let icloud = "Library/Mobile Documents/com~apple~CloudDocs"
            if relative == icloud || relative.hasPrefix(icloud + "/") { return false }
            return true
        }
        // Files inside bundles (`Foo.app/Contents/…`, `Bar.photoslibrary/…`).
        for component in components.dropLast() {
            let ext = (component as NSString).pathExtension.lowercased()
            if ["app", "photoslibrary", "musiclibrary", "bundle", "framework", "xcodeproj", "xcworkspace"].contains(ext) {
                return true
            }
        }
        return false
    }

    // MARK: Text

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
    }

    /// Search words: folded, split on anything but letters and digits.
    /// Single letters are dropped unless they are all there is.
    static func words(_ query: String) -> [String] {
        let tokens = fold(query)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        var seen = Set<String>()
        let unique = tokens.filter { seen.insert($0).inserted }
        let meaningful = unique.filter { $0.count > 1 || $0.allSatisfy(\.isNumber) }
        return meaningful.isEmpty ? unique : meaningful
    }

    /// Edit distance with an early exit above `limit`.
    static func editDistance(_ a: String, _ b: String, limit: Int) -> Int {
        let a = Array(a), b = Array(b)
        if abs(a.count - b.count) > limit { return limit + 1 }
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            var rowMin = current[0]
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
                rowMin = min(rowMin, current[j])
            }
            if rowMin > limit { return limit + 1 }
            swap(&previous, &current)
        }
        return previous[b.count]
    }

    /// Whether `word` matches the file name: as a substring, or (typo
    /// tolerance) within edit distance 1 of a name token (2 from 7 letters).
    static func nameMatches(word: String, foldedName: String, tokens: [String]) -> Bool {
        if foldedName.contains(word) { return true }
        guard word.count >= 4 else { return false }
        let limit = word.count >= 7 ? 2 : 1
        return tokens.contains { token in
            token.count >= 3 && editDistance(word, token, limit: limit) <= limit
        }
    }

    static func nameTokens(_ foldedName: String) -> [String] {
        foldedName.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    // MARK: Spotlight

    /// Lets the cancellation handler and the timeout reach the process.
    final class ProcessBox: @unchecked Sendable {
        let process = Process()
        func terminate() { if process.isRunning { process.terminate() } }
    }

    @Sendable
    static func runMdfind(folder: URL, query: String) async -> [String]? {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/mdfind") else { return nil }
        let box = ProcessBox()
        return await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) {
                DocumentSearch.runMdfindBlocking(box, folder: folder, query: query)
            }.value
        } onCancel: {
            box.terminate()
        }
    }

    private static func runMdfindBlocking(_ box: ProcessBox, folder: URL, query: String) -> [String]? {
        let process = box.process
        process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        process.arguments = ["-onlyin", folder.path, query]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        // A stuck query is killed after 15 s.
        let watchdog = DispatchWorkItem { box.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: watchdog)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        watchdog.cancel()
        process.waitUntilExit()
        guard process.terminationStatus == 0 || !data.isEmpty else { return nil }
        return String(decoding: data, as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: true)
            .prefix(maxSpotlightPaths)
            .map(String.init)
    }

    // MARK: Search

    struct Hit {
        let url: URL
        var matchedWords: Set<String>
        var matchesAllWords: Bool
        var nameMatchCount: Int = 0
        var modified: Date = .distantPast
        var size: Int = 0
        var score: Double = 0
        var fuzzyName = false
    }

    struct Outcome {
        var hits: [Hit]
        var total: Int
        var usedSpotlight: Bool
        var usedNameFallback: Bool
        /// PDFs that may be scans and were not read, so not searched inside.
        var unreadPDFs = 0
    }

    static func search(
        words: [String],
        rawQuery: String,
        folder: URL,
        type: String,
        days: Int?,
        now: Date = Date()
    ) async throws -> Outcome {
        let homePath = homeDirectory.resolvingSymlinksInPath().path
        let allowed = type == "any" ? nil : typeExtensions[type]
        let since = days.map { now.addingTimeInterval(-Double($0) * 86_400) }
        var hits: [String: Hit] = [:]
        var usedSpotlight = false

        func accept(_ path: String) -> URL? {
            let url = URL(fileURLWithPath: path)
            if isExcluded(path: url.path, homePath: homePath) { return nil }
            if let allowed, !allowed.contains(url.pathExtension.lowercased()) { return nil }
            return url
        }

        // 1. All words together (Spotlight ANDs them, accent-insensitive,
        //    name and content).
        if let paths = await spotlight(folder, rawQuery) {
            usedSpotlight = true
            for path in paths {
                guard let url = accept(path) else { continue }
                hits[canonicalPath(url.path)] = Hit(url: url, matchedWords: Set(words), matchesAllWords: true)
            }
        }
        try Task.checkCancellation()

        // 2. Few full matches: each word alone, ranked by how many it hits.
        if usedSpotlight, words.count > 1, hits.count < 5 {
            for word in words.prefix(6) where word.count >= 3 || (word.count == 2 && word.allSatisfy(\.isNumber)) {
                try Task.checkCancellation()
                guard let paths = await spotlight(folder, word) else { continue }
                for path in paths {
                    guard let url = accept(path) else { continue }
                    hits[canonicalPath(url.path), default: Hit(url: url, matchedWords: [], matchesAllWords: false)]
                        .matchedWords.insert(word)
                }
            }
        }

        // 3. Scanned PDFs, whose text Spotlight does not have.
        var unreadPDFs = 0
        if allowed?.contains("pdf") ?? true {
            let found = try await searchScans(
                words: words, folder: folder, homePath: homePath, since: since,
                skipping: Set(hits.filter { $0.value.matchesAllWords }.keys))
            unreadPDFs = found.unread
            // One word out of many is only worth showing when nothing better
            // turned up: receipts all look alike.
            let anyFull = found.hits.contains(where: \.matchesAllWords) || hits.values.contains(where: \.matchesAllWords)
            for hit in found.hits where hit.matchesAllWords || !anyFull {
                let key = canonicalPath(hit.url.path)
                hits[key, default: hit].matchedWords.formUnion(hit.matchedWords)
                if hit.matchesAllWords { hits[key]?.matchesAllWords = true }
            }
        }

        // 4. Nothing at all: file names with typo / accent tolerance.
        var usedNameFallback = false
        if hits.isEmpty {
            usedNameFallback = true
            for hit in try walkNames(words: words, folder: folder, homePath: homePath, allowed: allowed) {
                hits[canonicalPath(hit.url.path)] = hit
            }
        }

        // Attributes, filters, score.
        var ranked: [Hit] = []
        for var hit in hits.values {
            let values = try? hit.url.resourceValues(forKeys: [
                .contentModificationDateKey, .fileSizeKey, .isRegularFileKey, .isPackageKey,
            ])
            // Plain files, plus document packages (`.pages`, `.key`, `.rtfd`);
            // never folders or apps.
            let isDocumentPackage =
                values?.isPackage == true && documentPackageExtensions.contains(hit.url.pathExtension.lowercased())
            guard values?.isRegularFile == true || isDocumentPackage else { continue }
            hit.modified = values?.contentModificationDate ?? .distantPast
            hit.size = values?.fileSize ?? 0
            if let since, hit.modified < since { continue }
            let foldedName = fold(hit.url.lastPathComponent)
            let tokens = nameTokens(foldedName)
            hit.nameMatchCount = words.filter { nameMatches(word: $0, foldedName: foldedName, tokens: tokens) }.count
            let coverage = words.isEmpty ? 1 : Double(hit.matchedWords.count) / Double(words.count)
            var score = coverage * 10
            if hit.matchesAllWords { score += 5 }
            score += Double(hit.nameMatchCount) * 3
            if !words.isEmpty, hit.nameMatchCount == words.count { score += 4 }
            let age = now.timeIntervalSince(hit.modified)
            if age < 30 * 86_400 { score += 1.5 } else if age < 365 * 86_400 { score += 0.75 }
            hit.score = score
            ranked.append(hit)
        }
        ranked.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.modified > $1.modified
        }
        // With full matches, drop hits that matched only one word of many.
        if ranked.contains(where: { $0.matchesAllWords }), words.count > 2 {
            ranked.removeAll { !$0.matchesAllWords && $0.matchedWords.count < 2 && $0.nameMatchCount < 2 }
        }
        return Outcome(
            hits: ranked, total: ranked.count, usedSpotlight: usedSpotlight, usedNameFallback: usedNameFallback,
            unreadPDFs: unreadPDFs)
    }

    /// Scanned PDFs under `folder` whose recognised text (or name) has the
    /// words. In one folder, scans never seen before are read now, within a
    /// time limit; in the whole home only those already read are searched,
    /// because opening every PDF of the Mac would take minutes.
    static func searchScans(
        words: [String], folder: URL, homePath: String, since: Date?, skipping: Set<String>
    ) async throws -> (hits: [Hit], unread: Int) {
        guard !words.isEmpty else { return ([], 0) }
        let readsNew = canonicalPath(folder.path) != canonicalPath(homePath)
        var pdfs: [URL] = []
        if readsNew {
            try walk(folder: folder, homePath: homePath, allowed: ["pdf"]) { pdfs.append($0) }
        } else {
            pdfs = await scanStore.knownScans().filter { !isExcluded(path: $0.path, homePath: homePath) }
        }
        pdfs.removeAll { url in
            if skipping.contains(canonicalPath(url.path)) { return true }
            guard let since else { return false }
            let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return modified.map { $0 < since } ?? false
        }
        let deadline = Date().addingTimeInterval(maxScanReadingSeconds)
        var hits: [Hit] = []
        var unread = 0
        for url in pdfs {
            try Task.checkCancellation()
            var text = await scanStore.storedText(for: url)
            if text == nil, readsNew {
                guard Date() < deadline else {
                    unread += 1
                    continue
                }
                switch await scanStore.status(of: url) {
                case .hasText, .unreadable: continue
                case .read(let known): text = known
                case .unread: text = await scanStore.text(for: url)
                }
            }
            guard let text else { continue }
            let haystack = fold(([url.lastPathComponent] + text.pages.flatMap { $0 }).joined(separator: " "))
            let matched = Set(words.filter { haystack.contains($0) })
            guard !matched.isEmpty else { continue }
            hits.append(Hit(url: url, matchedWords: matched, matchesAllWords: matched.count == words.count))
        }
        await scanStore.save()
        try Task.checkCancellation()
        return (hits, unread)
    }

    /// Visits the files under `folder` with one of the `allowed` extensions,
    /// never hidden or excluded places, up to `maxWalkEntries` entries.
    static func walk(
        folder: URL, homePath: String, allowed: Set<String>?, visit: (URL) throws -> Void
    ) throws {
        guard
            let enumerator = FileManager.default.enumerator(
                at: folder,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            )
        else { return }
        var visited = 0
        while let url = enumerator.nextObject() as? URL {
            visited += 1
            if visited > maxWalkEntries { break }
            if visited % 500 == 0 { try Task.checkCancellation() }
            if isExcluded(path: url.path, homePath: homePath) {
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    enumerator.skipDescendants()
                }
                continue
            }
            if let allowed, !allowed.contains(url.pathExtension.lowercased()) { continue }
            try visit(url)
        }
    }

    /// Name-only walk used when Spotlight is off or finds nothing.
    static func walkNames(words: [String], folder: URL, homePath: String, allowed: Set<String>?) throws -> [Hit] {
        guard !words.isEmpty else { return [] }
        var hits: [Hit] = []
        try walk(folder: folder, homePath: homePath, allowed: allowed) { url in
            let foldedName = fold(url.lastPathComponent)
            let tokens = nameTokens(foldedName)
            let matched = words.filter { nameMatches(word: $0, foldedName: foldedName, tokens: tokens) }
            // Most words must match: one stray word of three may be missing.
            let needed = words.count <= 2 ? words.count : words.count - 1
            guard matched.count >= needed else { return }
            var hit = Hit(url: url, matchedWords: Set(matched), matchesAllWords: false)
            hit.fuzzyName = true
            hits.append(hit)
        }
        return hits
    }

    // MARK: Snippet

    /// A short excerpt around the first query word in the document text.
    static func snippet(for url: URL, words: [String]) async -> String? {
        guard !words.isEmpty else { return nil }
        let ext = url.pathExtension.lowercased()
        var units: [DocumentSearchUnit] = []
        if DocumentTextExtractionCache.isSearchableDocument(extension: ext) {
            guard let extracted = try? await extractionCache.units(for: url, recognizeScans: false)
            else { return nil }
            units = extracted.units
        } else if ["txt", "md", "markdown", "csv"].contains(ext) {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            let data = (try? handle.read(upToCount: 1_000_000)) ?? Data()
            units = [DocumentSearchUnit(locator: "", text: String(decoding: data, as: UTF8.self))]
        } else {
            return nil
        }
        for word in words {
            for unit in units {
                let folded = fold(unit.text)
                guard let range = folded.range(of: word) else { continue }
                let offset = folded.distance(from: folded.startIndex, to: range.lowerBound)
                let text = unit.text
                let start = max(0, offset - 80)
                let startIndex = text.index(text.startIndex, offsetBy: min(start, text.count))
                let endIndex = text.index(startIndex, offsetBy: min(220, text.distance(from: startIndex, to: text.endIndex)))
                var excerpt = String(text[startIndex..<endIndex])
                    .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if start > 0 { excerpt = "…" + excerpt }
                if endIndex < text.endIndex { excerpt += "…" }
                return unit.locator.isEmpty ? excerpt : "[\(unit.locator)] \(excerpt)"
            }
        }
        return nil
    }

    // MARK: Display

    static func displayPath(_ url: URL) -> String {
        let home = canonicalPath(homeDirectory.resolvingSymlinksInPath().path)
        let path = canonicalPath(url.path)
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    static func dayString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    static func sizeString(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// Opening a window only makes sense when someone is at this Mac.
    static var canOpenOnThisMac: Bool {
        !ChatExecutionContext.isExternalSurface && !ChatExecutionContext.isUnattendedDispatch
    }
}

// MARK: - find_documents

final class FindDocumentsTool: OsaurusTool, @unchecked Sendable {
    static let toolName = "find_documents"
    let name = FindDocumentsTool.toolName
    let description =
        "Find a document on this Mac with Spotlight, by words in its name or text "
        + "(e.g. {\"query\": \"polizza drone DJI Mini\", \"folder\": \"Documenti\"}). "
        + "It searches every subfolder, however deep, so never browse folders one level at a time to find a file. "
        + "Pass `folder` whenever the user names one (a plain name like \"Assicurazioni\" is found at any depth). "
        + "Scanned PDFs are searched too when you pass a folder. "
        + "Results are ranked, newest first on ties, with date, size and a text snippet. "
        + "If exactly one document is found it is opened for the user. "
        + "Always tell the user the `path` of the document you mean."

    let parameters: JSONValue? = .object([
        "type": .string("object"),
        "additionalProperties": .bool(false),
        "properties": .object([
            "query": .object([
                "type": .string("string"),
                "description": .string(
                    "Words to find in the file name or text, e.g. \"polizza drone DJI Mini 4\". "
                        + "Accents and case do not matter."
                ),
            ]),
            "folder": .object([
                "type": .string("string"),
                "description": .string(
                    "Where to search: \"Documenti\", \"Scrivania\", \"Download\", \"iCloud\", or a path "
                        + "such as \"~/Documents/Assicurazioni\", or just a folder name. Default: the chat's working folder, "
                        + "else the whole home folder."
                ),
            ]),
            "type": .object([
                "type": .string("string"),
                "enum": .array(DocumentSearch.typeNames.map { .string($0) }),
                "description": .string("Only this kind of file. Default: any."),
            ]),
            "days": .object([
                "type": .string("integer"),
                "description": .string("Only files changed in the last N days, e.g. 30 for \"last month\"."),
            ]),
            "max_results": .object([
                "type": .string("integer"),
                "description": .string(
                    "How many results (default \(DocumentSearch.defaultMaxResults), max \(DocumentSearch.maxMaxResults))."
                ),
            ]),
        ]),
        "required": .array([.string("query")]),
    ])

    var parameterOrder: [String]? { ["query", "folder", "type", "days", "max_results"] }

    init() {}

    var canExposeToSpawnedOperation: Bool { true }

    func spawnedOperationCancellationSupport(argumentsJSON _: String) -> SpawnedOperationCancellationSupport {
        .cooperative
    }

    func execute(argumentsJSON: String) async throws -> String {
        let argsReq = requireArgumentsDictionary(argumentsJSON, tool: name)
        guard case .value(let args) = argsReq else { return argsReq.failureEnvelope ?? "" }
        let queryReq = requireString(args, "query", expected: "words to find, e.g. \"polizza drone\"", tool: name)
        guard case .value(let query) = queryReq else { return queryReq.failureEnvelope ?? "" }
        let folderReq = optionalString(args, "folder", expected: "a folder such as \"Documenti\"", tool: name)
        guard case .value(let folderArg) = folderReq else { return folderReq.failureEnvelope ?? "" }
        let typeReq = optionalString(args, "type", expected: DocumentSearch.typeNames.joined(separator: "|"), tool: name)
        guard case .value(let typeArg) = typeReq else { return typeReq.failureEnvelope ?? "" }

        guard let type = DocumentSearch.normalizeType(typeArg) else {
            return ToolEnvelope.failure(
                kind: .invalidArgs,
                message: "`type` must be one of \(DocumentSearch.typeNames.joined(separator: ", ")). Got `\(typeArg ?? "")`.",
                field: "type", expected: DocumentSearch.typeNames.joined(separator: "|"), tool: name)
        }
        let days = Self.intValue(args["days"]).flatMap { $0 > 0 ? $0 : nil }
        let maxResults = min(
            max(Self.intValue(args["max_results"]) ?? DocumentSearch.defaultMaxResults, 1),
            DocumentSearch.maxMaxResults)

        let words = DocumentSearch.words(query)
        let rawQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !rawQuery.isEmpty else {
            return ToolEnvelope.failure(
                kind: .invalidArgs, message: "`query` needs at least one word to find.",
                field: "query", expected: "words such as \"polizza drone\"", tool: name)
        }

        let folder: URL
        switch DocumentSearch.resolveFolder(folderArg, base: DocumentSearch.workingFolder()) {
        case .success(let url):
            folder = url
        case .failure(let error):
            let shown = folderArg ?? ""
            switch error {
            case .notFound:
                return ToolEnvelope.failure(
                    kind: .notFound,
                    message: "There is no folder `\(shown)`. Use \"Documenti\", \"Scrivania\", \"Download\", "
                        + "\"iCloud\", a path such as \"~/Documents/Assicurazioni\", or leave `folder` out.",
                    tool: name)
            case .outsideHome:
                return ToolEnvelope.failure(
                    kind: .invalidArgs, message: "`folder` must be inside the home folder. Got `\(shown)`.",
                    field: "folder", expected: "a folder such as \"Documenti\"", tool: name)
            case .hidden:
                return ToolEnvelope.failure(
                    kind: .invalidArgs, message: "`folder` points to a hidden or system folder, which is never searched.",
                    field: "folder", expected: "a folder such as \"Documenti\"", tool: name)
            }
        }

        let outcome = try await DocumentSearch.search(
            words: words, rawQuery: rawQuery, folder: folder, type: type, days: days)
        let shown = Array(outcome.hits.prefix(maxResults))

        var results: [[String: Any]] = []
        for (index, hit) in shown.enumerated() {
            try Task.checkCancellation()
            var entry: [String: Any] = [
                "rank": index + 1,
                "path": DocumentSearch.displayPath(hit.url),
                "name": hit.url.lastPathComponent,
                "kind": DocumentSearch.kind(forExtension: hit.url.pathExtension.lowercased()),
                "modified": DocumentSearch.dayString(hit.modified),
                "size": DocumentSearch.sizeString(hit.size),
            ]
            if outcome.usedNameFallback {
                entry["match"] = "similar file name"
            } else if !hit.matchesAllWords {
                entry["match"] = "\(hit.matchedWords.count) of \(words.count) words"
            }
            if index < DocumentSearch.maxSnippets, let snippet = await DocumentSearch.snippet(for: hit.url, words: words) {
                entry["snippet"] = snippet
            }
            results.append(entry)
        }

        var payload: [String: Any] = [
            "query": rawQuery,
            "folder": DocumentSearch.displayPath(folder),
            "total": outcome.total,
            "results": results,
        ]
        var notes: [String] = []
        if !outcome.usedSpotlight {
            notes.append("Spotlight is not available, so only file names and scanned PDFs were matched.")
        }
        if outcome.unreadPDFs > 0 {
            notes.append(
                "\(outcome.unreadPDFs) PDF(s) that may be scans were not read yet: call `find_documents` again "
                    + "to continue, or pass a smaller `folder`.")
        }
        if !notes.isEmpty { payload["note"] = notes.joined(separator: " ") }

        if shown.count == 1, let only = shown.first {
            if DocumentSearch.canOpenOnThisMac, await DocumentSearch.opener(only.url) {
                payload["opened"] = DocumentSearch.displayPath(only.url)
                payload["next"] = "The document is open on the Mac. Tell the user its path."
            } else {
                payload["next"] = "Tell the user the path of the document."
            }
        } else if shown.isEmpty {
            payload["next"] =
                folder.path == DocumentSearch.homeDirectory.resolvingSymlinksInPath().path
                ? "Nothing found. Try fewer or different words, or pass `folder` (ask the user which one): "
                    + "scanned PDFs never read before are searched only inside a folder."
                : "Nothing found in this folder. Try fewer words, another folder, or `folder: \"home\"` for the whole home."
        } else {
            payload["next"] =
                "Pick the document the user wants (ask if unsure), call `open_document` with its `path`, "
                + "and tell the user the path."
        }
        return ToolEnvelope.success(tool: name, result: payload)
    }

    static func intValue(_ raw: Any?) -> Int? {
        switch raw {
        case let value as Int: return value
        case let value as Double: return Int(value)
        case let value as NSNumber: return value.intValue
        case let value as String: return Int(value.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }
}

// MARK: - open_document

final class OpenDocumentTool: OsaurusTool, @unchecked Sendable {
    static let toolName = "open_document"
    let name = OpenDocumentTool.toolName
    let description =
        "Open a document in its default app on this Mac (Anteprima, Word, Pages, …). "
        + "Pass the `path` returned by `find_documents`, e.g. {\"path\": \"~/Documents/polizza.pdf\"}. "
        + "Then tell the user the path."

    let parameters: JSONValue? = .object([
        "type": .string("object"),
        "additionalProperties": .bool(false),
        "properties": .object([
            "path": .object([
                "type": .string("string"),
                "description": .string("The document's path, e.g. \"~/Documents/Assicurazioni/polizza.pdf\"."),
            ])
        ]),
        "required": .array([.string("path")]),
    ])

    init() {}

    func execute(argumentsJSON: String) async throws -> String {
        let argsReq = requireArgumentsDictionary(argumentsJSON, tool: name)
        guard case .value(let args) = argsReq else { return argsReq.failureEnvelope ?? "" }
        let pathReq = requireString(args, "path", expected: "a path such as \"~/Documents/file.pdf\"", tool: name)
        guard case .value(let raw) = pathReq else { return pathReq.failureEnvelope ?? "" }

        let home = DocumentSearch.homeDirectory
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let url: URL
        if trimmed.hasPrefix("/") {
            url = URL(fileURLWithPath: trimmed)
        } else if trimmed.hasPrefix("~/") {
            url = home.appendingPathComponent(String(trimmed.dropFirst(2)))
        } else {
            url = home.appendingPathComponent(trimmed)
        }
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        let homePath = home.resolvingSymlinksInPath().path
        guard !DocumentSearch.isExcluded(path: resolved.path, homePath: homePath) else {
            return ToolEnvelope.failure(
                kind: .invalidArgs,
                message: "`path` must be a document in the home folder, outside hidden and system folders. Got `\(raw)`.",
                field: "path", expected: "a path returned by `find_documents`", tool: name)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory) else {
            return ToolEnvelope.failure(
                kind: .notFound,
                message: "No document at `\(raw)`. Search again with `find_documents` and copy its `path`.",
                tool: name)
        }
        let display = DocumentSearch.displayPath(resolved)
        guard DocumentSearch.canOpenOnThisMac else {
            return ToolEnvelope.success(
                tool: name,
                result: ["path": display, "opened": false, "next": "Nobody is at the Mac: tell the user the path."])
        }
        guard await DocumentSearch.opener(resolved) else {
            return ToolEnvelope.failure(
                kind: .executionError,
                message: "macOS could not open `\(display)` (no app for this kind of file?). Tell the user the path.",
                tool: name, retryable: false)
        }
        return ToolEnvelope.success(
            tool: name, result: ["path": display, "opened": true, "next": "Tell the user the path."])
    }
}
