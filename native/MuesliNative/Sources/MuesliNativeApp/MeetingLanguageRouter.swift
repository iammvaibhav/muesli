import CoreML
import FluidAudio
import Foundation
import MuesliCore

/// Tells Hindi from English in four seconds of speech. The model is Anuvani-LID by
/// CIIL, converted with `scripts/convert_language_check.py` into the data folder.
actor LanguageChecker {
    static let windowSamples = 64_000
    /// Hindi and the languages it is most often mistaken for. English is not the
    /// opposite: American speech often gets the label of another Indian language.
    static let hindiLabels: Set<String> = ["hindi", "urdu", "punjabi", "maithili", "dogri"]

    static var modelURL: URL {
        AppIdentity.supportDirectoryURL.appendingPathComponent("language-check/LanguageCheck.mlmodelc")
    }
    static var isInstalled: Bool { FileManager.default.fileExists(atPath: modelURL.appendingPathComponent("coremldata.bin").path) }

    private let url: URL
    private var loaded: (model: MLModel, hindi: [Int])?

    init(url: URL = LanguageChecker.modelURL) { self.url = url }

    /// The highest probability of Hindi in any window of the speech.
    func hindiProbability(_ samples: [Float]) throws -> Float {
        let (model, hindi) = try load()
        return try Self.windows(samples).map { window in
            let input = try MLMultiArray(shape: [1, NSNumber(value: Self.windowSamples)], dataType: .float32)
            input.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
                _ = buffer.update(fromContentsOf: window)
            }
            let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["audio": input]))
            guard let probabilities = output.featureValue(for: "probabilities")?.multiArrayValue else { throw CocoaError(.coderInvalidValue) }
            return hindi.reduce(Float(0)) { $0 + probabilities[$1].floatValue }
        }.max() ?? 0
    }

    private func load() throws -> (model: MLModel, hindi: [Int]) {
        if let loaded { return loaded }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndGPU
        let model = try MLModel(contentsOf: url, configuration: configuration)
        let custom = model.modelDescription.metadata[.creatorDefinedKey] as? [String: String]
        let labels = custom?["labels"]?.split(separator: ",").map(String.init) ?? []
        let hindi = labels.indices.filter { Self.hindiLabels.contains(labels[$0]) }
        guard hindi.count == Self.hindiLabels.count else { throw CocoaError(.fileReadCorruptFile) }
        loaded = (model, hindi)
        return (model, hindi)
    }

    /// The model takes exactly one window. Shorter speech repeats to fill it; longer
    /// speech is covered from both ends.
    static func windows(_ samples: [Float]) -> [[Float]] {
        guard !samples.isEmpty else { return [] }
        if samples.count <= windowSamples {
            return [(0..<windowSamples).map { samples[$0 % samples.count] }]
        }
        var starts = Array(stride(from: 0, through: samples.count - windowSamples, by: windowSamples))
        if starts.last != samples.count - windowSamples { starts.append(samples.count - windowSamples) }
        return starts.map { Array(samples[$0..<$0 + windowSamples]) }
    }
}

/// Picks the model of each piece of a meeting: Hindi and mixed speech go to Indic Flex
/// on the user's server, everything else stays with the meeting's own model.
actor MeetingLanguageRouter {
    enum Side { case microphone, system }

    /// Below a second there is too little to hear; such a piece follows the one before.
    static let minimumSamples = 16_000

    private let hindiProbability: @Sendable (URL) async throws -> (samples: Int, probability: Float)
    private var spokeHindi: [Side: Bool] = [:]

    init(hindiProbability: @escaping @Sendable (URL) async throws -> (samples: Int, probability: Float)) {
        self.hindiProbability = hindiProbability
    }

    /// Nil unless the setting is on, the checker is installed and the server is set up.
    static func make(config: AppConfig) -> MeetingLanguageRouter? {
        guard config.meetingHindiOnServer, LanguageChecker.isInstalled,
              TranscriptionServerStore.shared.server?.isUsable == true else { return nil }
        let checker = LanguageChecker()
        return MeetingLanguageRouter { url in
            let samples = try AudioConverter().resampleAudioFile(url)
            guard samples.count >= minimumSamples else { return (samples.count, 0) }
            return (samples.count, try await checker.hindiProbability(samples))
        }
    }

    func backend(for url: URL, side: Side, otherwise backend: BackendOption) async -> BackendOption {
        // A server model was chosen for the whole meeting.
        guard backend.serverModel == nil else { return backend }
        let previous = spokeHindi[side] ?? false
        var hindi = previous
        do {
            let result = try await hindiProbability(url)
            if result.samples >= Self.minimumSamples {
                // Within a Hindi stretch a weaker sign is enough to stay there.
                hindi = result.probability > (previous ? 0.1 : 0.3)
                spokeHindi[side] = hindi
            }
        } catch {
            fputs("[meeting] language check failed: \(ContentPrivacy.shared.logDescription(error))\n", stderr)
        }
        return hindi ? TranscriptionServerModel.indicFlex.option : backend
    }
}
