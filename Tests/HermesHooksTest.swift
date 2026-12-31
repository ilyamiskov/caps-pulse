import Foundation

// Run with: swiftc Sources/HermesHooks.swift Tests/HermesHooksTest.swift -o /tmp/caps-pulse-hermes-test && /tmp/caps-pulse-hermes-test
@main struct HermesHooksTest {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        func event(_ name:String, session:String="one", profile:String="default", extra:[String:Any]=[:]) {
            HermesHooks.handle(["hook_event_name":name,"session_id":session,"profile":profile,"extra":extra],in:directory)
        }
        func states() throws -> [String] {
            try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)
                .map { try String(contentsOf:$0,encoding:.utf8) }.sorted()
        }
        func expect(_ expected:[String]) throws { let actual=try states(); precondition(actual==expected.sorted(), "\(actual) != \(expected)") }
        let turn = ["turn_id":"first"]
        event("pre_llm_call",extra:turn)
        event("pre_llm_call",profile:"other",extra:turn)
        try expect(["working","working"])
        event("post_tool_call",extra:turn)
        event("on_human_input_request",extra:["kind":"approval","request_id":"request-one"])
        event("on_human_input_request",extra:["kind":"clarify","request_id":"request-two"])
        try expect(["asking","asking","working","working"])
        event("on_human_input_resolved",extra:["kind":"approval","request_id":"request-one"])
        try expect(["asking","working","working"])
        event("on_session_end",extra:["turn_id":"first","completed":true,"interrupted":false])
        try expect(["finished","working"])
        event("on_session_finalize")
        try expect(["finished","working"])
        event("post_tool_call",extra:turn)
        try expect(["finished","working"])
        event("pre_llm_call",extra:["turn_id":"second"])
        event("on_session_end",extra:["turn_id":"first","completed":true,"interrupted":false])
        try expect(["working","working"])
        event("post_compaction",session:"rotated",extra:["old_session_id":"one"])
        event("on_session_end",session:"rotated",extra:["turn_id":"second","completed":false,"interrupted":true])
        try expect(["working"])
        event("on_session_delete",profile:"other")
        try expect([])
        let config=HermesHooks.configuration(executable:URL(fileURLWithPath:"/tmp/Path With Space/CapsPulse"))
        precondition(config.contains("' /tmp") == false && config.contains("'/tmp/Path With Space/CapsPulse' --hook --hermes"))
        print("Hermes lifecycle fixture passed")
    }
}
