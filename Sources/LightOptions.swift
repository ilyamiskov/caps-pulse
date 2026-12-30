import Foundation

enum LightSource: String, CaseIterable {
    case caps, backlight, both
}

enum PulseMode {
    case off, thinking, waiting, finished

    var blinks: Bool { self == .waiting || self == .finished }
}

/// The persisted light settings. Everything that touches the light derives
/// from this value, so the defaults reproduce the existing Caps behaviour.
struct LightOptions: Equatable {
    var source: LightSource = .caps
    var signalThinking = true
    var signalWaiting = true
    var signalFinished = true
    var blinkCount = 2          // 1...3
    var blinkLength = 0.15      // 0.05...0.5 seconds
    var blinkPause = 1.2        // 0.3...3.0 seconds

    static let `default` = LightOptions()
    static let blinkCountRange = 1...3
    static let blinkLengthRange = 0.05...0.5
    static let blinkPauseRange = 0.3...3.0

    private enum Keys {
        static let source = "lightSource"
        static let thinking = "signalThinking"
        static let waiting = "signalWaiting"
        static let finished = "signalFinished"
        static let count = "blinkCount"
        static let length = "blinkLength"
        static let pause = "blinkPause"
    }

    static func load(from defaults: UserDefaults = .standard) -> LightOptions {
        var options = LightOptions()
        if let raw = defaults.object(forKey: Keys.source) as? String,
           let source = LightSource(rawValue: raw) {
            options.source = source
        }
        if let value = defaults.object(forKey: Keys.thinking) as? Bool { options.signalThinking = value }
        if let value = defaults.object(forKey: Keys.waiting) as? Bool { options.signalWaiting = value }
        if let value = defaults.object(forKey: Keys.finished) as? Bool { options.signalFinished = value }
        if let value = defaults.object(forKey: Keys.count) as? Int { options.blinkCount = value }
        if let value = defaults.object(forKey: Keys.length) as? Double { options.blinkLength = value }
        if let value = defaults.object(forKey: Keys.pause) as? Double { options.blinkPause = value }
        return options.normalized()
    }

    func normalized() -> LightOptions {
        var options = self
        options.blinkCount = min(max(blinkCount, Self.blinkCountRange.lowerBound),
                                 Self.blinkCountRange.upperBound)
        options.blinkLength = Self.clamp(blinkLength, to: Self.blinkLengthRange, fallback: 0.15)
        options.blinkPause = Self.clamp(blinkPause, to: Self.blinkPauseRange, fallback: 1.2)
        return options
    }

    func save(to defaults: UserDefaults = .standard) {
        let options = normalized()
        defaults.set(options.source.rawValue, forKey: Keys.source)
        defaults.set(options.signalThinking, forKey: Keys.thinking)
        defaults.set(options.signalWaiting, forKey: Keys.waiting)
        defaults.set(options.signalFinished, forKey: Keys.finished)
        defaults.set(options.blinkCount, forKey: Keys.count)
        defaults.set(options.blinkLength, forKey: Keys.length)
        defaults.set(options.blinkPause, forKey: Keys.pause)
    }

    /// Waiting outranks finished, which outranks thinking.
    func mode(asking: Bool, finished: Bool, thinking: Bool) -> PulseMode {
        if asking && signalWaiting { return .waiting }
        if finished && signalFinished { return .finished }
        if thinking && signalThinking { return .thinking }
        return .off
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
