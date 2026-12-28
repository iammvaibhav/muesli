import Carbon
import Foundation

/// Escape as a system-wide hot key, held only while a dictation runs.
///
/// Key listeners get no ordinary keys while secure keyboard entry is on, and macOS
/// sometimes leaves it on after the Mac is unlocked. Hot keys still arrive then, and the
/// app in front does not see the Escape that cancelled a dictation.
final class DictationEscapeKey {
    /// Starts listening, reports each press (true) and release (false), and returns how to stop.
    typealias Register = (@escaping (Bool) -> Void) -> () -> Void

    var onPress: (() -> Void)?

    var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            if isActive {
                if unregister == nil { unregister = register { [weak self] in self?.handle(isDown: $0) } }
            } else if isDown {
                // Repeats of a key still held must not reach the app in front. The time
                // limit covers a release that never arrives.
                scheduleAfter(2) { [weak self] in self?.releaseIfInactive() }
            } else {
                releaseIfInactive()
            }
        }
    }

    private let register: Register
    private let scheduleAfter: (TimeInterval, @escaping () -> Void) -> Void
    private var unregister: (() -> Void)?
    private var isDown = false

    init(register: @escaping Register = DictationEscapeKey.registerHotKey,
         scheduleAfter: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, action in
             DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: action)
         }) {
        self.register = register
        self.scheduleAfter = scheduleAfter
    }

    deinit { unregister?() }

    private func handle(isDown down: Bool) {
        isDown = down
        if down {
            if isActive { onPress?() }
        } else {
            releaseIfInactive()
        }
    }

    private func releaseIfInactive() {
        guard !isActive else { return }
        isDown = false
        unregister?()
        unregister = nil
    }

    // MARK: Carbon

    private final class Registration {
        static let signature: OSType = 0x4D45_5343 // "MESC"
        let report: (Bool) -> Void
        var handler: EventHandlerRef?
        var keys: [EventHotKeyRef] = []
        init(report: @escaping (Bool) -> Void) { self.report = report }
    }

    private static func registerHotKey(_ report: @escaping (Bool) -> Void) -> () -> Void {
        let registration = Registration(report: report)
        let context = Unmanaged.passRetained(registration)
        var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == Registration.signature else { return OSStatus(eventNotHandledErr) }
            let report = Unmanaged<Registration>.fromOpaque(context).takeUnretainedValue().report
            let isDown = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            // Cancelling removes this handler, which must not happen while it runs.
            DispatchQueue.main.async { report(isDown) }
            return noErr
        }, events.count, &events, context.toOpaque(), &registration.handler)
        // A dictation key can still be held when Escape is pressed.
        for (index, modifier) in [0, Int(kEventKeyModifierFnMask), cmdKey, shiftKey, optionKey, controlKey].enumerated() {
            var key: EventHotKeyRef?
            let id = EventHotKeyID(signature: Registration.signature, id: UInt32(index + 1))
            if RegisterEventHotKey(UInt32(kVK_Escape), UInt32(modifier), id, GetApplicationEventTarget(), 0, &key) == noErr, let key {
                registration.keys.append(key)
            }
        }
        if registration.keys.isEmpty { fputs("[hotkey] Escape could not be registered\n", stderr) }
        return {
            registration.keys.forEach { UnregisterEventHotKey($0) }
            if let handler = registration.handler { RemoveEventHandler(handler) }
            context.release()
        }
    }
}
