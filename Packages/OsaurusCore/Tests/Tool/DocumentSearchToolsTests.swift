//
//  DocumentSearchToolsTests.swift
//  osaurusTests
//
//  ORBITA `find_documents` / `open_document`: folder aliases and the home
//  boundary, accent and typo tolerance, ranking, type and date filters, the
//  name-only fallback when Spotlight finds nothing, snippets, and opening a
//  single result. Spotlight and the opener are stubbed, and the home folder
//  is a temp dir (`ORBITA_SEARCH_HOME`, under `/private/var` on macOS, which
//  also pins the `/private` path spelling), so nothing touches the real Mac.
//

import Foundation
import Testing

@testable import OsaurusCore

@Suite(.serialized)
struct DocumentSearchToolsTests {

    // MARK: Fixture

    /// A fake home with Documents, Downloads, a hidden folder and Library.
    private final class Fixture: @unchecked Sendable {
        let home: URL
        var opened: [URL] = []
        private let previousHome: String?
        private let previousSpotlight = DocumentSearch.spotlight
        private let previousOpener = DocumentSearch.opener
        private let previousCache = DocumentSearch.extractionCache
        private let previousScans = DocumentSearch.scanStore

        init() throws {
            let base = FileManager.default.temporaryDirectory
                .appendingPathComponent("orbita-docsearch-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            home = base.resolvingSymlinksInPath()
            previousHome = ProcessInfo.processInfo.environment["ORBITA_SEARCH_HOME"]
            setenv("ORBITA_SEARCH_HOME", home.path, 1)
            // Own cache: `FileSearchDocumentsTests` counts the shared one.
            useScans(ScannedPDFTextStore(file: nil, recognize: { _ in nil }))
            DocumentSearch.opener = { [weak self] url in
                self?.opened.append(url)
                return true
            }
        }

        deinit {
            if let previousHome { setenv("ORBITA_SEARCH_HOME", previousHome, 1) } else { unsetenv("ORBITA_SEARCH_HOME") }
            DocumentSearch.spotlight = previousSpotlight
            DocumentSearch.opener = previousOpener
            DocumentSearch.extractionCache = previousCache
            DocumentSearch.scanStore = previousScans
            try? FileManager.default.removeItem(at: home)
        }

        func useScans(_ store: ScannedPDFTextStore) {
            DocumentSearch.scanStore = store
            DocumentSearch.extractionCache = DocumentTextExtractionCache(scans: store)
        }

        /// A PDF with one blank page: no text layer, like a scan.
        func scan(_ relative: String) throws -> URL {
            let url = try file(relative)
            try ScanFixture.writeBlankPDF(to: url)
            return url
        }

        @discardableResult
        func file(_ relative: String, _ text: String = "x", daysAgo: Double = 0) throws -> URL {
            let url = home.appendingPathComponent(relative)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
            let date = Date().addingTimeInterval(-daysAgo * 86_400)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
            return url
        }

        /// Spotlight stub: a path matches when every query word is in its
        /// folded name or text, like a plain `mdfind` query.
        func stubSpotlight(_ files: [URL]) {
            DocumentSearch.spotlight = { folder, query in
                let words = DocumentSearch.words(query)
                return files.filter { url in
                    guard url.path.hasPrefix(folder.path + "/") else { return false }
                    let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                    let haystack = DocumentSearch.fold(url.lastPathComponent + " " + text)
                    return words.allSatisfy { haystack.contains($0) }
                }.map(\.path)
            }
        }
    }

    private func decode(_ json: String) throws -> [String: Any] {
        let data = try #require(json.data(using: .utf8))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func find(_ args: [String: Any]) async throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: args)
        return try decode(try await FindDocumentsTool().execute(argumentsJSON: String(decoding: data, as: UTF8.self)))
    }

    // MARK: Helpers

    @Test func wordsFoldAccentsAndCase() {
        #expect(DocumentSearch.words("Polizza  DRONE perché, DJI-Mini 4") == ["polizza", "drone", "perche", "dji", "mini", "4"])
    }

    @Test func nameMatchingToleratesOneTypo() {
        let name = DocumentSearch.fold("Polizza_Assicurazione_Drone.pdf")
        let tokens = DocumentSearch.nameTokens(name)
        #expect(DocumentSearch.nameMatches(word: "polizza", foldedName: name, tokens: tokens))
        #expect(DocumentSearch.nameMatches(word: "polizaa", foldedName: name, tokens: tokens))
        #expect(DocumentSearch.nameMatches(word: "assicurazone", foldedName: name, tokens: tokens))
        #expect(!DocumentSearch.nameMatches(word: "fattura", foldedName: name, tokens: tokens))
    }

    @Test func folderAliasesStayInsideHome() throws {
        let fixture = try Fixture()
        try fixture.file("Documents/Assicurazioni/a.pdf")
        try fixture.file("Downloads/b.pdf")
        try fixture.file(".segreti/c.txt")
        let home = fixture.home
        #expect(try DocumentSearch.resolveFolder("Documenti", home: home).get().lastPathComponent == "Documents")
        #expect(try DocumentSearch.resolveFolder("download", home: home).get().lastPathComponent == "Downloads")
        #expect(
            try DocumentSearch.resolveFolder("Documenti/Assicurazioni", home: home).get().lastPathComponent
                == "Assicurazioni")
        #expect(
            try DocumentSearch.resolveFolder("~/Documents/Assicurazioni", home: home).get().lastPathComponent
                == "Assicurazioni")
        #expect(try DocumentSearch.resolveFolder(nil, home: home).get().path == home.path)
        #expect(DocumentSearch.resolveFolder("/etc", home: home) == .failure(.outsideHome))
        #expect(DocumentSearch.resolveFolder("~/.segreti", home: home) == .failure(.hidden))
        #expect(DocumentSearch.resolveFolder("Fatture", home: home) == .failure(.notFound))
    }

    // MARK: find_documents

    @Test func singleResultInNamedFolderIsOpenedWithPath() async throws {
        let fixture = try Fixture()
        let policy = try fixture.file(
            "Documents/Assicurazioni/Polizza drone.txt", "Polizza RC per drone DJI Mini 4 Pro, numero 1234.")
        let other = try fixture.file("Documents/Lavoro/Riunione.txt", "Si parla di un drone in ufficio.")
        fixture.stubSpotlight([policy, other])

        let dict = try await find(["query": "polizza drone mini", "folder": "Documenti"])
        #expect(dict["ok"] as? Bool == true)
        let result = try #require(dict["result"] as? [String: Any])
        let results = try #require(result["results"] as? [[String: Any]])
        #expect(results.count == 1)
        #expect(results.first?["path"] as? String == "~/Documents/Assicurazioni/Polizza drone.txt")
        #expect((results.first?["snippet"] as? String)?.contains("DJI Mini 4") == true)
        #expect(result["opened"] as? String == "~/Documents/Assicurazioni/Polizza drone.txt")
        #expect(fixture.opened.map(\.lastPathComponent) == ["Polizza drone.txt"])
    }

    @Test func rankingPrefersAllWordsAndNameMatches() async throws {
        let fixture = try Fixture()
        let best = try fixture.file("Documents/Polizza drone.txt", "contratto", daysAgo: 400)
        let content = try fixture.file("Documents/note.txt", "la polizza del drone è scaduta", daysAgo: 1)
        let partial = try fixture.file("Documents/Polizza auto.txt", "auto", daysAgo: 1)
        fixture.stubSpotlight([best, content, partial])

        let dict = try await find(["query": "polizza drone"])
        let result = try #require(dict["result"] as? [String: Any])
        let names = try #require(result["results"] as? [[String: Any]]).compactMap { $0["name"] as? String }
        #expect(names.first == "Polizza drone.txt")
        #expect(names.contains("note.txt"))
        #expect(result["opened"] == nil, "several results: nothing is opened")
        #expect(fixture.opened.isEmpty)
        #expect((result["next"] as? String)?.contains("open_document") == true)
    }

    @Test func typeAndDaysFilter() async throws {
        let fixture = try Fixture()
        let oldPdf = try fixture.file("Documents/fattura enel.pdf", "x", daysAgo: 90)
        let newPdf = try fixture.file("Documents/fattura gas.pdf", "x", daysAgo: 3)
        let newTxt = try fixture.file("Documents/fattura appunti.txt", "x", daysAgo: 3)
        fixture.stubSpotlight([oldPdf, newPdf, newTxt])

        let dict = try await find(["query": "fattura", "type": "pdf", "days": 30])
        let result = try #require(dict["result"] as? [String: Any])
        let names = try #require(result["results"] as? [[String: Any]]).compactMap { $0["name"] as? String }
        #expect(names == ["fattura gas.pdf"])
    }

    @Test func hiddenAndLibraryPathsAreNeverReturned() async throws {
        let fixture = try Fixture()
        let hidden = try fixture.file(".config/polizza.txt")
        let library = try fixture.file("Library/Caches/polizza.txt")
        let icloud = try fixture.file("Library/Mobile Documents/com~apple~CloudDocs/polizza.txt")
        fixture.stubSpotlight([hidden, library, icloud])

        let dict = try await find(["query": "polizza"])
        let result = try #require(dict["result"] as? [String: Any])
        let paths = try #require(result["results"] as? [[String: Any]]).compactMap { $0["path"] as? String }
        #expect(paths == ["~/Library/Mobile Documents/com~apple~CloudDocs/polizza.txt"])
    }

    @Test func typoFallsBackToSimilarFileNames() async throws {
        let fixture = try Fixture()
        try fixture.file("Documents/Assicurazione_Drone_2026.pdf")
        try fixture.file("Documents/Altro.pdf")
        DocumentSearch.spotlight = { _, _ in [] }

        let dict = try await find(["query": "asicurazione drone", "folder": "Documenti"])
        let result = try #require(dict["result"] as? [String: Any])
        let results = try #require(result["results"] as? [[String: Any]])
        #expect(results.compactMap { $0["name"] as? String } == ["Assicurazione_Drone_2026.pdf"])
        #expect(results.first?["match"] as? String == "similar file name")
    }

    @Test func missingFolderAndBadTypeAreTypedFailures() async throws {
        let fixture = try Fixture()
        fixture.stubSpotlight([])
        let missing = try await find(["query": "polizza", "folder": "Fatture"])
        #expect(missing["ok"] as? Bool == false)
        #expect(missing["kind"] as? String == "not_found")
        let badType = try await find(["query": "polizza", "type": "video"])
        #expect(badType["kind"] as? String == "invalid_args")
        #expect(badType["field"] as? String == "type")
        // Italian type names are accepted.
        let italian = try await find(["query": "polizza", "type": "presentazione"])
        #expect(italian["ok"] as? Bool == true)
    }

    // MARK: Scanned PDFs

    @Test func scanIsFoundByItsRecognisedTextInANamedFolder() async throws {
        let fixture = try Fixture()
        _ = try fixture.scan("Documents/Studio/Spese mediche/scansione_1.pdf")
        _ = try fixture.scan("Documents/Studio/Spese mediche/scansione_2.pdf")
        let reads = ScanFixture.Counter()
        fixture.useScans(
            ScannedPDFTextStore(file: nil) { url in
                await reads.add()
                let name = url.lastPathComponent == "scansione_1.pdf" ? "Caterina Lomuscino" : "Nevio Corbascio"
                return ScannedPDFText(pages: [["Ricevuta sanitaria", name, "Totale € 282,32"]], totalPages: 1)
            })
        fixture.stubSpotlight([])

        let dict = try await find(["query": "ricevuta lomuscino", "folder": "Documenti"])
        let result = try #require(dict["result"] as? [String: Any])
        let results = try #require(result["results"] as? [[String: Any]])
        #expect(results.compactMap { $0["name"] as? String } == ["scansione_1.pdf"], "the other receipt matches one word only")
        #expect((results.first?["snippet"] as? String)?.hasPrefix("[page 1, OCR]") == true)
        #expect(await reads.count == 2)

        // Read once: the next search, even in the whole home, reuses the text.
        let again = try await find(["query": "corbascio"])
        let names = try #require((again["result"] as? [String: Any])?["results"] as? [[String: Any]])
        #expect(names.compactMap { $0["name"] as? String } == ["scansione_2.pdf"])
        #expect(await reads.count == 2)
    }

    @Test func wholeHomeSearchDoesNotReadNewScans() async throws {
        let fixture = try Fixture()
        _ = try fixture.scan("Documents/scansione.pdf")
        let reads = ScanFixture.Counter()
        fixture.useScans(
            ScannedPDFTextStore(file: nil) { _ in
                await reads.add()
                return ScannedPDFText(pages: [["Lomuscino"]], totalPages: 1)
            })
        fixture.stubSpotlight([])
        let dict = try await find(["query": "lomuscino"])
        let result = try #require(dict["result"] as? [String: Any])
        #expect((result["results"] as? [[String: Any]])?.isEmpty == true)
        #expect((result["next"] as? String)?.contains("scanned PDFs") == true)
        #expect(await reads.count == 0)
    }

    // MARK: Nested folders

    @Test func folderNameIsFoundAtAnyDepth() throws {
        let fixture = try Fixture()
        try fixture.file("Documents/Casa/Contratti/2025/Assicurazioni/polizza.pdf")
        let home = fixture.home
        let documents = home.appendingPathComponent("Documents")
        let found = try DocumentSearch.resolveFolder("assicurazioni", home: home, base: documents).get()
        #expect(found.path.hasSuffix("Documents/Casa/Contratti/2025/Assicurazioni"))
        // Without a working folder the name is looked up from the home.
        #expect(try DocumentSearch.resolveFolder("Assicurazioni", home: home).get().lastPathComponent == "Assicurazioni")
    }

    @Test func deeplyNestedFileIsFoundFromTheWorkingFolder() async throws {
        let fixture = try Fixture()
        let deep = try fixture.file(
            "Documents/Casa/Contratti/2025/Assicurazioni/Drone/Polizza DJI Mini 4.txt", "Polizza RC drone")
        let elsewhere = try fixture.file("Downloads/Polizza DJI Mini 4.txt", "Polizza RC drone")
        fixture.stubSpotlight([deep, elsewhere])
        let documents = fixture.home.appendingPathComponent("Documents")

        // No `folder`: the chat's working folder (Documenti) is searched,
        // every subfolder included, and nothing outside it.
        let dict = try await ChatExecutionContext.$currentFolderRoot.withValue(documents) {
            try await find(["query": "polizza drone"])
        }
        let result = try #require(dict["result"] as? [String: Any])
        #expect(result["folder"] as? String == "~/Documents")
        let paths = try #require(result["results"] as? [[String: Any]]).compactMap { $0["path"] as? String }
        #expect(paths == ["~/Documents/Casa/Contratti/2025/Assicurazioni/Drone/Polizza DJI Mini 4.txt"])
        #expect(result["opened"] as? String == paths.first)
    }

    @Test func deeplyNestedFileIsFoundByNameWithoutSpotlight() async throws {
        let fixture = try Fixture()
        try fixture.file("Documents/a/b/c/d/e/Polizza_Drone.pdf")
        DocumentSearch.spotlight = { _, _ in nil }

        let dict = try await find(["query": "polizza drone", "folder": "Documenti"])
        let result = try #require(dict["result"] as? [String: Any])
        let paths = try #require(result["results"] as? [[String: Any]]).compactMap { $0["path"] as? String }
        #expect(paths == ["~/Documents/a/b/c/d/e/Polizza_Drone.pdf"])
        #expect(result["note"] != nil, "says Spotlight was not available")
    }

    // MARK: open_document

    @Test func openDocumentOpensHomeFilesOnly() async throws {
        let fixture = try Fixture()
        try fixture.file("Documents/polizza.pdf")
        try fixture.file(".ssh/id.txt")
        let tool = OpenDocumentTool()

        let ok = try decode(try await tool.execute(argumentsJSON: #"{"path": "~/Documents/polizza.pdf"}"#))
        #expect(ok["ok"] as? Bool == true)
        #expect((ok["result"] as? [String: Any])?["path"] as? String == "~/Documents/polizza.pdf")
        #expect(fixture.opened.map(\.lastPathComponent) == ["polizza.pdf"])

        let hidden = try decode(try await tool.execute(argumentsJSON: #"{"path": "~/.ssh/id.txt"}"#))
        #expect(hidden["kind"] as? String == "invalid_args")
        let missing = try decode(try await tool.execute(argumentsJSON: #"{"path": "~/Documents/nessuno.pdf"}"#))
        #expect(missing["kind"] as? String == "not_found")
        #expect(fixture.opened.count == 1)
    }

    // MARK: Wiring

    @Test @MainActor func registeredForEveryCustomAgentButNotTheOrchestrator() {
        let registry = ToolRegistry.shared
        #expect(registry.builtInToolNames.isSuperset(of: ToolRegistry.documentSearchToolNames))
        #expect(ToolRegistry.orchestratorAllowedToolNames.isDisjoint(with: ToolRegistry.documentSearchToolNames))
    }
}

@Suite
@MainActor
struct KeeperPromptUpgradeTests {
    private func keeper(prompt: String, description: String) -> Agent {
        Agent(
            id: UUID(), name: "Keeper", description: description, systemPrompt: prompt,
            sourceTemplateID: Teammate.keeper.templateID)
    }

    @Test func bundledKeeperSearchesTheWholeAssignedFolder() throws {
        let entry = try #require(TeamSeeder.template(for: .keeper)?.agentPayload?.agent)
        let prompt = try #require(entry.systemPrompt)
        #expect(prompt.contains("find_documents"))
        #expect(prompt.contains("sottocartelle"))
        #expect(prompt != KeeperPromptUpgrade.originalSystemPrompt)
        #expect(prompt != KeeperPromptUpgrade.wholeFolderSystemPrompt)
        #expect(prompt.contains("calculate"))
        #expect(entry.capabilities?.calculatorEnabled == true)
    }

    @Test func uneditedKeeperIsUpgradedEditedOneIsLeftAlone() throws {
        let entry = try #require(TeamSeeder.template(for: .keeper)?.agentPayload?.agent)
        let original = keeper(
            prompt: KeeperPromptUpgrade.originalSystemPrompt, description: KeeperPromptUpgrade.originalDescription)
        let next = try #require(KeeperPromptUpgrade.upgraded(original, bundled: entry))
        #expect(next.systemPrompt == entry.systemPrompt)
        #expect(next.description == entry.description)

        #expect(next.settings.calculatorEnabled)

        let second = keeper(prompt: KeeperPromptUpgrade.wholeFolderSystemPrompt, description: "Descrizione mia")
        let updated = try #require(KeeperPromptUpgrade.upgraded(second, bundled: entry))
        #expect(updated.systemPrompt == entry.systemPrompt)
        #expect(updated.description == "Descrizione mia")

        // An edited Keeper keeps its text and gets the Calculator.
        let edited = keeper(prompt: "Le mie istruzioni", description: KeeperPromptUpgrade.originalDescription)
        let withCalculator = try #require(KeeperPromptUpgrade.upgraded(edited, bundled: entry))
        #expect(withCalculator.systemPrompt == "Le mie istruzioni")
        #expect(withCalculator.description == KeeperPromptUpgrade.originalDescription)
        #expect(withCalculator.settings.calculatorEnabled)
        #expect(KeeperPromptUpgrade.upgraded(withCalculator, bundled: entry) == nil)

        var other = original
        other.sourceTemplateID = nil
        #expect(KeeperPromptUpgrade.upgraded(other, bundled: entry) == nil)
    }
}
