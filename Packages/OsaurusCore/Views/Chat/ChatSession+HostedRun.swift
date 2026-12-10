//
//  ChatSession+HostedRun.swift
//  osaurus
//
//  ORBITA: no device sync, so no chat here is run or served by another of
//  the user's Macs. These stay so the chat UI keeps one code path; they are
//  always nil / false.
//

import Foundation

extension ChatSession {
    /// The host's device id when this chat's agent runs on another Mac.
    var hostDeviceElsewhere: String? { nil }

    /// The Mac that served this chat when it isn't this one.
    var servedElsewhere: String? { nil }

    /// Waiting on another Mac to answer the latest turn.
    var isWaitingOnHost: Bool { false }
}
