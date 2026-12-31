import Foundation
import Darwin

/// Reads the built-in ambient light sensor through the IOKit HID event system.
/// The private symbols are resolved at run time, so a Mac without the sensor
/// turns every read into nil instead of failing.
final class AmbientLightSensor {
    private typealias CreateClient = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias CopyServices = @convention(c) (CFTypeRef?) -> Unmanaged<CFArray>?
    private typealias CopyEvent = @convention(c) (CFTypeRef?, Int64, Int32, UInt64) -> Unmanaged<CFTypeRef>?
    private typealias GetFloat = @convention(c) (CFTypeRef?, UInt32) -> Double

    private struct Symbols {
        let create: CreateClient
        let copyServices: CopyServices
        let copyEvent: CopyEvent
        let getFloat: GetFloat
    }

    private static let eventType: Int64 = 12
    private static let luxField: UInt32 = (UInt32(eventType) << 16) | 0
    private static let frameworkPath = "/System/Library/Frameworks/IOKit.framework/IOKit"

    private static let symbols: Symbols? = {
        guard let handle = dlopen(frameworkPath, RTLD_NOW) else { return nil }
        guard let create = dlsym(handle, "IOHIDEventSystemClientCreate"),
              let copyServices = dlsym(handle, "IOHIDEventSystemClientCopyServices"),
              let copyEvent = dlsym(handle, "IOHIDServiceClientCopyEvent"),
              let getFloat = dlsym(handle, "IOHIDEventGetFloatValue") else { return nil }
        return Symbols(
            create: unsafeBitCast(create, to: CreateClient.self),
            copyServices: unsafeBitCast(copyServices, to: CopyServices.self),
            copyEvent: unsafeBitCast(copyEvent, to: CopyEvent.self),
            getFloat: unsafeBitCast(getFloat, to: GetFloat.self)
        )
    }()

    private let lock = NSLock()
    private var searched = false
    private var client: CFTypeRef?
    private var services: NSArray?
    private var service: CFTypeRef?

    /// The ambient light level in lux, or nil when no sensor is available.
    func readLux() -> Double? {
        lock.lock()
        defer { lock.unlock() }
        guard let symbols = Self.symbols, let service = sensor(symbols) else { return nil }
        guard let event = symbols.copyEvent(service, Self.eventType, 0, 0)?.takeRetainedValue() else {
            return nil
        }
        let lux = symbols.getFloat(event, Self.luxField)
        return lux.isFinite ? lux : nil
    }

    /// Finds the service that answers ambient light events once and keeps it.
    private func sensor(_ symbols: Symbols) -> CFTypeRef? {
        if searched { return service }
        searched = true
        guard let created = symbols.create(kCFAllocatorDefault)?.takeRetainedValue() else { return nil }
        client = created
        guard let copied = symbols.copyServices(created)?.takeRetainedValue() else { return nil }
        let array = copied as NSArray
        services = array
        for index in 0..<array.count {
            let candidate = array.object(at: index) as CFTypeRef
            if symbols.copyEvent(candidate, Self.eventType, 0, 0) != nil {
                service = candidate
                break
            }
        }
        return service
    }
}

/// Turns a lux reading into a backlight factor: 30% in the dark, full in a
/// bright room. Uses a log scale because eyes and sensors both do.
enum AmbientBrightness {
    static func factor(forLux lux: Double) -> Double {
        let value = lux.isNaN ? 0 : max(lux, 0)
        let position = min(max((log10(max(value, 1)) - 1) / 2, 0), 1)
        return 0.3 + 0.7 * position
    }
}
