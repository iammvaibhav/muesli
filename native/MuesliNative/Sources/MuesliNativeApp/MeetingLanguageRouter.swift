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

/// Transcribes the pieces of a meeting. Hindi and mixed speech go to Indic Flex on the
/// user's server, English stays with the meeting's own model. Where the check is unsure,
/// both models run and the fuller text wins.
struct MeetingLanguageRouter: Sendable {
    /// The ways to transcribe one piece.
    struct Models: Sendable {
        let local: @Sendable () async throws -> SpeechTranscriptionResult
        /// Indic Flex, told the language, or left to guess it.
        let indicFlex: @Sendable (_ language: String?) async throws -> String
        /// The installed model that stands in for Indic Flex, unless it is `local` anyway.
        let offline: @Sendable () async throws -> SpeechTranscriptionResult?
    }

    struct Choice: Sendable {
        enum Source: Sendable { case local, indicFlex, offline, nothing }
        let result: SpeechTranscriptionResult
        let source: Source
        let hindiProbability: Float
    }

    private static let nothing = SpeechTranscriptionResult(text: "", segments: [])

    /// The highest probability of Hindi in any four seconds of the piece.
    let hindiProbability: @Sendable (URL) async throws -> Float

    /// Nil unless the setting is on, the checker is installed and the server is set up.
    static func make(config: AppConfig) -> MeetingLanguageRouter? {
        guard config.meetingHindiOnServer, LanguageChecker.isInstalled,
              TranscriptionServerStore.shared.server?.isUsable == true else { return nil }
        let checker = LanguageChecker()
        return MeetingLanguageRouter { try await checker.hindiProbability(AudioConverter().resampleAudioFile($0)) }
    }

    func transcribe(_ url: URL, with models: Models) async throws -> Choice {
        var probability: Float = 0
        do {
            probability = try await hindiProbability(url)
        } catch {
            fputs("[meeting] language check failed: \(ContentPrivacy.shared.logDescription(error))\n", stderr)
        }
        func choice(_ result: SpeechTranscriptionResult?, _ source: Choice.Source) -> Choice {
            Choice(result: result ?? Self.nothing, source: result == nil ? .nothing : source, hindiProbability: probability)
        }
        guard probability > 0.5 else {
            let result = try await models.local()
            return choice(MeetingTextCheck.isBad(result.text) ? nil : result, .local)
        }

        async let localAttempt = Self.attempt(models.local)
        let hindi = try await Self.hindi(models)
        let local = await localAttempt
        try Task.checkCancellation()
        let localResult = try? local.get()
        guard let localResult, !MeetingTextCheck.isBad(localResult.text) else {
            // A piece without any result counts as failed, so the meeting can try it again.
            if hindi == nil { _ = try local.get() }
            return choice(hindi?.result, hindi?.source ?? .nothing)
        }
        guard let hindi else { return choice(localResult, .local) }
        let hindiWords = MeetingTextCheck.distinctWords(hindi.result.text), localWords = MeetingTextCheck.distinctWords(localResult.text)
        let prefersLocal = probability > 0.8 ? hindiWords * 2 < localWords : hindiWords < localWords
        return prefersLocal ? choice(localResult, .local) : choice(hindi.result, hindi.source)
    }

    /// Told that the language is Hindi, Indic Flex rarely gets stuck. When it does, another
    /// start usually helps. An unreachable server is not asked again for the same piece.
    private static func hindi(_ models: Models) async throws -> (result: SpeechTranscriptionResult, source: Choice.Source)? {
        do {
            for language in ["hi", nil, "en"] {
                let text = try await models.indicFlex(language)
                if !MeetingTextCheck.isBad(text) { return (SpeechTranscriptionResult(text: text, segments: []), .indicFlex) }
            }
            return nil
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { throw error }
            fputs("[meeting] transcription server failed, staying on this Mac: \(ContentPrivacy.shared.logDescription(error))\n", stderr)
            guard case .success(let result?) = await attempt(models.offline), !MeetingTextCheck.isBad(result.text) else { return nil }
            return (result, .offline)
        }
    }

    private static func attempt<T: Sendable>(_ operation: @Sendable () async throws -> T) async -> Result<T, Error> {
        do { return .success(try await operation()) } catch { return .failure(error) }
    }
}

/// Signs that a model lost the thread of a piece.
enum MeetingTextCheck {
    private static let word = try! NSRegularExpression(pattern: #"[\p{L}\p{M}\p{N}]+"#)
    private static let foreignLetter = try! NSRegularExpression(pattern: #"[\p{L}&&[^\p{Latin}\p{Devanagari}\p{Common}\p{Inherited}]]"#)

    /// Empty, written in a script that is neither Latin nor Devanagari, or stuck.
    static func isBad(_ text: String) -> Bool {
        let words = words(text)
        return words.isEmpty || foreignLetter.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
            || surplusWords(words) >= 6
    }

    static func distinctWords(_ text: String) -> Int { Set(words(text)).count }

    private static func words(_ text: String) -> [Substring] {
        let text = text.lowercased()
        return word.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).map { text[$0] } }
    }

    /// Words beyond the first round of every group of one to five words that is said four
    /// or more times in a row.
    private static func surplusWords(_ words: [Substring]) -> Int {
        var surplus = 0, index = 0
        while index < words.count {
            var longest = 0, group = 0
            for length in 1...5 where index + length * 4 <= words.count {
                let first = words[index..<index + length]
                var end = index + length
                while end + length <= words.count, words[end..<end + length].elementsEqual(first) { end += length }
                if end - index >= length * 4, end - index > longest { (longest, group) = (end - index, length) }
            }
            surplus += longest - group
            index += max(longest, 1)
        }
        return surplus
    }
}

/// Indic Flex returns text without times. Spreading its words over the parts of the piece
/// where somebody speaks keeps quick exchanges between the two sides in order.
enum MeetingPieceTiming {
    static func words(_ text: String, speech: [ClosedRange<Double>], duration: Double) -> [SpeechSegment] {
        let words = text.split(whereSeparator: \.isWhitespace)
        let parts = speech.isEmpty ? [0...max(duration, 0.1)] : speech
        let spoken = parts.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        let weights = words.map { Double($0.count + 1) }
        let scale = spoken / max(weights.reduce(0, +), 1)

        var part = 0, before = 0.0, cursor = 0.0
        return zip(words, weights).map { word, weight in
            let length = weight * scale, middle = cursor + length / 2
            while part < parts.count - 1, middle >= before + parts[part].upperBound - parts[part].lowerBound {
                before += parts[part].upperBound - parts[part].lowerBound
                part += 1
            }
            let range = parts[part]
            func time(_ position: Double) -> Double { min(max(range.lowerBound + position - before, range.lowerBound), range.upperBound) }
            defer { cursor += length }
            return SpeechSegment(start: time(cursor), end: time(cursor + length), text: String(word), isCompleteWord: true)
        }
    }
}
