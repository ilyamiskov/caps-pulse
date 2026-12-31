import SwiftUI

/// One row at the top of the menu.
struct AppRow: Identifiable {
    let name: String
    var icon: NSImage?          // nil when the app isn't on this Mac
    var connected: Bool
    var id: String { name }
}

/// What the menu shows. The app delegate keeps it up to date.
@MainActor
final class PanelModel: ObservableObject {
    @Published var turnedOn = true
    @Published var shortcut = ""
    @Published var shortcutWorks = true
    @Published var recording = false       // waiting for a new shortcut
    @Published var finished: [String] = []     // agents that are done
    @Published var asking: [String] = []       // agents waiting for an answer
    @Published var apps: [AppRow] = []
    @Published var testing = false
    @Published var testProgress = 0.0      // 0 to 1
    @Published var launchAtLogin = false
    @Published var showInDock = false
    @Published var showInMenuBar = true
    @Published var lightSource: LightSource = .caps
    @Published var signalThinking = true
    @Published var signalWaiting = true
    @Published var signalFinished = true
    @Published var blinkCount = 2
    @Published var blinkLength = 0.15      // seconds
    @Published var blinkPause = 1.2        // seconds
    @Published var automaticUpdates = true
    @Published var newVersion: String?     // when there is one to download
}

@MainActor
struct PanelActions {
    var toggleOn: () -> Void
    var changeShortcut: () -> Void
    var stopBlinking: () -> Void
    var test: (Pulser.Mode) -> Void
    var setLightSource: (LightSource) -> Void
    var toggleSignalThinking: () -> Void
    var toggleSignalWaiting: () -> Void
    var toggleSignalFinished: () -> Void
    var setBlinkCount: (Int) -> Void
    var setBlinkLength: (Double) -> Void
    var setBlinkPause: (Double) -> Void
    var toggleLogin: () -> Void
    var toggleDock: () -> Void
    var toggleMenuBar: () -> Void
    var checkForUpdates: () -> Void
    var toggleAutomaticUpdates: () -> Void
    var download: () -> Void
    var setUp: () -> Void
    var about: () -> Void
    var quit: () -> Void
}

/// Corners of the whole menu, and the space macOS leaves between a highlighted
/// row and its edge.
private let menuCorners: CGFloat = 16
private let highlightInset: CGFloat = 5

/// macOS grays out controls in any window that isn't the active one, and a
/// menu's window never is. Telling it that it became active makes the system's
/// own switches draw in color. The app you are using keeps the keyboard.
///
/// It also holds the menu at a fixed distance from the menu bar. macOS opens a
/// menu right at the bar and has no setting for the gap.
final class MenuHostingView<Content: View>: NSHostingView<Content> {
    /// Where the top of the menu belongs, in screen coordinates.
    var wantedTop: (() -> CGFloat?)?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        newWindow?.becomeKey()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didMoveNotification, object: nil)
        center.removeObserver(self, name: NSWindow.didResizeNotification, object: nil)
        guard let window = window else { return }
        window.becomeKey()
        // macOS may still move the menu while opening it. Answering right away
        // means the wrong position is never drawn.
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            center.addObserver(self, selector: #selector(holdPosition), name: name, object: window)
        }
        holdPosition()
    }

    @objc private func holdPosition() {
        // A panel in a regular window keeps its own frame and corners.
        guard let window = window, wantedTop != nil else { return }
        roundCorners(of: window)
        guard let top = wantedTop?() else { return }
        let move = top - window.frame.maxY
        // Anything larger means macOS had another reason for the position.
        guard abs(move) > 0.1, abs(move) < 12 else { return }
        window.setFrameOrigin(NSPoint(x: window.frame.minX, y: window.frame.minY + move))
    }

    /// Menus get 12-point corners, while Apple's own menu bar panels have about
    /// 16. macOS has a setting for it that it doesn't document, so this checks
    /// that the setting exists and takes a number. Otherwise nothing changes.
    private func roundCorners(of window: NSWindow) {
        let wanted = menuCorners
        let read = NSSelectorFromString("_cornerRadius")
        let write = NSSelectorFromString("_setCornerRadius:")
        guard let getter = class_getInstanceMethod(Swift.type(of: window), read),
              let setter = class_getInstanceMethod(Swift.type(of: window), write),
              Self.kind(of: getter, argument: nil) == "d",
              Self.kind(of: setter, argument: 2) == "d" else {
            return
        }
        typealias Read = @convention(c) (AnyObject, Selector) -> CGFloat
        typealias Write = @convention(c) (AnyObject, Selector, CGFloat) -> Void
        let radius = unsafeBitCast(method_getImplementation(getter), to: Read.self)
        guard radius(window, read) != wanted else { return }
        unsafeBitCast(method_getImplementation(setter), to: Write.self)(window, write, wanted)
        window.invalidateShadow()
    }

    /// The kind of value a method takes or returns, "d" being a number.
    private static func kind(of method: Method, argument: UInt32?) -> String {
        if let argument = argument {
            guard let text = method_copyArgumentType(method, argument) else { return "" }
            defer { free(text) }
            return String(cString: text)
        }
        let text = method_copyReturnType(method)
        defer { free(text) }
        return String(cString: text)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Gets key presses first and returns whether it used them.
    var keyPressed: ((NSEvent) -> Bool)?

    override var acceptsFirstResponder: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        event.type == .keyDown && keyPressed?(event) == true || super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if keyPressed?(event) != true { super.keyDown(with: event) }
    }
}

/// Sits inside a real menu, which supplies the glass, border and corners.
struct PanelView: View {
    @ObservedObject var model: PanelModel
    let actions: PanelActions
    @State private var pointedAt: String?      // the row under the pointer

    var body: some View {
        VStack(spacing: 0) {
            settings
            Divider().padding(.horizontal, 16)
            plainRow("About Caps Pulse", actions.about).padding(.top, 4)
            plainRow("Quit Caps Pulse", key: "⌘Q", actions.quit)
        }
        .frame(width: 348)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Drawn here because the highlight of a standard menu item has fixed
    /// corners, which don't follow the rounder corners of this menu.
    private func plainRow(_ name: String, key: String = "", _ action: @escaping () -> Void) -> some View {
        let lit = pointedAt == name
        return Button(action: action) {
            HStack {
                Text(name)
                Spacer()
                Text(key).foregroundStyle(lit ? AnyShapeStyle(.white) : AnyShapeStyle(.tertiary))
            }
            .foregroundStyle(lit ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, 11)
            .frame(height: 30)
            .background(lit ? Color.accentColor : .clear,
                        in: RoundedRectangle(cornerRadius: menuCorners - highlightInset, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(PointerSensor { inside in
            if inside { pointedAt = name } else if pointedAt == name { pointedAt = nil }
        })
        .padding(.horizontal, highlightInset)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 11) {
            title("Connections")
            connectSection

            title("General")
            card {
                row("Enable Caps Pulse") {
                    toggle("Enable Caps Pulse", model.turnedOn, actions.toggleOn)
                }
                ForEach(model.asking, id: \.self) { name in
                    line
                    row("\(name) needs an answer") {
                        Button("Stop Blinking", action: actions.stopBlinking)
                    }
                }
                if !model.finished.isEmpty {
                    line
                    row("\(model.finished.joined(separator: " and ")) finished") {
                        Button("Stop Blinking", action: actions.stopBlinking)
                    }
                }
                line
                row("Launch at login") {
                    toggle("Launch at login", model.launchAtLogin, actions.toggleLogin)
                }
                line
                row("Show in Dock") {
                    toggle("Show in Dock", model.showInDock, actions.toggleDock)
                }
                line
                row("Show menu bar icon",
                    model.showInMenuBar ? nil
                        : "Reopen Caps Pulse to see these settings again.") {
                    toggle("Show menu bar icon", model.showInMenuBar, actions.toggleMenuBar)
                }
                line
                row("Keyboard shortcut",
                    model.shortcutWorks || model.recording ? nil : "Not available. Another app may be using it.") {
                    shortcutButton
                }
            }

            title("Light")
            card {
                row("Test", "Plays for 8 seconds.", progress: model.testing ? model.testProgress : nil) {
                    HStack(spacing: 6) {
                        Button("Thinking") { actions.test(.thinking) }
                        Button("Waiting") { actions.test(.waiting) }
                    }
                    .fixedSize()            // never cut off a button's name
                    .disabled(model.testing)
                }
                line
                row("Light source", compact: true) {
                    Picker("Light source", selection: Binding(
                        get: { model.lightSource },
                        set: { if $0 != model.lightSource { actions.setLightSource($0) } })) {
                        Text("Caps").tag(LightSource.caps)
                        Text("Keyboard").tag(LightSource.backlight)
                        Text("Both").tag(LightSource.both)
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .labelsHidden()
                    .accessibilityLabel("Light source")
                }
                line
                row("Thinking", compact: true) {
                    toggle("Thinking", model.signalThinking, actions.toggleSignalThinking)
                }
                line
                row("Needs an answer", compact: true) {
                    toggle("Needs an answer", model.signalWaiting, actions.toggleSignalWaiting)
                }
                line
                row("Finished", compact: true) {
                    toggle("Finished", model.signalFinished, actions.toggleSignalFinished)
                }
                line
                row("Blink pattern", compact: true) {
                    Picker("Blink pattern", selection: Binding(
                        get: { model.blinkCount },
                        set: { if $0 != model.blinkCount { actions.setBlinkCount($0) } })) {
                        Text("1").tag(1)
                        Text("2").tag(2)
                        Text("3").tag(3)
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityLabel("Blink pattern")
                }
                line
                row("Flash length", compact: true) {
                    HStack(spacing: 8) {
                        Text("\(Int((model.blinkLength * 1000).rounded())) ms")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Flash length")
                            .accessibilityValue("\(Int((model.blinkLength * 1000).rounded())) milliseconds")
                        Stepper("Flash length", value: Binding(
                            get: { model.blinkLength },
                            set: { actions.setBlinkLength(Self.rounded($0)) }),
                            in: LightOptions.blinkLengthRange, step: 0.05)
                            .labelsHidden()
                            .controlSize(.small)
                            .accessibilityLabel("Flash length")
                    }
                }
                line
                row("Pause", compact: true) {
                    HStack(spacing: 8) {
                        Text(String(format: "%.1f s", model.blinkPause))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Pause")
                            .accessibilityValue(String(format: "%.1f seconds", model.blinkPause))
                        Stepper("Pause", value: Binding(
                            get: { model.blinkPause },
                            set: { actions.setBlinkPause(Self.rounded($0)) }),
                            in: LightOptions.blinkPauseRange, step: 0.1)
                            .labelsHidden()
                            .controlSize(.small)
                            .accessibilityLabel("Pause")
                    }
                }
            }

            title("Updates")
            card {
                if let version = model.newVersion {
                    row("Version \(version) is available") {
                        Button("Download", action: actions.download)
                    }
                    line
                }
                row("Automatically check for updates") {
                    toggle("Automatically check for updates", model.automaticUpdates,
                           actions.toggleAutomaticUpdates)
                }
                line
                row("Version \(Updates.present)") {
                    Button("Check for Updates", action: actions.checkForUpdates)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 5)        // the menu itself adds 5 more, which makes 10 like the sides
        .padding(.bottom, 10)
    }

    // MARK: Pieces

    /// The apps and whether Caps Pulse can see them. Both buttons open the
    /// window that explains how to connect.
    private var connectSection: some View {
        card {
            ForEach(model.apps) { app in
                if app.id != model.apps.first?.id { line }
                HStack(spacing: 6) {
                    icon(of: app).frame(width: 24, height: 24).accessibilityHidden(true)
                    Text(app.name)
                    Spacer(minLength: 0)
                    connectButton(app)
                }
                .padding(.leading, 10)      // real icons have clear space around them
                .padding(.trailing, 12)
                .padding(.vertical, 8)      // as tall as the rows with a switch
            }
        }
    }

    @ViewBuilder private func icon(of app: AppRow) -> some View {
        if let icon = app.icon {
            Image(nsImage: icon).resizable().interpolation(.high)
        } else {
            TerminalTile(size: 19)
        }
    }

    @ViewBuilder private func connectButton(_ app: AppRow) -> some View {
        if app.connected {
            Button(action: actions.setUp) {
                HStack(spacing: 5) {
                    Text("Connected").foregroundStyle(.secondary)
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
                .frame(height: 24)          // easier to hit than the text alone
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(app.name) connected")
        } else {
            Button("Connect", action: actions.setUp)
                .buttonStyle(.borderedProminent)
                .frame(height: 24)          // keeps both kinds of rows equally tall
                .accessibilityLabel("Connect \(app.name)")
        }
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .font(.body.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 12)
            .padding(.bottom, -5)
            .padding(.top, 6)       // more room between sections
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var line: some View { Divider().padding(.horizontal, 12) }

    private func row<Control: View>(_ name: String, _ help: String? = nil,
                                    progress: Double? = nil,
                                    compact: Bool = false,
                                    @ViewBuilder _ control: () -> Control) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(name)
                    if let progress = progress { ring(progress) }
                }
                if let help = help {
                    Text(help)
                        .fixedSize(horizontal: false, vertical: true)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            control()
        }
        .frame(minHeight: compact ? 22 : 24)       // as tall as a button; 40 tall, 32 when compact
        .padding(.horizontal, 12)
        .padding(.vertical, compact ? 5 : (help == nil ? 8 : 10))
    }

    /// Click it, then press the new combination. Escape or another click cancels.
    private var shortcutButton: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return Button(action: actions.changeShortcut) {
            Text(model.recording ? "Change shortcut" : model.shortcut)
                .foregroundStyle(model.recording ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.08), in: shape)
                .overlay(shape.stroke(model.recording ? Color.accentColor : .clear, lineWidth: 1.5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    /// Smaller than the text beside it, so nothing moves when it appears.
    private func ring(_ progress: Double) -> some View {
        ZStack {
            Circle().stroke(.primary.opacity(0.18), lineWidth: 2)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 10, height: 10)
        .accessibilityLabel("Test progress")
        .accessibilityValue("\(Int(progress * 100)) percent")
    }

    private func toggle(_ name: String, _ value: Bool, _ action: @escaping () -> Void) -> some View {
        Toggle(name, isOn: Binding(get: { value }, set: { if $0 != value { action() } }))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
    }

    /// Stepping adds binary noise; two decimals keep the stored seconds clean.
    private static func rounded(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }
}

/// The same panel in a window of its own, for when the menu bar icon is hidden.
/// The fixed height lets long content scroll instead of growing off screen.
struct SettingsPanel: View {
    @ObservedObject var model: PanelModel
    let actions: PanelActions
    let height: CGFloat

    var body: some View {
        ScrollView(.vertical) {
            PanelView(model: model, actions: actions)
                .frame(maxWidth: .infinity)       // the 348-wide panel stays centered
        }
        .frame(width: 372, height: height)
    }
}

/// Reports when the pointer is over it, also while another app is active, which
/// is always the case when a menu is open.
private struct PointerSensor: NSViewRepresentable {
    let changed: (Bool) -> Void

    func makeNSView(context: Context) -> SensorView { SensorView() }
    func updateNSView(_ view: SensorView, context: Context) { view.changed = changed }

    final class SensorView: NSView {
        var changed: ((Bool) -> Void)?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self, userInfo: nil))
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { changed?(false) }    // closed with the pointer still here
        }

        override func mouseEntered(with event: NSEvent) { changed?(true) }
        override func mouseExited(with event: NSEvent) { changed?(false) }
    }
}
