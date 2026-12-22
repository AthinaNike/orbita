//
//  AgentNodeSpec.swift
//  osaurus
//
//  Agent steps: hand one task to another agent and take its answer. The
//  agent is one of this Mac's. Only the rendered task text travels; the agent works with its own model, tools,
//  and permissions, and the step sees its final answer.
//

import Foundation

public struct AgentNodeSpec: Codable, Equatable, Sendable {
    /// The agent's name as the author saw it.
    public var agent: String
    /// What to ask the agent. A template string is rendered first.
    public var task: String
    /// Optional workspace mode hint (`"code"` or template like `{{input.mode}}`).
    /// Nil leaves folder auto-detection in charge.
    public var workspaceMode: String?
    /// Optional `session_id` of the agent's earlier session to reattach to
    /// (a template like `{{input.continue}}`). Blank starts a new session.
    public var continueSession: String?

    public init(
        agent: String,
        task: String = "",
        workspaceMode: String? = nil,
        continueSession: String? = nil
    ) {
        self.agent = agent
        self.task = task
        self.workspaceMode = workspaceMode
        self.continueSession = continueSession
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        agent = try c.decodeIfPresent(String.self, forKey: .agent) ?? ""
        task = try c.decodeIfPresent(String.self, forKey: .task) ?? ""
        workspaceMode = try c.decodeIfPresent(String.self, forKey: .workspaceMode)
        continueSession = try c.decodeIfPresent(String.self, forKey: .continueSession)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(agent, forKey: .agent)
        try c.encode(task, forKey: .task)
        try c.encodeIfPresent(workspaceMode, forKey: .workspaceMode)
        try c.encodeIfPresent(continueSession, forKey: .continueSession)
    }

    enum CodingKeys: String, CodingKey { case agent, task, workspaceMode, continueSession }

    public var requirement: AgentRequirement { AgentRequirement(name: agent) }

    public static let outputSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "text": .object(["type": .string("string")]),
            "agent": .object(["type": .string("string")]),
            "session_id": .object(["type": .string("string")]),
            "needs_input": .object(["type": .string("boolean")]),
        ]),
        "required": .array([.string("text"), .string("agent")]),
    ])
}

/// An agent a workflow's agent steps hand work to. Bound per Mac: an
/// installer may point it at another of their agents
/// (`InstallBindings.agents`).
public struct AgentRequirement: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var name: String

    public init(name: String) {
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The binding key: the agent by name.
    public var id: String { "local:\(name.lowercased())" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            name: try c.decodeIfPresent(String.self, forKey: .name) ?? "")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
    }

    enum CodingKeys: String, CodingKey { case name }
}
