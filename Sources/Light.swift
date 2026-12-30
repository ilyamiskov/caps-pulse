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

/// Plays the two signals. The light only knows on and off, so brightness is made
/// from very short flashes: the closer together they are, the brighter it looks.
/// The Caps Lock LED has one color, so the range is brightness, from a faint
/// glow up to the full light.
final class Pulser {
    enum Mode {
        case off
        case thinking    // smooth pulse
        case attention   // two soft blinks, a pause, repeat
    }

    private let light = CapsLight()
    private let lock = NSCondition()
    private var mode = Mode.off
    private var skipFades = false
    private var running = false

    private let pulse = 2.1           // seconds per pulse
    private let blink = 0.34          // seconds for one blink to rise and fall
    private let gap = 0.18            // dark time between the two blinks
    private let pause = 1.35          // seconds between pairs of blinks
    private let beat = 0.0167         // seconds per on/off cycle
    private let topBeat = 0.022       // the slowest beat near a full-power peak

    /// Share of full power at the bottom of the pulse. Any lower needs slower
    /// flashes, which start to show.
    private let lowest = 0.18

    /// Turning on and off may go dimmer than the pulse, because it passes
    /// through those levels only once.
    private let faintest = 0.05
    private let fadeInTime = 0.95
    private let fadeOutTime = 1.35

    private var shortest = 0.004      // shortest flash the keyboard manages

    init() {
        shortest = measure()      // now, so it can't flicker into the first pulse
        light.set(.auto)          // also clears anything left by a crash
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

    /// Stops and waits until the light is back under macOS control.
    func shutDown() {
        lock.lock()
        mode = .off
        let deadline = Date().addingTimeInterval(2)
        while running { if !lock.wait(until: deadline) { break } }
        lock.unlock()
        light.set(.auto)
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

        while true {
            light.refresh()
            let flash = shortest
            var lit: Bool?

            func write(_ on: Bool) {
                guard lit != on else { return }
                light.set(on ? .on : .off)
                lit = on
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
                if level > (brightest + 1) / 2 {      // closer to full: stay on
                    write(true)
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
                write(true)
                let litFrom = Self.now()
                Self.sleep(until: begin + on)
                write(false)
                let litFor = Self.now() - litFrom
                owed = min(max(owed + length * duty - litFor, -0.001), 0.001)
            }

            var level = faint

            func ease(_ t: Double) -> Double {
                let x = min(max(t, 0), 1)
                return x * x * (3 - 2 * x)
            }

            /// Moves from one brightness to another. Below the faintest glow the
            /// light stays dark, so the end of a fade is a last dim flash, not a cut.
            func fade(from: Double, to: Double, duration: Double, holding: Mode) {
                let begun = Self.now()
                while Self.now() - begun < duration, currentMode() == holding, fadesAllowed() {
                    level = from + (to - from) * ease((Self.now() - begun) / duration)
                    if level < faintest {
                        write(false)
                        Self.sleep(until: Self.now() + 0.012)
                    } else {
                        cycle(level)
                    }
                }
                level = to
            }

            /// Fades in to halfway up, where the pulse takes over at about the
            /// same speed. Returns the time that pulse would have begun.
            func fadeIn() -> Double {
                fade(from: 0, to: (dimmest + 1) / 2, duration: fadeInTime, holding: .thinking)
                return Self.now() - pulse * 0.25
            }

            func fadeOut() {
                fade(from: level, to: 0, duration: fadeOutTime, holding: .off)
                write(false)
            }

            /// One blink rises from dark to full and falls back, so the waiting
            /// signal shimmers instead of snapping on and off.
            func attentionLevel(_ time: Double) -> Double {
                let span = 2 * blink + gap + pause
                let t = time.truncatingRemainder(dividingBy: span)
                let hump: (Double) -> Double = { local in
                    faint + (1 - faint) * sin(Double.pi * local / self.blink)
                }
                if t < blink { return hump(t) }
                if t < blink + gap { return 0 }
                if t < 2 * blink + gap { return hump(t - blink - gap) }
                return 0
            }

            var playing = currentMode()
            var start = playing == .thinking ? fadeIn() : Self.now()
            while playing != .off {
                let time = Self.now() - start
                if playing == .thinking {
                    let wave = (1 - cos(2 * Double.pi * time / pulse)) / 2
                    level = dimmest + (1 - dimmest) * wave
                    cycle(level)
                } else {
                    level = attentionLevel(time)
                    if level < faintest {
                        write(false)
                        Self.sleep(until: Self.now() + 0.012)
                    } else {
                        cycle(level)
                    }
                }

                let wanted = currentMode()
                if wanted != playing {
                    if wanted == .off {
                        if fadesAllowed() { fadeOut() } else { write(false) }
                    } else if playing == .thinking, wanted == .attention, fadesAllowed() {
                        // Swell to full, which becomes the first blink.
                        fade(from: level, to: 1, duration: 0.22, holding: .attention)
                    } else if wanted == .thinking {
                        write(false)
                    }
                    playing = wanted
                    if playing == .thinking {
                        start = fadeIn()
                    } else if playing == .attention, level > 0.9 {
                        start = Self.now() - blink / 2      // already at the top of a blink
                    } else {
                        start = Self.now()
                    }
                }
            }

            light.set(.auto)
            lock.lock()
            if mode == .off {
                running = false
                lock.broadcast()
                lock.unlock()
                return
            }
            lock.unlock()       // asked to start again in the meantime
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
