import AppKit
import IOKit.hidsystem
import Testing
@testable import MuesliNativeApp

@Suite("Lone modifier tap toggles dictation")
struct ModifierTapToggleTests {
    /// A monitor with a manual clock, hardware counter and recorded callbacks.
    final class Harness {
        var time: TimeInterval = 0
        var inputs: UInt32 = 0
        var events: [String] = []
        private(set) var monitor: HotkeyMonitor!

        init(keyCode: UInt16) {
            monitor = HotkeyMonitor(
                scheduleAfter: { _, _ in Issue.record("A tap toggle must not schedule hold timers") },
                now: { [unowned self] in Date(timeIntervalSinceReferenceDate: time) },
                tapInterruptions: { [unowned self] in [inputs] })
            monitor.modifierTapToggles = true
            monitor.configure(keyCode: keyCode)
            monitor.onArm = { [unowned self] in events.append("arm") }
            monitor.onToggleStart = { [unowned self] in events.append("start") }
            monitor.onToggleStop = { [unowned self] in events.append("stop") }
            monitor.onCancel = { [unowned self] in events.append("cancel") }
        }

        func flags(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags, side: Int32 = 0) {
            monitor.handleFlagsChanged(keyCode: keyCode, flags: flags.union(.init(rawValue: UInt(side))))
        }

        func tap(_ keyCode: UInt16, _ flag: NSEvent.ModifierFlags, for duration: TimeInterval = 0.1) {
            flags(keyCode, flag)
            time += duration
            flags(keyCode, [])
        }
    }

    static let keys: [(UInt16, NSEvent.ModifierFlags)] = [
        (63, .function), (54, .command), (55, .command), (58, .option), (61, .option),
        (59, .control), (62, .control), (56, .shift), (60, .shift),
    ]

    @Test("one tap starts on release and the next tap stops", arguments: keys)
    func startsAndStops(keyCode: UInt16, flag: NSEvent.ModifierFlags) {
        let harness = Harness(keyCode: keyCode)
        harness.flags(keyCode, flag)
        #expect(harness.events.isEmpty)
        harness.flags(keyCode, [])
        #expect(harness.events == ["start"])
        #expect(harness.monitor.isToggleRecording)
        harness.time += 5
        harness.tap(keyCode, flag)
        #expect(harness.events == ["start", "stop"])
        #expect(!harness.monitor.hasPendingOrActiveSession)
    }

    @Test("a key, a click or another modifier during the press never toggles", arguments: [false, true])
    func interruptedPress(recording: Bool) {
        let harness = Harness(keyCode: 54)
        if recording { harness.tap(54, .command) }
        let before = harness.events

        // Command-C, seen as a key event.
        harness.flags(54, .command)
        harness.monitor.handleKeyDown(keyCode: 8)
        harness.flags(54, [])
        // Command-click, or a key swallowed by another app: only the hardware count moves.
        harness.flags(54, .command)
        harness.inputs += 1
        harness.flags(54, [])
        // Shift joins and leaves, in both orders.
        harness.flags(54, .command)
        harness.flags(56, [.command, .shift])
        harness.flags(56, .command)
        harness.flags(54, [])
        harness.flags(56, .shift)
        harness.flags(54, [.command, .shift])
        harness.flags(54, .shift)
        harness.flags(56, [])
        #expect(harness.events == before)

        harness.tap(54, .command)
        #expect(harness.events == before + [recording ? "stop" : "start"])
    }

    @Test("Fn with an arrow or function key does not toggle")
    func functionChord() {
        let harness = Harness(keyCode: 63)
        harness.flags(63, .function)
        harness.monitor.handleKeyDown(keyCode: 123)
        harness.flags(63, [])
        #expect(harness.events.isEmpty)
    }

    @Test("a long press is not a tap")
    func longPress() {
        let harness = Harness(keyCode: 63)
        harness.tap(63, .function, for: HotkeyMonitor.maximumTapDuration + 0.05)
        #expect(harness.events.isEmpty)
        harness.tap(63, .function, for: HotkeyMonitor.maximumTapDuration - 0.05)
        #expect(harness.events == ["start"])
    }

    @Test("the same modifier on the other side is a different key")
    func otherSide() {
        let harness = Harness(keyCode: 54)
        harness.flags(55, .command, side: NX_DEVICELCMDKEYMASK)
        harness.flags(55, [])
        #expect(harness.events.isEmpty)
        // Right Command tapped while left Command is held.
        harness.flags(55, .command, side: NX_DEVICELCMDKEYMASK)
        harness.flags(54, .command, side: NX_DEVICELCMDKEYMASK | NX_DEVICERCMDKEYMASK)
        harness.flags(54, .command, side: NX_DEVICELCMDKEYMASK)
        harness.flags(55, [])
        #expect(harness.events.isEmpty)
        harness.flags(54, .command, side: NX_DEVICERCMDKEYMASK)
        harness.flags(54, [])
        #expect(harness.events == ["start"])
    }

    @Test("Escape discards the take and the next tap starts a new one")
    func escape() {
        let harness = Harness(keyCode: 63)
        harness.tap(63, .function)
        harness.monitor.handleKeyDown(keyCode: 53)
        #expect(harness.events == ["start", "cancel"])
        harness.tap(63, .function)
        #expect(harness.events == ["start", "cancel", "start"])
    }

    @Test("the log tells why a press did not count")
    func reasons() {
        func lines(_ press: (Harness) -> Void) -> [String] {
            let harness = Harness(keyCode: 54)
            var lines: [String] = []
            harness.monitor.log = { lines.append($0) }
            press(harness)
            return lines
        }
        #expect(lines { $0.tap(54, .command) } == ["tap of 100 ms → start", "hands-free on"])
        #expect(lines { $0.tap(54, .command, for: 0.7) } == ["ignored after 700 ms: held too long, the limit is 500 ms"])
        #expect(lines { $0.flags(54, .command); $0.monitor.handleKeyDown(keyCode: 8); $0.flags(54, []) } == ["ignored after 0 ms: another key"])
        #expect(lines { $0.flags(54, .command); $0.inputs += 1; $0.flags(54, []) } == ["ignored after 0 ms: another key during the press"])
        #expect(lines { $0.flags(54, .command); $0.flags(56, [.command, .shift]); $0.flags(56, .command); $0.flags(54, []) }
            == ["ignored after 0 ms: another modifier pressed or released"])
        #expect(lines { $0.flags(54, [.command, .option]); $0.flags(54, .option) } == ["ignored after 0 ms: another modifier was held already"])
        #expect(lines { $0.monitor.admitsSession = { false }; $0.tap(54, .command) } == ["ignored after 100 ms: another dictation key is in use"])
        #expect(lines { $0.flags(54, []) } == ["ignored: release without a press"])
    }

    @Test("the log names the dictation key and its twin, and no other key")
    func privacy() throws {
        let harness = Harness(keyCode: 54)
        var lines: [String] = []
        harness.monitor.log = { lines.append($0) }
        func send(_ type: NSEvent.EventType, _ keyCode: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
            harness.monitor.handleEventForTests(try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil, characters: type == .flagsChanged ? "" : "q",
                charactersIgnoringModifiers: type == .flagsChanged ? "" : "q", isARepeat: false, keyCode: keyCode)))
        }
        try send(.keyDown, 12)
        try send(.flagsChanged, 56, .shift)
        try send(.flagsChanged, 56)
        #expect(lines.isEmpty)
        try send(.flagsChanged, 55, .command)
        try send(.flagsChanged, 55)
        #expect(lines.count == 2 && lines[0].hasPrefix("left command down code=55") && lines[1].hasPrefix("left command up"))
        lines = []
        try send(.flagsChanged, 54, .command)
        try send(.keyDown, 12, .command)
        try send(.flagsChanged, 54)
        #expect(lines.count == 3 && lines[0].hasPrefix("right command down code=54") && lines[2].hasSuffix(": another key"))
        #expect(!lines.joined().contains("code=12"))
    }
}
