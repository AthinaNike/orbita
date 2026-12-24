//
//  ModelPickerFixtures.swift
//  OsaurusCoreTests
//

import Foundation

@testable import OsaurusCore

extension ModelPickerItem.Source {
    /// A model served by Ollama on this Mac. The provider id is fixed, so two
    /// fixtures of the same model compare equal.
    static let ollamaFixture = ModelPickerItem.Source.remote(
        providerName: "Ollama", providerId: UUID(uuidString: "00000000-0000-0000-0000-00000000110A")!)
}
