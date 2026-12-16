//
//  OfficeXML.swift
//  osaurus
//
//  Shared pieces of ORBITA's designed Word / PowerPoint writers
//  (`OfficeDeckBuilder`, `OfficeDocxBuilder`): XML escaping, units, the
//  content error the tools turn into `invalidArgs`, local images (PNG /
//  JPEG, sized from their headers) and a rough text-fit estimate.
//
//  Foundation only, so the writers stay pure functions from a description
//  to the bytes of a package.
//

import Foundation

/// A problem in what the model sent (bad chart data, unknown layout, …).
/// `field` names the argument so the model can fix it on the next call.
struct OfficeContentError: Error, Equatable {
    let message: String
    let field: String?
    let expected: String?

    init(_ message: String, field: String? = nil, expected: String? = nil) {
        self.message = message
        self.field = field
        self.expected = expected
    }
}

enum OfficeXML {
    static let header = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"

    /// Text and attribute escaping; drops characters XML 1.0 forbids.
    static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "\t": out += " "
            default:
                let v = scalar.value
                if v < 0x20 && v != 0x0A && v != 0x0D { continue }
                if v == 0xFFFE || v == 0xFFFF { continue }
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// English Metric Units: 914 400 per inch.
    static func emu(_ inches: Double) -> Int { Int((inches * 914_400).rounded()) }

    static func pt(_ points: Double) -> Int { Int((points * 12_700).rounded()) }

    static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\r" || $0 == "\t" }).joined(separator: " ")
    }
}

// MARK: - Images

/// A local picture to place in a document. Only PNG and JPEG: both open
/// everywhere (Office, Keynote, Pages, LibreOffice).
struct OfficeImage: Equatable {
    let data: Data
    /// `png` or `jpeg` (the package extension and content type).
    let format: String
    let pixelWidth: Int
    let pixelHeight: Int

    var contentType: String { format == "png" ? "image/png" : "image/jpeg" }
    var aspect: Double { pixelHeight > 0 ? Double(pixelWidth) / Double(pixelHeight) : 1 }

    static let maxBytes = 25 * 1024 * 1024

    init?(data: Data) {
        guard data.count >= 24, data.count <= Self.maxBytes else { return nil }
        let bytes = [UInt8](data.prefix(64 * 1024))
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            // IHDR is always the first chunk: width/height at 16..23.
            let w = Self.be32(bytes, 16)
            let h = Self.be32(bytes, 20)
            guard w > 0, h > 0 else { return nil }
            self.init(data: data, format: "png", width: w, height: h)
        } else if bytes.starts(with: [0xFF, 0xD8]) {
            guard let (w, h) = Self.jpegSize(data) else { return nil }
            self.init(data: data, format: "jpeg", width: w, height: h)
        } else {
            return nil
        }
    }

    private init(data: Data, format: String, width: Int, height: Int) {
        self.data = data
        self.format = format
        self.pixelWidth = width
        self.pixelHeight = height
    }

    private static func be32(_ b: [UInt8], _ i: Int) -> Int {
        Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3])
    }

    /// Walks the JPEG markers to the first start-of-frame.
    private static func jpegSize(_ data: Data) -> (Int, Int)? {
        let b = [UInt8](data)
        var i = 2
        while i + 9 < b.count {
            guard b[i] == 0xFF else { i += 1; continue }
            let marker = b[i + 1]
            if marker == 0xFF { i += 1; continue }
            if marker == 0xD8 || marker == 0x01 || (0xD0...0xD7).contains(marker) { i += 2; continue }
            let length = Int(b[i + 2]) << 8 | Int(b[i + 3])
            let isSOF = (0xC0...0xCF).contains(marker) && marker != 0xC4 && marker != 0xC8 && marker != 0xCC
            if isSOF {
                let h = Int(b[i + 5]) << 8 | Int(b[i + 6])
                let w = Int(b[i + 7]) << 8 | Int(b[i + 8])
                return w > 0 && h > 0 ? (w, h) : nil
            }
            guard length >= 2 else { return nil }
            i += 2 + length
        }
        return nil
    }

    /// Crop (in OOXML 1/1000 %) so the picture fills a `width`×`height`
    /// frame without distortion, keeping the centre.
    func coverCrop(width: Double, height: Double) -> (l: Int, t: Int, r: Int, b: Int) {
        guard width > 0, height > 0 else { return (0, 0, 0, 0) }
        let frame = width / height
        if aspect > frame {
            let cut = Int(((1 - frame / aspect) / 2 * 100_000).rounded())
            return (cut, 0, cut, 0)
        } else if aspect < frame {
            let cut = Int(((1 - aspect / frame) / 2 * 100_000).rounded())
            return (0, cut, 0, cut)
        }
        return (0, 0, 0, 0)
    }
}

/// Loads an image the model named; returns nil (and the tool reports a
/// warning) when it can't.
typealias OfficeImageLoader = (String) -> Result<OfficeImage, OfficeContentError>

// MARK: - Text fit

/// Picks a font size so text fits a box, from a rough average glyph width.
/// Good enough to keep long bullets inside their card; PowerPoint never
/// re-flows a generated file on open, so the size has to be right here.
enum OfficeTextFit {
    struct Line {
        var text: String
        var indent: Double = 0  // inches
        var spaceBefore: Double = 0.5  // in lines of the font size
        var scale: Double = 1  // relative size (e.g. a bold heading line)
    }

    static func height(_ lines: [Line], width: Double, size: Double, lineSpacing: Double = 1.18) -> Double {
        var total = 0.0
        for line in lines {
            let s = size * line.scale
            let charWidth = s * 0.53 / 72  // inches
            let usable = max(0.3, width - line.indent)
            let perLine = max(1, Int(usable / charWidth))
            let count = max(1, line.text.count)
            let rows = Double((count + perLine - 1) / perLine)
            total += rows * s * lineSpacing / 72 + line.spaceBefore * s / 72
        }
        return total
    }

    /// Largest size in `range` (step 1pt) whose text fits `width`×`height`.
    static func size(_ lines: [Line], width: Double, height: Double, range: ClosedRange<Double>) -> Double {
        var size = range.upperBound
        while size > range.lowerBound {
            if self.height(lines, width: width, size: size) <= height { return size }
            size -= 1
        }
        return range.lowerBound
    }
}
