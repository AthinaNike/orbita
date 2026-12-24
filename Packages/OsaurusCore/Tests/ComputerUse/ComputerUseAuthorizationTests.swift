import Foundation
import Testing

@testable import OsaurusCore

@Suite("Computer Use execution authorization")
struct ComputerUseAuthorizationTests {
    @Test func directInvocationDeniesTheDefaultAgent() async {
        let scope = SubagentScope(
            sessionId: "computer-direct-default",
            toolCallId: "computer-direct-default",
            agentId: Agent.defaultId
        )
        do {
            _ = try await ComputerUseKind(
                goal: "Open System Settings",
                limits: RunLimits()
            ).resolveModel(scope)
            Issue.record("Default agent direct Computer Use should be denied")
        } catch let SubagentError.denied(message) {
            #expect(message.contains("custom agent"))
        } catch {
            Issue.record("expected SubagentError.denied, got \(error)")
        }
    }

    /// Each refusal names its own gate so the user is sent to the right fix
    /// (switch agent / turn Tools on / flip the flag) rather than one shared
    /// "not enabled" that pointed everyone at the per-agent toggle.
    @Test func authorizationRefusalIsStageSpecific() {
        let defaultMessage = ComputerUseKind.authorizationRefusal(agentId: Agent.defaultId, agent: nil)
        #expect(defaultMessage?.contains("Default agent") == true)
        #expect(defaultMessage?.contains("custom agent") == true)

        let unknown = ComputerUseKind.authorizationRefusal(agentId: UUID(), agent: nil)
        #expect(unknown?.contains("not enabled") == true)
        #expect(unknown?.contains("could not be found") == true)

        var agent = Agent(name: "Ops")
        agent.toolsEnabled = false
        agent.settings.computerUseEnabled = true
        let toolsOff = ComputerUseKind.authorizationRefusal(agentId: agent.id, agent: agent)
        #expect(toolsOff?.contains("Tools is off") == true)

        agent.toolsEnabled = true
        agent.settings.computerUseEnabled = false
        let flagOff = ComputerUseKind.authorizationRefusal(agentId: agent.id, agent: agent)
        #expect(flagOff?.contains("not enabled") == true)
        #expect(flagOff?.contains("Subagents") == true)

        agent.settings.computerUseEnabled = true
        #expect(ComputerUseKind.authorizationRefusal(agentId: agent.id, agent: agent) == nil)
    }

    @Test func directInvocationDeniesAnUnknownCustomAgent() async {
        let scope = SubagentScope(
            sessionId: "computer-direct-missing",
            toolCallId: "computer-direct-missing",
            agentId: UUID()
        )
        do {
            _ = try await ComputerUseKind(
                goal: "Open System Settings",
                limits: RunLimits()
            ).resolveModel(scope)
            Issue.record("Unknown custom agent direct Computer Use should be denied")
        } catch let SubagentError.denied(message) {
            #expect(message.contains("not enabled"))
        } catch {
            Issue.record("expected SubagentError.denied, got \(error)")
        }
    }
}
