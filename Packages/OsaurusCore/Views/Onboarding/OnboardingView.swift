//
//  OnboardingView.swift
//  osaurus
//
//  The onboarding window: a stage over the brand landscape where the dino
//  stands across two chapters. Welcome greets the person and pitches
//  Osaurus; Model sets up where Osaurus runs (Raptor on this Mac, a
//  provider key, or Osaurus Cloud). Home's Start card follows, in the main
//  window this one morphs into (`OnboardingHandoff`). The overlay
//  controls, chapter indicator, and modal hosts live here so they stay
//  stable across chapter transitions, and each chapter's mutable state
//  lives in a `@StateObject` here so values survive the slide.
//

import AppKit
import SwiftUI

// MARK: - Onboarding Step

public enum OnboardingStep: Int, CaseIterable {
    case welcome
    case configureAI
}

// MARK: - Navigation Direction

enum OnboardingDirection {
    case forward
    case backward
}

/// The pointer over the onboarding window, kept apart from the view state
/// so pointer moves only redraw the landscape.
@MainActor
final class OnboardingPointer: ObservableObject {
    @Published var location: CGPoint?
}

// MARK: - Onboarding View

public struct OnboardingView: View {
    @Environment(\.isEnabled) private var inspectionEnabled
    /// ORBITA: the first-run window is always the dark space look,
    /// whatever the app's light or dark setting.
    private static let spaceTheme: any ThemeProtocol = CustomizableTheme(config: .darkDefault)
    private var theme: any ThemeProtocol { Self.spaceTheme.catalogFamily(55, enabled: inspectionEnabled) }
    let onComplete: () -> Void

    @State private var currentStep: OnboardingStep
    @State private var direction: OnboardingDirection = .forward
    /// Latched by `finishOnboarding`: the chapter content dissolves, leaving
    /// the landscape and the dino for the handoff.
    @State private var isFinishing = false
    /// Latched while the day-one team is created at finish, before the
    /// farewell beat; blocks a second finish.
    @State private var isSeedingTeam = false
    /// Guards the one-shot first appearance.
    @State private var didStart = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Guards the one-shot identity warm-up kicked off when the user
    /// reaches the Configure AI step, and tells `configureImplicitDefaults`
    /// that identity setup is already in flight (so it doesn't start a second,
    /// racing `OsaurusIdentity.setup()` at finish).
    @State private var didPrepareIdentity = false

    @StateObject private var configureAIState = ConfigureAIState()
    @StateObject private var stage: OnboardingStage
    @StateObject private var pointer = OnboardingPointer()

    // Identity and sandbox are configured implicitly on
    // completion (see `configureImplicitDefaults`) rather than shown as their
    // own steps — the crypto/sandbox vocabulary read as jargon to
    // non-technical users.

    /// An installed bundle asked to skip the intro: the window opens on
    /// Configure AI, and Home opens without its Start card.
    private let skipsIntro: Bool
    /// Welcome and Model; what follows happens on Home.
    private let chapters: [OnboardingChapter]
    public init(onComplete: @escaping () -> Void) {
        self.init(skipsIntro: BundleOnboardingPreferences.effective.skip, onComplete: onComplete)
    }

    init(skipsIntro: Bool, onComplete: @escaping () -> Void) {
        self.onComplete = onComplete
        self.skipsIntro = skipsIntro
        self.chapters = [.welcome, .model]
        _currentStep = State(initialValue: skipsIntro ? .configureAI : .welcome)
        _stage = StateObject(wrappedValue: OnboardingStage())
    }

    private var chapter: OnboardingChapter { currentStep == .configureAI ? .model : .welcome }

    public var body: some View {
        Group {

        ZStack {
            OnboardingPalette.windowBackground.ignoresSafeArea()

            OnboardingBackdropHost(stage: stage, pointer: pointer)

            ZStack {
                // Chapter content slides; clipped so the slide never bleeds
                // over the window's rounded corners.
                ZStack {
                    stepContent
                        .id(currentStep)
                        .transition(slideTransition)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .opacity(isFinishing ? 0 : 1)
                .allowsHitTesting(!isFinishing)

                OnboardingStageDino(stage: stage)

                OnboardingDinoHelp(stage: stage, maxRight: helpMaxRight, pages: helpPages)
                    .opacity(isFinishing ? 0 : 1)
                    .allowsHitTesting(!isFinishing)

                // Overlay chrome: the chapter indicator, Back (Brain only)
                // and Close pinned to the window's top edge, above the slide.
                overlayControls
                    .opacity(isFinishing ? 0 : 1)
                    .zIndex(5)

                // Window-root modal host: it must dim and block the whole
                // window while open, so it can't live inside a step's layout.
                if currentStep == .configureAI && configureAIState.connectDialog != nil {
                    ProviderConnectDialog(state: configureAIState)
                        .transition(OnboardingMotion.modalFade)
                        .zIndex(10)
                }
            }
            .frame(width: OnboardingMetrics.windowWidth, height: OnboardingMetrics.windowHeight)
        }
        // `smooth`, not `bouncy`: this drives the scrim's opacity, and an
        // overshooting spring makes the dimming visibly pulse past its
        // target. The dialog's own transition supplies the character.
        .animation(OnboardingMotion.smooth, value: configureAIState.connectDialog != nil)
        .animation(theme.motion.standard, value: isFinishing)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The host window is `.titled` + `.fullSizeContentView` with a hidden
        // titlebar, so NSHostingView still reports a ~28pt top safe-area
        // inset. Without this, the fixed 640pt content gets centered in the
        // reduced safe area — shifted ~14pt down and clipped at the bottom.
        .ignoresSafeArea()
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let location):
                pointer.location = location
                stage.pointerMoved(to: location)
            case .ended:
                pointer.location = nil
            }
        }
        .onAppear {
            // `.onAppear` can fire more than once (window re-activation).
            if !didStart {
                didStart = true
                if skipsIntro { openOnBrainSetup() }
            }
            if !skipsIntro { stage.greet() }
        }
        .onChange(of: helpTopic) { _, _ in stage.closeHelp() }
        .onChange(of: currentStep) { _, newStep in
            if newStep == .configureAI {
                prepareIdentity()
            }
        }

        }.environment(\.theme, theme)
        .preferredColorScheme(.dark)
}

    // MARK: - Step content dispatch

    @ViewBuilder
    private var stepContent: some View {
        switch currentStep {
        case .welcome:
            HelloChapterView(
                stage: stage,
                onGetStarted: { advance(to: .configureAI) }
            )
        case .configureAI:
            ConfigureAIStepView(
                state: configureAIState,
                onComplete: { finishOnboarding(skipped: false) }
            )
        }
    }

    // MARK: - Dino help

    private var helpTopic: OnboardingHelp.Topic {
        switch currentStep {
        case .welcome: return .welcome
        case .configureAI:
            switch configureAIState.screen {
            case .home, .localApps: return .paths
            case .keys, .byok, .claudeCode: return .ownAccount
            }
        }
    }

    /// Welcome: short of the glass card. Model: inside the left column,
    /// clear of the setup panel.
    private var helpMaxRight: CGFloat {
        switch currentStep {
        case .welcome:
            return OnboardingMetrics.windowWidth - OnboardingLayout.contentPadding
                - OnboardingLayout.helloCardWidth - OnboardingLayout.columnGap
        case .configureAI:
            return OnboardingLayout.contentPadding + OnboardingLayout.brainColumnWidth
        }
    }

    private func helpPages() -> [String] { OnboardingHelp.pages(helpTopic) }

    // MARK: - Overlay controls

    /// Back (Brain only) and Skip setup on glass at the top corners, with
    /// the chapter indicator centered between them.
    private var overlayControls: some View {
        VStack {
            ZStack {
                OnboardingChapterIndicator(current: chapter, chapters: chapters)
                HStack {
                    if currentStep == .configureAI && !skipsIntro {
                        OnboardingCircleIconButton(
                            systemName: "arrow.left",
                            action: {
                                advance(to: .welcome, direction: .backward)
                            },
                            accessibilityLabelKey: "Back"
                        )
                        .transition(.opacity)
                    }
                    Spacer(minLength: 0)
                    OnboardingGlassTextButton(title: "Skip setup") { finishOnboarding(skipped: true) }
                }
            }
            .frame(height: OnboardingLayout.glassButtonDiameter)
            Spacer(minLength: 0)
        }
        .padding(OnboardingLayout.glassButtonInset)
        .animation(OnboardingMotion.snappy, value: currentStep)
    }

    /// One-shot background warm-up: create the identity master key when
    /// missing (fresh install — no biometric prompt).
    private func prepareIdentity() {
        guard !didPrepareIdentity else { return }
        didPrepareIdentity = true
        Task.detached(priority: .utility) {
            // Same gate as `configureImplicitDefaults`: `setup()` on an
            // existing identity falls into `loadExistingIdentity()`, which
            // prompts for biometrics — unwanted noise during onboarding.
            if !OsaurusIdentity.exists() {
                _ = try? await OsaurusIdentity.setup()
            }
        }
    }

    // MARK: - Slide Transition (push-fade)

    /// Direction-aware push-fade: the crossfade carries the step change
    /// while a short directional drift supplies continuity. A plain
    /// crossfade under Reduce Motion.
    private var slideTransition: AnyTransition {
        OnboardingMotion.pushFade(direction: direction, reduceMotion: reduceMotion)
    }

    // MARK: - Navigation

    private func advance(to step: OnboardingStep, direction: OnboardingDirection = .forward) {
        self.direction = direction
        if step == .configureAI {
            stage.enterBrain()
        } else {
            stage.returnToHello()
        }
        withAnimation(reduceMotion ? theme.motion.standard : OnboardingMotion.gentle) {
            currentStep = step
        }
    }

    /// The bundle-skip start: the window opens on Configure AI, so do what
    /// `advance(to: .configureAI)` and the step change would have done.
    private func openOnBrainSetup() {
        stage.enterBrain()
        prepareIdentity()
    }

    // MARK: - Finish

    /// Completes the first run: the Orchestrator becomes the active agent, a
    /// fresh install gets the starter team, and the chosen brain is pinned.
    private func finishOnboarding(skipped: Bool) {
        // One-shot: the farewell beat below keeps the window interactive for
        // a moment, so a double-tap on Skip/CTA must not re-run completion.
        guard !isFinishing, !isSeedingTeam else { return }

        // First chat lands on the built-in Orchestrator: it introduces
        // ORBITA, configures things, and routes work to the team.
        AgentManager.shared.setActiveAgent(Agent.defaultId)
        configureImplicitDefaults()

        // A fresh install gets the team before the first chat opens. The
        // teammates are pinned with the Orchestrator so delegating never
        // swaps a local model. Onboarding completes after the seed, so a quit
        // mid-seed runs it again on the next launch.
        if OnboardingService.shared.isFreshInstall {
            isSeedingTeam = true
            let options = TeamSeeder.Options(
                developerMac: DeveloperMacSignal.isDeveloperMac(),
                brainIsLocal: configureAIState.committedProviderIsLocal,
                excludedTeammates: BundleOnboardingPreferences.effective.excludeTeammates
            )
            // Lessons open on Start here for a newcomer; a bundle that skips
            // the intro leaves them collapsed.
            if skipped || !skipsIntro { LessonProgressStore.shared.noteFreshInstall() }
            Task { @MainActor in
                let team = await TeamSeeder.seedFreshInstall(options)
                OnboardingBrainPin.pin(configureAIState, forAgents: [Agent.defaultId] + team.map(\.id))
                OnboardingService.shared.completeOnboarding()
                playFarewell()
            }
            return
        }

        // Pin the Orchestrator's default model to the brain the user chose on
        // the Configure AI step, so the first chat respects their selection.
        OnboardingBrainPin.pin(configureAIState, forAgents: [Agent.defaultId])
        OnboardingService.shared.completeOnboarding()
        playFarewell()
    }

    // MARK: - Sandbox availability

    /// Whether this machine supports the sandbox (macOS 26+ / Containerization).
    /// Only gates whether `configureImplicitDefaults` persists the default
    /// sandbox config.
    private var sandboxAvailable: Bool {
        SandboxManager.State.shared.availability.isAvailable
    }

    /// The chapter content dissolves, then the window becomes the chat
    /// (`OnboardingHandoff`).
    private func playFarewell() {
        isFinishing = true
        Task { @MainActor in
            if !reduceMotion { await OnboardingChoreography.sleep(0.3) }
            onComplete()
        }
    }

    /// Identity and sandbox no longer have their own
    /// onboarding steps — the crypto/sandbox vocabulary read as
    /// jargon to non-technical users. We set them up implicitly here so the
    /// user gets the same end state without ever seeing the technical framing.
    private func configureImplicitDefaults() {
        // Identity: generate the master signature silently. On a fresh
        // install `OsaurusIdentity.setup()` writes the key to iCloud
        // Keychain with no biometric prompt. We gate on `exists()` because
        // when a master is already present `setup()` would fall into
        // `loadExistingIdentity()`, which *does* prompt for biometrics —
        // unwanted noise for someone re-running onboarding. Skipped when the
        // Configure AI step's warm-up already kicked setup off (it may still
        // be in flight, so `exists()` alone can't dedupe it).
        if !didPrepareIdentity && !OsaurusIdentity.exists() {
            Task.detached(priority: .utility) {
                _ = try? await OsaurusIdentity.setup()
            }
        }

        // Sandbox: persist the default CPU/RAM config on machines that
        // support it and download the runtime in the background (no VM
        // boot, no UI takeover). The container still boots lazily the
        // first time it's needed, but from cache instead of a cold download.
        if sandboxAvailable {
            SandboxConfigurationStore.save(SandboxConfigurationStore.load())
            Task { await SandboxManager.shared.prefetchRuntimeAssetsInBackground() }
        }
    }
}
