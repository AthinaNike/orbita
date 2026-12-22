//
//  WorkflowMediaModelCard.swift
//  osaurus
//
//  In setup's Models step: one image or video model a workflow's steps run
//  on. Ready when a connected provider has one; otherwise where to connect
//  a provider.
//

import SwiftUI

struct WorkflowMediaModelCard: View {
    @Environment(\.theme) private var theme

    let requirement: MediaModelRequirement
    /// The steps that use it, by name.
    let steps: [String]
    /// What blocks it here; nil when a model is ready.
    let issue: SetupItem?
    /// Leaves setup for another tab. Nil hides those actions.
    let onLeave: ((ManagementTab) -> Void)?

    /// The connected model it runs on now, if any.
    private var readyModel: String? {
        guard issue == nil,
            case .success(let hit) = MediaModelResolver.resolve(
                requirement.model, action: requirement.action, candidates: MediaModelResolver.liveCandidates())
        else { return nil }
        return hit.displayName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space.s12) {
            HStack(alignment: .firstTextBaseline, spacing: theme.space.s6) {
                VStack(alignment: .leading, spacing: theme.space.s2) {
                    Text(verbatim: requirement.action.modelTitle)
                        .textStyle(.label, weight: 600)
                        .foregroundColor(theme.text.primary)
                    if !steps.isEmpty {
                        Text(verbatim: L("Used by \(WorkflowSummary.list(steps))"))
                            .textStyle(.caption)
                            .foregroundColor(theme.text.tertiary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: theme.space.s8)
                if let name = requirement.model.id ?? requirement.model.family {
                    StatusChip(name, icon: "photo")
                }
            }
            if issue == nil {
                Label {
                    Text(verbatim: readyModel.map { L("Ready: \($0)") } ?? L("Ready"))
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundColor(theme.status.success.foreground)
                }
                .textStyle(.caption, weight: 500)
                .foregroundColor(theme.text.secondary)
                .transition(.opacity)
            } else {
                source
                    .transition(.opacity)
            }
        }
        .padding(theme.space.s16)
        .settingsChrome(.inset)
        .animation(theme.motion.standard, value: issue == nil)
    }

    // MARK: - Source

    private var source: some View {
        row(icon: "cloud", text: issue?.detail ?? L("This step runs on a connected provider.")) {
            if let onLeave {
                button(L("Connect a Provider"), icon: "link", primary: true) { onLeave(.providers) }
            }
        }
    }

    // MARK: - Parts

    private func row<Trailing: View>(
        icon: String, text: String, @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: theme.space.s8) {
            Image(systemName: icon)
                .glyphSize(.caption)
                .foregroundColor(theme.status.info.foreground)
            Text(verbatim: text)
                .font(SettingsFont.rowDescription)
                .foregroundColor(theme.text.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: 120, alignment: .leading)
                .layoutPriority(1)
            Spacer(minLength: theme.space.s8)
            trailing()
        }
    }

    private func button(_ title: String, icon: String, primary: Bool, action: @escaping () -> Void) -> some View {
        SettingsButton(primary ? .primary : .secondary, title, icon: icon, size: .compact, verbatim: true, action: action)
            .fixedSize()
    }
}

extension WorkflowDefinition {
    /// The names of the steps a media requirement stands for: media steps
    /// with its action and model, or tool steps calling `tool`.
    func stepNames(for requirement: MediaModelRequirement, tool: String? = nil) -> [String] {
        nodes.compactMap { node in
            switch node.kind {
            case .media(let spec)?:
                guard tool == nil, MediaModelRequirement(action: spec.action, model: spec.model).id == requirement.id
                else { return nil }
                return node.name
            case .tool(let spec)?:
                return spec.tool.name == tool ? node.name : nil
            default:
                return nil
            }
        }
    }
}
