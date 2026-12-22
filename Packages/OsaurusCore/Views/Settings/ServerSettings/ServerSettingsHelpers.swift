//
//  ServerSettingsHelpers.swift
//  osaurus
//
//  Shared SwiftUI helpers for the Server → Settings tab:
//
//  • `ServerSettingsCard` — the card wrapper used by every section.
//    Pulls title + icon from `ServerSettingsSection`.
//  • `OptionalIntField` — `SettingsTextField` for a text input that
//    mirrors an `Optional<Int>` binding.
//

import SwiftUI

// MARK: - Section card

/// Card wrapper used by every Server → Settings section: title, one-line
/// description, then the controls.
struct ServerSettingsCard<Content: View>: View {
    let section: ServerSettingsSection
    let blurb: String
    var spacing: CGFloat = 18
    @ViewBuilder let content: () -> Content

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            header
            content()
        }
        .padding(theme.space.s16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsChrome(.card)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: theme.space.s4) {
            HStack(spacing: theme.space.s10) {
                Image(systemName: section.icon)
                    .glyphSize(.body, weight: .semibold)
                    .foregroundColor(theme.text.link)
                    .frame(width: 20)

                Text(LocalizedStringKey(section.title), bundle: .module)
                    .font(SettingsFont.cardTitle)
                    .foregroundColor(theme.text.primary)

                Spacer(minLength: 0)
            }

            if !blurb.isEmpty {
                Text(LocalizedStringKey(blurb), bundle: .module)
                    .font(SettingsFont.caption)
                    .foregroundColor(theme.text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, theme.space.s32)
            }
        }
    }
}

// MARK: - Optional value text fields

/// `SettingsTextField` wrapper that mirrors a `Binding<Int?>`.
/// Empty input clears the binding; non-numeric input is ignored.
/// `clamp` (optional) caps parsed values to the supplied range.
struct OptionalIntField: View {
    let label: String
    let placeholder: String
    let help: String
    @Binding var value: Int?
    var clamp: ClosedRange<Int>? = nil
    var anchorId: String? = nil

    @State private var text: String = ""
    @State private var initialized: Bool = false

    var body: some View {
        SettingsTextFieldRow(
            label: label,
            text: $text,
            placeholder: placeholder,
            help: help,
            anchorId: anchorId,
            onEditingChanged: { editing in
                if !editing { text = Self.stringValue(value) }
            }
        )
        .onAppear {
            guard !initialized else { return }
            initialized = true
            text = Self.stringValue(value)
        }
        .onChange(of: value) { _, newValue in
            let desired = OptionalIntFieldEditing.reconcile(text, value: newValue, clamp: clamp)
            if text != desired { text = desired }
        }
        .onChange(of: text) { _, _ in commit() }
    }

    private static func stringValue(_ value: Int?) -> String {
        value.map(String.init) ?? ""
    }

    private func commit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            if value != nil { value = nil }
            return
        }
        guard let parsed = Int(trimmed) else { return }
        let final: Int = {
            guard let clamp else { return parsed }
            return min(max(parsed, clamp.lowerBound), clamp.upperBound)
        }()
        if value != final { value = final }
    }
}

/// Binding echoes must not replace a partially typed number with its clamped
/// value. The binding remains valid immediately (including Save while focused);
/// leaving the field canonicalizes the display. A different external value still
/// replaces the draft.
enum OptionalIntFieldEditing {
    static func reconcile(_ text: String, value: Int?, clamp: ClosedRange<Int>?) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty, value == nil { return text }
        if let parsed = Int(trimmed) {
            let resolved = clamp.map { min(max(parsed, $0.lowerBound), $0.upperBound) } ?? parsed
            if resolved == value { return text }
        }
        return value.map(String.init) ?? ""
    }
}
