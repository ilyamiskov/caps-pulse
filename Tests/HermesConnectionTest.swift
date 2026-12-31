import Foundation

@main struct HermesConnectionTest {
    static func main() throws {
        let command = HermesHooks.command(executable: URL(fileURLWithPath: "/tmp/Path With Space/CapsPulse"))
        let unrelated: [String: Any] = ["command": "existing-hook", "timeout": 12, "matcher": "terminal"]
        let original: [String: Any] = ["post_tool_call": [unrelated], "pre_tool_call": [["command": "guard-hook", "fail_closed": true]]]
        let merged = try HermesConnection.merge(original, command: command)
        let remerged = try HermesConnection.merge(merged, command: command)
        func canonical(_ value: [String: Any]) throws -> Data {
            try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        }
        let a = try canonical(merged), b = try canonical(remerged)
        precondition(a == b, "reconnecting must be idempotent")
        for event in HermesHooks.events {
            let entries = merged[event] as! [[String: Any]]
            precondition(entries.filter { $0["command"] as? String == command }.count == 1)
        }
        let retained = (merged["post_tool_call"] as! [[String: Any]])[0]
        let existing = try canonical(unrelated), actual = try canonical(retained)
        precondition(existing == actual)
        precondition((merged["pre_tool_call"] as! [[String: Any]])[0]["fail_closed"] as? Bool == true)
        let removed = try HermesConnection.remove(merged, command: command)
        let restored = try canonical(removed), before = try canonical(original)
        precondition(restored == before, "uninstall preserves original hooks")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let allowlist = directory.appendingPathComponent("shell-hooks-allowlist.json")
        let other: [String: Any] = ["event": "pre_tool_call", "command": "existing-guard"]
        try JSONSerialization.data(withJSONObject: ["approvals": [other]]).write(to: allowlist)
        try HermesConnection.grantApprovals(in: directory, command: command, executable: URL(fileURLWithPath: "/tmp/CapsPulse"))
        try HermesConnection.grantApprovals(in: directory, command: command, executable: URL(fileURLWithPath: "/tmp/CapsPulse"))
        precondition(HermesConnection.approved(in: directory, command: command))
        let result = try JSONSerialization.jsonObject(with: Data(contentsOf: allowlist)) as! [String: Any]
        let approvals = result["approvals"] as! [[String: Any]]
        precondition(approvals.count == HermesHooks.events.count + 1)
        let retainedApproval = try canonical(approvals[0]), otherApproval = try canonical(other)
        precondition(retainedApproval == otherApproval)
        // A live gateway may deliver one late event after revocation. It must
        // neither recreate a removed profile's status nor disturb another profile.
        let sessions = directory.appendingPathComponent("sessions")
        func start(profile: String, allowed: Bool) {
            HermesHooks.handle(["hook_event_name": "pre_llm_call", "profile": profile,
                "session_id": "test", "extra": ["turn_id": "turn"]], in: sessions, isAllowed: { allowed })
        }
        start(profile: "one", allowed: true); start(profile: "two", allowed: true)
        HermesHooks.clear(profile: "one", in: sessions)
        start(profile: "one", allowed: false)
        let markers = try FileManager.default.contentsOfDirectory(atPath: sessions.path)
        precondition(!markers.contains { $0.hasPrefix(HermesHooks.markerPrefix(profile: "one")) })
        precondition(!markers.contains(HermesHooks.receiptName(profile: "one")))
        precondition(markers.contains { $0.hasPrefix(HermesHooks.markerPrefix(profile: "two")) })
        precondition(markers.contains(HermesHooks.receiptName(profile: "two")))
        print("Hermes scoped connection, uninstall and late-event regression passed")
    }
}
