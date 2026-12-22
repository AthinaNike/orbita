//
//  StaticEmbedder.swift
//  osaurus
//
//  Runs the Model2Vec model bundled with the app (`potion-base-4M`): a text's
//  vector is the mean of its tokens' rows in a fixed table, normalized. No
//  neural network and no GPU, so it needs no model runtime.
//

import Foundation

enum StaticEmbedderError: LocalizedError, Equatable {
    case modelNotFound
    case invalidModel(String)

    var errorDescription: String? {
        switch self {
        case .modelNotFound:
            return
                "The embedding model that ships with ORBITA is missing from the app bundle. Reinstall ORBITA, or set OSAURUS_EMBEDDING_MODEL_DIR to a minishlab/potion-base-4M folder."
        case .invalidModel(let reason):
            return "The bundled embedding model can't be read: \(reason)"
        }
    }
}

struct StaticEmbedder: Sendable {
    let dimension: Int
    private let normalizes: Bool
    private let tokenizer: WordPieceTokenizer
    /// Row-major `[token][dimension]` table.
    private let table: [Float]

    /// Loads `config.json`, `tokenizer.json` and the `embeddings` tensor of
    /// `model.safetensors`.
    init(directory: URL) throws {
        struct Config: Decodable {
            let normalize: Bool?
        }
        let config = try? JSONDecoder().decode(
            Config.self, from: Data(contentsOf: directory.appendingPathComponent("config.json")))
        normalizes = config?.normalize ?? false
        tokenizer = try WordPieceTokenizer(url: directory.appendingPathComponent("tokenizer.json"))
        (table, dimension) = try Self.embeddingTable(at: directory.appendingPathComponent("model.safetensors"))
    }

    func embed(_ text: String) -> [Float] {
        let rows = table.count / dimension
        var sum = [Float](repeating: 0, count: dimension)
        var count = 0
        for id in tokenizer.encode(text) where id < rows {
            let start = id * dimension
            for column in 0 ..< dimension { sum[column] += table[start + column] }
            count += 1
        }
        guard count > 0 else { return sum }
        var scale = 1 / Float(count)
        if normalizes {
            let length = sum.reduce(Float(0)) { $0 + $1 * $1 }.squareRoot() * scale
            if length > 0 { scale /= length }
        }
        return sum.map { $0 * scale }
    }

    /// Reads the one F32 `embeddings` tensor: an 8-byte little-endian header
    /// length, the JSON header, then the raw values.
    private static func embeddingTable(at url: URL) throws -> ([Float], Int) {
        struct Tensor: Decodable {
            let dtype: String
            let shape: [Int]
            let data_offsets: [Int]
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count > 8 else { throw StaticEmbedderError.invalidModel("the weights file is empty.") }
        let headerLength = data.prefix(8).enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
        guard headerLength > 0, headerLength <= data.count - 8 else {
            throw StaticEmbedderError.invalidModel("the weights header is damaged.")
        }
        let header = try JSONSerialization.jsonObject(with: data.subdata(in: 8 ..< 8 + headerLength)) as? [String: Any]
        guard let raw = header?["embeddings"],
            let tensor = try? JSONDecoder().decode(Tensor.self, from: JSONSerialization.data(withJSONObject: raw)),
            tensor.dtype == "F32", tensor.shape.count == 2, tensor.data_offsets.count == 2, tensor.shape[1] > 0
        else { throw StaticEmbedderError.invalidModel("it has no F32 `embeddings` table.") }
        let values = tensor.shape[0] * tensor.shape[1]
        let start = 8 + headerLength + tensor.data_offsets[0]
        let end = 8 + headerLength + tensor.data_offsets[1]
        guard end <= data.count, end - start == values * MemoryLayout<Float>.size else {
            throw StaticEmbedderError.invalidModel("the `embeddings` table is truncated.")
        }
        var table = [Float](repeating: 0, count: values)
        _ = table.withUnsafeMutableBytes { data.copyBytes(to: $0, from: start ..< end) }
        return (table, tensor.shape[1])
    }
}

/// The uncased BERT WordPiece tokenizer the model was built with. Unknown
/// words are left out, as Model2Vec does.
struct WordPieceTokenizer: Sendable {
    private let vocabulary: [String: Int]
    private let prefix: String
    private let maxWordLength: Int

    init(url: URL) throws {
        struct File: Decodable {
            struct Model: Decodable {
                let type: String
                let continuing_subword_prefix: String?
                let max_input_chars_per_word: Int?
                let vocab: [String: Int]
            }
            let model: Model
        }
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        guard file.model.type == "WordPiece" else {
            throw StaticEmbedderError.invalidModel("its tokenizer is \(file.model.type), not WordPiece.")
        }
        vocabulary = file.model.vocab
        prefix = file.model.continuing_subword_prefix ?? "##"
        maxWordLength = file.model.max_input_chars_per_word ?? 100
    }

    /// Token ids of `text`, without special tokens and unknown words.
    func encode(_ text: String) -> [Int] {
        Self.words(in: text).flatMap(pieces(of:))
    }

    /// Greedy longest match first. Empty when any part is unknown.
    private func pieces(of word: [Unicode.Scalar]) -> [Int] {
        guard word.count <= maxWordLength else { return [] }
        var ids: [Int] = []
        var start = 0
        while start < word.count {
            var end = word.count
            var match: Int?
            while start < end {
                var piece = start == 0 ? "" : prefix
                piece.unicodeScalars.append(contentsOf: word[start ..< end])
                if let id = vocabulary[piece] {
                    match = id
                    break
                }
                end -= 1
            }
            guard let match else { return [] }
            ids.append(match)
            start = end
        }
        return ids
    }

    /// BERT normalization and splitting: control characters dropped, accents
    /// stripped, lowercased, split on whitespace, with every punctuation mark
    /// and CJK character on its own.
    static func words(in text: String) -> [[Unicode.Scalar]] {
        var cleaned = String.UnicodeScalarView()
        for scalar in text.unicodeScalars where !isRemoved(scalar) { cleaned.append(scalar) }
        var stripped = String.UnicodeScalarView()
        for scalar in String(cleaned).decomposedStringWithCanonicalMapping.unicodeScalars
        where scalar.properties.generalCategory != .nonspacingMark {
            stripped.append(scalar)
        }
        var words: [[Unicode.Scalar]] = []
        var current: [Unicode.Scalar] = []
        func flush() {
            if !current.isEmpty { words.append(current) }
            current = []
        }
        for scalar in String(stripped).lowercased().unicodeScalars {
            if scalar.properties.isWhitespace {
                flush()
            } else if isPunctuation(scalar) || isCJK(scalar) {
                flush()
                words.append([scalar])
            } else {
                current.append(scalar)
            }
        }
        flush()
        return words
    }

    private static func isRemoved(_ scalar: Unicode.Scalar) -> Bool {
        if scalar == "\t" || scalar == "\n" || scalar == "\r" { return false }
        if scalar.value == 0 || scalar.value == 0xFFFD { return true }
        switch scalar.properties.generalCategory {
        case .control, .format, .unassigned, .privateUse, .surrogate: return true
        default: return false
        }
    }

    private static func isPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 33 ... 47, 58 ... 64, 91 ... 96, 123 ... 126: return true
        default: break
        }
        switch scalar.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation,
            .finalPunctuation, .otherPunctuation:
            return true
        default: return false
        }
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x4E00 ... 0x9FFF, 0x3400 ... 0x4DBF, 0x20000 ... 0x2A6DF, 0x2A700 ... 0x2B73F, 0x2B740 ... 0x2B81F,
            0x2B920 ... 0x2CEAF, 0xF900 ... 0xFAFF, 0x2F800 ... 0x2FA1F:
            return true
        default: return false
        }
    }
}
