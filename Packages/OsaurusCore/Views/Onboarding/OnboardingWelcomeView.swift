//
//  OnboardingWelcomeView.swift
//  osaurus
//
//  The Welcome chapter: the greeting over the landscape, and a glass card
//  with the pitch and "Get started". The dino itself belongs to the window's stage (`OnboardingView`)
//  so it can walk into the next chapter.
//

import SwiftUI

// MARK: - Chapter view

struct HelloChapterView: View {
    @Environment(\.theme) private var theme

    @ObservedObject var stage: OnboardingStage
    let onGetStarted: () -> Void

    var body: some View {
        OnboardingGreetingLayout(stage: stage) { card }
    }

    // MARK: Card

    private var card: some View {
        VStack(alignment: .leading, spacing: theme.space.s0) {
            Text(
                "ORBITA is your AI assistant on this Mac. Ask it anything, or have it handle jobs like your schedule and email. Your chats and files stay on this Mac, with no account and no data sent anywhere.",
                bundle: .module
            )
            .font(OnboardingTypography.subtitle)
            .foregroundColor(OnboardingPalette.labelPrimary)
            .fixedSize(horizontal: false, vertical: true)

            Spacer().frame(height: theme.space.s24)

            OnboardingPillButton(
                title: "Get started",
                style: .primary,
                size: .large,
                trailingSymbol: "arrow.right",
                action: onGetStarted
            )

        }
        .padding(theme.space.s24)
        .frame(width: OnboardingLayout.helloCardWidth, alignment: .leading)
        .background(OnboardingGlass(cornerRadius: OnboardingLayout.panelRadius))
        .onboardingEntrance(1)
    }

}

// MARK: - Greeting layout

/// The stage's greeting over the landscape at top left, and a chapter's
/// glass card at bottom right.
struct OnboardingGreetingLayout<Card: View>: View {
    @Environment(\.theme) private var theme

    @ObservedObject var stage: OnboardingStage
    @ViewBuilder let card: () -> Card

    var body: some View {
        ZStack(alignment: .topLeading) {
            greeting
                .padding(.leading, OnboardingLayout.greetingInset)
                .padding(.top, greetingTop)

            card()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(OnboardingLayout.contentPadding)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The glow is pinned to the window's top edge, so it offsets by exactly this.
    private var greetingTop: CGFloat { OnboardingLayout.stageTopInset + theme.space.s16 }

    private var greeting: some View {
        VStack(alignment: .leading, spacing: theme.space.s0) {
            ForEach(stage.greetingLines, id: \.self) { line in
                Text(verbatim: line)
                    .font(OnboardingTypography.greeting)
                    .foregroundColor(OnboardingPalette.labelPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: OnboardingLayout.greetingWidth, alignment: .leading)
        .onboardingEntrance(0)
        .background(alignment: .topLeading) { legibilityGlow }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: stage.greetingText))
        .accessibilityAddTraits(.isHeader)
    }

    /// A soft wash of the window canvas behind the greeting so it reads on
    /// every landscape, light or dark.
    private var legibilityGlow: some View {
        // Elliptical so it fades out exactly at the frame's edges.
        EllipticalGradient(
            colors: [OnboardingPalette.windowBackground, OnboardingPalette.windowBackground.opacity(0)],
            center: .topLeading,
            startRadiusFraction: 0,
            endRadiusFraction: 1
        )
        .opacity(0.55)
        .frame(width: OnboardingLayout.greetingWidth * 1.4, height: OnboardingLayout.greetingWidth * 0.7)
        .offset(x: -OnboardingLayout.greetingInset, y: -greetingTop)
        .allowsHitTesting(false)
    }
}
