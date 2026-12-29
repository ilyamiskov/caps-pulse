import Foundation
import IOKit.hidsystem

// Exported by IOKit but missing from the public headers. Type 2 is a passive
// client: it can set keyboard properties and cannot read keystrokes.
@_silgen_name("IOHIDEventSystemClientCreateWithType")
private func createPassiveHIDClient(
    _ allocator: CFAllocator?, _ clientType: UInt32, _ attributes: CFDictionary?
) -> IOHIDEventSystemClient?

/// The Caps Lock lights of the built-in keyboard and of any external Apple
/// keyboard. Never touches Caps Lock itself.
final class CapsLight {
    enum Mode: String { case on = "On", off = "Off", auto = "Auto" }

    /// Apple's vendor numbers, over USB and over Bluetooth. Other brands are left
    /// out because many mice also present themselves as keyboards.
    private static let appleVendors: Set<Int> = [0x05AC, 0x004C]

    private let lock = NSLock()
    private var client: IOHIDEventSystemClient?     // the keyboards belong to it
    private var keyboards: [IOHIDServiceClient] = []

    init() { refresh() }

    /// Looks for keyboards. Uses a new client each time: an old one doesn't
    /// learn about keyboards that were connected later.
    func refresh() {
        guard let client = createPassiveHIDClient(kCFAllocatorDefault, 2, nil),
              let services = IOHIDEventSystemClientCopyServices(client) else { return }
        var found: [IOHIDServiceClient] = []
        for i in 0..<CFArrayGetCount(services) {
            guard let raw = CFArrayGetValueAtIndex(services, i) else { continue }
            let service = unsafeBitCast(raw, to: IOHIDServiceClient.self)
            guard IOHIDServiceClientConformsTo(service, 0x01, 0x06) != 0 else { continue }
            func number(_ name: String) -> Int {
                (IOHIDServiceClientCopyProperty(service, name as CFString) as? NSNumber)?.intValue ?? 0
            }
            guard number("Built-In") != 0 || Self.appleVendors.contains(number("VendorID"))
            else { continue }
            found.append(service)
        }
        lock.lock(); defer { lock.unlock() }
        keyboards = found
        self.client = client
    }

    func set(_ mode: Mode) {
        lock.lock(); defer { lock.unlock() }
        let value = mode.rawValue as NSString
        for keyboard in keyboards {
            _ = IOHIDServiceClientSetProperty(keyboard, "HIDCapsLockLED" as CFString, value)
        }
    }
}

/// Plays the three signals.
final class Pulser {
    enum Mode {
        case off
        case thinking    // rapid, uneven flicker, like the light of a busy hard drive
        case ready       // steadily on
        case attention   // two blinks, a pause, repeat
    }

    private let light = CapsLight()
    private let lock = NSCondition()
    private var mode = Mode.off
    private var running = false

    // Seconds. Every flicker is a random length within these, so that it never
    // settles into a rhythm.
    private let flickerOn = 0.015...0.055
    private let flickerOff = 0.02...0.06

    private let blink = 0.15                // per blink, and between the two
    private let pause = 1.2                 // between pairs of blinks
    private let settle = 0.3                // dark before the first blink
    private let scanEvery = 3.0             // between looks for new keyboards

    /// Called on the main thread whenever the light goes on or off.
    private let changed: @MainActor (Bool) -> Void
    private var lit = false                 // only used by the loop

    init(changed: @escaping @MainActor (Bool) -> Void = { _ in }) {
        self.changed = changed
        light.set(.auto)                    // clears anything left by a crash
    }

    func setMode(_ new: Mode) {
        lock.lock()
        defer { lock.unlock() }
        guard new != mode else { return }
        mode = new
        lock.broadcast()                    // ends the current step at once
        guard new != .off, !running else { return }
        running = true
        let thread = Thread { [self] in loop() }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Stops and waits until the light is back under macOS control.
    func shutDown() {
        lock.lock()
        mode = .off
        lock.broadcast()
        let deadline = Date().addingTimeInterval(1)
        while running { if !lock.wait(until: deadline) { break } }
        lock.unlock()
        light.set(.auto)
    }

    private func loop() {
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "Flickering the Caps Lock light")
        defer { ProcessInfo.processInfo.endActivity(activity) }

        var lastScan = Date.distantPast
        while true {
            lock.lock()
            let playing = mode
            if playing == .off {
                light.set(.auto)
                report(false)
                running = false
                lock.broadcast()
                lock.unlock()
                return
            }
            lock.unlock()

            // Picks up keyboards that were connected or removed meanwhile.
            if Date().timeIntervalSince(lastScan) > scanEvery {
                light.refresh()
                lastScan = Date()
            }

            switch playing {
            case .off: break
            case .thinking: flicker()
            case .ready: _ = show(true, for: scanEvery, in: .ready)
            case .attention: blinkTwice()
            }
        }
    }

    private func flicker() {
        guard show(true, for: .random(in: flickerOn), in: .thinking) else { return }
        _ = show(false, for: .random(in: flickerOff), in: .thinking)
    }

    private func blinkTwice() {
        // The dark start sets the first blink apart from a flicker or a steady light.
        guard show(false, for: settle, in: .attention),
              show(true, for: blink, in: .attention),
              show(false, for: blink, in: .attention),
              show(true, for: blink, in: .attention) else { return }
        _ = show(false, for: pause - settle, in: .attention)
    }

    private func report(_ on: Bool) {
        guard on != lit else { return }
        lit = on
        // Not through the main queue: an open menu would hold it up.
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { [changed] in
            MainActor.assumeIsolated { changed(on) }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    /// Sets the light and waits. Returns false as soon as another signal is wanted.
    private func show(_ on: Bool, for seconds: Double, in playing: Mode) -> Bool {
        light.set(on ? .on : .off)
        report(on)
        let end = Date().addingTimeInterval(seconds)
        lock.lock(); defer { lock.unlock() }
        while mode == playing { if !lock.wait(until: end) { break } }
        return mode == playing
    }
}
