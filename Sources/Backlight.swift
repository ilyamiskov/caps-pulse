import Foundation
import ObjectiveC

/// Drives the built-in keyboard backlight through the private
/// `KeyboardBrightnessClient` of `CoreBrightness.framework`. Saves and restores
/// brightness, auto-brightness, and idle-dim state. Missing private API turns
/// the wrapper into a no-op.
final class BacklightLight {
    private typealias CopyIDsFn = @convention(c) (AnyObject, Selector) -> Unmanaged<NSArray>?
    private typealias BoolQFn = @convention(c) (AnyObject, Selector, UInt64) -> Bool
    private typealias FloatQFn = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias SetBrightnessFn = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool
    private typealias BoolBoolQFn = @convention(c) (AnyObject, Selector, Bool, UInt64) -> Bool

    private enum Sel {
        static let copyIDs = Selector(("copyKeyboardBacklightIDs"))
        static let isBuiltIn = Selector(("isKeyboardBuiltIn:"))
        static let brightness = Selector(("brightnessForKeyboard:"))
        static let setBrightness = Selector(("setBrightness:forKeyboard:"))
        static let isAuto = Selector(("isAutoBrightnessEnabledForKeyboard:"))
        static let setAuto = Selector(("enableAutoBrightness:forKeyboard:"))
        static let isIdleSuspended = Selector(("isIdleDimmingSuspendedOnKeyboard:"))
        static let setIdleSuspended = Selector(("suspendIdleDimming:forKeyboard:"))
    }

    private static let frameworkPath = "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness"

    private struct Runtime {
        let client: AnyObject
        let brightness: FloatQFn
        let setBrightness: SetBrightnessFn
        let isAuto: BoolQFn
        let setAuto: BoolBoolQFn
        let isIdleSuspended: BoolQFn
        let setIdleSuspended: BoolBoolQFn
        let keyboardID: UInt64
    }

    private let lock = NSLock()
    private var runtime: Runtime?
    private var active = false
    private var savedBrightness: Float = 0
    private var savedAuto = false
    private var savedIdleSuspended = false

    init() {}

    func begin() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if active { return true }
        guard let runtime = Self.loadRuntime() else { return false }

        savedBrightness = runtime.brightness(runtime.client, Sel.brightness, runtime.keyboardID)
        savedAuto = runtime.isAuto(runtime.client, Sel.isAuto, runtime.keyboardID)
        savedIdleSuspended = runtime.isIdleSuspended(runtime.client, Sel.isIdleSuspended, runtime.keyboardID)
        _ = runtime.setAuto(runtime.client, Sel.setAuto, false, runtime.keyboardID)
        _ = runtime.setIdleSuspended(runtime.client, Sel.setIdleSuspended, true, runtime.keyboardID)
        self.runtime = runtime
        active = true
        return true
    }

    func set(_ level: Double) {
        lock.lock()
        defer { lock.unlock() }
        guard active, let runtime else { return }
        let clamped: Float = level.isFinite ? Float(min(max(level, 0), 1)) : 0
        _ = runtime.setBrightness(runtime.client, Sel.setBrightness, clamped, runtime.keyboardID)
    }

    func end() {
        lock.lock()
        defer { lock.unlock() }
        guard active, let runtime else { return }
        _ = runtime.setBrightness(runtime.client, Sel.setBrightness, savedBrightness, runtime.keyboardID)
        _ = runtime.setAuto(runtime.client, Sel.setAuto, savedAuto, runtime.keyboardID)
        _ = runtime.setIdleSuspended(runtime.client, Sel.setIdleSuspended, savedIdleSuspended, runtime.keyboardID)
        self.runtime = nil
        active = false
    }

    /// Resolves the private framework, class, selectors, and built-in keyboard
    /// ID. Returns nil when any piece is missing, without writing anything.
    private static func loadRuntime() -> Runtime? {
        guard dlopen(frameworkPath, RTLD_NOW) != nil,
              let cls = NSClassFromString("KeyboardBrightnessClient"),
              let client = makeInstance(cls),
              let copyIDs = implementation(client, Sel.copyIDs, as: CopyIDsFn.self),
              let isBuiltIn = implementation(client, Sel.isBuiltIn, as: BoolQFn.self),
              let brightness = implementation(client, Sel.brightness, as: FloatQFn.self),
              let setBrightness = implementation(client, Sel.setBrightness, as: SetBrightnessFn.self),
              let isAuto = implementation(client, Sel.isAuto, as: BoolQFn.self),
              let setAuto = implementation(client, Sel.setAuto, as: BoolBoolQFn.self),
              let isIdleSuspended = implementation(client, Sel.isIdleSuspended, as: BoolQFn.self),
              let setIdleSuspended = implementation(client, Sel.setIdleSuspended, as: BoolBoolQFn.self) else { return nil }

        let ids = (copyIDs(client, Sel.copyIDs)?.takeRetainedValue() as? [Any] ?? [])
            .compactMap { ($0 as? NSNumber)?.uint64Value }
        guard let keyboardID = ids.first(where: { isBuiltIn(client, Sel.isBuiltIn, $0) }) else { return nil }

        return Runtime(
            client: client,
            brightness: brightness,
            setBrightness: setBrightness,
            isAuto: isAuto,
            setAuto: setAuto,
            isIdleSuspended: isIdleSuspended,
            setIdleSuspended: setIdleSuspended,
            keyboardID: keyboardID
        )
    }

    private static func makeInstance(_ cls: AnyClass) -> AnyObject? {
        typealias AllocFn = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>
        typealias InitFn = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>
        let allocSel = NSSelectorFromString("alloc")
        let initSel = NSSelectorFromString("init")
        guard let meta = object_getClass(cls),
              class_getClassMethod(cls, allocSel) != nil,
              class_getInstanceMethod(cls, initSel) != nil else { return nil }
        let alloc = unsafeBitCast(class_getMethodImplementation(meta, allocSel), to: AllocFn.self)
        let initialize = unsafeBitCast(class_getMethodImplementation(cls, initSel), to: InitFn.self)
        let allocated = alloc(cls, allocSel)
        return initialize(allocated.takeUnretainedValue(), initSel).takeRetainedValue()
    }

    private static func implementation<T>(_ obj: AnyObject, _ sel: Selector, as type: T.Type) -> T? {
        guard let cls = object_getClass(obj),
              let method = class_getInstanceMethod(cls, sel) else { return nil }
        return unsafeBitCast(method_getImplementation(method), to: T.self)
    }
}
