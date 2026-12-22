import Foundation
import Testing

@testable import OsaurusCore

/// The swap-pressure classifier's contract: severity keys on the episode's
/// MONOTONIC PEAK growth over the cold-load baseline (never absolute swap),
/// enters fast, exits only after the CURRENT growth recedes for sustained
/// samples, and the designer/QA emulation override parses strictly. The
/// episode lifecycle: cold loads begin/extend, warm reuse never resets,
/// failures with nothing resident clear, multi-model keeps one baseline.
@Suite struct SwapPressureMonitorTests {

    private func classify(
        current: Int64, peak: Int64? = nil,
        used: UInt64 = 6 << 30, total: UInt64 = 8 << 30,
        previous: SwapPressureMonitor.Severity, streak: inout Int
    ) -> SwapPressureMonitor.Severity {
        SwapPressureMonitor.classify(
            currentGrowthBytes: current,
            peakGrowthBytes: peak ?? current,
            usedBytes: used, totalBytes: total,
            previous: previous, exitStreak: &streak)
    }

    @Test("a Mac already deep in swap with no episode growth stays quiet")
    func absoluteSwapWithoutGrowthIsNone() {
        var streak = 0
        let severity = classify(
            current: 100 << 20, used: 7_500 << 20, total: 8 << 30,
            previous: .none, streak: &streak)
        #expect(severity == .none)
    }

    @Test("peak growth thresholds enter immediately")
    func enterThresholds() {
        var streak = 0
        #expect(classify(current: (3 << 29) - 1, previous: .none, streak: &streak) == .none)
        #expect(classify(current: 3 << 29, previous: .none, streak: &streak) == .elevated)
        #expect(classify(current: 4 << 30, previous: .none, streak: &streak) == .critical)
    }

    @Test("severity is judged on peak, so a transient dip cannot clear it alone")
    func peakIsMonotonicForEntry() {
        var streak = 0
        // Peak crossed critical, current dipped to zero: still critical
        // until the exit streak completes.
        #expect(
            classify(current: 0, peak: 5 << 30, previous: .critical, streak: &streak)
                == .critical)
        #expect(
            classify(current: 0, peak: 5 << 30, previous: .critical, streak: &streak)
                == .critical)
        #expect(
            classify(current: 0, peak: 5 << 30, previous: .critical, streak: &streak)
                == .none)
    }

    @Test("near-exhausted swap is critical only when the episode coincided with growth")
    func nearFullNeedsGrowth() {
        var streak = 0
        #expect(
            classify(
                current: 512 << 20, used: (8 << 30) - (60 << 20), total: 8 << 30,
                previous: .none, streak: &streak) == .none)
        #expect(
            classify(
                current: 2 << 30, used: (8 << 30) - (60 << 20), total: 8 << 30,
                previous: .none, streak: &streak) == .critical)
    }

    @Test("exit needs sustained current-growth calm below half the enter threshold")
    func hysteresis() {
        var streak = 0
        #expect(classify(current: 2 << 30, previous: .none, streak: &streak) == .elevated)
        #expect(
            classify(current: 100 << 20, peak: 2 << 30, previous: .elevated, streak: &streak)
                == .elevated)
        // Calm interrupted: streak resets.
        #expect(
            classify(current: 1 << 30, peak: 2 << 30, previous: .elevated, streak: &streak)
                == .elevated)
        #expect(
            classify(current: 100 << 20, peak: 2 << 30, previous: .elevated, streak: &streak)
                == .elevated)
        #expect(
            classify(current: 100 << 20, peak: 2 << 30, previous: .elevated, streak: &streak)
                == .elevated)
        #expect(
            classify(current: 100 << 20, peak: 2 << 30, previous: .elevated, streak: &streak)
                == .none)
    }

    @Test("worsening re-enters instantly regardless of streak")
    func worseningWins() {
        var streak = 2
        #expect(
            classify(current: 5 << 30, previous: .elevated, streak: &streak) == .critical)
        #expect(streak == 0)
    }

}
