import Foundation

/// Display-only snapshot. Values come from the app settings, never from UI examples.
/// Unknown provider defaults stay unknown; this type never writes settings or requests.
struct AgentGenerationInheritedValues {
    struct Value: Equatable {
        var text: String
        var source: String
        var customText: String?
    }
    var fields: [AgentGenerationField: Value] = [:]

    subscript(_ field: AgentGenerationField) -> Value {
        fields[field] ?? Value(text: "Default", source: "", customText: nil)
    }

    static func resolve(
        appTopP: Float?
    ) -> Self {
        var result = Self()
        result.fields[.stop] = .init(text: "No additional stop strings", source: "", customText: "[]")
        result.fields[.templateKwargs] = .init(text: "No additional parameters", source: "", customText: "{}")
        // App-level Top P is sent to remote providers too; it is known even when
        // that provider's own defaults are not.
        if let appTopP {
            result.fields[.topP] = .init(text: String(appTopP), source: "App", customText: String(appTopP))
        }
        return result
    }
}
