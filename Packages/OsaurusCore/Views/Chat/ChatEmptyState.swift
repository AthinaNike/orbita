//
//  ChatEmptyState.swift
//  osaurus
//
//  Immersive empty state with prominent agent selector
//  and staggered entrance animations for a polished first impression.
//

import AppKit
import SwiftUI

// MARK: - Hero Avatar Metrics

/// Diameter for hero-sized agent avatars in the empty-state surfaces. Not
/// the design library's avatar size, which is sized for chat and list rows.
private let heroAvatarDiameter: CGFloat = 64
/// Font size for the icon/monogram inside a hero avatar (built-in `person.fill`
/// placeholder and `AgentAvatarView` monogram fallback).
private let heroAvatarIconFontSize: CGFloat = 28

// MARK: - Hero Agent Avatar

/// Renders a hero-sized avatar for a given agent. Built-in and custom
/// agents share the same `AgentAvatarView` path so the default Osaurus
/// agent gets the same gradient-circle backing as every other agent —
/// previously the built-in branch rendered the mascot PNG without that
/// backing, leaving the dino floating against the chat background.
/// Shared by `ChatEmptyState` and `ChatEmptyStateNoModels`.
private struct HeroAgentAvatar: View {
    @Environment(\.theme) private var theme
    let agent: Agent

    var body: some View {
        AgentAvatarView(
            mascotId: agent.avatar,
            name: agent.name,
            tint: theme.dataInk(seed: agent.name),
            diameter: heroAvatarDiameter,
            customImageURL: agent.customAvatarURL,
            monogramFontSize: heroAvatarIconFontSize,
            borderWidth: 0,
            bleedsToEdge: true,
            followsLibrarySize: false
        )
    }
}

struct ChatEmptyState: View {
    let hasModels: Bool
    let selectedModel: String?
    let agents: [Agent]
    let activeAgentId: UUID
    let quickActions: [AgentQuickAction]
    let onUseFoundation: (() -> Void)?
    let onQuickAction: (String) -> Void
    let onOpenOnboarding: (() -> Void)?
    /// Retry the provider connection from the no-models recovery
    /// state. nil hides the Retry action.
    var onRetryConnection: (() async -> Void)? = nil
    /// Open the providers management surface from the no-models recovery
    /// state. nil hides the Connect-a-provider action.
    var onOpenProviders: (() -> Void)? = nil

    @State private var hasAppeared = false
    @Environment(\.theme) private var theme

    private var activeAgent: Agent {
        agents.first { $0.id == activeAgentId } ?? Agent.default
    }

    /// Title text rendered above the subtitle. Resolution order:
    /// 1. per-agent override (`Agent.chatGreeting`), 2. time-of-day default.
    /// Whitespace-only strings are treated as nil so a cleared field falls
    /// through to the next layer.
    private var greetingText: String {
        if let custom = activeAgent.chatGreeting?.trimmingCharacters(in: .whitespacesAndNewlines),
            !custom.isEmpty
        {
            return custom
        }
        return greeting
    }

    /// Subtitle rendered beneath the greeting. Same precedence as
    /// `greetingText`: per-agent override
    /// (`Agent.chatSubtitle`) → the agent's own description → localized
    /// default. One rule for every agent: each one introduces itself (the
    /// built-in Orchestrator's description carries its role the same way a
    /// custom agent's does).
    private var subtitleText: LocalizedStringKey {
        if let custom = activeAgent.chatSubtitle?.trimmingCharacters(in: .whitespacesAndNewlines),
            !custom.isEmpty
        {
            return LocalizedStringKey(custom)
        }
        let description = activeAgent.displayDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if !description.isEmpty {
            return LocalizedStringKey(Self.greetingSubtitle(description))
        }
        return "How can I help you today?"
    }

    /// Longest subtitle the greeting shows before trimming to sentences.
    nonisolated static let greetingSubtitleLimit = 160

    /// An agent description shortened for the greeting: the leading whole
    /// sentences that fit in `limit` characters, so the subtitle ends on a
    /// full stop instead of an ellipsis mid-clause. A first sentence longer
    /// than the limit is kept whole and left to the line limit; whitespace
    /// runs (including newlines) collapse to single spaces.
    nonisolated static func greetingSubtitle(_ description: String, limit: Int = greetingSubtitleLimit) -> String {
        let text = description.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard text.count > limit else { return text }
        var sentences: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, _ in
            if let sentence { sentences.append(sentence.trimmingCharacters(in: .whitespaces)) }
        }
        var result = ""
        for sentence in sentences where !sentence.isEmpty {
            let next = result.isEmpty ? sentence : result + " " + sentence
            if next.count > limit { break }
            result = next
        }
        return result.isEmpty ? (sentences.first ?? text) : result
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: theme.space.s0) {
                    Spacer(minLength: 20)

                    if hasModels {
                        readyState
                    } else {
                        ChatEmptyStateNoModels(
                            hasAppeared: hasAppeared,
                            onOpenOnboarding: onOpenOnboarding,
                            onOpenProviders: onOpenProviders,
                            onRetryConnection: onRetryConnection
                        )
                    }

                    Spacer(minLength: 20)
                }
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                withAnimation(theme.motion.slow) {
                    hasAppeared = true
                }
            }
        }
        .onDisappear {
            hasAppeared = false
        }
    }

    // MARK: - Ready State (has models)

    private var readyState: some View {
        VStack(spacing: theme.space.s14) {
            // Hero avatar — agent's mascot as the focal point
            HeroAgentAvatar(agent: activeAgent)
                .opacity(hasAppeared ? 1 : 0)
                .scaleEffect(hasAppeared ? 1 : 0.85)
                .animation(theme.motion.springAnimation.delay(0.0), value: hasAppeared)

            greetingBlock
        }
        .padding(.horizontal, theme.space.s40)
    }

    /// Greeting + subtitle + quick actions block.
    @ViewBuilder
    private var greetingBlock: some View {
        VStack(spacing: theme.space.s14) {
            VStack(spacing: theme.space.s8) {
                HStack(spacing: theme.space.s6) {
                    Text(greetingText)
                        .textStyle(.title)
                        .foregroundColor(theme.text.primary)
                }
                .id("greeting-\(greetingText)")
                .transition(.opacity)
                .opacity(hasAppeared ? 1 : 0)
                .offset(y: hasAppeared ? 0 : 20)
                .animation(theme.motion.springAnimation.delay(0.1), value: hasAppeared)

                // Body type under the title: an agent's description runs a
                // sentence or two and must not compete with the greeting.
                Text(subtitleText, bundle: .module)
                    .textStyle(.body)
                    .foregroundColor(theme.text.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 460)
                    .transition(.opacity)
                    .opacity(hasAppeared ? 1 : 0)
                    .offset(y: hasAppeared ? 0 : 15)
                    .animation(theme.motion.springAnimation.delay(0.17), value: hasAppeared)
            }

            if !quickActions.isEmpty {
                staggeredQuickActions
            }
        }
    }

    /// Compact suggestion pills in a centered, weight-balanced wrapping
    /// flow. Pills are single-line and size to their label, and the layout
    /// repartitions rows to even widths, so any action count lays out
    /// cleanly — no orphan grid cells, wrapped labels, or clipped rows.
    private var staggeredQuickActions: some View {
        FlowLayout(spacing: theme.space.s8, alignment: .center, balanced: true) {
            ForEach(Array(quickActions.enumerated()), id: \.element.id) { index, action in
                QuickActionButton(action: action, onTap: onQuickAction)
                    .opacity(hasAppeared ? 1 : 0)
                    .offset(y: hasAppeared ? 0 : 15)
                    .animation(
                        theme.motion.springAnimation.delay(0.3 + Double(index) * 0.04),
                        value: hasAppeared
                    )
            }
        }
        .frame(maxWidth: 460)
        .padding(.top, theme.space.s8)
    }

    // MARK: - Helpers

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5 ..< 12: return L("Good morning")
        case 12 ..< 17: return L("Good afternoon")
        case 17 ..< 22: return L("Good evening")
        default: return L("Hello")
        }
    }
}

/// Default agent avatar for setup/no-models states, where there is no active
/// chat agent to anchor to.
@MainActor
private func defaultWelcomeAvatar() -> some View {
    let agent =
        AgentManager.shared.agents.first(where: { $0.id == Agent.defaultId })
        ?? Agent.default
    return HeroAgentAvatar(agent: agent)
}

// MARK: - Secondary action pill (setup / recovery states)

/// Quiet capsule-outline action used by the setup and recovery empty states,
/// where several same-weight choices sit side by side (the gradient
/// `GetStartedButton` stays reserved for the single primary action).
private struct EmptyStateSecondaryButton: View {
    let title: LocalizedStringKey
    var icon: String? = nil
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.space.s6) {
                if let icon {
                    Image(systemName: icon)
                        .glyphSize(.footnote, weight: .semibold)
                }
                Text(title, bundle: .module)
                    .textStyle(.label)
            }
            .foregroundColor(isHovered ? theme.text.primary : theme.text.secondary)
            .padding(.horizontal, theme.space.s16)
            .padding(.vertical, theme.space.s8)
            .background(
                Capsule()
                    .fill(isHovered ? theme.surface.subtle : Color.clear)
                    .overlay(
                        Capsule().strokeBorder(theme.border.subtle, lineWidth: theme.stroke.default)
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(theme.motion.quick) { isHovered = hovering }
        }
    }
}

// MARK: - No Models

private struct ChatEmptyStateNoModels: View {
    let hasAppeared: Bool
    let onOpenOnboarding: (() -> Void)?
    var onOpenProviders: (() -> Void)? = nil
    var onRetryConnection: (() async -> Void)? = nil

    @ObservedObject private var providerManager = RemoteProviderManager.shared
    @ObservedObject private var pickerCache = ModelPickerItemCache.shared
    @Environment(\.theme) private var theme
    @State private var isRetryingConnection = false
    @State private var preparingTimedOut = false

    /// Past this, a provider that still hasn't answered is treated as
    /// unreachable rather than slow.
    private static let preparingTimeout: Duration = .seconds(12)

    /// Models are still on their way: the picker hasn't finished its first
    /// pass, or an enabled provider is connecting or hasn't been tried yet.
    private var isPreparing: Bool {
        guard !preparingTimedOut, !isRetryingConnection else { return false }
        if !pickerCache.isLoaded { return true }
        return providerManager.configuration.providers.contains { provider in
            guard provider.enabled else { return false }
            guard let state = providerManager.providerStates[provider.id] else { return true }
            return state.isConnecting || (!state.isConnected && state.lastError == nil)
        }
    }

    var body: some View {
        content
            .animation(theme.motion.standard, value: isPreparing)
            .task {
                try? await Task.sleep(for: Self.preparingTimeout)
                preparingTimedOut = true
            }
    }

    @ViewBuilder
    private var content: some View {
        if isPreparing {
            preparingState
                .transition(.opacity)
        } else if !OnboardingService.shared.shouldShowOnboarding {
            // Onboarding finished but no model is reachable, most commonly
            // because Ollama or LM Studio isn't running. Recover in place:
            // retry or connect a provider,
            // never send the user back through the whole wizard.
            connectionRecoveryState
        } else {
            noModelsState
        }
    }

    private var noModelsState: some View {
        VStack(spacing: theme.space.s14) {
            defaultWelcomeAvatar()
                .opacity(hasAppeared ? 1 : 0)
                .scaleEffect(hasAppeared ? 1 : 0.85)
                .animation(theme.motion.springAnimation.delay(0.0), value: hasAppeared)

            VStack(spacing: theme.space.s8) {
                Text("One more step", bundle: .module)
                    .textStyle(.title)
                    .foregroundColor(theme.text.primary)
                    .opacity(hasAppeared ? 1 : 0)
                    .offset(y: hasAppeared ? 0 : 20)
                    .animation(theme.motion.springAnimation.delay(0.1), value: hasAppeared)

                Text("ORBITA needs an AI to work — either a cloud provider or a local model.", bundle: .module)
                    .textStyle(.heading)
                    .foregroundColor(theme.text.secondary)
                    .multilineTextAlignment(.center)
                    .opacity(hasAppeared ? 1 : 0)
                    .offset(y: hasAppeared ? 0 : 15)
                    .animation(theme.motion.springAnimation.delay(0.17), value: hasAppeared)
            }
            .frame(maxWidth: 340)

            GetStartedButton {
                onOpenOnboarding?()
            }
            .opacity(hasAppeared ? 1 : 0)
            .offset(y: hasAppeared ? 0 : 12)
            .scaleEffect(hasAppeared ? 1 : 0.97)
            .animation(theme.motion.springAnimation.delay(0.25), value: hasAppeared)
        }
        .padding(.horizontal, theme.space.s40)
    }

    /// Launch is still finding models: a quiet avatar and spinner instead of
    /// an error the user can't act on yet.
    private var preparingState: some View {
        VStack(spacing: theme.space.s14) {
            defaultWelcomeAvatar()
                .opacity(hasAppeared ? 1 : 0)
                .scaleEffect(hasAppeared ? 1 : 0.85)
                .animation(theme.motion.springAnimation.delay(0.0), value: hasAppeared)

            HStack(spacing: theme.space.s8) {
                SettingsSpinner(size: .small)
                Text("Getting your models ready…", bundle: .module)
                    .textStyle(.heading)
                    .foregroundColor(theme.text.secondary)
            }
            .opacity(hasAppeared ? 1 : 0)
            .offset(y: hasAppeared ? 0 : 12)
            .animation(theme.motion.springAnimation.delay(0.1), value: hasAppeared)
        }
        .padding(.horizontal, theme.space.s40)
    }

    /// Recoverable first-chat state for a completed onboarding whose brain
    /// isn't reachable (Ollama closed, a provider offline).
    private var connectionRecoveryState: some View {
        VStack(spacing: theme.space.s14) {
            defaultWelcomeAvatar()
                .opacity(hasAppeared ? 1 : 0)
                .scaleEffect(hasAppeared ? 1 : 0.85)
                .animation(theme.motion.springAnimation.delay(0.0), value: hasAppeared)

            VStack(spacing: theme.space.s8) {
                Text("Couldn't reach your AI", bundle: .module)
                    .textStyle(.title)
                    .foregroundColor(theme.text.primary)
                    .opacity(hasAppeared ? 1 : 0)
                    .offset(y: hasAppeared ? 0 : 20)
                    .animation(theme.motion.springAnimation.delay(0.1), value: hasAppeared)

                Text(
                    "ORBITA couldn't connect to a model just now. Check that Ollama or LM Studio is running and retry, or connect a provider.",
                    bundle: .module
                )
                .textStyle(.heading)
                .foregroundColor(theme.text.secondary)
                .multilineTextAlignment(.center)
                .opacity(hasAppeared ? 1 : 0)
                .offset(y: hasAppeared ? 0 : 15)
                .animation(theme.motion.springAnimation.delay(0.17), value: hasAppeared)
            }
            .frame(maxWidth: 420)

            VStack(spacing: theme.space.s10) {
                if onRetryConnection != nil {
                    GetStartedButton(
                        title: isRetryingConnection ? "Retrying…" : "Retry connection"
                    ) {
                        retryConnection()
                    }
                }
                if let onOpenProviders {
                    EmptyStateSecondaryButton(
                        title: "Connect a provider",
                        icon: "key.fill",
                        action: onOpenProviders
                    )
                }
            }
            .opacity(hasAppeared ? 1 : 0)
            .offset(y: hasAppeared ? 0 : 12)
            .animation(theme.motion.springAnimation.delay(0.25), value: hasAppeared)
        }
        .padding(.horizontal, theme.space.s40)
    }

    private func retryConnection() {
        guard !isRetryingConnection, let onRetryConnection else { return }
        isRetryingConnection = true
        Task {
            await onRetryConnection()
            isRetryingConnection = false
        }
    }
}

// MARK: - Quick Action Button 

/// One compact suggestion pill: glyph + single-line label in a capsule.
/// Sized to its content so a wrapping flow can pack any number of actions
/// into tidy centered rows.
struct QuickActionButton: View {
    let action: AgentQuickAction
    let onTap: (String) -> Void

    @State private var isHovered = false
    @Environment(\.theme) private var theme

    var body: some View {
        Button {
            onTap(action.prompt)
        } label: {
            HStack(spacing: theme.space.s6) {
                Image(systemName: action.icon)
                    .glyphSize(.caption, weight: .medium)
                    .foregroundColor(isHovered ? theme.text.primary : theme.text.secondary)

                // Single line, capped so an unusually long custom-agent
                // label truncates instead of producing a pill wider than
                // the flow container.
                Text(action.text)
                    .textStyle(.caption, weight: 500)
                    .foregroundColor(isHovered ? theme.text.primary : theme.text.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 280, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, theme.space.s12)
            .padding(.vertical, theme.space.s8)
            .background(
                Capsule()
                    .fill(theme.action.secondary[isHovered ? .hover : .default].background)
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                isHovered ? theme.border.strong : theme.action.border,
                                lineWidth: theme.stroke.default
                            )
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(theme.motion.quick) {
                isHovered = hovering
            }
        }
    }
}

// MARK: - Get Started Button

private struct GetStartedButton: View {
    var title: LocalizedStringKey = "Finish setup"
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.space.s8) {
                Text(title, bundle: .module)
                    .textStyle(.label, weight: 600)

                Image(systemName: "arrow.right")
                    .glyphSize(.caption, weight: .semibold)
                    .offset(x: isHovered ? 2 : 0)
            }
            .foregroundColor(theme.action.primary[isHovered ? .hover : .default].foreground)
            .padding(.horizontal, theme.space.s24)
            .padding(.vertical, theme.space.s12)
            .background(
                Capsule()
                    .fill(theme.action.primary[isHovered ? .hover : .default].background)
            )
            .themeElevation(theme.elevation.raised)
        }
        .buttonStyle(.plain)
        .padding(.top, theme.space.s8)
        .onHover { hovering in
            withAnimation(theme.motion.quick) {
                isHovered = hovering
            }
        }
    }
}

// MARK: - Preview

#if DEBUG
    struct ChatEmptyState_Previews: PreviewProvider {
        static var previews: some View {
            VStack {
                ChatEmptyState(
                    hasModels: true,
                    selectedModel: "foundation",
                    agents: [.default],
                    activeAgentId: Agent.default.id,
                    quickActions: AgentQuickAction.defaultChatQuickActions,
                    onUseFoundation: {},
                    onQuickAction: { _ in },
                    onOpenOnboarding: nil
                )
            }
            .frame(width: 700, height: 600)
            .background(CustomizableTheme.dark().surface.canvas)

            VStack {
                ChatEmptyState(
                    hasModels: false,
                    selectedModel: nil,
                    agents: [.default],
                    activeAgentId: Agent.default.id,
                    quickActions: AgentQuickAction.defaultChatQuickActions,
                    onUseFoundation: {},
                    onQuickAction: { _ in },
                    onOpenOnboarding: {}
                )
            }
            .frame(width: 700, height: 600)
            .background(CustomizableTheme.dark().surface.canvas)
        }
    }
#endif
