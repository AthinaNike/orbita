//
//  PrivacyFilterEngine.swift
//  osaurus / PrivacyFilter
//
//  Finds personal data in a text with the deterministic detectors
//  (`RegexEntityDetector`: built-in patterns, presets, custom rules), with
//  an optional code-block masking pass, and performs the apply-approved-
//  entities substitution that produces the final outbound string.
//

import Foundation

@MainActor
public final class PrivacyFilterEngine {
    public static let shared = PrivacyFilterEngine()

    private init() {}

    /// Detect PII spans in `text`. Pre-interns each unique original
    /// into `map` so the review sheet can show stable placeholder
    /// tokens. Returns an empty array if nothing is detected.
    ///
    /// When `skipCodeBlocks` is true, fenced and inline code is
    /// masked out before the patterns run so we don't flag
    /// identifiers inside code. Detected ranges are
    /// translated back to the original input so callers can highlight
    /// the right characters in the review sheet.
    ///
    /// This is the public surface — it runs the all-built-ins ruleset
    /// so SDK callers stay simple. Internal pipeline callers use the
    /// `detect(in:map:skipCodeBlocks:ruleset:)` overload below to thread
    /// the user's configured ruleset (per-category toggles, presets,
    /// custom rules) through.
    public func detect(
        in text: String,
        map: RedactionMap,
        skipCodeBlocks: Bool = true
    ) async -> [DetectedEntity] {
        await detect(
            in: text,
            map: map,
            skipCodeBlocks: skipCodeBlocks,
            ruleset: .allBuiltins()
        )
    }

    /// Internal overload that takes an explicit `EffectiveRuleSet`.
    /// Used by `PrivacyFilterPipeline` to pass the user's current
    /// configuration (which built-ins are on, which presets are
    /// enabled, what custom rules are defined) into the regex layer.
    func detect(
        in text: String,
        map: RedactionMap,
        skipCodeBlocks: Bool,
        ruleset: RegexEntityDetector.EffectiveRuleSet
    ) async -> [DetectedEntity] {
        let (scanText, restore): (String, (Range<String.Index>) -> Range<String.Index>?)
        if skipCodeBlocks {
            let masked = CodeBlockMasker.mask(text)
            scanText = masked.masked
            restore = masked.restoreRange
        } else {
            scanText = text
            restore = { range in range }
        }

        // The patterns see the code-block-masked view, so nothing is pulled
        // out of code fences.
        let resolved = Self.mergeMatches(RegexEntityDetector.detect(in: scanText, ruleset: ruleset))

        // First pass: drop matches whose range maps back through the
        // code-block mask to a `nil` (entirely masked) or that sit
        // inside an app-injected context block (the `[Current Time]`
        // prefix is not user text), and collect the survivors. We do
        // this BEFORE interning so we don't pay for placeholders we're
        // about to throw away.
        let injected = InjectedContextSpans.ranges(in: scanText)
        var droppedInjected = 0
        var droppedMasked = 0
        var surviving: [(category: EntityCategory, original: String, range: Range<String.Index>, label: String?)] =
            []
        surviving.reserveCapacity(resolved.count)
        for match in resolved {
            if InjectedContextSpans.overlaps(match.range, injected) {
                droppedInjected += 1
                continue
            }
            guard let restored = restore(match.range) else {
                droppedMasked += 1
                continue
            }
            surviving.append((match.category, match.original, restored, match.label))
        }
        // Counts only, never text: enough to tell "nothing matched" from
        // "it was dropped" when a send goes out with no review.
        print(
            "[PrivacyFilter] Segment: \(scanText.count) chars, \(resolved.count) matched, dropped \(droppedInjected) in injected context, \(droppedMasked) in code, \(surviving.count) surviving."
        )

        // Second pass: batch-intern in a single actor hop. Previous
        // implementation awaited `map.intern(…)` per match — a 30-hit
        // segment cost 30 hops × segment_count. `internBatch` is
        // idempotent per-original (same semantics as `intern`).
        let placeholders = await map.internBatch(
            surviving.map { (original: $0.original, category: $0.category, label: $0.label) }
        )

        var out: [DetectedEntity] = []
        out.reserveCapacity(surviving.count)
        for (idx, match) in surviving.enumerated() {
            out.append(
                DetectedEntity(
                    category: match.category,
                    original: match.original,
                    range: match.range,
                    placeholder: placeholders[idx]
                )
            )
        }
        return out
    }

    /// Reduce matches to a non-overlapping set: sorted by start, and on
    /// overlap the longer span wins.
    fileprivate static func mergeMatches(_ matches: [RegexEntityDetector.Match]) -> [RegexEntityDetector.Match] {
        let sorted = matches.sorted { a, b in
            if a.range.lowerBound != b.range.lowerBound {
                return a.range.lowerBound < b.range.lowerBound
            }
            return a.original.count > b.original.count
        }
        var kept: [RegexEntityDetector.Match] = []
        for match in sorted {
            guard let last = kept.last, last.range.overlaps(match.range) else {
                kept.append(match)
                continue
            }
            if match.original.count > last.original.count {
                kept.removeLast()
                kept.append(match)
            }
        }
        return kept
    }

    /// Apply approved entities to the original text and return the
    /// scrubbed string. Ranges are applied right-to-left so earlier
    /// offsets stay valid as substitutions change string length.
    ///
    /// Unapproved entities are silently skipped — their placeholder
    /// stays in the map so future turns can still reuse it if the
    /// user changes their mind.
    public nonisolated func apply(_ entities: [DetectedEntity], to text: String) -> String {
        let approved =
            entities
            .filter { $0.approved }
            .sorted { $0.range.lowerBound > $1.range.lowerBound }

        var result = text
        for entity in approved {
            // Repeated occurrences of the same original may share a
            // placeholder but only one DetectedEntity carries the
            // canonical range used here. Other occurrences are
            // substituted by the simple find-and-replace fallback
            // below.
            result.replaceSubrange(entity.range, with: entity.placeholder.token)
        }

        // Second pass for repeated occurrences not covered by the
        // detector's range list. Runs left-to-right on the (already
        // partially scrubbed) string and replaces every literal
        // appearance of an approved original with its token. Cheap
        // when there are no duplicates because `range(of:)` short-
        // circuits at the first miss.
        for entity in entities where entity.approved {
            while let found = result.range(of: entity.original) {
                result.replaceSubrange(found, with: entity.placeholder.token)
            }
        }

        return result
    }
}
