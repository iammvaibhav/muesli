import Foundation

/// Runs one monitor per dictation shortcut behind the interface of a single one.
/// The shortcut that starts a take owns it: the others stay silent until it ends.
final class DictationHotkeyGroup {
    private struct Entry {
        let shortcut: DictationShortcut
        let monitor: HotkeyMonitor
    }

    var onArm: (() -> Void)?
    var onPrepare: (() -> Void)?
    var onStart: (() -> Void)?
    var onStop: (() -> Void)?
    var onCancel: (() -> Void)?
    var onToggleStart: (() -> Void)?
    var onToggleStop: (() -> Void)?

    /// What the keys did, with the name of the shortcut.
    var log: ((String) -> Void)?

    var doubleTapEnabled = true {
        didSet { monitors.forEach { $0.doubleTapEnabled = doubleTapEnabled } }
    }

    private let primary: HotkeyMonitor
    private let makeMonitor: () -> HotkeyMonitor
    private var additional: [Entry] = []
    private var thresholdMilliseconds = HotkeyTriggerTiming.defaultThresholdMilliseconds

    init(primary: HotkeyMonitor = HotkeyMonitor(), makeMonitor: @escaping () -> HotkeyMonitor = { HotkeyMonitor() }) {
        self.primary = primary
        self.makeMonitor = makeMonitor
        connect(primary)
    }

    var monitors: [HotkeyMonitor] { [primary] + additional.map(\.monitor) }

    /// The additional shortcut that owns the current press or take; nil for the main one.
    var activeShortcutID: UUID? { additional.first { $0.monitor.claimsSession }?.shortcut.id }

    // MARK: Configuration

    func configure(_ hotkey: HotkeyConfig) { primary.configure(hotkey) }

    func setActivation(_ activation: HotkeyMonitor.CombinationActivation) { Self.apply(activation, to: primary) }

    func configureAdditional(_ shortcuts: [DictationShortcut]) {
        guard shortcuts != additional.map(\.shortcut) else { return }
        let previous = additional
        additional = shortcuts.map { shortcut in
            // A model or language change must not interrupt the listener.
            if let kept = previous.first(where: {
                $0.shortcut.id == shortcut.id && $0.shortcut.hotkey == shortcut.hotkey
                    && $0.shortcut.activation == shortcut.activation
            }) {
                return Entry(shortcut: shortcut, monitor: kept.monitor)
            }
            let monitor = makeMonitor()
            connect(monitor)
            monitor.doubleTapEnabled = doubleTapEnabled
            monitor.configureTriggerThreshold(milliseconds: thresholdMilliseconds)
            monitor.configure(shortcut.hotkey)
            Self.apply(shortcut.activation, to: monitor)
            return Entry(shortcut: shortcut, monitor: monitor)
        }
        let current = monitors
        previous.map(\.monitor).filter { old in !current.contains { $0 === old } }.forEach { $0.stop() }
        if primary.isRunning { additional.forEach { $0.monitor.start() } }
    }

    func configureTriggerThreshold(milliseconds: Int) {
        thresholdMilliseconds = milliseconds
        monitors.forEach { $0.configureTriggerThreshold(milliseconds: milliseconds) }
    }

    private static func apply(_ activation: HotkeyMonitor.CombinationActivation, to monitor: HotkeyMonitor) {
        monitor.combinationActivation = activation
        monitor.modifierTapToggles = activation == .toggle
    }

    // MARK: Session

    var isRunning: Bool { primary.isRunning }
    var hasPendingOrActiveSession: Bool { monitors.contains(where: \.hasPendingOrActiveSession) }
    var isToggleRecording: Bool { monitors.contains(where: \.isToggleRecording) }

    func start() { monitors.forEach { $0.start() } }
    func stop() { monitors.forEach { $0.stop() } }
    func stopToggleMode() { monitors.forEach { $0.stopToggleMode() } }
    func cancelToggleMode() { monitors.forEach { $0.cancelToggleMode() } }
    func cancelCurrentSession() { monitors.forEach { $0.cancelCurrentSession() } }

    private func connect(_ monitor: HotkeyMonitor) {
        monitor.combinationToggleRequiresHold = false
        monitor.registersCombinationGlobally = true
        monitor.allowsStartsWhileEditingText = true
        monitor.admitsSession = { [weak self, weak monitor] in
            guard let self else { return false }
            return !self.monitors.contains { $0 !== monitor && $0.claimsSession }
        }
        monitor.log = { [weak self, weak monitor] event in
            guard let self, let log = self.log else { return }
            let shortcut = self.additional.first { $0.monitor === monitor }?.shortcut.hotkey.label ?? "main key"
            log("[\(shortcut)] \(event)")
        }
        monitor.onArm = { [weak self] in self?.onArm?() }
        monitor.onPrepare = { [weak self] in self?.onPrepare?() }
        monitor.onStart = { [weak self, weak monitor] in monitor?.log?("held → start"); self?.onStart?() }
        monitor.onStop = { [weak self, weak monitor] in monitor?.log?("released → stop"); self?.onStop?() }
        monitor.onCancel = { [weak self, weak monitor] in monitor?.log?("press ended → cancel"); self?.onCancel?() }
        monitor.onToggleStart = { [weak self] in self?.onToggleStart?() }
        monitor.onToggleStop = { [weak self] in self?.onToggleStop?() }
    }
}
