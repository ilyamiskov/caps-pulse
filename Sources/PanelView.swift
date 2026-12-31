import SwiftUI

/// One row at the top of the menu.
struct AppRow: Identifiable {
    let name: String
    var icon: NSImage?          // nil when the app isn't on this Mac
    var connected: Bool
    var isOpenCode = false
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
    @Published var testingSignal: LightSignal?
    @Published var launchAtLogin = false
    @Published var showInDock = false
    @Published var showInMenuBar = true
    @Published var lightOptions = LightOptions.default
    @Published var automaticUpdates = true
    @Published var newVersion: String?     // when there is one to download
}

@MainActor
struct PanelActions {
    var toggleOn: () -> Void
    var changeShortcut: () -> Void
    var stopBlinking: () -> Void
    var test: (Pulser.Mode) -> Void
    var updateSignal: (LightSignal, SignalSettings) -> Void
    var toggleLogin: () -> Void
    var toggleDock: () -> Void
    var toggleMenuBar: () -> Void
    var checkForUpdates: () -> Void
    var toggleAutomaticUpdates: () -> Void
    var download: () -> Void
    var setUp: () -> Void
    var connectOpenCode: () -> Void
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
    @State private var selectedSignal: LightSignal = .thinking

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
            VStack(spacing: 8) {
                Picker("Notification", selection: $selectedSignal) {
                    ForEach(LightSignal.allCases, id: \.self) { signal in
                        Text(signal.title).tag(signal)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .accessibilityLabel("Notification")
                .frame(maxWidth: .infinity)
                lightCard(selectedSignal)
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

    // MARK: Light

    /// The card for the open tab: one signal's settings.
    private func lightCard(_ signal: LightSignal) -> some View {
        let settings = model.lightOptions.settings(for: signal)
        return card {
            row("Enabled", compact: true) {
                toggle("Enabled", settings.enabled) {
                    update(signal) { $0.enabled.toggle() }
                }
            }
            line
            row("Light source", compact: true) {
                Picker("Light source", selection: binding(signal, \.source)) {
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
            row("Style", compact: true) {
                Picker("Style", selection: binding(signal, \.style)) {
                    Text("Pulse").tag(LightStyle.pulse)
                    Text("Blink").tag(LightStyle.blink)
                    Text("Steady").tag(LightStyle.steady)
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .labelsHidden()
                .accessibilityLabel("Style")
            }
            styleRows(signal, settings)
            if settings.source != .caps {
                line
                row("Max brightness", compact: true) {
                    brightnessControl(signal, settings.maxBrightness)
                }
                line
                row("Follow ambient light", compact: true) {
                    toggle("Follow ambient light", settings.followsAmbient) {
                        update(signal) { $0.followsAmbient.toggle() }
                    }
                    .accessibilityLabel("Follow ambient light")
                    .help("Brighter in bright rooms, dimmer in the dark.")
                }
            }
            line
            row("Duration", compact: true) {
                durationControl(signal, settings.durationSeconds)
            }
            line
            row("Test", testHelp(settings.durationSeconds),
                progress: model.testing && model.testingSignal == signal ? model.testProgress : nil) {
                Button("Test") { actions.test(signal.mode) }
                    .disabled(model.testing)
                    .accessibilityLabel("Test \(signal.title)")
            }
        }
    }

    @ViewBuilder
    private func styleRows(_ signal: LightSignal, _ settings: SignalSettings) -> some View {
        switch settings.style {
        case .pulse:
            line
            row("Pulse period", compact: true) {
                secondsControl(signal, \.pulsePeriod, "Pulse period", settings.pulsePeriod,
                               in: LightOptions.pulsePeriodRange)
            }
        case .blink:
            line
            row("Blink pattern", compact: true) {
                Picker("Blink pattern", selection: binding(signal, \.blinkCount)) {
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
                flashLengthControl(signal, settings.blinkLength)
            }
            line
            row("Pause", compact: true) {
                secondsControl(signal, \.blinkPause, "Pause", settings.blinkPause,
                               in: LightOptions.blinkPauseRange)
            }
        case .steady:
            EmptyView()
        }
    }

    /// A control's link to one field of one signal. Reads come from the model;
    /// writes go through the delegate, which saves and replays them.
    private func binding<Value: Equatable>(_ signal: LightSignal,
                                           _ keyPath: WritableKeyPath<SignalSettings, Value>,
                                           _ normalize: @escaping (Value) -> Value = { $0 }) -> Binding<Value> {
        Binding(
            get: { normalize(model.lightOptions.settings(for: signal)[keyPath: keyPath]) },
            set: { proposed in
                let value = normalize(proposed)
                var settings = model.lightOptions.settings(for: signal)
                guard settings[keyPath: keyPath] != value else { return }
                settings[keyPath: keyPath] = value
                actions.updateSignal(signal, settings)
            })
    }

    private func update(_ signal: LightSignal, _ change: (inout SignalSettings) -> Void) {
        var settings = model.lightOptions.settings(for: signal)
        change(&settings)
        actions.updateSignal(signal, settings)
    }

    /// Forever or Timed. Switching to Timed starts at 30 seconds.
    private func durationModeBinding(_ signal: LightSignal) -> Binding<Bool> {
        Binding(
            get: { model.lightOptions.settings(for: signal).durationSeconds > 0 },
            set: { timed in
                let current = model.lightOptions.settings(for: signal).durationSeconds
                let target: Double = timed ? (current > 0 ? current : 30) : 0
                guard current != target else { return }
                update(signal) { $0.durationSeconds = target }
            })
    }

    private func durationControl(_ signal: LightSignal, _ duration: Double) -> some View {
        let timed = duration > 0
        return HStack(spacing: 8) {
            Picker("Duration mode", selection: durationModeBinding(signal)) {
                Text("Forever").tag(false)
                Text("Timed").tag(true)
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel("Duration mode")
            if timed {
                NumericField(value: binding(signal, \.durationSeconds, Self.roundedWhole),
                             range: 1...LightOptions.durationRange.upperBound,
                             label: "Duration limit",
                             format: .integer)
                Text("s")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Stepper("Duration limit", value: binding(signal, \.durationSeconds, Self.roundedWhole),
                        in: 1...LightOptions.durationRange.upperBound, step: 1)
                    .labelsHidden()
                    .controlSize(.small)
                    .accessibilityLabel("Duration limit")
            }
        }
        .fixedSize()        // keeps the controls from being squeezed by the row's spacer
    }

    private func testHelp(_ duration: Double) -> String {
        let seconds = duration > 0 ? Int(duration.rounded()) : 8
        return seconds == 1 ? "Plays for 1 second." : "Plays for \(seconds) seconds."
    }

    private func brightnessControl(_ signal: LightSignal, _ value: Double) -> some View {
        HStack(spacing: 6) {
            NumericField(value: binding(signal, \.maxBrightness, Self.rounded2),
                         range: LightOptions.maxBrightnessRange,
                         label: "Max brightness",
                         format: .percent)
            Text("%")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Stepper("Max brightness", value: binding(signal, \.maxBrightness, Self.rounded2),
                    in: LightOptions.maxBrightnessRange, step: 0.05)
                .labelsHidden()
                .controlSize(.small)
                .accessibilityLabel("Max brightness")
        }
        .fixedSize()
    }

    private func secondsControl(_ signal: LightSignal,
                                _ keyPath: WritableKeyPath<SignalSettings, Double>,
                                _ name: String, _ value: Double,
                                in range: ClosedRange<Double>) -> some View {
        HStack(spacing: 8) {
            Text(String(format: "%.1f s", value))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .accessibilityLabel(name)
                .accessibilityValue(String(format: "%.1f seconds", value))
            Stepper(name, value: binding(signal, keyPath, Self.rounded1), in: range, step: 0.1)
                .labelsHidden()
                .controlSize(.small)
                .accessibilityLabel(name)
        }
    }

    private func flashLengthControl(_ signal: LightSignal, _ length: Double) -> some View {
        let milliseconds = Int((length * 1000).rounded())
        return HStack(spacing: 8) {
            Text("\(milliseconds) ms")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .accessibilityLabel("Flash length")
                .accessibilityValue("\(milliseconds) milliseconds")
            Stepper("Flash length", value: binding(signal, \.blinkLength, Self.rounded2),
                    in: LightOptions.blinkLengthRange, step: 0.05)
                .labelsHidden()
                .controlSize(.small)
                .accessibilityLabel("Flash length")
        }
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
            Button(action: app.isOpenCode ? actions.connectOpenCode : actions.setUp) {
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
            Button("Connect", action: app.isOpenCode ? actions.connectOpenCode : actions.setUp)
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

    /// Stepping adds binary noise; one decimal keeps the stored seconds clean.
    private static func rounded1(_ value: Double) -> Double {
        (value * 10).rounded() / 10
    }

    /// Two decimals for the finer flash length steps.
    private static func rounded2(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }

    /// Whole seconds for the duration stepper.
    private static func roundedWhole(_ value: Double) -> Double {
        value.rounded()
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
                .padding(.top, 32)                // clears the window's close button
        }
        .frame(width: 372, height: height)
    }
}

/// A small editable number that commits on Return or when it loses focus.
/// Anything empty, unreadable or out of range is replaced by the stored value.
private struct NumericField: NSViewRepresentable {
    enum Format {
        case integer
        case percent

        func text(for value: Double) -> String {
            switch self {
            case .integer: return String(Int(value.rounded()))
            case .percent: return String(Int((value * 100).rounded()))
            }
        }

        func value(from text: String) -> Double? {
            guard let number = Int(text) else { return nil }
            switch self {
            case .integer: return Double(number)
            case .percent: return Double(number) / 100
            }
        }
    }

    @Binding var value: Double
    let range: ClosedRange<Double>
    let label: String
    let format: Format

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = IntrinsicField()
        field.fixedWidth = format == .percent ? 38 : 44
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.controlSize = .small
        field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        field.alignment = .right
        field.isEditable = true
        field.isSelectable = true
        field.stringValue = format.text(for: value)
        field.target = context.coordinator
        field.action = #selector(Coordinator.commitAction(_:))
        field.delegate = context.coordinator
        field.setAccessibilityLabel(label)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        guard !context.coordinator.editing else { return }
        let text = format.text(for: value)
        if field.stringValue != text { field.stringValue = text }
    }

    final class IntrinsicField: NSTextField {
        var fixedWidth: CGFloat = 44
        override var intrinsicContentSize: NSSize {
            NSSize(width: fixedWidth, height: super.intrinsicContentSize.height)
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: NumericField
        var editing = false

        init(_ parent: NumericField) { self.parent = parent }

        @objc func commitAction(_ sender: NSTextField) {
            commit(sender)
            sender.window?.makeFirstResponder(nil)
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            editing = true
            guard let field = notification.object as? NSTextField else { return }
            if let editor = field.currentEditor() as? NSTextView { editor.selectAll(nil) }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            editing = false
            guard let field = notification.object as? NSTextField else { return }
            commit(field)
        }

        func control(_ control: NSControl, textView: NSTextView,
                     doCommandBy commandSelector: Selector) -> Bool {
            guard commandSelector == #selector(NSResponder.insertNewline(_:)) else { return false }
            guard let field = control as? NSTextField else { return false }
            commit(field)
            field.window?.makeFirstResponder(nil)
            return true
        }

        func commit(_ field: NSTextField) {
            let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let current = parent.$value.wrappedValue
            guard let raw = parent.format.value(from: trimmed) else {
                field.stringValue = parent.format.text(for: current)
                return
            }
            let clamped = min(max(raw, parent.range.lowerBound), parent.range.upperBound)
            field.stringValue = parent.format.text(for: clamped)
            if clamped != current { parent.$value.wrappedValue = clamped }
        }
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
