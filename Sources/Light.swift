import Foundation
import IOKit.hidsystem

// Exported by IOKit but missing from the public headers. Type 2 is a passive
// client: it can set keyboard properties and cannot read keystrokes.
@_silgen_name("IOHIDEventSystemClientCreateWithType")
private func createPassiveHIDClient(
    _ allocator: CFAllocator?, _ clientType: UInt32, _ attributes: CFDictionary?
) -> IOHIDEventSystemClient?

/// The Caps Lock light of the built-in keyboard. Never touches Caps Lock itself.
final class CapsLight {
    enum Mode: String { case on = "On", off = "Off", auto = "Auto" }

    private let client: IOHIDEventSystemClient?
    private var keyboards: [IOHIDServiceClient] = []

    init() {
        client = createPassiveHIDClient(kCFAllocatorDefault, 2, nil)
        refresh()
    }

    func refresh() {
        keyboards = []
        guard let client = client,
              let services = IOHIDEventSystemClientCopyServices(client) else { return }
        for i in 0..<CFArrayGetCount(services) {
            guard let raw = CFArrayGetValueAtIndex(services, i) else { continue }
            let service = unsafeBitCast(raw, to: IOHIDServiceClient.self)
            guard IOHIDServiceClientConformsTo(service, 0x01, 0x06) != 0,
                  let builtIn = IOHIDServiceClientCopyProperty(service, "Built-In" as CFString),
                  (builtIn as? NSNumber)?.boolValue == true else { continue }
            keyboards.append(service)
        }
    }

    func set(_ mode: Mode) {
        let value = mode.rawValue as NSString
        for keyboard in keyboards {
            _ = IOHIDServiceClientSetProperty(keyboard, "HIDCapsLockLED" as CFString, value)
        }
    }

    /// Returns once the keyboard has handled every earlier `set`.
    func waitUntilHandled() {
        for keyboard in keyboards {
            _ = IOHIDServiceClientCopyProperty(keyboard, "HIDCapsLockLED" as CFString)
        }
    }
}

/// Plays the light signals. The Caps Lock light only knows on and off, so the
/// pulse is made from very short flashes: the closer together they are, the
/// brighter it looks. The keyboard backlight plays the same levels continuously
/// when the options ask for it.
final class Pulser {
    typealias Mode = PulseMode

    private let light = CapsLight()
    private let backlight = BacklightLight()
    private let ambientLight = AmbientLightSensor()
    private let lock = NSCondition()
    private var mode = Mode.off
    private var skipFades = false
    private var running = false
    private var options = LightOptions.default
    private var optionsVersion = 0

    private let beat = 0.0167         // seconds per on/off cycle
    private let topBeat = 0.022       // the slowest beat near a full-power peak

    /// Share of full power at the bottom of the pulse. Any lower needs slower
    /// flashes, which start to show.
    private let lowest = 0.25

    /// Turning on and off may go dimmer than the pulse, because it passes
    /// through those levels only once.
    private let faintest = 0.12
    private let fadeInTime = 0.6
    private let fadeOutTime = 0.5

    private var shortest = 0.004      // shortest flash the keyboard manages

    init() {
        shortest = measure()      // now, so it can't flicker into the first pulse
        light.set(.auto)          // also clears anything left by a crash
    }

    /// Replaces the settings a running loop plays, restarting the pattern.
    func setOptions(_ new: LightOptions) {
        lock.lock()
        defer { lock.unlock() }
        options = new.normalized()
        optionsVersion += 1
    }

    /// With `instantly`, the light changes at once instead of fading.
    func setMode(_ new: Mode, instantly: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        if new != mode || instantly { skipFades = instantly }
        mode = new
        guard new != .off, !running else { return }
        running = true
        let thread = Thread { [self] in loop() }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private func fadesAllowed() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return !skipFades
    }

    private func currentMode() -> Mode {
        lock.lock(); defer { lock.unlock() }
        return mode
    }

    private func optionsUnchanged(_ version: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return optionsVersion == version
    }

    /// Stops and waits until the light is back under macOS control.
    func shutDown() {
        lock.lock()
        mode = .off
        let deadline = Date().addingTimeInterval(1)
        while running { if !lock.wait(until: deadline) { break } }
        lock.unlock()
        light.set(.auto)
        backlight.end()
    }

    /// Times real switches, because each one travels to the keyboard and back.
    /// Shows as a single flicker of well under a tenth of a second.
    private func measure() -> Double {
        let count = 12
        light.waitUntilHandled()
        let start = Self.now()
        for i in 0..<count { light.set(i % 2 == 0 ? .on : .off) }
        light.waitUntilHandled()
        let each = (Self.now() - start) / Double(count)
        return min(max(each * 1.02, 0.0006), 0.006)
    }

    private func loop() {
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "Pulsing the Caps Lock light")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        Self.makeThreadPunctual()

        // Outputs stay owned across mode and option changes so unchanged
        // sources keep running without a release/acquire bounce.
        var capsActive = false
        var backlightActive = false

        while true {
            light.refresh()

            lock.lock()
            let options = self.options
            let version = self.optionsVersion
            let snapshotMode = mode
            lock.unlock()

            guard let signal = options.settings(for: snapshotMode) else {
                light.set(.auto)
                capsActive = false
                backlight.end()
                backlightActive = false
                lock.lock()
                if mode == .off {
                    running = false
                    lock.broadcast()
                    lock.unlock()
                    return
                }
                lock.unlock()   // asked to start again in the meantime
                continue
            }

            var backlightUsed = signal.source != .caps
            if backlightUsed && !backlightActive {
                backlightActive = backlight.begin()
            }
            if backlightUsed && !backlightActive { backlightUsed = false }
            let capsUsed = signal.source != .backlight || !backlightUsed

            if capsUsed && !capsActive {
                light.refresh()
                capsActive = true
            }
            if !capsUsed && capsActive {
                light.set(.auto)
                capsActive = false
            }
            if !backlightUsed && backlightActive {
                backlight.end()
                backlightActive = false
            }

            let flash = shortest
            var lit: Bool?
            var lastBacklightLevel: Double?
            var lastBacklightWrite = -Double.infinity
            var frame = Self.now()

            // Backlight brightness for this signal. The Caps Lock light never sees it.
            let maxBrightness = signal.maxBrightness
            let followsAmbient = signal.followsAmbient
            var ambientFactor = 1.0
            var lastAmbientRead = -Double.infinity
            let ambientInterval = 5.0

            func refreshAmbient() {
                guard followsAmbient else { return }
                let now = Self.now()
                guard now - lastAmbientRead >= ambientInterval else { return }
                lastAmbientRead = now
                if let lux = ambientLight.readLux() {
                    ambientFactor = AmbientBrightness.factor(forLux: lux)
                } else {
                    ambientFactor = 1.0
                }
            }
            if backlightUsed { refreshAmbient() }
            func brightnessFactor() -> Double { maxBrightness * ambientFactor }

            func writeCaps(_ on: Bool) {
                guard capsUsed else { return }
                guard lit != on else { return }
                light.set(on ? .on : .off)
                lit = on
            }

            func writeBacklight(_ level: Double) {
                guard backlightUsed else { return }
                guard lastBacklightLevel != level else { return }
                backlight.set(level)
                lastBacklightLevel = level
            }

            func write(_ on: Bool) {
                writeCaps(on)
                guard backlightUsed else { return }
                refreshAmbient()
                writeBacklight(on ? brightnessFactor() : 0)
            }

            /// Writes the continuous backlight level, at most 60 times a second.
            func updateBacklight(_ level: Double) {
                guard backlightUsed else { return }
                refreshAmbient()
                let now = Self.now()
                guard now - lastBacklightWrite >= 1.0 / 60 else { return }
                writeBacklight(level * brightnessFactor())
                lastBacklightWrite = now
            }

            // The keyboard can't flash for less than `flash`, nor go dark for
            // less, so the flashing stays between those limits.
            let gamma = 2.2                         // eyes are not linear
            let dimmest = pow(lowest, 1 / gamma)
            let faint = pow(faintest, 1 / gamma)
            // There is nothing between this and the steady, full light at the peak.
            let brightest = pow(max(1 - flash * 1.05 / topBeat, 0.55), 1 / gamma)

            /// Seconds of light still owed because a switch came late or early.
            /// Paying it back in the next cycle keeps the brightness even.
            var owed = 0.0
            var next = Self.now()       // when the next cycle starts

            /// One on/off cycle at a perceived brightness.
            func cycle(_ level: Double) {
                updateBacklight(level)
                if !capsUsed && backlightUsed {
                    // The backlight takes the level directly; no Caps flashes.
                    frame += 1.0 / 60
                    if frame < Self.now() { frame = Self.now() }
                    Self.sleep(until: frame)
                    return
                }
                if level > (brightest + 1) / 2 {      // closer to full: stay on
                    writeCaps(true)
                    owed = 0
                    Self.sleep(until: Self.now() + 0.002)
                    next = Self.now()
                    return
                }
                if Self.now() - next > beat { next = Self.now() }
                let begin = next
                let duty = pow(min(max(level, faint), brightest), gamma)
                var length = max(beat, flash / duty, flash * 1.05 / (1 - duty))
                var on = length * duty + owed
                if on < flash {
                    on = flash                      // can't be shorter, so wait longer
                    length = min((flash - owed) / duty, flash / faintest * 1.15)
                }
                on = min(on, length - flash)
                next = begin + length
                Self.sleep(until: begin)
                writeCaps(true)
                let litFrom = Self.now()
                Self.sleep(until: begin + on)
                writeCaps(false)
                let litFor = Self.now() - litFrom
                owed = min(max(owed + length * duty - litFor, -0.001), 0.001)
            }

            var level = faint
            let period = signal.pulsePeriod

            /// Fades in to halfway up, where the pulse takes over at about the
            /// same speed. Returns the time that pulse would have begun.
            func fadeIn() -> Double {
                let begun = Self.now()
                let half = (dimmest + 1) / 2
                while Self.now() - begun < fadeInTime, currentMode() == snapshotMode,
                      fadesAllowed(), optionsUnchanged(version) {
                    level = faint + (half - faint) * (Self.now() - begun) / fadeInTime
                    cycle(level)
                }
                return Self.now() - period * 0.25
            }

            var start = Self.now()
            let style = signal.style
            let pattern = signal.blinkPattern
            if style == .pulse { start = fadeIn() }

            while currentMode() == snapshotMode && optionsUnchanged(version) {
                switch style {
                case .pulse:
                    let time = Self.now() - start
                    let wave = (1 - cos(2 * Double.pi * time / period)) / 2
                    level = dimmest + (1 - dimmest) * wave
                    cycle(level)
                case .blink:
                    write(pattern.isOn(at: Self.now() - start))
                    Self.sleep(until: Self.now() + 0.01)
                case .steady:
                    write(true)
                    Self.sleep(until: Self.now() + 0.01)
                }
            }
        }
    }

    /// Uneven timing would show up as shimmer, so ask for precise wake-ups.
    private static func makeThreadPunctual() {
        func ticks(_ seconds: Double) -> UInt32 { UInt32(seconds / timebase) }
        var policy = thread_time_constraint_policy_data_t(
            period: 0, computation: ticks(0.0005), constraint: ticks(0.001), preemptible: 1)
        let count = MemoryLayout<thread_time_constraint_policy_data_t>.size
            / MemoryLayout<integer_t>.size
        withUnsafeMutablePointer(to: &policy) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: count) {
                _ = thread_policy_set(pthread_mach_thread_np(pthread_self()),
                                      thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY),
                                      $0, mach_msg_type_number_t(count))
            }
        }
    }

    private static let timebase: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1e9
    }()

    private static func now() -> Double { Double(mach_absolute_time()) * timebase }

    private static func sleep(until time: Double) {
        mach_wait_until(UInt64(time / timebase))
    }
}
