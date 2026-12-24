//
//  LessonsRailButton.swift
//  osaurus
//
//  Lessons on the main window's rail, drawn like its other destinations.
//  It opens and closes the Lessons window, shows as selected while the
//  window is open, and carries a dot while a lesson is in progress.
//

import SwiftUI

struct LessonsRailButton: View {
    @Environment(\.theme) private var theme
    @ObservedObject private var runner = LessonRunner.shared

    var body: some View {
        if runner.totalCount > 0 {
            let inProgress = runner.activeLesson != nil
            PlanciaRailItem(
                icon: .lessons, label: L("Lessons"), isActive: runner.isWindowOpen, showsDot: inProgress
            ) {
                runner.toggleWindow()
            }
            .settingsLandingAnchor("lessons.rail")
            .animation(theme.motion.quick, value: inProgress)
            .accessibilityValue(
                inProgress
                    ? Text(L("Lesson in progress"))
                    : Text(L("\(runner.completedCount) of \(runner.totalCount) done"))
            )
            .onAppear { runner.restoreWindow() }
        }
    }
}
