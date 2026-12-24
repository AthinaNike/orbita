//
//  EmbeddingServiceTests.swift
//  osaurus
//

import Foundation
import Testing

@testable import OsaurusCore

struct EmbeddingServiceTests {

    @Test(arguments: ["potion-base-4M", "minishlab/potion-base-4M"])
    func acceptsSupportedAPIModel(_ model: String) throws {
        try EmbeddingService.validateAPIModel(model)
    }

    @Test(arguments: ["mxbai-embed-large-v1", "bge-small-en-v1.5", "other/potion-base-4M", "", "potion-base-4M-extra"])
    func rejectsUnsupportedAPIModel(_ model: String) {
        #expect(throws: EmbeddingService.APIModelError.self) {
            try EmbeddingService.validateAPIModel(model)
        }
    }

    @Test func embeddingDimensionIs128() {
        #expect(EmbeddingService.embeddingDimension == 128)
    }

    @Test func modelNameIsPotion() {
        #expect(EmbeddingService.modelName == "potion-base-4M")
    }

    private func makeFixture() throws -> (root: URL, modelsRoot: URL, home: URL) {
        let root = FileManager.default.temporaryDirectory.appending(
            component: "osaurus-embedding-locator-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        let modelsRoot = root.appending(component: "ConfiguredModels", directoryHint: .isDirectory)
        let home = root.appending(component: "home", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: modelsRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return (root, modelsRoot, home)
    }

    private func populateModel(at directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for file in ["config.json", "model.safetensors", "tokenizer.json"] {
            try Data("fixture".utf8).write(to: directory.appending(component: file))
        }
    }
}
