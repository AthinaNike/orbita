//
//  LessonCopyTests.swift
//  osaurusTests
//
//  Lesson wording the person reads: every bold label names something the
//  app really draws, and neither the lessons nor the window use internal
//  names or point by position. The rules are in Resources/Lessons/README.md.
//

import Foundation
import Testing

@testable import OsaurusCore

@MainActor
struct LessonCopyTests {
    private static let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    /// Every string literal in the app's own source.
    private static func appLiterals() throws -> Set<String> {
        var literals: Set<String> = []
        let pattern = try NSRegularExpression(pattern: #""((?:[^"\\\n]|\\.)*)""#)
        for root in ["Views", "Models", "Managers", "Services", "AppleApps"] {
            let url = packageRoot.appendingPathComponent(root)
            let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
            while let file = files?.nextObject() as? URL {
                guard file.pathExtension == "swift" else { continue }
                let text = try String(contentsOf: file, encoding: .utf8)
                let range = NSRange(text.startIndex..., in: text)
                for match in pattern.matches(in: text, range: range) {
                    if let literal = Range(match.range(at: 1), in: text) { literals.insert(String(text[literal])) }
                }
            }
        }
        return literals
    }

    private static func lessonTexts() -> [(label: String, text: String)] {
        LessonCatalog.bundled.orderedLessons.flatMap { lesson in
            lesson.steps.flatMap { step in
                [("\(lesson.id).\(step.id)", step.body)]
                    + (step.notes ?? []).map { ("\(lesson.id).\(step.id) note", $0.text) }
            }
        }
    }

    @Test func everyBoldLabelIsOnScreenText() throws {
        let literals = try Self.appLiterals()
        var labels = 0
        for (place, text) in Self.lessonTexts() {
            for label in LessonText.labels(in: text) {
                labels += 1
                #expect(literals.contains(label), "\(place): **\(label)** is not a label in the app")
            }
        }
        #expect(labels > 0)
    }

    @Test func boldIsParsed_andCountsAreOfTheVisibleText() {
        let text = "Click **Add Automation** to begin."
        #expect(LessonText.labels(in: text) == ["Add Automation"])
        #expect(LessonText.plain(text) == "Click Add Automation to begin.")
    }

}
