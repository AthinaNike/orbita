import Foundation

/// ORBITA shows its own name where Osaurus showed "Osaurus".
///
/// The catalog (`Localizable.xcstrings`) already carries the ORBITA wording
/// for every key it knows. This pass covers the rest: strings that resolve
/// through `L` without a catalog entry fall back to their English key, which
/// still says "Osaurus". Names of Osaurus services that ORBITA does not use
/// (Cloud, Router, Identity, …) keep their name, so nothing suggests ORBITA
/// runs them. Identifiers such as `OsaurusAI` or `osaurus.ai` are untouched:
/// the match needs the bare, capitalized word.
enum OrbitaBranding {
    static let productName = "ORBITA"
    /// The built-in Orchestrator, shown as VEGA.
    static let orchestratorName = "VEGA"

    private static let pattern: NSRegularExpression? = try? NSRegularExpression(
        pattern:
            #"(?<![A-Za-z./-])Osaurus(?![A-Za-z0-9_.-])(?! (?:Cloud|Router|Identity|ID|address|account|Account|Classic|Inc|Workspaces?|Sync))"#
    )

    static func apply(_ text: String) -> String {
        guard text.contains("Osaurus"), let pattern else { return text }
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        return pattern.stringByReplacingMatches(in: text, range: range, withTemplate: productName)
    }
}
