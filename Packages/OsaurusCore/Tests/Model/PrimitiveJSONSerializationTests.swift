import Foundation
import Testing

@testable import OsaurusCore

struct PrimitiveJSONSerializationTests {

    @Test func sandboxNullParameterIsEncodedWithoutCrashing() {
        let spec = SandboxToolSpec(id: "probe", description: "probe", run: "true")
        let tool = SandboxPluginTool(spec: spec, plugin: SandboxPlugin(name: "probe", description: "probe"))
        let env = tool.buildParamVars(from: ["optional": NSNull(), "nested": ["value": NSNull()]])
        #expect(env["PARAM_OPTIONAL"] == "null")
        #expect(env["PARAM_NESTED"] == #"{"value":null}"#)
    }
}
