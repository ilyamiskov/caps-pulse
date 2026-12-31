import Foundation
import Darwin

/// Use Hermes' config CLI and its documented per-event manual allowlist. Only
/// install and approve our exact command after an explicit user confirmation.
enum HermesConnection {
    enum Failure: LocalizedError {
        case unavailable, invalidConfiguration, changed, failed, wrongProfile, approvalFailed
        var errorDescription: String? {
            switch self {
            case .unavailable: "Hermes CLI was not found. Use the manual configuration instead."
            case .invalidConfiguration: "Hermes returned an unsupported hook configuration. Nothing was overwritten."
            case .changed: "Hermes hooks changed during setup. Try again."
            case .failed: "Hermes could not complete setup. Check your configuration or use the manual steps."
            case .wrongProfile: "Hermes returned a different profile. Nothing was changed."
            case .approvalFailed: "Hermes could not save the Caps Pulse hook approvals. No other hooks were approved."
            }
        }
    }

    static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    static var profiles: [String] {
        let directory = home.appendingPathComponent(".hermes/profiles")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return ["default"] + names.filter {
            $0 != "default" && !$0.hasPrefix(".") &&
            $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } &&
            FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).appendingPathComponent("config.yaml").path)
        }.sorted()
    }

    static var executable: URL? {
        [home.appendingPathComponent(".local/bin/hermes"), home.appendingPathComponent("bin/hermes"),
         URL(fileURLWithPath: "/opt/homebrew/bin/hermes"), URL(fileURLWithPath: "/usr/local/bin/hermes")]
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Retain other events, arbitrary existing hook options and the original order.
    /// Never duplicate our exact command, or replace another hook.
    static func merge(_ original: [String: Any], command: String) throws -> [String: Any] {
        var result = original
        for event in HermesHooks.events {
            guard original[event] == nil || original[event] is [[String: Any]] else {
                throw Failure.invalidConfiguration
            }
            var entries = original[event] as? [[String: Any]] ?? []
            if !entries.contains(where: { $0["command"] as? String == command }) {
                entries.append(["command": command, "timeout": 5])
            }
            result[event] = entries
        }
        return result
    }

    static func remove(_ original: [String: Any], command: String) throws -> [String: Any] {
        var result = original
        for event in HermesHooks.events {
            guard original[event] == nil || original[event] is [[String: Any]] else {
                throw Failure.invalidConfiguration
            }
            guard let entries = original[event] as? [[String: Any]] else { continue }
            let remaining = entries.filter { $0["command"] as? String != command }
            if remaining.isEmpty { result.removeValue(forKey: event) }
            else { result[event] = remaining }
        }
        return result
    }

    private static func profileDirectory(_ profile: String) -> URL {
        profile == "default" ? home.appendingPathComponent(".hermes") :
            home.appendingPathComponent(".hermes/profiles").appendingPathComponent(profile)
    }

    /// The documented allowlist is scoped to the chosen profile, event and exact
    /// command. Use the same sibling flock and atomic replacement as Hermes.
    /// Never set hooks_auto_accept, HERMES_ACCEPT_HOOKS, or --accept-hooks.
    static func grantApprovals(in directory: URL, command: String, executable: URL) throws {
        let path = directory.appendingPathComponent("shell-hooks-allowlist.json")
        let lockURL = directory.appendingPathComponent("shell-hooks-allowlist.json.lock")
        let fd = open(lockURL.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Failure.approvalFailed }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw Failure.approvalFailed }
        defer { flock(fd, LOCK_UN) }
        let files = FileManager.default
        var root: [String: Any] = ["approvals": []]
        if files.fileExists(atPath: path.path) {
            let attrs = try files.attributesOfItem(atPath: path.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular,
                  let existing = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: Any],
                  existing["approvals"] is [[String: Any]] else { throw Failure.approvalFailed }
            root = existing
        }
        var entries = root["approvals"] as! [[String: Any]]
        let now = ISO8601DateFormatter().string(from: Date())
        let mtime = try? executable.resolvingSymlinksInPath().resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        for event in HermesHooks.events {
            if entries.contains(where: { $0["event"] as? String == event && $0["command"] as? String == command }) { continue }
            var entry: [String: Any] = ["event": event, "command": command, "approved_at": now]
            if let mtime { entry["script_mtime_at_approval"] = ISO8601DateFormatter().string(from: mtime) }
            entries.append(entry)
        }
        root["approvals"] = entries
        let data = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
        let temp = directory.appendingPathComponent(".caps-pulse-approval-" + UUID().uuidString)
        guard files.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw Failure.approvalFailed
        }
        defer { try? files.removeItem(at: temp) }
        guard rename(temp.path, path.path) == 0 else { throw Failure.approvalFailed }
    }

    static func approved(in directory: URL, command: String) -> Bool {
        let path = directory.appendingPathComponent("shell-hooks-allowlist.json")
        guard let data = try? Data(contentsOf: path),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["approvals"] as? [[String: Any]] else { return false }
        return HermesHooks.events.allSatisfy { event in
            entries.contains { $0["event"] as? String == event && $0["command"] as? String == command }
        }
    }

    /// Run only the installed Hermes binary, with bounded runtime. The shell
    /// hook contents are never logged or displayed to the user.
    private static func run(_ executable: URL, profile: String, _ args: [String]) throws -> Data {
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--profile", profile] + args
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "HERMES_HOME")
        environment.removeValue(forKey: "HERMES_PROFILE")
        environment.removeValue(forKey: "HERMES_ACCEPT_HOOKS")
        environment["NO_COLOR"] = "1"
        process.environment = environment
        try process.run()
        // Retain the process only until its bounded work ends.
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 20, execute: timeout)
        defer { timeout.cancel() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, data.count < 1_048_576 else { throw Failure.failed }
        return data
    }

    private static func changeConfiguration(profile: String, hookExecutable: URL, installing: Bool) throws {
        guard profiles.contains(profile), let cli = executable else { throw Failure.unavailable }
        let expected = profileDirectory(profile).appendingPathComponent("config.yaml").resolvingSymlinksInPath()
        let output = try run(cli, profile: profile, ["config", "path"])
        let path = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard URL(fileURLWithPath: path).resolvingSymlinksInPath() == expected else { throw Failure.wrongProfile }
        func read() throws -> [String: Any] {
            let data = try run(cli, profile: profile, ["config", "get", "hooks", "--json", "--raw"])
            guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw Failure.invalidConfiguration
            }
            return value
        }
        func encode(_ value: [String: Any]) throws -> Data {
            try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
        }
        let existing = try read()
        let original = try encode(existing)
        let command = HermesHooks.command(executable: hookExecutable)
        let updated = try installing ? merge(existing, command: command) : remove(existing, command: command)
        let merged = try encode(updated)
        // Re-read before writing to avoid overwriting a change made during setup.
        guard try encode(read()) == original else { throw Failure.changed }
        if merged != original {
            if installing {
                _ = try run(cli, profile: profile, ["config", "set", "hooks", String(decoding: merged, as: UTF8.self)])
            } else if updated.isEmpty {
                // Hermes deliberately rejects replacing a populated section
                // with an empty literal. Its explicit unset command removes it.
                _ = try run(cli, profile: profile, ["config", "unset", "hooks"])
            } else {
                // Unset individual empty events, retaining other events and
                // other hooks in the same event. No unrelated key is rewritten.
                for event in HermesHooks.events {
                    guard let before = existing[event] as? [[String: Any]],
                          before.contains(where: { $0["command"] as? String == command }) else { continue }
                    if let remaining = updated[event] {
                        let data = try JSONSerialization.data(withJSONObject: remaining, options: [.sortedKeys, .withoutEscapingSlashes])
                        _ = try run(cli, profile: profile, ["config", "set", "hooks." + event, String(decoding: data, as: UTF8.self)])
                    } else {
                        _ = try run(cli, profile: profile, ["config", "unset", "hooks." + event])
                    }
                }
            }
        }
        guard try encode(read()) == merged else { throw Failure.changed }
    }

    /// The caller must obtain explicit consent for the selected profile first.
    static func connect(profile: String, hookExecutable: URL) throws {
        try changeConfiguration(profile: profile, hookExecutable: hookExecutable, installing: true)
        try grantApprovals(in: profileDirectory(profile), command: HermesHooks.command(executable: hookExecutable),
                           executable: hookExecutable)
        guard isApproved(profile: profile, hookExecutable: hookExecutable) else { throw Failure.approvalFailed }
    }

    static func isApproved(profile: String, hookExecutable: URL) -> Bool {
        guard profiles.contains(profile) else { return false }
        return approved(in: profileDirectory(profile), command: HermesHooks.command(executable: hookExecutable))
    }

    static func disconnect(profile: String, hookExecutable: URL) throws {
        guard let cli = executable else { throw Failure.unavailable }
        try changeConfiguration(profile: profile, hookExecutable: hookExecutable, installing: false)
        _ = try run(cli, profile: profile, ["hooks", "revoke", HermesHooks.command(executable: hookExecutable)])
        let path = profileDirectory(profile).appendingPathComponent("shell-hooks-allowlist.json")
        if FileManager.default.fileExists(atPath: path.path) {
            guard let root = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: Any],
                  let entries = root["approvals"] as? [[String: Any]],
                  !entries.contains(where: { $0["command"] as? String == HermesHooks.command(executable: hookExecutable) })
            else { throw Failure.approvalFailed }
        }
    }
}
