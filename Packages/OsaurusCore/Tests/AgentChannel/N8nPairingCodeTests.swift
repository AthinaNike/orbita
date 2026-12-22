//
//  N8nPairingCodeTests.swift
//  osaurus
//
//  The pairing code is the one artifact the n8n node consumes. These tests
//  pin its wire shape (prefix, base64url JSON, field names) because the TS
//  decoder in `n8n-nodes-osaurus` reads exactly these bytes.
//

import Foundation
import Testing

@testable import OsaurusCore

struct N8nPairingCodeTests {
    private static let verification = AgentChannelN8nInboundVerification(method: .hmacSHA256)

    @Test func noneVerificationIsCoercedToHMAC() {
        let code = N8nPairingCode(urls: ["http://127.0.0.1:1337"], cid: "x", secret: "y", vfy: .none)
        #expect(code.vfy == "hmac_sha256")
        #expect(code.verificationMethod == .hmacSHA256)
    }

    @Test func decodeRejectsBadInput() {
        #expect(throws: N8nPairingCodeError.missingPrefix) {
            _ = try N8nPairingCode.decode("eyJ2IjoxfQ")
        }
        #expect(throws: N8nPairingCodeError.unsupportedVersion(2)) {
            _ = try N8nPairingCode.decode("osrs-n8n-2.eyJ2IjoyfQ")
        }
        #expect(throws: N8nPairingCodeError.malformedPayload) {
            _ = try N8nPairingCode.decode("osrs-n8n-1.!!!")
        }
        let missingSecret = N8nPairingCode.prefix
            + Data(#"{"v":1,"cid":"c","secret":"","urls":["http://127.0.0.1:1"],"vfy":"hmac_sha256"}"#.utf8)
            .base64urlEncoded
        #expect(throws: N8nPairingCodeError.missingField("secret")) {
            _ = try N8nPairingCode.decode(missingSecret)
        }
    }

    @Test func decodeToleratesSurroundingWhitespace() throws {
        let code = N8nPairingCode(urls: ["http://127.0.0.1:1337"], cid: "c", secret: "s", vfy: .hmacSHA256)
        let decoded = try N8nPairingCode.decode("  \(code.encoded())\n")
        #expect(decoded == code)
    }
}
