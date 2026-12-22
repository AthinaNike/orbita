//
//  SubagentKind.swift
//  OsaurusCore — Subagent framework
//
//  The pluggable contract every nested subagent KIND conforms to. Adding a
//  future kind (privacy loop, code exec, browser) means writing ONE
//  conformer — the host (`SubagentSession`), the live feed, the recursion
//  guard and the compact-result normalization are all shared and need no
//  edits.
//
//  The tool entry point parses its arguments, constructs a concrete kind
//  capturing them, and hands it to `SubagentSession.run(_:tool:)`. Keeping
//  arg-parsing in the tool/kind init means the protocol methods stay uniform
//  so the host can drive `any SubagentKind`.
//

import Foundation

/// One nested subagent implementation. A value/reference type that has
/// already captured its parsed request, so the host can run it uniformly.
public protocol SubagentKind: Sendable {
    /// The kind's registry descriptor: gate + tool name(s) + guidance + display
    /// + `modelSource`. Each kind returns its `SubagentCapabilityRegistry`
    /// entry, so the kind and the registry are one value (no parallel struct).
    var capability: SubagentCapability { get }

    /// One-line human label for the live feed row header (goal / task /
    /// prompt). Defaults to the capability id.
    var feedTitle: String { get }

    /// Resolve + validate the target model before anything runs. Throw `SubagentError` to fail cleanly.
    func resolveModel(_ scope: SubagentScope) async throws -> ResolvedModel

    /// Permission decision (policy gate / interactive prompt / rich gate).
    /// Each kind owns its consent UX; the host only needs the verdict.
    func permission(_ scope: SubagentScope, _ resolved: ResolvedModel) async -> SubagentDecision

    /// Re-read any mutable execution authority after an interactive permission
    /// boundary and before a prepared run is returned. Most subagent kinds have
    /// no request-local mutable authority and use the default passthrough.
    ///
    /// Spawn overrides this narrowly: an Ask panel can stay open while its
    /// allow-list, budgets, target agent, tool grant, or model changes. Those
    /// values must be re-resolved without admitting/loading a model, and the
    /// approved target must remain identical.
    func revalidateAfterPermission(
        _ scope: SubagentScope,
        approved resolved: ResolvedModel
    ) async throws -> ResolvedModel

    /// Final execution-authority check immediately before process-wide
    /// admission/residency work. This closes the small prepare→execute race for
    /// kinds whose authorization comes from mutable settings. The default is a
    /// no-op; only the owning kind should opt in.
    func validateExecutionAuthority(
        _ scope: SubagentScope,
        resolved: ResolvedModel
    ) async throws

    /// Run the inner loop, emitting progress to `feed` and honoring
    /// `interrupt`. Returns the compact result or throws `SubagentError`.
    func run(
        _ scope: SubagentScope,
        _ resolved: ResolvedModel,
        feed: SubagentFeed,
        interrupt: InterruptToken
    ) async throws -> SubagentResult

}

extension SubagentKind {
    public var feedTitle: String { capability.id }

    public func revalidateAfterPermission(
        _ scope: SubagentScope,
        approved resolved: ResolvedModel
    ) async throws -> ResolvedModel {
        resolved
    }

    public func validateExecutionAuthority(
        _ scope: SubagentScope,
        resolved: ResolvedModel
    ) async throws {}
}
