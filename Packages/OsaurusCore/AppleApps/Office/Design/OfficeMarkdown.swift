//
//  OfficeMarkdown.swift
//  osaurus
//
//  The Markdown the Word and PowerPoint writers read: CommonMark-style
//  blocks (headings, paragraphs, nested lists, pipe tables, quotes, code,
//  rules) plus a few extensions the model can use for richer documents:
//
//    > [!NOTE] / [!TIP] / [!IMPORTANT] / [!WARNING]   → coloured box
//      (also [!NOTA] [!SUGGERIMENTO] [!IMPORTANTE] [!ATTENZIONE])
//    ![didascalia](~/Immagini/foto.png)                → picture
//    ```chart  { "type": "column", ... }  ```          → native chart
//    ```stats  [{"value": "+24%", "label": "Ricavi"}] ``` → key figures
//    <!-- pagebreak -->  or  \newpage                  → page break
//
//  Inline: **bold**, *italic*, ~~strike~~, `code`, [link](https://…).
//

import Foundation

enum OfficeMarkdown {
    enum Align: Equatable { case left, center, right }

    struct ListItem: Equatable {
        var level: Int
        var text: String
        var ordered: Bool
    }

    enum Block: Equatable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case list(items: [ListItem], start: Int)
        case quote(String)
        case callout(kind: String, text: String)
        case code(String)
        case table(header: [String], aligns: [Align], rows: [[String]])
        case rule
        case pageBreak
        case image(alt: String, path: String)
        case fenced(kind: String, body: String)
    }

    // MARK: Blocks

    static func parse(_ markdown: String) -> [Block] {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var blocks: [Block] = []
        var i = 0
        var paragraph: [String] = []

        func flushParagraph() {
            let text = paragraph.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
            if !text.isEmpty { blocks.append(.paragraph(text)) }
            paragraph = []
        }

        while i < lines.count {
            let raw = lines[i]
            let line = raw.trimmingCharacters(in: .whitespaces)

            if line.isEmpty { flushParagraph(); i += 1; continue }

            // Fenced code / chart / stats.
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                flushParagraph()
                let fence = String(line.prefix(3))
                let info = line.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased()
                var body: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    body.append(lines[i])
                    i += 1
                }
                i += 1
                let text = body.joined(separator: "\n")
                let kind = info.split(separator: " ").first.map(String.init) ?? ""
                if ["chart", "grafico", "stats", "numeri", "kpi"].contains(kind) {
                    blocks.append(.fenced(kind: kind == "chart" || kind == "grafico" ? "chart" : "stats", body: text))
                } else {
                    blocks.append(.code(text))
                }
                continue
            }

            let lower = line.lowercased()
            if lower == "<!-- pagebreak -->" || lower == "\\newpage" || lower == "\\pagebreak"
                || lower == "<!-- interruzione di pagina -->" || lower == "[[pagebreak]]"
            {
                flushParagraph(); blocks.append(.pageBreak); i += 1; continue
            }

            if let heading = heading(line) {
                flushParagraph(); blocks.append(.heading(level: heading.0, text: heading.1)); i += 1; continue
            }

            if isRule(line) {
                flushParagraph(); blocks.append(.rule); i += 1; continue
            }

            if let image = image(line) {
                flushParagraph(); blocks.append(.image(alt: image.0, path: image.1)); i += 1; continue
            }

            if line.hasPrefix(">") {
                flushParagraph()
                var quoted: [String] = []
                while i < lines.count {
                    let l = lines[i].trimmingCharacters(in: .whitespaces)
                    guard l.hasPrefix(">") else { break }
                    quoted.append(String(l.dropFirst()).trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                blocks.append(quoteBlock(quoted))
                continue
            }

            if line.hasPrefix("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                flushParagraph()
                let header = cells(line)
                let aligns = cells(lines[i + 1]).map { cell -> Align in
                    let c = cell.trimmingCharacters(in: .whitespaces)
                    if c.hasPrefix(":") && c.hasSuffix(":") { return .center }
                    if c.hasSuffix(":") { return .right }
                    return .left
                }
                i += 2
                var rows: [[String]] = []
                while i < lines.count {
                    let l = lines[i].trimmingCharacters(in: .whitespaces)
                    guard l.hasPrefix("|") else { break }
                    rows.append(cells(l))
                    i += 1
                }
                let width = max(header.count, rows.map(\.count).max() ?? 0)
                func pad(_ r: [String]) -> [String] { r + Array(repeating: "", count: max(0, width - r.count)) }
                var a = aligns
                while a.count < width { a.append(.left) }
                blocks.append(.table(header: pad(header), aligns: Array(a.prefix(width)), rows: rows.map(pad)))
                continue
            }

            if listMarker(raw) != nil {
                flushParagraph()
                var items: [ListItem] = []
                var start = 1
                var indents: [Int] = []
                while i < lines.count {
                    let l = lines[i]
                    if l.trimmingCharacters(in: .whitespaces).isEmpty {
                        // A blank line ends the list unless another item follows.
                        if i + 1 < lines.count, listMarker(lines[i + 1]) != nil { i += 1; continue }
                        break
                    }
                    if let marker = listMarker(l) {
                        if indents.isEmpty, let n = marker.number { start = n }
                        // Nesting follows indentation, whatever its width.
                        while let last = indents.last, last > marker.indent { indents.removeLast() }
                        if indents.isEmpty || indents.last! < marker.indent { indents.append(marker.indent) }
                        let level = min(4, indents.count - 1)
                        items.append(ListItem(level: level, text: marker.text, ordered: marker.number != nil))
                    } else if !items.isEmpty, l.hasPrefix("  ") || l.hasPrefix("\t") {
                        items[items.count - 1].text += " " + l.trimmingCharacters(in: .whitespaces)
                    } else {
                        break
                    }
                    i += 1
                }
                blocks.append(.list(items: items, start: start))
                continue
            }

            paragraph.append(line)
            i += 1
        }
        flushParagraph()
        return blocks
    }

    static func heading(_ line: String) -> (Int, String)? {
        let hashes = line.prefix { $0 == "#" }.count
        guard hashes > 0, hashes <= 6, line.dropFirst(hashes).first == " " else { return nil }
        var text = String(line.dropFirst(hashes + 1)).trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("#") { text.removeLast() }
        return (hashes, text.trimmingCharacters(in: .whitespaces))
    }

    private static func isRule(_ line: String) -> Bool {
        let compact = line.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private static func image(_ line: String) -> (String, String)? {
        guard line.hasPrefix("!["), line.hasSuffix(")"), let close = line.range(of: "](") else { return nil }
        let alt = String(line[line.index(line.startIndex, offsetBy: 2)..<close.lowerBound])
        var path = String(line[close.upperBound..<line.index(before: line.endIndex)]).trimmingCharacters(in: .whitespaces)
        if path.hasPrefix("<") && path.hasSuffix(">") { path = String(path.dropFirst().dropLast()) }
        // Drop an optional "title".
        if let quote = path.range(of: " \"") { path = String(path[..<quote.lowerBound]) }
        return path.isEmpty ? nil : (alt, path.removingPercentEncoding ?? path)
    }

    private static func quoteBlock(_ lines: [String]) -> Block {
        if let first = lines.first, first.hasPrefix("[!"), let close = first.firstIndex(of: "]") {
            let tag = first[first.index(first.startIndex, offsetBy: 2)..<close].lowercased()
            let kinds: [String: String] = [
                "note": "note", "nota": "note", "info": "note", "tip": "tip", "suggerimento": "tip",
                "consiglio": "tip", "important": "important", "importante": "important", "warning": "warning",
                "attenzione": "warning", "caution": "warning", "avviso": "warning",
            ]
            let kind = kinds[tag] ?? "note"
            var rest = [String(first[first.index(after: close)...]).trimmingCharacters(in: .whitespaces)]
            rest += lines.dropFirst()
            return .callout(kind: kind, text: rest.filter { !$0.isEmpty }.joined(separator: "\n"))
        }
        return .quote(lines.joined(separator: "\n"))
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let l = line.trimmingCharacters(in: .whitespaces)
        guard l.contains("-"), l.contains("|") || l.hasPrefix(":") else { return false }
        return l.allSatisfy { "|-: ".contains($0) }
    }

    static func cells(_ line: String) -> [String] {
        var l = line.trimmingCharacters(in: .whitespaces)
        if l.hasPrefix("|") { l.removeFirst() }
        if l.hasSuffix("|") && !l.hasSuffix("\\|") { l.removeLast() }
        var out: [String] = []
        var current = ""
        var escaped = false
        for ch in l {
            if escaped { current.append(ch); escaped = false; continue }
            if ch == "\\" { escaped = true; continue }
            if ch == "|" { out.append(current.trimmingCharacters(in: .whitespaces)); current = ""; continue }
            current.append(ch)
        }
        out.append(current.trimmingCharacters(in: .whitespaces))
        return out
    }

    private static func listMarker(_ raw: String) -> (indent: Int, number: Int?, text: String)? {
        let indent = raw.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let line = raw.trimmingCharacters(in: .whitespaces)
        for marker in ["- ", "* ", "+ ", "• ", "– "] where line.hasPrefix(marker) {
            let text = String(line.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
            return (indent, nil, stripTask(text))
        }
        let digits = line.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 3 {
            let rest = line.dropFirst(digits.count)
            if rest.hasPrefix(". ") || rest.hasPrefix(") ") {
                return (indent, Int(digits), String(rest.dropFirst(2)).trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }

    private static func stripTask(_ text: String) -> String {
        if text.hasPrefix("[ ] ") { return "☐ " + text.dropFirst(4) }
        if text.lowercased().hasPrefix("[x] ") { return "☑ " + text.dropFirst(4) }
        return text
    }

    // MARK: Inline

    struct Run: Equatable {
        var text: String
        var bold = false
        var italic = false
        var strike = false
        var code = false
        var link: String?
    }

    /// Splits inline Markdown into styled runs.
    static func runs(_ text: String) -> [Run] {
        var out: [Run] = []
        var state = Run(text: "")
        var buffer = ""
        let chars = Array(text)
        var i = 0

        func flush() {
            guard !buffer.isEmpty else { return }
            var run = state
            run.text = buffer
            out.append(run)
            buffer = ""
        }
        func closes(_ marker: String, from index: Int) -> Bool {
            let m = Array(marker)
            var j = index
            while j + m.count <= chars.count {
                if Array(chars[j..<j + m.count]) == m { return true }
                j += 1
            }
            return false
        }

        while i < chars.count {
            let c = chars[i]
            if c == "\\", i + 1 < chars.count, "*_`[]()~\\|#".contains(chars[i + 1]) {
                buffer.append(chars[i + 1]); i += 2; continue
            }
            if c == "`" {
                if let end = chars[(i + 1)...].firstIndex(of: "`") {
                    flush()
                    var run = state
                    run.code = true
                    run.text = String(chars[(i + 1)..<end])
                    out.append(run)
                    i = end + 1
                    continue
                }
            }
            if c == "[" , let closeBracket = chars[(i + 1)...].firstIndex(of: "]"), closeBracket + 1 < chars.count,
                chars[closeBracket + 1] == "(", let closeParen = chars[(closeBracket + 2)...].firstIndex(of: ")")
            {
                flush()
                let label = String(chars[(i + 1)..<closeBracket])
                let url = String(chars[(closeBracket + 2)..<closeParen]).trimmingCharacters(in: .whitespaces)
                for var run in runs(label) {
                    run.bold = run.bold || state.bold
                    run.italic = run.italic || state.italic
                    run.link = url
                    out.append(run)
                }
                i = closeParen + 1
                continue
            }
            if (c == "*" || c == "_"), i + 1 < chars.count, chars[i + 1] == c {
                let marker = String([c, c])
                if state.bold || closes(marker, from: i + 2) {
                    flush(); state.bold.toggle(); i += 2; continue
                }
            }
            if c == "~", i + 1 < chars.count, chars[i + 1] == "~" {
                if state.strike || closes("~~", from: i + 2) {
                    flush(); state.strike.toggle(); i += 2; continue
                }
            }
            if c == "*" || c == "_" {
                let prev: Character? = i > 0 ? chars[i - 1] : nil
                let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
                // `_` inside words (snake_case) stays literal.
                let wordy = c == "_" && (prev?.isLetter == true || prev?.isNumber == true)
                    && (next?.isLetter == true || next?.isNumber == true)
                if !wordy {
                    if state.italic, prev != " " {
                        flush(); state.italic = false; i += 1; continue
                    }
                    if !state.italic, let next, next != " ", closes(String(c), from: i + 1) {
                        flush(); state.italic = true; i += 1; continue
                    }
                }
            }
            buffer.append(c)
            i += 1
        }
        flush()
        return out.isEmpty ? [Run(text: "")] : out
    }

    /// Inline Markdown with the markers removed.
    static func plain(_ text: String) -> String {
        runs(text).map(\.text).joined()
    }
}
