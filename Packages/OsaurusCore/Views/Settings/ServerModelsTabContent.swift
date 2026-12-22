//
//  ServerModelsTabContent.swift
//  osaurus
//
//  Server > Models: choose which models the API lists on /models and /tags.
//  Apple's on-device model is listed by default; provider models are hidden
//  until the user opts them in.
//

import SwiftUI

// MARK: - Row model

private struct ExposureModelRow: Identifiable, Equatable {
    /// The id exactly as the API lists it ("foundation", or the
    /// provider-prefixed id). Also the exposure-override key.
    let id: String
    let title: String
    let subtitle: String
    let kind: ModelExposureKind

    func matches(_ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        return id.localizedCaseInsensitiveContains(query)
            || title.localizedCaseInsensitiveContains(query)
            || subtitle.localizedCaseInsensitiveContains(query)
    }
}

private struct RemoteProviderGroup: Identifiable, Equatable {
    let id: UUID
    let name: String
    let rows: [ExposureModelRow]
}

// MARK: - Tab content

struct ServerModelsTabContent: View {
    @ObservedObject private var themeManager = ThemeManager.shared

    let searchText: String

    @State private var localRows: [ExposureModelRow] = []
    /// Snapshot of connected remote providers and their models. Never computed
    /// inside `body`: the manager publishes while it answers.
    @State private var remoteGroups: [RemoteProviderGroup] = []
    /// Resolved exposure values for every toggled row, seeded lazily from the
    /// store so bindings stay cheap.
    @State private var exposedState: [String: Bool] = [:]

    private var theme: any ThemeProtocol { themeManager.currentTheme }

    var body: some View {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let filteredLocal = localRows.filter { $0.matches(query) }
        let groups = remoteGroups
        let filteredGroups: [(group: RemoteProviderGroup, rows: [ExposureModelRow])] =
            groups.compactMap { group in
                let rows = group.rows.filter { $0.matches(query) }
                return rows.isEmpty && !query.isEmpty ? nil : (group, rows)
            }

        ScrollView {
            LazyVStack(alignment: .leading, spacing: theme.settingsSectionGap) {
                introBanner

                // Apple's on-device model
                if !filteredLocal.isEmpty {
                    ModelExposureSection(
                        title: L("On this Mac"),
                        icon: "internaldrive",
                        exposedCount: exposedCount(in: localRows),
                        totalCount: localRows.count,
                        bulkAction: { exposed in setAll(localRows, exposed: exposed) }
                    ) {
                        ForEach(filteredLocal) { row in
                            exposureToggleRow(row)
                        }
                    }
                }

                providerModelsHeader

                if groups.isEmpty {
                    ModelExposureSection(
                        title: L("Provider Models"),
                        icon: "cloud",
                        exposedCount: nil,
                        totalCount: nil,
                        bulkAction: nil
                    ) {
                        SettingsEmptyState(
                            inline: "antenna.radiowaves.left.and.right",
                            title: "No providers connected",
                            hint: "Models from Ollama, LM Studio and your other providers appear here once connected."
                        )
                    }
                } else {
                    ForEach(filteredGroups, id: \.group.id) { entry in
                        ModelExposureSection(
                            title: entry.group.name,
                            icon: "cloud",
                            exposedCount: exposedCount(in: entry.group.rows),
                            totalCount: entry.group.rows.count,
                            bulkAction: { exposed in setAll(entry.group.rows, exposed: exposed) }
                        ) {
                            if entry.rows.isEmpty {
                                SettingsEmptyState(inline: "magnifyingglass", title: "No models match your search.")
                            } else {
                                ForEach(entry.rows) { row in
                                    exposureToggleRow(row)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.vertical, theme.space.s24)
            .settingsPageColumn()
        }
        .task {
            reloadRemoteGroups()
            loadLocalRows()
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .remoteProviderModelsChanged)
                .receive(on: DispatchQueue.main)
        ) { _ in
            reloadRemoteGroups()
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .remoteProviderStatusChanged)
                .receive(on: DispatchQueue.main)
        ) { _ in
            reloadRemoteGroups()
        }
    }

    // MARK: - Subviews

    private var introBanner: some View {
        HStack(alignment: .top, spacing: theme.space.s8) {
            Image(systemName: "list.bullet.rectangle")
                .glyphSize(.label, weight: .medium)
                .foregroundColor(theme.text.link)
                .padding(.top, theme.space.s2)

            VStack(alignment: .leading, spacing: theme.space.s4) {
                Text(L("Choose which models the API lists"))
                    .catalogTypography(.heading, theme: theme, fallback: SettingsFont.sectionTitle)
                    .foregroundColor(theme.text.primary)
                Text(
                    L(
                        "Controls the models returned by /models and /tags. Hidden models can still be used by requesting them directly. Changes apply immediately."
                    )
                )
                .componentInspectionText(47, role: .caption, fallback: .caption, theme: theme)
                .foregroundColor(theme.text.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, theme.space.s12).padding(.vertical, theme.space.s12)
        .settingsChrome(.selected)
    }

    private var providerModelsHeader: some View {
        VStack(alignment: .leading, spacing: theme.space.s2) {
            Text(L("Provider Models"))
                .catalogTypography(.heading, theme: theme, fallback: SettingsFont.sectionTitle)
                .foregroundColor(theme.text.primary)
            Text(L("Hidden by default. Turn on the ones you want the API to list."))
                .catalogTypography(.body, theme: theme, fallback: SettingsFont.rowDescription)
                .foregroundColor(theme.text.tertiary)
        }
        .padding(.top, theme.space.s4)
    }

    private func exposureToggleRow(_ row: ExposureModelRow) -> some View {
        SettingsToggle(
            title: row.title,
            description: row.subtitle == row.title ? "" : row.subtitle,
            verbatim: true,
            isOn: exposureBinding(for: row)
        )
    }

    // MARK: - State

    private func isExposed(_ row: ExposureModelRow) -> Bool {
        exposedState[row.id] ?? ModelExposureStore.shared.isExposed(id: row.id, kind: row.kind)
    }

    private func exposureBinding(for row: ExposureModelRow) -> Binding<Bool> {
        Binding(
            get: { isExposed(row) },
            set: { newValue in
                ModelExposureStore.shared.setExposed(newValue, id: row.id, kind: row.kind)
                exposedState[row.id] = newValue
            }
        )
    }

    private func exposedCount(in rows: [ExposureModelRow]) -> Int {
        rows.count(where: { isExposed($0) })
    }

    private func setAll(_ rows: [ExposureModelRow], exposed: Bool) {
        guard let kind = rows.first?.kind else { return }
        ModelExposureStore.shared.setExposed(exposed, ids: rows.map(\.id), kind: kind)
        for row in rows {
            exposedState[row.id] = exposed
        }
    }

    // MARK: - Loading

    private func reloadRemoteGroups() {
        let groups = RemoteProviderManager.shared.cachedAvailableModels().map { entry in
            RemoteProviderGroup(
                id: entry.providerId,
                name: entry.providerName,
                rows: entry.models.map { prefixedId in
                    ExposureModelRow(
                        id: prefixedId,
                        title: Self.unprefixedRemoteId(prefixedId, providerName: entry.providerName),
                        subtitle: prefixedId,
                        kind: .remote
                    )
                }
            )
        }
        if groups != remoteGroups {
            remoteGroups = groups
        }
    }

    private func loadLocalRows() {
        guard FoundationModelService.isDefaultModelAvailable() else { return }
        localRows = [
            ExposureModelRow(
                id: "foundation",
                title: "foundation",
                subtitle: L("Apple Foundation Model"),
                kind: .local
            )
        ]
    }

    // MARK: - Helpers

    /// Strips the provider prefix from a prefixed remote id, using the same
    /// slug rule as `RemoteProviderManager` ("Osaurus" -> "osaurus/").
    private static func unprefixedRemoteId(_ prefixedId: String, providerName: String) -> String {
        let prefix =
            providerName
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: "/", with: "-") + "/"
        guard prefixedId.hasPrefix(prefix) else { return prefixedId }
        return String(prefixedId.dropFirst(prefix.count))
    }
}

// MARK: - Section card

private struct ModelExposureSection<Content: View>: View {
    @ObservedObject private var themeManager = ThemeManager.shared

    let title: String
    let icon: String
    let exposedCount: Int?
    let totalCount: Int?
    /// When non-nil, renders "Expose all" / "Hide all" header actions.
    let bulkAction: ((Bool) -> Void)?
    @ViewBuilder let content: () -> Content

    private var theme: any ThemeProtocol { themeManager.currentTheme }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space.s12) {
            HStack(spacing: theme.space.s8) {
                Image(systemName: icon)
                    .glyphSize(.caption, weight: .semibold)
                    .foregroundColor(theme.text.link)

                Text(title)
                    .catalogTypography(.label, theme: theme, fallback: SettingsFont.compactLabel)
                    .foregroundColor(theme.text.secondary)

                if let exposedCount, let totalCount, totalCount > 0 {
                    StatusChip(L("\(exposedCount) of \(totalCount) exposed"))
                }

                Spacer()

                if let bulkAction {
                    HStack(spacing: theme.space.s6) {
                        bulkButton(L("Expose all")) { bulkAction(true) }
                        bulkButton(L("Hide all")) { bulkAction(false) }
                    }
                }
            }

            LazyVStack(alignment: .leading, spacing: theme.space.s8) {
                content()
            }
        }
        .padding(.horizontal, theme.space.s16).padding(.vertical, theme.space.s16)
        .settingsChrome(.card)
    }

    private func bulkButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
        }
        .assignedSettingsButtonStyle(.secondary, size: .compact)
    }
}
