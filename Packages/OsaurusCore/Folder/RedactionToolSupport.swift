//
//  RedactionToolSupport.swift
//  osaurus
//
//  Shared machinery for the `detect_pii` / `redact_file` folder tools:
//  ad-hoc rule parsing and the detection runner both tools call.
//
//  Design constraints (see plan):
//  - Ad-hoc `custom_rules` are per-call and EPHEMERAL. They are never
//    written into `PrivacyFilterConfiguration.customRules` — that store
//    drives the user's cloud-outbound scrubbing and agent tool calls
//    must not mutate it.
//  - Uses engine primitives (`PrivacyFilterEngine.detect`) directly,
//    NOT `PrivacyFilterPipeline.applyOutbound`: the outbound pipeline's
//    scrub/unscrub round-trip and session redaction stores are wrong
//    for permanent file redaction.

import Foundation

// MARK: - Ad-hoc rule parsing

enum RedactionToolSupport {

    /// Cap on agent-supplied `custom_rules` per call.
    static let maxCustomRules = 32

    /// One agent-supplied rule that failed validation; surfaced per-rule
    /// in the tool result so a single bad regex doesn't fail the call.
    struct RejectedRule {
        let name: String
        let reason: String
    }

    struct ParsedRules {
        let rules: [PrivacyRule]
        let rejected: [RejectedRule]
    }

    /// Parse the `custom_rules` argument into ephemeral `PrivacyRule`
    /// values. Each entry: `{name, pattern, placeholder?, category?,
    /// case_sensitive?}`. Invalid patterns are rejected per-rule (compile
    /// check via `RegexEntityDetector.safeCompile` happens later at
    /// compile time; here we validate shape and emptiness).
    static func parseCustomRules(_ value: Any?) -> ParsedRules? {
        guard let value else { return ParsedRules(rules: [], rejected: []) }
        guard let raw = value as? [[String: Any]] else { return nil }
        var rules: [PrivacyRule] = []
        var rejected: [RejectedRule] = []
        for (index, entry) in raw.enumerated() {
            let name = (entry["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "rule_\(index)"
            guard rules.count < maxCustomRules else {
                rejected.append(
                    RejectedRule(name: name, reason: "over the \(maxCustomRules)-rule cap"))
                continue
            }
            guard let pattern = entry["pattern"] as? String, !pattern.isEmpty else {
                rejected.append(RejectedRule(name: name, reason: "missing or empty `pattern`"))
                continue
            }
            let category =
                (entry["category"] as? String).flatMap(EntityCategory.init(rawValue:)) ?? .secret
            let rule = PrivacyRule(
                name: name,
                pattern: pattern,
                category: category,
                enabled: true,
                kind: .regex,
                caseSensitive: (entry["case_sensitive"] as? Bool) ?? true,
                placeholderLabel: entry["placeholder"] as? String
            )
            // Compile check now so the failure is attributable to THIS
            // rule instead of silently dropping matches at detect time.
            switch RegexEntityDetector.safeCompile(pattern, caseSensitive: rule.caseSensitive) {
            case .success:
                rules.append(rule)
            case .failure(let error):
                rejected.append(RejectedRule(name: name, reason: "invalid regex: \(error)"))
            }
        }
        return ParsedRules(rules: rules, rejected: rejected)
    }

    /// Ephemeral ruleset: the default safety net (built-ins + the
    /// fresh-install presets for this Mac's locale, so US SSN and the
    /// like are still covered) + the parsed ad-hoc rules. Constructed
    /// via a throwaway configuration value; the persisted store is
    /// never read or written.
    static func ruleset(customRules: [PrivacyRule]) -> RegexEntityDetector.EffectiveRuleSet {
        var config = PrivacyFilterConfiguration.freshInstall()
        config.customRules = customRules
        return .build(from: config)
    }

    // MARK: - Detection runner

    /// Every result carries this, so the agent doesn't take an empty list
    /// for "no names in here".
    static let coverageNote =
        "People's names and street addresses are not recognized by the built-in patterns. "
        + "Pass the ones you know as `custom_rules`, or fix them with `file_edit`."

    /// Run detection over `text` with the built-in patterns and the call's
    /// own rules.
    static func detect(in text: String, customRules: [PrivacyRule]) async -> [DetectedEntity] {
        await PrivacyFilterEngine.shared.detect(
            in: text,
            map: RedactionMap(conversationID: UUID()),
            skipCodeBlocks: false,
            ruleset: ruleset(customRules: customRules))
    }
}
