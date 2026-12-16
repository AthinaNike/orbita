//
//  PDFWatermarker.swift
//  osaurus
//
//  Burns a diagonal text watermark ("BOZZA", "RISERVATO", …) into every
//  page of a PDF, or only some pages. PDFKit cannot persist custom-drawn
//  annotations, so each page is redrawn into a new PDF context with the
//  text on top. Pages keep their size and orientation; form fields keep
//  their filled values but become part of the page (no longer editable).
//

import AppKit
import CoreText
import Foundation
import PDFKit

enum PDFWatermarker {
    struct Options {
        var text: String
        /// 0.05…1, default 0.18.
        var opacity: CGFloat = 0.18
        /// Points; nil fits the text to the page diagonal.
        var fontSize: CGFloat?
        /// 0-based page indices; nil = every page.
        var pages: Set<Int>?
    }

    static func watermark(_ document: PDFDocument, options: Options) throws -> Data {
        let output = NSMutableData()
        guard let consumer = CGDataConsumer(data: output as CFMutableData),
            let context = CGContext(consumer: consumer, mediaBox: nil, nil)
        else {
            throw AppleToolError.execution("Couldn't create the output PDF.")
        }
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let box = page.bounds(for: .mediaBox)
            let rotation = ((page.rotation % 360) + 360) % 360
            let quarterTurn = rotation == 90 || rotation == 270
            let displayBox = CGRect(
                x: 0, y: 0, width: quarterTurn ? box.height : box.width, height: quarterTurn ? box.width : box.height)
            var pageBox = displayBox
            context.beginPage(mediaBox: &pageBox)

            // Draw the page upright ourselves: PDF /Rotate is clockwise, so
            // rotate the unrotated content into the display box, then draw
            // with the page's own rotation cleared (restored right after).
            context.saveGState()
            switch rotation {
            case 90:
                context.translateBy(x: 0, y: box.width)
                context.rotate(by: -.pi / 2)
            case 180:
                context.translateBy(x: box.width, y: box.height)
                context.rotate(by: .pi)
            case 270:
                context.translateBy(x: box.height, y: 0)
                context.rotate(by: .pi / 2)
            default:
                break
            }
            context.translateBy(x: -box.minX, y: -box.minY)
            let originalRotation = page.rotation
            page.rotation = 0
            page.draw(with: .mediaBox, to: context)
            page.rotation = originalRotation
            context.restoreGState()

            if options.pages?.contains(index) ?? true {
                drawText(options, in: displayBox, context: context)
            }
            context.endPage()
        }
        context.closePDF()
        return output as Data
    }

    private static func drawText(_ options: Options, in box: CGRect, context: CGContext) {
        let angle = atan2(box.height, box.width)
        let diagonal = (box.width * box.width + box.height * box.height).squareRoot()
        let probeFont = NSFont.boldSystemFont(ofSize: 100)
        let probeWidth = (options.text as NSString).size(withAttributes: [.font: probeFont]).width
        let fitted = probeWidth > 0 ? 100 * (diagonal * 0.7) / probeWidth : 72
        let size = options.fontSize ?? min(160, max(18, fitted))
        let font = NSFont.boldSystemFont(ofSize: size)
        let color = NSColor(calibratedWhite: 0.35, alpha: options.opacity)
        let attributed = NSAttributedString(
            string: options.text, attributes: [.font: font, .foregroundColor: color])
        let line = CTLineCreateWithAttributedString(attributed)
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)

        context.saveGState()
        context.translateBy(x: box.midX, y: box.midY)
        context.rotate(by: angle)
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: -bounds.width / 2 - bounds.minX, y: -bounds.height / 2 - bounds.minY)
        CTLineDraw(line, context)
        context.restoreGState()
    }
}
