//
//  CalculatorNumberNotation.swift
//  osaurus
//
//  ORBITA: Italian amounts for the `calculate` tool. Models copy figures from
//  a document as they are written there (`282,32`, `1.234,56`), while the
//  engine reads a comma as an argument separator or a thousands mark and a
//  point as the decimal mark. This pass rewrites what can only be an Italian
//  number, and refuses what can be read in two ways: an error costs one more
//  call, a wrong reading costs a wrong total.
//

import Foundation

enum CalculatorNumberNotation {
    /// `source` with every number in the engine's own notation (point for
    /// decimals, no thousands separators).
    static func normalize(_ source: String) throws -> String {
        let pieces = scan(source)
        let italian = pieces.contains { piece in
            guard case .number(let text, let call) = piece, call == nil else { return false }
            return isItalianDecimal(text)
        }
        let spacedCommas = source.range(of: #",\s"#, options: .regularExpression) != nil
        let euros = source.contains("€")
        var output = ""
        for piece in pieces {
            switch piece {
            case .other(let text):
                output += text
            case .number(let text, let call):
                output += try rewrite(
                    text, call: call, italian: italian, spacedCommas: spacedCommas, euros: euros)
            }
        }
        return output
    }

    // MARK: - Scan

    private enum Piece {
        /// Digits with the points and commas between them. `call` is the
        /// function whose arguments it is in, where a comma can separate.
        case number(String, call: String?)
        case other(String)
    }

    private static func scan(_ source: String) -> [Piece] {
        let chars = Array(source)
        var pieces: [Piece] = []
        var parens: [String?] = []
        var lastWord: String?
        var i = 0
        func isDigit(_ index: Int) -> Bool {
            index < chars.count && chars[index].isASCII && chars[index].isNumber
        }
        while i < chars.count {
            let c = chars[i]
            var j = i + 1
            if isDigit(i) {
                while j < chars.count, isDigit(j) || ((chars[j] == "." || chars[j] == ",") && isDigit(j + 1)) { j += 1 }
                pieces.append(.number(String(chars[i ..< j]), call: parens.last ?? nil))
                lastWord = nil
            } else if c.isLetter || c == "_" {
                // Names keep their digits: `log2`, `atan2`, `x1`.
                while j < chars.count, chars[j].isLetter || chars[j] == "_" || isDigit(j) { j += 1 }
                let word = String(chars[i ..< j])
                pieces.append(.other(word))
                lastWord = word
            } else if c == ".", isDigit(j) {
                // `.5`
                while isDigit(j) { j += 1 }
                pieces.append(.other(String(chars[i ..< j])))
                lastWord = nil
            } else {
                if "([{".contains(c) {
                    let name = lastWord?.lowercased()
                    parens.append(name.flatMap { Functions.table[$0] == nil ? nil : $0 })
                } else if ")]}".contains(c) {
                    _ = parens.popLast()
                }
                if !c.isWhitespace { lastWord = nil }
                pieces.append(.other(String(c)))
            }
            i = j
        }
        return pieces
    }

    // MARK: - Rewrite

    private static func rewrite(
        _ text: String, call: String?, italian: Bool, spacedCommas: Bool, euros: Bool
    ) throws -> String {
        // `1.250.000` is never a decimal number.
        if matches(text, #"\d{1,3}(\.\d{3}){2,}"#) { return text.replacingOccurrences(of: ".", with: "") }
        if !text.contains(",") {
            guard matches(text, #"[1-9]\d{0,2}\.\d{3}"#) else { return text }
            if italian { return text.replacingOccurrences(of: ".", with: "") }
            // Nobody writes thousandths of a euro: this is probably 1250.
            if euros { throw ambiguous(text) }
            return text
        }
        if let call {
            let parts = text.components(separatedBy: ",")
            for (left, right) in zip(parts, parts.dropFirst()) {
                // `282.32,327.68`: a number that has its decimals already
                // can only be followed by a separator.
                if right.contains(".") || (left.contains(".") && !matches(left, #"\d{1,3}(\.\d{3})+"#)) { continue }
                if right.count > 1 || italian || spacedCommas { throw ambiguous(text, in: call) }
            }
            return text
        }
        if isItalianDecimal(text) {
            return text.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
        }
        if isEnglishThousands(text) {
            // `1,250 + 282,32`: the first one is not clear any more.
            if italian { throw ambiguous(text) }
            return text.replacingOccurrences(of: ",", with: "")
        }
        return text
    }

    /// `282,32`, `0,125`, `1.234,56`.
    private static func isItalianDecimal(_ text: String) -> Bool {
        matches(text, #"(\d+|\d{1,3}(\.\d{3})+),\d+"#) && !isEnglishThousands(text)
    }

    /// `1,250,000`, `1,250.75`.
    private static func isEnglishThousands(_ text: String) -> Bool {
        matches(text, #"[1-9]\d{0,2}(,\d{3})+(\.\d+)?"#)
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: "^(?:\(pattern))$", options: .regularExpression) != nil
    }

    private static func ambiguous(_ text: String, in call: String? = nil) -> CalculatorError {
        guard let call else {
            return CalculatorError(
                "`\(text)` can be read in two ways. Write every number with a point for decimals and no "
                    + "thousands separators, e.g. 1250 or 1.25.")
        }
        return CalculatorError(
            "`\(text)` inside \(call)(…) can be one number or several. Write decimals with a point, no thousands "
                + "separators, and a space after each comma, e.g. \(call)(282.32, 327.68).")
    }
}
