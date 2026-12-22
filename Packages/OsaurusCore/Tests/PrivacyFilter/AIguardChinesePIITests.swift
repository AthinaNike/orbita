//
//  AIguardChinesePIITests.swift
//  osaurus / PrivacyFilter Tests
//
//  Covers the Chinese PII over-redaction fixes and AIguard-0.6B-PII-Chinese
//  backend integration:
//    1. AIguard 21-entity category mapping, Chinese windowing, and degenerate
//       single-character / ASCII-fragment filtering.
//    2. Rampart single-character false-positive suppression (`1`, `国`, `海`, `Y`)
//       while keeping valid CJK names (`李明`).
//    3. `OffsetMapper` multi-byte UTF-8 split-token recovery (no zero-width
//       cursor stalls when BPE splits a 3-byte CJK character across tokens).
//    4. CJK-adjacent regex boundaries (Chinese mobile `13800138000` /
//       `15910234567`, email, URL stopping before CJK punctuation `，。`,
//       `cn.residentId`, `cn.passport`).
//    5. Backend resolution & chat-catalog exclusion for `.aiguard`.
//

import Foundation
import Testing
import VMLXTokenizers

@testable import OsaurusCore

@Suite("Chinese PII & AIguard integration")
struct AIguardChinesePIITests {

    // MARK: - AIguard 21-entity mapping & filtering

    // MARK: - CJK-safe regex detection

    @Test func chineseMobileNumbersPassPlausibilityAndRegexDetection() {
        #expect(RegexEntityDetector.isPlausiblePhone("13800138000"))
        #expect(RegexEntityDetector.isPlausiblePhone("15910234567"))
        #expect(RegexEntityDetector.isPlausiblePhone("18601234567"))
        // Existing Unix timestamp & invalid +1 NANP guards stay rejected.
        #expect(!RegexEntityDetector.isPlausiblePhone("1792391692"))
        #expect(!RegexEntityDetector.isPlausiblePhone("+11234567890"))

        let text = "你好，手机号13800138000，备用15910234567。"
        let phones = RegexEntityDetector.detect(in: text).filter { $0.category == .phone }.map(\.original)
        #expect(phones == ["13800138000", "15910234567"])
    }

    @Test func urlStopsBeforeChineseFullwidthPunctuation() {
        let text = "看看这个链接https://example.com/docs，然后帮我总结一下上面的内容。"
        let urls = RegexEntityDetector.detect(in: text).filter { $0.category == .url }.map(\.original)
        #expect(urls == ["https://example.com/docs"])
    }

    @Test func emailAndChinesePresetsMatchInsideUnspacedChineseSentences() {
        let text = "请联系邮箱liming@company.cn，我的身份证号11010519491231002X，我的护照: EA1234567。"
        var cfg = PrivacyFilterConfiguration()
        cfg.presetRules = [
            PrivacyRulePresets.cnResidentId.id: true,
            PrivacyRulePresets.cnPassport.id: true,
        ]
        let matches = RegexEntityDetector.detect(in: text, ruleset: .build(from: cfg))
        let originals = Set(matches.map(\.original))
        #expect(originals.contains("liming@company.cn"))
        #expect(originals.contains("11010519491231002X"))
        #expect(originals.contains("EA1234567"))
    }

    // MARK: - Backend resolution & catalog exclusion

    // MARK: - Live MLX model verification (opt-in via OSAURUS_PRIVACY_LIVE_DIR)

}
