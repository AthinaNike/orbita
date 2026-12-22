import Foundation
import Testing

@testable import OsaurusCore

@Suite("Media discovery for delegation")
struct MediaDiscoveryTests {

    @Test func inspectionReflectsMediaToggles() {
        var agent = Agent(name: "Media helper")
        agent.settings.imageEnabled = true
        agent.settings.videoEnabled = true
        let enabled = AgentCapabilitiesPayload.payload(for: agent)
        #expect(enabled["image_enabled"] as? Bool == true)
        #expect(enabled["video_enabled"] as? Bool == true)
        agent.settings.videoEnabled = false
        #expect(AgentCapabilitiesPayload.payload(for: agent)["video_enabled"] as? Bool == false)
    }

}
