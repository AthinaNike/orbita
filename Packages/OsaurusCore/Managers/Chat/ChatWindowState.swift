//
//  ChatWindowState.swift
//  osaurus
//
//  Per-window state container that isolates each ChatView window from shared singletons.
//  Pre-computes values needed for view rendering so view body is read-only.
//

import AppKit
import Combine
import Foundation
import OsaurusRepository
import SwiftUI

/// The display identity (name + avatar) of the agent that owns the chat
/// thread, rendered the same by message bubbles, the empty state and the
/// toolbar pill.
public struct ChatThreadIdentity: Equatable, Sendable {
    public let name: String
    /// Mascot avatar id (e.g. "green") or nil for the name-initial monogram.
    public let mascotId: String?
    /// Absolute path to a user-supplied avatar image.
    public let customAvatarPath: String?
}

/// One browser-style tab in a chat window. Identity is the tab's own id —
/// the session it holds is replaceable (in-tab chat switches swap it, just
/// like the window's single session used to be swapped).
struct ChatTab: Identifiable, Equatable {
    let id: UUID
    var session: ChatSession
    /// What the tab shows. Workflow tabs keep a blank session only for
    /// their agent scope; they are never hibernated or saved to History.
    var kind: ChatTabKind = .chat
    /// LRU stamp: when this tab last became the active tab. Drives which
    /// idle tabs get hibernated when the window holds too many.
    var lastActivatedAt: Date = Date()
    /// A hibernated tab keeps only a metadata-level session (title, agent,
    /// ids; no turns, no warm-up) so the chip still renders; the transcript
    /// reloads from disk when the tab is selected again.
    var isHibernated: Bool = false

    static func == (lhs: ChatTab, rhs: ChatTab) -> Bool {
        lhs.id == rhs.id && lhs.session === rhs.session && lhs.kind == rhs.kind
    }

    var workflowID: UUID? {
        if case .workflowRun(let id, _) = kind { return id }
        return nil
    }
}

enum ChatTabKind: Equatable, Codable {
    case chat
    /// A workflow's input form, one of its runs, and the result.
    case workflowRun(workflowID: UUID, runID: UUID?)
}

/// Which agent a tab belongs to. The tab strip is scoped to the window's
/// active agent: only tabs in the same scope are visible, and the sidebar's
/// agent rows switch between scopes.
enum ChatTabScope: Hashable {
    case local(UUID)

    @MainActor
    static func of(_ session: ChatSession) -> ChatTabScope {
        .local(session.agentId ?? Agent.defaultId)
    }
}

/// The panes of the chat window's right-hand inspector, all about the tab
/// on screen.
enum ChatInspectorPane: Hashable {
    /// This chat's file history: timeline, per-file net state, revert.
    case fileChanges
    /// The workflows this chat's agent can run, and the starters. In The
    /// Architect's chats: every workflow on this Mac, to pick one to edit.
    case workflows
    /// The Architect's draft for this chat. Only the Architect's chats
    /// have it, in place of File Changes.
    case draft

    /// `self`, or the lens that stands in for it in a chat that lacks it.
    func resolved(isArchitect: Bool) -> ChatInspectorPane {
        switch self {
        case .fileChanges where isArchitect: return .draft
        case .draft where !isArchitect: return .workflows
        default: return self
        }
    }
}

/// Per-window state container for ChatView - each window creates its own instance
@MainActor
final class ChatWindowState: ObservableObject {
    // MARK: - Identity & Session

    let windowId: UUID
    /// The session this window currently displays. Replaceable: switching
    /// chats while a run is in flight detaches the running session into the
    /// `BackgroundTaskManager` registry (execution continues) and installs a
    /// different `ChatSession` here. `@Published` so the window root view can
    /// rebuild `ChatView` around the new instance. Always mirrors the active
    /// tab's session — the didSet keeps the tab entry in sync when in-tab
    /// navigation replaces the instance.
    @Published private(set) var session: ChatSession {
        didSet { syncActiveTabSession() }
    }
    let foundationModelAvailable: Bool

    // MARK: - Tabs

    /// Browser-style tabs, each holding its own live `ChatSession`. Inactive
    /// tabs keep their sessions alive in memory (streams keep running); only
    /// closing a tab tears its session down or hands it to the background
    /// registry.
    @Published private(set) var tabs: [ChatTab] = [] {
        didSet { onTabLayoutChanged?() }
    }
    @Published private(set) var activeTabId: UUID = UUID() {
        didSet { onTabLayoutChanged?() }
    }

    /// Fired whenever the set of tabs or the active tab changes (and on
    /// session refreshes, which is when a blank tab gets its first saved
    /// turn). `ChatWindowManager` uses it to remember the open tabs across
    /// window close and relaunch (`ChatTabLayoutStore`). Not `@Published`:
    /// purely imperative, no view re-renders.
    var onTabLayoutChanged: (() -> Void)?

    /// The agent whose tabs the strip currently shows. Follows the active
    /// tab (`adoptTabSession`).
    var activeScope: ChatTabScope { .local(agentId) }

    /// The tabs visible in the strip: those belonging to the active agent,
    /// in global order. The active tab is always included so the strip can
    /// never show a selection it doesn't contain.
    var scopedTabs: [ChatTab] {
        let scope = activeScope
        return tabs.filter { $0.id == activeTabId || ChatTabScope.of($0.session) == scope }
    }

    /// Tabs in `scope` (any agent), in global order.
    func tabs(in scope: ChatTabScope) -> [ChatTab] {
        tabs.filter { ChatTabScope.of($0.session) == scope }
    }

    // MARK: - View State

    /// Session sidebar starts open so a fresh window surfaces chat history
    /// immediately; the toolbar toggle still collapses it per window.
    @Published var showSidebar: Bool = true

    /// True while the sidebar is stepping aside for the open inspector
    /// because the window is too narrow for both (`ChatView` sets it from
    /// its geometry). Separate from `showSidebar` so the user's choice
    /// survives and the sidebar returns when the inspector closes.
    @Published var isSidebarAutoHidden: Bool = false

    /// Width of the right rail actually on screen (the chat inspector or
    /// Project Settings), 0 while closed. `ChatView` sets it from its
    /// geometry, so it already reflects the narrow-window squeeze and a
    /// live resize drag. The tab strip reads it to stop the tabs at the
    /// chat column's trailing edge instead of running under the rail.
    @Published var inspectorColumnWidth: CGFloat = 0

    /// Width of the left rail actually on screen (the Agents | Projects
    /// sidebar), 0 while hidden or stepping aside for the inspector.
    /// `ChatView` sets it from its geometry, LIVE during a resize drag
    /// (the persisted `chatSidebarWidth` default only updates on release),
    /// so the tab strip tracks the rail's edge without lagging it. Mirror
    /// of `inspectorColumnWidth`.
    @Published var sidebarColumnWidth: CGFloat = 0 {
        didSet { if sidebarColumnWidth > 0 { lastDockedSidebarColumnWidth = sidebarColumnWidth } }
    }
    /// The rail's width the last time it was docked, so a toggle can publish
    /// the width it is animating to in its own transaction.
    private var lastDockedSidebarColumnWidth: CGFloat = 0

    /// Width class of the window's content area (`ChatView` sets it from
    /// its geometry through `updateShellBreakpoint`). Compact windows turn
    /// the sidebar into a drawer and the context panel into an overlay.
    @Published private(set) var shellBreakpoint: ChatShellBreakpoint = .regular

    /// Whether the sidebar drawer is open over the content of a compact
    /// window. Separate from `showSidebar` so narrowing the window never
    /// rewrites the docked choice, and so the drawer always starts closed.
    @Published var isCompactSidebarPresented: Bool = false

    /// Chats ticked for a batch action in this window. Not persisted, and
    /// kept across navigation; a batch action, Done or Escape clears it.
    @Published var chatSelection = ChatSelection()

    /// The Chat destination's content column: the conversation, or All
    /// chats. Any navigation to a chat returns to the conversation.
    @Published var chatPage: ChatContentPage = .conversation

    func showAllChats(_ request: AllChatsRequest = AllChatsRequest()) {
        if mainSurface != .chat { showMainSurface(.chat) }
        chatPage = .allChats(request)
        isCompactSidebarPresented = false
    }

    func showConversation() {
        if chatPage != .conversation { chatPage = .conversation }
    }

    /// Record the window's breakpoint. Crossing into or out of compact
    /// closes the overlays: a drawer or context overlay left open from a
    /// wide layout would otherwise cover the conversation the moment the
    /// window narrows. The docked sidebar choice is untouched, and a
    /// docked context panel comes back when the window widens again.
    func updateShellBreakpoint(_ breakpoint: ChatShellBreakpoint) {
        guard breakpoint != shellBreakpoint else { return }
        let crossesCompact = (breakpoint == .compact) != (shellBreakpoint == .compact)
        shellBreakpoint = breakpoint
        guard crossesCompact else { return }
        isCompactSidebarPresented = false
        isWorkflowsDrawerPresented = false
        isSpacesDrawerPresented = false
        if breakpoint == .compact {
            contextPanelWantedBeforeCompact = inspectorPane != nil
            inspectorPane = nil
            settingsSidebarCollapsedBeforeCompact = isSettingsSidebarCollapsed
            isSettingsSidebarCollapsed = true
        } else {
            if contextPanelWantedBeforeCompact { inspectorPane = lastInspectorPane }
            if let before = settingsSidebarCollapsedBeforeCompact {
                isSettingsSidebarCollapsed = before
                settingsSidebarCollapsedBeforeCompact = nil
            }
        }
    }

    /// The Settings destination's sidebar shows icons only. A compact
    /// window collapses it; widening again restores the person's choice.
    @Published var isSettingsSidebarCollapsed = false
    private var settingsSidebarCollapsedBeforeCompact: Bool?

    /// The Workflows destination's own sidebar, docked in regular and wide
    /// windows. Separate from the chat sidebar's choice.
    @Published var showWorkflowsSidebar = true
    /// The Workflows sidebar drawer over a compact window's content.
    @Published var isWorkflowsDrawerPresented = false

    /// The Spaces destination's sidebar, docked in regular and wide windows.
    /// Starts closed while the person has no Spaces: it would list only Home.
    @Published var showSpacesSidebar = !SpaceBoardStore.shared.spaces.isEmpty
    /// The Spaces sidebar drawer over a compact window's content.
    @Published var isSpacesDrawerPresented = false
    /// The board Spaces shows: Home, or one of the person's Spaces.
    @Published var spacesSelection: SpaceBoard = .home
    /// A Space whose title takes the cursor (New Space, Rename).
    @Published var spaceRenameRequest: UUID?
    /// A Space whose icon picker opens (Change Icon in its menu).
    @Published var spaceIconRequest: UUID?

    /// Whether the docked context panel was wanted when the window
    /// narrowed into compact, so widening brings it back.
    private var contextPanelWantedBeforeCompact = false

    /// Esc while a compact overlay is open: closes the drawer first, then
    /// the context overlay. Returns whether anything closed, so the key
    /// handler only swallows Esc when it did something.
    @discardableResult
    func dismissShellOverlay() -> Bool {
        guard shellBreakpoint == .compact else { return false }
        if isCompactSidebarPresented {
            isCompactSidebarPresented = false
            return true
        }
        if isWorkflowsDrawerPresented {
            isWorkflowsDrawerPresented = false
            return true
        }
        if isSpacesDrawerPresented {
            isSpacesDrawerPresented = false
            return true
        }
        if inspectorPane != nil {
            inspectorPane = nil
            return true
        }
        return false
    }

    /// Whether the sidebar is on screen. The toolbar toggle and the tab
    /// strip inset read this, not `showSidebar`, so the chrome never claims
    /// a sidebar that the inspector has pushed aside.
    var isSidebarVisible: Bool {
        if shellBreakpoint == .compact { return isCompactSidebarPresented }
        return showSidebar && !isSidebarAutoHidden
    }

    /// Toolbar button / ⌃⌘S. When the sidebar is stepping aside for the
    /// inspector, the user asking for it wins: the inspector closes and the
    /// sidebar (still "shown") comes back — a plain flip would hide nothing
    /// visible and leave the button looking broken. In a compact window it
    /// opens or closes the drawer, which replaces any open context overlay.
    func toggleSidebar() {
        if mainSurface == .workflows {
            if shellBreakpoint == .compact { isWorkflowsDrawerPresented.toggle() } else { showWorkflowsSidebar.toggle() }
            return
        }
        if mainSurface == .home {
            if shellBreakpoint == .compact { isSpacesDrawerPresented.toggle() } else { showSpacesSidebar.toggle() }
            return
        }
        if shellBreakpoint == .compact {
            isCompactSidebarPresented.toggle()
            if isCompactSidebarPresented { inspectorPane = nil }
            return
        }
        if showSidebar && isSidebarAutoHidden {
            inspectorPane = nil
            return
        }
        showSidebar.toggle()
        // ChatView republishes the laid-out width afterwards; setting it here
        // moves the tab strip in the same animation as the rail instead of
        // one render pass later.
        if !isSidebarAutoHidden, mainSurface == .chat {
            if !showSidebar {
                sidebarColumnWidth = 0
            } else if lastDockedSidebarColumnWidth > 0 {
                sidebarColumnWidth = lastDockedSidebarColumnWidth
            }
        }
    }

    /// Drives the "a local model is already running in another window" alert
    /// raised when the user tries to start a second local generation. Only one
    /// local generation can run at a time across windows; the alert is
    /// dismissed by its OK button in `ChatView`.
    @Published var showLocalModelBusyAlert: Bool = false

    /// Imperative hook set by `ChatView` while the inline message editor
    /// is active (and cleared on save/cancel). The window-level Esc
    /// monitor invokes it so Esc cancels the edit even when the editor's
    /// text view has lost keyboard focus (e.g. the user clicked the
    /// thread background mid-edit) — without it Esc would fall through
    /// to closing the whole window. Not `@Published`: purely imperative,
    /// no view re-renders.
    var cancelInlineEdit: (() -> Void)?

    /// Cancels a title rename before the window-level Escape shortcut closes chat.
    var cancelHistoryRename: (() -> Void)?

    /// Float-on-top state, driven by the toolbar overflow menu's Pin Window
    /// item (was local state inside the old PinButton).
    @Published var isWindowPinned: Bool = false

    /// Drives the in-conversation find bar (Cmd+F). Set by Edit ▸ Find
    /// (`showFindBar`, which cannot touch `ChatView`'s `@State`) and cleared
    /// by the bar's close button or the Esc dismissal chain.
    @Published var isFindBarVisible: Bool = false

    /// Main navigation is independent of the live chat/session lifecycle.
    /// `newAgent` is the New Agent creator: no rail entry, reached from New
    /// Agent buttons, with the way back in the title bar.
    enum MainSurface: String { case home, chat, workflows, insights, newAgent, settings }
    @Published var mainSurface: MainSurface = .chat {
        willSet {
            recordSurfaceReturn(to: newValue)
            if mainSurface == .home, newValue != .home { HomeLastVisitStore.record() }
        }
    }
    /// Home, Insights, Help, New Agent and Settings are full-window pages
    /// over the window's chat: Cmd+F and Esc belong to the page, not that chat.
    var showsPageSurface: Bool {
        mainSurface == .home || mainSurface == .insights || mainSurface == .help || mainSurface == .newAgent
            || mainSurface == .settings
    }
    /// A New Agent chat whose card was opened to fill in by hand.
    @Published var agentCreatorFillingIn = false
    /// The New Agent page on screen is showing its intro (reported by the
    /// page, whose chat is not this window's).
    @Published var newAgentShowsIntro = false
    /// New Agent keeps the chat sidebar while its intro shows, the way New
    /// Workflow keeps the Workflows one, and gives it up for the split.
    var newAgentHasSidebar: Bool { mainSurface == .newAgent && newAgentShowsIntro }

    /// A New Agent chat before anything is said or drafted: its intro
    /// stands alone, without the page header or the agent card, until the
    /// person describes the agent or fills it in.
    var agentCreatorShowsIntro: Bool {
        !agentCreatorFillingIn && !session.isStreaming && !session.turns.contains { $0.role == .user }
            && (AgentDraftStore.shared.draft(forSession: session.sessionId?.uuidString)?.isEmpty ?? true)
    }

    @Published var showsWorkflowLibrary = true
    /// Retain the unsent workflow brief when switching between main destinations.
    /// This is the same chat-session model used by the shared composer, and is
    /// separate from the user's active conversation until they explicitly send.
    lazy var workflowCreationSession: ChatSession = {
        let draft = ChatSession()
        draft.agentId = Agent.architectId
        return draft
    }()

    /// A page pushed over the Workflows window's home.
    enum WorkflowsPage: Equatable, Hashable {
        /// One workflow: its runs, what it does, and who can start it.
        case workflow(UUID)
        /// One run as it happens, or the form for a new one (`runID` nil).
        /// `agentId` is the agent a new run there runs as.
        case run(workflowID: UUID, runID: UUID?, agentId: UUID)
        /// New Workflow: describe a task to the Architect, or add a
        /// ready-made workflow.
        case create
        /// What one workspace this Mac belongs to shares.
        case workspace(String)
        /// Everything workflows did, newest first.
        case activity

        var workflowID: UUID? {
            switch self {
            case .workflow(let id): return id
            case .run(let id, _, _): return id
            case .create, .workspace, .activity: return nil
            }
        }
    }

    /// The tabs the Workflows home had before its sidebar. Kept so old
    /// `osaurus://workflows/<tab>` links and search rows still land.
    enum WorkflowsTab: String, CaseIterable { case all, drafts, published, workspaces }

    /// What the Workflows sidebar marks as on screen.
    enum WorkflowsSidebarSelection: Equatable, Hashable {
        case home
        case workflow(UUID)
        case workspace(String)
        case create
        case activity
    }

    /// From the page on top: a run counts as its workflow.
    static func workflowsSidebarSelection(_ path: [WorkflowsPage]) -> WorkflowsSidebarSelection {
        switch path.last {
        case nil: return .home
        case .workflow(let id)?, .run(let id, _, _)?: return .workflow(id)
        case .workspace(let id)?: return .workspace(id)
        case .create?: return .create
        case .activity?: return .activity
        }
    }

    var workflowsSidebarSelection: WorkflowsSidebarSelection { Self.workflowsSidebarSelection(workflowsPath) }

    /// What the Workflows sidebar, Home and Activity know about automations.
    lazy var workflowsOverview = WorkflowsOverviewModel()

    /// Pages pushed over the home, oldest first; empty shows the home.
    @Published var workflowsPath: [WorkflowsPage] = [] {
        didSet { if workflowsPath.isEmpty { workflowsRootPickedInSidebar = false } }
    }
    /// Whether the sidebar picked the first page on `workflowsPath`. The
    /// sidebar is then that page's way home, so the title bar draws no back.
    @Published private(set) var workflowsRootPickedInSidebar = false
    /// The sidebar section an old link asked to scroll to, once.
    @Published var workflowsSidebarScrollTarget: String?
    /// The run the Workflows home last started, so its row opens to show it.
    @Published var workflowsSpotlightRunID: UUID?
    /// Settings search asked Home to open Customize Home; taken once.
    @Published var homeCustomizeRequested = false
    /// What a workflow's page opens doing, asked for from outside it (the
    /// automate popover, Home); taken once.
    private var workflowsAutomationIntent: WorkflowAutomationIntent?
    private var workflowsActivityRequest: WorkflowActivityRequest?
    /// Home's section a link asked to scroll to, once.
    private(set) var workflowsHomeScrollTarget: String?

    /// Opens `workflowID`'s page doing `intent`.
    func showWorkflowAutomation(workflowID: UUID, intent: WorkflowAutomationIntent) {
        workflowsAutomationIntent = intent
        if workflowsPath.last == .workflow(workflowID) {
            NotificationCenter.default.post(name: .workflowAutomationIntent, object: workflowID)
        } else {
            selectWorkflowsPage(.workflow(workflowID))
        }
    }

    func takeWorkflowsAutomationIntent() -> WorkflowAutomationIntent? {
        defer { workflowsAutomationIntent = nil }
        return workflowsAutomationIntent
    }

    /// Home, scrolled to `section`.
    func showWorkflowsHome(scrolledTo section: String) {
        workflowsHomeScrollTarget = section
        if workflowsPath.isEmpty {
            NotificationCenter.default.post(name: .workflowsHomeScroll, object: nil)
        } else {
            selectWorkflowsPage(nil)
        }
    }

    func takeWorkflowsHomeScrollTarget() -> String? {
        defer { workflowsHomeScrollTarget = nil }
        return workflowsHomeScrollTarget
    }

    /// Set by New Workflow until the Architect composer on screen takes
    /// focus; the composer may appear only after it is set.
    @Published private(set) var newWorkflowComposerWantsFocus = false

    /// True once per New Workflow request.
    func consumeNewWorkflowComposerFocus() -> Bool {
        guard newWorkflowComposerWantsFocus else { return false }
        newWorkflowComposerWantsFocus = false
        return true
    }

    /// Where a Settings search row's `subTab` lands in the Workflows window:
    /// `workflows` or `workflows.<tab>` for the home (an old tab name),
    /// `workflows.workspaces.<id>` for one workspace, `workflows.workflow.<id>`
    /// for one workflow's page, `workflows.activity` for Activity, `new` for
    /// the New Workflow page.
    enum WorkflowsDestination: Equatable {
        case home(WorkflowsTab?)
        case workspace(String)
        case workflow(UUID)
        case newWorkflow
        case activity

        init?(subTab: String) {
            if subTab == "new" {
                self = .newWorkflow
                return
            }
            let parts = subTab.split(separator: ".", maxSplits: 2).map(String.init)
            guard parts.first == "workflows" else { return nil }
            guard parts.count >= 2 else {
                self = .home(nil)
                return
            }
            if parts[1] == "activity" {
                guard parts.count == 2 else { return nil }
                self = .activity
                return
            }
            if parts[1] == "workflow" {
                guard parts.count == 3, let id = UUID(uuidString: parts[2]) else { return nil }
                self = .workflow(id)
                return
            }
            guard let tab = WorkflowsTab(rawValue: parts[1]) else { return nil }
            if parts.count == 3 {
                guard tab == .workspaces, !parts[2].isEmpty else { return nil }
                self = .workspace(parts[2])
                return
            }
            self = .home(tab)
        }

        /// `osaurus://workflows[/<tab>[/<workspace id>]]`,
        /// `osaurus://workflows/workflow/<id>`, or `osaurus://workflows/activity`.
        init?(url: URL) {
            guard OrbitaIdentity.isAppScheme(url.scheme), url.host == "workflows" else { return nil }
            let path = url.pathComponents.filter { $0 != "/" }
            self.init(subTab: (["workflows"] + path).joined(separator: "."))
        }
    }

    /// Fires before any of what the Workflows window reads from this state
    /// changes: its pages, the run it spotlights, the sidebar section it
    /// scrolls to, and the window's agent. This state publishes on every
    /// chat change; the Workflows window listens to this instead.
    var workflowsRouteWillChange: AnyPublisher<Void, Never> {
        Publishers.Merge4(
            $workflowsPath.removeDuplicates().dropFirst().map { _ in () },
            $workflowsSpotlightRunID.removeDuplicates().dropFirst().map { _ in () },
            $agentId.removeDuplicates().dropFirst().map { _ in () },
            $workflowsSidebarScrollTarget.removeDuplicates().dropFirst().map { _ in () })
            .eraseToAnyPublisher()
    }

    /// The Workflows home, with nothing pushed. An old tab name still
    /// lands: Drafts scrolls the sidebar to its drafts, the others are the
    /// home.
    func showWorkflowsHome(tab: WorkflowsTab? = nil) {
        switch tab {
        case .drafts?:
            workflowsSidebarScrollTarget = WorkflowsSidebarSection.drafts
        case .all?, .published?, nil:
            break
        }
        selectWorkflowsPage(nil)
    }

    /// Replaces the pages on screen instead of pushing onto them, and gets
    /// a compact window's drawer out of the way. `fromSidebar` when the
    /// sidebar picked `page`; anything else opening it leaves a way back
    /// to the home.
    func selectWorkflowsPage(_ page: WorkflowsPage?, fromSidebar: Bool = false) {
        workflowsPath = page.map { [$0] } ?? []
        workflowsRootPickedInSidebar = fromSidebar && page != nil
        isWorkflowsDrawerPresented = false
        showMainSurface(.workflows)
    }

    /// Whether the Workflows sidebar is on screen.
    var isWorkflowsSidebarVisible: Bool {
        shellBreakpoint == .compact ? isWorkflowsDrawerPresented : showWorkflowsSidebar
    }

    /// Whether the Spaces sidebar is on screen.
    var isSpacesSidebarVisible: Bool {
        shellBreakpoint == .compact ? isSpacesDrawerPresented : showSpacesSidebar
    }

    /// What the Spaces sidebar picked, or a link to a Space: shows its
    /// board and gets a compact window's drawer out of the way.
    func selectSpace(_ board: SpaceBoard) {
        spacesSelection = SpacesNavigation.resolve(board, spaces: SpaceBoardStore.shared.spaces)
        isSpacesDrawerPresented = false
        showMainSurface(.home)
    }

    /// New Space: makes an untitled one and opens it to name.
    func createSpace() {
        guard let space = SpaceBoardStore.shared.createSpace() else { return }
        spaceRenameRequest = space.id
        selectSpace(.space(space.id))
    }

    /// Rename: shows the Space with the cursor in its title.
    func renameSpace(_ id: UUID) {
        spaceRenameRequest = id
        selectSpace(.space(id))
    }

    /// Change Icon: shows the Space with its icon picker open.
    func changeSpaceIcon(_ id: UUID) {
        spaceIconRequest = id
        selectSpace(.space(id))
    }

    /// New Workflow (⌘N): its page over the one on screen, so Back returns
    /// there, its composer focused. With no workflows and no drafts the
    /// home already is that page, so nothing is pushed.
    func showNewWorkflow() {
        if WorkflowsView.isFirstRun(installed: .shared, drafts: .shared) {
            workflowsPath = []
        } else if workflowsPath.last != .create {
            workflowsPath.append(.create)
        }
        newWorkflowComposerWantsFocus = true
        showMainSurface(.workflows)
    }

    /// Where a Settings search result for Workflows lands.
    func showWorkflows(_ destination: WorkflowsDestination?) {
        switch destination {
        case .newWorkflow?: showNewWorkflow()
        case .home(let tab)?: showWorkflowsHome(tab: tab)
        case .workspace(let id)?: selectWorkflowsPage(.workspace(id))
        case .workflow(let id)?: selectWorkflowsPage(.workflow(id))
        case .activity?: showWorkflowsActivity()
        case nil: showMainSurface(.workflows)
        }
    }

    /// Activity, filtered as `request` asks. On Activity already, the page
    /// takes the new request in place.
    func showWorkflowsActivity(_ request: WorkflowActivityRequest = .init()) {
        workflowsActivityRequest = request
        if workflowsPath == [.activity], mainSurface == .workflows {
            NotificationCenter.default.post(name: .workflowsActivityRequest, object: nil)
        } else {
            selectWorkflowsPage(.activity)
        }
    }

    /// The filter Activity was opened with, once.
    func takeWorkflowsActivityRequest() -> WorkflowActivityRequest? {
        defer { workflowsActivityRequest = nil }
        return workflowsActivityRequest
    }

    func pushWorkflowsPage(_ page: WorkflowsPage) {
        if workflowsPath.last != page { workflowsPath.append(page) }
        if mainSurface != .workflows || !showsWorkflowLibrary { showMainSurface(.workflows) }
    }

    func popWorkflowsPage() {
        _ = workflowsPath.popLast()
    }

    /// One level back, as the title bar's back button: to the surface a
    /// link came from, else out of the editor to the Workflows page under
    /// it, else the top pushed page. False at the top of the window (Chat,
    /// or the Workflows home), where there is nothing to go back to. On
    /// Settings and Insights, Esc belongs to the page, so never here.
    @discardableResult
    func goBack() -> Bool {
        if mainSurface == .chat, chatPage != .conversation {
            showConversation()
            return true
        }
        if !showsPageSurface, surfaceBack != nil { return returnToPreviousSurface() }
        guard mainSurface == .workflows else { return false }
        if !showsWorkflowLibrary {
            showMainSurface(.workflows)
            return true
        }
        guard !workflowsPath.isEmpty else { return false }
        popWorkflowsPage()
        return true
    }

    /// Once New Workflow has started a draft, back from the draft returns
    /// to what was under New Workflow, not to its emptied composer.
    func leaveNewWorkflowPage() {
        if workflowsPath.last == .create { workflowsPath.removeLast() }
    }

    /// A workflow's run (or its form when `runID` is nil) in the Workflows
    /// window, always with its workflow's page under it so Back reads the
    /// workflow's name.
    func showWorkflowRun(workflowID: UUID, runID: UUID?, agentId: UUID = Agent.defaultId) {
        let page = WorkflowsPage.run(workflowID: workflowID, runID: runID, agentId: agentId)
        workflowsPath = Self.path(
            showing: page, of: workflowID, from: workflowsPath,
            inLibrary: mainSurface == .workflows && showsWorkflowLibrary)
        showMainSurface(.workflows)
    }

    /// Where a run page lands: in place of another run of the same
    /// workflow, on top of its workflow's page or of Activity, else on top
    /// of a fresh copy of its workflow's page. Outside the library the
    /// path starts over.
    static func path(
        showing page: WorkflowsPage, of workflowID: UUID, from path: [WorkflowsPage], inLibrary: Bool
    ) -> [WorkflowsPage] {
        guard inLibrary else { return [.workflow(workflowID), page] }
        switch path.last {
        case .run(let shown, _, _)? where shown == workflowID:
            return path.dropLast() + [page]
        case .workflow(let shown)? where shown == workflowID:
            return path + [page]
        case .activity?:
            return path + [page]
        default:
            return path + [.workflow(workflowID), page]
        }
    }

    func showMainSurface(_ surface: MainSurface) {
        if surface == .workflows {
            if mainSurface != .workflows { FeatureTelemetry.workflowsOpened(page: workflowsPageToken) }
            showsWorkflowLibrary = true
        } else if surface == .settings {
            if mainSurface != .settings {
                // Tab switches while Settings is up are counted by
                // `ManagementView.handleTabChange`.
                let tab = ManagementStateManager.shared.selectedTab
                FeatureTelemetry.settingsOpened(tab: tab)
            }
        } else if surface == .insights {
            if mainSurface != .insights {
                FeatureTelemetry.settingsOpened(tab: .insights)
            }
        } else if surface == .home {
        } else if surface == .chat, activeTab?.workflowID != nil || agentId == Agent.architectId {
            if let recent = tabs.filter({ $0.workflowID == nil && $0.session.agentId != Agent.architectId })
                .max(by: { $0.lastActivatedAt < $1.lastActivatedAt }) {
                selectTab(id: recent.id)
            } else {
                startNewChat(with: Agent.defaultId)
            }
        }
        mainSurface = surface
    }

    /// The canvas grid sits behind Home and making a workflow; reading
    /// pages (a workflow, a run, Activity) sit on the plain canvas.
    var workflowsShowsGrid: Bool {
        guard mainSurface == .workflows else { return false }
        guard showsWorkflowLibrary else { return true }
        switch workflowsPath.last {
        case nil, .create?: return true
        default: return false
        }
    }

    /// Closed `workflows_opened` page token for the page the surface lands on.
    private var workflowsPageToken: String {
        switch workflowsPath.last {
        case nil: return "home"
        case .workflow?: return "workflow"
        case .run?: return "run"
        case .create?: return "new"
        case .workspace?: return "workspace"
        case .activity?: return "activity"
        }
    }

    // MARK: - Back across surfaces

    /// The page a jump to another surface landed on. Workflows compares its
    /// pages too: moving within Workflows hands back to its own back button
    /// until the person is on this page again.
    struct SurfaceLanding: Equatable {
        let surface: MainSurface
        let workflowsPath: [WorkflowsPage]
        let showsWorkflowLibrary: Bool
    }

    /// Where a jump to another surface came from.
    struct SurfaceReturn: Equatable {
        let surface: MainSurface
        let settingsTab: ManagementTab
        let workflowsPath: [WorkflowsPage]
        let showedWorkflowLibrary: Bool
        let tabId: UUID?
        let landed: SurfaceLanding

        @MainActor var title: String {
            switch surface {
            case .home: L("Spaces")
            case .chat: L("Chat")
            case .insights: L("Insights")
            case .help: L("Help")
            case .newAgent: L("New Agent")
            case .settings: settingsTab.label
            case .workflows: showedWorkflowLibrary ? WorkflowsView.backTitle(to: workflowsPath.last) : L("Workflows")
            }
        }
    }

    /// Every surface change but the navigation rail (top level, which
    /// clears this) and going back pushes where it came from, so a link
    /// from a page on one surface always offers the way back.
    @Published private(set) var surfaceReturns: [SurfaceReturn] = []
    private var isReturningToSurface = false
    private static let surfaceReturnLimit = 20

    /// The back of the page on screen when it was pushed inside its surface
    /// (a Settings child or drill-in, an Insights record, a Help thread).
    /// The page hands it up; the title bar draws it ahead of `surfaceBack`.
    @Published var pageBack: SettingsTitleBarBack?

    /// Takes the back the page on screen hands up, ignoring a redraw of
    /// the same one.
    func setPageBack(_ back: SettingsTitleBarBack?) {
        if pageBack != back { pageBack = back }
    }

    /// The way back, while the page the jump landed on is on screen.
    var surfaceBack: SurfaceReturn? {
        guard let last = surfaceReturns.last, last.landed == landing(on: mainSurface) else { return nil }
        return last
    }

    private func landing(on surface: MainSurface) -> SurfaceLanding {
        surface == .workflows
            ? SurfaceLanding(surface: surface, workflowsPath: workflowsPath, showsWorkflowLibrary: showsWorkflowLibrary)
            : SurfaceLanding(surface: surface, workflowsPath: [], showsWorkflowLibrary: true)
    }

    /// Runs from `mainSurface`'s willSet: Workflows' path and library flag
    /// are already those of the page being opened.
    private func recordSurfaceReturn(to newSurface: MainSurface) {
        guard newSurface != mainSurface, !isReturningToSurface else { return }
        let settingsTab = ManagementStateManager.shared.selectedTab
        surfaceReturns.append(
            SurfaceReturn(
                surface: mainSurface,
                settingsTab: ManagementTab.mainWindowCases.contains(settingsTab) ? .defaultTab : settingsTab,
                workflowsPath: workflowsPath,
                showedWorkflowLibrary: showsWorkflowLibrary,
                tabId: activeTabId,
                landed: landing(on: newSurface)
            ))
        if surfaceReturns.count > Self.surfaceReturnLimit { surfaceReturns.removeFirst() }
    }

    /// The navigation rail: a top-level destination, with no way back.
    func showMainSurfaceFromRail(_ surface: MainSurface) {
        surfaceReturns.removeAll()
        isReturningToSurface = true
        defer { isReturningToSurface = false }
        if surface == .workflows, mainSurface == .workflows, showsWorkflowLibrary {
            showWorkflowsHome()
        } else {
            showMainSurface(surface)
        }
    }

    /// Back to the page the jump on screen came from. False when the
    /// page on screen was not opened by one.
    @discardableResult
    func returnToPreviousSurface() -> Bool {
        guard let back = surfaceBack else { return false }
        surfaceReturns.removeLast()
        isReturningToSurface = true
        defer { isReturningToSurface = false }
        switch back.surface {
        case .settings:
            showSettings(tab: back.settingsTab)
        case .home, .insights, .newAgent:
            showMainSurface(back.surface)
        case .workflows:
            workflowsPath = back.workflowsPath
            if !back.showedWorkflowLibrary, let id = back.tabId, tabs.contains(where: { $0.id == id }) {
                selectTab(id: id)
            } else {
                showMainSurface(.workflows)
            }
        case .chat:
            if let id = back.tabId, tabs.contains(where: { $0.id == id }) {
                selectTab(id: id)
            } else {
                showMainSurface(.chat)
            }
        }
        return true
    }

    /// Leaves New Agent once its draft is gone (created or discarded). Its
    /// way back moves to where `navigate` lands, so back never reopens the
    /// emptied creator.
    func leaveNewAgent(_ navigate: () -> Void) {
        guard mainSurface == .newAgent else { return }
        let origin = surfaceBack
        if origin != nil { surfaceReturns.removeLast() }
        isReturningToSurface = true
        navigate()
        isReturningToSurface = false
        guard let origin, mainSurface != .newAgent, origin.surface != mainSurface else { return }
        let landed = landing(on: mainSurface)
        surfaceReturns.append(
            SurfaceReturn(
                surface: origin.surface,
                settingsTab: origin.settingsTab,
                workflowsPath: origin.workflowsPath,
                showedWorkflowLibrary: origin.showedWorkflowLibrary,
                tabId: origin.tabId,
                landed: landed
            ))
    }

    /// Settings, on `tab` when given. The page on screen is app-wide
    /// (`ManagementStateManager.selectedTab`), so every window agrees.
    func showSettings(tab: ManagementTab? = nil) {
        if let tab { ManagementStateManager.shared.selectedTab = tab }
        showMainSurface(.settings)
    }

    func showWorkflowDetail() {
        if showsWorkflowLibrary { showsWorkflowLibrary = false }
        if mainSurface != .workflows { mainSurface = .workflows }
    }

    /// Bumped on every Cmd+F so the find bar re-focuses its text field even
    /// when the bar is already visible (e.g. focus wandered back to the
    /// composer). Monotonic counter; the value itself is meaningless.
    @Published var findBarFocusRequestID: Int = 0

    /// Find Next / Find Previous from the menu: ChatView steps the find
    /// bar's current match by `delta`. `id` makes repeats distinct.
    struct FindStepRequest: Equatable {
        let id: Int
        let delta: Int
    }
    @Published var findStepRequest: FindStepRequest?

    /// Bumped by Focus Message Field; ChatView focuses the composer.
    @Published var composerFocusRequestID: Int = 0
    /// Bumped by Search Chats; the sidebar focuses its search field.
    @Published var navigatorSearchFocusRequestID: Int = 0
    /// Bumped by Find on the Settings page; its sidebar focuses Search Settings.
    @Published var settingsSearchFocusRequestID: Int = 0

    /// Find (⌘F): the conversation's find bar, or Search Settings on the
    /// Settings page. Other full-window pages have nothing to find in.
    func showFindBar() {
        if mainSurface == .settings {
            focusSettingsSearch()
            return
        }
        guard !showsPageSurface else { return }
        isFindBarVisible = true
        // Also when the bar is already open, so Find always returns
        // keyboard focus to the search field.
        findBarFocusRequestID &+= 1
    }

    /// Find Next (+1) / Find Previous (-1). Opens the bar first when it is
    /// closed, the way Find Next does in a document.
    func stepFindMatch(by delta: Int) {
        guard !showsPageSurface else { return }
        guard isFindBarVisible else {
            showFindBar()
            return
        }
        findStepRequest = FindStepRequest(id: (findStepRequest?.id ?? 0) &+ 1, delta: delta)
    }

    func focusComposer() {
        guard !showsPageSurface else { return }
        composerFocusRequestID &+= 1
    }

    /// Search Chats: back to the chat list with the sidebar on screen, then
    /// its search field focused. A sidebar that has to appear first gets
    /// the request once it is in the window.
    func focusNavigatorSearch() {
        var revealed = false
        if mainSurface != .chat {
            showMainSurface(.chat)
            revealed = true
        }
        if !isSidebarVisible {
            toggleSidebar()
            revealed = true
        }
        requestFocus(revealed: revealed) { $0.navigatorSearchFocusRequestID &+= 1 }
    }

    func focusSettingsSearch() {
        let revealed = isSettingsSidebarCollapsed
        if revealed { isSettingsSidebarCollapsed = false }
        requestFocus(revealed: revealed) { $0.settingsSearchFocusRequestID &+= 1 }
    }

    private func requestFocus(revealed: Bool, _ bump: @escaping (ChatWindowState) -> Void) {
        guard revealed else {
            bump(self)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self else { return }
            bump(self)
        }
    }

    /// Stop Generating (⌘.): what the composer's Stop button does, for the
    /// chat on screen. False when nothing is running.
    @discardableResult
    func stopActiveRun() -> Bool {
        guard !showsPageSurface else { return false }
        guard session.isSendActiveForComposer else { return false }
        session.stop()
        return true
    }

    /// Back from the menu, as the title bar's back button: out of a page
    /// pushed inside its surface, else one level back, else out of a page a
    /// link opened.
    func goBackFromMenu() {
        if let pageBack {
            pageBack.destination.action()
            return
        }
        if !goBack() { returnToPreviousSurface() }
    }

    /// ⌘1…⌘8 select that tab of the strip, ⌘9 the last one.
    func selectTab(atScopedIndex index: Int) {
        let scoped = scopedTabs
        guard scoped.indices.contains(index) else { return }
        selectTab(id: scoped[index].id)
    }

    // MARK: - Agent State

    @Published var agentId: UUID
    @Published private(set) var agents: [Agent] = []

    /// The size the chat layout is designed to fit into at minimum. Below
    /// the compact breakpoint the sidebar and context panel become
    /// overlays, so the floor is set by the compact composer and the
    /// empty-state hero rather than by docked columns (`ChatShellLayout`).
    /// Windows on screens that can show this much use it verbatim; see
    /// `minimumContentSize`.
    static let designMinimumContentSize = ChatShellLayout.minimumWindowSize

    /// The effective minimum content size for THIS window: the design
    /// minimum, clamped to what its screen can actually show. The root view
    /// applies it as `.frame(minWidth:minHeight:)`, which the hosting
    /// controller mirrors into the window's `contentMinSize`. Without the
    /// clamp, a screen whose visible area is smaller than the design minimum
    /// (e.g. a 14" MacBook Pro at "Larger Text", 1024x665) gets a window
    /// AppKit cannot shrink to fit, so it hangs off the bottom of the screen
    /// with the composer cut off (#2728). Pushed by `ChatWindowManager` on
    /// creation and whenever the window changes screen.
    @Published private(set) var minimumContentSize: CGSize = ChatWindowState.designMinimumContentSize

    /// Clamp the design minimum to `availableContentSize`, the largest
    /// content area the window's screen can show (visible frame minus the
    /// window's own titlebar/toolbar chrome). An axis at or below zero means
    /// "no screen known" and keeps the design value, so a transient
    /// measurement can't collapse the floor.
    func updateMinimumContentSize(availableContentSize available: CGSize) {
        let design = Self.designMinimumContentSize
        var next = design
        if available.width > 0 { next.width = min(design.width, floor(available.width)) }
        if available.height > 0 { next.height = min(design.height, floor(available.height)) }
        guard next != minimumContentSize else { return }
        minimumContentSize = next
    }

    /// True while the window is in native full screen. AppKit draws the
    /// full-screen toolbar with an opaque system backdrop that clashes with
    /// custom themes, so the NSToolbar is hidden in full screen and the
    /// content renders its own themed header row instead.
    @Published var isFullScreen: Bool = false

    // MARK: - Inspector State

    /// Which pane the right-hand inspector asks for, or nil once the user
    /// closed it. On the chat surface any request means "show File Changes
    /// when this chat has some" (`contextPane`), so it starts requested:
    /// the panel appears with a chat's first file change and stays out of
    /// the way until then. Past chats live in the sidebar, not here.
    @Published var inspectorPane: ChatInspectorPane? = .fileChanges {
        didSet { if let inspectorPane { lastInspectorPane = inspectorPane } }
    }

    /// The pane the inspector reopens on.
    @Published private(set) var lastInspectorPane: ChatInspectorPane = .fileChanges

    var isInspectorOpen: Bool { inspectorPane != nil }

    /// The pane the inspector resolves to for this chat's agent: the
    /// Architect's chats swap File Changes for the draft.
    nonisolated static func effectiveInspectorPane(
        requested: ChatInspectorPane?,
        isArchitect: Bool = false
    ) -> ChatInspectorPane? {
        requested?.resolved(isArchitect: isArchitect)
    }

    var effectiveInspectorPane: ChatInspectorPane? {
        Self.effectiveInspectorPane(requested: inspectorPane, isArchitect: agentId == Agent.architectId)
    }

    /// Closes the inspector when it is open, otherwise reopens it on the
    /// pane it last showed.
    func toggleInspector() {
        if inspectorPane == nil {
            inspectorPane = lastInspectorPane
            closeCompactDrawerForContext()
        } else {
            inspectorPane = nil
        }
    }

    /// Show `pane` (opening the inspector or switching in place). Deep
    /// links such as "N files changed" rows use this; it never closes.
    func showInspector(_ pane: ChatInspectorPane) {
        inspectorPane = pane
        closeCompactDrawerForContext()
    }

    /// Toolbar context button: closes the context panel when it is on
    /// screen, otherwise opens it on File Changes. Works from what is
    /// drawn, not from `inspectorPane`, so a pane the chat surface does
    /// not show (the Architect's draft) never makes a click a no-op.
    func toggleContextPanel() {
        if isContextPanelOpen {
            inspectorPane = nil
            return
        }
        inspectorPane = .fileChanges
        closeCompactDrawerForContext()
    }

    /// Whether this chat has a context panel at all: File Changes, once it
    /// has recorded a change. The toolbar hides the toggle otherwise.
    var hasContextPanel: Bool {
        Self.contextPane(requested: .fileChanges, fileChangeSetCount: fileChangeSetCount, isArchitect: isArchitect) != nil
    }

    /// The pane the chat surface's context panel draws, if any.
    var contextPane: ChatInspectorPane? {
        Self.contextPane(requested: inspectorPane, fileChangeSetCount: fileChangeSetCount, isArchitect: isArchitect)
    }

    /// Whether the context panel is on screen (docked or as an overlay).
    var isContextPanelOpen: Bool { contextPane != nil }

    private var isArchitect: Bool { agentId == Agent.architectId }

    /// A compact window shows one overlay at a time.
    private func closeCompactDrawerForContext() {
        if shellBreakpoint == .compact { isCompactSidebarPresented = false }
    }

    /// The pane the chat surface's context panel draws: File Changes, and
    /// only while the panel is requested and the chat has recorded a
    /// change. Any request counts, so visiting the Architect (whose draft
    /// lives in the Workflows split, not here) never hides File Changes
    /// for the next chat. The Architect's chats have no context panel.
    nonisolated static func contextPane(
        requested: ChatInspectorPane?,
        fileChangeSetCount: Int,
        isArchitect: Bool
    ) -> ChatInspectorPane? {
        guard requested != nil, fileChangeSetCount > 0, !isArchitect else { return nil }
        return .fileChanges
    }

    func closeInspector() {
        inspectorPane = nil
    }

    /// Moving to the Architect opens the inspector on its draft, only when
    /// the inspector is closed. Nothing else about the inspector follows
    /// the agent: an open rail stays open on the lens the user picked
    /// (File Changes reads as the draft there).
    func openInspectorForArchitect() {
        guard agentId == Agent.architectId, inspectorPane == nil else { return }
        showInspector(.draft)
    }

    /// Count shown on the toolbar's inspector toggle: the files this chat
    /// changed, only while the inspector is closed (open, the lens bar
    /// carries it), and never zero.
    nonisolated static func inspectorBadgeCount(
        fileChangesCount: Int,
        isInspectorOpen: Bool
    ) -> Int? {
        guard fileChangesCount > 0, !isInspectorOpen else { return nil }
        return fileChangesCount
    }

    var inspectorBadgeCount: Int? {
        Self.inspectorBadgeCount(
            fileChangesCount: fileChangesCount,
            isInspectorOpen: isContextPanelOpen
        )
    }

    // MARK: - File Changes State

    /// Change set the inspector should reveal (from an inline card or chip).
    @Published var changesPanelFocusSetId: UUID?

    /// Files whose current state differs from before this chat touched them.
    @Published private(set) var fileChangesCount: Int = 0

    /// Change sets recorded for the chat (including reverts). Zero hides
    /// the context panel and its toolbar toggle.
    @Published private(set) var fileChangeSetCount: Int = 0

    /// Stand-in for the journal query in `refreshFileChanges()`.
    func setFileChangeCountsForTesting(files: Int, sets: Int) {
        fileChangesCount = files
        fileChangeSetCount = sets
    }

    /// True while a background job spawned by the current session may still
    /// be mutating the workspace (undo is disabled meanwhile).
    @Published private(set) var fileChangesHaveActiveJob: Bool = false

    // MARK: - Theme State

    @Published private(set) var theme: ThemeProtocol

    // MARK: - Pre-computed View Values

    @Published private(set) var filteredSessions: [ChatSessionData] = []
    @Published private(set) var cachedSystemPrompt: String = ""
    @Published private(set) var cachedActiveAgent: Agent = .default
    @Published private(set) var cachedAgentDisplayName: String = L("Assistant")

    // MARK: - Private

    private nonisolated(unsafe) var notificationObservers: [NSObjectProtocol] = []
    private var sessionRefreshWorkItem: DispatchWorkItem?
    private var agentsCancellable: AnyCancellable?
    private var sessionsCancellable: AnyCancellable?

    // MARK: - Initialization

    init(
        windowId: UUID,
        agentId: UUID,
        sessionData: ChatSessionData? = nil,
        hydrateInBackground: Bool = !RuntimeEnvironment.isUnderTests
    ) {
        self.windowId = windowId
        self.agentId = agentId
        self.session = ChatSession()
        self.foundationModelAvailable = AppConfiguration.shared.foundationModelAvailable
        self.theme = ThemeManager.shared.currentTheme

        // Load initial data.
        let allAgents = AgentManager.shared.agents
        self.agents = allAgents
        self.filteredSessions = ChatSessionsManager.shared.sessions(for: agentId)

        // Pre-compute view values
        self.cachedSystemPrompt = AgentManager.shared.effectiveSystemPrompt(for: agentId)
        self.cachedActiveAgent = Self.resolvedAgent(agentId, in: allAgents) ?? .default
        self.cachedAgentDisplayName = Self.displayName(for: cachedActiveAgent)

        let initialTab = ChatTab(id: UUID(), session: self.session)
        self.tabs = [initialTab]
        self.activeTabId = initialTab.id

        // Configure session
        self.session.windowState = self
        self.session.agentId = agentId
        self.session.applyInitialModelSelection()
        var pendingInitialHydrationId: UUID?
        if let data = sessionData {
            // The sidebar and the history panel hold METADATA rows
            // (`ChatSessionStore.loadAll` → `loadAllMetadata`, turns: []).
            // "Open in New Window" handed that row straight here, so the
            // new window showed an empty transcript, the next send went to
            // the model with no history, and the incremental save then
            // deleted every stored turn the window never had (2026-09-06:
            // a 50-turn research session reopened from History became 2
            // turns). Hydrate from disk (off-main in production so opening
            // never blocks behind `SyncConversationStore`); fall back to the
            // given data only when the row is not on disk.
            if !data.turns.isEmpty {
                self.session.load(from: data)
            } else if let pending = ChatSessionStore.pendingSave(id: data.id) {
                self.session.load(from: pending)
            } else if hydrateInBackground {
                self.session.load(from: data)
                pendingInitialHydrationId = data.id
            } else {
                let resolved = ChatSessionStore.load(id: data.id) ?? data
                self.session.load(from: resolved)
            }
        }
        self.session.onSessionChanged = { [weak self] in
            self?.refreshSessionsDebounced()
        }

        // One-time legacy migration: pre-per-chat-isolation builds persisted a
        // single process-wide folder bookmark. The first eligible chat opened
        // after the update adopts it as ITS folder (then the global key is
        // deleted); it is never used as a default for any other chat. The
        // Default agent is folder-less by policy, and a session that already
        // carries its own bookmark must not be overridden.
        if agentId != Agent.defaultId, sessionData?.folderBookmark == nil {
            self.session.folderState.adoptLegacyGlobalBookmarkIfNeeded()
        }
        // A brand-new window chat (no session handed in) starts in the
        // agent's sticky working folder, like every other fresh chat. A
        // reopened session keeps its own persisted folder.
        if sessionData == nil {
            adoptAgentWorkingFolder()
        }
        // The Architect's chat opens on its draft. Set before the first
        // layout so the window doesn't lay out Chat and then swap surfaces.
        if agentId == Agent.architectId { showWorkflowDetail() }

        setupNotificationObservers()
        observeAgentManager()
        observeSessionsManager()
        refreshFileChanges()
        if let pendingInitialHydrationId {
            hydrateSessionInBackground(self.session, sessionId: pendingInitialHydrationId)
        }
    }

    /// Wrap an existing `ExecutionContext`, reusing its sessions without duplication.
    /// Used for lazy window creation when a user clicks "View" on a toast.
    init(windowId: UUID, executionContext context: ExecutionContext) {
        self.windowId = windowId
        self.agentId = context.agentId
        self.session = context.chatSession
        self.foundationModelAvailable = AppConfiguration.shared.foundationModelAvailable
        self.theme = ThemeManager.shared.currentTheme

        let allAgents = AgentManager.shared.agents
        self.agents = allAgents
        self.filteredSessions = ChatSessionsManager.shared.sessions(for: context.agentId)
        self.cachedSystemPrompt = AgentManager.shared.effectiveSystemPrompt(for: context.agentId)
        self.cachedActiveAgent = Self.resolvedAgent(context.agentId, in: allAgents) ?? .default
        self.cachedAgentDisplayName = Self.displayName(for: cachedActiveAgent)

        let initialTab = ChatTab(id: UUID(), session: self.session)
        self.tabs = [initialTab]
        self.activeTabId = initialTab.id

        // Re-link the adopted session to this window so busy alerts and
        // Mode 2 routing reach the view that now displays it.
        self.session.windowState = self
        self.session.onSessionChanged = { [weak self] in
            self?.refreshSessionsDebounced()
        }
        if context.agentId == Agent.architectId { showWorkflowDetail() }

        setupNotificationObservers()
        observeAgentManager()
        observeSessionsManager()
        refreshFileChanges()
    }

    deinit {
        print("[ChatWindowState] deinit – windowId: \(windowId)")
        notificationObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    /// Stops any running execution and breaks reference chains — call when window is closing.
    func cleanup() {
        for entry in hydrationTasks.values {
            entry.task.cancel()
        }
        hydrationTasks.removeAll()
        // Inactive tabs first: each of their sessions is saved and stopped
        // (or handed to the background registry / unlinked when shared) —
        // the single-session logic below only covers the active tab.
        teardownInactiveTabSessions()
        // A registry-shared session is co-owned by its registering owner:
        // this window closing must only unlink, never shut down the shared
        // instance's warm-up controller or stop its run.
        if LiveChatSessionRegistry.shared.isShared(session) {
            if !session.turns.isEmpty { session.save() }
            releaseSharedSessionIfNeeded()
            return
        }
        // Same for a registry-owned run on screen: the registry keeps
        // executing (and finalizing) it; this window only stops viewing.
        if BackgroundTaskManager.shared.task(owning: session) != nil {
            if !session.turns.isEmpty { session.save() }
            session.windowState = nil
            session.onSessionChanged = nil
            return
        }
        // Persist BEFORE stop(), exactly like switchAgent/startNewChat do:
        // stop() on a mid-prepare cancel takes the draft-restore rollback,
        // which REMOVES the just-sent user turn to put its text back in the
        // composer — but this window is being destroyed, so the restored
        // draft dies with it and the close callback's later save() finds
        // empty turns and bails. Verified live: closing during model load
        // silently lost the user's message with no persisted trace. Saving
        // first keeps the message; for a mid-stream close the post-cleanup
        // save then overwrites this snapshot with the cancel-stamped turns.
        if !session.turns.isEmpty { session.save() }
        // Shut the warm-up controller BEFORE stop(): stop() on an idle session
        // runs completeRunCleanup(), whose run-completed hook would otherwise
        // schedule a fresh warm-up for a session that is being torn down.
        session.warmupController.shutdown()
        session.stop()
        session.closeHarnessSession()
        session.onSessionChanged = nil
    }

    // MARK: - API

    var activeAgent: Agent { cachedActiveAgent }

    /// Pick another agent: show that agent's tabs. When the agent already
    /// has tabs in this window, the one that needs input (else the most
    /// recently used) is focused and a blank tab left behind in the outgoing
    /// agent's scope is dropped. Otherwise a blank active tab is repurposed,
    /// else the conversation stays put in its tab and the new agent opens in
    /// a fresh tab. The fresh chat does NOT inherit the outgoing chat's
    /// project: it is a different agent's new conversation, so the project
    /// pill only shows for chats that belong to a project.
    func switchAgent(to newAgentId: UUID) {
        showConversation()
        TTSService.shared.stop()
        let scope = ChatTabScope.local(newAgentId)
        if scope == activeScope, activeTab?.workflowID == nil { return }
        if focusExistingTab(in: scope) { return }
        if isBlank(session) {
            adoptAgent(newAgentId)
            if releaseSharedSessionIfNeeded() || detachRunningSessionIfNeeded() {
                installFreshSession(agentId: newAgentId)
            } else {
                session.reset(for: newAgentId)
                adoptAgentWorkingFolder()
            }
                refreshSessions()
            refreshFileChanges()
            return
        }
        newTab(agentId: newAgentId)
    }

    /// Start a fresh chat with `newAgentId` from its sidebar row (hover "+").
    /// Unlike `switchAgent`, this never lands on one of the agent's existing
    /// tabs: if the active tab already belongs to that agent it behaves like
    /// New Chat there (a blank tab is reused), otherwise a new tab opens for
    /// the agent.
    func startNewChat(with newAgentId: UUID) {
        showConversation()
        if ChatTabScope.local(newAgentId) == activeScope {
            startNewChat()
            return
        }
        TTSService.shared.stop()
        newTab(agentId: newAgentId)
    }

    /// Show an agent's existing tabs: focus the one waiting for input, else
    /// the most recently activated one. A blank tab left behind in the
    /// outgoing scope is dropped so switching back and forth never litters
    /// the strip with empty chats. Returns false when the scope has no tabs
    /// (the caller then opens one).
    private func focusExistingTab(in scope: ChatTabScope) -> Bool {
        let candidates = tabs.filter {
            $0.id != activeTabId && $0.workflowID == nil && ChatTabScope.of($0.session) == scope
        }
        guard !candidates.isEmpty else { return false }
        let target =
            candidates.first { !$0.isHibernated && $0.session.awaitingClarify != nil }
            ?? candidates.max { $0.lastActivatedAt < $1.lastActivatedAt }
        guard let target else { return false }
        let outgoing = tabs.first { $0.id == activeTabId }
        selectTab(id: target.id)
        if let outgoing, !outgoing.isHibernated, isBlank(outgoing.session),
            ChatTabScope.of(outgoing.session) != scope
        {
            // The blank tab goes away, but whatever the user had typed in
            // it comes back the next time this agent gets a New Chat.
            outgoing.session.stashDraft()
            dropTab(outgoing)
        }
        return true
    }

    /// A New Chat nothing has happened in yet. Leaving one closes it (its
    /// unsent text goes back to the agent's draft), so a window holds at
    /// most one and it never lingers in the sidebar.
    private func isAbandonedOnLeave(_ tab: ChatTab) -> Bool {
        tab.kind == .chat && !tab.isHibernated && tab.session.sessionId == nil && isBlank(tab.session)
    }

    /// Remove an INACTIVE tab from the strip and dispose of its session.
    private func dropTab(_ tab: ChatTab) {
        guard tab.id != activeTabId, tabs.contains(where: { $0.id == tab.id }) else { return }
        tabs.removeAll { $0.id == tab.id }
        teardownTabSession(tab.session)
    }

    /// A fresh blank tab for `scope` (not yet inserted).
    private func makeBlankTab(in scope: ChatTabScope) -> ChatTab {
        switch scope {
        case .local(let id):
            let fresh = makeFreshSession(agentId: id)
            adoptAgentWorkingFolder(on: fresh)
            return ChatTab(id: UUID(), session: fresh)
        }
    }

    /// An untouched chat: nothing sent, nothing running, nothing pending.
    /// A chat tab nothing has happened in yet, which a new chat may take
    /// over. A workflow tab's session is never blank: the tab shows the
    /// workflow, so a chat loaded into it would stay hidden.
    private func isBlank(_ s: ChatSession) -> Bool {
        s.turns.isEmpty && !s.isStreaming && !s.isHydratingTranscript && s.awaitingClarify == nil
            && !tabs.contains { $0.workflowID != nil && $0.session === s }
    }

    /// Start a new chat that stays in the current chat's project, so
    /// running out of context mid-project doesn't silently drop the
    /// project's instructions, knowledge, and folder. Falls back to a plain
    /// new chat outside any project.
    func startNewChatInCurrentProject() {
        guard let project = ProjectManager.shared.project(for: session.projectId) else {
            startNewChat()
            return
        }
        startNewChat(in: project)
    }

    /// Start a fresh chat inside `project` with its default agent, or the
    /// window's agent when none is set or it was deleted; stamps membership
    /// (persisted with the first turn's save) and opens the project's
    /// working folder when the chat has none. Never lands on an existing
    /// tab: that conversation would be pulled into the project.
    func startNewChat(in project: Project) {
        showConversation()
        let target = project.defaultAgentId.flatMap { id in
            agents.contains(where: { $0.id == id }) ? id : nil
        } ?? agentId
        startNewChat(with: target)
        // `reset`/`installFreshSession` clear membership; re-stamp it.
        session.projectId = project.id
        adoptProjectFolder(project)
    }

    /// Apply the project's working folder to the current (fresh) session.
    /// A default, not a lock: never overrides a folder the chat picks
    /// itself. Restoring the security-scoped bookmark is the same path a
    /// persisted chat folder takes on reopen.
    ///
    /// Once the folder resolves, the agent's sandbox is turned off, exactly
    /// as the composer's folder chip does on selection. The sandbox wins
    /// over a folder in `resolveExecutionMode`, and it is on by default for
    /// every custom agent with no in-chat toggle, so without this the chat
    /// showed the project folder while the model was jailed to its
    /// `/workspace/agents/<id>/` home and reported the folder unreachable.
    /// Returns the follow-up task (nil when no folder was applied) so
    /// callers and tests can await the sandbox change.
    @discardableResult
    func adoptProjectFolder(_ project: Project) -> Task<Void, Never>? {
        let hasFolder = project.folderBookmark != nil || project.folderPath?.isEmpty == false
        // A project folder replaces an agent-default seed (the project is the
        // more specific context) but never a folder this chat picked itself.
        guard hasFolder, !session.folderState.hasActiveFolder || session.folderFromAgentDefault
        else { return nil }
        session.folderFromAgentDefault = false
        return adoptDefaultFolder(
            bookmark: project.folderBookmark,
            path: project.folderPath,
            on: session,
            origin: "project folder"
        )
    }

    /// Seed a fresh, folder-less chat with its agent's sticky working folder
    /// (`Agent.workingFolderBookmark`, remembered from the composer chip or
    /// the agent editor). A default, not a lock: a project's folder applied
    /// afterwards (`adoptProjectFolder`) or a pick in the chat replaces it,
    /// and a session restored from history keeps its own persisted folder.
    /// The Orchestrator's folder (Settings → Orchestrator → Working Folder)
    /// is adopted the same way; a chat that already has one (or is
    /// mid-restore) is left alone. Returns the follow-up task (nil when
    /// nothing was applied) so tests can await the sandbox change.
    @discardableResult
    func adoptAgentWorkingFolder(on target: ChatSession? = nil) -> Task<Void, Never>? {
        let target = target ?? session
        let agentId = target.agentId ?? Agent.defaultId
        guard let folder = AgentManager.shared.workingFolder(for: agentId),
            !target.folderState.hasActiveFolder,
            target.folderState.pendingRestore == nil,
            target.folderState.persistedBookmark == nil,
            target.folderState.persistedPath == nil
        else { return nil }
        target.folderFromAgentDefault = true
        return adoptDefaultFolder(
            bookmark: folder.bookmark,
            path: folder.path,
            on: target,
            origin: "agent working folder"
        )
    }

    /// Shared body for the project-folder and agent-folder defaults: restore
    /// the bookmark (the same path a persisted chat folder takes on reopen)
    /// and, once it resolves, turn the agent's sandbox off exactly as the
    /// composer's folder chip does on selection. The sandbox wins over a
    /// folder in `resolveExecutionMode`, and it is on by default for every
    /// custom agent with no in-chat toggle, so without this the chat showed
    /// the folder while the model was jailed to its `/workspace/agents/<id>/`
    /// home and reported the folder unreachable.
    private func adoptDefaultFolder(
        bookmark: Data?,
        path: String?,
        on target: ChatSession,
        origin: String
    ) -> Task<Void, Never> {
        let folderState = target.folderState
        let adoption = folderState.beginHostFolderAdoption(bookmark: bookmark, path: path)
        let agentId = target.agentId ?? agentId
        return Task { @MainActor in
            defer { folderState.endHostFolderAdoption(adoption) }
            // Only a folder that actually resolved earns the switch: a stale
            // bookmark whose path is gone leaves the agent as it was rather
            // than stranding it with no sandbox AND no folder.
            guard await folderState.contextWaitingForRestore() != nil else {
                target.folderFromAgentDefault = false
                return
            }
            // A harness runs on the host; the sandbox only governs Osaurus's
            // own tools, which a harness agent's chat never uses.
            guard AgentManager.shared.effectiveHarness(for: agentId) == nil else { return }
            do {
                try await AgentManager.shared.disableSandboxForHostFolder(agentId: agentId)
            } catch {
                // Fail closed, same as the composer chip: never show a folder
                // as active while the VM boundary is still authoritative.
                folderState.clearFolder()
                target.folderFromAgentDefault = false
                debugLog(
                    "[Workspace] Could not disable sandbox after applying \(origin): "
                        + error.localizedDescription
                )
            }
        }
    }

    /// ⌘N: ALWAYS open a new tab (like ⌘T), staying in the current project
    /// context: the current chat's project, if any, is stamped on the new
    /// tab along with the project folder, the same way `startNewChat(in:)`
    /// does.
    func newTabInCurrentProject() {
        let project = ProjectManager.shared.project(for: session.projectId)
        newTab()
        guard let project else { return }
        session.projectId = project.id
        adoptProjectFolder(project)
    }

    /// Start a new chat. Browser-style: a blank active tab is reused in
    /// place; otherwise the current conversation keeps its tab (a running
    /// reply keeps streaming there) and the new chat opens in a new tab.
    /// Callers that stamp project membership afterwards (`startNewChat(in:)`)
    /// act on `session`, which is then the new tab's session.
    func startNewChat() {
        showConversation()
        guard isBlank(session) else {
            newTab()
            return
        }
        TTSService.shared.stop()
        if !session.turns.isEmpty { session.save() }
        flushCurrentSession()
        if releaseSharedSessionIfNeeded() || detachRunningSessionIfNeeded() {
            installFreshSession(agentId: agentId)
        } else {
            session.reset(for: agentId)
        }
        adoptAgentWorkingFolder()
        ChatWindowManager.shared.syncProtectedDiskCacheChains()
        refreshSessions()
        refreshFileChanges()
        // KPI: user started a new chat conversation. Count only.
        FeatureTelemetry.chatSessionStarted()
    }

    /// The sidebar is about to delete conversation `id`. If this window is
    /// attached to it, move the window off it first. A registry-shared
    /// (co-owned) instance must never be `reset()` in place — that
    /// would wipe the co-owner's engagement; the owning surface stops and
    /// unregisters it. Ordinary
    /// sessions keep the old behavior: reset stops the run and clears the
    /// view (never a background-registry handoff — the row is going away,
    /// and an adopted run's completion save would resurrect it).
    func prepareForSessionDeletion(id: UUID) {
        // An INACTIVE tab showing the doomed conversation just closes; its
        // session must not be saved on the way out (the row is being
        // deleted, a save would resurrect it).
        if let tab = tabs.first(where: {
            $0.id != activeTabId && $0.session.sessionId == id
        }) {
            tabs.removeAll { $0.id == tab.id }
            let doomed = tab.session
            cancelHydration(for: doomed)
            if LiveChatSessionRegistry.shared.isShared(doomed) {
                doomed.windowState = nil
                doomed.onSessionChanged = nil
            } else {
                doomed.warmupController.shutdown()
                doomed.stop()
                doomed.onSessionChanged = nil
                doomed.windowState = nil
            }
            return
        }
        guard session.sessionId == id else { return }
        cancelHydration(for: session)
        if releaseSharedSessionIfNeeded() {
            installFreshSession(agentId: agentId)
        } else {
            session.reset()
            adoptAgentWorkingFolder()
        }
    }

    func loadSession(
        _ sessionData: ChatSessionData,
        hydrateInBackground: Bool = !RuntimeEnvironment.isUnderTests
    ) {
        showConversation()
        guard sessionData.id != session.sessionId else { return }
        // Match same-window tab deduplication across windows. Do this before
        // saving/detaching the current session: choosing an already-open chat
        // must not mutate either transcript or create a competing writer.
        if ChatWindowManager.shared.revealOpenSession(
            sessionData.id, excludingWindowId: windowId
        ) != nil { return }
        // Browser-style dedupe: if another tab already shows this
        // conversation, switch to it instead of loading a second copy of
        // the same transcript into this tab (two live instances of one row
        // race each other's saves).
        if let existing = tabs.first(where: {
            $0.id != activeTabId && $0.session.sessionId == sessionData.id
        }) {
            selectTab(id: existing.id)
            return
        }
        TTSService.shared.stop()

        // Check in-memory live runs FIRST so reopening a running or shared
        // session never touches `ChatSessionStore` or blocks the main thread.
        let liveTask = BackgroundTaskManager.shared.liveTask(forSessionId: sessionData.id)
        let sharedSession = liveTask?.chatSession == nil
            ? LiveChatSessionRegistry.shared.liveSession(for: sessionData.id)
            : nil

        let resolvedData: ChatSessionData
        let needsBackgroundHydration: Bool
        if liveTask?.chatSession != nil || sharedSession != nil {
            resolvedData = sessionData
            needsBackgroundHydration = false
        } else if !sessionData.turns.isEmpty {
            resolvedData = sessionData
            needsBackgroundHydration = false
        } else if let pending = ChatSessionStore.pendingSave(id: sessionData.id) {
            resolvedData = pending
            needsBackgroundHydration = false
        } else if hydrateInBackground {
            // Apply metadata immediately and hydrate the full transcript off
            // the main thread so clicking a sidebar row never stalls behind
            // `SyncConversationStore`'s serial queue / compaction (APPLE-MACOS-409).
            resolvedData = sessionData
            needsBackgroundHydration = true
        } else {
            // Read the target before queueing the outgoing chat's save: reads
            // wait behind the store's queued writes, and that save can be long.
            resolvedData = ChatSessionStore.load(id: sessionData.id) ?? sessionData
            needsBackgroundHydration = false
        }
        if !session.turns.isEmpty { session.save() }
        flushCurrentSession()

        let targetAgentId = resolvedData.agentId ?? Agent.defaultId

        // Browser-style, like `startNewChat` / `switchAgent`: a run in flight
        // (or paused on a clarify prompt) keeps its own tab, still owned by
        // this window and still visible under its agent; the target loads
        // into a fresh tab instead of pushing the run out of the strip.
        // A workflow tab shows the workflow, not a chat: the chat gets a tab
        // of its own.
        if activeTab?.workflowID != nil
            || ((session.isStreaming || session.awaitingClarify != nil)
                && !LiveChatSessionRegistry.shared.isShared(session))
        {
            newTab(agentId: targetAgentId, startsConversation: false)
        }

        // Sync the window's active agent with the loaded session so the
        // chat header, theme, dropdown, sidebar filter, and downstream
        // save()/reset() calls all reflect the conversation's true agent
        // (#1005). Without this, clicking "New Chat" afterwards silently
        // re-tags the conversation to the previously-selected agent.
        if targetAgentId != agentId {
            adoptAgent(targetAgentId)
        }

        // Reopening a chat the registry is still running: attach the live
        // in-memory session instead of hydrating a stale copy from disk —
        // the stream keeps rendering into the reopened view, and disk state
        // lags behind the in-flight turns.
        if let liveTask, let liveSession = liveTask.chatSession {
            cancelHydration(for: session)
            releaseSharedSessionIfNeeded()
            detachRunningSessionIfNeeded()
            attachSession(liveSession, registryTaskId: liveTask.id)
        } else if let sharedSession {
            // Another surface owns a live
            // instance of this conversation: attach that exact object so
            // both surfaces render one session and never race saves.
            cancelHydration(for: session)
            releaseSharedSessionIfNeeded()
            detachRunningSessionIfNeeded()
            attachSharedSession(sharedSession)
        } else if releaseSharedSessionIfNeeded() || detachRunningSessionIfNeeded() {
            // The chat we're leaving is co-owned by another surface, or
            // keeps running in the background; the target loads into a
            // brand-new session so the two never share transcript state.
            installFreshSession(agentId: targetAgentId, loading: resolvedData)
            if needsBackgroundHydration {
                hydrateSessionInBackground(session, sessionId: sessionData.id)
            }
        } else {
            cancelHydration(for: session)
            session.load(from: resolvedData)
            if needsBackgroundHydration {
                hydrateSessionInBackground(session, sessionId: sessionData.id)
            }
        }
        ChatWindowManager.shared.syncProtectedDiskCacheChains()
        refreshSessions()
        refreshFileChanges()
    }

    // MARK: - Tabs API

    /// All live sessions this window holds, across every tab. The active
    /// tab's session is `session`; the rest keep streaming/existing in the
    /// background of this window.
    var tabSessions: [ChatSession] {
        tabs.map(\.session)
    }

    /// Open a new tab with a fresh empty chat and make it active. The
    /// outgoing tab keeps its session untouched (no detach — the tab still
    /// owns it).
    func newTab(agentId newAgentId: UUID? = nil, startsConversation: Bool = true) {
        defer {
            if agentId == Agent.architectId { showWorkflowDetail() }
            else { mainSurface = .chat }
        }
        // A blank active tab is replaced, not kept beside the new one.
        // Stashed first so the fresh chat restores its unsent text.
        persistActiveSessionForTabSwitch()
        let abandoned = activeTab.flatMap { isAbandonedOnLeave($0) ? $0 : nil }
        abandoned?.session.stashDraft()
        if let newAgentId, newAgentId != agentId {
            adoptAgent(newAgentId)
        }
        let fresh = makeFreshSession(agentId: agentId)
        adoptAgentWorkingFolder(on: fresh)
        let tab = ChatTab(id: UUID(), session: fresh)
        // One un-animated update for strip + content: letting SwiftUI's
        // implicit animations interpolate the strip growing while ChatView
        // is simultaneously torn down and remounted (the `.id` swap) reads
        // as a visual glitch.
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            tabs.append(tab)
            activeTabId = tab.id
            session = fresh
            if let abandoned { dropTab(abandoned) }
        }
        ChatWindowManager.shared.syncProtectedDiskCacheChains()
        refreshSessions()
        refreshFileChanges()
        hibernateColdTabsIfNeeded()
        // KPI: a new tab starts a new conversation, same as sidebar New Chat
        // (not counted when the tab is about to load an existing chat).
        if startsConversation {
            FeatureTelemetry.chatSessionStarted()
        }
    }

    /// Reorder a tab (drag-to-reorder in the strip). `newIndex` is the
    /// target slot within the tab's OWN scope (the strip only shows one
    /// agent's tabs); tabs of other agents keep their relative positions.
    /// Pure array move; the active tab and its session are untouched.
    func moveTab(id: UUID, to newIndex: Int) {
        guard let from = tabs.firstIndex(where: { $0.id == id }) else { return }
        let scopedIds = tabs(in: ChatTabScope.of(tabs[from].session)).map(\.id)
        guard let fromScoped = scopedIds.firstIndex(of: id) else { return }
        let toScoped = min(max(newIndex, 0), scopedIds.count - 1)
        guard fromScoped != toScoped,
            let to = tabs.firstIndex(where: { $0.id == scopedIds[toScoped] })
        else { return }
        let tab = tabs.remove(at: from)
        tabs.insert(tab, at: to)
    }

    /// Switch the visible chat to another tab. Unlike `loadSession`, the
    /// outgoing session is neither detached nor released — its tab keeps it
    /// live, so an in-flight stream keeps rendering into that tab.
    func selectTab(id: UUID) {
        showConversation()
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        if tabs[idx].workflowID != nil || tabs[idx].session.agentId == Agent.architectId {
            showWorkflowDetail()
        } else {
            mainSurface = .chat
        }
        guard id != activeTabId else { return }
        persistActiveSessionForTabSwitch()
        let abandoned = activeTab.flatMap { isAbandonedOnLeave($0) ? $0 : nil }
        abandoned?.session.stashDraft()
        tabs[idx].lastActivatedAt = Date()
        if tabs[idx].isHibernated {
            wake(tabAt: idx)
        }
        activeTabId = id
        adoptTabSession(tabs[idx].session)
        if let abandoned { dropTab(abandoned) }
        hibernateColdTabsIfNeeded()
    }

    /// Cycle to the next (+1) or previous (-1) tab of the active agent,
    /// wrapping around.
    func selectAdjacentTab(offset: Int) {
        let scoped = scopedTabs
        guard scoped.count > 1,
            let idx = scoped.firstIndex(where: { $0.id == activeTabId })
        else { return }
        let next = ((idx + offset) % scoped.count + scoped.count) % scoped.count
        selectTab(id: scoped[next].id)
    }

    /// Close a tab. Closing stays within the tab's agent: the neighbor that
    /// takes over is the next tab of the same agent, and closing an agent's
    /// last tab replaces it with a blank chat for that agent (so the agent
    /// stays selected) — unless that tab is already blank, in which case
    /// nothing happens and the caller (⌘W) falls through to closing the
    /// window. A closing tab's session follows the window-close rules:
    /// shared / registry-owned → unlink only; mid-run → detach to the
    /// background registry; idle → save and stop.
    func closeTab(id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        let closing = tabs[idx]
        let scope = ChatTabScope.of(closing.session)
        let scoped = tabs(in: scope)
        let scopedIdx = scoped.firstIndex(where: { $0.id == id }) ?? 0
        let siblings = scoped.filter { $0.id != id }
        // A lone blank tab has nothing to close.
        if id == activeTabId, siblings.isEmpty, !closing.isHibernated, closing.kind == .chat, isBlank(closing.session) {
            return
        }

        rememberClosedTab(closing, at: scopedIdx)
        AgentCreatorLauncher.noteClosed(closing.session)
        if id != activeTabId {
            tabs.remove(at: idx)
            teardownTabSession(closing.session)
            return
        }

        // The removal itself animates (the strip keys a layout animation on
        // the tab ids, so neighbors slide over); the session swap below is
        // wrapped un-animated so ChatView's remount doesn't interpolate.
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true

        if siblings.isEmpty {
            let replacement = makeBlankTab(in: scope)
            withTransaction(transaction) {
                tabs[idx] = replacement
                activeTabId = replacement.id
                adoptTabSession(replacement.session)
            }
        } else {
            tabs.remove(at: idx)
            let neighborId = siblings[min(scopedIdx, siblings.count - 1)].id
            guard let neighborIdx = tabs.firstIndex(where: { $0.id == neighborId }) else { return }
            if tabs[neighborIdx].isHibernated { wake(tabAt: neighborIdx) }
            tabs[neighborIdx].lastActivatedAt = Date()
            let neighbor = tabs[neighborIdx]
            withTransaction(transaction) {
                activeTabId = neighbor.id
                adoptTabSession(neighbor.session)
            }
        }
        teardownTabSession(closing.session)
    }

    /// ⌘W: close the active tab when there is something to close — another
    /// tab of the same agent, or a conversation in the lone tab (which is
    /// then replaced by a blank chat so the window stays up; the closed
    /// chat is still in History and ⇧⌘T). Returns false for a lone blank
    /// tab, the only case where ⌘W falls through to closing the window.
    @discardableResult
    func closeActiveTabIfPossible() -> Bool {
        guard let active = tabs.first(where: { $0.id == activeTabId }) else { return false }
        let hasSiblings = scopedTabs.count > 1
        guard hasSiblings || active.isHibernated || active.kind != .chat || !isBlank(active.session) else { return false }
        closeTab(id: activeTabId)
        return true
    }

    /// Open a persisted conversation in a new tab (or focus the tab that
    /// already shows it).
    func openSessionInNewTab(_ sessionData: ChatSessionData) {
        showConversation()
        if let existing = tabs.first(where: { $0.session.sessionId == sessionData.id }) {
            selectTab(id: existing.id)
            return
        }
        if ChatWindowManager.shared.revealOpenSession(
            sessionData.id, excludingWindowId: windowId
        ) != nil { return }
        // Chrome-style: an untouched empty tab is reused rather than left
        // behind as a blank tab next to the one we just opened.
        let activeIsBlank = session.turns.isEmpty && !session.isStreaming
        if !activeIsBlank {
            newTab(startsConversation: false)
        }
        loadSession(sessionData)
    }

    // MARK: Remembered tabs (relaunch / window reopen)

    /// The persisted conversations this window has open, for
    /// `ChatTabLayoutStore`. Blank tabs are skipped (nothing to reopen);
    /// so are registry-owned runs and registry-shared sessions, which the
    /// `BackgroundTaskManager` retains and re-attaches on its own.
    func tabLayoutSnapshot() -> ChatTabLayoutRecord {
        let entries = tabs.compactMap { tab -> ChatTabLayoutRecord.Tab? in
            if case .workflowRun(let workflowID, let runID) = tab.kind {
                return ChatTabLayoutRecord.Tab(
                    sessionId: nil, lastActivatedAt: tab.lastActivatedAt, workflowID: workflowID, runID: runID,
                    agentId: tab.session.agentId)
            }
            guard let sessionId = tab.session.sessionId,
                tab.isHibernated || !tab.session.turns.isEmpty,
                !LiveChatSessionRegistry.shared.isShared(tab.session),
                BackgroundTaskManager.shared.task(owning: tab.session) == nil
            else { return nil }
            return ChatTabLayoutRecord.Tab(sessionId: sessionId, lastActivatedAt: tab.lastActivatedAt)
        }
        let activeSessionId = tabs.first { $0.id == activeTabId }?.session.sessionId
        return ChatTabLayoutRecord(
            tabs: entries,
            activeSessionId: entries.contains { $0.sessionId == activeSessionId } ? activeSessionId : nil,
            savedAt: Date()
        )
    }

    /// Bring remembered tabs back as hibernated tabs (metadata only; the
    /// transcript loads when a tab is selected). Conversations deleted
    /// since, already open here, or now owned by a registry run are
    /// skipped. When `record.activeSessionId` came back and this window is
    /// still on its initial blank tab, that tab is selected and the blank
    /// dropped, so the window reopens on the chat the user was reading.
    /// Returns how many tabs were restored.
    @discardableResult
    func restoreTabs(
        from record: ChatTabLayoutRecord,
        preloadedStubs: [UUID: ChatSessionData]? = nil
    ) -> Int {
        var restored = 0
        let chatIds = record.tabs.compactMap(\.sessionId).filter { sessionId in
            !tabs.contains(where: { $0.session.sessionId == sessionId })
                && BackgroundTaskManager.shared.taskState(for: sessionId) == nil
        }
        let stubs = preloadedStubs ?? transcriptStubs(for: chatIds)
        for entry in record.tabs {
            // Workflows and their runs open in the Workflows window, not
            // as tabs; a layout saved by an earlier version may list them.
            if entry.workflowID != nil { continue }
            guard let sessionId = entry.sessionId, chatIds.contains(sessionId),
                let snapshot = stubs[sessionId]
            else { continue }
            let cold = makeFreshSession(agentId: snapshot.agentId ?? agentId, loading: snapshot)
            var tab = ChatTab(id: UUID(), session: cold)
            tab.isHibernated = true
            tab.lastActivatedAt = entry.lastActivatedAt
            tabs.append(tab)
            restored += 1
        }
        guard restored > 0 else { return 0 }
        if let activeSessionId = record.activeSessionId,
            let target = tabs.first(where: { $0.session.sessionId == activeSessionId }),
            let initial = tabs.first(where: { $0.id == activeTabId }),
            !initial.isHibernated, initial.kind == .chat, isBlank(initial.session),
            initial.session.unsentComposerText.isEmpty
        {
            selectTab(id: target.id)
            dropTab(initial)
        }
        return restored
    }

    // MARK: Workflow tabs

    /// Show a workflow's run, or its form when `runID` is nil, in this
    /// window's Workflows view. `agentId` is the agent a new run there runs
    /// as (the Orchestrator for runs started outside a chat).
    func openWorkflowTab(workflowID: UUID, runID: UUID? = nil, agentId tabAgentId: UUID = Agent.defaultId) {
        showWorkflowRun(workflowID: workflowID, runID: runID, agentId: tabAgentId)
    }

    /// The run a workflow tab shows (Run Again, picking from its history).
    func setWorkflowTabRun(tabId: UUID, runID: UUID?) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabId }), let workflowID = tabs[idx].workflowID else { return }
        tabs[idx].kind = .workflowRun(workflowID: workflowID, runID: runID)
    }

    var activeTab: ChatTab? { tabs.first { $0.id == activeTabId } }

    // MARK: Background runs as tabs

    /// Surface a registry-owned run (scheduled / API / channel / delegated /
    /// detached) as a tab of its agent WITHOUT taking focus: the live
    /// `ChatSession` is linked to this window the way `attachSession` does
    /// and appended as an inactive tab, so the run shows up under its agent
    /// in the strip while the user keeps working. Execution ownership stays
    /// with the registry. No-op for runs without a session, and
    /// when the session already has a tab here. Returns whether a tab was
    /// added.
    @discardableResult
    func attachBackgroundTab(for task: BackgroundTaskState) -> Bool {
        guard let live = task.chatSession else { return false }
        let alreadyShown = tabs.contains {
            $0.session === live || ($0.session.sessionId != nil && $0.session.sessionId == live.sessionId)
        }
        guard !alreadyShown else { return false }
        live.windowState = self
        live.onSessionChanged = { [weak self] in
            self?.refreshSessionsDebounced()
        }
        tabs.append(ChatTab(id: UUID(), session: live))
        refreshSessions()
        return true
    }

    /// Surface a finished run the registry retained across relaunch (no
    /// live session any more) as a hibernated tab of its agent, so a run
    /// that completed while the app was closed is still there to review.
    /// The transcript loads from disk when the tab is selected; closing the
    /// tab dismisses the retained task. Returns whether a tab was added.
    @discardableResult
    func attachRetainedTab(
        for task: BackgroundTaskState,
        preloadedStub: ChatSessionData? = nil
    ) -> Bool {
        guard task.chatSession == nil, !task.status.isActive else { return false }
        guard !tabs.contains(where: { $0.session.sessionId == task.id }) else { return false }
        guard let snapshot = preloadedStub ?? transcriptStubs(for: [task.id])[task.id] else { return false }
        let cold = makeFreshSession(agentId: snapshot.agentId ?? task.agentId, loading: snapshot)
        var tab = ChatTab(id: UUID(), session: cold)
        tab.isHibernated = true
        tab.lastActivatedAt = task.createdAt
        tabs.append(tab)
        return true
    }

    /// Close the tab showing `sessionId` so another window can become the
    /// conversation's only owner ("Open in New Window"). Closing follows the
    /// usual rules: idle → saved, mid-run → adopted by the background
    /// registry. Returns false when no tab here shows it, or when that tab
    /// is a blank chat with nothing to move.
    @discardableResult
    func releaseTab(forSessionId sessionId: UUID) -> Bool {
        guard let tab = tabs.first(where: { $0.session.sessionId == sessionId }) else { return false }
        if tab.kind == .chat, !tab.isHibernated, isBlank(tab.session) { return false }
        closeTab(id: tab.id)
        return !tabs.contains { $0.session.sessionId == sessionId }
    }

    /// Bring a registry run's tab to the front (waking it if hibernated).
    /// Returns false when no tab here shows that run.
    @discardableResult
    func focusTab(forSessionId sessionId: UUID) -> Bool {
        guard let tab = tabs.first(where: { $0.session.sessionId == sessionId }) else { return false }
        selectTab(id: tab.id)
        return true
    }

    /// Tear down every tab except the active one. `cleanup()` calls this on
    /// window close; `ChatWindowManager` also calls it when the ACTIVE
    /// session was detached to the background (that path skips `cleanup()`
    /// entirely, which would otherwise strand inactive tabs unsaved).
    func teardownInactiveTabSessions() {
        let inactive = tabs.filter { $0.id != activeTabId }
        tabs.removeAll { $0.id != activeTabId }
        for tab in inactive {
            teardownTabSession(tab.session)
        }
    }

    /// Make an incoming tab's session the visible one, syncing the window's
    /// per-agent chrome (theme, pills, dropdown, sidebar filter) the same
    /// way `loadSession` does for in-tab switches.
    private func adoptTabSession(_ target: ChatSession) {
        let targetAgentId = target.agentId ?? Agent.defaultId
        if targetAgentId != agentId {
            adoptAgent(targetAgentId)
        }
        // The composer remounts for the incoming tab and rehydrates from
        // `input`; surface the tab's unsent keystrokes there first (#2708).
        target.promoteComposerDraft()
        session = target
        // Window→task binding follows the visible session: a registry-owned
        // run on screen makes closing this window detach (not stop) it.
        if let task = BackgroundTaskManager.shared.task(owning: target), task.status.isActive {
            BackgroundTaskManager.shared.bindWindow(windowId, toTask: task.id)
        } else {
            BackgroundTaskManager.shared.unbindWindow(windowId)
        }
        ChatWindowManager.shared.syncProtectedDiskCacheChains()
        refreshSessions()
        refreshFileChanges()
    }

    /// Save the active session and flush memory before another tab takes
    /// over the visible surface. Deliberately does NOT detach/release — the
    /// outgoing tab still owns its session.
    private func persistActiveSessionForTabSwitch() {
        TTSService.shared.stop()
        if !session.turns.isEmpty { session.save() }
        flushCurrentSession()
    }

    /// Dispose of a session whose tab was closed, mirroring `cleanup()`'s
    /// per-session rules (see the comments there for why save precedes
    /// stop and shared instances are only unlinked).
    private func teardownTabSession(_ closingSession: ChatSession) {
        cancelHydration(for: closingSession)
        if LiveChatSessionRegistry.shared.isShared(closingSession) {
            if !closingSession.turns.isEmpty { closingSession.save() }
            closingSession.windowState = nil
            closingSession.onSessionChanged = nil
            return
        }
        // A registry-owned run (dispatched / scheduled / previously detached)
        // shown in this tab: execution belongs to the registry, so closing
        // the tab only unlinks the view. Closing the tab of a FINISHED run
        // is how the user dismisses it — the task leaves the registry.
        if let task = BackgroundTaskManager.shared.task(owning: closingSession) {
            closingSession.windowState = nil
            closingSession.onSessionChanged = nil
            if !task.status.isActive {
                if !closingSession.turns.isEmpty { closingSession.save() }
                BackgroundTaskManager.shared.finalizeTask(task.id)
            }
            return
        }
        // A mid-run (or clarify-paused) session survives its tab closing the
        // same way it survives its window closing: adopted into the
        // background registry, execution untouched.
        if closingSession.isStreaming || closingSession.awaitingClarify != nil,
            BackgroundTaskManager.shared.adoptSession(closingSession) != nil
        {
            closingSession.windowState = nil
            closingSession.onSessionChanged = nil
            return
        }
        if !closingSession.turns.isEmpty { closingSession.save() }
        closingSession.warmupController.shutdown()
        closingSession.stop()
        closingSession.closeHarnessSession()
        closingSession.onSessionChanged = nil
        closingSession.windowState = nil
    }

    // MARK: Recently closed tabs (⇧⌘T)

    private struct ClosedTab {
        let sessionId: UUID
        /// Slot within the chat's agent scope at the time it closed.
        let index: Int
    }

    /// Most recent last. Only persisted conversations are remembered: a
    /// blank tab has nothing to reopen.
    private var recentlyClosedTabs: [ClosedTab] = []
    private static let recentlyClosedLimit = 10

    private func rememberClosedTab(_ tab: ChatTab, at index: Int) {
        guard let sessionId = tab.session.sessionId,
            tab.isHibernated || !tab.session.turns.isEmpty
        else { return }
        recentlyClosedTabs.removeAll { $0.sessionId == sessionId }
        recentlyClosedTabs.append(ClosedTab(sessionId: sessionId, index: index))
        if recentlyClosedTabs.count > Self.recentlyClosedLimit {
            recentlyClosedTabs.removeFirst(recentlyClosedTabs.count - Self.recentlyClosedLimit)
        }
    }

    /// Reopen the most recently closed tab at its old position (browser
    /// ⇧⌘T). Conversations deleted since, or already open in another tab,
    /// are skipped / focused respectively.
    func reopenLastClosedTab() {
        while let closed = recentlyClosedTabs.popLast() {
            let sessionId = closed.sessionId
            if let open = tabs.first(where: { $0.session.sessionId == sessionId }) {
                selectTab(id: open.id)
                return
            }
            if ChatWindowManager.shared.revealOpenSession(
                sessionId, excludingWindowId: windowId
            ) != nil { return }
            let cached = ChatSessionsManager.shared.session(for: sessionId)
                ?? ChatSessionStore.pendingSave(id: sessionId)
            guard let data = cached ?? (RuntimeEnvironment.isUnderTests ? ChatSessionStore.load(id: sessionId) : nil) else {
                if !RuntimeEnvironment.isUnderTests {
                    let targetIndex = closed.index
                    Task { @MainActor [weak self] in
                        guard let self, let loaded = await ChatSessionStore.loadAsync(id: sessionId) else { return }
                        self.newTab(agentId: loaded.agentId ?? Agent.defaultId, startsConversation: false)
                        self.loadSession(loaded)
                        self.moveTab(id: self.activeTabId, to: targetIndex)
                    }
                    return
                }
                continue
            }
            // Always its own tab (a blank active tab is left alone), like a
            // browser restoring a closed tab.
            newTab(agentId: data.agentId ?? Agent.defaultId, startsConversation: false)
            loadSession(data)
            // `closed.index` is the slot within the chat's agent scope, the
            // same coordinate `moveTab` takes.
            moveTab(id: activeTabId, to: closed.index)
            return
        }
    }

    // MARK: Tab hibernation (LRU)

    /// How many tabs keep a fully hydrated session (transcript, warm-up
    /// controller, KV-cache prefix) at once. Beyond this the least recently
    /// activated idle tabs are hibernated to a metadata-only session.
    private static let warmTabLimit = 5

    /// Hibernate the coldest idle tabs once more than `warmTabLimit` are
    /// hydrated. Streaming, clarify-paused, registry-shared and unsaved
    /// (blank) tabs are never hibernated: their state lives only in memory.
    private func hibernateColdTabsIfNeeded() {
        let warm = tabs.enumerated()
            .filter { $0.element.id != activeTabId && !$0.element.isHibernated }
            .sorted { $0.element.lastActivatedAt < $1.element.lastActivatedAt }
        var excess = warm.count - (Self.warmTabLimit - 1)
        for (idx, tab) in warm where excess > 0 {
            guard canHibernate(tab.session) else { continue }
            hibernate(tabAt: idx)
            excess -= 1
        }
    }

    private func canHibernate(_ s: ChatSession) -> Bool {
        guard let sessionId = s.sessionId, !s.turns.isEmpty, !s.isStreaming, s.awaitingClarify == nil,
            !LiveChatSessionRegistry.shared.isShared(s)
        else { return false }
        // A registry run that hasn't started yet (queued) has no turns to
        // reload; swapping it for a cold stand-in would divorce the tab from
        // the session the run is about to stream into.
        return BackgroundTaskManager.shared.liveTask(forSessionId: sessionId) == nil
    }

    /// Save the tab's session, then swap it for a metadata-only stand-in
    /// (same ids/title/agent/project, no turns) and release the hydrated
    /// instance's warm-up state.
    private func hibernate(tabAt idx: Int) {
        let live = tabs[idx].session
        live.save()
        var snapshot = live.toSessionData()
        snapshot.turns = []
        let cold = makeFreshSession(agentId: live.agentId ?? Agent.defaultId, loading: snapshot)
        // `ChatSessionData` carries no composer text; carry the unsent
        // draft across so hibernating a tab does not eat it (#2708).
        cold.input = live.unsentComposerText
        // Share (not copy) the saved scroll position: the tab's table may
        // unmount and save after this swap, and the write must still land.
        cold.scrollPositionStore = live.scrollPositionStore
        live.warmupController.shutdown()
        live.stop()
        live.onSessionChanged = nil
        live.windowState = nil
        tabs[idx].session = cold
        tabs[idx].isHibernated = true
    }

    /// Metadata-only session snapshots (turns empty) for hibernated tab
    /// stand-ins. The sessions manager already holds every chat's row for
    /// the sidebar, so most ids cost no disk read at all; the rest come
    /// from one batched metadata query. Never a full transcript load: with
    /// dozens of remembered tabs those reads, on the main thread at window
    /// creation, were the dominant cost of opening a window.
    private func transcriptStubs(for ids: [UUID]) -> [UUID: ChatSessionData] {
        var stubs: [UUID: ChatSessionData] = [:]
        var missing: [UUID] = []
        for id in ids {
            if var cached = ChatSessionsManager.shared.session(for: id) {
                cached.turns = []
                stubs[id] = cached
            } else {
                missing.append(id)
            }
        }
        for var row in ChatSessionStore.loadMetadata(ids: missing) {
            row.turns = []
            stubs[row.id] = row
        }
        return stubs
    }

    /// Off-main variant of `transcriptStubs(for:)` that resolves cached rows
    /// immediately and queries only uncached IDs off the main actor (APPLE-MACOS-40B).
    func transcriptStubsAsync(for ids: [UUID]) async -> [UUID: ChatSessionData] {
        var stubs: [UUID: ChatSessionData] = [:]
        var missing: [UUID] = []
        for id in ids {
            if var cached = ChatSessionsManager.shared.session(for: id) {
                cached.turns = []
                stubs[id] = cached
            } else {
                missing.append(id)
            }
        }
        guard !missing.isEmpty else { return stubs }
        for var row in await ChatSessionStore.loadMetadataAsync(ids: missing) {
            row.turns = []
            stubs[row.id] = row
        }
        return stubs
    }

    /// Reload a hibernated tab's transcript in place, off the main thread.
    /// The tab stays `isHibernated` (title from the stand-in, no transcript)
    /// and its session reports `isHydratingTranscript` so the chat surface
    /// shows a loading state rather than the empty-chat greeting; both clear
    /// when the transcript lands. The completion is dropped if the tab was
    /// closed or its session replaced meanwhile (the stand-in is no longer
    /// in `tabs`), and a second select while a load is in flight does not
    /// start another.
    private func wake(tabAt idx: Int) {
        let cold = tabs[idx].session
        guard let sid = cold.sessionId else {
            tabs[idx].isHibernated = false
            return
        }
        guard !cold.isHydratingTranscript else { return }
        hydrateSessionInBackground(cold, sessionId: sid)
    }

    /// Cancel any in-flight off-main transcript hydration for `target` and
    /// clear its hydrating indicator so a subsequent session load or reset
    /// starts clean.
    private func cancelHydration(for target: ChatSession) {
        let key = ObjectIdentifier(target)
        if let existing = hydrationTasks.removeValue(forKey: key) {
            existing.task.cancel()
        }
        if target.isHydratingTranscript {
            target.isHydratingTranscript = false
        }
    }

    /// Hydrate a session's full transcript off the main actor so switching
    /// conversations, waking a hibernated tab, or opening a chat window never
    /// blocks the UI behind `SyncConversationStore`'s serial queue / compaction
    /// (`APPLE-MACOS-409`).
    private func hydrateSessionInBackground(
        _ target: ChatSession,
        sessionId sid: UUID
    ) {
        let key = ObjectIdentifier(target)
        hydrationTasks[key]?.task.cancel()
        let token = UUID()
        target.isHydratingTranscript = true
        let task = Task { @MainActor [weak self] in
            let full = await ChatSessionStore.loadAsync(id: sid)
            guard let self else { return }
            defer {
                if self.hydrationTasks[key]?.token == token {
                    self.hydrationTasks.removeValue(forKey: key)
                }
            }
            guard !Task.isCancelled, self.hydrationTasks[key]?.token == token else { return }
            target.isHydratingTranscript = false
            guard let liveIdx = self.tabs.firstIndex(where: { $0.session === target }),
                target.sessionId == sid,
                target.turns.isEmpty,
                !target.isStreaming
            else { return }
            if let full {
                target.load(from: full)
            }
            self.tabs[liveIdx].isHibernated = false
            if self.session === target {
                self.refreshFileChanges()
            }
        }
        hydrationTasks[key] = (token: token, task: task)
    }

    /// In-flight transcript loads keyed by the target session, so tests
    /// (and any caller that needs a hydrated transcript) can wait for them.
    private var hydrationTasks: [ObjectIdentifier: (token: UUID, task: Task<Void, Never>)] = [:]

    /// Wait for every in-flight transcript hydration to finish.
    func awaitTranscriptHydration() async {
        while let entry = hydrationTasks.values.first {
            await entry.task.value
        }
    }

    /// Sessions that are actually hydrated in this window (excludes
    /// hibernated stand-ins, which have ids but no transcript).
    var liveTabSessions: [ChatSession] {
        tabs.filter { !$0.isHibernated }.map(\.session)
    }

    /// Keep the active tab's entry pointing at the window's current session
    /// after in-tab navigation replaces the instance (loadSession /
    /// startNewChat / switchAgent / attach paths).
    private func syncActiveTabSession() {
        guard let idx = tabs.firstIndex(where: { $0.id == activeTabId }) else { return }
        if tabs[idx].session !== session {
            tabs[idx].session = session
        }
    }

    /// Build a fresh, window-linked `ChatSession` (shared by `newTab` and
    /// `installFreshSession`).
    private func makeFreshSession(
        agentId: UUID,
        loading data: ChatSessionData? = nil
    ) -> ChatSession {
        let fresh = ChatSession()
        fresh.windowState = self
        fresh.agentId = agentId
        fresh.applyInitialModelSelection()
        if let data {
            fresh.load(from: data)
        } else {
            // A fresh New Chat for this agent picks up the draft the user
            // left in an earlier New Chat for the same agent (a blank tab
            // repurposed or dropped on the way to another agent), so
            // coming back to the agent reads like switching tabs.
            fresh.restoreDraft()
        }
        fresh.onSessionChanged = { [weak self] in
            self?.refreshSessionsDebounced()
        }
        return fresh
    }

    // MARK: - File Changes

    /// Show the File Changes inspector, optionally revealing one change set.
    private var pendingChangesPanelRequest: (sessionId: String, setId: UUID?, at: Date)?

    func openChangesPanel(focusing setId: UUID? = nil) {
        changesPanelFocusSetId = setId
        showInspector(.fileChanges)
    }

    /// Re-query the journal for the current session's outstanding file
    /// count, set count, and active-job flag. Cheap (actor cache hit) and
    /// safe to call on every chat switch / journal notification.
    func refreshFileChanges() {
        // A new chat has no session id until the first send.
        if let pending = pendingChangesPanelRequest {
            if Date().timeIntervalSince(pending.at) > 3 {
                pendingChangesPanelRequest = nil
            } else if pending.sessionId == session.sessionId?.uuidString {
                pendingChangesPanelRequest = nil
                openChangesPanel(focusing: pending.setId)
            }
        }
        guard let sessionId = session.sessionId?.uuidString
        else {
            fileChangesCount = 0
            fileChangeSetCount = 0
            fileChangesHaveActiveJob = false
            return
        }
        Task { [weak self] in
            let journal = FileChangeJournal.shared
            let count = await journal.outstandingCount(for: sessionId)
            let setCount = await journal.changeSets(for: sessionId).count
            let hasJob = await journal.hasActiveBackgroundJobs(sessionId: sessionId)
            await MainActor.run {
                guard let self, self.session.sessionId?.uuidString == sessionId else { return }
                self.fileChangesCount = count
                self.fileChangeSetCount = setCount
                self.fileChangesHaveActiveJob = hasJob
            }
        }
    }

    // MARK: - Detach / Attach

    /// Hand a mid-run session over to the `BackgroundTaskManager` registry so
    /// its execution lifecycle survives this window moving to another chat
    /// (or closing). Returns true when a handoff happened — the caller must
    /// then install a replacement session rather than reuse (and thereby
    /// stop) the detached one.
    @discardableResult
    private func detachRunningSessionIfNeeded() -> Bool {
        guard session.isStreaming || session.awaitingClarify != nil else { return false }
        // Registry-shared sessions are co-owned by their registering
        // owner, which keeps an in-flight run alive after this window
        // stops viewing it; adopting one into the background-task registry
        // would create a second owner. `releaseSharedSessionIfNeeded` is the
        // hand-off path for them.
        guard !LiveChatSessionRegistry.shared.isShared(session) else { return false }
        guard BackgroundTaskManager.shared.adoptSession(session) != nil else { return false }
        // The detached run no longer belongs to this window: break the weak
        // window link so it can't push alerts into a view showing a
        // different conversation, and stop routing its saves into this
        // window's sidebar refresh.
        session.windowState = nil
        session.onSessionChanged = nil
        BackgroundTaskManager.shared.unbindWindow(windowId)
        return true
    }

    /// Unlink this window from a registry-shared session (co-owned by
    /// another surface) WITHOUT resetting, reloading, or
    /// stopping it — the other surface keeps it live. Returns true when the
    /// current session was shared and the caller must install a replacement
    /// rather than mutate the released one.
    @discardableResult
    private func releaseSharedSessionIfNeeded() -> Bool {
        guard LiveChatSessionRegistry.shared.isShared(session) else { return false }
        session.windowState = nil
        session.onSessionChanged = nil
        BackgroundTaskManager.shared.unbindWindow(windowId)
        return true
    }

    /// Attach a registry-shared live session so this window
    /// renders the exact instance the other surface owns. Unlike
    /// `attachSession` there is no background-task binding — the co-owner
    /// governs the execution lifecycle.
    private func attachSharedSession(_ sharedSession: ChatSession) {
        sharedSession.windowState = self
        sharedSession.onSessionChanged = { [weak self] in
            self?.refreshSessionsDebounced()
        }
        session = sharedSession
    }

    /// Install a brand-new `ChatSession` for this window (optionally loading
    /// persisted turns), used after the previous one was detached to the
    /// registry.
    private func installFreshSession(
        agentId: UUID,
        loading data: ChatSessionData? = nil
    ) {
        session = makeFreshSession(agentId: agentId, loading: data)
        // A blank replacement (not a history load) starts in the agent's
        // sticky working folder; a loaded session keeps its own.
        if data == nil {
            adoptAgentWorkingFolder()
        }
    }

    /// Attach an existing (registry-owned) live session to this window so
    /// the user sees the in-flight stream. Execution ownership stays with
    /// the registry; the window is only a view. The window→task binding
    /// makes close/switch detach instead of stop, and suppresses the
    /// duplicate Activity section/toast surface while the chat is visible.
    private func attachSession(_ liveSession: ChatSession, registryTaskId: UUID) {
        liveSession.windowState = self
        liveSession.onSessionChanged = { [weak self] in
            self?.refreshSessionsDebounced()
        }
        session = liveSession
        BackgroundTaskManager.shared.bindWindow(windowId, toTask: registryTaskId)
    }

    /// Switch every per-agent piece of window state (`agentId`,
    /// theme, system-prompt cache, global active-agent pointer) to `newAgentId` WITHOUT touching the
    /// session's content. `switchAgent` calls this before resetting the
    /// session for a brand-new chat; `loadSession` calls it before
    /// loading turns from disk.
    private func adoptAgent(_ newAgentId: UUID) {
        agentId = newAgentId
        refreshTheme()
        refreshAgentConfig()
        // A New Agent chat is not an agent the user picked: the selection
        // stays on the agent they came from.
        guard newAgentId != Agent.configuratorId else { return }
        AgentManager.shared.setActiveAgent(newAgentId)
        // First-run readiness: a freshly created agent (any path) is checked
        // the first time a window shows it. Clean agents clear silently.
        AgentSetupPromptCoordinator.shared.agentShown(newAgentId, windowId: windowId)
    }

    /// The window's agent by id. The Configurator is never in the agent
    /// list but owns New Agent chats.
    static func resolvedAgent(_ id: UUID, in agents: [Agent]) -> Agent? {
        if id == Agent.configuratorId { return .configurator }
        return agents.first { $0.id == id }
    }

    private func flushCurrentSession() {
        guard let sid = session.sessionId else { return }
        let agentStr = (session.agentId ?? Agent.defaultId).uuidString
        let convStr = sid.uuidString
        Task {
            await MemoryCoordinator.shared.sessionEnded(agentId: agentStr, conversationId: convStr)
        }
    }

    // MARK: - Refresh Methods

    func refreshAgents() {
        let allAgents = AgentManager.shared.agents
        agents = allAgents
        cachedActiveAgent = Self.resolvedAgent(agentId, in: allAgents) ?? .default
        cachedAgentDisplayName = Self.displayName(for: cachedActiveAgent)
    }

    func refreshSessions() {
        onTabLayoutChanged?()
        let next = ChatSessionsManager.shared.sessions(for: agentId)
        // Publishing re-renders the whole chat shell; a save to another
        // agent's chat leaves this list unchanged.
        guard !ChatSessionData.sameListRows(filteredSessions, next) else { return }
        filteredSessions = next
    }

    /// Coalesces rapid `refreshSessions()` calls (e.g. during streaming saves).
    func refreshSessionsDebounced() {
        sessionRefreshWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.refreshSessions()
            }
        }
        sessionRefreshWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: workItem)
    }

    func refreshTheme() {
        let newTheme = ThemeManager.shared.currentTheme
        let oldConfig = theme.customThemeConfig
        let newConfig = newTheme.customThemeConfig
        // Skip only if the full config is identical (not just the ID) and the
        // global font zoom is unchanged — the zoom lives on the theme instance,
        // not in the config, so it must be compared separately.
        let oldScale = (theme as? CustomizableTheme)?.fontScale
        let newScale = (newTheme as? CustomizableTheme)?.fontScale
        guard oldConfig != newConfig || oldScale != newScale else { return }

        theme = newTheme
    }

    func refreshAgentConfig() {
        cachedSystemPrompt = AgentManager.shared.effectiveSystemPrompt(for: agentId)
        cachedActiveAgent = Self.resolvedAgent(agentId, in: agents) ?? .default
        cachedAgentDisplayName = Self.displayName(for: cachedActiveAgent)
        // `.appConfigurationChanged` also feeds ChatSession's prompt-shape
        // detector. Keep its old preview bytes until that detector compares
        // them with the newly persisted Default-agent configuration. Clearing
        // the preview here allowed the intervening SwiftUI redraw to cache
        // the new bytes first, hiding the change and leaving a stale green
        // warm-prefix claim for the next send.
        session.invalidateTokenCache(preservingPromptShapeBaseline: true)
    }

    func refreshAll() async {
        refreshAgents()
        refreshSessions()
        refreshTheme()
        refreshAgentConfig()
        await session.refreshPickerItems()
    }

    // MARK: - Private

    /// Mirror `AgentManager.shared.$agents` into this window so the picker,
    /// `cachedActiveAgent`, and `cachedAgentDisplayName` stay live across
    /// mutations from anywhere (AgentsView, onboarding, plugins, other
    /// windows). The publisher is already `@MainActor`-bound, so we skip
    /// `.receive(on:)` to avoid an unnecessary RunLoop hop.
    ///
    /// `@Published` replays its current value on subscribe; since the
    /// initializers populate the cached fields with the same source-of-
    /// truth values just before calling this, that first replay no-ops in
    /// the `oldActive == newActive` gate of `applyAgentsUpdate`.
    private func observeAgentManager() {
        agentsCancellable = AgentManager.shared.$agents
            .sink { [weak self] latest in
                self?.applyAgentsUpdate(latest)
            }
    }

    private func observeSessionsManager() {
        sessionsCancellable = ChatSessionsManager.shared.$sessions
            .dropFirst()
            .sink { [weak self] _ in
                // `@Published` emits in willSet (see the warning on
                // `applyAgentsUpdate`): during this callback the manager's
                // storage still holds the OLD array, and `refreshSessions()`
                // re-reads that storage. Refreshing synchronously here
                // captured mid-mutation state — after `upsertInMemory`'s
                // remove+insert pair, the LAST emission observed the list
                // with the session removed but not yet re-inserted, so the
                // sidebar latched onto a snapshot missing a live chat until
                // some later refresh happened to run (never, for the quiet
                // auto-title rename). Hop one main-actor turn so the read
                // sees the post-mutation array.
                Task { @MainActor [weak self] in
                    self?.refreshSessions()
                    self?.pruneChatSelection()
                }
            }
    }

    /// Chats deleted elsewhere (another window, sync) leave the selection
    /// quietly.
    private func pruneChatSelection() {
        guard !chatSelection.selectedIds.isEmpty else { return }
        chatSelection.prune(existing: Set(ChatSessionsManager.shared.sessions.map(\.id)))
    }

    /// Reconcile our snapshot with a fresh emission from `AgentManager.$agents`.
    ///
    /// - Active agent missing → fall back to Default via `switchAgent`.
    /// - Otherwise always update the dropdown-facing snapshot (cheap path
    ///   that handles non-active mutations).
    /// - Only when the active agent's `Agent` value changed do we touch the
    ///   token cache, system-prompt cache, and theme — same gating the
    ///   removed `.agentUpdated` observer used to do, now driven by the
    ///   source-of-truth array's `Equatable` diff.
    ///
    /// IMPORTANT: do not read from `AgentManager.shared.agents` (or
    /// `effectiveSystemPrompt`, which routes through it) inside this
    /// method. Combine's `@Published` emits in `willSet`, so during the
    /// sink callback the singleton's storage still holds the OLD array;
    /// only `latest` and the resolved `newActive` are guaranteed fresh.
    private func applyAgentsUpdate(_ latest: [Agent]) {
        let oldActive = cachedActiveAgent
        agents = latest

        guard let newActive = Self.resolvedAgent(agentId, in: latest) else {
            // `switchAgent` updates theme/sessions/config and persists the
            // selection. `agents` was just swapped above, so any re-read
            // inside `switchAgent` sees the fresh list.
            switchAgent(to: Agent.defaultId)
            return
        }

        cachedActiveAgent = newActive
        cachedAgentDisplayName = Self.displayName(for: newActive)

        guard newActive != oldActive else { return }

        // The Default agent's mutable settings live in `ChatConfiguration`
        // and are kept fresh by the `.appConfigurationChanged` observer;
        // here we only refresh the cache for the custom-agent case (using
        // the fresh `newActive`, not the stale singleton).
        if !newActive.isBuiltIn {
            cachedSystemPrompt = newActive.systemPrompt
        }
        // The matching `.agentUpdated` / prompt-shape signal must compare the
        // old preview against this newly published agent. Preserve that
        // baseline across the immediate window-state refresh; otherwise a
        // view redraw can consume the new shape before the detector runs.
        session.invalidateTokenCache(preservingPromptShapeBaseline: true)
    }

    /// Built-in default agent renders its localized display name (the
    /// "Osaurus" brand label, or the user's custom Orchestrator name from
    /// Settings → Orchestrator) so the chat header carries the product
    /// name instead of the internal `"Default"` id; custom agents render
    /// their stored name verbatim.
    private static func displayName(for agent: Agent) -> String {
        agent.displayName
    }

    /// The identity that should head the chat thread / empty state right now.
    var effectiveChatIdentity: ChatThreadIdentity {
        ChatThreadIdentity(
            name: cachedAgentDisplayName,
            mascotId: cachedActiveAgent.avatar,
            customAvatarPath: cachedActiveAgent.customAvatarURL?.path
        )
    }

    private func setupNotificationObservers() {
        notificationObservers.append(
            NotificationCenter.default.addObserver(
                forName: .activeAgentChanged,
                object: nil,
                queue: .main
            ) { [weak self] _ in Task { @MainActor in self?.refreshAgents() } }
        )
        // Conversation import saves sessions from outside any window;
        // refresh so the new rows appear in every open sidebar.
        notificationObservers.append(
            NotificationCenter.default.addObserver(
                forName: .chatSessionsImported,
                object: nil,
                queue: .main
            ) { [weak self] _ in Task { @MainActor in self?.refreshSessions() } }
        )
        // Inline cards / chips ask the window showing their chat to open
        // the File Changes inspector on a specific change set.
        notificationObservers.append(
            NotificationCenter.default.addObserver(
                forName: .fileChangesOpenPanel,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let target = notification.userInfo?["sessionId"] as? String
                let setId = notification.userInfo?["setId"] as? UUID
                Task { @MainActor in
                    guard let self, let target else { return }
                    if self.session.sessionId?.uuidString == target {
                        self.openChangesPanel(focusing: setId)
                    } else {
                        // The sidebar badge selects the chat first; the switch
                        // can land after this (e.g. a pending rename commits).
                        self.pendingChangesPanelRequest = (target, setId, Date())
                    }
                }
            }
        )
                // File history: refresh the toolbar count when the journal
        // records/reverts changes for the session this window shows.
        notificationObservers.append(
            NotificationCenter.default.addObserver(
                forName: .fileChangesDidChange,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let changed = notification.userInfo?["sessionId"] as? String
                Task { @MainActor in
                    guard let self else { return }
                    guard let current = self.session.sessionId?.uuidString,
                        changed == nil || changed == current
                    else { return }
                    self.refreshFileChanges()
                }
            }
        )
        // Note: .chatOverlayActivated intentionally not observed here
        // State is loaded in init(), refreshAll() would cause excessive re-renders
        notificationObservers.append(
            NotificationCenter.default.addObserver(
                forName: .appConfigurationChanged,
                object: nil,
                queue: .main
            ) { [weak self] _ in Task { @MainActor in self?.refreshAgentConfig() } }
        )
        // Follow appearance and zoom changes. refreshTheme() no-ops via its
        // config equality guard when this window's theme is unchanged.
        notificationObservers.append(
            NotificationCenter.default.addObserver(
                forName: .globalThemeChanged,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.refreshTheme() }
            }
        )
        // Note: `.agentUpdated` is intentionally not observed here.
        // `observeAgentManager()` covers active-custom-agent updates by
        // diffing the published `agents` array, and the
        // `.appConfigurationChanged` observer above covers Default-agent
        // updates (whose settings live in `ChatConfiguration`).
    }
}
