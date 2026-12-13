import Foundation

/// The words a widget's author typed into its definition (titles, labels,
/// empty-state lines, plural forms), shown in the interface language.
///
/// Built-in workflows ship their widgets in English; the string catalog
/// carries their translations, so an Italian interface shows Italian
/// widgets, including on workflows installed before the translation
/// existed. Text with no catalog entry, such as a widget the user or the
/// Architect wrote, comes back unchanged. Values a widget reads from a run
/// (`@path`, `@call`) never pass through here.
enum WidgetCopy {
    static func localized(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.contains(where: \.isLetter) else { return text }
        return LCached(text)
    }
}
