import Foundation

/// An additional dictation shortcut with its own recording mode and, when set, its
/// own model. The main shortcut keeps using the app's dictation settings.
struct DictationShortcut: Codable, Equatable, Identifiable {
    var id = UUID()
    var hotkey: HotkeyConfig
    var activation: HotkeyMonitor.CombinationActivation
    /// `BackendOption.settingID` of a local model. Nil follows the main dictation model.
    var modelID: String?
    /// Language and script choices for `modelID`, keyed by `DictationModelOption.id`.
    /// A missing entry follows the shared setting of that model.
    var modelOptions: [String: String] = [:]

    enum CodingKeys: String, CodingKey {
        case id, hotkey, activation
        case modelID = "model"
        case modelOptions = "model_options"
    }

    var backend: BackendOption? {
        modelID.flatMap { id in
            let server = TranscriptionServerModel.backendID + ":"
            if id.hasPrefix(server) { return BackendOption.resolve(backend: TranscriptionServerModel.backendID, model: String(id.dropFirst(server.count))) }
            return BackendOption.all.first { $0.settingID == id }
        }
    }

    var isValid: Bool {
        hotkey.isValidDictationShortcut && (activation == .toggle || !hotkey.isStandaloneDictationKey)
    }

    /// The configuration a take started with this shortcut runs on.
    func applied(to base: AppConfig) -> AppConfig {
        guard let backend else { return base }
        var config = base
        config.dictationProvider = DictationProvider.local.rawValue
        config.sttBackend = backend.backend
        config.sttModel = backend.model
        for option in DictationModelOption.all {
            if let value = modelOptions[option.id], option.choices(backend).contains(where: { $0.id == value }) {
                config[keyPath: option.keyPath] = value
            }
        }
        return config
    }
}

extension BackendOption {
    /// The value the dictation model setting uses for this model.
    var settingID: String { backend + ":" + model }
}

/// A language or script choice that a shortcut can set for its own model.
struct DictationModelOption {
    /// Shares the ID of the app-wide setting it overrides.
    let id: String
    let label: String
    let keyPath: WritableKeyPath<AppConfig, String>
    /// Empty when the model has no such choice.
    let choices: (BackendOption) -> [MuesliSetting.Choice]

    static let all: [DictationModelOption] = [
        .init(id: "cohere_language", label: "Language", keyPath: \.cohereLanguage) { backend in
            guard backend.backend == BackendOption.cohereTranscribe.backend else { return [] }
            return CohereTranscribeLanguage.allCases.map { .init(id: $0.rawValue, label: $0.label) }
        },
        .init(id: "bodhan_language", label: "Language", keyPath: \.bodhanLanguage) { backend in
            guard backend.backend == BackendOption.bodhanFlex.backend else { return [] }
            return BodhanLanguage.choices(for: backend.model).map { .init(id: $0.rawValue, label: $0.label) }
        },
        .init(id: "bodhan_output", label: "Output script", keyPath: \.bodhanOutputMode) { backend in
            guard BodhanModel(rawValue: backend.model)?.isCore == false else { return [] }
            return BodhanOutputMode.allCases.map { .init(id: $0.rawValue, label: $0.label) }
        },
        .init(id: "whisper_language", label: "Language", keyPath: \.whisperLanguage) { backend in
            guard backend.supportsWhisperLanguageSelection else { return [] }
            return WhisperKitLanguage.choices(for: backend.model).map { .init(id: $0.rawValue, label: $0.label) }
        },
        .init(id: "parakeet_language", label: "Language", keyPath: \.parakeetLanguage) { backend in
            guard backend.backend == BackendOption.parakeetMultilingual.backend else { return [] }
            return ParakeetLanguage.allCases.map { .init(id: $0.rawValue, label: $0.label) }
        },
        .init(id: "qwen_language", label: "Language", keyPath: \.qwen3AsrLanguage) { backend in
            guard backend.backend == "qwen" else { return [] }
            return Qwen3AsrLanguage.allCases.map { .init(id: $0.rawValue, label: $0.label) }
        },
    ]
}

extension AppConfig {
    var dictationHotkeys: [HotkeyConfig] { [dictationHotkey] + additionalDictationShortcuts.map(\.hotkey) }

    /// Keeps saved shortcuts that are valid and do not overlap an earlier one.
    static func usableDictationShortcuts(_ saved: [DictationShortcut], primary: HotkeyConfig) -> [DictationShortcut] {
        saved.reduce(into: []) { kept, shortcut in
            let taken = [primary] + kept.map(\.hotkey)
            guard shortcut.isValid, !kept.contains(where: { $0.id == shortcut.id }),
                  !taken.contains(where: { ShortcutHotkeyPolicy.hotkeysConflict($0, shortcut.hotkey) }) else { return }
            kept.append(shortcut)
        }
    }
}
