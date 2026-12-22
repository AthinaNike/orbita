//
//  WorkflowsView.swift
//  osaurus
//
//  Main window → Workflows. The sidebar lists every workflow, draft and
//  workspace; picking one replaces the page beside it. Home says what is
//  running now. A run's page pushes over a workflow's page; the title
//  bar's back button pops it. With no workflows and no drafts, the New
//  Workflow page is the whole screen and there is no sidebar.
//
//  Workflow files arrive through Import, a drop anywhere on the screen, or
//  a store.osaurus.ai install link, and leave through Share (as a file, or
//  published to the store registry).
//

import Combine
import SwiftUI

/// Republishes only `ChatWindowState.workflowsRouteWillChange`.
@MainActor
final class WorkflowsRouteObserver: ObservableObject {
    private var subscription: AnyCancellable?

    init(_ windowState: ChatWindowState) {
        subscription = windowState.workflowsRouteWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }
}

struct WorkflowsView: View {
    @Environment(\.workflowSharedGrid) var sharedGrid
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    let windowState: ChatWindowState
    @StateObject private var route: WorkflowsRouteObserver
    @ObservedObject var themeManager = ThemeManager.shared
    @ObservedObject var managementState = ManagementStateManager.shared
    @ObservedObject var installed = InstalledWorkflowStore.shared
    @ObservedObject var templates = TemplateStore.shared
    @ObservedObject var agents = AgentManager.shared
    @ObservedObject var drafts = WorkflowDraftStore.shared
    @ObservedObject var runGlances = WorkflowRunGlances.shared
    let sidebar: WorkflowsSidebarColumn?
    /// Read, not observed: it publishes on every step of every run. What
    /// the home shows of runs comes through `runGlances` and views that
    /// observe the store themselves.
    var runs: WorkflowRunStore { WorkflowRunStore.shared }

    var theme: ThemeProtocol { themeManager.currentTheme }

    @State var setupSubject: WorkflowSetupSubject?
    /// A workflow is being added in the background; Home shows it.
    @State private var hasInstalls = !WorkflowInstallCoordinator.shared.jobs.isEmpty
    @State var importText: String?
    @State var renaming: Template?
    @State var renamingInstalled: InstalledWorkflow?
    @State var history: Template?
    @State var preview: Template?
    @State var isDropTargeted = false
    @State var runSheet: RunSheetRequest?
    @State var accessRequest: WorkflowAccessRequest?
    @State var showingConnections = false
    @State var deletingDraft: WorkflowDraft?

    init(windowState: ChatWindowState, sidebar: WorkflowsSidebarColumn? = nil) {
        self.windowState = windowState
        self.sidebar = sidebar
        _route = StateObject(wrappedValue: WorkflowsRouteObserver(windowState))
    }

    struct RunSheetRequest: Identifiable {
        let id = UUID()
        let workflow: InstalledWorkflow
        var prefill: [String: JSONValue]? = nil
    }

    /// Nothing installed, nothing in progress, nothing being added: the New
    /// Workflow page stands in for the home.
    @MainActor
    static func isFirstRun(
        installed: InstalledWorkflowStore, drafts: WorkflowDraftStore, installing: Bool = !WorkflowInstallCoordinator.shared.jobs.isEmpty
    ) -> Bool {
        installed.workflows.isEmpty && drafts.libraryDrafts.isEmpty && !installing
    }

    /// Templates with no workflow installed from them.
    var notSetUp: [Template] {
        templates.allTemplates(kind: .workflow).filter { installed.workflow(templateID: $0.id) == nil }
    }

    /// The sidebar on screen: none on the first-run page.
    private var shownSidebar: WorkflowsSidebarColumn? {
        guard let sidebar, sidebar.mode != .hidden,
            !Self.isFirstRun(
                installed: installed, drafts: drafts,
                installing: hasInstalls)
        else { return nil }
        return sidebar
    }

    var body: some View {
        let shown = shownSidebar
        HStack(spacing: theme.space.s0) {
            if let shown, shown.mode == .docked {
                sidebarView(width: shown.width)
                    .overlay(alignment: .trailing) { shown.resizeHandle }
                    .transition(.move(edge: .leading).combined(with: .opacity))
                    .zIndex(1)
            }
            ZStack {
                page
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .overlay { compactDrawer(shown) }
        .animation(theme.motion.quick, value: shown?.mode)
        .animation(reduceMotion ? theme.motion.quick : theme.motion.standard, value: windowState.workflowsPath)
        .background { if !sharedGrid { theme.surface.canvas } }
        .environment(\.theme, theme)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            TemplateFileExport.loadDroppedFile(
                providers, onText: { importText = $0 },
                onError: { _ = ToastManager.shared.error(L("Import"), message: $0) })
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: theme.radius.large)
                    .strokeBorder(theme.border.focus, style: StrokeStyle(lineWidth: theme.stroke.focus, dash: [8, 6]))
                    .padding(theme.space.s12)
                    .allowsHitTesting(false)
            }
        }
        .onAppear {
            installed.reload()
            templates.reload()
            resumeParkedSetupIfNeeded()
            consumePendingImport()
            consumePendingDetail()
            consumePendingInstall()
        }
        .task { await runs.loadRecentRunsIfNeeded() }
        .onPendingRequest(managementState.$pendingSetupSubject) { resumeParkedSetupIfNeeded() }
        .onPendingRequest(managementState.$pendingTemplateImport) { consumePendingImport() }
        .onPendingRequest(managementState.$pendingWorkflowDetailId) { consumePendingDetail() }
        .onPendingRequest(managementState.$pendingWorkflowInstall) { consumePendingInstall() }
        .onReceive(WorkflowInstallCoordinator.shared.$jobs.map { !$0.isEmpty }.removeDuplicates()) { hasInstalls = $0 }
        .sheet(item: $setupSubject) { subject in
            Group {
                if subject.mode == .install {
                    WorkflowInstallerView(subject: subject, onClose: { setupSubject = nil })
                } else {
                    WorkflowSetupWizardView(subject: subject, onClose: { setupSubject = nil }) { _ in }
                }
            }
            .environment(\.theme, theme)
        }
        .sheet(isPresented: $showingConnections) {
            WorkflowConnectionsSheet(
                onSetUp: { workflow in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { setupSubject = .setup(workflow) }
                },
                onClose: { showingConnections = false })
            .environment(\.theme, theme)
        }
        .sheet(item: $runSheet) { request in
            WorkflowRunInputSheet(
                workflow: request.workflow, windowAgent: windowState.agentId, prefill: request.prefill,
                onStarted: { runID in
                    runSheet = nil
                    reveal(runID, of: request.workflow.id)
                },
                onSetUp: { workflow in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { setupSubject = .setup(workflow) }
                },
                onClose: { runSheet = nil })
            .environment(\.theme, theme)
        }
        .workflowAccessSheet($accessRequest)
        .sheet(
            isPresented: Binding(get: { importText != nil }, set: { if !$0 { importText = nil } })
        ) {
            TemplateImportSheet(
                initialText: importText ?? "",
                expectedKind: .workflow,
                importLabel: "Import and Add",
                onImported: { template, _ in
                    importText = nil
                    DispatchQueue.main.async { afterImport(template) }
                },
                onCancel: { importText = nil }
            )
            .environment(\.theme, theme)
        }
        .sheet(item: $preview) { template in
            WorkflowStarterPreviewSheet(
                template: template, onClose: { preview = nil },
                onAdded: { workflow in
                    preview = nil
                    if let example = template.workflow?.examples.first?.input.objectValue {
                        WorkflowRunLauncher.stagePrefill(example, for: workflow.id)
                    }
                    if windowState.workflowsPath.last == .create { windowState.popWorkflowsPage() }
                    windowState.showWorkflowRun(workflowID: workflow.id, runID: nil, agentId: windowState.agentId)
                })
            .environment(\.theme, theme)
        }
        .sheet(item: $renaming) { template in
            RenameAgentTemplateSheet(template: template, onDone: { renaming = nil })
                .environment(\.theme, theme)
        }
        .sheet(item: $renamingInstalled) { workflow in
            RenameInstalledWorkflowSheet(workflowID: workflow.id, onDone: { renamingInstalled = nil })
                .environment(\.theme, theme)
        }
        .sheet(item: $history) { template in
            TemplateVersionHistorySheet(templateID: template.id, onDone: { history = nil })
                .environment(\.theme, theme)
        }
        .themedAlert(
            L("Delete Draft"),
            isPresented: Binding(get: { deletingDraft != nil }, set: { if !$0 { deletingDraft = nil } }),
            message: L("Delete this unfinished workflow and its test history?"),
            primaryButton: .destructive(L("Delete"), action: {
                if let draft = deletingDraft { drafts.delete(draft.id) }
                deletingDraft = nil
            }),
            secondaryButton: .cancel(L("Cancel")))
    }

    // MARK: - Pages

    private var pushTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .opacity.combined(with: .offset(x: theme.space.s24)),
                removal: .opacity.combined(with: .offset(x: theme.space.s24)))
    }

    @ViewBuilder
    private var page: some View {
        switch windowState.workflowsPath.last {
        case .workflow(let id)?:
            WorkflowDetailPage(
                windowState: windowState,
                workflowID: id,
                onSetUp: { setupSubject = .setup($0) },
                onRun: { play($0) },
                onOpenRun: { runID in
                    windowState.showWorkflowRun(workflowID: id, runID: runID, agentId: windowState.agentId)
                },
                onSeeAllRuns: { windowState.showWorkflowsActivity(.init(workflowID: $0.id)) },
                takeIntent: { windowState.takeWorkflowsAutomationIntent() },
                actionMenu: { detailMenu($0) }
            )
            .id("workflow-\(id)")
            .transition(pushTransition)
        case .run(let workflowID, let runID, let agentId)?:
            WorkflowRunPage(
                windowState: windowState, workflowID: workflowID, runID: runID, agentId: agentId,
                onShowRun: { windowState.showWorkflowRun(workflowID: workflowID, runID: $0, agentId: agentId) },
                onSetUp: { setupSubject = .setup($0) })
            .id("run-\(workflowID)")
            .transition(pushTransition)
        case .create?:
            newWorkflowPage()
                .id("create")
                .transition(pushTransition)
        case .activity?:
            WorkflowsActivityPage(
                windowState: windowState, overview: windowState.workflowsOverview,
                onRun: runOrSetUp,
                onSetUp: { setupSubject = .setup($0) })
            .id("activity")
            .transition(.opacity)
        case nil:
            home
                .transition(.opacity)
        }
    }

    /// The title-bar back button's label for returning to `page`; nil is
    /// the home.
    @MainActor
    static func backTitle(to page: ChatWindowState.WorkflowsPage?, installed: InstalledWorkflowStore = .shared) -> String {
        switch page {
        case .workflow(let id)?: return installed.workflow(id: id)?.name ?? L("Workflow")
        case .run?: return L("Run")
        case .create?: return L("New Workflow")
        case .activity?: return L("Activity")
        case nil: return L("Workflows")
        }
    }

    // MARK: - Sidebar

    private func sidebarView(width: CGFloat) -> some View {
        WorkflowsSidebar(
            windowState: windowState,
            overview: windowState.workflowsOverview,
            width: width,
            selection: windowState.workflowsSidebarSelection,
            workflowMenu: { workflow, label in AnyView(sidebarMenu(workflow, label: label)) },
            onRun: runFromSidebar,
            onDeleteDraft: { deletingDraft = $0 })
    }

    /// A compact window's sidebar: a drawer over the page above a scrim
    /// that closes it. Esc closes it too.
    @ViewBuilder
    private func compactDrawer(_ shown: WorkflowsSidebarColumn?) -> some View {
        ZStack(alignment: .leading) {
            if let shown, shown.mode == .overlay {
                theme.scrimSubtle
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(theme.motion.quick) { windowState.isWorkflowsDrawerPresented = false }
                    }
                    .transition(.opacity)
                sidebarView(width: shown.width)
                    .themeElevation(theme.elevation.overlay)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    /// The workflow page's ⋯: the card's menu with Pin first.
    private func detailMenu(_ workflow: InstalledWorkflow) -> InstalledWorkflowCard {
        var card = installedCard(workflow, detailActionMenu: true)
        card.leadingMenuItems = AnyView(
            Group {
                pinButton(workflow)
            })
        return card
    }

    private func pinButton(_ workflow: InstalledWorkflow) -> some View {
        Button {
            try? installed.setPinned(!workflow.isPinned, id: workflow.id)
        } label: {
            Label(
                workflow.isPinned ? L("Unpin") : L("Pin"),
                systemImage: workflow.isPinned ? "pin.slash" : "pin")
        }
    }

    /// The card's menu on a sidebar row, with Pin and Automate first.
    private func sidebarMenu(_ workflow: InstalledWorkflow, label: AnyView) -> InstalledWorkflowCard {
        var card = installedCard(workflow)
        card.contextMenuLabel = label
        card.leadingMenuItems = AnyView(
            Group {
                pinButton(workflow)
                Button { windowState.selectWorkflowsPage(.workflow(workflow.id), fromSidebar: true) } label: {
                    Label(L("Automate…"), systemImage: "bolt")
                }
            })
        return card
    }

    /// Run from a sidebar row: Set Up first when the workflow can't run
    /// yet.
    private func runFromSidebar(_ row: WorkflowsSidebarModel.Row) {
        switch row.kind {
        case .installed(let id):
            guard let workflow = installed.workflow(id: id) else { return }
            runOrSetUp(workflow)
        }
    }

    @ViewBuilder
    private var home: some View {
        if Self.isFirstRun(
                installed: installed, drafts: drafts,
                installing: hasInstalls) {
            newWorkflowPage()
                .transition(.opacity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    workflowsHome
                        .mainPageColumn(theme)
                }
                .onAppear { scrollHome(proxy, to: windowState.takeWorkflowsHomeScrollTarget()) }
                .onReceive(NotificationCenter.default.publisher(for: .workflowsHomeScroll)) { _ in
                    scrollHome(proxy, to: windowState.takeWorkflowsHomeScrollTarget())
                }
            }
            .transition(.opacity)
            .settingsLandingAnchor("workflows.overview")
        }
    }

    private func scrollHome(_ proxy: ScrollViewProxy, to section: String?) {
        guard let section else { return }
        DispatchQueue.main.async {
            withAnimation(theme.motion.standard) { proxy.scrollTo(section, anchor: .top) }
        }
    }

    /// New Workflow: pushed over the home (the title bar's back returns), or
    /// the whole screen while there are no workflows and no drafts.
    private func newWorkflowPage() -> some View {
        WorkflowCreationLanding(
            windowState: windowState, draft: windowState.workflowCreationSession,
            title: L("What would you like to automate?"),
            starters: notSetUp, starterCard: { templateCard($0) },
            onImport: chooseFile)
            .settingsLandingAnchor("workflows.new")
    }

    /// The large title of a home half, its one primary action, and what
    /// sits beside it.
    func homeTitle<Actions: View>(_ title: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .center, spacing: theme.space.s12) {
            Text(verbatim: title)
                .textStyle(.title)
                .foregroundStyle(theme.text.primary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: theme.space.s12)
            actions()
        }
    }

    // MARK: - Running

    /// Setup when the workflow is not set up, else Play.
    func runOrSetUp(_ workflow: InstalledWorkflow) {
        switch WorkflowRunStarter.runOrSetUp(workflow, windowAgent: windowState.agentId) {
        case .setUp: setupSubject = .setup(workflow)
        case .played(let outcome): handle(outcome, of: workflow)
        }
    }

    /// Play: runs at once when nothing has to be filled in, else asks.
    func play(_ workflow: InstalledWorkflow, checkAccess: Bool = true) {
        handle(WorkflowRunStarter.play(workflow, windowAgent: windowState.agentId, checkAccess: checkAccess), of: workflow)
    }

    private func handle(_ outcome: WorkflowRunStarter.Outcome, of workflow: InstalledWorkflow) {
        switch outcome {
        case .started(let runID): reveal(runID, of: workflow.id)
        case .needsInput, .blocked: runSheet = RunSheetRequest(workflow: workflow)
        case .needsAccess:
            let request = WorkflowAccessRequest.make(workflow) { start in
                accessRequest = nil
                guard start else { return }
                // After the access sheet is down: the run sheet may follow.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { play(workflow, checkAccess: false) }
            }
            accessRequest = request
            if request == nil { play(workflow, checkAccess: false) }
        }
    }

    /// A run just started from here: Home lists it under Running now; a
    /// workflow's page shows it at the top of its runs.
    func reveal(_ runID: UUID, of workflowID: UUID) {
        windowState.workflowsSpotlightRunID = runID
    }

    func openRun(_ run: WorkflowLiveRuns.Summary) {
        windowState.showWorkflowRun(
            workflowID: run.workflowID, runID: run.id, agentId: run.caller.agentID ?? windowState.agentId)
    }

    // MARK: - Cards

    func installedCard(
        _ workflow: InstalledWorkflow, row: WorkflowRowParts? = nil, detailActionMenu: Bool = false,
        onOpen: (() -> Void)? = nil
    ) -> InstalledWorkflowCard {
        let update = installed.availableUpdate(for: workflow)
        return InstalledWorkflowCard(
            workflow: workflow,
            update: update,
            agentCount: agentCount(workflow.id),
            hasHistory: templates.latest(id: workflow.templateID) != nil,
            animationDelay: 0,
            hasAppeared: true,
            openHelp: "Open workflow",
            row: row,
            isDetailActionMenu: detailActionMenu,
            menuButtonSize: .standard,
            onDetails: detailActionMenu ? nil : { windowState.pushWorkflowsPage(.workflow(workflow.id)) },
            onOpen: onOpen ?? { windowState.pushWorkflowsPage(.workflow(workflow.id)) },
            onRun: { play(workflow) },
            onSaveAsFile: { TemplateFileExport.save(workflow.template) },
            onSetUp: { setupSubject = .setup(workflow) },
            onUpdate: { if let update { setupSubject = .update(workflow, to: update) } },
            onEdit: { ArchitectLauncher.edit(workflow, in: windowState) },
            onDesignWidget: { ArchitectLauncher.designWidget(workflow, in: windowState) },
            onVersionHistory: { history = templates.latest(id: workflow.templateID) },
            onToggleOrchestrator: {
                try? installed.setOrchestratorVisible(!workflow.orchestratorVisible, id: workflow.id)
            },
            onRename: { renamingInstalled = workflow },
            onUninstall: {
                if detailActionMenu { windowState.popWorkflowsPage() }
                uninstall(workflow)
            }
        )
    }

    func templateCard(_ template: Template) -> WorkflowTemplateCard {
        WorkflowTemplateCard(
            template: template,
            isBuiltIn: templates.isBuiltIn(template),
            animationDelay: 0,
            hasAppeared: true,
            onOpen: { preview = template },
            onAdd: { preview = template },
            onEdit: { ArchitectLauncher.open(template: template) },
            onSaveAsFile: { TemplateFileExport.save(template) },
            onVersionHistory: { history = template },
            onRename: { renaming = template },
            onDelete: { delete(template) },
            isHomepageCard: true,
            homepageIcon: starterIcon(template),
            isSelected: preview?.id == template.id
        )
    }

    private func starterIcon(_ template: Template) -> String {
        switch template.id.uuidString.lowercased() {
        case "0f5c1a4e-6b7d-4c1a-9a01-000000000103": return "envelope"
        case "0f5c1a4e-6b7d-4c1a-9a01-000000000102": return "list.bullet"
        case "0f5c1a4e-6b7d-4c1a-9a01-000000000101": return "at"
        default: return "flowchart"
        }
    }

    // MARK: - Actions

    func uninstall(_ workflow: InstalledWorkflow) {
        installed.delete(id: workflow.id)
        _ = ToastManager.shared.success(L("Uninstalled \"\(workflow.name)\""))
    }

    func agentCount(_ workflowID: UUID) -> Int {
        agents.agents.filter { $0.settings.enabledWorkflowIDs.contains(workflowID) }.count
    }

    func chooseFile() {
        TemplateFileExport.chooseFile(
            onText: { importText = $0 },
            onError: { _ = ToastManager.shared.error(L("Import"), message: $0) })
    }

    /// Opens a workflow's page requested from Management search.
    private func consumePendingDetail() {
        guard let id = managementState.pendingWorkflowDetailId else { return }
        managementState.pendingWorkflowDetailId = nil
        guard installed.workflow(id: id) != nil else { return }
        windowState.selectWorkflowsPage(.workflow(id))
    }

    private var isSheetOpen: Bool {
        importText != nil || setupSubject != nil || preview != nil || renaming != nil || history != nil
            || runSheet != nil || renamingInstalled != nil || showingConnections
            || accessRequest != nil
    }

    private func closeSheets() {
        importText = nil
        setupSubject = nil
        preview = nil
        renaming = nil
        renamingInstalled = nil
        history = nil
        runSheet = nil
        accessRequest?.notNow()
        accessRequest = nil
        showingConnections = false
    }

    /// An imported file is meant to be used, and the import sheet already
    /// showed what it does: a newer version of an installed workflow offers
    /// its update, a workflow this Mac can run as is is added, and anything
    /// else opens setup on what it still needs.
    private func afterImport(_ template: Template) {
        if let existing = installed.workflow(templateID: template.id) {
            if template.version > existing.templateVersion {
                setupSubject = .update(existing, to: template)
            } else {
                _ = ToastManager.shared.success(L("\"\(template.name)\" is already on this Mac"))
            }
            return
        }
        do {
            if WorkflowStarterPreviewSheet.missingPreferredModels(template).isEmpty,
                let added = try WorkflowStarterPreviewSheet.addDirectly(template)
            {
                Self.toastAdded(added)
                return
            }
        } catch {
            _ = ToastManager.shared.error(L("Import"), message: WorkflowErrorText.text(error))
            return
        }
        var subject = WorkflowSetupSubject.install(template)
        subject.bindings = WorkflowStarterPreviewSheet.startingBindings(template)
        setupSubject = subject
    }

    /// "Added", with Run opening the workflow's run form in the Workflows
    /// window.
    static func toastAdded(_ workflow: InstalledWorkflow) {
        let actionId = "workflow.run.\(workflow.id.uuidString)"
        ToastManager.shared.registerActionHandler(for: actionId) { _ in
            WorkflowRunLauncher.openTab(workflowID: workflow.id)
        }
        ToastManager.shared.action(
            L("Added \"\(workflow.name)\""), message: L("It's ready to run."),
            action: .custom(id: actionId), buttonTitle: L("Run"))
    }

    private func consumePendingImport() {
        guard let pending = managementState.pendingTemplateImport, pending.kind == .workflow else { return }
        managementState.pendingTemplateImport = nil
        guard isSheetOpen else {
            importText = pending.text
            return
        }
        // One sheet at a time: close what is up, then open the import.
        closeSheets()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            importText = pending.text
        }
    }

    func delete(_ template: Template) {
        do {
            try templates.delete(id: template.id)
            _ = ToastManager.shared.success(L("Deleted \"\(template.name)\""))
        } catch {
            _ = ToastManager.shared.error(L("Template"), message: WorkflowErrorText.text(error))
        }
    }

    /// Reopens a background install's installer (its toast's Show, its row
    /// on Home).
    private func consumePendingInstall() {
        guard let templateID = managementState.pendingWorkflowInstall else { return }
        managementState.pendingWorkflowInstall = nil
        guard let job = WorkflowInstallCoordinator.shared.job(forTemplate: templateID) else { return }
        guard isSheetOpen else {
            setupSubject = job.subject
            return
        }
        closeSheets()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { setupSubject = job.subject }
    }

    private func resumeParkedSetupIfNeeded() {
        guard case .workflow(let parked)? = managementState.pendingSetupSubject else { return }
        managementState.pendingSetupSubject = nil
        setupSubject = parked
    }
}
