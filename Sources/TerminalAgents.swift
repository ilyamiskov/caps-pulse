import Foundation

/// Coding agents that run in Terminal or an editor, where there is no window to
/// look at. They run this app with --hook when a turn starts or ends, and each
/// working session is one small marker file.
struct TerminalAgent: Sendable {
    let name: String
    /// Starts the names of its marker files.
    let prefix: String
    /// Its folder in the home folder. Without it, the agent isn't in use.
    let folder: String
    let settingsFile: String
    let arguments: String
    /// Seconds each hook may take.
    let timeouts: [String: Int]

    static let claudeCode = TerminalAgent(
        name: "Claude Code", prefix: "claude", folder: ".claude", settingsFile: "settings.json",
        arguments: "--hook",
        timeouts: ["UserPromptSubmit": 5, "PostToolUse": 5, "PermissionRequest": 5, "Stop": 5,
                   "StopFailure": 5, "Interrupt": 5, "SessionEnd": 5])

    /// Codex allows no more than 3 seconds for the last two.
    static let codex = TerminalAgent(
        name: "Codex", prefix: "codex", folder: ".codex", settingsFile: "hooks.json",
        arguments: "--hook --codex",
        timeouts: ["UserPromptSubmit": 5, "PostToolUse": 5, "PermissionRequest": 5, "Stop": 5,
                   "Interrupt": 2, "SessionEnd": 2])

    /// Cursor loads Claude Code hooks too, but names the events differently and
    /// has no permission or interrupt hook. Native hooks keep Cursor working
    /// when those Claude hooks are turned off.
    static let cursor = TerminalAgent(
        name: "Cursor", prefix: "cursor", folder: ".cursor", settingsFile: "hooks.json",
        arguments: "--hook --cursor",
        timeouts: ["beforeSubmitPrompt": 5, "postToolUse": 5, "stop": 5, "sessionEnd": 5])

    static let all = [claudeCode, codex, cursor]
}

enum TerminalAgents {
    private static let staleAfter: TimeInterval = 15 * 60
    private static let marker = "CapsPulse --hook"

    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    private static var support: URL {
        home.appendingPathComponent("Library/Application Support/Caps Pulse")
    }
    private static var sessions: URL { support.appendingPathComponent("sessions") }

    // MARK: Called by the agents

    static func handleHook() {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        guard let json = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any],
              let event = json["hook_event_name"] as? String else { return }
        // Cursor also runs the Claude Code hooks, and names the events its own way.
        let isCursor = CommandLine.arguments.contains("--cursor") || json["cursor_version"] != nil
        let isCodex = !isCursor && CommandLine.arguments.contains("--codex")
        if isCodex, event == "Stop" { print("{}") }          // Codex expects an answer here
        guard json["agent_id"] == nil,                       // ignore subagents
              let session = (json["session_id"] as? String) ?? (json["conversation_id"] as? String)
        else { return }
        let safe = String(session.filter { $0.isLetter || $0.isNumber || $0 == "-" }.prefix(100))
        guard !safe.isEmpty else { return }
        let prefix = isCursor ? TerminalAgent.cursor.prefix
            : (isCodex ? TerminalAgent.codex.prefix : TerminalAgent.claudeCode.prefix)
        let file = sessions.appendingPathComponent("\(prefix)_\(safe)")

        let state: String
        switch event {
        case "UserPromptSubmit", "PostToolUse", "beforeSubmitPrompt", "postToolUse":
            state = "working"
        case "PermissionRequest": state = "asking"
        case "Stop", "StopFailure": state = "finished"
        case "stop":
            // Cursor reports a stopped turn here. An abort is the user, not a finished answer.
            if json["status"] as? String == "aborted" {
                try? FileManager.default.removeItem(at: file)
                return
            }
            state = "finished"
        case "Interrupt", "SessionEnd", "sessionEnd":
            try? FileManager.default.removeItem(at: file)
            return
        default: return
        }
        try? FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try? Data(state.utf8).write(to: file, options: .atomic)
    }

    // MARK: Called by the menu bar app

    struct Status {
        var working = false
        var asking: [String] = []        // prefixes of agents waiting for an answer
        var finished: [String] = []      // prefixes of agents with an unseen finished turn
    }

    static func status() -> Status {
        var status = Status()
        for (file, state, date) in markers() {
            let age = Date().timeIntervalSince(date)
            let prefix = String(file.lastPathComponent.prefix { $0 != "_" })
            switch state {
            case "asking":
                if age < 3600, !status.asking.contains(prefix) { status.asking.append(prefix) }
            case "finished":
                if !status.finished.contains(prefix) { status.finished.append(prefix) }
            default: if age < staleAfter { status.working = true }
            }
        }
        return status
    }

    /// Called once the user has seen that these agents are done.
    static func clearFinished(_ prefixes: [String]) { clear(prefixes, states: ["finished"]) }

    /// Called when these agents can't be running anymore.
    static func clearWaiting(_ prefixes: [String]) { clear(prefixes, states: ["finished", "asking"]) }

    private static func clear(_ prefixes: [String], states: Set<String>) {
        for (file, state, _) in markers() where states.contains(state) {
            if prefixes.contains(where: { file.lastPathComponent.hasPrefix($0) }) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    /// For starting fresh.
    static func clearAllWaiting() { clearWaiting(TerminalAgent.all.map { $0.prefix }) }

    private static func markers() -> [(URL, String, Date)] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: sessions, includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles)) ?? []
        return files.compactMap { file in
            guard let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate,
                  let data = try? Data(contentsOf: file) else { return nil }
            return (file, String(decoding: data, as: UTF8.self), date)
        }
    }

    // MARK: Connecting

    /// Connects every agent that is in use on this Mac and isn't connected yet.
    static func connectAll() {
        let files = FileManager.default
        // A fixed place for the hooks to find the app, wherever it is.
        let link = support.appendingPathComponent("CapsPulse")
        guard let program = Bundle.main.executablePath else { return }
        try? files.createDirectory(at: support, withIntermediateDirectories: true)
        if (try? files.destinationOfSymbolicLink(atPath: link.path)) != program {
            try? files.removeItem(at: link)
            try? files.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: program))
        }
        for agent in TerminalAgent.all { connect(agent) }
    }

    /// Adds the hooks to the agent's settings and leaves everything else in them
    /// as it is. Settings that can't be understood are not touched.
    private static func connect(_ agent: TerminalAgent) {
        if agent.prefix == TerminalAgent.cursor.prefix {
            connectCursor(agent)
            return
        }
        let files = FileManager.default
        let folder = home.appendingPathComponent(agent.folder)
        var isFolder: ObjCBool = false
        guard files.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else { return }

        let settings = folder.appendingPathComponent(agent.settingsFile)
        var root: [String: Any] = [:]
        if files.fileExists(atPath: settings.path) {
            guard let data = try? Data(contentsOf: settings),
                  !String(decoding: data, as: UTF8.self).contains(marker),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            else { return }
            root = json
            let name = (agent.settingsFile as NSString).deletingPathExtension
            let backup = folder.appendingPathComponent("\(name).before-caps-pulse.json")
            if !files.fileExists(atPath: backup.path) {
                do { try data.write(to: backup) } catch { return }     // no backup, no change
            }
        }
        guard root["hooks"] == nil || root["hooks"] is [String: Any] else { return }
        var hooks = root["hooks"] as? [String: Any] ?? [:]

        let place = "\"$HOME/Library/Application Support/Caps Pulse\""
        let command = "cd \(place) 2>/dev/null && [ -x ./CapsPulse ] && ./CapsPulse \(agent.arguments) || true"
        for (event, timeout) in agent.timeouts {
            guard hooks[event] == nil || hooks[event] is [[String: Any]] else { return }
            var groups = hooks[event] as? [[String: Any]] ?? []
            let hook: [String: Any] = ["type": "command", "command": command, "timeout": timeout]
            groups.append(["hooks": [hook]])
            hooks[event] = groups
        }
        root["hooks"] = hooks
        guard let data = try? JSONSerialization.data(
            withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return }
        // Written through any symlink, so a dotfiles setup stays intact.
        try? data.write(to: settings.resolvingSymlinksInPath(), options: .atomic)
    }

    /// Cursor hooks are a flat list of commands, and the file carries a version.
    private static func connectCursor(_ agent: TerminalAgent) {
        let files = FileManager.default
        let folder = home.appendingPathComponent(agent.folder)
        var isFolder: ObjCBool = false
        guard files.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else { return }

        let settings = folder.appendingPathComponent(agent.settingsFile)
        var root: [String: Any] = [:]
        if files.fileExists(atPath: settings.path) {
            guard let data = try? Data(contentsOf: settings),
                  !String(decoding: data, as: UTF8.self).contains(marker),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            else { return }
            root = json
            let backup = folder.appendingPathComponent("hooks.before-caps-pulse.json")
            if !files.fileExists(atPath: backup.path) {
                do { try data.write(to: backup) } catch { return }
            }
        }
        if root["version"] == nil { root["version"] = 1 }
        guard root["hooks"] == nil || root["hooks"] is [String: Any] else { return }
        var hooks = root["hooks"] as? [String: Any] ?? [:]

        let place = "\"$HOME/Library/Application Support/Caps Pulse\""
        let command = "cd \(place) 2>/dev/null && [ -x ./CapsPulse ] && ./CapsPulse \(agent.arguments) || true"
        for (event, timeout) in agent.timeouts {
            guard hooks[event] == nil || hooks[event] is [[String: Any]] else { return }
            var list = hooks[event] as? [[String: Any]] ?? []
            list.append(["command": command, "timeout": timeout])
            hooks[event] = list
        }
        root["hooks"] = hooks
        guard let data = try? JSONSerialization.data(
            withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return }
        try? data.write(to: settings.resolvingSymlinksInPath(), options: .atomic)
    }
}
