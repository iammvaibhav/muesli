import Foundation
import MuesliCore
import Testing
@testable import MuesliNativeApp

@Suite("Escape cancels a dictation", .serialized)
@MainActor
struct DictationEscapeTests {
    /// Stands in for the system: whoever is registered gets the key, otherwise the app in front does.
    final class Keyboard {
        var report: ((Bool) -> Void)?
        var timers: [() -> Void] = []
        var isTaken: Bool { report != nil }

        func makeKey() -> DictationEscapeKey {
            DictationEscapeKey(register: { [unowned self] report in
                self.report = report
                return { [weak self] in self?.report = nil }
            }, scheduleAfter: { [unowned self] _, action in timers.append(action) })
        }
        func press() { report?(true) }
        func release() { report?(false) }
    }

    @Test("Escape stays taken until it is released, so its repeats reach no other app")
    func keyLifetime() {
        let keyboard = Keyboard(), key = keyboard.makeKey()
        var presses = 0
        key.onPress = { presses += 1; key.isActive = false }
        #expect(!keyboard.isTaken)
        key.isActive = true
        keyboard.press()
        #expect(presses == 1 && keyboard.isTaken)
        keyboard.press()
        #expect(presses == 1)
        keyboard.release()
        #expect(!keyboard.isTaken)

        // A release that never arrives must not take Escape away for good.
        key.isActive = true
        keyboard.press()
        keyboard.timers.forEach { $0() }
        #expect(!keyboard.isTaken)

        // The time limit of an old press leaves a new dictation alone.
        key.isActive = true
        keyboard.timers.forEach { $0() }
        #expect(keyboard.isTaken)
    }

    private struct Fixture {
        let directory: URL
        let store: DictationStore
        let controller: MuesliController
        let recorder: FakeDictationRecorder
        let monitor: HotkeyMonitor
        let scheduler: HotkeyMonitorTests.ManualHotkeyScheduler
        let keyboard: Keyboard
        let recoveries: DictationRecoveryStore

        @MainActor func waitFor(_ condition: () -> Bool) async throws {
            for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
            #expect(condition())
        }
        var kept: [FailedDictation] { (try? recoveries.recordings()) ?? [] }
    }

    private func fixture(infer: @escaping @Sendable () async throws -> Void = {}) async throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = DictationStore(databaseURL: directory.appendingPathComponent("test.db"))
        let configStore = ConfigStore(supportDirectory: directory)
        var config = AppConfig()
        config.soundEnabled = false; config.enableScreenContext = false
        config.onboardingUseCase = OnboardingUseCase.voiceNotes.rawValue
        configStore.save(config)
        try store.migrateIfNeeded()
        let route = FakeDictationRoute(routeKind: .headphoneLike, preferredInputDeviceID: nil)
        let controller = MuesliController(runtime: RuntimePaths(repoRoot: directory, menuIcon: nil, appIcon: nil, bundlePath: nil),
            dictationStore: store, configStore: configStore, audioDuckingController: FakeDuckingManager(),
            dictationAudioRoutingController: route, downloadedBackendOptions: { [] })
        controller.testingPermissionSnapshot = .init(microphone: true, accessibility: false,
            inputMonitoring: false, systemAudio: false, screenRecording: false)
        controller.testingIndicator.presentsWindows = false
        await controller.transcriptionCoordinator.testingInstallASR(prepare: { _ in }, infer: { _, _ in
            try await infer()
            return .init(text: "Synthetic words.", segments: [])
        })
        let recorder = FakeDictationRecorder()
        recorder.stopURL = try WavWriter.writeTemporaryWAV(samples: Array(repeating: 0.25, count: 16_000))
        // Two seconds ago, so that the take is long enough to be kept.
        recorder.onStart = { [weak recorder] in recorder?.onFirstCapturedAudioBuffer?(Date(timeIntervalSinceNow: -2)) }
        let manager = DictationAudioSessionManager(recorder: recorder, duckingController: FakeDuckingManager(), routingController: route)
        let scheduler = HotkeyMonitorTests.ManualHotkeyScheduler()
        let monitor = scheduler.makeMonitor()
        controller.testingInstallDictationCapture(manager, meeting: nil, hotkey: monitor)
        let keyboard = Keyboard()
        controller.startDictationEscapeKey(keyboard.makeKey())
        controller.dictationTestCallback = { _ in } // Admission without a real model.
        return Fixture(directory: directory, store: store, controller: controller, recorder: recorder, monitor: monitor,
                       scheduler: scheduler, keyboard: keyboard,
                       recoveries: DictationRecoveryStore(directory: directory.appendingPathComponent("Dictation Recovery")))
    }

    @Test("a held and a hands-free recording end at once, without text, and stay recoverable", arguments: [true, false])
    func whileRecording(held: Bool) async throws {
        let test = try await fixture()
        defer { try? FileManager.default.removeItem(at: test.directory) }
        #expect(!test.keyboard.isTaken)
        if held {
            test.monitor.handleFlagsChanged(keyCode: 55, flags: .command)
            test.scheduler.advance(by: 0.30)
        } else {
            test.controller.testingDictationAction("toggle")
        }
        try await test.waitFor { test.controller.appState.dictationState == .recording }
        test.controller.dictationTestCallback = nil
        #expect(test.keyboard.isTaken)

        test.keyboard.press()
        #expect(test.controller.appState.dictationState == .idle)
        test.keyboard.release()
        #expect(!test.keyboard.isTaken)
        // Letting go of the dictation key afterwards must not transcribe anything.
        if held { test.monitor.handleFlagsChanged(keyCode: 55, flags: []); test.scheduler.advance(by: 1) }

        try await test.waitFor { test.kept.count == 1 }
        #expect(test.kept.first?.cancelled == true)
        #expect(try test.store.recentDictations().isEmpty)
        #expect(test.recorder.stopURL.map { FileManager.default.fileExists(atPath: $0.path) } == false)
    }

    @Test("Escape while the text is being made keeps it out of the app and the history")
    func whileTranscribing() async throws {
        let test = try await fixture { try await Task.sleep(for: .seconds(1)) }
        defer { try? FileManager.default.removeItem(at: test.directory) }
        test.controller.testingDictationAction("toggle")
        try await test.waitFor { test.controller.appState.dictationState == .recording }
        test.controller.dictationTestCallback = nil
        test.controller.testingDictationAction("stop")
        try await test.waitFor { test.controller.appState.dictationState == .transcribing }
        test.keyboard.press()
        #expect(test.controller.appState.dictationState == .idle)
        test.keyboard.release()
        try await test.waitFor { test.kept.count == 1 }
        try await Task.sleep(for: .milliseconds(1200))
        #expect(try test.store.recentDictations().isEmpty)
        #expect(test.controller.appState.dictationState == .idle)
    }

    @Test("a finished dictation gives Escape back and keeps no cancelled recording")
    func afterFinishing() async throws {
        let test = try await fixture()
        defer { try? FileManager.default.removeItem(at: test.directory) }
        test.controller.testingDictationAction("toggle")
        try await test.waitFor { test.controller.appState.dictationState == .recording }
        test.controller.dictationTestCallback = nil
        test.controller.testingDictationAction("stop")
        try await test.waitFor { (try? test.store.recentDictations().count) == 1 }
        try await test.waitFor { test.controller.appState.dictationState == .idle }
        #expect(!test.keyboard.isTaken)
        #expect(test.kept.isEmpty)
    }

    @Test("only the latest cancelled recordings stay, failed ones are never dropped")
    func keptRecordings() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.wav")
        try (WavWriter.header(dataSize: 4) + Data([0, 1, 128, 255])).write(to: source)
        let store = DictationRecoveryStore(directory: root.appendingPathComponent("Dictation Recovery"))
        for second in 0..<8 {
            _ = try store.save(wavURL: source, startedAt: Date(timeIntervalSince1970: Double(second)), durationSeconds: 1,
                               modelName: "Synthetic", failureMessage: "", cancelled: second == 0 ? nil : true)
        }
        try store.discardOldCancelled()
        #expect(try store.recordings().map(\.startedAt.timeIntervalSince1970) == [7, 6, 5, 4, 3, 0])
    }
}
