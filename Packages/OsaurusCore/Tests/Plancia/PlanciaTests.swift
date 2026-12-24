//
//  PlanciaTests.swift
//  osaurusTests
//
//  The numbers behind the Plancia look: themes that stay readable, dials
//  that never overrun, the day's automations, a run's steps and the files a
//  chat has read.
//

import Foundation
import SwiftUI
import Testing

@testable import OsaurusCore

@Suite("Plancia")
@MainActor
struct PlanciaTests {
    // MARK: Themes

    @Test func fiveThemesAndOnlyAlbaIsLight() {
        let family = ThemePresets.orbitaFamily.map(\.document)
        #expect(family.map(\.name) == ["Orbita", "Eclissi", "Abisso", "Tramonto", "Alba"])
        #expect(family.first?.id == ThemePresets.osaurusID)
        #expect(family.filter { $0.lockedAppearance == .light }.map(\.name) == ["Alba"])
        #expect(family.dropLast().allSatisfy { $0.lockedAppearance == .dark })
        #expect(family.allSatisfy { ThemePresets.isPreset($0.id) })
    }

    @Test func everyThemeKeepsTextAndNeedlesReadable() throws {
        for document in ThemePresets.orbitaFamily.map(\.document) {
            let entry = ThemePreviewCache.entry(document, try ThemeCompiler.cached(document, highContrast: false))
            let theme = try #require(entry.modes.first)
            let palette = PlanciaPalette(theme)
            #expect(entry.modes.count == 1)
            for surface in [palette.space, palette.bar, palette.panel] {
                for (name, ink) in [
                    ("text", palette.text), ("soft", palette.textSoft), ("muted", palette.textMuted),
                    ("accent", palette.accent), ("second", palette.second), ("ok", palette.ok),
                ] {
                    let ratio = ThemeContrast.ratio(ink, surface)
                    #expect(ratio >= 4.5, "\(document.name): \(name) is \(ratio):1")
                }
            }
        }
    }

    // MARK: Instruments

    @Test func dialStaysBetweenEmptyAndFull() {
        #expect(PlanciaDial.lit(nil) == 0)
        #expect(PlanciaDial.lit(.nan) == 0)
        #expect(PlanciaDial.lit(-1) == 0)
        #expect(PlanciaDial.lit(0.4) == 0.4)
        #expect(PlanciaDial.lit(3) == 1)
        #expect(PlanciaSpeedometer.fraction(of: nil) == nil)
        #expect(PlanciaSpeedometer.fraction(of: 25) == 0.5)
        #expect(PlanciaSpeedometer.fraction(of: 400) == 0.8)
    }

    @Test func numbersAreItalian() {
        #expect(PlanciaFormat.decimal(9.84) == "9,8")
        #expect(PlanciaFormat.tokens(850) == "850")
        #expect(PlanciaFormat.tokens(6_200) == "6k")
        #expect(PlanciaFormat.duration(0.133) == "133 ms")
        #expect(PlanciaFormat.duration(4.2) == "4,2 s")
        #expect(PlanciaFormat.duration(125) == "2 min 5 s")
    }

    @Test func orbitHoldsEveryAgentItShows() {
        for count in 0...20 {
            let layout = PlanciaOrbit.layout(count: count)
            #expect(layout.shown + layout.hidden == count)
            #expect(layout.shown <= PlanciaOrbit.capacity)
            for index in 0..<layout.shown {
                let point = PlanciaOrbit.position(index, of: layout.shown, side: PlanciaOrbit.designSide)
                #expect((0...PlanciaOrbit.designSide).contains(point.x))
                #expect((0...PlanciaOrbit.designSide).contains(point.y))
            }
        }
    }

    // MARK: Automations

    private func event(_ name: String, _ frequency: ScheduleFrequency, isEnabled: Bool = true) -> OsaurusEvent {
        OsaurusEvent(
            name: name, isEnabled: isEnabled, source: .schedule(ScheduleSourceConfig(frequency: frequency)),
            action: EventPipelineFixtures.agentAction())
    }

    @Test func dayShowsEveryStartInOrder() throws {
        let now = try #require(
            Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 12)))
        let events = [
            event("Posta", .daily(hour: 9, minute: 30)),
            event("Ogni ora", .hourly(minute: 0)),
            event("Spenta", .daily(hour: 10, minute: 0), isEnabled: false),
        ]
        let slots = PlanciaDay.slots(for: events, on: now)
        #expect(slots.filter { $0.name == "Ogni ora" }.count == 24)
        #expect(slots.filter { $0.name == "Posta" }.count == 1)
        #expect(!slots.contains { $0.name == "Spenta" })
        #expect(slots.map(\.date) == slots.map(\.date).sorted())
        #expect(PlanciaDay.next(for: events, after: now)?.name == "Ogni ora")
        #expect(PlanciaDay.angle(of: now).degrees == 90)
    }

    // MARK: Chat

    private func call(_ id: String, _ name: String, _ arguments: String) -> ToolCall {
        ToolCall(id: id, type: "function", function: ToolCallFunction(name: name, arguments: arguments))
    }

    @Test func routeCoversOnlyTheLatestRequest() {
        let old = ChatTurn(role: .assistant, content: "")
        old.toolCalls = [call("a", "file_read", "{}")]
        let reading = ChatTurn(role: .assistant, content: "")
        reading.toolCalls = [call("b", "file_read", #"{"path":"730.pdf"}"#)]
        reading.toolResults = ["b": "ok"]
        reading.toolCallDurations = ["b": 0.4]
        let answer = ChatTurn(role: .assistant, content: "Ecco il totale.")
        let turns = [
            ChatTurn(role: .user, content: "Prima"), old, ChatTurn(role: .user, content: "Poi"), reading, answer,
        ]
        let steps = PlanciaRoute.steps(for: turns, isStreaming: false)
        #expect(steps.count == 2)
        #expect(steps.first?.duration == 0.4)
        #expect(steps.last?.isArrival == true)
        #expect(!steps.contains { $0.isRunning })
        #expect(PlanciaRoute.steps(for: turns, isStreaming: true).last?.isRunning == true)
    }

    @Test func documentsAreListedOnceNewestFirst() {
        let turn = ChatTurn(role: .assistant, content: "")
        turn.toolCalls = [
            call("a", "file_read", #"{"path":"730.pdf"}"#),
            call("b", "file_read", #"{"path":"/tmp/altro/note.md"}"#),
            call("c", "file_read", #"{"path":"730.pdf"}"#),
            call("d", "file_write", #"{"path":"nuovo.md"}"#),
            call("e", "file_read", #"{"path":"in-corso.md"}"#),
        ]
        turn.toolResults = ["a": "ok", "b": "ok", "c": "ok", "d": "ok"]
        let items = PlanciaDocuments.items(for: [turn], folder: URL(fileURLWithPath: "/tmp/studio"))
        #expect(items.map(\.name) == ["730.pdf", "note.md"])
        #expect(items.first?.url?.path == "/tmp/studio/730.pdf")
    }

    // MARK: Project archive

    @Test func archiveCountsByKind() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("plancia-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("Documenti"), withIntermediateDirectories: true)
        for name in ["Documenti/a.pdf", "b.docx", "c.xlsx", "d.qqq", "e.qqq", "f.qqq", ".nascosto.pdf"] {
            try Data().write(to: folder.appendingPathComponent(name))
        }
        let result = PlanciaArchiveCount.kinds(in: folder)
        #expect(!result.isPartial)
        #expect(
            result.kinds == [
                .init(name: "Documenti", count: 2), .init(name: "Fogli di calcolo", count: 1),
                .init(name: "Altro", count: 3),
            ])
    }

    // MARK: Home

    @Test func orbitLeavesRoomForTheMessageBox() {
        typealias Arrangement = OrbitaHomeHUD.Arrangement
        #expect(Arrangement.threeColumns.orbitSide(in: 1600, height: 1200) == 620)
        #expect(Arrangement.threeColumns.orbitSide(in: 1600, height: 820) <= 820 - Arrangement.belowOrbit)
        #expect(Arrangement.fitting(560) != .threeColumns)
        #expect(Arrangement.fitting(560).orbitSide(in: 560, height: 1200) <= 560)
        #expect(Arrangement.fitting(560).orbitSide(in: 560, height: 300) == 280)
        #expect(
            Arrangement.stacked.orbitSide(in: 880, height: 820)
                <= 820 - Arrangement.belowOrbit - Arrangement.stackedHeader)
    }

    @Test func theRingTurnsOnlyWhenAsked() {
        let ring = PlanciaRingView()
        ring.setTurning(true)
        #expect(ring.isTurning)
        ring.setTurning(false)
        #expect(!ring.isTurning)
    }

    @Test func aWeekdayScheduleReadsAsWords() {
        let weekdays = ScheduleFrequency.cron(expression: "0 8 * * 1-5").displayDescription
        #expect(!weekdays.contains("Cron"))
        #expect(ScheduleFrequency.cron(expression: "*/7 * * * *").displayDescription.contains("*/7"))
    }

    // MARK: Titles

    @Test func theStoredDefaultTitleIsShownInTheAppLanguage() {
        #expect(AllChatsModel.shownTitle("New Chat") == L("New Chat"))
        #expect(AllChatsModel.shownTitle("  ") == L("New Chat"))
        #expect(AllChatsModel.shownTitle("Spesa") == "Spesa")
    }
}
