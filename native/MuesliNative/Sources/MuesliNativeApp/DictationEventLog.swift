import AppKit
import Carbon

/// What happened around the dictation keys, in `dictation-keys.log`: each press and release,
/// what muesli made of it, and what can keep a key from arriving.
///
/// It names the dictation keys and their twin on the other side of the keyboard only. Other
/// keys appear as "another key", without which one, and never any text.
final class DictationEventLog: @unchecked Sendable {
    static let shared = DictationEventLog(file: LimitedLogFile(
        url: AppIdentity.supportDirectoryURL.appendingPathComponent("dictation-keys.log"), maxBytes: 4 * 1024 * 1024))

    private let file: LimitedLogFile
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init(file: LimitedLogFile) { self.file = file }

    func write(_ event: String, at date: Date = Date()) {
        file.append {
            // These decide whether macOS delivers keys at all.
            let secure = IsSecureEventInputEnabled() ? " secure_input=on" : ""
            let access = CGPreflightListenEventAccess() ? "" : " input_monitoring=denied"
            return Self.time(date) + " " + event + secure + access
        }
    }

    /// Sleep, screen lock and user changes, after which keys can get lost.
    @MainActor
    func observeSystem() {
        guard observers.isEmpty else { return }
        write("muesli started, \(ProcessInfo.processInfo.operatingSystemVersionString)")
        let workspace = NSWorkspace.shared.notificationCenter
        for (name, text) in [
            (NSWorkspace.willSleepNotification, "Mac goes to sleep"), (NSWorkspace.didWakeNotification, "Mac woke up"),
            (NSWorkspace.screensDidSleepNotification, "screen off"), (NSWorkspace.screensDidWakeNotification, "screen on"),
            (NSWorkspace.sessionDidResignActiveNotification, "user session left"),
            (NSWorkspace.sessionDidBecomeActiveNotification, "user session back"),
        ] { observe(workspace, name, text) }
        let system = DistributedNotificationCenter.default()
        observe(system, Notification.Name("com.apple.screenIsLocked"), "screen locked")
        observe(system, Notification.Name("com.apple.screenIsUnlocked"), "screen unlocked")
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ text: String) {
        observers.append((center, center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in self?.write(text) }))
    }

    deinit { observers.forEach { $0.0.removeObserver($0.1) } }

    private static func time(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .current))
    }
}
