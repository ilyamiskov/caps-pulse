import Foundation

enum LightSource: String, CaseIterable {
    case caps, backlight, both
}

enum LightStyle: String, CaseIterable {
    case pulse, blink, steady
}

enum LightSignal: String, CaseIterable {
    case thinking, waiting, finished

    var title: String {
        switch self {
        case .thinking: return "Thinking"
        case .waiting: return "Waiting"
        case .finished: return "Finished"
        }
    }

    var mode: PulseMode {
        switch self {
        case .thinking: return .thinking
        case .waiting: return .waiting
        case .finished: return .finished
        }
    }
}

enum PulseMode {
    case off, thinking, waiting, finished

    var blinks: Bool { self == .waiting || self == .finished }

    var signal: LightSignal? {
        switch self {
        case .off: return nil
        case .thinking: return .thinking
        case .waiting: return .waiting
        case .finished: return .finished
        }
    }
}

/// How one signal is shown. Defaults describe a dim Caps pulse.
struct SignalSettings: Equatable {
    var enabled = true
    var source: LightSource = .caps
    var style: LightStyle = .pulse
    var pulsePeriod = 1.6      // 0.5...3.0 seconds
    var blinkCount = 2         // 1...3
    var blinkLength = 0.15     // 0.05...0.5 seconds
    var blinkPause = 1.2       // 0.3...3.0 seconds
    var durationSeconds = 0.0  // 0 = forever; 1...3600 seconds otherwise
    var maxBrightness = 1.0    // 0.05...1.0, keyboard backlight only
    var followsAmbient = false // keyboard backlight only

    static let defaultThinking = SignalSettings(style: .pulse)
    static let defaultWaiting = SignalSettings(style: .blink)
    static let defaultFinished = SignalSettings(style: .blink)

    func normalized() -> SignalSettings {
        var settings = self
        settings.pulsePeriod = Self.clamp(pulsePeriod, to: LightOptions.pulsePeriodRange, fallback: 1.6)
        settings.blinkCount = min(max(blinkCount, LightOptions.blinkCountRange.lowerBound),
                                  LightOptions.blinkCountRange.upperBound)
        settings.blinkLength = Self.clamp(blinkLength, to: LightOptions.blinkLengthRange, fallback: 0.15)
        settings.blinkPause = Self.clamp(blinkPause, to: LightOptions.blinkPauseRange, fallback: 1.2)
        settings.durationSeconds = Self.duration(durationSeconds)
        settings.maxBrightness = Self.clamp(maxBrightness, to: LightOptions.maxBrightnessRange,
                                            fallback: 1.0)
        return settings
    }

    /// Forever stays 0, any positive limit below one second becomes 1, and
    /// invalid or negative values fall back to forever.
    private static func duration(_ value: Double) -> Double {
        guard value.isFinite, value >= 0 else { return 0 }
        if value > 0 && value < 1 { return 1 }
        return min(value, LightOptions.durationRange.upperBound)
    }

    var blinkPattern: BlinkPattern {
        BlinkPattern(count: blinkCount, length: blinkLength, pause: blinkPause)
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>,
                              fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}

/// The persisted light settings. Everything that touches the light derives
/// from this value, so the defaults reproduce the existing Caps behaviour.
struct LightOptions: Equatable {
    var thinking = SignalSettings.defaultThinking
    var waiting = SignalSettings.defaultWaiting
    var finished = SignalSettings.defaultFinished

    static let `default` = LightOptions()
    static let pulsePeriodRange = 0.5...3.0
    static let blinkCountRange = 1...3
    static let blinkLengthRange = 0.05...0.5
    static let blinkPauseRange = 0.3...3.0
    static let durationRange = 0.0...3600.0
    static let maxBrightnessRange = 0.05...1.0

    private enum Legacy {
        static let source = "lightSource"
        static let thinking = "signalThinking"
        static let waiting = "signalWaiting"
        static let finished = "signalFinished"
        static let count = "blinkCount"
        static let length = "blinkLength"
        static let pause = "blinkPause"
    }

    func settings(for signal: LightSignal) -> SignalSettings {
        switch signal {
        case .thinking: return thinking
        case .waiting: return waiting
        case .finished: return finished
        }
    }

    mutating func set(_ settings: SignalSettings, for signal: LightSignal) {
        switch signal {
        case .thinking: thinking = settings
        case .waiting: waiting = settings
        case .finished: finished = settings
        }
    }

    func settings(for mode: PulseMode) -> SignalSettings? {
        guard let signal = mode.signal else { return nil }
        return settings(for: signal)
    }

    static func load(from defaults: UserDefaults = .standard) -> LightOptions {
        var options = LightOptions.default
        let hasPerSignalKeys = LightSignal.allCases.contains {
            defaults.object(forKey: $0.rawValue + "Source") != nil
        }
        if !hasPerSignalKeys { applyLegacy(from: defaults, to: &options) }
        for signal in LightSignal.allCases {
            let merged = overlay(signal, on: options.settings(for: signal), from: defaults)
            options.set(merged, for: signal)
        }
        return options.normalized()
    }

    func save(to defaults: UserDefaults = .standard) {
        let options = normalized()
        for signal in LightSignal.allCases {
            let settings = options.settings(for: signal)
            let name = signal.rawValue
            defaults.set(settings.enabled, forKey: name + "Enabled")
            defaults.set(settings.source.rawValue, forKey: name + "Source")
            defaults.set(settings.style.rawValue, forKey: name + "Style")
            defaults.set(settings.pulsePeriod, forKey: name + "PulsePeriod")
            defaults.set(settings.blinkCount, forKey: name + "BlinkCount")
            defaults.set(settings.blinkLength, forKey: name + "BlinkLength")
            defaults.set(settings.blinkPause, forKey: name + "BlinkPause")
            defaults.set(settings.durationSeconds, forKey: name + "Duration")
            defaults.set(settings.maxBrightness, forKey: name + "MaxBrightness")
            defaults.set(settings.followsAmbient, forKey: name + "Ambient")
        }
    }

    func normalized() -> LightOptions {
        var options = self
        for signal in LightSignal.allCases {
            options.set(options.settings(for: signal).normalized(), for: signal)
        }
        return options
    }

    /// Waiting outranks finished, which outranks thinking.
    func mode(asking: Bool, finished: Bool, thinking: Bool) -> PulseMode {
        if asking && waiting.enabled { return .waiting }
        if finished && self.finished.enabled { return .finished }
        if thinking && self.thinking.enabled { return .thinking }
        return .off
    }

    private static func applyLegacy(from defaults: UserDefaults, to options: inout LightOptions) {
        if let raw = defaults.object(forKey: Legacy.source) as? String,
           let source = LightSource(rawValue: raw) {
            for signal in LightSignal.allCases {
                var settings = options.settings(for: signal)
                settings.source = source
                options.set(settings, for: signal)
            }
        }
        if let value = defaults.object(forKey: Legacy.thinking) as? Bool { options.thinking.enabled = value }
        if let value = defaults.object(forKey: Legacy.waiting) as? Bool { options.waiting.enabled = value }
        if let value = defaults.object(forKey: Legacy.finished) as? Bool { options.finished.enabled = value }
        if let value = integer(defaults.object(forKey: Legacy.count)) {
            options.waiting.blinkCount = value
            options.finished.blinkCount = value
        }
        if let value = double(defaults.object(forKey: Legacy.length)) {
            options.waiting.blinkLength = value
            options.finished.blinkLength = value
        }
        if let value = double(defaults.object(forKey: Legacy.pause)) {
            options.waiting.blinkPause = value
            options.finished.blinkPause = value
        }
    }

    private static func overlay(_ signal: LightSignal, on base: SignalSettings,
                                from defaults: UserDefaults) -> SignalSettings {
        var settings = base
        let name = signal.rawValue
        if let value = defaults.object(forKey: name + "Enabled") as? Bool { settings.enabled = value }
        if let raw = defaults.object(forKey: name + "Source") as? String,
           let value = LightSource(rawValue: raw) { settings.source = value }
        if let raw = defaults.object(forKey: name + "Style") as? String,
           let value = LightStyle(rawValue: raw) { settings.style = value }
        if let value = double(defaults.object(forKey: name + "PulsePeriod")) { settings.pulsePeriod = value }
        if let value = integer(defaults.object(forKey: name + "BlinkCount")) { settings.blinkCount = value }
        if let value = double(defaults.object(forKey: name + "BlinkLength")) { settings.blinkLength = value }
        if let value = double(defaults.object(forKey: name + "BlinkPause")) { settings.blinkPause = value }
        if let value = double(defaults.object(forKey: name + "Duration")) { settings.durationSeconds = value }
        if let value = double(defaults.object(forKey: name + "MaxBrightness")) { settings.maxBrightness = value }
        if let value = bool(defaults.object(forKey: name + "Ambient")) { settings.followsAmbient = value }
        return settings
    }

    // Defaults bridges booleans to numbers, so reject booleans where a number is expected.
    private static func double(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, !isBoolean(number) else { return nil }
        return number.doubleValue
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let value, let number = value as? NSNumber, !isBoolean(number) else { return nil }
        return value as? Int
    }

    private static func bool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, isBoolean(number) else { return nil }
        return number.boolValue
    }

    private static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }
}

/// Alternating equal flashes whose total on time is `onWindow`, followed by
/// `pause` of darkness. Times are seconds since the pattern started.
struct BlinkPattern: Equatable {
    let count: Int
    let length: Double
    let pause: Double

    init(count: Int, length: Double, pause: Double) {
        self.count = min(max(count, LightOptions.blinkCountRange.lowerBound),
                         LightOptions.blinkCountRange.upperBound)
        self.length = Self.clamp(length, to: LightOptions.blinkLengthRange, fallback: 0.15)
        self.pause = Self.clamp(pause, to: LightOptions.blinkPauseRange, fallback: 1.2)
    }

    var onWindow: Double { Double(2 * count - 1) * length }
    var cycle: Double { onWindow + pause }

    func isOn(at time: Double) -> Bool {
        let t = time - floor(time / cycle) * cycle
        return t < onWindow && Int(t / length) % 2 == 0
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>,
                              fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}
