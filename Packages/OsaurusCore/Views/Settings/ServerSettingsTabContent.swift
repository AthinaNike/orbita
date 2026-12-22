//
//  ServerSettingsTabContent.swift
//  osaurus
//
//  Server → Settings panel. Two-pane layout with a sticky action bar:
//
//   ┌──────────────┬──────────────────────────────────────────┐
//   │ Sidebar      │  [Validation banner — only on errors]    │
//   │ (grouped     │                                          │
//   │  anchors,    │  ScrollView of section cards             │
//   │  pure nav)   │                                          │
//   ├──────────────┴──────────────────────────────────────────┤
//   │ [● Unsaved]  [⟳ Restart required]    [Reset] [Save]     │
//   └─────────────────────────────────────────────────────────┘
//
//  Click an anchor → `ScrollViewReader.scrollTo(...)`. Save / Reset
//  live in the full-width sticky `ServerSettingsActionBar` at the
//  bottom of the window so they're always in the user's eye line and
//  feel anchored to the entire panel, not just the content pane. The
//  restart-required signal lives as a chip in that same bar (not a
//  top banner) since it's "state about what happens when you Save".
//

import AppKit
import SwiftUI

struct ServerSettingsTabContent: View {
    @EnvironmentObject var server: ServerController
    @ObservedObject private var themeManager = ThemeManager.shared
    @Environment(\.settingsLandingPending) private var pendingLandingAnchor
    @State private var renderedLandingAnchors: Set<String> = []
    @State private var tabWidth: CGFloat = 0

    /// Local working copy — saved to disk only on "Save Changes" so
    /// typing in a text field doesn't restart the NIO server every
    /// keystroke.
    @State private var draft: ServerConfiguration = .default
    /// Fallback conversation window for models whose provider does not
    /// declare a maximum.
    @State private var draftMetadataFallbackTokens: Int?
    @State private var savedMetadataFallbackTokens: Int?
    @State private var draftContextLengthCap: Int?
    @State private var savedContextLengthCap: Int?

    @State private var hasLoaded: Bool = false
    @State private var saving: Bool = false
    @State private var successMessage: String?
    @State private var activeSection: ServerSettingsSection = .connection

    @ObservedObject private var managementState = ManagementStateManager.shared
    /// Section that just received a settings-search landing, briefly glowing.
    @State private var landedSection: ServerSettingsSection?
    @State private var landedClearTask: Task<Void, Never>?

    private var theme: ThemeProtocol { themeManager.currentTheme }

    /// Honour a settings-search result that targets a Server section: scroll to
    /// it and glow it once. Clears the one-shot request after applying.
    private func applySectionRequest() {
        guard let raw = managementState.serverSectionRequest,
            let section = ServerSettingsSection(rawValue: raw)
        else { return }
        managementState.serverSectionRequest = nil
        activeSection = section
        landedClearTask?.cancel()
        landedSection = section
        landedClearTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            guard !Task.isCancelled else { return }
            if landedSection == section { landedSection = nil }
        }
    }

    private var hasUnsavedChanges: Bool {
        !draft.matchesServerSettings(of: server.configuration)
            || draftMetadataFallbackTokens != savedMetadataFallbackTokens
            || draftContextLengthCap != savedContextLengthCap
    }

    /// True when saving the draft would rebind a server that is running.
    /// Drives the "Restart required" chip in `ServerSettingsActionBar`.
    private var requiresRestart: Bool {
        server.isRunning && ServerController.requiresRestart(from: server.configuration, to: draft)
    }

    private static let sidebarWidth: CGFloat = 220

    /// The minimap and the sections share the page column; the sections'
    /// scroller stays at the window's edge, so the column is placed by
    /// insetting the minimap rather than by capping the whole tab.
    private var columnGutter: CGFloat {
        max(0, (tabWidth - MainPageLayout.contentWidth - 2 * theme.settingsPageInset) / 2)
    }

    private var sectionsColumnWidth: CGFloat {
        MainPageLayout.contentWidth + 2 * theme.settingsPageInset - Self.sidebarWidth
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: theme.space.s0) {
                HStack(spacing: theme.space.s0) {
                    ServerSettingsSidebarNav(selection: $activeSection)
                        .frame(width: Self.sidebarWidth)
                        .padding(.leading, columnGutter)

                    contentPane
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tabWidth = $0 }

                ServerSettingsActionBar(
                    hasUnsavedChanges: hasUnsavedChanges,
                    requiresRestart: requiresRestart,
                    saving: saving,
                    onSave: { Task { await save() } },
                    onReset: resetToDefaults
                )
            }

            if let message = successMessage {
                ThemedToastView(message, type: .success)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .padding(.bottom, theme.space.s64)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.surface.canvas)
        .onAppear {
            // Defer a beat so the section scroll runs after first layout.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                applySectionRequest()
            }
            guard !hasLoaded else { return }
            hasLoaded = true
            draft = server.configuration
            let chatConfig = ChatConfigurationStore.load()
            let fallback = chatConfig.contextLength
            draftMetadataFallbackTokens = fallback
            savedMetadataFallbackTokens = fallback
            draftContextLengthCap = chatConfig.contextLengthCap
            savedContextLengthCap = chatConfig.contextLengthCap
        }
        .onChange(of: managementState.serverSectionRequest) { _, _ in
            applySectionRequest()
        }
        .onChange(of: server.configuration) { previous, newValue in
            // Another writer (menu bar, `orbita serve`, an import) saved the
            // settings: follow it unless this form holds unsaved edits.
            if draft.matchesServerSettings(of: previous) { draft = newValue }
        }
    }

    // MARK: - Content pane

    private var contentPane: some View {
        sectionScroll
    }

    private var controlLandingTarget: String? {
        pendingLandingAnchor.flatMap { renderedLandingAnchors.contains($0) ? $0 : nil }
    }

    private var sectionScroll: some View {
        ScrollViewReader { proxy in
            ScrollView {
                SettingsPageContent {
                    settingsSections
                }
                .frame(maxWidth: sectionsColumnWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Gives `scrollTo(_:anchor: .top)` a breathing-room buffer so
            // anchored sections don't kiss the top edge of the scroll.
            .safeAreaInset(edge: .top, spacing: 0) {
                Color.clear.frame(height: 12)
            }
            .onPreferenceChange(SettingsLandingAnchorsKey.self) { anchors in
                renderedLandingAnchors = anchors
            }
            .onChange(of: activeSection) { _, new in
                withAnimation(theme.motion.slow) {
                    if let controlLandingTarget {
                        proxy.scrollTo(controlLandingTarget, anchor: .center)
                    } else {
                        proxy.scrollTo(new, anchor: .top)
                    }
                }
            }
            .task(id: controlLandingTarget) {
                guard let target = controlLandingTarget else { return }
                // A search may create this pane before its controls lay out.
                // Cancellation prevents an earlier result stealing the scroll.
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                withAnimation(theme.motion.slow) {
                    proxy.scrollTo(target, anchor: .center)
                }
            }
        }
    }

    @ViewBuilder
    private var settingsSections: some View {
        ConnectionSection(draft: $draft)
            .id(ServerSettingsSection.connection)
            .settingsSearchHighlight(landedSection == .connection)
        GlobalProxySection(draft: $draft)
            .id(ServerSettingsSection.globalProxy)
            .settingsSearchHighlight(landedSection == .globalProxy)
        AuthenticationSection()
            .id(ServerSettingsSection.authentication)
            .settingsSearchHighlight(landedSection == .authentication)
        ContextWindowSection(
            metadataFallbackTokens: $draftMetadataFallbackTokens,
            contextLengthCap: $draftContextLengthCap
        )
        .id(ServerSettingsSection.context)
        .settingsSearchHighlight(landedSection == .context)
        AdvancedHTTPSection(draft: $draft)
            .id(ServerSettingsSection.requestLimits)
            .settingsSearchHighlight(landedSection == .requestLimits)
    }

    // MARK: - Actions

    private func resetToDefaults() {
        draft.copyServerSettings(from: .default)
        draftMetadataFallbackTokens = ChatConfiguration.default.contextLength
        draftContextLengthCap = ChatConfiguration.default.contextLengthCap
    }

    private func save() async {
        saving = true
        defer { saving = false }

        if draftMetadataFallbackTokens != savedMetadataFallbackTokens
            || draftContextLengthCap != savedContextLengthCap
        {
            var chat = ChatConfigurationStore.load()
            chat.contextLength = draftMetadataFallbackTokens
            chat.contextLengthCap = draftContextLengthCap
            ChatConfigurationStore.save(chat)
            savedMetadataFallbackTokens = draftMetadataFallbackTokens
            savedContextLengthCap = draftContextLengthCap
        }

        var updated = server.configuration
        updated.copyServerSettings(from: draft)
        await server.applyConfiguration(updated)
        draft = server.configuration
        showSuccess(L("Settings saved successfully"))
    }

    private func showSuccess(_ message: String) {
        withAnimation(theme.motion.springAnimation) {
            successMessage = message
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            withAnimation(theme.motion.quick) {
                successMessage = nil
            }
        }
    }
}

extension ServerConfiguration {
    /// The fields this panel edits; the rest of `server.json` (appearance,
    /// login item, theme) belongs to other panes and is never reset here.
    fileprivate mutating func copyServerSettings(from other: ServerConfiguration) {
        port = other.port
        exposeToNetwork = other.exposeToNetwork
        allowedOrigins = other.allowedOrigins
        globalProxyURL = other.globalProxyURL
        maxRequestBodyBytes = other.maxRequestBodyBytes
    }

    fileprivate func matchesServerSettings(of other: ServerConfiguration) -> Bool {
        port == other.port
            && exposeToNetwork == other.exposeToNetwork
            && allowedOrigins == other.allowedOrigins
            && globalProxyURL == other.globalProxyURL
            && maxRequestBodyBytes == other.maxRequestBodyBytes
    }
}
