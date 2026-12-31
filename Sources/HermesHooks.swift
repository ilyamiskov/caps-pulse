import CryptoKit
import Foundation
import Darwin

/// Hermes emits JSON on stdin for opt-in shell hooks. Keep only opaque session
/// keys and states; never persist the prompt, model, conversation or tool input.
enum HermesHooks {
    static let events = [
        "pre_llm_call", "pre_api_request", "post_tool_call", "on_session_end",
        "on_session_finalize", "on_session_reset", "on_session_delete", "post_compaction",
        "on_human_input_request", "on_human_input_resolved"
    ]

    /// Hermes executes argv directly (not through a shell), so quote the
    /// installed executable path, not a shell expression or environment variable.
    static func command(executable: URL) -> String {
        "'" + executable.path.replacingOccurrences(of: "'", with: "'\\''") + "' --hook --hermes"
    }

    static func configuration(executable: URL) -> String {
        let path = command(executable: executable)
        let command = "\"" + path.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
        return (["hooks:"] + events.flatMap { event in
            ["  \(event):", "    - command: \(command)", "      timeout: 5"]
        }).joined(separator: "\n") + "\n"
    }

    private static func key(_ fields: [String]) -> String {
        // Length-prefix to avoid ambiguous concatenation, and hash because
        // Hermes session identifiers can contain underscores or routing data.
        let data = fields.map { "\($0.utf8.count):\($0)" }.joined()
        return SHA256.hash(data: Data(data.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func markerPrefix(profile: String) -> String { "hermes_" + key([profile]) + "-" }
    static func receiptName(profile: String) -> String { ".hermes-hook-received-" + key([profile]) }

    /// Uninstall immediately clears only this profile's signals and receipt.
    static func clear(profile: String, in directory: URL, clearLegacy: Bool = false) {
        let files = FileManager.default
        guard files.fileExists(atPath: directory.path) else { return }
        let lock = open(directory.appendingPathComponent(".hermes-lock").path, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { return }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { return }
        defer { flock(lock, LOCK_UN) }
        for file in (try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] {
            let name = file.lastPathComponent
            if name.hasPrefix(markerPrefix(profile: profile)) || name == receiptName(profile: profile)
                || (clearLegacy && (name.hasPrefix("hermes_") || name.hasPrefix(".hermes-hook-received"))) {
                try? files.removeItem(at: file)
            }
        }
    }

    static func handle(_ json: [String: Any], in directory: URL, isAllowed: () -> Bool = { true }) {
        guard let event = json["hook_event_name"] as? String, events.contains(event),
              let session = json["session_id"] as? String, !session.isEmpty,
              let profile = json["profile"] as? String, !profile.isEmpty else { return }
        let extra = json["extra"] as? [String: Any] ?? [:]
        let prefix = markerPrefix(profile: profile) + key([session]) + "-"
        let files = FileManager.default
        try? files.createDirectory(at: directory, withIntermediateDirectories: true)
        // A process may deliver overlapping tool or human-input events. Keep
        // marker updates serialized without retaining messages or turn metadata.
        let lock = open(directory.appendingPathComponent(".hermes-lock").path, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { return }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { return }
        defer { flock(lock, LOCK_UN) }
        // Hermes can take one reconciliation interval to unregister a revoked
        // hook. Check consent under the marker lock so late events cannot relight it.
        guard isAllowed() else { return }
        func entries(_ prefix: String) -> [URL] {
            ((try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent.hasPrefix(prefix) }
        }
        func write(_ state: String, to file: URL) {
            try? Data(state.utf8).write(to: file, options: .atomic)
        }
        // This receipt is deliberately separate from the transient session markers.
        // It proves a hook reached us at least once, never that current consent is valid.
        let receipt=directory.appendingPathComponent(receiptName(profile: profile))
        if !files.fileExists(atPath:receipt.path) { write("received",to:receipt) }
        func remove(_ file: URL) { try? files.removeItem(at: file) }
        func state(_ file: URL) -> String? { try? String(contentsOf: file, encoding: .utf8) }
        let turnID = extra["turn_id"] as? String ?? ""
        let turn = directory.appendingPathComponent(prefix + "turn-" + key([turnID]))
        let active = entries(prefix + "turn-").first { state($0) == "working" }
        // Turn IDs are present on current Hermes start/end hooks. Older versions
        // without them still use the session marker; heartbeat hooks may omit them.
        let matching = turnID.isEmpty ? active : (state(turn) == "working" ? turn : nil)
        func clearPrompts() { entries(prefix + "prompt-").forEach(remove) }
        switch event {
        case "pre_llm_call":
            entries(prefix).forEach(remove)
            write("working", to: turn)
        case "pre_api_request", "post_tool_call":
            // A late heartbeat must never resurrect a completed/interrupted turn.
            if let matching { write("working", to: matching) }
        case "on_human_input_request", "on_human_input_resolved":
            guard let request = extra["request_id"] as? String, !request.isEmpty,
                  let kind = extra["kind"] as? String, ["approval", "clarify", "sudo"].contains(kind) else { return }
            let marker = directory.appendingPathComponent(prefix + "prompt-" + key([request]))
            if event == "on_human_input_request" {
                // Only a real blocking human prompt, not automatic Smart approval.
                if matching != nil { write("asking", to: marker) }
            } else {
                remove(marker)
                if let matching { write("working", to: matching) }
            }
        case "on_session_end":
            // Ignore an end event from an older turn after a newer one starts.
            guard let matching else { return }
            clearPrompts()
            if extra["completed"] as? Bool == true && extra["interrupted"] as? Bool == false && extra["failed"] as? Bool != true {
                write("finished", to: matching)
            } else { remove(matching) }
        case "on_session_finalize":
            // A normal one-shot CLI exit can immediately follow a completed
            // turn. Preserve its unread completion; remove only active work.
            entries(prefix).filter { state($0) != "finished" }.forEach(remove)
        case "on_session_reset", "on_session_delete":
            entries(prefix).forEach(remove)
        case "post_compaction":
            // Hermes can rotate a session ID during context compression.
            guard let old=extra["old_session_id"] as? String,!old.isEmpty,old != session else{return}
            let oldPrefix = markerPrefix(profile: profile) + key([old]) + "-"
            for file in entries(oldPrefix) where state(file) == "working" || state(file) == "asking" {
                let name = prefix + String(file.lastPathComponent.dropFirst(oldPrefix.count))
                let target=directory.appendingPathComponent(name)
                if !files.fileExists(atPath:target.path) { try? files.moveItem(at:file,to:target) }
            }
        default: break
        }
    }
}
