//
//  PDFFormStateWriter.swift
//  osaurus
//
//  Writes the state of checkboxes and radio buttons into a PDF that PDFKit
//  has already saved.
//
//  From macOS 27 PDFKit rebuilds every button widget whose state it changes:
//  the appearance dictionary that names the options (`/AP /N << /Pro … /Off
//  … >>`) becomes a single stream, `/AS` stays `/Off`, and the value is
//  stored as a string. The choice is then lost for every reader. So
//  `PDFEditor` leaves button widgets untouched in PDFKit, and this appends an
//  incremental update that changes only `/AS` and `/V`, as the PDF format
//  prescribes, plus `/NeedAppearances` on the form.
//
//  Reads the cross-reference tables PDFKit writes. A file with
//  cross-reference streams is refused rather than guessed at.
//

import Foundation

enum PDFFormStateWriter {
    struct Failure: Error, Equatable {
        let reason: String
    }

    /// The new state of one button widget.
    struct ButtonState: Equatable {
        /// Zero-based page.
        let page: Int
        /// Position among that page's widget annotations.
        let widget: Int
        /// The on-state's name, used when the widget has no appearance
        /// dictionary that names it.
        let onState: String
        let isOn: Bool
    }

    /// `data` with `buttons` set and the form asking viewers to redraw its
    /// fields. `widgetCounts` is how many widgets the caller sees on each page
    /// it names; a page that holds another number is refused, because a
    /// position would then point at the wrong field.
    static func apply(_ buttons: [ButtonState], widgetCounts: [Int: Int] = [:], to data: Data) throws -> Data {
        var file = try File(data)
        let pages = buttons.isEmpty ? [] : try file.pages()

        // Every widget first, then each field once: a radio group's options
        // share one field, whose value is the option that is on.
        var fieldValues: [Int: (name: [UInt8], isOn: Bool)] = [:]
        var fieldOrder: [Int] = []
        for button in buttons {
            guard pages.indices.contains(button.page) else { throw Failure(reason: "page \(button.page + 1) is missing") }
            let widgets = try file.widgets(onPage: pages[button.page])
            if let expected = widgetCounts[button.page], expected != widgets.count {
                throw Failure(reason: "page \(button.page + 1) has \(widgets.count) saved fields instead of \(expected)")
            }
            guard widgets.indices.contains(button.widget) else {
                throw Failure(reason: "a field is missing on page \(button.page + 1)")
            }
            let id = widgets[button.widget]
            var widget = try file.dictionary(id)
            let onName = try file.onStateName(of: widget, named: button.onState)
            let state = button.isOn ? onName : Array("Off".utf8)
            widget.set("AS", raw: [0x2F] + state)

            // A widget with its own name is its field; otherwise it is one
            // option of the parent field.
            var field = id
            if widget["T"] == nil, case .reference(let parent)? = widget["Parent"]?.value {
                field = parent
                widget.remove("V")
            }
            file.update(id, widget)
            if fieldValues[field] == nil { fieldOrder.append(field) }
            if button.isOn || fieldValues[field] == nil { fieldValues[field] = (state, button.isOn) }
        }
        for id in fieldOrder {
            guard let value = fieldValues[id] else { continue }
            var field = try file.dictionary(id)
            field.set("V", raw: [0x2F] + value.name)
            file.update(id, field)
        }

        try file.requestAppearances()
        return try file.serialized()
    }

    // MARK: - Values

    fileprivate indirect enum Value {
        /// The name as written, without its slash (`Pro#20Plus`).
        case name([UInt8])
        case integer(Int)
        case reference(Int)
        case array([Item])
        case dictionary(PDFDictionary)
        case other
    }

    fileprivate struct Item {
        let value: Value
        let raw: [UInt8]
    }

    fileprivate struct PDFDictionary {
        var entries: [(key: [UInt8], item: Item)] = []

        subscript(key: String) -> Item? {
            entries.first { $0.key == Array(key.utf8) }?.item
        }

        mutating func remove(_ key: String) {
            entries.removeAll { $0.key == Array(key.utf8) }
        }

        mutating func set(_ key: String, raw: [UInt8]) {
            remove(key)
            entries.append((Array(key.utf8), Item(value: .other, raw: raw)))
        }

        var raw: [UInt8] {
            var out = Array("<<".utf8)
            for entry in entries { out += [0x20, 0x2F] + entry.key + [0x20] + entry.item.raw }
            return out + Array(" >>".utf8)
        }
    }

    // MARK: - Reader

    fileprivate struct Reader {
        let bytes: [UInt8]
        var position: Int
        private var depth = 0

        init(_ bytes: [UInt8], at position: Int) {
            self.bytes = bytes
            self.position = position
        }

        static func isSpace(_ b: UInt8) -> Bool { b == 0x20 || (0x09...0x0D).contains(b) && b != 0x0B || b == 0 }
        static func isDelimiter(_ b: UInt8) -> Bool { "()<>[]{}/%".utf8.contains(b) }

        mutating func skipSpace() {
            while position < bytes.count {
                if bytes[position] == 0x25 {
                    while position < bytes.count, bytes[position] != 0x0A, bytes[position] != 0x0D { position += 1 }
                } else if Self.isSpace(bytes[position]) {
                    position += 1
                } else {
                    return
                }
            }
        }

        func starts(_ text: String) -> Bool {
            bytes[min(position, bytes.count)...].starts(with: text.utf8)
        }

        mutating func take(_ text: String) -> Bool {
            skipSpace()
            guard starts(text) else { return false }
            position += text.utf8.count
            return true
        }

        /// Bytes up to the next space or delimiter.
        mutating func word() -> [UInt8] {
            let start = position
            while position < bytes.count, !Self.isSpace(bytes[position]), !Self.isDelimiter(bytes[position]) { position += 1 }
            return Array(bytes[start..<position])
        }

        mutating func integer() -> Int? {
            skipSpace()
            let start = position
            if let number = Int(String(decoding: word(), as: UTF8.self)) { return number }
            position = start
            return nil
        }

        mutating func item() throws -> Item {
            skipSpace()
            depth += 1
            defer { depth -= 1 }
            guard depth < 200 else { throw Failure(reason: "the file is nested too deeply") }
            let start = position
            let value = try self.value()
            return Item(value: value, raw: Array(bytes[start..<position]))
        }

        private mutating func value() throws -> Value {
            guard position < bytes.count else { throw Failure(reason: "the file ends early") }
            switch bytes[position] {
            case 0x2F:
                position += 1
                return .name(word())
            case 0x28:
                try skipString()
                return .other
            case 0x5B:
                position += 1
                var items: [Item] = []
                while !take("]") { items.append(try item()) }
                return .array(items)
            case 0x3C:
                if starts("<<") { return .dictionary(try dictionary()) }
                while position < bytes.count, bytes[position] != 0x3E { position += 1 }
                position += 1
                guard position <= bytes.count else { throw Failure(reason: "the file ends early") }
                return .other
            default:
                if let number = integer() {
                    let end = position
                    if number >= 0, integer() != nil, take("R"), position == bytes.count || Self.isBoundary(bytes[position]) {
                        return .reference(number)
                    }
                    position = end
                    return .integer(number)
                }
                guard !word().isEmpty else { throw Failure(reason: "an object can't be read") }
                return .other
            }
        }

        private static func isBoundary(_ b: UInt8) -> Bool { isSpace(b) || isDelimiter(b) }

        mutating func dictionary() throws -> PDFDictionary {
            guard take("<<") else { throw Failure(reason: "an object isn't a dictionary") }
            var out = PDFDictionary()
            while !take(">>") {
                guard position < bytes.count, bytes[position] == 0x2F else { throw Failure(reason: "a dictionary can't be read") }
                position += 1
                let key = word()
                out.entries.append((key, try item()))
            }
            return out
        }

        private mutating func skipString() throws {
            var level = 0
            while position < bytes.count {
                switch bytes[position] {
                case 0x5C: position += 1
                case 0x28: level += 1
                case 0x29: level -= 1
                default: break
                }
                position += 1
                if level == 0 { return }
            }
            throw Failure(reason: "the file ends early")
        }
    }

    // MARK: - File

    fileprivate struct File {
        private let bytes: [UInt8]
        private var offsets: [Int: (offset: Int, generation: Int)] = [:]
        private var trailer = PDFDictionary()
        private let tableOffset: Int
        private var changed: [Int: PDFDictionary] = [:]

        init(_ data: Data) throws {
            bytes = Array(data)
            guard let marker = data.range(of: Data("startxref".utf8), options: .backwards) else {
                throw Failure(reason: "the file has no cross-reference table")
            }
            var reader = Reader(bytes, at: data.distance(from: data.startIndex, to: marker.upperBound))
            guard let first = reader.integer() else { throw Failure(reason: "the file has no cross-reference table") }
            tableOffset = first

            var next: Int? = first
            var seen: Set<Int> = []
            while let offset = next, seen.insert(offset).inserted {
                let section = try readTable(at: offset)
                if seen.count == 1 { trailer = section }
                if case .integer(let previous)? = section["Prev"]?.value { next = previous } else { next = nil }
            }
        }

        /// Reads one table; entries from a newer table win.
        private mutating func readTable(at offset: Int) throws -> PDFDictionary {
            guard bytes.indices.contains(offset) else { throw Failure(reason: "the cross-reference table is damaged") }
            var reader = Reader(bytes, at: offset)
            guard reader.take("xref") else { throw Failure(reason: "the file uses cross-reference streams") }
            while !reader.take("trailer") {
                guard let first = reader.integer(), let count = reader.integer(), count >= 0 else {
                    throw Failure(reason: "the cross-reference table is damaged")
                }
                for index in 0..<count {
                    guard let position = reader.integer(), let generation = reader.integer() else {
                        throw Failure(reason: "the cross-reference table is damaged")
                    }
                    let inUse = reader.take("n")
                    guard inUse || reader.take("f") else { throw Failure(reason: "the cross-reference table is damaged") }
                    if offsets[first + index] == nil {
                        offsets[first + index] = (inUse ? position : -1, generation)
                    }
                }
            }
            return try reader.dictionary()
        }

        private func object(_ id: Int) throws -> Item {
            guard let entry = offsets[id], bytes.indices.contains(entry.offset) else {
                throw Failure(reason: "object \(id) is missing")
            }
            var reader = Reader(bytes, at: entry.offset)
            guard reader.integer() == id, reader.integer() != nil, reader.take("obj") else {
                throw Failure(reason: "object \(id) can't be found")
            }
            return try reader.item()
        }

        private func resolve(_ item: Item?) throws -> Item? {
            var item = item
            for _ in 0..<20 {
                guard case .reference(let id)? = item?.value else { return item }
                item = try object(id)
            }
            throw Failure(reason: "the file refers to itself")
        }

        func dictionary(_ id: Int) throws -> PDFDictionary {
            if let dictionary = changed[id] { return dictionary }
            guard case .dictionary(let dictionary) = try object(id).value else {
                throw Failure(reason: "object \(id) isn't a dictionary")
            }
            return dictionary
        }

        mutating func update(_ id: Int, _ dictionary: PDFDictionary) { changed[id] = dictionary }

        private func references(_ item: Item?) throws -> [Int] {
            guard case .array(let items)? = try resolve(item)?.value else { return [] }
            return items.compactMap { if case .reference(let id) = $0.value { id } else { nil } }
        }

        private func root() throws -> Int {
            guard case .reference(let id)? = trailer["Root"]?.value else { throw Failure(reason: "the file has no catalog") }
            return id
        }

        /// The object of every page, in reading order.
        func pages() throws -> [Int] {
            guard case .reference(let top)? = try dictionary(root())["Pages"]?.value else {
                throw Failure(reason: "the file has no pages")
            }
            var out: [Int] = []
            var seen: Set<Int> = []
            var pending = [top]
            while let id = pending.popLast() {
                guard seen.insert(id).inserted else { continue }
                let node = try dictionary(id)
                if node["Kids"] != nil {
                    pending += try references(node["Kids"]).reversed()
                } else {
                    out.append(id)
                }
            }
            return out
        }

        /// The widget annotations of a page, in their order on it.
        func widgets(onPage page: Int) throws -> [Int] {
            try references(dictionary(page)["Annots"]).filter { id in
                guard case .name(let subtype)? = try dictionary(id)["Subtype"]?.value else { return false }
                return subtype == Array("Widget".utf8)
            }
        }

        /// The on-state's name as the file writes it.
        func onStateName(of widget: PDFDictionary, named name: String) throws -> [UInt8] {
            guard case .dictionary(let appearance)? = try resolve(widget["AP"])?.value,
                case .dictionary(let states)? = try resolve(appearance["N"])?.value
            else { return PDFFormStateWriter.escapedName(name) }
            let on = states.entries.map(\.key).filter { $0 != Array("Off".utf8) }
            if let match = on.first(where: { PDFFormStateWriter.unescapedName($0) == name }) { return match }
            guard on.count == 1 else { throw Failure(reason: "a field has no option \"\(name)\"") }
            return on[0]
        }

        /// Sets `/NeedAppearances` where the form lives: its own object, or
        /// the catalog.
        mutating func requestAppearances() throws {
            let rootID = try root()
            var catalog = try dictionary(rootID)
            switch catalog["AcroForm"]?.value {
            case .reference(let id):
                var form = try dictionary(id)
                form.set("NeedAppearances", raw: Array("true".utf8))
                changed[id] = form
            case .dictionary(var form):
                form.set("NeedAppearances", raw: Array("true".utf8))
                catalog.set("AcroForm", raw: form.raw)
                changed[rootID] = catalog
            default:
                // Fields without a form: nothing to ask, the states still hold.
                break
            }
        }

        /// The original bytes followed by the changed objects.
        func serialized() throws -> Data {
            var out = bytes
            if out.last != 0x0A { out.append(0x0A) }
            var table = "xref\n"
            for id in changed.keys.sorted() {
                guard let dictionary = changed[id] else { continue }
                let generation = offsets[id]?.generation ?? 0
                table += "\(id) 1\n" + Self.padded(out.count, 10) + " " + Self.padded(generation, 5) + " n \n"
                out += Array("\(id) \(generation) obj\n".utf8) + dictionary.raw + Array("\nendobj\n".utf8)
            }
            var trailer = PDFDictionary()
            for key in ["Size", "Root", "Info", "ID", "Encrypt"] {
                if let item = self.trailer[key] { trailer.set(key, raw: item.raw) }
            }
            trailer.set("Prev", raw: Array("\(tableOffset)".utf8))
            let start = out.count
            out += Array((table + "trailer\n").utf8) + trailer.raw + Array("\nstartxref\n\(start)\n%%EOF\n".utf8)
            return Data(out)
        }

        private static func padded(_ number: Int, _ width: Int) -> String {
            let text = String(number)
            return String(repeating: "0", count: max(0, width - text.count)) + text
        }
    }

    // MARK: - Names

    static func escapedName(_ name: String) -> [UInt8] {
        name.utf8.flatMap { byte -> [UInt8] in
            if (0x21...0x7E).contains(byte), byte != 0x23, !Reader.isDelimiter(byte) { return [byte] }
            let hex = String(byte, radix: 16, uppercase: true)
            return Array(("#" + (hex.count == 1 ? "0" : "") + hex).utf8)
        }
    }

    static func unescapedName(_ raw: [UInt8]) -> String {
        var out: [UInt8] = []
        var index = 0
        while index < raw.count {
            if raw[index] == 0x23, index + 2 < raw.count,
                let byte = UInt8(String(decoding: raw[(index + 1)...(index + 2)], as: UTF8.self), radix: 16)
            {
                out.append(byte)
                index += 3
            } else {
                out.append(raw[index])
                index += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }
}
