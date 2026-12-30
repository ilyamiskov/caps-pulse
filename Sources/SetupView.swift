import ApplicationServices
import SwiftUI

/// Whether Caps Pulse can see an app.
enum Access: Sendable {
    case notInstalled, missing, connected

    /// Works for closed apps too, because it asks macOS what you allowed.
    static func check(_ agent: Agent) -> Access {
        let running = agent.running
        guard let place = agent.location else { return .notInstalled }
        let identifier = running.first?.bundleIdentifier ?? Bundle(url: place)?.bundleIdentifier
        if let identifier = identifier, AgentWatcher.isAllowed(for: identifier) { return .connected }
        // In case macOS says no but the app does answer.
        let visible = running.contains { app in
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 0.5)
            var role: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, "AXRole" as CFString, &role) == .success
        }
        return visible ? .connected : .missing
    }
}

/// Opens from the Connect buttons in the menu. Explains what to allow and shows
/// right away when it has worked.
struct SetupView: View {
    let openSettings: () -> Void
    let done: () -> Void

    private let hermesOnly = CommandLine.arguments.contains("--hermes-only")
    private let agents = CommandLine.arguments.contains("--hermes-only") ? [] : [Agent.claude, Agent.chatGPT]
    @State private var access: [String: Access] = [:]

    /// Apple has renamed this list twice.
    private var listName: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        if version.majorVersion < 27 { return "Accessibility" }
        if version.majorVersion == 27, version.minorVersion < 3 { return "Device Control and Data Access" }
        return "System & App Protection Override"
    }

    /// From macOS 27.3 on, access can be limited to certain apps.
    private var choosesApps: Bool { listName.hasPrefix("System") }

    private var usesCodex: Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return FileManager.default.fileExists(atPath: home.appendingPathComponent(".codex").path)
    }

    private var steps: [String] {
        var steps = ["Click **Open System Settings** and go to **Privacy & Security → \(listName)**."]
        if choosesApps {
            steps.append("Select **Caps Pulse**, or add it with **+**. Then use **Choose Apps** to add "
                + "**Claude**, **ChatGPT** or both. You don’t need to override anything else.")
            steps.append("Set each app to **Always**, so macOS doesn’t keep asking. "
                + "It then shows as connected below.")
        } else {
            steps.append("Turn on **Caps Pulse** in the list, or add it with **+** first. "
                + "Your apps then show as connected below.")
        }
        return steps
    }

    var body: some View {
        VStack(spacing: 0) {
            AppIcon().frame(width: 60, height: 60)
            Text("Connect Your AI Apps")
                .font(.system(size: 20, weight: .semibold))
                .padding(.top, 12)
            Text(hermesOnly ? "Connect Hermes using its supported lifecycle hooks. No Accessibility permission is needed." : "Caps Pulse needs your permission to see when Claude or ChatGPT is working.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 5)

            if !hermesOnly {
            card {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    if index > 0 { Divider().padding(.horizontal, 12) }
                    HStack(alignment: .top, spacing: iconGap) {
                        number(index + 1)
                        Text(LocalizedStringKey(step))
                            .lineSpacing(1.5)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 4.5)     // centers the first line on the circle
                    }
                    .padding(.leading, 10)
                    .padding(.trailing, 12)
                    .padding(.vertical, 5)
                }
            }
            .padding(.top, 18)

            card {
                ForEach(Array(agents.enumerated()), id: \.offset) { index, agent in
                    if index > 0 { Divider().padding(.horizontal, 12) }
                    status(agent)
                }
            }
            .padding(.top, 12)

            }
            if !hermesOnly && usesCodex {
                note("**Using Codex?** It asks you to trust new hooks once. Type **/hooks** in Codex, "
                    + "or open **Settings → Hooks** in ChatGPT, and trust the ones from Caps Pulse.")
            }
            if TerminalAgents.usesHermes || hermesOnly {
                note("**Using Hermes?** Copy the hook configuration and merge it into the existing `hooks:` block in your Hermes profile’s config.yaml. Approve the hooks through Hermes when prompted. No accessibility permission is required for Hermes.")
                Button("Copy Hermes hook configuration") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(TerminalAgents.hermesConfiguration, forType: .string)
                }
                .padding(.top, 8)
            }
            note("Caps Pulse only looks at the names of buttons, such as Stop and Allow. "
                + "It never reads your conversations.")

            HStack {
                if !hermesOnly { Button("Open System Settings", action: openSettings) }
                Spacer()
                Button("Done", action: done).keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
            .padding(.top, 18)
        }
        .font(.system(size: 12))
        .padding(.top, 34)
        .padding([.horizontal, .bottom], 20)
        .frame(width: 440)
        .fixedSize()
        .task {
            guard !hermesOnly else {return}
            while !Task.isCancelled {
                let agents = self.agents
                access = await Task.detached {
                    Dictionary(uniqueKeysWithValues: agents.map { ($0.name, Access.check($0)) })
                }.value
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // MARK: Pieces

    /// Shared by the numbers and the app icons, so the text of both lists starts
    /// at the same place. An app icon fills about 19 of its 24 points.
    private var iconSpace: CGFloat { 24 }
    private var iconSize: CGFloat { 19 }
    private var iconGap: CGFloat { 8 }

    private func number(_ value: Int) -> some View {
        Text("\(value)")
            .font(.system(size: 11, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(width: iconSize, height: iconSize)
            .background(Color.primary.opacity(0.12), in: Circle())
            .frame(width: iconSpace, height: iconSpace)
    }

    private func status(_ agent: Agent) -> some View {
        let state = access[agent.name]
        let look: (symbol: String, color: Color, text: String) = switch state {
        case .connected: ("checkmark.circle.fill", .green, "Connected")
        case .missing: ("exclamationmark.circle.fill", .orange, "Needs permission")
        case .notInstalled: ("circle", .secondary, "Not installed")
        case nil: ("circle", .secondary, "Checking…")
        }
        return HStack(spacing: iconGap) {
            icon(of: agent).frame(width: iconSpace, height: iconSpace).accessibilityHidden(true)
            Text(agent.name)
            Spacer()
            Text(look.text).foregroundStyle(.secondary)
            Image(systemName: look.symbol).foregroundStyle(look.color).accessibilityHidden(true)
        }
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .padding(.vertical, 7)
    }

    /// The app's own icon, as it is on this Mac, or a neutral one without it.
    @ViewBuilder private func icon(of agent: Agent) -> some View {
        if let place = agent.location {
            Image(nsImage: NSWorkspace.shared.icon(forFile: place.path)).resizable().interpolation(.high)
        } else {
            TerminalTile(size: iconSize)      // real icons have clear space around them
        }
    }

    private func note(_ text: String) -> some View {
        Text(LocalizedStringKey(text))
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineSpacing(1.5)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.top, 10)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// A neutral icon for AI apps in general.
struct TerminalTile: View {
    let size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.235, style: .continuous)
            .fill(LinearGradient(colors: [Color(white: 0.42), Color(white: 0.27)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay {
                Image(systemName: "terminal.fill")
                    .font(.system(size: size * 0.52))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
