import Foundation
import MuesliCore

/// Additional dictation shortcuts: saving them, and running a take on the model of
/// the shortcut that started it.
extension MuesliController {
    // MARK: The current take

    /// The settings of the current take: the app's, or those of the shortcut that started it.
    var dictationConfig: AppConfig { activeDictationShortcut?.applied(to: config) ?? config }
    var dictationBackend: BackendOption { activeDictationShortcut?.backend ?? selectedBackend }
    var dictationProvider: DictationProvider {
        activeDictationShortcut?.backend == nil ? selectedDictationProvider : .local
    }

    /// Readiness of the current take's model.
    var dictationTakeReadiness: DictationBackendReadiness {
        dictationBackend == selectedBackend ? dictationBackendReadiness
            : shortcutModelReadiness[dictationBackend.settingID] ?? .preparing
    }

    // MARK: Models

    /// Loads the models of the additional shortcuts next to the main one and keeps them
    /// loaded, so changing keys does not wait for a model. Runs one load at a time.
    func prepareShortcutModels() {
        let wanted = config.additionalDictationShortcuts.compactMap(\.backend).filter { $0 != selectedBackend }
        shortcutModelReadiness = shortcutModelReadiness.filter { id, _ in wanted.contains { $0.settingID == id } }
        for backend in wanted where shortcutModelReadiness[backend.settingID] == nil {
            let id = backend.settingID
            shortcutModelReadiness[id] = .preparing
            let previous = shortcutModelTask
            shortcutModelTask = Task { [weak self] in
                await previous?.value
                guard let self, self.shortcutModelReadiness[id] == .preparing else { return }
                do {
                    // A shortcut never downloads a model; the Models page owns that.
                    guard backend.isDownloaded else { throw CocoaError(.fileNoSuchFile) }
                    try await self.transcriptionCoordinator.preloadRequired(
                        backend: backend, enablePostProcessor: false, includeMeetingHelpers: false,
                        appleSpeechLanguage: self.config.resolvedAppleSpeechLanguage,
                        preserveActiveDictationModels: true)
                    if self.shortcutModelReadiness[id] != nil { self.shortcutModelReadiness[id] = .ready }
                    fputs("[shortcuts] \(backend.label) ready\n", stderr)
                } catch {
                    if self.shortcutModelReadiness[id] != nil { self.shortcutModelReadiness[id] = .failed }
                    fputs("[shortcuts] \(backend.label) could not be prepared: \(ContentPrivacy.shared.logDescription(error))\n", stderr)
                }
            }
        }
    }

    /// Starts preparation again for a model that failed, for example after its download.
    func retryShortcutModelIfNeeded() {
        guard dictationBackend != selectedBackend else { return }
        let id = dictationBackend.settingID
        if shortcutModelReadiness[id] == .failed { shortcutModelReadiness[id] = nil }
        prepareShortcutModels()
    }

    // MARK: Editing

    func addDictationShortcut(_ hotkey: HotkeyConfig) -> ShortcutHotkeyUpdateResult {
        let shortcut = DictationShortcut(hotkey: hotkey, activation: config.dictationCombinationActivation)
        let result = validateDictationHotkey(hotkey, activation: shortcut.activation, shortcutID: shortcut.id)
        guard result.didUpdate else { return result }
        updateConfig { $0.additionalDictationShortcuts.append(shortcut) }
        return result
    }

    func updateDictationShortcut(_ id: UUID, hotkey: HotkeyConfig) -> ShortcutHotkeyUpdateResult {
        guard let shortcut = config.additionalDictationShortcuts.first(where: { $0.id == id }) else {
            return .unavailable(message: "This shortcut was removed.")
        }
        let result = validateDictationHotkey(hotkey, activation: shortcut.activation, shortcutID: id)
        guard result.didUpdate else { return result }
        mutateDictationShortcut(id) { $0.hotkey = hotkey }
        return result
    }

    func removeDictationShortcut(_ id: UUID) {
        updateConfig { $0.additionalDictationShortcuts.removeAll { $0.id == id } }
    }

    private func mutateDictationShortcut(_ id: UUID, _ change: (inout DictationShortcut) -> Void) {
        updateConfig { config in
            guard let index = config.additionalDictationShortcuts.firstIndex(where: { $0.id == id }) else { return }
            change(&config.additionalDictationShortcuts[index])
        }
    }

    /// Mode, model and model choices of one shortcut. They are scoped to its row in
    /// Settings, so the voice catalog keeps describing the main shortcut only.
    func definitions(for shortcut: DictationShortcut) -> [MuesliSetting] {
        typealias Mode = HotkeyMonitor.CombinationActivation
        let id = shortcut.id
        func saved(_ config: AppConfig) -> DictationShortcut? {
            config.additionalDictationShortcuts.first { $0.id == id }
        }
        func busy() -> String? { dictationActivationUnavailableReason }

        let mode = MuesliSetting(
            id: Self.shortcutModeID, label: "Recording mode",
            choices: [Mode.pushToTalk, .toggle].map { .init(id: $0.rawValue, label: $0.label) },
            read: { saved($0)?.activation.rawValue ?? "" },
            unavailable: { value in
                busy() ?? (value == Mode.pushToTalk.rawValue && shortcut.hotkey.isStandaloneDictationKey
                    ? ShortcutHotkeyPolicy.standaloneKeyModeMessage : nil)
            },
            apply: { value in
                guard let mode = Mode(rawValue: value) else { return }
                self.mutateDictationShortcut(id) { $0.activation = mode }
            })

        let availability = appState.settingsModelAvailability
        // Offer what is installed; keep the saved choice visible if its files are gone.
        let backends = BackendOption.discoverableOptions.filter {
            $0.supportsDictation && (availability.contains($0) || $0.settingID == shortcut.modelID)
        }
        let model = MuesliSetting(
            id: Self.shortcutModelID, label: "Model",
            choices: [.init(id: Self.sameModelID, label: "Same as main shortcut")]
                + backends.map { .init(id: $0.settingID, label: $0.label) },
            read: { saved($0)?.modelID ?? Self.sameModelID },
            unavailable: { value in
                if let busy = busy() { return busy }
                guard value != Self.sameModelID else { return nil }
                guard let backend = backends.first(where: { $0.settingID == value }) else { return "Unknown dictation model." }
                if let prerequisite = self.modelSetupPrerequisite(for: backend) { return prerequisite.message }
                return availability.contains(backend)
                    ? nil : "Download this dictation model from Models first."
            },
            apply: { value in
                self.mutateDictationShortcut(id) { shortcut in
                    shortcut.modelID = value == Self.sameModelID ? nil : value
                    // Start from the shared choices of the new model.
                    shortcut.modelOptions = [:]
                }
            })

        guard let backend = shortcut.backend else { return [mode, model] }
        return [mode, model] + DictationModelOption.all.compactMap { option in
            let choices = option.choices(backend)
            guard !choices.isEmpty else { return nil }
            return MuesliSetting(
                id: option.id, label: option.label, choices: choices,
                read: { config in saved(config)?.modelOptions[option.id] ?? config[keyPath: option.keyPath] },
                unavailable: { _ in busy() },
                apply: { value in self.mutateDictationShortcut(id) { $0.modelOptions[option.id] = value } })
        }
    }

    static let shortcutModeID = "shortcut_mode"
    static let shortcutModelID = "shortcut_model"
    static let sameModelID = "same"
}
