import AppKit
import Foundation
import MuesliCore
import Testing
@testable import MuesliNativeApp

@Suite("Several dictation shortcuts")
@MainActor
struct DictationShortcutsTests {
    static let fn = HotkeyConfig(keyCode: 63, label: "Fn")
    static let rightCommand = HotkeyConfig(keyCode: 54, label: "Right Cmd")

    /// A group whose monitors all see the same keyboard, like the real event monitors.
    final class Keyboard {
        var time: TimeInterval = 0
        var jobs: [(at: TimeInterval, item: DispatchWorkItem)] = []
        var events: [String] = []
        private(set) var group: DictationHotkeyGroup!

        init(main: HotkeyMonitor.CombinationActivation, additional: DictationShortcut) {
            group = DictationHotkeyGroup(primary: makeMonitor(), makeMonitor: { [unowned self] in makeMonitor() })
            group.configure(DictationShortcutsTests.fn)
            group.setActivation(main)
            group.configureAdditional([additional])
            func log(_ name: String) -> () -> Void {
                { [unowned self] in events.append(name + (group.activeShortcutID == nil ? "" : "+")) }
            }
            group.onArm = log("arm")
            group.onStart = log("start")
            group.onStop = { [unowned self] in events.append("stop") }
            group.onCancel = { [unowned self] in events.append("cancel") }
            group.onToggleStart = log("on")
            group.onToggleStop = { [unowned self] in events.append("off") }
        }

        private func makeMonitor() -> HotkeyMonitor {
            HotkeyMonitor(prepareDelay: 0.02, startDelay: 0.05,
                          scheduleAfter: { [unowned self] in jobs.append((time + $0, $1)) },
                          now: { [unowned self] in Date(timeIntervalSinceReferenceDate: time) },
                          tapInterruptions: { [] }, registerEvents: { {} })
        }

        func flags(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags) {
            group.monitors.forEach { $0.handleFlagsChanged(keyCode: keyCode, flags: flags) }
        }

        func key(_ keyCode: UInt16) { group.monitors.forEach { $0.handleKeyDown(keyCode: keyCode) } }

        func advance(_ interval: TimeInterval) {
            time += interval
            let due = jobs.filter { $0.at <= time }
            jobs.removeAll { $0.at <= time }
            due.forEach { if !$0.item.isCancelled { $0.item.perform() } }
        }

        func tap(_ keyCode: UInt16, _ flag: NSEvent.ModifierFlags) {
            flags(keyCode, flag); advance(0.1); flags(keyCode, [])
        }
    }

    @Test("two tap shortcuts share one take; only its owner stops it")
    func tapOwnership() {
        let keyboard = Keyboard(main: .toggle, additional: .init(hotkey: Self.rightCommand, activation: .toggle))
        keyboard.tap(63, .function)
        keyboard.tap(54, .command)
        #expect(keyboard.events == ["on"])
        #expect(keyboard.group.isToggleRecording)
        keyboard.tap(63, .function)
        #expect(keyboard.events == ["on", "off"])
        keyboard.tap(54, .command)
        keyboard.tap(63, .function)
        keyboard.tap(54, .command)
        #expect(keyboard.events == ["on", "off", "on+", "off"])
    }

    @Test("pressing both keys together starts neither")
    func bothKeys() {
        let keyboard = Keyboard(main: .toggle, additional: .init(hotkey: Self.rightCommand, activation: .toggle))
        keyboard.flags(63, .function)
        keyboard.flags(54, [.function, .command])
        keyboard.flags(63, .command)
        keyboard.flags(54, [])
        #expect(keyboard.events.isEmpty)
        #expect(!keyboard.group.hasPendingOrActiveSession)
    }

    @Test("hold on one key and tap on the other keep their own modes")
    func mixedModes() {
        let keyboard = Keyboard(main: .pushToTalk, additional: .init(hotkey: Self.rightCommand, activation: .toggle))
        keyboard.group.doubleTapEnabled = false
        keyboard.flags(63, .function)
        keyboard.advance(0.1)
        keyboard.flags(63, [])
        #expect(keyboard.events == ["arm", "start", "stop"])
        keyboard.tap(54, .command)
        #expect(keyboard.events.last == "on+")
        // The hold key stays silent while the other shortcut records.
        keyboard.flags(63, .function)
        keyboard.advance(0.1)
        keyboard.flags(63, [])
        #expect(keyboard.events.last == "on+")
        keyboard.tap(54, .command)
        #expect(keyboard.events == ["arm", "start", "stop", "on+", "off"])
    }

    @Test("a tap waiting for a possible double tap cannot cancel the other shortcut's take")
    func doubleTapWindow() {
        let keyboard = Keyboard(main: .pushToTalk, additional: .init(hotkey: Self.rightCommand, activation: .toggle))
        keyboard.flags(63, .function)
        keyboard.flags(63, [])
        keyboard.tap(54, .command)
        keyboard.advance(1)
        #expect(keyboard.events == ["arm", "cancel"])
        keyboard.tap(54, .command)
        keyboard.advance(1)
        #expect(keyboard.events == ["arm", "cancel", "on+"])
    }

    @Test("Escape discards the running take once, whichever shortcut started it")
    func escape() {
        let keyboard = Keyboard(main: .toggle, additional: .init(hotkey: Self.rightCommand, activation: .toggle))
        keyboard.tap(54, .command)
        keyboard.key(53)
        #expect(keyboard.events == ["on+", "cancel"])
        keyboard.tap(63, .function)
        #expect(keyboard.events == ["on+", "cancel", "on"])
    }

    @Test("editing a model keeps the take, removing the shortcut finishes it")
    func reconfiguration() {
        var shortcut = DictationShortcut(hotkey: Self.rightCommand, activation: .toggle)
        let keyboard = Keyboard(main: .toggle, additional: shortcut)
        keyboard.tap(54, .command)
        shortcut.modelID = BackendOption.cohereTranscribeNano.settingID
        keyboard.group.configureAdditional([shortcut])
        #expect(keyboard.events == ["on+"])
        keyboard.group.configureAdditional([])
        #expect(keyboard.events == ["on+", "off"])
        #expect(keyboard.group.monitors.count == 1)
    }

    @Test("a shortcut runs on its own model and language and leaves the app settings alone")
    func appliedConfig() {
        var base = AppConfig()
        base.sttBackend = BackendOption.bodhanFlex.backend
        base.sttModel = BackendOption.bodhanFlex.model
        base.bodhanOutputMode = BodhanOutputMode.romanized.rawValue
        base.cohereLanguage = CohereTranscribeLanguage.auto.rawValue
        base.dictationProvider = DictationProvider.openAI.rawValue

        var shortcut = DictationShortcut(hotkey: Self.rightCommand, activation: .toggle)
        #expect(shortcut.applied(to: base).sttModel == base.sttModel)
        #expect(shortcut.applied(to: base).resolvedDictationProvider == .openAI)

        shortcut.modelID = BackendOption.cohereTranscribeNano.settingID
        shortcut.modelOptions = ["cohere_language": "en", "bodhan_output": "native", "cohere_script": "x"]
        let applied = shortcut.applied(to: base)
        #expect(applied.sttModel == BackendOption.cohereTranscribeNano.model)
        #expect(applied.resolvedCohereLanguage == .english)
        #expect(applied.resolvedDictationProvider == .local)
        // An option of another model does not leak into the take.
        #expect(applied.resolvedBodhanOutputMode == .romanized)
    }

    @Test("saved shortcuts round-trip; invalid and overlapping ones are dropped without losing settings")
    func persistence() throws {
        var config = AppConfig()
        config.dictationHotkey = Self.fn
        config.dictationCombinationActivation = .toggle
        let english = DictationShortcut(hotkey: Self.rightCommand, activation: .toggle,
                                        modelID: BackendOption.cohereTranscribeNano.settingID,
                                        modelOptions: ["cohere_language": "en"])
        config.additionalDictationShortcuts = [
            english,
            .init(hotkey: Self.rightCommand, activation: .pushToTalk),
            .init(hotkey: Self.fn, activation: .toggle),
            .init(hotkey: .combination(modifiers: [], keyCode: 90), activation: .pushToTalk),
        ]
        let restored = try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(config))
        #expect(restored.additionalDictationShortcuts == [english])
        #expect(restored.dictationHotkeys == [Self.fn, Self.rightCommand])

        let damaged = try JSONDecoder().decode(AppConfig.self, from: Data(
            #"{"additional_dictation_shortcuts": ["bad", {"hotkey": 3}], "enable_push_to_talk": false}"#.utf8))
        #expect(damaged.additionalDictationShortcuts.isEmpty)
        #expect(!damaged.enablePushToTalk)
    }

    @Test("adding, editing and removing go through validation and are saved")
    func editing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("shortcuts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = DictationStore(databaseURL: root.appendingPathComponent("test.db"))
        try database.migrateIfNeeded()
        let store = makeTestConfigStore(supportDirectory: root)
        var initial = AppConfig()
        initial.dictationHotkey = Self.fn
        store.save(initial)
        let controller = MuesliController(
            runtime: RuntimePaths(repoRoot: root, menuIcon: nil, appIcon: nil, bundlePath: nil),
            dictationStore: database, configStore: store)

        #expect(!controller.addDictationShortcut(Self.fn).didUpdate)
        #expect(controller.addDictationShortcut(Self.rightCommand).didUpdate)
        #expect(!controller.addDictationShortcut(Self.rightCommand).didUpdate)
        #expect(!controller.updateDictationHotkey(Self.rightCommand).didUpdate)
        #expect(!controller.updateQuilHotkey(Self.rightCommand).didUpdate)
        #expect(!controller.updateMeetingRecordingHotkey(.combination(modifiers: .command, keyCode: 15)).didUpdate)

        let shortcut = try #require(store.load().additionalDictationShortcuts.first)
        let mode = try #require(controller.definitions(for: shortcut).first { $0.label == "Recording mode" })
        try await controller.applySetting(mode.id, value: "toggle", scopedDefinition: mode)
        #expect(store.load().additionalDictationShortcuts.first?.activation == .toggle)
        #expect(store.load().dictationCombinationActivation == .pushToTalk)

        #expect(controller.updateDictationShortcut(shortcut.id, hotkey: .init(keyCode: 61, label: "Right Option")).didUpdate)
        #expect(store.load().additionalDictationShortcuts.map(\.hotkey.keyCode) == [61])
        controller.removeDictationShortcut(shortcut.id)
        #expect(store.load().additionalDictationShortcuts.isEmpty)
    }
}
