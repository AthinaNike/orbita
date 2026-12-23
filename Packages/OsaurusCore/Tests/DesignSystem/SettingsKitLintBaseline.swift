//
//  SettingsKitLintBaseline.swift
//  osaurusTests
//
//  Ratchet for `SettingsKitLintTests`. Every count is zero: Management views
//  use the kit. `allowlist` exempts specific files from specific rules for
//  surfaces that are not settings rows (chat-shared views, the sidebar,
//  tables, artwork). It must only shrink; do not add a file to silence a
//  new violation.
//

enum SettingsKitLintBaseline {
    static let allowlist: [String: Set<String>] = [
        // Chat-shared components (chat header, code blocks, markdown, global dialogs).
        "Views/Common/AnimatedProgressComponents.swift": ["rawTextFont"],
        "Views/Common/InspectorSubTabBar.swift": ["capsuleFill", "adHocButton"],
        "Views/Common/SharedHeaderComponents.swift": ["capsuleFill", "uppercaseTitle", "rawTextFont", "adHocButton", "fakePopUp", "familyThemeWrapper", "inspectionSpacing"],
        "Views/Common/ThemedAlertDialog.swift": ["rawTextFont", "inspectionSpacing"],

        // Rendered in the chat window or its inspector; they follow the chat design.
        "Views/Model/ChatModelPickerCard.swift": ["rawTextInput"],  // chat model picker card
        "Views/Model/ModelPickerView.swift": ["handChrome", "capsuleFill", "uppercaseTitle", "rawTextFont", "adHocButton", "familyThemeWrapper", "inspectionSpacing"],  // chat model picker popover
        "Views/Workflow/Architect/WorkflowNodeEditor.swift": ["rawTextFont", "fakePopUp"],  // chat inspector editor
        // Floating overlays and HUDs.
        "Views/Voice/TranscriptionOverlayView.swift": ["capsuleFill", "familyThemeWrapper", "inspectionSpacing"],  // floating HUD
        "Views/Voice/VoiceInputOverlay.swift": ["familyThemeWrapper", "inspectionSpacing"],  // floating HUD
        "Views/Voice/VoiceComponents.swift": ["handChrome", "capsuleFill", "familyThemeWrapper", "inspectionSpacing"],  // waveform and HUD visuals

        // The sidebar follows the macOS source-list look.
        "Views/Management/SharedSidebarComponents.swift": ["rawTextInput", "handChrome", "capsuleFill", "rawTextFont", "adHocButton", "familyThemeWrapper", "inspectionSpacing"],  // sidebar (macOS source list)
        "Views/Management/SidebarNavigation.swift": ["rawTextInput", "handChrome", "capsuleFill", "uppercaseTitle"],  // sidebar (macOS source list)
        "Views/Settings/ServerSettings/ServerSettingsSidebarNav.swift": ["rawTextFont"],  // sidebar
        "Views/Workflow/Library/WorkflowsPaneView.swift": ["borderlessMenu"],  // sidebar list (hover ⋯ on source-list rows)

        // Tables and data grids: dense cells, not settings rows.
        "Views/Agent/CapabilitiesTableRepresentable.swift": ["capsuleFill", "adHocButton", "familyThemeWrapper", "inspectionSpacing"],  // NSTableView cells
        "Views/Agent/Database/DatabaseSavedViewsView.swift": ["rawTextFont"],  // data grid source list
        "Views/Agent/Database/DatabaseTablesView.swift": ["uppercaseTitle", "rawTextFont"],  // data grid
        "Views/Insights/InsightsDetailPane.swift": ["capsuleFill", "rawTextFont", "adHocButton"],  // log inspector
        "Views/Insights/InsightsView.swift": ["handChrome", "capsuleFill", "uppercaseTitle", "rawTextFont", "adHocButton"],  // log table
        "Views/Settings/ChannelsOverviewTable.swift": ["uppercaseTitle", "rawTextFont"],  // table header and cells

        // Illustrations, rendered artwork, and theme previews.
        "Views/Agent/AgentAvatarView.swift": ["rawTextFont"],  // avatar glyph
        "Views/Agent/Templates/AgentTemplatesIntroCard.swift": ["handChrome", "capsuleFill", "rawTextFont"],  // illustration
        "Views/Sandbox/ProvisioningJourneyView.swift": ["rawTextFont"],  // animated journey

        // Shared components the kit builds on.
        "Views/Common/InlineBanner.swift": ["rawTextFont"],  // shared component
        "Views/Common/SimpleComponents.swift": ["handChrome", "capsuleFill", "adHocButton"],  // shared component

        // Composite controls with no kit equivalent.
        "Views/Event/EventFormComponents.swift": ["rawTextInput", "adHocButton"],  // composite time and day entry controls

        // Documented exceptions to the design-token rules.
        "Views/Common/CategoryPalettes.swift": ["namedColor"],  // brand, category, mascot, model-family and chart-series palettes
        // ORBITA's own HUD look (dark HUD, cyan #4FD8FF, amber #FFB547): a fixed-look
        // branded surface like onboarding, drawn the same on every theme.
        "Views/Home/OrbitaHomeHUD.swift": ["rawTextInput", "uppercaseTitle", "rawTextFont", "rawPadding", "rawFixedWidth", "rawSystemFont", "namedColor", "rawLineWidth"],
        // The Plancia instruments the HUD is built from: dials, orbit and rail icons drawn to scale.
        "Views/Plancia/PlanciaChatPanel.swift": ["rawTextFont", "rawPadding", "rawFixedWidth", "rawSystemFont", "rawLineWidth"],
        "Views/Plancia/PlanciaKit.swift": ["uppercaseTitle", "rawTextFont", "rawSystemFont", "namedColor", "rawLineWidth"],
        "Views/Plancia/PlanciaOrbit.swift": ["rawTextFont", "rawPadding", "rawFixedWidth", "rawSystemFont", "rawLineWidth", "handAnimation", "handShadow"],
        "Views/Plancia/PlanciaPages.swift": ["rawTextFont", "rawPadding", "rawSystemFont", "rawLineWidth"],
        "Views/Plancia/PlanciaRail.swift": ["rawTextFont", "rawPadding", "rawRadius", "rawFixedWidth", "rawSystemFont", "rawLineWidth", "literalRadius"],
        "Views/Plancia/PlanciaThemePicker.swift": ["rawRadius", "rawLineWidth", "literalRadius"],
        "Views/Plugin/OrbitaAccessRequestFrame.swift": ["uppercaseTitle", "rawTextFont", "rawPadding", "rawRadius", "rawSystemFont", "namedColor", "rawLineWidth", "handAnimation", "literalRadius"],
        "Views/Project/ProjectOrbitaSections.swift": ["rawTextFont", "rawPadding", "rawRadius", "rawSystemFont", "rawLineWidth", "literalRadius"],
        "Views/Onboarding/DesignSystem/OrbitaVisuals.swift": ["namedColor", "rawLineWidth"],
        "Views/Onboarding/DesignSystem/OnboardingDesign.swift": ["namedColor", "rawSystemFont"],  // onboarding brand constants (dino green, comic bubble, glass highlights) and display type ramp
        "Views/DesignSystem/SettingsSearchHighlight.swift": ["themeOpacityTone", "handShadow"],  // animated focus glow on the search landing target
    ]

    static let counts: [String: [String: Int]] = [
        "handChrome": [
            "Views/Event/EventFormComponents.swift": 1,
            "Views/Voice/TranscriptionOverlayView.swift": 2,
        ],
        "rawDatePicker": [
            "Views/Event/EventFormComponents.swift": 1,
        ],
        "rawFixedWidth": [
            "PrivacyFilter/Views/PrivacyCustomRuleEditor.swift": 2,
            "PrivacyFilter/Views/PrivacyPresetRulesSection.swift": 3,
            "PrivacyFilter/Views/RedactionReviewSheet.swift": 2,
            "Views/Agent/AgentsView.swift": 7,
            "Views/Agent/BuiltInAgentAvatarPicker.swift": 1,
            "Views/Agent/Database/DatabaseSavedViewsView.swift": 1,
            "Views/Agent/Database/DatabaseSharedUI.swift": 1,
            "Views/Agent/Database/DatabaseTablesView.swift": 2,
            "Views/Agent/NextRunPanelView.swift": 1,
            "Views/Agent/Setup/AgentSetupWizardView.swift": 2,
            "Views/Agent/Templates/AgentTemplateSheets.swift": 2,
            "Views/Agent/Templates/AgentTemplatesIntroCard.swift": 4,
            "Views/Common/AnimatedProgressComponents.swift": 1,
            "Views/Common/InlineBanner.swift": 1,
            "Views/Common/InspectorSubTabBar.swift": 1,
            "Views/Common/PickerCardStyle.swift": 1,
            "Views/Common/SimpleComponents.swift": 1,
            "Views/Common/ThemedAlertDialog.swift": 1,
            "Views/Event/AutomationHistoryView.swift": 1,
            "Views/Event/ChannelRoutingSection.swift": 8,
            "Views/Event/EventDetailView.swift": 5,
            "Views/Event/EventEditorSheet.swift": 1,
            "Views/Event/EventFormComponents.swift": 7,
            "Views/Identity/AgentKeyManagement.swift": 2,
            "Views/Identity/IdentityView.swift": 2,
            "Views/Identity/MasterMnemonicCard.swift": 1,
            "Views/Identity/RecoverFromMnemonicSheet.swift": 1,
            "Views/Insights/InsightsDetailPane.swift": 4,
            "Views/Insights/InsightsView.swift": 10,
            "Views/Knowledge/KnowledgeView.swift": 3,
            "Views/Management/SharedSidebarComponents.swift": 1,
            "Views/Management/SidebarNavigation.swift": 5,
            "Views/Memory/MemoryComponents.swift": 5,
            "Views/Memory/MemoryDiagnosticsViews.swift": 3,
            "Views/Memory/MemoryManagementConsoleView.swift": 6,
            "Views/Memory/MemoryView.swift": 1,
            "Views/Model/ModelPickerView.swift": 4,
            "Views/Plugin/ClaudeMarketplaceDetailView.swift": 3,
            "Views/Plugin/ClaudePluginDetailView.swift": 3,
            "Views/Plugin/GitHubImportSheet.swift": 14,
            "Views/Plugin/GitHubTokenViews.swift": 2,
            "Views/Plugin/MCPElicitationView.swift": 2,
            "Views/Plugin/PluginsView.swift": 1,
            "Views/Plugin/ToolPermissionView.swift": 1,
            "Views/Provider/ProviderCredentialPromptSheet.swift": 3,
            "Views/Sandbox/ProvisioningJourneyView.swift": 2,
            "Views/Sandbox/SandboxView.swift": 5,
            "Views/Settings/AgentChannelAuditRows.swift": 2,
            "Views/Settings/AgentChannelConnectionCenterView.swift": 1,
            "Views/Settings/AgentChannelCustomConnectionSheet.swift": 1,
            "Views/Settings/AgentChannelDestinationViews.swift": 5,
            "Views/Settings/AgentChannelSettingsComponents.swift": 3,
            "Views/Settings/AgentChannelTransportHealthView.swift": 2,
            "Views/Settings/ChannelsOverviewTable.swift": 3,
            "Views/Settings/ClaudeCodeSetupStep.swift": 2,
            "Views/Settings/ComputerUseSettingsView.swift": 1,
            "Views/Settings/ConfigurationView.swift": 2,
            "Views/Settings/N8nSettingsView.swift": 1,
            "Views/Settings/OrchestratorSupportSections.swift": 1,
            "Views/Settings/ProviderDiagnosticsRowsView.swift": 2,
            "Views/Settings/ProvidersView.swift": 7,
            "Views/Settings/RemoteProviderEditSheet.swift": 8,
            "Views/Settings/RemoteProviderReorderSheet.swift": 1,
            "Views/Settings/RemoteProvidersView.swift": 1,
            "Views/Settings/SearchView.swift": 3,
            "Views/Settings/ServerSettings/GlobalProxySection.swift": 1,
            "Views/Settings/ServerSettings/ServerSettingsActionBar.swift": 1,
            "Views/Settings/ServerSettings/ServerSettingsHelpers.swift": 1,
            "Views/Settings/ServerSettings/ServerSettingsSidebarNav.swift": 1,
            "Views/Settings/ServerView.swift": 2,
            "Views/Settings/StorageSettingsView.swift": 2,
            "Views/Skill/SkillEditorSheet.swift": 2,
            "Views/Template/SetupWizardParts.swift": 2,
            "Views/Template/TemplateImportReviewView.swift": 2,
            "Views/Template/TemplateVersionHistorySheet.swift": 2,
            "Views/Tool/ToolAdvancedDiagnosticsSection.swift": 1,
            "Views/Tool/ToolCatalogRows.swift": 2,
            "Views/Tool/ToolPermissionBanner.swift": 1,
            "Views/Voice/TTSModeSettingsTab.swift": 1,
            "Views/Voice/TranscriptionOverlayView.swift": 4,
            "Views/Voice/TranscriptionSettingsTab.swift": 1,
            "Views/Voice/VADModeSettingsTab.swift": 3,
            "Views/Voice/VoiceComponents.swift": 16,
            "Views/Voice/VoiceInputOverlay.swift": 4,
            "Views/Voice/VoiceSetupTab.swift": 7,
            "Views/Workflow/Architect/ArchitectSidebarPanel.swift": 1,
            "Views/Workflow/Architect/WorkflowRequirementsPanel.swift": 1,
            "Views/Workflow/Library/WorkflowBundleSetupView.swift": 1,
            "Views/Workflow/Library/WorkflowCards.swift": 1,
            "Views/Workflow/Library/WorkflowSetupWizardView.swift": 1,
            "Views/Workflow/Library/WorkflowsPaneView.swift": 1,
            "Views/Workflow/WorkflowMediaGallery.swift": 1,
            "Views/Workflow/WorkflowRunFilesView.swift": 1,
        ],
    ]
    // END COUNTS
}
