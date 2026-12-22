//
//  InFlightRunMarkerTests.swift
//  osaurus
//
//  The in-flight marker's lifecycle: written while local work runs, gone
//  when it ends, and turned into one notice only after an unattributed exit.
//

import Foundation
import Testing

@testable import OsaurusCore

struct InFlightRunMarkerTests {
    private func makeMarker() -> (InFlightRunMarker, URL) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("in-flight-\(UUID().uuidString)")
            .appendingPathComponent(InFlightRunMarker.fileName)
        return (InFlightRunMarker(fileURL: url), url)
    }

    @Test func fileExistsOnlyWhileWorkIsInFlight() {
        let (marker, url) = makeMarker()
        let load = marker.begin(.load, model: "m", sessionId: nil, footprintBytes: 5 << 30, pressure: .normal)
        let generation = marker.begin(.generation, model: "m", sessionId: "s", pressure: .warning)
        #expect(FileManager.default.fileExists(atPath: url.path))
        marker.end(load)
        #expect(FileManager.default.fileExists(atPath: url.path))
        marker.end(generation)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        marker.end(generation)
        marker.end(nil)
    }

    @Test func nothingInFlightMeansNoNotice() {
        let (marker, _) = makeMarker()
        #expect(marker.evaluateAtLaunch(verdict: .unattributed) == nil)
    }

}
