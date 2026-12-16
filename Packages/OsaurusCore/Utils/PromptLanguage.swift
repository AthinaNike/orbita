import Foundation

/// The language ORBITA's own model-facing prompts are written in.
///
/// The orchestrator (VEGA) persona and its Team section follow the language
/// the app's interface resolves to, so an Italian interface talks to the
/// model in Italian too. Tool names, argument names and ids stay identical
/// in every language; only the prose changes.
public enum PromptLanguage {
    /// True when the package's string catalog resolves to Italian, the same
    /// rule `L` follows for the interface.
    public static var isItalian: Bool {
        Bundle.module.preferredLocalizations.first?.hasPrefix("it") == true
    }
}
